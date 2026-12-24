import AppKit

struct HardwareProfile: Equatable {
  let machineName: String?
  let modelIdentifier: String?

  init(machineName: String? = nil, modelIdentifier: String? = nil) {
    self.machineName = machineName
    self.modelIdentifier = modelIdentifier
  }

  var displayName: String? {
    let name = machineName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    let identifier = modelIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if name.contains("macbook air") || identifier.hasPrefix("macbookair") {
      return "MacBook Air"
    }
    if name.contains("neo") || identifier.contains("neo") {
      return "MacBook Neo"
    }
    if name.hasPrefix("macbook pro") || identifier.hasPrefix("macbookpro") {
      return "MacBook Pro"
    }
    return nil
  }

  // Fan control is deliberately opt-in for the MacBook Pro family. Air and
  // Neo devices stay in the lid-only mode even if a future SMC interface
  // exposes partial or misleading fan data for them.
  var supportsFanControl: Bool {
    displayName == "MacBook Pro"
  }

  static func fromSystemProfilerData(_ data: Data) -> Self {
    guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let row = (info["SPHardwareDataType"] as? [[String: Any]])?.first
    else { return Self() }
    return Self(
      machineName: row["machine_name"] as? String,
      modelIdentifier: row["machine_model"] as? String)
  }

  static func detect() -> Self {
    #if CHECKS && MOCK_AIR
      return Self(machineName: "MacBook Air", modelIdentifier: "MacBookAir10,1")
    #elseif CHECKS && MOCK_HARDWARE
      return Self(machineName: "MacBook Pro", modelIdentifier: "MacBookPro18,3")
    #elseif arch(arm64)
      let process = Process()
      let output = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
      process.arguments = ["-json", "SPHardwareDataType"]
      process.standardOutput = output
      do { try process.run() } catch { return Self() }
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { return Self() }
      return Self.fromSystemProfilerData(data)
    #else
      return Self()
    #endif
  }
}

let hardwareProfile = HardwareProfile.detect()
let fanControlAvailable = hardwareProfile.supportsFanControl

func otherController() -> Bool {
  #if CHECKS
    if simulate { return mockConflict }
  #endif
  return ["com.crystalidea.macsfancontrol", "io.github.gmaxio.fancontrol"].contains {
    !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
  }
}

func fanLabel(_ id: Int, _ count: Int) -> String {
  if count == 1 { return L("Built-in fan") }
  return id == 0 ? L("Left fan") : L("Right fan")
}

func temperatures(_ text: String) -> [String: Double] {
  var result = [String: Double]()
  for row in text.split(separator: "\n") {
    let fields = row.split(whereSeparator: \.isWhitespace)
    guard fields.count >= 3, fields[0].first == "T", fields[0].utf8.count == 4,
      fields[1] == "[flt" || fields[1] == "[sp78]",
      let value = Double(fields.last!), (5...130).contains(value)
    else { continue }
    result[String(fields[0])] = value
  }
  return result
}

struct Thermal {
  let values: [String: Double]
  var cpu: [Double] {
    values.compactMap { k, v in
      let key = k.lowercased()
      return (key.hasPrefix("tp") || key.hasPrefix("te")) && v >= 10 ? v : nil
    }
  }
  var gpu: [Double] {
    values.compactMap { k, v in k.lowercased().hasPrefix("tg") && v >= 10 ? v : nil }
  }
  func read(_ key: String) -> Double? {
    switch key {
    case "cpu": return cpu.max()
    case "mean":
      let a = cpu
      return a.isEmpty ? nil : a.reduce(0, +) / Double(a.count)
    case "gpu": return gpu.max()
    default: return values[key]
    }
  }
  static func label(_ key: String) -> String {
    switch key {
    case "cpu": return L("CPU maximum")
    case "mean": return L("CPU average")
    case "gpu": return L("GPU maximum")
    case "off": return L("Hide temperature")
    default:
      let group = [
        "tp": L("CPU performance cores"),
        "te": L("CPU efficiency cores"),
        "tg": L("GPU"),
        "tb": L("Battery")
      ][String(key.prefix(2)).lowercased()]
      return group.map { "\($0) · \(key)" } ?? (L("Other · ") + String(key.prefix(2)))
    }
  }
  var choices: [String] {
    ["cpu", "mean", "gpu"].filter { read($0) != nil } + values.keys.sorted()
  }
}

func presetLabel(_ key:String)->String {
  let label = ["balanced":"Balanced (Recommended)","silent":"Silent","performance":"Performance","full-blast":"Full speed"][key] ?? key
  return L(label)
}

enum BarDisplay: String, Codable, CaseIterable, Hashable {
  case readings
  case temperature
  case fanSpeed
  case owlid

  static func options(fanAvailable: Bool) -> [BarDisplay] {
    fanAvailable ? [.readings, .temperature, .fanSpeed, .owlid] : [.temperature, .owlid]
  }

  func label() -> String {
    switch self {
    case .readings: return L("Temperature and fan speed")
    case .temperature: return L("Temperature only")
    case .fanSpeed: return L("Fan speed only")
    case .owlid: return L("Owlid wordmark")
    }
  }
}

/// Explain both lid states in the same order everywhere in the UI.
/// `enabled` describes whether Owlid is currently applying the selected curve.
func fanControlBehavior(enabled:Bool, onlyClosed:Bool, preset:String) -> (open:String, closed:String) {
  let curveKey = "\(presetLabel(preset)) curve control"
  let curve = L(curveKey)
  if enabled {
    return onlyClosed ? (L("macOS system thermal control"), curve) : (curve, curve)
  }
  return onlyClosed
    ? (L("macOS system thermal control"), L("Enable custom control to use ") + curve)
    : (L("macOS system thermal control"), L("Enable custom control to use ") + curve)
}

enum Scale:String, Codable, CaseIterable {
  case celsius, fahrenheit
  var symbol:String { self == .celsius ? "°C" : "°F" }
  var label:String { self == .celsius ? L("Celsius °C") : L("Fahrenheit °F") }
  func show(_ value:Double)->Double { self == .celsius ? value : value*1.8+32 }
  func stored(_ value:Double)->Double { self == .celsius ? value : (value-32)*5/9 }
  func text(_ t:Double?,units:Bool=true)->String {
    (t.map{String(format:"%.1f",show($0))} ?? "—") + (units ? symbol : "")
  }
}

struct BarChoice: Codable, Equatable {
  var scale:Scale = .celsius
  var units=true
  var display: BarDisplay = .readings
  init(){}
  init(from decoder:Decoder) throws {
    let c=try decoder.container(keyedBy:CodingKeys.self)
    sensor=try c.decodeIfPresent(String.self,forKey:.sensor) ?? "cpu"
    fan=try c.decodeIfPresent(String.self,forKey:.fan) ?? "fast"
    scale=try c.decodeIfPresent(Scale.self,forKey:.scale) ?? .celsius
    units=try c.decodeIfPresent(Bool.self,forKey:.units) ?? true
    display=try c.decodeIfPresent(BarDisplay.self,forKey:.display) ?? .readings
  }
  var sensor = "cpu"
  var fan = "fast"
  static var url: URL { configDir.appendingPathComponent("menubar.json") }
  static func load() -> Self {
    guard let data = try? Data(contentsOf: url),
      let choice = try? JSONDecoder().decode(Self.self, from: data)
    else { return Self() }
    return choice
  }
  func save() throws {
    try FileManager.default.createDirectory(
      at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
  }
  func effectiveDisplay(fanAvailable: Bool) -> BarDisplay {
    if fanAvailable { return display }
    return display == .owlid ? .owlid : .temperature
  }
  func title(_ t: Thermal, _ fans: [FanInfo], fanAvailable: Bool) -> String {
    switch effectiveDisplay(fanAvailable: fanAvailable) {
    case .owlid:
      return ""
    case .temperature:
      let key = sensor == "off" ? "cpu" : sensor
      return scale.text(t.read(key), units: units)
    case .fanSpeed:
      return fanText(fans, selected: fan == "off" ? "fast" : fan)
    case .readings:
      return readingsText(t, fans)
    }
  }
  private func readingsText(_ t: Thermal, _ fans: [FanInfo]) -> String {
    var items = [String]()
    if sensor != "off" {
      items.append(scale.text(t.read(sensor), units:units))
    }
    if fan != "off" { items.append(fanText(fans, selected: fan)) }
    return items.joined(separator: "\n")
  }
  private func fanText(_ fans: [FanInfo], selected: String) -> String {
    func rpm(_ id: Int) -> String {
      fans.first(where: { $0.id == id }).map { String(Int($0.rpm)) } ?? "—"
    }
    let suffix=units ? " RPM" : ""
    switch selected {
    case "both": return "\(L("Left"))\(rpm(0)) \(L("Right"))\(rpm(1))" + suffix
    case "fast": return (fans.map(\.rpm).max().map { String(Int($0)) } ?? "—") + suffix
    default: return rpm(Int(selected) ?? -1) + suffix
    }
  }
}

extension AppDelegate {
  func buildDisplayMenu() {
    let c = controller
    let menu = NSMenu()
    func sub(_ dest: NSMenu, _ name: String) -> NSMenu {
      let child = NSMenu()
      dest.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = child
      return child
    }
    let content = sub(menu, L("Menu bar content"))
    let currentDisplay = c.bar.effectiveDisplay(fanAvailable: fanControlAvailable)
    for display in BarDisplay.options(fanAvailable: fanControlAvailable) {
      let item = content.addItem(
        withTitle: display.label(), action: #selector(selectDisplay(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = display.rawValue
      item.state = display == currentDisplay ? .on : .off
    }
    let readings = c.thermal
    func sensorTitle(_ key: String) -> String {
      Thermal.label(key) + "   " + c.bar.scale.text(readings.read(key))
    }
    func option(_ dest: NSMenu, _ text: String, _ key: String, _ isTemp: Bool) {
      let item = dest.addItem(
        withTitle: text, action: #selector(selectReading(_:)), keyEquivalent: "")
      item.target = self
      item.tag = isTemp ? 1 : 0
      item.representedObject = key
      item.state = (isTemp ? c.bar.sensor : c.bar.fan) == key ? .on : .off
    }
    let temps = sub(menu, L("Temperature source"))
    option(temps, L("Hide temperature"), "off", true)
    for key in ["cpu", "mean", "gpu"] where c.catalog.contains(key) {
      option(temps, sensorTitle(key), key, true)
    }
    var groups = [String: NSMenu]()
    for key in c.catalog where key.utf8.count == 4 && key.first == "T" {
      let group =
        ["tp": L("Performance cores"), "te": L("Efficiency cores"), "tg": L("GPU"), "tb": L("Battery")][String(key.prefix(2)).lowercased()]
        ?? L("Other · ") + String(key.prefix(2))
      if groups[group] == nil { groups[group] = sub(temps, group) }
      let m = groups[group]!
      if key == c.bar.sensor { m.supermenu?.items.first(where: { $0.submenu === m })?.state = .on }
      option(m, sensorTitle(key), key, true)
    }
    if fanControlAvailable {
      let f = sub(menu, L("Fan speed"))
      option(f, L("Hide fan speed"), "off", false)
      for info in c.lastFans {
        option(
          f, fanLabel(info.id, c.lastFans.count) + "   " + String(Int(info.rpm)) + " RPM",
          String(info.id), false)
      }
      if c.lastFans.count == 2 { option(f, L("Show both fans"), "both", false) }
      option(f, L("Highest current speed"), "fast", false)
    }
    menu.addItem(.separator())
    let units=menu.addItem(withTitle:L("Show units"),action:#selector(changeUnits(_:)),keyEquivalent:"")
    units.target=self
    units.state=c.bar.units ? .on:.off
    let scaleMenu=sub(menu,L("Temperature unit"))
    for scale in Scale.allCases {
      let i=scaleMenu.addItem(withTitle:scale.label,action:#selector(changeUnits(_:)),keyEquivalent:"")
      i.representedObject=scale.rawValue;i.target=self;i.state=c.bar.scale==scale ? .on:.off
    }
    menu.addItem(.separator())
    let rescan = menu.addItem(withTitle: L("Rescan sensors"), action: #selector(scan), keyEquivalent: "")
    rescan.target = self
    displayItem.submenu = menu
  }

  @objc func scan() {
    controller.discover()
    controller.tick()
    updateUI()
    buildDisplayMenu()
  }

  @objc func selectReading(_ sender: NSMenuItem) {
    guard let key = sender.representedObject as? String else { return }
    var next = controller.bar
    if sender.tag == 1 { next.sensor = key } else { next.fan = key }
    commitBar(next)
  }
  @objc func selectDisplay(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let display = BarDisplay(rawValue: raw)
    else { return }
    var next = controller.bar
    next.display = display
    if display == .temperature && next.sensor == "off" { next.sensor = "cpu" }
    if display == .fanSpeed && next.fan == "off" { next.fan = "fast" }
    commitBar(next)
  }
  @objc func changeUnits(_ sender:NSMenuItem) {
    var next=controller.bar
    if let key=sender.representedObject as? String,let scale=Scale(rawValue:key){next.scale=scale}
    else {next.units.toggle()}
    commitBar(next)
  }
  func commitBar(_ next:BarChoice){
    do { try next.save() } catch {
      message(L("Could not save menu bar settings"))
      return
    }
    controller.bar = next
    controller.sample()
    controller.onSample?()
    updateUI()
    buildDisplayMenu()
  }
}

func barImage(_ text: String, compact: Bool) -> NSImage? {
  let visible = text
  let lines = visible.components(separatedBy: "\n")
  let font = NSFont.monospacedDigitSystemFont(
    ofSize: compact ? 10 : (lines.count == 1 ? 12 : 10.5), weight: .medium)
  let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
  let sizes = lines.map { ($0 as NSString).size(withAttributes: attr) }
  let width = ceil(sizes.map(\.width).max() ?? 0) + 2
  let height = min(26, NSStatusBar.system.thickness)
  let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
    let step = height / CGFloat(lines.count)
    for (i, line) in lines.enumerated() {
      let mid = height - step * (CGFloat(i) + 0.5)
      (line as NSString).draw(
        at: NSPoint(
          x: ((width - sizes[i].width) / 2).rounded(), y: (mid - sizes[i].height / 2).rounded()),
        withAttributes: attr)
    }
    return true
  }
  image.isTemplate = true
  image.accessibilityDescription = text
  return image
}

func owlWordmarkImage(compact: Bool) -> NSImage? {
  let fontSize: CGFloat = compact ? 10.5 : 12.5
  let font = NSFont(name: "Georgia-BoldItalic", size: fontSize)
    ?? NSFont.systemFont(ofSize: fontSize, weight: .semibold)
  let text = "Owlid" as NSString
  let attributes: [NSAttributedString.Key: Any] = [
    .font: font,
    .foregroundColor: NSColor.black,
    .kern: -1.15 * fontSize / 26
  ]
  let measured = text.size(withAttributes: attributes)
  let height = min(26, NSStatusBar.system.thickness)
  let image = NSImage(
    size: NSSize(width: ceil(measured.width) + 3, height: height), flipped: false
  ) { rect in
    let y = (rect.height - measured.height) / 2
    text.draw(at: NSPoint(x: 1, y: y.rounded()), withAttributes: attributes)
    return true
  }
  image.isTemplate = true
  image.accessibilityDescription = L("Owlid wordmark")
  return image
}
