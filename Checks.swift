import AppKit
import SwiftUI

#if MOCK_HARDWARE || MOCK_AIR
var simulate = true
#else
var simulate = false
#endif
var simulatedLid:Bool? = false
var mockConflict = false
var reject = false
var rejectKey: String?
var timeoutKey: String?
var zeroFan: Int?
var gpuTemp = 50
var rejectRelease = false
var confirmRecovery = false
var lagReads = 0
var pendingReads: [String:(value:Int,remaining:Int)] = [:]
var duringWrite: ((String,Int) -> Void)?
var registers = ["F0Md": 0, "F1Md": 0, "F0Tg": 2000, "F1Tg": 2000, "FNum": 2]
var temp = 65
var writes = 0

func checkLoginItem() {
  precondition(AppDelegate.needsLoginRegistration(.notFound))
  precondition(AppDelegate.needsLoginRegistration(.notRegistered))
  precondition(!AppDelegate.needsLoginRegistration(.enabled))
  precondition(!AppDelegate.needsLoginRegistration(.requiresApproval))
  let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
    targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
  precondition(!AppDelegate.isBackgroundLaunch([], event) && !AppDelegate.isBackgroundLaunch([], nil))
  event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
  precondition(AppDelegate.isBackgroundLaunch([], event))
  for flag in ["--background", "--silent"] { precondition(AppDelegate.isBackgroundLaunch([flag], nil)) }
  let path = "/Applications/Owlid.app"
  let plist: [String: Any] = ["Label": "local.ethan.LidControl.login", "RunAtLoad": true,
    "ProgramArguments": ["/usr/bin/open", "-g", path, "--args", "--background"]]
  let data = try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
  precondition(AppDelegate.matchesLegacyLogin(data, bundlePath: path))
  precondition(!AppDelegate.matchesLegacyLogin(data, bundlePath: "/Applications/Other.app"))
  precondition(!AppDelegate.matchesLegacyLogin(Data(), bundlePath: path))
  print("PASS manual and login launch events / legacy agent identity")
}

func checkHardwareProfile() {
  let json = Data(#"{"SPHardwareDataType":[{"machine_name":"MacBook Pro","machine_model":"MacBookPro18,3"}]}"#.utf8)
  let parsed = HardwareProfile.fromSystemProfilerData(json)
  precondition(parsed.supportsFanControl)
  precondition(parsed.displayName == "MacBook Pro")
  precondition(HardwareProfile(machineName:"MacBook Pro (14-inch, 2021)").supportsFanControl)
  precondition(HardwareProfile(machineName:"MacBook Pro (14-inch, 2021)").displayName == "MacBook Pro")
  precondition(!HardwareProfile(machineName:"MacBook Air").supportsFanControl)
  precondition(HardwareProfile(machineName:"MacBook Air").displayName == "MacBook Air")
  precondition(!HardwareProfile(modelIdentifier:"MacBookAir10,1").supportsFanControl)
  precondition(HardwareProfile(modelIdentifier:"MacBookAir10,1").displayName == "MacBook Air")
  precondition(!HardwareProfile(machineName:"MacBook Neo").supportsFanControl)
  precondition(HardwareProfile(machineName:"MacBook Neo").displayName == "MacBook Neo")
  precondition(!HardwareProfile(machineName:"MacBook (Neo)").supportsFanControl)
  precondition(HardwareProfile(machineName:"MacBook (Neo)").displayName == "MacBook Neo")
  precondition(!HardwareProfile(modelIdentifier:"MacBookNeo1,1").supportsFanControl)
  precondition(HardwareProfile(modelIdentifier:"MacBookNeo1,1").displayName == "MacBook Neo")
  precondition(!HardwareProfile().supportsFanControl)
  print("PASS Pro fan capability / Air and Neo lid-only gate")
}

func fakeSMC(_ args: [String]) -> SMCExecution? {
  switch args[0] {
  case "-temps": return SMCExecution(output:"Tp0P [flt ] 65\nTg0D [flt ] 50",status:0)
  case "-sample":
    let fans = (0...1).map {
      "Fan \($0): current=\(zeroFan == $0 ? 0:2000) RPM min=1200 max=\(5700+500*$0) target=\(registers["F\($0)Tg"]!)"
    }.joined(separator: "\n")
    return SMCExecution(output: "Fan count: \(registers["FNum"]!)\n" + fans + "\nTp0P [flt ] \(temp)\nTg0D [flt ] \(gpuTemp)", status: 0)
  case "-r":
    let key=args[1]
    if let pending=pendingReads[key] {
      if pending.remaining > 0 { pendingReads[key]?.remaining -= 1 }
      else { registers[key]=pending.value; pendingReads[key]=nil }
    }
    return registers[key].map { SMCExecution(output: String($0), status: 0) }
  case "-w":
    if args[1] == rejectKey && args[2] != "0" { return nil }
    if rejectRelease && args[1].hasSuffix("Md") && args[2]=="0" {return nil}
    if reject && args[1].hasSuffix("Tg") { return nil }
    writes += 1
    let key=args[1], value=Int(args[2])!
    if lagReads > 0 && registers[key] != value { pendingReads[key]=(value,lagReads) }
    else { registers[key] = value; pendingReads[key]=nil }
    duringWrite?(key,value)
    if timeoutKey == key && value != 0 { return SMCExecution(output:"",status:-1) }
    return SMCExecution(output: "ok", status: 0)
  default: return nil
  }
}
func checkGlass() {
  precondition(LidSensor.decode([1,120,0]) == 120)
  for bad: [UInt8] in [[],[1,5],[2,90,0],[1,0,1],[1,181,0]] {
    precondition(LidSensor.decode(bad) == nil)
  }
  precondition(GlassProfile.strength(height:0.1) == 0)
  precondition(GlassProfile.strength(height:1) == 1)
  var motion = GlassMotion()
  for (i,a) in [135,128,121,120].enumerated() {
    precondition(motion.sample(Double(a),now:Double(i)/10) == 0)
  }
  precondition(motion.sample(119,now:0.4) > 0)
  motion = GlassMotion()
  precondition(motion.sample(120,now:0) == 0)
  precondition(motion.sample(112,now:0.1) == 0)
  let early = motion.sample(110,now:0.2)
  let visible = motion.sample(100,now:0.3)
  precondition(early > 0 && visible > 0.2 && visible > early)
  precondition(motion.sample(110,now:0.4) == early)
  precondition(motion.sample(120,now:0.5) == 0)
  precondition(GlassProfile.demoAngle(0) == 120)
  print("PASS 120° fold / 8° adjustment / early blur at 110° and 100°")
  // Cross the absolute threshold in a small adjustment. Repeated adjustments
  // with a pause should never accumulate into a fold.
  for base in [124.0,120,91,82,67] {
    motion = GlassMotion()
    for (i,a) in [base,base-4,base-7,base-7,base-7,base-12].enumerated() {
      precondition(motion.sample(a,now:[0,0.1,0.2,0.6,1.1,1.2][i]) == 0)
    }
  }
  motion = GlassMotion()
  _ = motion.sample(115,now:0)
  let half = motion.sample(50,now:0.3)
  precondition(half > 0 && half < 1)
  precondition(motion.sample(51,now:0.7) > 0)
  precondition(motion.sample(50,now:1.1) == 0)
  precondition(motion.sample(46,now:1.2) == 0)
  precondition(motion.sample(30,now:1.3) > 0)
  precondition(motion.sample(8,now:1.5) == 1)
  precondition(motion.sample(8,now:3) == 1)
  // The built-in display may still be active and shared at 0°. A closed
  // signal must also win over a stale, nonzero reading or a missing one.
  precondition(motion.sample(0,now:3.01,closed:false) == 0 && motion.isClosed)
  precondition(motion.sample(8,now:3.02,closed:true) == 0 && motion.isClosed)
  precondition(motion.sample(nil,now:3.03,closed:true) == 0 && motion.isClosed)
  precondition(motion.sample(4,now:3.04,closed:false) == 0 && motion.isClosed)
  precondition(motion.sample(8,now:3.05,closed:false) == 1 && !motion.isClosed)
  let opening = motion.sample(36,now:3.1,closed:false)
  precondition(opening > 0 && opening < 1)
  precondition(motion.sample(120,now:3.2,closed:false) == 0)
  motion = GlassMotion()
  precondition(motion.sample(15,now:0,closed:true) == 0 && motion.isClosed)
  for i in 1...100 {
    precondition(motion.sample(Double(i % 3),now:Double(i),closed:true) == 0 && motion.isClosed)
  }
  precondition(motion.sample(5,now:101,closed:nil) == 0 && motion.isClosed)
  precondition(motion.sample(30,now:102,closed:false) > 0 && !motion.isClosed)
  precondition(motion.sample(2,now:103,closed:nil) == 0 && motion.isClosed)
  print("PASS closed desktop / stale HID / closed at launch / jitter / reopening")
  motion = GlassMotion()
  _ = motion.sample(50,now:3)
  _ = motion.sample(8,now:3.05)
  precondition(motion.sample(36,now:3.1) < 1)
  precondition(motion.sample(48,now:3.2) == 0)
  precondition(motion.sample(nil,now:3.3) == 0)
  precondition(motion.sample(70,now:3.4) == 0)
  motion = GlassMotion()
  var value = 0.0
  for i in 0...270 {
    let t = Double(i) / 60
    let goal = motion.sample(GlassProfile.demoAngle(t),now:t)
    let next = GlassProfile.approach(value,target:goal,dt:1.0/60)
    if t < 1.8 { precondition(next >= value) }
    if t > 2.1 { precondition(next <= value) }
    if i == 108 { precondition(next > 0.99) }
    value = next
  }
  precondition(value == 0)
  print("PASS glass / small adjustments / rest and reverse / sensor loss / close and reopen")
}

func checkFanControlBehaviorText() {
  let active = fanControlBehavior(enabled:true, preset:"balanced")
  precondition(active.open == active.closed && active.open == "Balanced (Recommended) curve control")
  let inactive = fanControlBehavior(enabled:false, preset:"balanced")
  precondition(inactive.open == "macOS system thermal control" && inactive.closed.contains("Enable custom control to use "))
  print("PASS clear open-and-closed fan behavior text")
}
func checkMuse() {
  for small in [false, true] {
    var unique = Set<Data>()
    for pose in MusePose.allCases {
      guard let image = pose.image(small: small),
            let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        preconditionFailure("Missing character frame \(pose)")
      }
      precondition(cg.width == (small ? 272 : 448) && cg.width == cg.height)
      unique.insert(image.tiffRepresentation!)
    }
    precondition(unique.count == 317 && unique.count == MusePose.allCases.count)
  }
  let greeting = MuseMotion(awake: true)
  let waking = MuseMotion(awake: true, from: .rest)
  let falling = MuseMotion(awake: false, from: .idle)
  let sleeping = MuseMotion(awake: false)
  precondition(greeting.pose(at: 0) == .idle && greeting.pose(at: 28) == .lift && greeting.pose(at: 48) == .wave)
  precondition(waking.intro.first == .rest && Array(waking.intro.dropFirst(38)) == greeting.intro)
  precondition(waking.intro.dropFirst().prefix(37).map(\.rawValue) == Array(0...36))
  precondition(waking.intro.filter { $0 == .wave }.count == 10)
  precondition(MuseMotion.idle.count == 720 && !MuseMotion.idle.contains(.wave))
  precondition(MuseMotion.idle[72] == .closed && MuseMotion.idle[219] == .listen)
  precondition(MuseMotion.idle[274] == .wink && MuseMotion.idle.last == .idle)
  precondition(falling.intro.count == 81 && falling.intro.first == .idle)
  precondition(falling.intro.dropFirst().map(\.rawValue) == Array(128...207))
  precondition(falling.sleepTime(1.34) == 0 && falling.pose(atTime: 1.35) == .rest)
  precondition(sleeping.pose(at: 54) == .exhale && sleeping.pose(at: 162) == .inhale)
  let loop = (0...216).map { sleeping.pose(at: $0).rawValue }
  precondition(Set(loop) == Set(208...316) && loop.first == loop.last)
  precondition(zip(loop,loop.dropFirst()).allSatisfy { abs($0 - $1) == 1 })
  let interrupted = MuseMotion(awake: false, from: .wave)
  precondition(interrupted.intro.prefix(33).map(\.rawValue) == Array((37...69).reversed()))
  for source in MusePose.allCases {
    for target in [false,true] {
      let playback = MuseMotion(awake: target, from: source)
      precondition(playback.pose(at: 0) == source)
      precondition(playback.pose(at: playback.intro.count) == (target ? .idle : .rest))
      precondition(playback.pose(atTime: 0.36, still: true) == (target ? .idle : .rest))
    }
  }
  let start = Date()
  for motion in [greeting, waking, falling, sleeping, interrupted] {
    let schedule = MuseSchedule(start: start, motion: motion)
    let times = schedule.entries(from: start, mode: .normal).prefix(400).map { $0.timeIntervalSince(start) }
    precondition(times.count == 400 && zip(times,times.dropFirst()).allSatisfy { $1 > $0 })
    let ticks = times.map { motion.tick($0) }
    let changes = (0...ticks.last!).filter { i in
      !motion.awake || i == 0 || motion.pose(at:i) != motion.pose(at:i-1)
    }
    precondition(ticks == changes)
  }
  print("PASS V7 / 634 sprites / 60 fps / waking and interrupted descent / idle / breathing / reduced motion")
}
func runChecks(_ app: AppDelegate) {
  let startTimeout=ProcessInfo.processInfo.systemUptime
  precondition(runBounded("/bin/sleep",["5"],timeout:0.08)?.status == -1)
  precondition(ProcessInfo.processInfo.systemUptime-startTimeout < 2)
  precondition(runBounded("/usr/bin/printf",["%080000d","1"],timeout:2)?.output.count==80000)
  print("PASS process timeout and pipe drain")
  checkLoginItem()
  checkHardwareProfile()
  checkGlass()
  checkFanControlBehaviorText()
  let legacyConfig:[String:Any]=[
    "active_preset":"balanced", "sensor":"cpu", "interval":2.0,
    "hysteresis_rpm":80.0, "critical_temp":95.0
  ]
  try! JSONSerialization.data(withJSONObject:legacyConfig,options:.prettyPrinted).write(to:configFile,options:.atomic)
  ensureInitialConfiguration()
  let migrated=try! JSONSerialization.jsonObject(with:Data(contentsOf:configFile)) as! [String:Any]
  precondition(migrated["critical_temp"] == nil && migrated["active_preset"] as? String == "balanced")
  print("PASS migration removes the old early thermal override")
  let c = app.controller
  checkMuse()
  precondition(Bundle.main.url(forResource:"AppIcon",withExtension:"icns") != nil)
  let panel=Backlight()
  panel.testPanel=Panel(id:1,brightness:0.63,alone:true)
  panel.prefs.set(true,forKey:"dimClosed")
  panel.run(c,awake:true)
  panel.testClosed=true
  panel.run(c,awake:true)
  panel.run(c,awake:true)
  panel.testClosed=false
  panel.run(c,awake:true)
  precondition(panel.writes==[0,0.63])
  precondition(!panel.holding && panel.issue==nil)
  panel.prefs.set(false,forKey:"dimClosed")
  panel.testClosed=true
  panel.run(c,awake:true)
  precondition(panel.holding && panel.writes.count==2)
  panel.testPanel=Panel(id:1,brightness:0.72,alone:false)
  panel.run(c,awake:true)
  precondition(!panel.holding && panel.writes.count==2)
  panel.testPanel=nil
  panel.run(c,awake:true)
  precondition(!panel.holding && panel.issue != nil)
  panel.testClosed=nil
  panel.run(c,awake:true)
  precondition(panel.issue==nil && !panel.holding)
  panel.testPanel=Panel(id:1,brightness:0.72,alone:true)
  panel.testClosed=true
  panel.prefs.set(true,forKey:"dimClosed")
  panel.rejectWrite=true
  panel.run(c,awake:true)
  precondition(panel.issue != nil && panel.prefs.object(forKey:"panelBeforeDim")==nil)
  panel.rejectWrite=false
  panel.run(c,awake:true)
  panel.testPanel=nil
  panel.testClosed=false
  panel.run(c,awake:true)
  precondition(!panel.holding && panel.issue != nil)
  panel.testPanel=Panel(id:1,brightness:0,alone:true)
  panel.run(c,awake:true)
  precondition(panel.writes.suffix(2)==[0,0.72] && panel.issue==nil)
  precondition(AppDelegate.parseSleepFlag(" SleepDisabled\t1\n")==true)
  precondition(AppDelegate.parseSleepFlag(" SleepDisabled 0")==false)
  for bad in ["", "Currently in use:\n sleep 1", "SleepDisabled 2", "SleepDisabled"] {
    precondition(AppDelegate.parseSleepFlag(bad)==nil)
  }
  precondition(app.lidSleepItem.action != nil && app.sleepAllowedItem.action != nil)
  print("PASS display hold / external / offline / unknown / failed dim / restore / pmset")
  print("PASS closed-lid wake remains available independently of fan capability")
  print("PASS avatar grids / icon / simulated display dim and restore")
  precondition(owlWordmarkImage(compact: false) != nil)
  func submenu(_ title: String) -> NSMenu {
    app.displayItem.submenu!.items.first { $0.title == title }!.submenu!
  }
  func chooseDisplay(_ display: BarDisplay) {
    let m = submenu(L("Menu bar content"))
    let idx = m.items.firstIndex { ($0.representedObject as? String) == display.rawValue }!
    m.performActionForItem(at: idx)
    precondition(BarChoice.load().display == display)
  }
  if !fanControlAvailable {
    precondition(c.lastFans.isEmpty)
    precondition(BarDisplay.options(fanAvailable: false) == [.temperature, .owlid])
    precondition(app.statusItem.button?.image != nil)
    chooseDisplay(.owlid)
    precondition(app.statusItem.button?.title == "")
    chooseDisplay(.temperature)
    precondition(app.statusItem.button?.title == "65.0°C")
    print("PASS Air/Neo read-only temperature and wordmark modes")
    exit(0)
  }
  precondition(!c.enabled && !c.lastFans.isEmpty && c.thermal.read("cpu") != nil)
  print(
    simulate ? "mock" : "live", c.catalog.count, app.statusItem.button!.title, c.lastFans.map(\.rpm), c.conflict,
    c.lidClosed())
  func choose(_ title: String, _ key: String) {
    let m = submenu(title)
    let idx = m.items.firstIndex { ($0.representedObject as? String) == key }!
    m.performActionForItem(at: idx)
    let saved = BarChoice.load()
    precondition((title == L("Temperature source") ? saved.sensor : saved.fan) == key)
    print(key, app.statusItem.button!.title)
  }
  choose(L("Temperature source"), "mean")
  if c.catalog.contains("gpu") { choose(L("Temperature source"), "gpu") }
  if c.catalog.contains("TB0T") {
    let battery = submenu(L("Temperature source")).items.compactMap { $0.submenu }.first {
      m in m.items.contains { ($0.representedObject as? String) == "TB0T" }
    }!
    battery.performActionForItem(
      at: battery.items.firstIndex { ($0.representedObject as? String) == "TB0T" }!)
    precondition(c.bar.sensor == "TB0T" && c.thermal.read("TB0T") != nil)
    precondition(c.sensorKeys.first == "cpu")
    print("PASS battery displayed separately")
  }
  choose(L("Fan speed"), "0")
  if c.lastFans.count == 2 {
    choose(L("Fan speed"), "1")
    choose(L("Fan speed"), "both")
  }
  choose(L("Temperature source"), "off")
  choose(L("Fan speed"), "off")
  precondition(app.statusItem.button?.image != nil)
  choose(L("Temperature source"), "cpu")
  choose(L("Fan speed"), "fast")
  chooseDisplay(.temperature)
  precondition(app.statusItem.button?.title == c.bar.title(c.thermal, c.lastFans, fanAvailable: true))
  chooseDisplay(.fanSpeed)
  precondition(app.statusItem.button?.title == c.bar.title(c.thermal, c.lastFans, fanAvailable: true))
  chooseDisplay(.owlid)
  precondition(app.statusItem.button?.title == "")
  chooseDisplay(.readings)
  if let data = app.statusItem.button?.image?.tiffRepresentation,
    let rep = NSBitmapImageRep(data: data)
  {
    try! rep.representation(using: .png, properties: [:])!.write(
      to: configDir.appendingPathComponent("indicator.png"))
  }
  let sm = SettingsWindowManager.shared
  sm.show(controller: c)
  precondition(app.showsDockIcon && app.preferredPolicy == .regular)
  let firstWindow = sm.window!
  app.openGeneral()
  app.setDockIcon(false)
  precondition(!app.showsDockIcon && app.preferredPolicy == .accessory)
  precondition(sm.editing?.dockIcon == false && app.statusItem.isVisible)
  app.quick.show(app,nearButton:false)
  precondition(abs((app.quick.panel?.frame.width ?? 0) - CompactView.panelWidth) < 0.1)
  app.quick.sync(c)
  precondition(abs((app.quick.panel?.frame.width ?? 0) - CompactView.panelWidth) < 0.1)
  app.showMainWindow()
  precondition(!app.quick.open && sm.window === firstWindow && sm.editing?.page == .general)
  app.setDockIcon(true)
  precondition(app.showsDockIcon && app.preferredPolicy == .regular && sm.editing?.dockIcon == true)
  firstWindow.performClose(nil)
  precondition(sm.window == nil && app.statusItem.isVisible)
  _ = app.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
  precondition(sm.window?.isVisible == true && sm.editing?.page == .home)
  print("PASS Dock visibility / menu bar / retained page / reopen after close")
  let model = sm.editing!
  let left = model.draft!
  precondition(left.nodes.count == 5)
  let original=left.nodes[2]
  left.move(original,temperature:72.3,rpm:4258)
  precondition(left.points[2]==[72,4250] && left.nodes[2].id == original.id && model.dirty)
  left.move(original,temperature:101,rpm:9500)
  precondition(left.points[2]==[79,5000] && left.error==nil)
  left.move(original,temperature:0,rpm:0)
  precondition(left.points[2]==[61,3000] && left.error==nil)
  left.move(original,temperature:nil,rpm:nil)
  precondition(!model.dirty)
  let last=left.nodes.last!
  left.move(last,temperature:200,rpm:9999)
  precondition(left.points.last == [110,left.fan.max])
  left.move(last,temperature:nil,rpm:nil)
  print("PASS draft drag / adjacent constraints / fan limit / return to origin")
  left.insert(1)
  precondition(left.points[2] == [65, 3500])
  left.nodes[2].temp = "60"
  precondition(left.error != nil)
  left.nodes[2].temp = "65"
  left.nodes[2].rpm = "99999"
  precondition(left.error != nil)
  left.nodes[2].rpm = "3600"
  precondition(left.error == nil)
  precondition(model.flush())
  sm.show(controller: c)
  let reopened = sm.editing!.draft!
  precondition(reopened.points[2] == [65, 3600])
  precondition(curveToRPM(reopened.points, 67.5) == 3800)
  reopened.nodes.remove(at: 2)
  precondition(sm.editing!.flush())
  precondition(loadPresets()["balanced"]!.curve.count==5 && loadPresets()["balanced"]!.perFan==nil)
  precondition(NSFont(name:"Georgia-BoldItalic",size:26)?.fontName=="Georgia-BoldItalic")
  precondition(!c.enabled && writes==0)
  let full=[[45.0,2200],[60,3000],[70,4000],[80,5000],[90,6241]]
  let line=[[45.0,2200],[90,5779]]
  let oldSides=["0":PerFan(mode:"curve",sensor:"cpu",curve:line),
                "1":PerFan(mode:"curve",sensor:"Tp0P",curve:full)]
  let old=Preset(description:"Custom preset",sensor:"cpu",fans:[0,1],curve:line,perFan:oldSides)
  let restored=old.unified(named:"balanced")
  precondition(restored.curve==full && restored.sensor=="cpu" && restored.perFan==nil)
  var mixed=old
  mixed.perFan?["0"]=PerFan(mode:"fixed",rpm:1200)
  precondition(mixed.unified(named:"balanced").curve==full && mixed.unified(named:"balanced").fixedRPM==nil)
  let intentional=Preset(description:nil,sensor:"cpu",fans:nil,curve:line,perFan:nil)
  precondition(intentional.unified(named:"balanced").curve==line)
  precondition(savePresets(["balanced":old]))
  model.reload(c)
  let shared=model.draft!
  precondition(shared.nodes.count==5)
  shared.nodes[2].rpm=""
  RunLoop.main.run(until:Date().addingTimeInterval(0.4))
  precondition(loadPresets()["balanced"]==old && writes==0)
  shared.nodes[2].rpm="4100"
  RunLoop.main.run(until:Date().addingTimeInterval(0.45))
  precondition(loadPresets()["balanced"]?.curve.count==5 && loadPresets()["balanced"]?.curve[2][1]==4100 && writes==0)
  let backups=try! FileManager.default.contentsOfDirectory(atPath:configDir.path)
  precondition(backups.filter{$0.hasPrefix("presets-before-unified-")}.count==1)
  shared.mode="fixed";shared.rpm="2900"
  precondition(model.flush())
  model.reload(c)
  precondition(model.draft!.mode=="fixed" && model.draft!.points.count==5)
  model.draft!.mode="curve"
  precondition(model.flush())
  model.reload(c)
  precondition(model.draft!.points.count==5 && model.draft!.points[2]==[70,4100])
  let stale=model.draft!
  stale.nodes[2].rpm="4200"
  precondition(savePresets(["balanced":intentional]))
  precondition(!model.flush() && loadPresets()["balanced"]==intentional && model.saveIssue != nil)
  model.reload(c)
  precondition(!model.dirty)
  print("PASS restored five nodes / keep intentional two points / invalid draft / auto-save / backup / fixed round trip")

  print("PASS edit / persist / interpolation")
  savePresets(defaultPresets())
  simulate = true
  modeKeyCache.removeAll()
  c.start()
  precondition(c.enabled && c.touched == [0,1] && writes > 0)
  precondition(registers["F0Tg"] == 3500 && registers["F1Tg"] == 3500)
  let beforeRestore=try! Data(contentsOf:presetsFile)
  app.quick.show(app,nearButton:false)
  guard let menu=app.quick.model else {fatalError("missing menu")}
  precondition(menu.fanMode == .custom)
  menu.selectFanMode(.system)
  precondition(menu.fanMode == .system && app.quick.open)
  precondition(!c.enabled && c.verifiedAuto && model.fanMode == .system)
  precondition(registers["F0Md"]==0 && registers["F1Md"]==0)
  let afterRestore=try! Data(contentsOf:presetsFile)
  precondition(beforeRestore==afterRestore)
  let oldWrites=writes
  c.tick()
  precondition(writes==oldWrites)
  menu.selectFanMode(.custom)
  precondition(menu.fanMode == .custom && model.fanMode == .custom)
  rejectRelease=true
  menu.selectFanMode(.system)
  precondition(menu.fanMode == .retrying)
  precondition(!c.enabled && !c.verifiedAuto && model.fanMode == .retrying && c.hasPendingRelease)
  rejectRelease=false
  c.tick()
  app.updateUI()
  precondition(c.verifiedAuto && c.problem==nil && menu.fanMode == .system)
  app.quick.dismiss()
  print("PASS quick menu / custom to system / reverse / two views in sync")
  registers["F0Md"]=1
  app.restoreSystemFans()
  precondition(registers["F0Md"]==1 && !c.verifiedAuto)
  let beforeRecovery=writes
  model.selectFanMode(.custom)
  precondition(!c.enabled && writes==beforeRecovery && model.fanMode == .manual && model.fanNotice.contains("Left fan") && model.stateText.contains("RPM"))
  let approved=c.unownedManual
  mockConflict=true
  precondition(!c.recoverManual(approved) && writes==beforeRecovery)
  app.updateUI()
  precondition(model.fanMode == .conflict && !model.fanMode.showsPicker)
  mockConflict=false
  registers["F0Tg"]=2462
  precondition(!c.recoverManual(approved) && writes==beforeRecovery)
  registers["FNum"]=3
  model.selectFanMode(.system)
  precondition(!c.verifiedAuto && !c.recoverManual(c.unownedManual) && writes==beforeRecovery)
  app.updateUI()
  precondition(model.fanMode == .unreadable && !model.fanMode.showsPicker)
  registers["FNum"]=2
  confirmRecovery=true
  rejectRelease=true
  model.selectFanMode(.custom)
  precondition(!c.enabled && !c.hasPendingRelease && writes==beforeRecovery)
  rejectRelease=false
  lagReads=2
  model.selectFanMode(.system)
  precondition(c.verifiedAuto && writes==beforeRecovery+1 && model.stateText.isEmpty)
  registers["F1Md"]=1
  registers["F1Tg"]=2718
  c.start()
  precondition(!c.enabled && writes==beforeRecovery+1)
  model.selectFanMode(.custom)
  precondition(c.enabled && c.touched==[0,1] && registers["F0Tg"]==3500 && registers["F1Tg"]==3500)
  model.selectFanMode(.system)
  precondition(c.verifiedAuto && pendingReads.isEmpty, "registers \(registers), pending \(pendingReads)")
  lagReads=0
  let chart=CurveChart(points:reopened.points,t:103.9,f:reopened.fan,u:.celsius)
  let regular:[CGFloat]=[125,250,332,414,496]
  precondition(curveColumns(regular,width:710)==regular)
  let crowded=curveColumns([120,250,290,330,460],width:710)
  precondition(crowded == [120,214,290,366,460])
  for dense:[CGFloat] in [[30,33,34,39,700],[125,250,291,332,415,496],[590,620,625,640,680]] {
    let columns=curveColumns(dense,width:710)
    precondition(columns.first!>=104 && columns.last!<=673)
    precondition(zip(columns,columns.dropFirst()).allSatisfy { $1-$0>=76 })
  }
  print("PASS curve alignment / dense, inserted and edge nodes")
  precondition(chart.ticks.contains(100) && chart.ticks.contains(110) && chart.upper>110)
  let hotChart=CurveChart(points:reopened.points,t:130,f:reopened.fan,u:.fahrenheit)
  precondition(hotChart.upper>130 && hotChart.ticks.contains(260))
  precondition(curveToRPM(chart.points,103.9)==reopened.fan.max)
  print("PASS delayed readback / cancelled, conflicting, changed, partial, denied and approved recovery / hot chart")
  for key in ["F0Md", "F1Md", "F1Tg"] {
    rejectKey=key
    c.start()
    precondition(!c.enabled && c.verifiedAuto && c.lastTarget.isEmpty)
    precondition(c.problem?.contains(key=="F0Md" ? "Left" : "Right")==true)
  }
  rejectKey=nil
  lagReads=9
  c.start()
  precondition(!c.enabled && c.verifiedAuto && pendingReads.isEmpty)
  lagReads=0
  registers["F0Md"]=1
  c.tick()
  rejectRelease=true
  precondition(!c.recoverManual(c.unownedManual) && c.statusIssue != nil)
  rejectRelease=false
  registers["F0Md"]=0
  c.tick()
  precondition(c.verifiedAuto && c.statusIssue==nil)
  print("PASS left/right mode or second target failure / rollback after timeout / stale warning cleared")
  // Simulate timer delivery after the SMC changed a key but before the
  // original call returned. A second control pass must not see partial state.
  var interruptions=0
  duringWrite={ key,value in
    interruptions += 1
    precondition(c.updatingFans, "reentrant \(key)=\(value)")
    c.tick()
  }
  c.start()
  precondition(c.enabled && c.touched==[0,1] && c.lastTarget.count==2 && interruptions==4)
  c.tick()
  precondition(c.enabled && !c.updatingFans && c.touched==[0,1])
  app.restoreSystemFans()
  precondition(c.verifiedAuto && interruptions==6)
  registers["F0Md"]=1
  c.tick()
  precondition(c.recoverManual(c.unownedManual) && c.verifiedAuto && interruptions==7)
  duringWrite=nil
  print("PASS nested refresh during mode, target, release and recovery writes")
  temp=65
  for _ in 0..<20 {
    c.start()
    precondition(c.enabled && c.touched==[0,1])
    let steady=writes
    c.tick()
    precondition(writes==steady)
    app.restoreSystemFans()
    precondition(c.verifiedAuto && c.lastTarget.isEmpty)
  }
  var presets=defaultPresets()
  presets["balanced"]?.fixedRPM=2200
  precondition(savePresets(presets))
  c.start()
  precondition(c.enabled && c.touched==[0,1] && registers["F0Tg"]==2200 && registers["F1Tg"]==2200)
  gpuTemp=99
  c.tick()
  precondition(!c.heatProtection && registers["F0Tg"]==2200 && registers["F1Tg"]==2200)
  gpuTemp=100
  c.tick()
  precondition(c.heatProtection && registers["F0Tg"]==5700 && registers["F1Tg"]==6200)
  gpuTemp=50
  c.tick()
  precondition(!c.heatProtection && registers["F0Tg"]==2200)
  app.restoreSystemFans()
  precondition(savePresets(defaultPresets()))
  var safetyCurve=defaultPresets()
  safetyCurve["balanced"]?.curve=[[45,2200],[60,3000],[70,4000],[80,5000],[110,5500]]
  precondition(savePresets(safetyCurve))
  c.start()
  temp=99
  c.tick()
  precondition(!c.heatProtection && registers["F0Tg"]==5317 && registers["F1Tg"]==5317)
  temp=100
  c.tick()
  precondition(c.heatProtection && registers["F0Tg"]==5700 && registers["F1Tg"]==6200)
  temp=99
  c.tick()
  precondition(!c.heatProtection && registers["F0Tg"]==5317 && registers["F1Tg"]==5317)
  app.restoreSystemFans()
  precondition(savePresets(defaultPresets()))
  print("PASS curve priority at 99°C / emergency full speed at 100°C / recovery")
  temp=65
  gpuTemp=50
  c.start()
  model.reload(c);model.update(c)
  let liveDraft=model.draft!
  let initialWrites=writes
  liveDraft.dragging=true
  liveDraft.move(liveDraft.nodes[2],temperature:70,rpm:4500)
  RunLoop.main.run(until:Date().addingTimeInterval(0.4))
  precondition(writes==initialWrites && loadPresets()["balanced"]!.curve[2][1]==4000)
  liveDraft.dragging=false
  precondition(model.flush())
  precondition(registers["F0Tg"]==3750 && registers["F1Tg"]==3750 && c.enabled)
  model.undoEdit()
  precondition(registers["F0Tg"]==3500 && registers["F1Tg"]==3500)
  temp=90
  c.tick()
  precondition(registers["F0Tg"]==5700 && registers["F1Tg"]==6200 && !c.heatProtection)
  temp=65
  app.restoreSystemFans()
  precondition(savePresets(defaultPresets()))
  print("PASS 20 switches / dual fixed / GPU guard / drag release / immediate undo / independent hardware limits")
  for key in ["F0Md","F1Md","F1Tg"] {
    timeoutKey=key
    c.start()
    precondition(!c.enabled && c.verifiedAuto && c.lastTarget.isEmpty)
  }
  timeoutKey=nil
  var clock=0.0
  c.uptime={clock}
  zeroFan=1
  c.start()
  c.tick()
  clock=9
  c.tick()
  precondition(c.enabled)
  zeroFan=nil
  c.tick()
  clock=12
  zeroFan=1
  c.tick()
  precondition(c.enabled)
  clock=22
  c.tick()
  precondition(c.verifiedAuto && c.problem?.contains("Right")==true)
  zeroFan=nil
  c.uptime={ProcessInfo.processInfo.systemUptime}
  let damaged=Data("{".utf8)
  try! damaged.write(to:presetsFile)
  c.start()
  let retained=try! Data(contentsOf:presetsFile)
  precondition(c.verifiedAuto && retained==damaged)
  for bad in [[[60.0,3000],[60,5000]],[[70,4000],[80,3000]],[[50,-1]]] {
    var invalid=defaultPresets()
    invalid["balanced"]?.curve=bad
    precondition(savePresets(invalid))
    c.start()
    precondition(c.verifiedAuto)
  }
  precondition(savePresets(defaultPresets()))
  print("PASS timed-out acquisition / rotor startup and stall / damaged and unsafe curves")
  let safeWrites=writes
  for mode: Int? in [nil, 3] {
    registers["F0Md"]=mode
    c.start()
    precondition(!c.enabled && !c.verifiedAuto && writes==safeWrites)
  }
  registers["F0Md"]=0
  simulatedLid=nil
  c.start()
  precondition(c.touched==[0,1])
  c.restoreAll()
  precondition(c.enabled && !c.hasPendingRelease && registers["F0Md"]==0 && registers["F1Md"]==0)
  c.tick()
  precondition(c.touched==[0,1])
  c.stop()
  precondition(c.verifiedAuto)
  simulatedLid=false
  c.start()
  precondition(c.enabled && c.touched==[0,1] && c.statusIssue==nil)
  c.stop()
  precondition(c.verifiedAuto)
  registers["F0Md"]=1
  let beforeForeign=writes
  c.start()
  precondition(!c.enabled && c.unownedManual.count==1 && writes==beforeForeign)
  registers["F0Md"]=0
  simulatedLid=true
  print("PASS open-and-closed control / foreign manual recovery")
  print("PASS missing or unknown mode blocked / suspend and reacquire")
  c.start()
  print("PASS system auto / saved curves / release retry / foreign ownership")
  temp = 97
  c.tick()
  precondition(registers["F0Tg"] == 5700 && registers["F1Tg"] == 6200)
  simulatedLid = false
  c.tick()
  precondition(registers["F0Md"] == 1 && registers["F1Md"] == 1)
  simulatedLid = true
  temp = 70
  c.tick()
  temp = 0
  c.tick()
  precondition(!c.enabled && registers["F0Md"] == 0 && registers["F1Md"] == 0)
  temp = 66
  reject = true
  c.start()
  precondition(!c.enabled && registers["F0Md"] == 0)
  reject = false
  c.start()
  mockConflict = true
  c.tick()
  precondition(!c.enabled && registers["F1Md"] == 0)
  print("PASS open-and-closed control / max / sensor loss / rejected write / conflict")
  // Exercise the live Charts layout in the test app, with all writes mocked.
  mockConflict=false
  temp=104
  c.start()
  model.reload(c)
  model.update(c)
  model.page = .curve
  let window=sm.window!
  func snapshot(_ name:String, width:CGFloat) {
    window.setContentSize(NSSize(width:width,height:778))
    RunLoop.main.run(until:Date().addingTimeInterval(0.35))
    let view=window.contentView!
    view.layoutSubtreeIfNeeded()
    let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
    view.cacheDisplay(in:view.bounds,to:bitmap)
    try! bitmap.representation(using:.png,properties:[:])!.write(to:configDir.appendingPathComponent(name+".png"))
  }
  RunLoop.main.run(until:Date().addingTimeInterval(0.4))
  snapshot("normal",width:1000)
  app.quick.show(app,nearButton:false)
  RunLoop.main.run(until:Date().addingTimeInterval(0.3))
  if let v=app.quick.panel?.contentView,let b=v.bitmapImageRepForCachingDisplay(in:v.bounds){
    v.cacheDisplay(in:v.bounds,to:b)
    try! b.representation(using:.png,properties:[:])!.write(to:configDir.appendingPathComponent("quick.png"))
  }
  app.quick.dismiss()
  model.draft!.dragging=true
  model.draft!.insert(1)
  snapshot("insert",width:1000)
  snapshot("narrow",width:753)
  model.draft!.nodes[2].rpm=""
  snapshot("editing",width:753)
  model.draft!.nodes[2].rpm="3600"
  c.bar.scale = .fahrenheit
  model.update(c)
  window.appearance=NSAppearance(named:.aqua)
  snapshot("fahrenheit",width:1000)
  precondition(model.draft!.points[2]==[65,3600])
  let fNode=model.draft!.nodes[2]
  model.draft!.move(fNode,temperature:151,rpm:nil)
  precondition(model.draft!.points[2]==[Scale.fahrenheit.stored(151),3600])
  model.reload(c)
  model.draft!.mode="fixed"
  model.draft!.rpm="2750"
  precondition(model.flush())
  snapshot("fixed",width:753)
  c.stop()
  temp=65
  c.tick()
  model.page = .display
  c.bar = BarChoice()
  c.bar.sensor = "mean"
  model.update(c)
  snapshot("display-en",width:753)
  model.setLanguage(.chinese)
  window.appearance=NSAppearance(named:.darkAqua)
  snapshot("display-zh",width:1000)
  print("PASS integrated curve rendering",configDir.path)
  exit(0)
}
