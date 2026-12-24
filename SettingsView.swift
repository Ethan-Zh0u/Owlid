import Charts
import Cocoa
import SwiftUI

struct Node: Identifiable {
  let id = UUID()
  private var exact: Double?
  var unit:Scale = .celsius
  var temp: String { didSet { exact=nil } }
  mutating func change(_ scale:Scale) {
     guard scale != unit else{return}
     let value=exact ?? Double(temp).map {unit.stored($0)}
     unit=scale
     if let value=value {temp=String(format:"%.7g",scale.show(value));exact=value}
  }
  var rpm: String
  init(_ t: Double, _ r: Double) {
    temp = String(format: "%g", t)
    rpm = String(format: "%g", r)
  }
  var pair: [Double]? {
    guard let t = exact ?? Double(temp).map({unit.stored($0)}), let r = Double(rpm), t.isFinite, r.isFinite, (0...110).contains(t),
      (0...30000).contains(r)
    else { return nil }
    return [t, r]
  }
}

final class FanDraft: ObservableObject {
  let fan: FanInfo
  var changed: (() -> Void)?
  var dragging=false
  @Published var mode: String {didSet{changed?()}}
  @Published var rpm: String {didSet{changed?()}}
  @Published var sensor: String {didSet{changed?()}}
  @Published var nodes: [Node] {didSet{changed?()}}
  init(_ plan:FanPlan) {
    fan=plan.range
    mode=plan.fixed==nil ? "curve":"fixed"
    sensor=plan.sensor
    rpm=String(Int(plan.fixed ?? plan.points[0][1]))
    nodes=plan.points.map {Node($0[0],$0[1])}
  }
  var points: [[Double]] { nodes.compactMap(\.pair) }
  var error: String? {
    let validRange = fan.min...max(fan.min, fan.max)
    if mode == "fixed" {
      guard let value=Double(rpm), validRange.contains(value),value.rounded()==value else {return L("Enter an integer speed within the range")}
    }
    let v = points
    if v.count < 2 || v.count != nodes.count { return nodes.first?.unit == .fahrenheit ? L("Check the temperature (32–230°F) and speed") : L("Check the temperature (0–110°C) and speed") }
    if v.contains(where: { !validRange.contains($0[1]) }) { return L("Speed is outside this fan's range") }
    for (a, b) in zip(v, v.dropFirst()) {
      if a[0] >= b[0] { return L("Temperatures must increase without duplicates") }
      if a[1] > b[1] { return L("Target speed cannot decrease as temperature rises") }
    }
    return nil
  }
  func insert(_ i: Int) {
    guard nodes.indices.contains(i), nodes.indices.contains(i + 1), let a = nodes[i].pair,
      let b = nodes[i + 1].pair
    else { return }
    var n=Node((a[0] + b[0]) / 2, ((a[1] + b[1]) / 2).rounded())
    n.change(nodes[i].unit); nodes.insert(n,at:i+1)
  }

  // Dragging edits only the draft. Keep node identity so the active gesture
  // and the field bindings survive every partial move.
  func move(_ original: Node, temperature:Double?, rpm:Double?) {
    guard let i=nodes.firstIndex(where:{$0.id == original.id}), error == nil,
          nodes[i].unit == original.unit else { return }
    let values=points
    let prev=i>0 ? values[i-1]:nil
    let next=i+1<values.count ? values[i+1]:nil
    var node=original
    if let t=temperature,t.isFinite {
      let unit=node.unit
      let lower=prev.map{floor(unit.show($0[0])+1e-8)+1} ?? unit.show(0)
      let upper=next.map{ceil(unit.show($0[0])-1e-8)-1} ?? unit.show(110)
      if lower<=upper { node.temp=String(Int(min(upper,max(lower,t.rounded())))) }
    }
    if let r=rpm,r.isFinite {
      let lower=ceil(prev?[1] ?? fan.min)
      let upper=floor(next?[1] ?? fan.max)
      if lower<=upper {
        let snapped = r >= upper ? upper : min(upper,max(lower,(r/25).rounded()*25))
        node.rpm=String(Int(snapped))
      }
    }
    if node.temp != nodes[i].temp || node.rpm != nodes[i].rpm { nodes[i]=node }
  }
  var result:Preset {
    Preset(description:"Custom preset",sensor:sensor,fans:nil,curve:points,perFan:nil,
           fixedRPM:mode=="fixed" ? Double(rpm):nil)
  }
}

enum Page:String,CaseIterable,Identifiable {
  case home="Lid control",curve="Fan curve",display="Menu bar",general="General"
  var id:String{rawValue}
  var icon:String{switch self{case .home:return "laptopcomputer";case .curve:return "fan";case .display:return "menubar.rectangle";case .general:return "gearshape"}}
}

enum FanControlState {
  case system, custom, manual, conflict, retrying, unreadable
  var showsPicker: Bool { self == .system || self == .custom }
}

final class EditorModel: ObservableObject {
  @Published var page:Page = .home {
    didSet {
      if page == .curve && oldValue != .curve {SettingsWindowManager.shared.expandCurve()}
    }
  }
  @Published var draft:FanDraft?
  @Published var name=""
  @Published var sensors=[String]()
  @Published var thermal=Thermal(values:[:])
  @Published var readings=[FanInfo]()
  @Published var appliedTargets=[Int:Double]()
  @Published var heatProtection=false
  @Published var bar=BarChoice()
  @Published var lid:Bool?
  @Published var dim=false
  @Published var dimIssue:String?
  @Published var glass=false
  @Published var glassIssue:String?
  @Published var busy=false
  @Published var enabled=false
  @Published var onlyClosed=false
  @Published var controlSensor="cpu"
  @Published var login=false
  @Published var dockIcon=true
  @Published var fanNotice=""
  @Published var stateText=""
  @Published var fanMode:FanControlState = .unreadable
  @Published var saveIssue:String?
  @Published var saved=false
  @Published var language:AppLanguage = LanguageCenter.shared.language
  private var pending:Timer?
  private var savedPreset:Preset?
  @Published var previous:Preset?
  func scheduleSave(){
    pending?.invalidate()
    saved=false
    saveIssue=nil
    guard dirty,let d=draft,!d.dragging,d.error==nil else{return}
    let task=Timer(timeInterval:0.32,repeats:false){ [weak self] _ in self?.flush() }
    pending=task
    RunLoop.main.add(task,forMode:.common)
  }
  @discardableResult func flush()->Bool {
    pending?.invalidate(); pending=nil
    guard dirty else {saveIssue=nil;return true}
    guard let d=draft,!d.dragging else{return false}
    guard d.error==nil else {saveIssue=d.error;return false}
    guard d.mode=="fixed" || sensors.contains(d.sensor) else {saveIssue=L("Choose an available temperature sensor");return false}
    var presets=loadPresets()
    guard loadConfig().activePreset==name,let original=presets[name],original==savedPreset else {
      saveIssue=L("The preset changed. Reload it.");return false
    }
    if original.perFan != nil {
      let backup=configDir.appendingPathComponent("presets-before-unified-"+UUID().uuidString+".json")
      do {try FileManager.default.copyItem(at:presetsFile,to:backup)}
      catch {saveIssue=L("Could not back up the old preset. The original file was not changed.");return false}
    }
    let next=d.result
    presets[name]=next
    guard savePresets(presets) else {saveIssue=L("Write failed. The previous settings remain active.");return false}
    previous=original.unified(named:name)
    savedPreset=next
    baseline=signature
    saveIssue=nil
    saved=true
    let c=controller
    c.lastTarget.removeAll()
    c.tick()
    app.updateUI()
    return true
  }
  func undoEdit(){
    if dirty {reload(controller);return}
    guard let previous, let p=FanPlan(previous,fans:readings) else{return}
    setDraft(FanDraft(p),scale:bar.scale)
    flush()
    self.previous=nil
  }
  private func setDraft(_ next:FanDraft?,scale:Scale) {
    pending?.invalidate()
    draft?.changed=nil
    if let f=next {
      for i in f.nodes.indices {f.nodes[i].change(scale)}
      f.changed={ [weak self] in self?.scheduleSave() }
    }
    draft=next
  }
  var baseline=""
  var app:AppDelegate {NSApp.delegate as! AppDelegate}
  var controller:Controller {app.controller}
  var scale:Scale{bar.scale}
  func t(_ key:String)->String { language.text(key) }
  func setLanguage(_ next:AppLanguage) {
    LanguageCenter.shared.set(next)
    language=next
    app.updateUI()
  }
  var barTitle:String{bar.title(thermal,readings,fanAvailable:fanControlAvailable)}
  var signature:String {
    guard let f=draft else{return ""}
    let parts=[f.mode,f.mode=="fixed" ? f.rpm:"",f.sensor]+f.nodes.map { n in
      if let p=n.pair{return String(format:"%.15g,%.15g",p[0],p[1])}
      return n.temp+","+n.rpm
    }
    return parts.joined(separator:"|")
  }
  var dirty:Bool{signature != baseline}
  func reload(_ c:Controller){
    name=c.presetName
    savedPreset=loadPresets()[name]
    previous=nil;saveIssue=nil;saved=false
    if fanControlAvailable,let preset=savedPreset?.unified(named:name),
       let plan=FanPlan(preset,fans:c.lastFans,fallback:loadConfig().sensor) {
      setDraft(FanDraft(plan),scale:c.bar.scale)
    } else {setDraft(nil,scale:c.bar.scale)}
    baseline=signature
  }
  func update(_ c:Controller){
    language=LanguageCenter.shared.language
    if name != c.presetName || (draft==nil && !c.lastFans.isEmpty){reload(c)}
    if bar.scale != c.bar.scale,let f=draft {
      let callback=f.changed;f.changed=nil
      for i in f.nodes.indices {f.nodes[i].change(c.bar.scale)}
      f.changed=callback
    }
    bar=c.bar
    sensors=c.catalog
    thermal=c.thermal
    readings=c.lastFans
    appliedTargets=c.lastTarget
    heatProtection=c.heatProtection
    lid=app.lidValue;busy=app.busy;dim=app.backlight.enabled;dimIssue=app.backlight.issue
    glass=app.glass.enabled;glassIssue=app.glass.issue
    login=app.loginItem.state == .on
    dockIcon=app.showsDockIcon
    enabled=c.enabled
    onlyClosed=c.onlyClosed
    controlSensor=c.sensorKeys.first ?? "cpu"
    fanNotice=""
    if c.conflict {
      fanMode = .conflict
      fanNotice=t("Another fan-control app was detected")
      stateText=t("Restore automatic control in the other app and quit it. Owlid will check again automatically.")
    } else if c.hasPendingRelease && !c.enabled {
      fanMode = .retrying
      fanNotice=t("Returning fan control to macOS")
      stateText=t("The last hand-back did not complete. Owlid will keep retrying. Leave the app running.")
    } else if c.enabled {
      fanMode = .custom
      stateText=c.statusIssue ?? (c.waiting ? t("System control while open, preset control after closing") : "")
    } else if c.verifiedAuto {
      fanMode = .system
      stateText=c.statusIssue ?? ""
    } else if c.completeFanModes && !c.unownedManual.isEmpty {
      fanMode = .manual
      let fans=c.unownedManual
      fanNotice = (fans.count == 1 ? c.manualNames : t("Both fans")) + t(" remain in manual mode")
      let targets=fans.map { fan in
        (fans.count == 1 ? "" : fanLabel(fan.id,c.lastFans.count)+" ") + "\(Int(fan.target)) RPM"
      }.joined(separator:language == .chinese ? "、" : ", ")
      stateText=t("Target speed ") + targets + (language == .chinese ? "。" : ". ") + (c.statusIssue ?? t("Owlid is not controlling the fans. Quit other fan-control apps first."))
    } else {
      fanMode = .unreadable
      fanNotice=t("Could not read a complete fan state")
      stateText=t("Owlid paused fan control. Rescan, and restart the Mac if the problem continues.")
    }
  }
  func change(_ apply:(inout BarChoice)->Void){var b=bar;apply(&b);app.commitBar(b)}
  func preset(_ value:String){if value != name{let item=NSMenuItem();item.representedObject=value;app.applyPreset(item)}}
  func setLid(_ on:Bool){app.chooseLid(on ? app.lidSleepItem : app.sleepAllowedItem)}
  func selectFanMode(_ mode:FanControlState) {
    if mode == .system {app.requestSystemFans()}
    else if mode == .custom && !app.controller.enabled {switchFan()}
  }
  func switchFan(){
    if !enabled && !flush() {return}
    app.toggleControl()
  }
}

final class SettingsWindowManager:NSObject,NSWindowDelegate{
  static let shared=SettingsWindowManager()
  var window:NSWindow?
  var editing:EditorModel?
  func expandCurve(){
    guard let w=window,let screen=w.screen ?? NSScreen.main else{return}
    let old=w.frame, bounds=screen.visibleFrame
    let width=max(old.width,min(bounds.width-16,1000))
    let height=max(old.height,min(bounds.height-12,778))
    let next=NSRect(x:old.midX-width/2,y:old.midY-height/2,width:width,height:height)
    if old.size != next.size {
      w.setFrame(w.constrainFrameRect(next,to:screen),display:true,animate:!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
  }
  func bringForward(){
    guard let w=window else{return}
    if NSApp.isHidden {NSApp.unhide(nil)}
    if w.isMiniaturized {w.deminiaturize(nil)}
    #if CHECKS
    w.setFrameOrigin(NSPoint(x:-30000,y:-30000))
    w.orderBack(nil)
    #else
    w.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps:true)
    #endif
  }
  func show(controller c:Controller,page:Page = .home){
    let next:Page = !fanControlAvailable && (page == .display || page == .curve) ? .home : page
    if window != nil {editing?.page=next;editing?.update(c);bringForward();return}
    let model=EditorModel();model.page=next;model.update(c);editing=model
    let host=NSHostingController(rootView:Desk().environmentObject(model))
    let w=NSWindow(contentViewController:host)
    w.styleMask=[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView]
    w.title="Owlid"
    w.titlebarAppearsTransparent=true
    w.titleVisibility = .hidden
    w.isMovableByWindowBackground=true
    w.contentMinSize=NSSize(width:753,height:548)
    let bounds=NSScreen.main?.visibleFrame.size ?? NSSize(width:1024,height:750)
    w.setContentSize(.init(width:min(bounds.width-16,next == .curve ? 1000:862),height:min(bounds.height-12,next == .curve ? 778:665)))
    w.center();w.isReleasedWhenClosed=false;w.delegate=self;window=w
    #if PREVIEW
    if CommandLine.arguments.contains("--light"){w.appearance=NSAppearance(named:.aqua)}
    if CommandLine.arguments.contains("--dark"){w.appearance=NSAppearance(named:.darkAqua)}
    #endif
    bringForward();w.makeFirstResponder(nil)
  }
  func confirmDiscard()->Bool{
    guard let model=editing,model.dirty else{return true}
    if model.flush() {return true}
    let a=NSAlert();a.messageText=L("These changes could not be saved. Discard them?");a.addButton(withTitle:L("Continue editing"));a.addButton(withTitle:L("Discard changes"))
    guard a.runModal() == .alertSecondButtonReturn else{return false}
    model.reload(model.controller)
    return true
  }
  func windowShouldClose(_ sender:NSWindow)->Bool{confirmDiscard()}
  func windowWillClose(_ notification:Notification){window=nil;editing=nil}
  func duplicate(_ model: EditorModel, _ c: Controller) {
    guard model.flush() else{return}
    var presets = loadPresets()
    var name = model.name
    guard name == loadConfig().activePreset else {
      alertError(L("The active preset changed. Close and reopen the window."))
      return
    }
    guard let d=model.draft, presets[name] != nil else {alertError(L("Reload the preset"));return}
    if let issue=d.error {alertError(issue);return}
    if d.mode=="curve" && !model.sensors.contains(d.sensor) {
      alertError(L("Choose an available temperature sensor"))
      return
    }
    do {
      let a = NSAlert()
      a.messageText = L("Duplicate preset")
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
      field.placeholderString = L("Preset name")
      a.accessoryView = field
      a.addButton(withTitle: L("Save"))
      a.addButton(withTitle: L("Cancel"))
      a.window.initialFirstResponder = field
      guard a.runModal() == .alertFirstButtonReturn else { return }
      name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name.count <= 40, presets[name] == nil else {
        alertError(L("Use an unused name with 1–40 characters"))
        return
      }
    }
    presets=loadPresets()
    guard presets[name]==nil, !presets.isEmpty else {alertError(L("The preset changed. Nothing was duplicated."));return}
    presets[name]=d.result
    guard savePresets(presets) else {
      alertError(L("Could not write the preset file"))
      return
    }
    saveActivePreset(name)
    guard loadConfig().activePreset == name else {
      alertError(L("Preset saved, but switching failed"))
      return
    }
    c.lastTarget.removeAll()
    c.tick()
    (NSApp.delegate as? AppDelegate)?.updateUI()
    model.reload(c)
  }
  private func alertError(_ msg: String) {
    let a = NSAlert()
    a.messageText = L("Could not apply")
    a.informativeText = msg
    a.alertStyle = .warning
    a.addButton(withTitle: L("OK"))
    a.runModal()
  }
}
