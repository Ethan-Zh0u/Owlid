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
      guard let value=Double(rpm), validRange.contains(value),value.rounded()==value else {return "请输入范围内的整数转速"}
    }
    let v = points
    if v.count < 2 || v.count != nodes.count { return nodes.first?.unit == .fahrenheit ? "请检查温度（32–230°F）和转速" : "请检查温度（0–110°C）和转速" }
    if v.contains(where: { !validRange.contains($0[1]) }) { return "转速超出该风扇范围" }
    for (a, b) in zip(v, v.dropFirst()) {
      if a[0] >= b[0] { return "温度必须从低到高，不能重复" }
      if a[1] > b[1] { return "升温时目标转速不能降低" }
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
    Preset(description:"自定义预设",sensor:sensor,fans:nil,curve:points,perFan:nil,
           fixedRPM:mode=="fixed" ? Double(rpm):nil)
  }
}

enum Page:String,CaseIterable,Identifiable {
  case home="合盖控制",curve="风扇曲线",display="菜单栏显示",general="通用设置"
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
    guard d.mode=="fixed" || sensors.contains(d.sensor) else {saveIssue="请选择可用的温度传感器";return false}
    var presets=loadPresets()
    guard loadConfig().activePreset==name,let original=presets[name],original==savedPreset else {
      saveIssue="预设已变化，请重新载入";return false
    }
    if original.perFan != nil {
      let backup=configDir.appendingPathComponent("presets-before-unified-"+UUID().uuidString+".json")
      do {try FileManager.default.copyItem(at:presetsFile,to:backup)}
      catch {saveIssue="旧预设备份失败，未更改原文件";return false}
    }
    let next=d.result
    presets[name]=next
    guard savePresets(presets) else {saveIssue="写入失败，仍使用上次设置";return false}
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
  var barTitle:String{bar.title(thermal,readings)}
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
    if isPro,let preset=savedPreset?.unified(named:name),
       let plan=FanPlan(preset,fans:c.lastFans,fallback:loadConfig().sensor) {
      setDraft(FanDraft(plan),scale:c.bar.scale)
    } else {setDraft(nil,scale:c.bar.scale)}
    baseline=signature
  }
  func update(_ c:Controller){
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
      fanNotice="检测到其他风扇调速软件"
      stateText="请在另一款软件中恢复自动并退出。Owlid 会自动重新检测。"
    } else if c.hasPendingRelease && !c.enabled {
      fanMode = .retrying
      fanNotice="正在将风扇交还给 macOS"
      stateText="上次恢复没有成功，Owlid 会继续重试。请保持应用运行。"
    } else if c.enabled {
      fanMode = .custom
      stateText=c.statusIssue ?? (c.waiting ? "开盖时由系统调速，合盖后自动启用预设" : "")
    } else if c.verifiedAuto {
      fanMode = .system
      stateText=c.statusIssue ?? ""
    } else if c.completeFanModes && !c.unownedManual.isEmpty {
      fanMode = .manual
      let fans=c.unownedManual
      fanNotice = (fans.count == 1 ? c.manualNames : "两侧风扇") + "仍处于手动模式"
      let targets=fans.map { fan in
        (fans.count == 1 ? "" : fanLabel(fan.id,c.lastFans.count)+" ") + "\(Int(fan.target)) RPM"
      }.joined(separator:"、")
      stateText="目标转速 \(targets)。" + (c.statusIssue ?? "Owlid 未在调速。请先退出其他调速工具。")
    } else {
      fanMode = .unreadable
      fanNotice="无法读取完整的风扇状态"
      stateText="Owlid 已暂停调速。请重新检测，仍然失败时请重启 Mac。"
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
    let next:Page = !isPro && (page == .display || page == .curve) ? .home : page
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
    let a=NSAlert();a.messageText="这次修改无法保存，要放弃修改吗？";a.addButton(withTitle:"继续编辑");a.addButton(withTitle:"放弃修改")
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
      alertError("当前预设已改变，请关闭窗口重新打开")
      return
    }
    guard let d=model.draft, presets[name] != nil else {alertError("请重新读取预设");return}
    if let issue=d.error {alertError(issue);return}
    if d.mode=="curve" && !model.sensors.contains(d.sensor) {
      alertError("请选择可用的温度传感器")
      return
    }
    do {
      let a = NSAlert()
      a.messageText = "复制为新预设"
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
      field.placeholderString = "预设名称"
      a.accessoryView = field
      a.addButton(withTitle: "保存")
      a.addButton(withTitle: "取消")
      a.window.initialFirstResponder = field
      guard a.runModal() == .alertFirstButtonReturn else { return }
      name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name.count <= 40, presets[name] == nil else {
        alertError("请使用未占用的名称，长度为 1–40 个字符")
        return
      }
    }
    presets=loadPresets()
    guard presets[name]==nil, !presets.isEmpty else {alertError("预设已变化，未复制");return}
    presets[name]=d.result
    guard savePresets(presets) else {
      alertError("无法写入预设文件")
      return
    }
    saveActivePreset(name)
    guard loadConfig().activePreset == name else {
      alertError("预设已保存，切换失败")
      return
    }
    c.lastTarget.removeAll()
    c.tick()
    (NSApp.delegate as? AppDelegate)?.updateUI()
    model.reload(c)
  }
  private func alertError(_ msg: String) {
    let a = NSAlert()
    a.messageText = "无法应用"
    a.informativeText = msg
    a.alertStyle = .warning
    a.addButton(withTitle: "好")
    a.runModal()
  }
}
