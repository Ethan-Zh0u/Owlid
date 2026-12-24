//
//  FanControl.swift
//  FanControl - MacBook 菜单栏风扇曲线控制
//
//  对标 Macs Fan Control Pro: 温度->转速曲线 + 预设保存/切换 + GUI 设置
//  后端读取 App 内置 smc；写操作使用安装到系统受保护目录的 setuid root 副本。
//  首次启动复制旧版配置，之后独立保存。
//

import Cocoa
import Foundation
import IOKit

// MARK: - 路径

let homeDir = FileManager.default.homeDirectoryForCurrentUser
// 测试/诊断时可用 FANCONTROL_CONFIG_DIR 覆盖；正常用户始终用 ~/Library/Application Support/LidControl。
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
  (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "开发版"

let privilegedSMCPath = "/Library/PrivilegedHelperTools/io.github.gmaxio.fancontrol.smc"

let bundledSMC = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(
  "smc")
var readableSMCPath: String? { isPro ? bundledSMC?.path : nil }

func isSetuidRoot(_ path: String) -> Bool {
  guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
    let owner = attrs[.ownerAccountID] as? NSNumber,
    let permissions = attrs[.posixPermissions] as? NSNumber
  else { return false }
  return attrs[.type] as? FileAttributeType == .typeRegular && owner.intValue == 0
    && permissions.intValue & 0o4022 == 0o4000 && FileManager.default.isExecutableFile(atPath:path)
}

/// SMC 写入只能走 root 拥有且带 setuid 位的受信任副本。
var writableSMCPath: String? {
  #if CHECKS
    if simulate { return "/mock-only" }
  #endif
  return isPro && isSetuidRoot(privilegedSMCPath) ? privilegedSMCPath : nil
}

// MARK: - 配置模型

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
  let mode: Int?  // 0=自动 1=手动
}

// MARK: - SMC 调用

struct SMCExecution {
  let output: String
  let status: Int32
}

func executeSMC(_ args: [String]) -> SMCExecution? {
  #if CHECKS
    if simulate { return fakeSMC(args) }
    precondition(args.first != "-w")
  #endif
  guard isPro else { return nil }
  let isWrite = args.first == "-w"
  guard let executable = isWrite ? writableSMCPath : readableSMCPath else { return nil }
  return runBounded(executable,args,timeout:args.first == "-temps" ? 4 : 1.5)
}

// A stalled pipe must not indefinitely block the fan timer or sleep cleanup.
// Drain concurrently so even a sensor list larger than a pipe can complete.
private final class PipeResult: @unchecked Sendable {
  var data = Data() // written once, read only after the group completes
}
func runBounded(_ executable:String,_ args:[String],timeout:TimeInterval) -> SMCExecution? {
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
    return SMCExecution(output:"读取或写入超时",status:-1)
  }
  return SMCExecution(output:String(decoding:result.data,as:UTF8.self),status:p.terminationStatus)
}

@discardableResult
func runSMC(_ args: [String]) -> String? {
  guard let result = executeSMC(args), result.status == 0 else { return nil }
  return result.output
}

func smcProblemDescription() -> String? {
  guard readableSMCPath != nil else {
    return "缺少 SMC 组件。请重新安装完整分发包，或点击“安装控制组件”。"
  }
  guard let result = executeSMC(["-f"]) else {
    return "SMC 组件无法启动。"
  }
  guard result.status == 0 else {
    let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    return detail.isEmpty ? "SMC 组件无法读取本机硬件。" : detail
  }
  if !result.output.contains("风扇 0:") && !result.output.contains("风扇 1:") {
    return "没有从 SMC 读取到风扇。本机可能没有风扇，或当前系统版本不支持该接口。"
  }
  return nil
}

/// 从 App Resources 安装经过约束的 SMC 写入助手。
/// 管理员授权由 macOS 标准密码框完成；密码不会传入本应用。
func installBundledSMCHelper() -> (success: Bool, message: String) {
  guard isPro, let source = bundledSMC else {
    return (false, "当前 App 不包含 SMC 组件，请使用完整安装包重新安装。")
  }
  let script = """
    on run argv
        set sourcePath to item 1 of argv
        set targetPath to item 2 of argv
        set installCommand to "/usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools && " & ¬
            "/usr/bin/install -o root -g wheel -m 4755 " & quoted form of sourcePath & " " & quoted form of targetPath
        do shell script installCommand with administrator privileges
    end run
    """
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
  p.arguments = ["-e", script, source.path, privilegedSMCPath]
  let pipe = Pipe()
  p.standardOutput = pipe
  p.standardError = pipe
  do {
    try p.run()
  } catch {
    return (false, "无法打开系统授权窗口：\(error.localizedDescription)")
  }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  guard p.terminationStatus == 0, isSetuidRoot(privilegedSMCPath) else {
    let detail = String(data: data, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (false, detail?.isEmpty == false ? detail! : "授权被取消，或组件安装失败。")
  }
  return (true, "控制组件已安装。")
}

/// 在一次 macOS 管理员授权中安装风扇助手，并保留当前的合盖睡眠设置。
/// Touch ID 是否可用由 macOS 的授权代理决定，应用不会读取或保存密码。
func installBundledSMCHelperAndPreserveSleep(_ sleepDisabled: Bool) -> (success: Bool, message: String) {
  guard isPro, let source = bundledSMC else {
    return (false, "当前 App 不包含 SMC 组件，请使用完整安装包重新安装。")
  }
  let sleepFlag = sleepDisabled ? "1" : "0"
  let script = """
    on run argv
        set sourcePath to item 1 of argv
        set targetPath to item 2 of argv
        set sleepFlag to item 3 of argv
        set installCommand to "/usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools && " & ¬
            "/usr/bin/install -o root -g wheel -m 4755 " & quoted form of sourcePath & " " & quoted form of targetPath & " && " & ¬
            "/usr/bin/pmset -a disablesleep " & sleepFlag
        do shell script installCommand with administrator privileges
    end run
    """
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
  p.arguments = ["-e", script, source.path, privilegedSMCPath, sleepFlag]
  let pipe = Pipe()
  p.standardOutput = pipe
  p.standardError = pipe
  do {
    try p.run()
  } catch {
    return (false, "无法打开系统授权窗口：\(error.localizedDescription)")
  }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  guard p.terminationStatus == 0, isSetuidRoot(privilegedSMCPath) else {
    let detail = String(data: data, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (false, detail?.isEmpty == false ? detail! : "授权被取消，或系统设置未完成。")
  }
  return (true, "系统设置已完成。")
}

func readNumber(_ key: String) -> Double? {
  guard let out = runSMC(["-r", key]) else { return nil }
  guard let m = out.range(of: #"^-?\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
  return Double(out[m])
}

// MARK: - 风扇模式键与 Apple Silicon 解锁 (参考 stats)

var modeKeyCache: [Int: String] = [:]

/// Intel 用 F{id}Md; Apple Silicon 探测小写 F{id}md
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
  let pattern = #"风扇 (\d+): 当前=([\d.]+) RPM 最小=([\d.]+) 最大=([\d.]+) 目标=([\d.]+)"#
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

// MARK: - 曲线插值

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

// MARK: - 配置读写

/// App bundle 内置的 DefaultPresets.json（分发包中的第一优先级保底）。
func bundledDefaultPresets() -> [String: Preset]? {
  guard let url = Bundle.main.url(forResource: "DefaultPresets", withExtension: "json"),
    let data = try? Data(contentsOf: url),
    var presets = try? JSONDecoder().decode([String: Preset].self, from: data),
    !presets.isEmpty
  else { return nil }
  for name in Array(presets.keys) { presets[name]?.sensor = "cpu" }
  return presets
}

/// 新机器的代码级第二保底。目标转速会自动钳制到每台机器实际的 min/max，
/// 所以同一组预设能安全用于 Intel 和 Apple Silicon、1/2/多风扇机型。
func defaultPresets() -> [String: Preset] {
  let sensor = "cpu"
  return bundledDefaultPresets() ?? [
    "balanced": Preset(
      description: "均衡：低温安静，高温积极",
      sensor: sensor, fans: nil,
      curve: [[45, 2200], [60, 3000], [70, 4000], [80, 5000], [90, 10000]],
      perFan: nil),
    "silent": Preset(
      description: "静音优先：尽量低转",
      sensor: sensor, fans: nil,
      curve: [[55, 1800], [70, 2800], [80, 3600], [90, 10000]],
      perFan: nil),
    "performance": Preset(
      description: "性能优先：提前提高转速",
      sensor: sensor, fans: nil,
      curve: [[40, 2600], [55, 3600], [65, 4600], [75, 10000]],
      perFan: nil),
    "full-blast": Preset(
      description: "全速运转",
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
  // 新安装直接打开 App 时并没有 CLI 替它创建 presets.json；在这里自举。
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

/// 首次启动自举默认配置文件；保留已有用户配置，不覆盖自定义预设。
func ensureInitialConfiguration() {
  _ = loadPresets()  // 仅在文件缺失时写入内置预设
  guard !FileManager.default.fileExists(atPath: configFile.path) else { return }
  let sensor = "cpu"
  let config: [String: Any] = [
    "active_preset": "balanced",
    "sensor": sensor,
    "interval": 2.0,
    "hysteresis_rpm": 80,
    "critical_temp": 95.0,
    "restore_auto_on_exit": true,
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

// MARK: - 温控器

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
    guard isPro else { return }
    let all = Thermal(values: temperatures(runSMC(["-temps"]) ?? ""))
    catalog = all.choices

  }
  func sample() {
    guard isPro else { return }
    let keys = Set(
      sensorKeys + [bar.sensor]
        + catalog.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") || $0.hasPrefix("Tg") })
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
    guard isPro, writableSMCPath != nil else {
      stop("需要安装控制组件")
      return
    }
    problem = nil
    recoveryIssue = nil
    enabled = true
    lastTarget.removeAll()
    tick()
    if enabled && activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "监测温度并更新风扇转速")
    }
  }
  var lastTarget: [Int: Double] = [:]
  private var stalledSince: [Int: TimeInterval] = [:]
  var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var touched = Set<Int>()
  var presetName = "-"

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
      recoveryIssue = "风扇读数已变化，请检查其他调速工具后重试。"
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
      recoveryIssue = "风扇仍在手动模式。请退出其他调速工具后重试，仍失败请重启 Mac。"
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
      problem = "未能确认\(fanLabel(id,lastFans.count))恢复自动，正在重试"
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
        problem = "请检查风扇控制模式是否恢复"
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
    guard isPro, !updatingFans else { return }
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
        stop("开盖后未能确认风扇恢复自动，已暂停调速")
        return
      }
      if hadControl { sample() }
      if !unownedManual.isEmpty || !completeFanModes {
        stop()
        return
      }
      problem = lid == nil ? "无法读取上盖状态，风扇暂由系统控制" : nil
      return
    }
    problem = nil
    guard let p = preset else {
      stop("无法读取当前预设，已暂停调速。请检查预设文件或恢复内置预设。")
      return
    }
    guard !lastFans.isEmpty, let cpu = thermal.read("cpu"),
      completeFanModes, readNumber("FNum") == Double(lastFans.count),
      lastFans.allSatisfy({
        $0.min > 0 && $0.max > $0.min && $0.max < 30000
      }),
      Set(lastFans.map(\.id)).isSuperset(of: touched)
    else {
      stop("温度或风扇读数异常，已停止调速")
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
          stop("\(fanLabel(fan.id,lastFans.count))持续 10 秒读到 0 RPM，已暂停调速。请检查风扇和读数。")
          return
        }
      } else { stalledSince[fan.id]=nil }
    }
    guard unownedManual.isEmpty else {stop();return}
    guard let plan=FanPlan(p,fans:lastFans,fallback:cfg.sensor),
          let requested=plan.target(thermal) else {
      stop("曲线或温度读数不可用，请检查预设和调速依据")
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
        stop("\(name)未能切换到手动模式，已停止调速。请检查控制组件后重试。")
        return
      }
      guard smcWriteRetry("F\(f.id)Tg", rpm),
        confirmSMC("F\(f.id)Tg", rpm, tolerance: 2)
      else {
        stop("\(name)目标转速未能确认，已停止调速。请检查控制组件后重试。")
        return
      }
      lastTarget[f.id] = Double(rpm)
    }
  }
}

// MARK: - 信号处理 (self-pipe 模式: 信号处理器只做 async-signal-safe 的 write)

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
  let displayItem = NSMenuItem(title: "菜单栏显示", action: nil, keyEquivalent: "")
  let modeInfo = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  let closedItem = NSMenuItem(
    title: "合盖时按曲线自动控温（开盖系统自动）", action: #selector(toggleClosed), keyEquivalent: "")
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
  var sigReadSource: DispatchSourceRead?  // 持有, 防止 ARC 释放

  // 动态菜单项
  let tempItem = NSMenuItem(title: "温度: -", action: nil, keyEquivalent: "")
  let fan0Item = NSMenuItem(title: "风扇 0: -", action: nil, keyEquivalent: "")
  let fan1Item = NSMenuItem(title: "风扇 1: -", action: nil, keyEquivalent: "")
  let presetMenu = NSMenu()
  let toggleItem = NSMenuItem(
    title: "启用当前预设调速", action: #selector(toggleControl), keyEquivalent: "t")
  let loginItem = NSMenuItem(title: "登录时启动", action: #selector(toggleLogin), keyEquivalent: "")
  let installHelperItem = NSMenuItem(
    title: "安装控制组件…",
    action: #selector(installSMCFromMenu),
    keyEquivalent: ""
  )
  let lidSleepItem = NSMenuItem(
    title: "合盖保持唤醒", action: #selector(chooseLid(_:)), keyEquivalent: "")
  let sleepAllowedItem=NSMenuItem(title:"合盖允许睡眠",action:#selector(chooseLid(_:)),keyEquivalent:"")
  let lidHeading=NSMenuItem(title:"合盖行为",action:nil,keyEquivalent:"")
  @objc func chooseLid(_ item:NSMenuItem) {
    guard !busy else{return}
    updateLidSleepItem()
    guard let value=lidValue else{message("无法读取系统睡眠状态");return}
    if value != (item === lidSleepItem) {toggleLidSleep()} else {updateUI()}
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    installMainMenu()
    if isPro {
      try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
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
      controller.discover()
      controller.tick()
    }
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.autosaveName = "LidControl.Readings"
    statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    loginItem.state=loginAgentExists() ? .on:.off
    #if CHECKS
    if isPro {buildDisplayMenu()}
    #endif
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
    var poll=0
    let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
      guard self?.controller.updatingFans == false else { return }
      poll+=1
      if poll%3==0 && (SettingsWindowManager.shared.window != nil || self?.quick.open == true || self?.backlight.enabled==true || self?.lidValue==true) {self?.updateLidSleepItem()}
      self?.controller.tick()
      self?.updateUI()
    }
    timer = t
    RunLoop.main.add(t, forMode: .common)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(suspendControl), name: NSWorkspace.willSleepNotification,
      object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(resumeControl), name: NSWorkspace.didWakeNotification, object: nil)
    // 处理 SIGTERM 与 SIGINT，SIGKILL 无法拦截。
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
  @objc func suspendControl() {
    glass.suspend()
    backlight.timer?.invalidate();backlight.restore()
    timer?.fireDate = .distantFuture
    controller.restoreAll()
    if controller.hasPendingRelease {controller.stop("睡眠前未能确认恢复自动，已暂停调速")}
  }
  @objc func resumeControl() {
    glass.resume()
    timer?.fireDate = Date().addingTimeInterval(1)
    updateLidSleepItem()
  }

  // MARK: 调试入口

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
      message("未能更改 Dock 图标显示，请重新打开 Owlid 后再试。")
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
    app.addItem(withTitle:"通用设置…",action:#selector(openGeneral),keyEquivalent:",").target = self
    app.addItem(.separator())
    app.addItem(withTitle:"隐藏 Owlid",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
    app.addItem(withTitle:"退出 Owlid",action:#selector(quitApp),keyEquivalent:"q").target = self
    let edit = submenu("编辑")
    for (title,action,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),
                               ("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
      edit.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
    }
    let windows = submenu("窗口")
    windows.addItem(withTitle:"打开主界面",action:#selector(showMainWindow),keyEquivalent:"").target = self
    windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
    windows.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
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
  let dimItem=NSMenuItem(title:"合盖时内屏亮度调至 0",action:#selector(toggleDim),keyEquivalent:"")
  var lidValue:Bool?
  var busy=false
  var condensed = false
  func updateUI() {
    let c = controller
    dimItem.state=backlight.enabled ? .on:.off
    dimItem.title=backlight.enabled && lidValue != true ? "合盖亮度调至 0（等待保持唤醒）":"合盖时内屏亮度调至 0"
    SettingsWindowManager.shared.editing?.update(c)
    quick.sync(c)
    let title = isPro ? c.bar.title(c.thermal, c.lastFans) : ""
    let button = statusItem.button
    if let w = button?.window, let right = w.screen?.auxiliaryTopRightArea, w.frame.minX > 0,
      w.frame.minX < right.minX
    {
      condensed = true
    }
    button?.title = title
    button?.image =
      title.isEmpty
      ? NSImage(
        systemSymbolName: lidSleepItem.state == .on ? "sun.max.fill" : "laptopcomputer",
        accessibilityDescription: "合盖不睡眠") : barImage(title, compact: condensed)
    button?.imagePosition = .imageOnly
    guard isPro else { return }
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
      ?? (c.conflict ? "其他风扇应用正在运行 · 仅监测" : (c.enabled ? (c.waiting ? "等待合盖" : "正在调速") :
          (c.unownedManual.isEmpty ? "仅监测" : "\(c.manualNames)仍处于手动模式")))
    modeInfo.title = "\(state) · 开盖：\(behavior.open) · 合盖：\(behavior.closed)"
    button?.toolTip =
      ([modeInfo, tempItem, fan0Item, fan1Item].filter { !$0.isHidden }.map(\.title)).joined(
        separator: "\n")
    toggleItem.title = c.enabled ? "停止调速并恢复系统控制" : "启用当前预设调速"
    closedItem.state = c.onlyClosed ? .on : .off
    installHelperItem.isHidden = writableSMCPath != nil
  }
  func menuWillOpen(_ menu: NSMenu) {
    if menu === presetMenu { rebuildPresetMenu() }
    if menu === displayItem.submenu {
      updateLidSleepItem()
      if isPro { buildDisplayMenu() }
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

  // MARK: 动作

  @objc func applyPreset(_ sender: NSMenuItem) {
    guard let name = sender.representedObject as? String else { return }
    guard SettingsWindowManager.shared.confirmDiscard() else {return}
    saveActivePreset(name)
    guard loadConfig().activePreset==name else {message("无法切换预设，已保留当前设置");return}
    controller.lastTarget.removeAll()
    controller.tick()
    updateUI()
  }

  @objc func restoreBuiltinPresets() {
    let alert = NSAlert()
    alert.messageText = "恢复内置预设？"
    alert.informativeText = "将重置均衡、静音、性能和全速预设，并移除自定义预设。"
    alert.alertStyle = .warning
    alert.addButton(withTitle: "恢复")
    alert.addButton(withTitle: "取消")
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
    alert.messageText = "\(names)仍处于手动模式"
    alert.informativeText = "无法确认是哪款软件设置的。请先退出其他调速工具。恢复后将解除当前手动转速，保留已保存的曲线。"
    alert.addButton(withTitle: startAfter ? "恢复并启用自定义" : "恢复系统自动")
    alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertFirstButtonReturn, ensureWritableSMC() else { return false }
    return c.recoverManual(pending)
  }

  @objc func toggleControl() {
    if controller.hasPendingRelease && !controller.enabled { restoreSystemFans();return }
    if controller.enabled {
      restoreSystemFans()
      return
    } else {
      if SettingsWindowManager.shared.editing?.flush()==false {message("请先修正无效的风扇设置。");return}
      guard !otherController() else {
        message("请先退出 Macs Fan Control 或其他 FanControl 实例，再启用调速。")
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
    alert.messageText = "一次性完成系统设置"
    alert.informativeText = "Owlid 将在一次 macOS 管理员授权中安装风扇控制组件，并保留当前的合盖睡眠设置。若系统提供 Touch ID，可直接使用指纹确认。Owlid 不会读取或保存密码，也不会申请录屏或辅助功能权限。"
    alert.addButton(withTitle: "继续授权")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    startSystemSetupAuthorization()
  }

  private func offerSystemSetupIfNeeded() {
    guard isPro, writableSMCPath == nil,
      !CommandLine.arguments.contains("--background"),
      !CommandLine.arguments.contains("--silent"),
      !UserDefaults.standard.bool(forKey: "systemSetupPromptShown")
    else { return }
    UserDefaults.standard.set(true, forKey: "systemSetupPromptShown")
    let alert = NSAlert()
    alert.messageText = "完成 Owlid 系统设置"
    alert.informativeText = "首次使用风扇控制前，需要安装受限控制组件。Owlid 会在一次 macOS 管理员授权中安装组件，并保留当前的合盖睡眠设置。若系统提供 Touch ID，可使用指纹确认。你也可以稍后在「通用设置」中完成。"
    alert.addButton(withTitle: "一次性授权")
    alert.addButton(withTitle: "稍后设置")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    startSystemSetupAuthorization()
  }

  private func startSystemSetupAuthorization() {
    guard let sleepDisabled = sleepFlag() else {
      message("无法读取当前睡眠设置，未开始授权")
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
          self.message("一次性系统设置已完成")
        } else {
          self.message("系统设置未完成\n\n\(result.message)")
        }
      }
    }
  }

  @discardableResult
  func ensureWritableSMC(showIntro: Bool = true) -> Bool {
    if writableSMCPath != nil { return true }
    if showIntro {
      let alert = NSAlert()
      alert.messageText = "安装控制组件"
      alert.informativeText = "更改风扇转速需要管理员授权；组件只允许写入风扇相关的 SMC 键。"
      alert.addButton(withTitle: "继续")
      alert.addButton(withTitle: "取消")
      guard alert.runModal() == .alertFirstButtonReturn else { return false }
    }
    let result = installBundledSMCHelper()
    if result.success {
      updateUI()
      return true
    }
    let alert = NSAlert()
    alert.messageText = "控制组件安装失败"
    alert.informativeText = result.message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "好")
    alert.runModal()
    return false
  }

  @objc func toggleLogin() {
    defer {loginItem.state=loginAgentExists() ? .on:.off;updateUI()}
    let path = homeDir.appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    if loginItem.state == .on {
      launchctl(["unload", path.path])
      try? FileManager.default.removeItem(at: path)
      loginItem.state = .off
    } else {
      guard writeLoginAgent(to: path) else { return }
      launchctl(["load", path.path])
      loginItem.state = .on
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

  func launchctl(_ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = args
    try? p.run()
    p.waitUntilExit()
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
      message("读取系统睡眠状态失败")
      return
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = [
      "-e",
      "do shell script \"/usr/bin/pmset -a disablesleep \(current ? 0:1)\" with administrator privileges",
    ]
    busy=true;updateLidSleepItem();updateUI()
    p.terminationHandler = { [weak self] proc in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.busy=false
        
        self.updateLidSleepItem()
        self.updateUI()
        if proc.terminationStatus != 0 || self.sleepFlag() != !current {
          self.message("授权已取消或睡眠设置未生效")
        }
      }
    }
    do { try p.run() } catch {
      busy=false;updateLidSleepItem();updateUI()
      message("无法请求系统授权")
    }
  }
  func updateLidSleepItem() {
    let flag = sleepFlag()
    lidValue=flag
    backlight.schedule(self)
    lidHeading.title=busy ? "正在等待授权…" : (flag == nil ? "无法读取睡眠状态" : "合盖行为  ·  电池与接电")
    for item in [lidSleepItem,sleepAllowedItem]{item.action=busy ? nil:#selector(chooseLid(_:))}
    sleepAllowedItem.state=flag == false ? .on:.off
    lidSleepItem.state = flag == true ? .on : .off
  }

  func cleanupAndExit() {
    controller.stop()
    if !controller.touched.isEmpty || controller.ownsTestMode {
      message("未能确认风扇已恢复自动控制。应用将继续重试，请检查控制组件。")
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
