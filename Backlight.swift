import AppKit
import IOKit.pwr_mgt

// Only the built-in, currently online panel can be targeted.
struct Panel {
  let id:CGDirectDisplayID
  let brightness:Float
  let alone:Bool
}

final class Backlight {
  typealias ReadFn = @convention(c) (UInt32,UnsafeMutablePointer<Float>) -> Int32
  typealias WriteFn = @convention(c) (UInt32,Float) -> Int32
  private let lib=dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",RTLD_NOW)
  private lazy var get:ReadFn?=lib.flatMap{dlsym($0,"DisplayServicesGetBrightness")}.map{unsafeBitCast($0,to:ReadFn.self)}
  private lazy var set:WriteFn?=lib.flatMap{dlsym($0,"DisplayServicesSetBrightness")}.map{unsafeBitCast($0,to:WriteFn.self)}
  private var assertion:IOPMAssertionID=0
  let prefs:UserDefaults
  var timer:Timer?
  var issue:String?
  private var baseline:Float?
  private var dimmed=false
  private var old:Float?{
    get{(prefs.object(forKey:"panelBeforeDim") as? NSNumber)?.floatValue}
    set{prefs.set(newValue,forKey:"panelBeforeDim")}
  }
  var enabled:Bool {prefs.bool(forKey:"dimClosed")}
  var available:Bool {self.get != nil && self.set != nil && (panel() != nil || old != nil || enabled)}
  #if CHECKS
  var testPanel:Panel?
  var rejectWrite=false
  var holding=false
  var writes:[Float]=[]
  var testClosed:Bool?=false
  #endif
  init(){
    #if CHECKS || PREVIEW
    prefs=UserDefaults(suiteName:"local.LidControl.test.\(UUID().uuidString)")!
    #else
    prefs = .standard
    #endif
  }
  func panel()->Panel? {
    #if CHECKS
    return testPanel
    #else
    var ids=[UInt32](repeating:0,count:32),n:UInt32=0
    guard CGGetOnlineDisplayList(32,&ids,&n) == .success, let id=ids.prefix(Int(n)).first(where:{CGDisplayIsBuiltin($0) != 0}) else{return nil}
    var v:Float=0
    guard get?(id,&v)==0, (0...1).contains(v) else{return nil}
    return Panel(id:id,brightness:v,alone:n==1)
    #endif
  }
  func write(_ value:Float,_ p:Panel)->Bool{
    #if CHECKS
    guard !rejectWrite else{return false}
    writes.append(value);testPanel=Panel(id:p.id,brightness:value,alone:p.alone);return true
    #elseif PREVIEW
    return false
    #else
    guard CGDisplayIsBuiltin(p.id) != 0,CGDisplayIsOnline(p.id) != 0,(0...1).contains(value) else{return false}
    return set?(p.id,value)==0
    #endif
  }
  func hold(_ on:Bool) {
    #if CHECKS
    holding=on
    #elseif !PREVIEW
    if on && assertion==0 {
      let r=IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Keep the internal display awake while the lid is closed" as CFString,&assertion)
      if r != kIOReturnSuccess {assertion=0;issue=L("The system did not allow display idle sleep to be blocked")}
    } else if !on && assertion != 0 {IOPMAssertionRelease(assertion);assertion=0}
    #endif
  }
  func restore(){
    hold(false)
    dimmed=false
    issue=nil
    guard let prev=old else{return}
    guard let p=panel() else {issue=L("Waiting for the internal display to reconnect");return}
    if abs(p.brightness-prev)<0.01 || (write(prev,p) && abs((panel()?.brightness ?? -1)-prev)<0.03){
      old=nil;issue=nil;baseline=prev
    } else {issue=L("Brightness was not restored. Use the keyboard brightness keys.")}
  }
  func run(_ c:Controller,awake:Bool){
    #if CHECKS
    let closed=testClosed
    #else
    let closed=c.lidState()
    #endif
    guard awake,closed == true else {
      restore()
      if closed == false,enabled,old==nil,let p=panel(){baseline=p.brightness}
      if !enabled {baseline=nil}
      return
    }
    if !enabled && old != nil {restore()}
    guard let p=panel() else {
      hold(false)
      issue=L("The internal display is offline or its brightness is unreadable. The display cannot be kept awake.")
      return
    }
    // Never keep an external display awake. The assertion is scoped to a
    // closed, awake laptop with its built-in display as the only display.
    if old==nil || enabled {issue=nil}
    hold(p.alone)
    guard enabled else {baseline=nil;return}
    if !dimmed || p.brightness>0.01 {
      let hadBackup=old != nil
      if !hadBackup {old=baseline ?? p.brightness}
      guard write(0,p) else{
        if !hadBackup {old=nil}
        issue=L("The internal display rejected the brightness change")
        return
      }
      dimmed=true
    }
  }
  func schedule(_ app:AppDelegate){
    run(app.controller,awake:app.lidValue==true)
    guard enabled || old != nil || app.lidValue==true else {
      timer?.invalidate();timer=nil;return
    }
    guard timer?.isValid != true else{return}
    let t=Timer(timeInterval:0.5,repeats:true){[weak app,weak self] timer in
      guard let self,let app else{timer.invalidate();return}
      self.run(app.controller,awake:app.lidValue==true)
      if !self.enabled && self.old==nil && app.lidValue != true {timer.invalidate()}
    }
    t.tolerance=0.07;timer=t;RunLoop.main.add(t,forMode:.common)
  }
}

extension AppDelegate {
  @objc func toggleDim(){
    if !backlight.enabled && !backlight.available {message(L("Internal display brightness is temporarily unavailable"));return}
    backlight.prefs.set(!backlight.enabled,forKey:"dimClosed")
    if !backlight.enabled {backlight.issue=nil;backlight.restore()}
    backlight.schedule(self)
    updateUI()
  }
}
