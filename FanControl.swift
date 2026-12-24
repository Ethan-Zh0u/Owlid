//
//  FanControl.swift
//  FanControl - MacBook menu bar fan curve control
//
//  Inspired by Macs Fan Control Pro: temperature-to-speed curves, preset storage and switching, and GUI settings
//  The backend reads through the bundled SMC utility. Writes use a setuid root copy installed in the protected system directory.
//  Existing configuration is copied on first launch and then saved independently.
//

import Cocoa
import Foundation
import IOKit

// MARK: - Paths

let homeDir = FileManager.default.homeDirectoryForCurrentUser
// FANCONTROL_CONFIG_DIR can override the path for tests and diagnostics. Normal users always use ~/Library/Application Support/LidControl.
let configDir: URL = {
  if let override = ProcessInfo.processInfo.environment["FANCONTROL_CONFIG_DIR"], !override.isEmpty
  {
    return URL(fileURLWithPath: override, isDirectory: true)
  }
  return homeDir.appendingPathComponent("Library/Application Support/LidControl")
}()
let configFile = configDir.appendingPathComponent("config.json")
let presetsFile = configDir.appendingPathComponent("presets.json")

let appVersion =
  (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "Development build"

let privilegedSMCPath = "/Library/PrivilegedHelperTools/io.github.gmaxio.fancontrol.smc"

let bundledSMC = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(
  "smc")
// Temperature reads are safe on all supported MacBook models. Fan writes stay
// restricted to the MacBook Pro family through writableSMCPath below.
var readableSMCPath: String? { bundledSMC?.path }

func isSetuidRoot(_ path: String) -> Bool {
  guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
    let owner = attrs[.ownerAccountID] as? NSNumber,
    let permissions = attrs[.posixPermissions] as? NSNumber
  else { return false }
  return attrs[.type] as? FileAttributeType == .typeRegular && owner.intValue == 0
    && permissions.intValue & 0o4022 == 0o4000 && FileManager.default.isExecutableFile(atPath:path)
}

/// SMC writes must use a trusted root-owned copy with the setuid bit.
var writableSMCPath: String? {
  #if CHECKS
    if simulate { return "/mock-only" }
  #endif
  return fanControlAvailable && isSetuidRoot(privilegedSMCPath) ? privilegedSMCPath : nil
}

// MARK: - Configuration model

struct PerFan: Codable, Equatable {
  var mode: String  // "auto" | "fixed" | "curve"
  var sensor: String?
  var rpm: Double?
  var curve: [[Double]]?
}

struct Preset: Codable, Equatable {
  var description: String?
  var sensor: String?
  var fans: [Int]?
  var curve: [[Double]]
  var perFan: [String: PerFan]? // Legacy input only.
  var fixedRPM: Double? = nil

  // Old saves could put a placeholder line on one side and the actual
  // curve on the other. Do not rewrite any file while reading a preset.
  func unified(named name:String) -> Preset {
    guard let legacy=perFan, !legacy.isEmpty else {return self}
    let sides=legacy.keys.sorted().compactMap { legacy[$0] }
    let curves=sides.filter { $0.mode=="curve" && ($0.curve?.count ?? 0)>=2 }
    let best=curves.max { ($0.curve?.count ?? 0) < ($1.curve?.count ?? 0) }
    let sameSensor=Set(curves.map{$0.sensor ?? sensor ?? "cpu"}).count==1
    let fixed=sides.compactMap { $0.mode=="fixed" ? $0.rpm:nil }
    let nodes=best?.curve ?? (curve.count>2 ? curve:(defaultPresets()[name]?.curve ?? defaultPresets()["balanced"]?.curve ?? []))
    return Preset(description:description, sensor:sameSensor ? (best?.sensor ?? sensor ?? "cpu"):"cpu",
                  fans:nil, curve:nodes, perFan:nil, fixedRPM:fixed.count==sides.count ? fixed.max():nil)
  }
}

// One set of nodes and one interpolation shared by the editor and controller.
// Clamp each physical fan only after calculating the common request.
struct FanPlan {
  let range:FanInfo
  let points:[[Double]]
  let sensor:String
  let fixed:Double?
  init?(_ preset:Preset, fans:[FanInfo], fallback:String="cpu") {
    guard let low=fans.map(\.min).max(), let high=fans.map(\.max).max(),
          fans.allSatisfy({$0.min>0 && $0.max>$0.min && $0.max<30000}),
          !preset.curve.isEmpty,
          preset.curve.allSatisfy({$0.count==2 && (0...110).contains($0[0]) && $0[1]>0 && $0[1].isFinite}),
          zip(preset.curve,preset.curve.dropFirst()).allSatisfy({$0[0]<$1[0] && $0[1]<=$1[1]})
    else {return nil}
    range=FanInfo(id:0,rpm:0,min:low,max:high,target:0,mode:nil)
    sensor=preset.sensor ?? fallback
    if let rpm=preset.fixedRPM {
      guard rpm.isFinite && rpm>0 else{return nil}
      fixed=min(high,max(low,rpm)).rounded()
    } else {fixed=nil}
    let curve=preset.curve.map{[$0[0],min(high,max(low,$0[1]))]}
    if curve.count==1 {
      points=[[35,curve[0][1]],[95,curve[0][1]]]
    } else {points=curve}
  }
  func target(_ thermal:Thermal) -> Double? {
    if let fixed {return fixed}
    guard let t=thermal.read(sensor) else{return nil}
    return curveToRPM(points,t).rounded()
  }
}

struct RunningConfig {
  var activePreset: String = "balanced"
  var sensor: String = "cpu"
  var interval: Double = 2.0
  var hysteresis: Double = 80
  var criticalTemp: Double = 95.0
}

struct FanInfo {
  let id: Int
  let rpm: Double
  let min: Double
  let max: Double
  let target: Double
  let mode: Int?  // 0=0=automatic 1=manual
}

// MARK: - SMC calls

struct SMCExecution {
  let output: String
  let status: Int32
}

func executeSMC(_ args: [String]) -> SMCExecution? {
  #if CHECKS
    if simulate { return fakeSMC(args) }
    precondition(args.first != "-w")
  #endif
  let isWrite = args.first == "-w"
  guard !isWrite || fanControlAvailable else { return nil }
  guard let executable = isWrite ? writableSMCPath : readableSMCPath else { return nil }
  return runBounded(executable,args,timeout:args.first == "-temps" ? 4 : 1.5)
}

// A stalled pipe must not indefinitely block the fan timer or sleep cleanup.
// Drain concurrently so even a sensor list larger than a pipe can complete.
private final class PipeResult: @unchecked Sendable {
  var data = Data() // written once, read only after the group completes
}

private final class SMCResultBox: @unchecked Sendable {
  var value: SMCExecution?
}

private func runBoundedOffMain(_ executable:String,_ args:[String],timeout:TimeInterval) -> SMCExecution? {
  let p=Process(), pipe=Pipe(), result=PipeResult(), group=DispatchGroup()
  p.executableURL=URL(fileURLWithPath:executable)
  p.arguments=args
  p.standardOutput=pipe
  p.standardError=pipe
  // waitUntilExit pumps the main run loop and can re-enter a partial switch.
  group.enter()
  p.terminationHandler={ _ in group.leave() }
  do { try p.run() } catch { group.leave();return nil }
  DispatchQueue.global(qos:.userInitiated).async(group:group) {
    result.data=pipe.fileHandleForReading.readDataToEndOfFile()
  }
  if group.wait(timeout:.now()+timeout) == .timedOut {
    if p.isRunning { _ = Darwin.kill(p.processIdentifier,SIGKILL) }
    p.waitUntilExit()
    return SMCExecution(output:"Read or write timed out",status:-1)
  }
  return SMCExecution(output:String(decoding:result.data,as:UTF8.self),status:p.terminationStatus)
}

func runBounded(_ executable:String,_ args:[String],timeout:TimeInterval) -> SMCExecution? {
  // Process launch, pipe draining, and timeout handling happen off the main
  // thread. The short run-loop handoff keeps existing synchronous controller
  // code deterministic while AppKit remains responsive during a slow helper.
  guard Thread.isMainThread else {
    return runBoundedOffMain(executable,args,timeout:timeout)
  }
  let box = SMCResultBox()
  let finished = DispatchSemaphore(value: 0)
  DispatchQueue.global(qos: .userInitiated).async {
    box.value = runBoundedOffMain(executable,args,timeout:timeout)
    finished.signal()
  }
  while finished.wait(timeout: .now()) == .timedOut {
    RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
  }
  return box.value
}

@discardableResult
func runSMC(_ args: [String]) -> String? {
  guard let result = executeSMC(args), result.status == 0 else { return nil }
  return result.output
}

func smcProblemDescription() -> String? {
  guard readableSMCPath != nil else {
    return L("The SMC helper is missing. Reinstall the complete package or choose “Install fan helper”.")
  }
  guard let result = executeSMC(["-f"]) else {
    return L("The SMC helper could not start.")
  }
  guard result.status == 0 else {
    let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    return detail.isEmpty ? L("The SMC helper could not read this Mac's hardware.") : detail
  }
  if !result.output.contains("Fan 0:") && !result.output.contains("Fan 1:") {
    return L("No fans were reported by the SMC. This Mac may not have fans, or this macOS version may not support the interface.")
  }
  return nil
}

/// Install the constrained SMC write helper from App Resources.
/// Native Authorization Services lets macOS offer Touch ID, with its normal
/// administrator-password fallback. The password never enters this app.
func installBundledSMCHelper() -> (success: Bool, message: String) {
  guard fanControlAvailable, let source = bundledSMC else {
    return (false, L("This app does not include the SMC helper. Reinstall the complete package."))
  }
  let command = "/usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools && " +
    "/usr/bin/install -o root -g wheel -m 4755 \(shellQuote(source.path)) \(shellQuote(privilegedSMCPath))"
  let result = authorizedShellCommand(
    command,
    operation: L("install the fan helper"),
    fallback: L("Authorization was cancelled or the helper could not be installed.")
  )
  guard result.success, isSetuidRoot(privilegedSMCPath) else {
    return (false, result.message.isEmpty ? L("Authorization was cancelled or the helper could not be installed.") : result.message)
  }
  return (true, L("The fan helper is installed."))
}

/// Install the fan helper in one macOS authorization while preserving the closed-lid sleep setting.
/// macOS can offer Touch ID, with the administrator password as a fallback.
func installBundledSMCHelperAndPreserveSleep(_ sleepDisabled: Bool) -> (success: Bool, message: String) {
  guard fanControlAvailable, let source = bundledSMC else {
    return (false, L("This app does not include the SMC helper. Reinstall the complete package."))
  }
  let sleepValue = sleepDisabled ? "1" : "0"
  let command = "/usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools && " +
    "/usr/bin/install -o root -g wheel -m 4755 \(shellQuote(source.path)) \(shellQuote(privilegedSMCPath)) && " +
    "/usr/bin/pmset -a disablesleep \(sleepValue)"
  let result = authorizedShellCommand(
    command,
    operation: L("install the fan helper and update the closed-lid sleep setting"),
    fallback: L("Authorization was cancelled or system setup did not finish.")
  )
  let verifiedSleepState = runBounded("/usr/bin/pmset", ["-g"], timeout: 1.5).flatMap {
    $0.status == 0 ? AppDelegate.parseSleepFlag($0.output) : nil
  }
  guard result.success, isSetuidRoot(privilegedSMCPath), verifiedSleepState == sleepDisabled else {
    return (false, result.message.isEmpty ? L("Authorization was cancelled or system setup did not finish.") : result.message)
  }
  return (true, L("System setup is complete."))
}

func readNumber(_ key: String) -> Double? {
  guard let out = runSMC(["-r", key]) else { return nil }
  guard let m = out.range(of: #"^-?\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
  return Double(out[m])
}

// MARK: - Fan mode keys and Apple Silicon unlock (based on stats)

var modeKeyCache: [Int: String] = [:]

/// Intel uses F{id}Md. Apple silicon probes the lowercase F{id}md.
func modeKey(_ fid: Int) -> String {
  if let k = modeKeyCache[fid] { return k }
  var key = "F\(fid)Md"
  if readNumber("F\(fid)md") != nil {
    key = "F\(fid)md"
  }
  modeKeyCache[fid] = key
  return key
}

@discardableResult
func smcWriteRetry(_ key: String, _ value: Int, attempts: Int = 10, delayMicros: UInt32 = 50_000, onTimeout: () -> Void = {})
  -> Bool
{
  for i in 0..<attempts {
    let result=executeSMC(["-w", key, "\(value)"])
    if result?.status == 0 { return true }
    if result?.status == -1 { onTimeout();return false }
    if i < attempts - 1 { usleep(delayMicros) }
  }
  return false
}

// A successful write can precede the register change. Poll the same key
// before deciding whether to roll back or touch another mode.
func confirmSMC(_ key: String, _ value: Int, tolerance: Double = 0.5) -> Bool {
  for delay: UInt32 in [0, 20_000, 40_000, 80_000, 120_000, 180_000, 250_000] {
    if delay > 0 { usleep(delay) }
    if let current = readNumber(key), abs(current - Double(value)) < tolerance { return true }
  }
  return false
}

func readFans(_ out: String) -> [FanInfo] {
  var fans: [FanInfo] = []
  let pattern = #"Fan (\d+): current=([\d.]+) RPM min=([\d.]+) max=([\d.]+) target=([\d.]+)"#
  guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
  let ns = out as NSString
  for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
    let fid = ns.substring(with: m.range(at: 1))
    let id = Int(fid) ?? 0
    fans.append(
      FanInfo(
        id: id,
        rpm: Double(ns.substring(with: m.range(at: 2))) ?? 0,
        min: Double(ns.substring(with: m.range(at: 3))) ?? 0,
        max: Double(ns.substring(with: m.range(at: 4))) ?? 0,
        target: Double(ns.substring(with: m.range(at: 5))) ?? 0,
        mode: readNumber(modeKey(id)).flatMap { Int(exactly:$0) }
      ))
  }
  return fans
}

// MARK: - Curve interpolation

func curveToRPM(_ curve: [[Double]], _ temp: Double) -> Double {
  let pts = curve.filter { $0.count == 2 }.sorted { $0[0] < $1[0] }
  guard let first = pts.first, let last = pts.last else { return 0 }
  if temp <= first[0] { return first[1] }
  if temp >= last[0] { return last[1] }
  for i in 0..<(pts.count - 1) {
    let (t0, r0) = (pts[i][0], pts[i][1])
    let (t1, r1) = (pts[i + 1][0], pts[i + 1][1])
    if temp >= t0 && temp <= t1 {
      if t1 == t0 { return r1 }
      return r0 + (temp - t0) / (t1 - t0) * (r1 - r0)
    }
  }
  return last[1]
}

// MARK: - Configuration I/O

/// DefaultPresets.json bundled in the app, used as the first fallback in a distribution package.
func bundledDefaultPresets() -> [String: Preset]? {
  guard let url = Bundle.main.url(forResource: "DefaultPresets", withExtension: "json"),
    let data = try? Data(contentsOf: url),
    var presets = try? JSONDecoder().decode([String: Preset].self, from: data),
    !presets.isEmpty
  else { return nil }
  for name in Array(presets.keys) { presets[name]?.sensor = "cpu" }
  return presets
}

/// A code-level fallback for new machines. Target speed is clamped to each machine's actual min/max,
/// so the same presets can safely serve Intel and Apple silicon Macs with one, two, or more fans.
func defaultPresets() -> [String: Preset] {
  let sensor = "cpu"
  return bundledDefaultPresets() ?? [
    "balanced": Preset(
      description: "Balanced: quiet at low temperature, active at high temperature",
      sensor: sensor, fans: nil,
      curve: [[45, 2200], [60, 3000], [70, 4000], [80, 5000], [90, 10000]],
      perFan: nil),
    "silent": Preset(
      description: "Silent: keep speeds low",
      sensor: sensor, fans: nil,
      curve: [[55, 1800], [70, 2800], [80, 3600], [90, 10000]],
      perFan: nil),
    "performance": Preset(
      description: "Performance: raise speed earlier",
      sensor: sensor, fans: nil,
      curve: [[40, 2600], [55, 3600], [65, 4600], [75, 10000]],
      perFan: nil),
    "full-blast": Preset(
      description: "Full speed",
      sensor: sensor, fans: nil,
      curve: [[0, 10000]],
      perFan: nil),
  ]
}

func loadPresets() -> [String: Preset] {
  if let data = try? Data(contentsOf: presetsFile),
    let presets = try? JSONDecoder().decode([String: Preset].self, from: data),
    !presets.isEmpty
  {
    return presets
  }
  // Never overwrite a damaged file or silently activate a fallback curve.
  if FileManager.default.fileExists(atPath:presetsFile.path) { return [:] }
  // A fresh app launch has no CLI to create presets.json, so initialize it here.
  let presets = defaultPresets()
  savePresets(presets)
  return presets
}

@discardableResult
func savePresets(_ presets: [String: Preset]) -> Bool {
  do {
    try JSONEncoder().encode(presets).write(to: presetsFile, options: .atomic)
    return true
  } catch { return false }
}

func loadConfig() -> RunningConfig {
  var cfg = RunningConfig()
  guard let data = try? Data(contentsOf: configFile),
    let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { return cfg }
  if let v = obj["active_preset"] as? String { cfg.activePreset = v }
  if let v = obj["sensor"] as? String { cfg.sensor = v }
  if let v = obj["interval"] as? Double { cfg.interval = v }
  if let v = obj["hysteresis_rpm"] as? Double { cfg.hysteresis = v }
  if let v = obj["critical_temp"] as? Double { cfg.criticalTemp = v }
  return cfg
}

/// Initialize the default configuration on first launch while preserving existing user settings and custom presets.
func ensureInitialConfiguration() {
  _ = loadPresets()  // Write built-in presets only when the file is missing
  guard !FileManager.default.fileExists(atPath: configFile.path) else { return }
  let sensor = "cpu"
  let config: [String: Any] = [
    "active_preset": "balanced",
    "sensor": sensor,
    "interval": 2.0,
    "hysteresis_rpm": 80,
    "critical_temp": 95.0,
  ]
  try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
  if let data = try? JSONSerialization.data(
    withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
  {
    try? data.write(to: configFile, options: .atomic)
  }
}

func saveActivePreset(_ name: String) {
  var obj: [String: Any] = [:]
  if let data = try? Data(contentsOf: configFile),
    let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  {
    obj = o
  }
  obj["active_preset"] = name
  try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
  if let data = try? JSONSerialization.data(
    withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
  {
    try? data.write(to: configFile, options: .atomic)
  }
}

// MARK: - Thermal controller

class Controller {
  private(set) var updatingFans = false
  var enabled = false
  var thermal = Thermal(values: [:])
  var catalog = [String]()
  var bar = BarChoice.load()
  var problem: String?
  private var recoveryIssue: String?
  var statusIssue: String? { problem ?? (verifiedAuto ? nil : recoveryIssue) }
  var conflict = false
  var ownsTestMode = false
  var waiting = false
  var heatProtection = false
  #if CHECKS
  var onlyClosed = false
  #else
  // New installs default to the safer split behavior. A saved false value is
  // preserved for users who explicitly want Owlid to control both lid states.
  var onlyClosed = UserDefaults.standard.object(forKey: "onlyClosed") == nil
    ? true : UserDefaults.standard.bool(forKey: "onlyClosed")
  #endif
  var onSample: (() -> Void)?
  var activity: NSObjectProtocol?
  var sensorKeys: [String] = []
  func discover() {
    let all = Thermal(values: temperatures(runSMC(["-temps"]) ?? ""))
    catalog = all.choices

  }
  func sample() {
    guard readableSMCPath != nil else {
      lastFans = []
      expectedFanCount = nil
      thermal = Thermal(values: [:])
      return
    }
    if !fanControlAvailable {
      lastFans = []
      expectedFanCount = nil
      thermal = Thermal(values: temperatures(runSMC(["-temps"]) ?? ""))
      return
    }
    let keys = Set(
      sensorKeys + [bar.sensor]
        + catalog.filter {
          let key = $0.lowercased()
          return key.hasPrefix("tp") || key.hasPrefix("te") || key.hasPrefix("tg")
        })
    let out =
      runSMC(["-sample"] + keys.filter { $0.first == "T" && $0.utf8.count == 4 }.sorted()) ?? ""
    lastFans = readFans(out)
    expectedFanCount = out.split(separator: "\n").first?.split(separator: " ").last.flatMap { Int($0) }
    if verifiedAuto { recoveryIssue = nil }
    thermal = Thermal(values: temperatures(out))

  }
  func lidClosed() -> Bool {lidState() == true}
  func lidState() -> Bool? {
    #if CHECKS
      if simulate { return simulatedLid }
    #endif
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return nil }
    defer { IOObjectRelease(root) }
    return
      (IORegistryEntryCreateCFProperty(
        root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
      as? Bool)
  }
  func stop(_ why: String? = nil) {
    enabled = false
    waiting = false
    problem = why
    recoveryIssue = nil
    let wasControlling = hasPendingRelease
    restoreAll()
    if wasControlling { sample() }
    if let a = activity {
      ProcessInfo.processInfo.endActivity(a)
      activity = nil
    }
  }
  func start() {
    guard !enabled, !hasPendingRelease else { return }
    guard fanControlAvailable, writableSMCPath != nil else {
      stop(L("The fan helper must be installed"))
      return
    }
    problem = nil
    recoveryIssue = nil
    enabled = true
    lastTarget.removeAll()
    tick()
    if enabled && activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: L("Monitor temperature and update fan speed"))
    }
  }
  var lastTarget: [Int: Double] = [:]
  private var stalledSince: [Int: TimeInterval] = [:]
  var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var touched = Set<Int>()
  var presetName = "-"

  // The timer has a short wake-up cadence so a saved interval can take effect
  // without restarting the app. Hardware work still runs only at this value.
  var pollInterval: TimeInterval {
    min(10, max(0.5, loadConfig().interval))
  }

  var lastFans: [FanInfo] = []
  private var expectedFanCount: Int?
  var unownedManual: [FanInfo] {
    lastFans.filter { $0.mode == 1 && !touched.contains($0.id) }
  }
  var manualNames: String {
    unownedManual.map { fanLabel($0.id, lastFans.count) }.joined(separator: "、")
  }

  // Only a user-confirmed action may reset an unowned manual mode.
  // Never add it to touched: a failed recovery must not trigger background writes.
  func recoverManual(_ approved: [FanInfo]) -> Bool {
    guard !updatingFans, !enabled, !hasPendingRelease, !approved.isEmpty else { return false }
    updatingFans = true
    defer { updatingFans = false }
    problem = nil
    sample()
    conflict = otherController()
    guard !conflict else { return false }
    guard completeFanModes, unownedManual.allSatisfy({ current in
      approved.contains { $0.id == current.id && $0.target == current.target && $0.mode == 1 }
    }) else {
      recoveryIssue = L("The fan reading changed. Check other fan-control apps and try again.")
      return false
    }
    for fan in unownedManual {
      let key = modeKey(fan.id)
      guard !otherController(), readNumber(key) == 1,
        let target = readNumber("F\(fan.id)Tg"), abs(target - fan.target) < 1,
        smcWriteRetry(key, 0, attempts: 1), confirmSMC(key, 0)
      else { break }
    }
    sample()
    conflict = otherController()
    guard verifiedAuto && !conflict else {
      recoveryIssue = L("The fan is still in manual mode. Quit other fan-control apps and try again. Restart the Mac if it still fails.")
      return false
    }
    return true
  }

  func ensureManual(_ id: Int) -> Bool {
    let key = modeKey(id)
    guard let mode = readNumber(key) else { return false }
    if mode == 1 { return touched.contains(id) }
    guard mode == 0 else { return false }
    // Track even an acknowledged but not yet visible switch for rollback.
    var timedOut=false
    func uncertainMode() { touched.insert(id);timedOut=true }
    if smcWriteRetry(key, 1, attempts: 2, onTimeout:uncertainMode) {
      touched.insert(id)
      if confirmSMC(key, 1) { return true }
    }
    if timedOut { return false }
    if !ownsTestMode {
      guard readNumber("Ftst") == 0,
        smcWriteRetry("Ftst", 1, attempts: 2, onTimeout:{self.ownsTestMode=true}) else { return false }
      ownsTestMode = true
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 3.2
    while ProcessInfo.processInfo.systemUptime < deadline {
      usleep(100_000)
      if smcWriteRetry(key, 1, attempts: 1, onTimeout:uncertainMode) {
        touched.insert(id)
        if confirmSMC(key, 1) { return true }
      }
      if timedOut { return false }
    }
    return false
  }

  func release(_ id: Int) {
    stalledSince[id]=nil
    guard touched.contains(id) else { return }
    // After a failed acquisition even a read of 0 may predate a pending 1.
    let key = modeKey(id)
    if (lastTarget[id] != nil && readNumber(key) == 0)
      || (smcWriteRetry(key, 0) && confirmSMC(key, 0))
    {
      touched.remove(id)
      lastTarget.removeValue(forKey: id)
    } else {
      problem = L("Could not confirm ") + fanLabel(id,lastFans.count) + L(" returned to automatic control. Retrying")
    }
  }

  func restoreAll() {
    let previous = updatingFans
    updatingFans = true
    defer { updatingFans = previous }
    heatProtection = false
    for id in touched.sorted() { release(id) }
    if ownsTestMode {
      if smcWriteRetry("Ftst", 0) && confirmSMC("Ftst", 0) {
        ownsTestMode = false
      } else {
        problem = L("Check whether the fan control mode was restored")
      }
    }
    lastTarget.removeAll()
  }

  var hasPendingRelease:Bool { !touched.isEmpty || ownsTestMode }
  var completeFanModes: Bool {
    !lastFans.isEmpty && lastFans.map(\.id) == Array(0..<lastFans.count)
      && lastFans.allSatisfy { $0.mode == 0 || $0.mode == 1 }
      && expectedFanCount == lastFans.count
  }
  var verifiedAuto:Bool {
    !enabled && !hasPendingRelease && completeFanModes && lastFans.allSatisfy{$0.mode==0}
  }

  func tick() {
    guard !updatingFans else { return }
    if !fanControlAvailable {
      updatingFans = true
      defer { updatingFans = false; onSample?() }
      sample()
      return
    }
    updatingFans = true
    defer { updatingFans = false; onSample?() }
    let cfg = loadConfig()
    let preset = loadPresets()[cfg.activePreset]?.unified(named:cfg.activePreset)
    presetName = cfg.activePreset
    sensorKeys = [preset?.sensor ?? cfg.sensor]
    sample()
    conflict = otherController()
    guard enabled else {
      if hasPendingRelease {
        restoreAll()
        if !hasPendingRelease { problem=nil; sample() }
      }
      return
    }
    guard !conflict else {
      stop()
      return
    }
    let lid = onlyClosed ? lidState() : true
    waiting = lid != true
    if waiting {
      let hadControl = hasPendingRelease
      restoreAll()
      if hasPendingRelease {
        stop(L("Could not confirm automatic control after opening. Fan control is paused."))
        return
      }
      if hadControl { sample() }
      if !unownedManual.isEmpty || !completeFanModes {
        stop()
        return
      }
      problem = lid == nil ? L("Could not read the lid state. macOS is controlling the fans for now.") : nil
      return
    }
    problem = nil
    guard let p = preset else {
      stop(L("Could not read the active preset. Fan control is paused. Check the preset file or restore the built-in presets."))
      return
    }
    guard !lastFans.isEmpty, let cpu = thermal.read("cpu"),
      completeFanModes, readNumber("FNum") == Double(lastFans.count),
      lastFans.allSatisfy({
        $0.min > 0 && $0.max > $0.min && $0.max < 30000
      }),
      Set(lastFans.map(\.id)).isSuperset(of: touched)
    else {
      stop(L("Temperature or fan readings are abnormal. Fan control stopped."))
      return
    }
    // A confirmed target is no proof the rotor turned. Allow startup from
    // zero, then hand back both sides if either tachometer stays at zero.
    for fan in lastFans {
      if touched.contains(fan.id), fan.mode==1, lastTarget[fan.id] != nil, fan.rpm==0 {
        let now=uptime()
        let since=stalledSince[fan.id] ?? now
        stalledSince[fan.id]=since
        if now-since >= 10 {
          stop(fanLabel(fan.id,lastFans.count) + L(" reported 0 RPM for 10 seconds. Fan control is paused. Check the fan and its readings."))
          return
        }
      } else { stalledSince[fan.id]=nil }
    }
    guard unownedManual.isEmpty else {stop();return}
    guard let plan=FanPlan(p,fans:lastFans,fallback:cfg.sensor),
          let requested=plan.target(thermal) else {
      stop(L("The curve or temperature reading is unavailable. Check the preset and control source."))
      return
    }
    heatProtection = max(cpu, thermal.read("gpu") ?? 0) >= min(95, cfg.criticalTemp)
    func target(_ f:FanInfo)->Double {
      (heatProtection ? f.max : min(f.max,max(f.min,requested))).rounded()
    }
    // Decide once for the pair. Per-fan dead bands can otherwise keep
    // the slower rotor on a stale target after leaving its hardware cap.
    if lastFans.allSatisfy({ f in
      guard f.mode==1,let old=lastTarget[f.id],abs(old-f.target)<2 else{return false}
      let next=target(f)
      return old==next || (next<f.max && abs(next-old)<max(1,min(80,cfg.hysteresis)))
    }) {return}
    for f in lastFans {
      let rpm=Int(target(f))
      if f.mode == 1 && lastTarget[f.id] == Double(rpm) && abs(f.target - Double(rpm)) < 2 {
        continue
      }
      let name = fanLabel(f.id, lastFans.count)
      guard ensureManual(f.id) else {
        stop(name + L(" could not switch to manual mode. Fan control stopped. Check the helper and try again."))
        return
      }
      guard smcWriteRetry("F\(f.id)Tg", rpm),
        confirmSMC("F\(f.id)Tg", rpm, tolerance: 2)
      else {
        stop(name + L(" target speed could not be confirmed. Fan control stopped. Check the helper and try again."))
        return
      }
      lastTarget[f.id] = Double(rpm)
    }
  }
}

// MARK: - Signal handling (self-pipe mode: the signal handler only performs an async-signal-safe write)

private var gTermPipe: [Int32] = [0, 0]

func installTermHandler(onTerm: @escaping () -> Void) -> DispatchSourceRead {
  pipe(&gTermPipe)
  var sa = sigaction()
  sigemptyset(&sa.sa_mask)
  sa.__sigaction_u.__sa_handler = { _ in
    _ = Darwin.write(gTermPipe[1], "x", 1)
  }
  sigaction(SIGTERM, &sa, nil)
  sigaction(SIGINT, &sa, nil)
  let src = DispatchSource.makeReadSource(fileDescriptor: gTermPipe[0], queue: .main)
  src.setEventHandler {
    var buf = [UInt8](repeating: 0, count: 8)
    _ = Darwin.read(gTermPipe[0], &buf, buf.count)
    onTerm()
  }
  src.resume()
  return src
}

// MARK: - App

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  var statusItem: NSStatusItem!
  let controller = Controller()
  var timer: Timer?
  let agentLabel = "local.ethan.LidControl.login"
  let displayItem = NSMenuItem(title: L("Menu bar"), action: nil, keyEquivalent: "")
  let modeInfo = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  let closedItem = NSMenuItem(
    title: L("Use the curve when closed (system automatic when open)"), action: #selector(toggleClosed), keyEquivalent: "")
  @objc func toggleClosed() {
    controller.onlyClosed.toggle()
    UserDefaults.standard.set(controller.onlyClosed, forKey: "onlyClosed")
    controller.tick()
    updateUI()
  }
  func message(_ text: String) {
    let a = NSAlert()
    a.messageText = text
    a.runModal()
  }
  var sigReadSource: DispatchSourceRead?  // Retain it so ARC does not release it

  // Dynamic menu items
  let tempItem = NSMenuItem(title: L("Temperature: -"), action: nil, keyEquivalent: "")
  let fan0Item = NSMenuItem(title: L("Fan 0: -"), action: nil, keyEquivalent: "")
  let fan1Item = NSMenuItem(title: L("Fan 1: -"), action: nil, keyEquivalent: "")
  let presetMenu = NSMenu()
  let toggleItem = NSMenuItem(
    title: L("Enable current preset control"), action: #selector(toggleControl), keyEquivalent: "t")
  let loginItem = NSMenuItem(title: L("Launch at login"), action: #selector(toggleLogin), keyEquivalent: "")
  let installHelperItem = NSMenuItem(
    title: L("Install fan helper…"),
    action: #selector(installSMCFromMenu),
    keyEquivalent: ""
  )
  let lidSleepItem = NSMenuItem(
    title: L("Keep awake with lid closed"), action: #selector(chooseLid(_:)), keyEquivalent: "")
  let sleepAllowedItem=NSMenuItem(title:L("Sleep allowed with lid closed"),action:#selector(chooseLid(_:)),keyEquivalent:"")
  let lidHeading=NSMenuItem(title:L("Lid behavior"),action:nil,keyEquivalent:"")
  @objc func chooseLid(_ item:NSMenuItem) {
    guard !busy else{return}
    updateLidSleepItem()
    guard let value=lidValue else{message(L("Could not read the system sleep state"));return}
    if value != (item === lidSleepItem) {toggleLidSleep()} else {updateUI()}
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange), name: LanguageCenter.changed, object: nil)
    installMainMenu()
    try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
    if fanControlAvailable {
      let legacy = homeDir.appendingPathComponent(".config/fancontrol")
      if ProcessInfo.processInfo.environment["FANCONTROL_CONFIG_DIR"] == nil
        && !FileManager.default.fileExists(atPath: presetsFile.path)
      {
        for dest in [presetsFile, configFile] {
          try? FileManager.default.copyItem(
            at: legacy.appendingPathComponent(dest.lastPathComponent), to: dest)
        }
      }
      ensureInitialConfiguration()
    }
    controller.discover()
    controller.tick()
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.autosaveName = "LidControl.Readings"
    statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    loginItem.state=loginAgentExists() ? .on:.off
    buildDisplayMenu()
    statusItem.button?.target=self
    statusItem.button?.action=#selector(openQuick)
    statusItem.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])

    updateLidSleepItem()
    updateUI()
    glass.restart()
    NotificationCenter.default.addObserver(self, selector: #selector(refreshGlass),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.addObserver(self, selector: #selector(pauseGlass), name: NSWorkspace.screensDidSleepNotification, object: nil)
    workspace.addObserver(self, selector: #selector(wakeGlass), name: NSWorkspace.screensDidWakeNotification, object: nil)
    var elapsed = 0.0
    let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
      guard let self, self.controller.updatingFans == false else { return }
      elapsed += timer.timeInterval
      guard elapsed + 0.001 >= self.controller.pollInterval else { return }
      elapsed = 0
      if SettingsWindowManager.shared.window != nil || self.quick.open == true || self.backlight.enabled == true || self.lidValue == true {self.updateLidSleepItem()}
      self.controller.tick()
      self.updateUI()
    }
    timer = t
    RunLoop.main.add(t, forMode: .common)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(suspendControl), name: NSWorkspace.willSleepNotification,
      object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(resumeControl), name: NSWorkspace.didWakeNotification, object: nil)
    // Handle SIGTERM and SIGINT. SIGKILL cannot be intercepted.
    sigReadSource = installTermHandler { [weak self] in
      self?.cleanupAndExit()
    }

    #if CHECKS
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { runChecks(self) }
    #else
      handleDebugFlags()
      DispatchQueue.main.async { self.offerSystemSetupIfNeeded() }
    #endif
  }
  @objc func languageDidChange() {
    SettingsWindowManager.shared.editing?.language = LanguageCenter.shared.language
    quick.model?.language = LanguageCenter.shared.language
    installMainMenu()
    updateLidSleepItem()
    buildDisplayMenu()
    updateUI()
  }
  @objc func suspendControl() {
    glass.suspend()
    backlight.timer?.invalidate();backlight.restore()
    timer?.fireDate = .distantFuture
    controller.restoreAll()
    if controller.hasPendingRelease {controller.stop(L("Automatic control was not confirmed before sleep. Fan control is paused."))}
  }
  @objc func resumeControl() {
    glass.resume()
    timer?.fireDate = Date().addingTimeInterval(1)
    updateLidSleepItem()
  }

  // MARK: Debug entry point

  func handleDebugFlags() {
    if !CommandLine.arguments.contains("--background") && !CommandLine.arguments.contains("--silent") {
      openSettings()
    #if PREVIEW
    if CommandLine.arguments.contains("--menu") {
      DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
         self.quick.show(self);print(self.quick.panel?.windowNumber ?? 0);fflush(stdout)
      }
    }
    if let raw=ProcessInfo.processInfo.environment["PAGE"],let page=Page(rawValue:raw) {SettingsWindowManager.shared.editing?.page=page}
    if let w=SettingsWindowManager.shared.window {print(w.windowNumber);fflush(stdout)}
    #endif
    }
    if CommandLine.arguments.contains("--diagnose") {
      DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
        print(
          "status", self.statusItem.button?.title ?? "",
          self.statusItem.button?.window?.frame ?? .zero)
        print("window", SettingsWindowManager.shared.window?.windowNumber ?? 0)
        print("sensors", self.controller.catalog.count, "conflict", self.controller.conflict)
        fflush(stdout)
      }
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    showMainWindow()
    return false
  }

  @objc func showMainWindow() {
    quick.dismiss()
    let manager = SettingsWindowManager.shared
    if manager.window != nil { manager.bringForward() }
    else { openSettings() }
  }

  // LSUIElement keeps background launches quiet until the saved preference is known.
  var showsDockIcon: Bool { NSApp.activationPolicy() == .regular }
  var preferredPolicy: NSApplication.ActivationPolicy {
    backlight.prefs.object(forKey:"showDockIcon") as? Bool == false ? .accessory : .regular
  }
  func setDockIcon(_ visible:Bool) {
    guard NSApp.setActivationPolicy(visible ? .regular : .accessory) else {
      message(L("Could not change Dock icon visibility. Reopen Owlid and try again."))
      updateUI()
      return
    }
    backlight.prefs.set(visible,forKey:"showDockIcon")
    updateUI()
    // AppKit may hide the active window when demoting to an accessory.
    DispatchQueue.main.async { SettingsWindowManager.shared.bringForward() }
  }

  private func installMainMenu() {
    let bar = NSMenu()
    func submenu(_ title:String) -> NSMenu {
      let menu = NSMenu(title:title)
      bar.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu = menu
      return menu
    }
    let app = submenu("Owlid")
    app.addItem(withTitle:L("General…"),action:#selector(openGeneral),keyEquivalent:",").target = self
    app.addItem(.separator())
    app.addItem(withTitle:L("Hide Owlid"),action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
    app.addItem(withTitle:L("Quit Owlid"),action:#selector(quitApp),keyEquivalent:"q").target = self
    let edit = submenu(L("Edit"))
    for (title,action,key) in [("Undo","undo:","z"),("Redo","redo:","Z"),("Cut","cut:","x"),
                               ("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
      edit.addItem(withTitle:L(title),action:NSSelectorFromString(action),keyEquivalent:key)
    }
    let windows = submenu(L("Window"))
    windows.addItem(withTitle:L("Open main window"),action:#selector(showMainWindow),keyEquivalent:"").target = self
    windows.addItem(withTitle:L("Minimize"),action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
    windows.addItem(withTitle:L("Close window"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
    NSApp.mainMenu = bar
    NSApp.windowsMenu = windows
  }

  let quick=Quick()
  @objc func openQuick(){quick.show(self)}
  @objc func openDisplay(){SettingsWindowManager.shared.show(controller:controller,page:.display)}
  let backlight=Backlight()
  lazy var glass=LidGlass(prefs:backlight.prefs, lidState:controller.lidState)
  @objc func pauseGlass() { glass.suspend() }
  @objc func wakeGlass() { glass.resume() }
  @objc func refreshGlass() { glass.restart() }
  func setGlass(_ enabled:Bool) {
    glass.setEnabled(enabled)
    updateUI()
  }
  func previewGlass() {
    glass.restart(preview:true)
    updateUI()
  }
  let dimItem=NSMenuItem(title:L("Set internal display brightness to 0 when closed"),action:#selector(toggleDim),keyEquivalent:"")
  var lidValue:Bool?
  var busy=false
  var condensed = false
  func updateUI() {
    let c = controller
    dimItem.state=backlight.enabled ? .on:.off
    dimItem.title=backlight.enabled && lidValue != true ? L("Closed-lid brightness 0 (waiting for wake)"):L("Set internal display brightness to 0 when closed")
    SettingsWindowManager.shared.editing?.update(c)
    quick.sync(c)
    let display = c.bar.effectiveDisplay(fanAvailable: fanControlAvailable)
    let title = c.bar.title(c.thermal, c.lastFans, fanAvailable: fanControlAvailable)
    let button = statusItem.button
    if let w = button?.window, let right = w.screen?.auxiliaryTopRightArea, w.frame.minX > 0,
      w.frame.minX < right.minX
    {
      condensed = true
    }
    button?.title = title
    button?.image =
      display == .owlid || title.isEmpty
      ? owlWordmarkImage(compact: condensed)
      : barImage(title, compact: condensed)
    button?.imagePosition = .imageOnly
    guard fanControlAvailable else {
      button?.toolTip = title.isEmpty ? L("Owlid wordmark") : title
      return
    }
    let key = c.bar.sensor == "off" ? "cpu" : c.bar.sensor
    tempItem.title =
      Thermal.label(key) + "  "
      + c.bar.scale.text(c.thermal.read(key))
    for (index, item) in [fan0Item, fan1Item].enumerated() {
      item.isHidden = index >= c.lastFans.count
      if !item.isHidden {
        let f = c.lastFans[index]
        item.title = fanLabel(f.id, c.lastFans.count) + "  \(Int(f.rpm)) RPM"
        if let target = c.lastTarget[f.id] { item.title += "  →  \(Int(target))" }
      }
    }
    let behavior = fanControlBehavior(enabled:c.enabled, onlyClosed:c.onlyClosed, preset:c.presetName)
    let state = c.statusIssue
      ?? (c.conflict ? L("Another fan app is running · Monitoring only") : (c.enabled ? (c.waiting ? L("Waiting for lid to close") : L("Controlling fans")) :
          (c.unownedManual.isEmpty ? L("Monitoring only") : c.manualNames + L(" remain in manual mode"))))
    modeInfo.title = state + " · " + L("Open lid: ") + behavior.open + " · " + L("Closed lid: ") + behavior.closed
    button?.toolTip =
      ([modeInfo, tempItem, fan0Item, fan1Item].filter { !$0.isHidden }.map(\.title)).joined(
        separator: "\n")
    toggleItem.title = c.enabled ? L("Stop fan control and restore system control") : L("Enable current preset control")
    closedItem.state = c.onlyClosed ? .on : .off
    installHelperItem.isHidden = writableSMCPath != nil
  }
  func menuWillOpen(_ menu: NSMenu) {
    if menu === presetMenu { rebuildPresetMenu() }
    if menu === displayItem.submenu {
      updateLidSleepItem()
      buildDisplayMenu()
    }
    updateUI()
  }

  func rebuildPresetMenu() {
    presetMenu.removeAllItems()
    let cfg = loadConfig()
    for (name, _) in loadPresets().sorted(by: { $0.key < $1.key }) {
      let label = presetLabel(name)
      let item = NSMenuItem(
        title: label,
        action: #selector(applyPreset(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = name
      item.state = (name == cfg.activePreset) ? .on : .off
      presetMenu.addItem(item)
    }
  }

  // MARK: Actions

  @objc func applyPreset(_ sender: NSMenuItem) {
    guard let name = sender.representedObject as? String else { return }
    guard SettingsWindowManager.shared.confirmDiscard() else {return}
    saveActivePreset(name)
    guard loadConfig().activePreset==name else {message(L("Could not switch presets. Current settings were kept."));return}
    controller.lastTarget.removeAll()
    controller.tick()
    updateUI()
  }

  @objc func restoreBuiltinPresets() {
    let alert = NSAlert()
    alert.messageText = L("Restore built-in presets?")
    alert.informativeText = L("This resets the Balanced, Silent, Performance, and Full speed presets and removes custom presets.")
    alert.alertStyle = .warning
    alert.addButton(withTitle: L("Restore"))
    alert.addButton(withTitle: L("Cancel"))
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    guard SettingsWindowManager.shared.confirmDiscard() else{return}
    controller.stop()
    savePresets(defaultPresets())
    saveActivePreset("balanced")
    controller.lastTarget.removeAll()
    controller.tick()
    rebuildPresetMenu()
    SettingsWindowManager.shared.editing?.reload(controller)
    updateUI()
  }

  @objc func openSettings() {
    updateLidSleepItem()
    SettingsWindowManager.shared.show(controller: controller,page:.home)
  }
  @objc func openCurve() {SettingsWindowManager.shared.show(controller: controller,page:.curve)}
  @objc func openGeneral() {SettingsWindowManager.shared.show(controller: controller,page:.general)}

  func restoreSystemFans() {
    // Release only the modes we acquired. Never rewrite a user's saved curves.
    controller.stop()
    controller.sample()
    controller.conflict=otherController()
    updateUI()
  }

  func requestSystemFans() {
    restoreSystemFans()
    _ = resolveManualMode(startAfter: false)
    updateUI()
  }

  func resolveManualMode(startAfter: Bool) -> Bool {
    let c = controller
    guard !c.enabled, !c.hasPendingRelease, !c.conflict else { return false }
    let pending = c.unownedManual
    guard !pending.isEmpty else { return true }
    let names = c.manualNames
    #if CHECKS
    if simulate {
      guard confirmRecovery else { return false }
      return c.recoverManual(pending)
    }
    #endif
    quick.dismiss()
    let alert = NSAlert()
    alert.messageText = names + L(" remain in manual mode")
    alert.informativeText = L("The app that set this state cannot be identified. Quit other fan-control apps first. Recovery removes the current manual target and keeps the saved curve.")
    alert.addButton(withTitle: L(startAfter ? "Restore and enable custom control" : "Restore system automatic"))
    alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertFirstButtonReturn, ensureWritableSMC() else { return false }
    return c.recoverManual(pending)
  }

  @objc func toggleControl() {
    if controller.hasPendingRelease && !controller.enabled { restoreSystemFans();return }
    if controller.enabled {
      restoreSystemFans()
      return
    } else {
      if SettingsWindowManager.shared.editing?.flush()==false {message(L("Fix the invalid fan settings first."));return}
      guard !otherController() else {
        message(L("Quit Macs Fan Control or other FanControl instances before enabling fan control."))
        return
      }
      controller.tick()
      guard resolveManualMode(startAfter: true), ensureWritableSMC() else { updateUI(); return }
      controller.start()
    }
    updateUI()
    if let problem = controller.problem { message(problem) }
  }

  @objc func installSMCFromMenu() {
    _ = ensureWritableSMC()
  }

  @objc func authorizeSystemSetup() {
    guard !busy else { return }
    let alert = NSAlert()
    alert.messageText = L("Complete system setup once")
    alert.informativeText = L("Owlid will install the fan helper and preserve the current closed-lid sleep setting in one macOS administrator authorization. Use Touch ID when macOS offers it. Owlid does not read or store passwords and does not request Screen Recording or Accessibility permission.")
    alert.addButton(withTitle: L("Continue authorization"))
    alert.addButton(withTitle: L("Cancel"))
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    startSystemSetupAuthorization()
  }

  private func offerSystemSetupIfNeeded() {
    guard fanControlAvailable, writableSMCPath == nil,
      !CommandLine.arguments.contains("--background"),
      !CommandLine.arguments.contains("--silent"),
      !UserDefaults.standard.bool(forKey: "systemSetupPromptShown")
    else { return }
    UserDefaults.standard.set(true, forKey: "systemSetupPromptShown")
    let alert = NSAlert()
    alert.messageText = L("Complete Owlid system setup")
    alert.informativeText = L("The restricted fan helper must be installed before the first fan-control session. Owlid installs it in one macOS administrator authorization and preserves the current closed-lid sleep setting. Use Touch ID when available. You can also finish this later in General settings.")
    alert.addButton(withTitle: L("Authorize once"))
    alert.addButton(withTitle: L("Set up later"))
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    startSystemSetupAuthorization()
  }

  private func startSystemSetupAuthorization() {
    guard let sleepDisabled = sleepFlag() else {
      message(L("Could not read the current sleep setting. Authorization did not start."))
      return
    }
    busy = true
    updateLidSleepItem()
    updateUI()
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = installBundledSMCHelperAndPreserveSleep(sleepDisabled)
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.busy = false
        self.updateLidSleepItem()
        self.updateUI()
        if result.success {
          self.controller.discover()
          self.controller.tick()
          self.message(L("One-time system setup is complete"))
        } else {
          self.message(L("System setup did not finish")+"\n\n"+result.message)
        }
      }
    }
  }

  @discardableResult
  func ensureWritableSMC(showIntro: Bool = true) -> Bool {
    if writableSMCPath != nil { return true }
    if showIntro {
      let alert = NSAlert()
      alert.messageText = L("Install fan helper")
      alert.informativeText = L("Changing fan speed requires administrator authorization. The helper can write only fan-related SMC keys.")
      alert.addButton(withTitle: L("Continue"))
      alert.addButton(withTitle: L("Cancel"))
      guard alert.runModal() == .alertFirstButtonReturn else { return false }
    }
    let result = installBundledSMCHelper()
    if result.success {
      updateUI()
      return true
    }
    let alert = NSAlert()
    alert.messageText = L("Fan helper installation failed")
    alert.informativeText = result.message
    alert.alertStyle = .warning
    alert.addButton(withTitle: L("OK"))
    alert.runModal()
    return false
  }

  @objc func toggleLogin() {
    guard !busy else { return }
    let path = homeDir.appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    let enabling = loginItem.state != .on
    busy = true
    loginItem.isEnabled = false
    updateUI()
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      let result = self.setLoginAgent(enabled: enabling, path: path)
      DispatchQueue.main.async {
        self.busy = false
        self.loginItem.isEnabled = true
        self.loginItem.state = self.loginAgentExists() ? .on : .off
        self.updateUI()
        if !result.success {
          self.message(result.message.isEmpty ? L(enabling ? "Could not enable launch at login" : "Could not disable launch at login") : result.message)
        }
      }
    }
  }

  func preferredAppBundlePath() -> String {
    return Bundle.main.bundlePath
  }

  @discardableResult
  func writeLoginAgent(to path: URL) -> Bool {
    let plist: [String: Any] = [
      "Label": agentLabel,
      "ProgramArguments": ["/usr/bin/open", "-g", preferredAppBundlePath(), "--args", "--background"],
      "RunAtLoad": true,
    ]
    guard
      let data = try? PropertyListSerialization.data(
        fromPropertyList: plist,
        format: .xml,
        options: 0
      )
    else { return false }
    do {
      try FileManager.default.createDirectory(
        at: path.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try data.write(to: path, options: .atomic)
      return true
    } catch {
      return false
    }
  }

  func loginAgentExists() -> Bool {
    FileManager.default.fileExists(
      atPath: homeDir.appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist").path)
  }

  func setLoginAgent(enabled: Bool, path: URL) -> (success: Bool, message: String) {
    if enabled {
      guard writeLoginAgent(to: path) else {
        return (false, L("Could not enable launch at login"))
      }
      let result = launchctl(["load", path.path])
      guard result.success else {
        try? FileManager.default.removeItem(at: path)
        return (false, result.message.isEmpty ? L("Could not enable launch at login") : result.message)
      }
      guard loginAgentExists() else {
        return (false, L("Could not enable launch at login"))
      }
      return (true, "")
    }

    guard loginAgentExists() else { return (true, "") }
    let unload = launchctl(["unload", path.path])
    guard unload.success else {
      return (false, unload.message.isEmpty ? L("Could not disable launch at login") : unload.message)
    }
    do {
      try FileManager.default.removeItem(at: path)
    } catch {
      return (false, L("Could not disable launch at login"))
    }
    guard !loginAgentExists() else {
      return (false, L("Could not disable launch at login"))
    }
    return (true, "")
  }

  @discardableResult
  func launchctl(_ args: [String]) -> (success: Bool, message: String) {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    do {
      try p.run()
    } catch {
      return (false, error.localizedDescription)
    }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (
      p.terminationStatus == 0,
      String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  @objc func quitApp() {
    guard SettingsWindowManager.shared.confirmDiscard() else{return}
    cleanupAndExit()
  }

  func sleepFlag() -> Bool? {
    guard let result=runBounded("/usr/bin/pmset",["-g"],timeout:1.5),result.status==0 else {return nil}
    let s=result.output
    return Self.parseSleepFlag(s)
  }
  static func parseSleepFlag(_ s:String) -> Bool? {
    for line in s.split(separator: "\n") {
      let f = line.split(whereSeparator: \.isWhitespace)
      if f.first == "SleepDisabled" {
        return f.count > 1 ? ["0": false, "1": true][String(f[1])] : nil
      }
    }
    return nil
  }
  @objc func toggleLidSleep() {
    guard !busy else{return}
    guard let current = sleepFlag() else {
      message(L("Could not read the system sleep state"))
      return
    }
    busy=true;updateLidSleepItem();updateUI()
    let nextValue = current ? "0" : "1"
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = authorizedPMSet(
        ["-a", "disablesleep", nextValue],
        operation: L("change the closed-lid sleep setting"),
        fallback: L("Authorization was cancelled or the sleep setting did not take effect")
      )
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.busy=false
        self.updateLidSleepItem()
        self.updateUI()
        if !result.success || self.sleepFlag() != !current {
          self.message(result.message.isEmpty ? L("Authorization was cancelled or the sleep setting did not take effect") : result.message)
        }
      }
    }
  }
  func updateLidSleepItem() {
    let flag = sleepFlag()
    lidValue=flag
    backlight.schedule(self)
    lidHeading.title=busy ? L("Waiting for authorization…") : (flag == nil ? L("Could not read the sleep state") : L("Lid behavior  ·  Battery and power"))
    closedItem.title=L("Use the curve when closed (system automatic when open)")
    sleepAllowedItem.title=L("Sleep allowed with lid closed")
    lidSleepItem.title=L("Keep awake with lid closed")
    for item in [lidSleepItem,sleepAllowedItem]{item.action=busy ? nil:#selector(chooseLid(_:))}
    sleepAllowedItem.state=flag == false ? .on:.off
    lidSleepItem.state = flag == true ? .on : .off
  }

  func cleanupAndExit() {
    controller.stop()
    if !controller.touched.isEmpty || controller.ownsTestMode {
      message(L("Automatic fan control was not confirmed. The app will keep retrying. Check the fan helper."))
      timer?.fireDate = Date()
      return
    }
    NSApplication.shared.terminate(nil)
  }

  func applicationWillTerminate(_ notification: Notification) {
    glass.suspend()
    backlight.timer?.invalidate();backlight.restore()
    controller.restoreAll()
  }
}

@main
final class FanControlApp {
  static func main() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(delegate.preferredPolicy)
    app.run()
  }
}
