import SwiftUI
import AppKit

extension Color {
 static let lumen=Color(red:1,green:232.0/255,blue:197.0/255)
}

// Wake.png occupies 0...69. Rest.png follows in reading order.
struct MusePose: Equatable, CaseIterable {
  let rawValue: Int
  private init(_ index: Int) { rawValue = index }
  static let allCases = (0...316).map(MusePose.init)
  static let idle = MusePose(37), smile = MusePose(43), lift = MusePose(53)
  static let hello = MusePose(59), wave = MusePose(69)
  static let listen = MusePose(91), beam = MusePose(115), wink = MusePose(121)
  static let closed = MusePose(127)
  static let inhale = MusePose(208), rest = MusePose(262), exhale = MusePose(316)

  // Only keep a short run of decoded cels. The menu and home view share the limit.
  private static let cache: NSCache<NSNumber, NSImage> = {
    let images = NSCache<NSNumber, NSImage>()
    images.totalCostLimit = 24 * 1024 * 1024
    return images
  }()
  func image(small: Bool) -> NSImage? {
    let key = NSNumber(value: rawValue * 2 + (small ? 1 : 0))
    if let hit = Self.cache.object(forKey: key) { return hit }
    let size = small ? "compact" : "regular"
    guard let url = Bundle.main.url(forResource: "\(size)-\(rawValue)", withExtension: "png",
                                    subdirectory: "OwlidV7"),
          let image = NSImage(contentsOf: url) else { return nil }
    let side = small ? 272 : 448
    Self.cache.setObject(image, forKey: key, cost: side * side * 4)
    return image
  }
}

struct MuseMotion {
  static let fps = 60.0
  static let breath = 3.6
  let awake: Bool
  let intro: [MusePose]

  // A transition starts on the current cel, even halfway through a wave or nod.
  // Each lead-in stops one tick before the shared destination.
  private static func path(_ start: Int, _ end: Int) -> [MusePose] {
    stride(from: start, to: end, by: start < end ? 1 : -1).map { MusePose.allCases[$0] }
  }
  private static func hold(_ pose: MusePose, _ ticks: Int) -> [MusePose] {
    Array(repeating: pose, count: ticks)
  }
  static let greeting: [MusePose] = {
    var frames = hold(.idle, 8) + path(37,43) + hold(.smile,4) + path(43,59)
    for _ in 0..<2 {
      frames += hold(.hello,2) + path(59,69) + hold(.wave,4) + path(69,59)
    }
    frames += hold(.hello,2) + path(59,43) + hold(.smile,8) + path(43,37)
    return frames
  }()
  static let idle: [MusePose] = {
    var frames = hold(.idle,720)
    func place(_ offset: Int, _ run: [MusePose]) {
      frames.replaceSubrange(offset..<(offset + run.count), with: run)
    }
    let blink = path(122,127) + hold(.closed,3) + path(126,121)
    place(66, blink)
    var glance = path(70,91) + hold(.listen,16) + path(92,115)
    glance += hold(.beam,14) + path(116,121) + hold(.wink,10) + path(120,115)
    glance += hold(.beam,18) + path(42,37)
    place(192, glance)
    place(444, blink)
    place(564, path(38,43) + hold(.smile,36) + path(42,37))
    return frames
  }()
  // Start halfway through an exhale so the head settles into the first breath.
  static let sleep = path(262,316) + path(316,208) + path(208,262)
  static let descent = path(128,208)

  private static func toIdle(_ pose: MusePose) -> [MusePose] {
    let i = pose.rawValue
    switch i {
    case 0...69: return path(i,37)
    case 70...91: return path(i,69)
    case 92...121: return path(i,115) + [.beam] + path(42,37)
    case 122...127: return path(i,121)
    case 128...207: return path(i,127)
    default: return path(i,262) + [.rest] + path(0,37)
    }
  }

  init(awake: Bool, from source: MusePose? = nil) {
    self.awake = awake
    guard let source else {
      intro = awake ? Self.greeting : []
      return
    }
    let i = source.rawValue
    if awake {
      intro = Self.toIdle(source) + Self.greeting
    } else if i < 37 {
      intro = Self.path(i,-1)
    } else if i >= 208 {
      intro = Self.path(i,262)
    } else if i >= 128 {
      intro = Self.path(i,208)
    } else {
      intro = Self.toIdle(source) + [.idle] + Self.descent
    }
  }

  func tick(_ elapsed: Double) -> Int { max(0, Int(floor(elapsed * Self.fps + 0.0001))) }
  func pose(at frame: Int) -> MusePose {
    if frame < intro.count { return intro[frame] }
    let loop = awake ? Self.idle : Self.sleep
    return loop[(frame - intro.count) % loop.count]
  }
  func pose(atTime elapsed: Double, still: Bool = false) -> MusePose {
    if still { return awake ? .idle : .rest }
    return pose(at: tick(elapsed))
  }
  func sleepTime(_ elapsed: Double) -> Double {
    max(0, elapsed - Double(intro.count) / Self.fps)
  }
}

// Use absolute ticks to avoid drift. Skip held drawings in the awake loop.
struct MuseSchedule: TimelineSchedule {
  let start: Date
  let motion: MuseMotion
  func entries(from date: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
    if mode == .lowFrequency {
      return AnySequence(PeriodicTimelineSchedule(from: date, by: 1).entries(from: date, mode: mode))
    }
    return AnySequence(sequence(first: date) { previous -> Date? in
      let frame = motion.tick(previous.timeIntervalSince(start))
      var next = frame + 1
      if motion.awake {
        let pose = motion.pose(at: frame)
        while next <= frame + MuseMotion.idle.count && motion.pose(at: next) == pose { next += 1 }
      }
      return start.addingTimeInterval(Double(next) / MuseMotion.fps)
    })
  }
}

struct OwlMark: View {
  let lit: Bool
  var small = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var start = Date()
  @State private var motion: MuseMotion
  init(lit: Bool, small: Bool = false) {
    self.lit = lit
    self.small = small
    _motion = State(initialValue: MuseMotion(awake: lit))
  }
  var body: some View {
    Group {
      if reduce {
        OwlFrame(small: small, motion: MuseMotion(awake: lit), still: true)
      } else {
        TimelineView(MuseSchedule(start: start, motion: motion)) { clock in
          OwlFrame(small: small, motion: motion, time: max(0, clock.date.timeIntervalSince(start)))
        }.id(start)
      }
    }
    .aspectRatio(234/145, contentMode: .fit)
    .accessibilityHidden(true)
    .onAppear { motion = MuseMotion(awake: lit); start = Date() }
    .onChange(of: lit) { target in
      let now = Date()
      let current = motion.pose(atTime: now.timeIntervalSince(start), still: reduce)
      motion = MuseMotion(awake: target, from: current)
      start = now
    }
  }
}

struct OwlFrame: View {
  var small: Bool
  var motion: MuseMotion
  private var power: Double { motion.awake ? 1 : 0 }
  var time: Double = 0
  var still = false
  @Environment(\.colorScheme) private var scheme
  static func ease(_ x: Double) -> Double {
    let f = min(1, max(0, x))
    return f * f * (3 - 2 * f)
  }
  var body: some View {
    let pose = motion.pose(atTime: time, still: still)
    let sprite = pose.image(small: small)
    Canvas { ctx, s in
      let scale = min(s.width/234, s.height/145)
      ctx.translateBy(x: s.width/2, y: (s.height-145*scale)/2)
      ctx.scaleBy(x: scale, y: scale)
      if let sprite {
        ctx.draw(Image(nsImage: sprite).interpolation(.high),
                 in: CGRect(x: -61, y: 1.5, width: 122, height: 122))
      }
      if !motion.awake { snooze(ctx, Color.warm) }
      computer(ctx, scheme == .dark, scale, Color.lumen)
    }.aspectRatio(234/145, contentMode: .fit)
  }

  private func snooze(_ original:GraphicsContext,_ color:Color) {
    let seconds = motion.sleepTime(time)
    for i in 0..<3 {
      let phase = seconds / MuseMotion.breath - Double(i) / 3
      if !motion.intro.isEmpty && phase < 0 { continue }
      let u = phase - floor(phase)
      let opacity=Self.ease(u*6)*Self.ease((1-u)*5)*(1-power)
      var z=original
      z.opacity=opacity
      z.translateBy(x:55+44*u+1.8*sin(u*8),y:67-64*u)
      z.rotate(by:.degrees(-11+19*u))
      let pitch=(small ? 1.6:1.28)+u*1.28
      var glyph=Path()
      for row in 0..<7 {
        for col in 0..<6 where row==0 || row==6 || col==5-Int((Double(row)*5/6).rounded()) {
          glyph.addEllipse(in:.init(x:Double(col)*pitch,y:Double(row)*pitch,width:pitch*0.89,height:pitch*0.89))
        }
      }
      z.fill(glyph,with:.color(color))
    }
  }
  private func computer(_ original:GraphicsContext,_ dark:Bool,_ scale:Double,_ glow:Color){
    var g=original
    func metal(_ tones:[Double],_ top:Double,_ bottom:Double)->GraphicsContext.Shading {
      .linearGradient(Gradient(colors:tones.map {Color(white:$0)}),startPoint:.init(x:0,y:top),endPoint:.init(x:0,y:bottom))
    }
    for x in [-84.0,68.0] {
      g.fill(Path(roundedRect:.init(x:x,y:130.2,width:16,height:2.2),cornerRadius:1.1),with:.color(Color(white:dark ? 0.43:0.23)))
    }
    var chassis=Path()
    chassis.move(to:.init(x:-101,y:123))
    chassis.addLine(to:.init(x:101,y:123))
    chassis.addLine(to:.init(x:101,y:125))
    chassis.addQuadCurve(to:.init(x:95,y:130.8),control:.init(x:101,y:130.8))
    chassis.addLine(to:.init(x:-95,y:130.8))
    chassis.addQuadCurve(to:.init(x:-101,y:125),control:.init(x:-101,y:130.8))
    chassis.closeSubpath()
    g.fill(chassis,with:metal(dark ? [0.84,0.69,0.38]:[0.67,0.54,0.30],123,131))
    var notch=Path()
    notch.move(to:.init(x:-21,y:123))
    notch.addCurve(to:.init(x:-15,y:125.9),control1:.init(x:-20,y:125.2),control2:.init(x:-18.2,y:125.9))
    notch.addLine(to:.init(x:15,y:125.9))
    notch.addCurve(to:.init(x:21,y:123),control1:.init(x:18.2,y:125.9),control2:.init(x:20,y:125.2))
    g.fill(notch,with:metal([0.29,0.63],123,126))
    g.stroke(notch,with:.color(.white.opacity(0.55)),lineWidth:0.42)
    var cover=Path()
    cover.move(to:.init(x:-101,y:122.5))
    cover.addQuadCurve(to:.init(x:-97.4,y:119.5),control:.init(x:-101,y:119.5))
    cover.addLine(to:.init(x:97.4,y:119.5))
    cover.addQuadCurve(to:.init(x:101,y:122.5),control:.init(x:101,y:119.5))
    cover.closeSubpath()
    g.fill(cover,with:metal(dark ? [0.98,0.68]:[0.79,0.47],119.5,122.5))
    let seam=Path(roundedRect:.init(x:-101,y:122.1,width:202,height:1.18),cornerRadius:0.55)
    g.fill(seam,with:.color(Color(white:0.12)))
    if power>0 {
      g.opacity=power
      g.drawLayer {layer in
        layer.addFilter(.blur(radius:2.6*scale))
        layer.fill(Path(roundedRect:.init(x:-99,y:121.2,width:198,height:3.0),cornerRadius:1.4),with:.color(glow.opacity(0.78)))
      }
      g.fill(seam,with:.color(glow))
    }
  }
}
struct OwlWordmark:View {
  let size:CGFloat
  var body:some View {
    Text("Owlid").font(.custom("Georgia-BoldItalic",size:size))
      .tracking(-1.15*size/26).fixedSize().padding(.trailing,2)
  }
}

struct BrandHeader:View {
  var body:some View {
    HStack(spacing:8) {
      if let url=Bundle.main.url(forResource:"AppIcon",withExtension:"icns"),let icon=NSImage(contentsOf:url) {
        Image(nsImage:icon).resizable().interpolation(.high).frame(width:39,height:39).accessibilityHidden(true)
      }
      OwlWordmark(size:26)
    }.padding(.leading,10).padding(.top,48).padding(.bottom,29)
  }
}

struct CompactView:View {
 static let panelWidth:CGFloat = 310
 static let cardWidth:CGFloat = panelWidth - 28
 static let cardContentWidth:CGFloat = cardWidth - 30
 @EnvironmentObject var m:EditorModel
 @Environment(\.colorScheme) var scheme
 var body:some View{
  let dark=scheme == .dark
  let lit=m.lid==true
  VStack(spacing:0){
   ZStack(alignment:.top){
    VStack(spacing:2){
      OwlMark(lit:lit,small:true).frame(width:148,height:92)
      OwlWordmark(size:19)
    }
    HStack{
      Button{m.app.quick.dismiss();m.app.openGeneral()}label:{Image(systemName:"gearshape").font(.system(size:17,weight:.medium)).frame(width:33,height:33).background(Color.typeInk.opacity(0.055),in:Circle())}
       .help(L("General")).accessibilityLabel(L("General"))
      Spacer()
    }.buttonStyle(.plain)
   }.padding(.horizontal,3).padding(.bottom,16)
   VStack(spacing:0){
     line(lit ? "sun.max":"moon",L("Keep awake with lid closed"),lit){m.setLid($0)}
     Divider().padding(.horizontal,13)
     line("sun.min",L("Set brightness to 0 when closed"),m.dim){_ in m.app.toggleDim()}
     if m.dim && !lit || m.dimIssue != nil {
       Text(m.dimIssue ?? L("Active while closed-lid wake is enabled")).font(.caption).foregroundStyle(Color.softInk).padding(.bottom,10)
     }
     if fanControlAvailable {
       Divider().padding(.horizontal,13)
       FanControls(compact:true)
     }
   }.frame(width:Self.cardWidth,alignment:.leading)
     .transaction { transaction in transaction.animation = nil }
     .background(Color.surface.opacity(dark ? 0.6:0.77),in:RoundedRectangle(cornerRadius:18))
     .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(Color.typeInk.opacity(0.10),lineWidth:0.8))
   if fanControlAvailable {
     HStack(spacing:0){
       let metricWidth = (Self.cardWidth - 1) / 2
       let k=m.bar.sensor=="off" ? "cpu":m.bar.sensor
       Button{m.app.quick.dismiss();m.app.openDisplay()}label:{
         Label(m.scale.text(m.thermal.read(k)),systemImage:"thermometer.medium")
           .frame(width:metricWidth,alignment:.leading).contentShape(Rectangle())
       }.help(Thermal.label(k)+" · Menu bar")
       Divider().frame(height:15)
       Button{m.app.quick.dismiss();m.app.openCurve()}label:{
         Label(speed,systemImage:"fan")
           .frame(width:metricWidth,alignment:.leading).contentShape(Rectangle())
       }.help(L("Open fan curve"))
     }.frame(width:Self.cardWidth)
      .buttonStyle(.plain).font(.system(size:12,weight:.medium,design:.rounded)).monospacedDigit()
      .foregroundStyle(Color.softInk).padding(.top,14).padding(.bottom,2)
   }
   Button{m.app.showMainWindow()}label:{
     HStack(spacing:9){
       Image(systemName:"macwindow").frame(width:20)
       Text(L("Open main window")).font(.system(size:14,weight:.medium))
       Spacer()
       Image(systemName:"arrow.up.forward").font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk)
     }.padding(.horizontal,15).frame(height:39).background(Color.typeInk.opacity(0.065),in:RoundedRectangle(cornerRadius:12))
       .contentShape(Rectangle())
   }.buttonStyle(.plain).padding(.top,12)
  }.padding(14).frame(width:Self.panelWidth)
    .foregroundStyle(Color.typeInk)
    .background(.regularMaterial,in:RoundedRectangle(cornerRadius:28,style:.continuous))
    .background(Color.sheet.opacity(0.84),in:RoundedRectangle(cornerRadius:28,style:.continuous))
    .overlay(RoundedRectangle(cornerRadius:28,style:.continuous).strokeBorder(Color.typeInk.opacity(0.19),lineWidth:0.8))
 }
 var speed:String{
   var b=m.bar
   b.display = .fanSpeed
   b.sensor="off";b.units=true
   if b.fan=="off"{b.fan="fast"}
   return b.title(m.thermal,m.readings,fanAvailable:true)
 }
 func line(_ icon:String,_ title:String,_ value:Bool,_ action:@escaping (Bool)->Void)->some View{
     HStack(spacing:10){
     Image(systemName:icon).font(.system(size:16,weight:.medium)).frame(width:20)
     Text(title).font(.system(size:14,weight:.medium))
       .frame(width:Self.cardContentWidth - 20 - 20 - 52,alignment:.leading)
       .multilineTextAlignment(.leading)
     if m.busy && title==L("Keep awake with lid closed"){
       ProgressView().controlSize(.small).frame(width:52,alignment:.center)
     } else {
       Flip(title,value,action).frame(width:52,alignment:.center)
     }
   }.frame(width:Self.cardContentWidth,height:48,alignment:.leading).padding(.horizontal,15)
 }
}
final class QuickWindow:NSPanel {
 override var canBecomeKey:Bool {true}
 override var canBecomeMain:Bool {false}
}
final class Quick:NSObject {
 var panel:QuickWindow?
 var model:EditorModel?
 var global:Any?
 var local:Any?
 var epoch=0
 var open=false
 func show(_ app:AppDelegate,nearButton:Bool=true){
   if open {dismiss();return}
   app.updateLidSleepItem()
   let m=EditorModel();m.update(app.controller);model=m
   let host=NSHostingView(rootView:CompactView().environmentObject(m))
   let w=QuickWindow(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
   w.isOpaque=false;w.backgroundColor = .clear;w.hasShadow=true;w.isReleasedWhenClosed=false
   w.level = .popUpMenu;w.hidesOnDeactivate=false;w.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
   let anchor=app.statusItem.button?.window?.frame
   let mouse=NSEvent.mouseLocation
   let screen=NSScreen.screens.first(where:{$0.frame.contains(mouse)}) ?? NSScreen.main!
   let bounds=screen.visibleFrame
   let center=nearButton ? anchor?.midX ?? mouse.x : mouse.x
   let top=nearButton ? min(screen.frame.maxY,anchor?.minY ?? bounds.maxY)-6:min(bounds.maxY-5,mouse.y+30)
   w.contentView=host
   func rect()->NSRect{
     let h=host.fittingSize.height
     let width = CompactView.panelWidth
     return NSRect(x:min(max(bounds.minX+8,center-width/2),bounds.maxX-width-8).rounded(),y:max(bounds.minY+8,top-h).rounded(),width:width,height:h)
   }
   let frame=rect()
   host.frame=NSRect(origin:.zero,size:frame.size)
   panel=w;open=true;epoch+=1
   let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
   w.setFrame(frame.offsetBy(dx:0,dy:motion ? 7:0),display:true)
   w.alphaValue=motion ? 0:1
   #if CHECKS
   w.setFrameOrigin(NSPoint(x:-30000,y:-30000))
   w.orderBack(nil)
   #else
   w.makeKeyAndOrderFront(nil)
   #endif
   if motion {NSAnimationContext.runAnimationGroup{a in
     a.duration=0.17;a.timingFunction=CAMediaTimingFunction(name:.easeOut)
     w.animator().alphaValue=1
     w.animator().setFrame(frame,display:true)
   }}
   let events:NSEvent.EventTypeMask=[.leftMouseDown,.rightMouseDown,.otherMouseDown]
   global=NSEvent.addGlobalMonitorForEvents(matching:events){[weak self] _ in self?.dismiss()}
   local=NSEvent.addLocalMonitorForEvents(matching:[events,.keyDown]){[weak self,weak app] e in
     if e.type == .keyDown {
       if e.keyCode==53 {self?.dismiss();return nil}
     }else if e.window !== self?.panel && e.window !== app?.statusItem.button?.window {self?.dismiss()}
     return e
   }
 }
 func sync(_ c:Controller){
   guard open, panel != nil else{return}
   model?.update(c)
 }
 func dismiss(){
   if let global=global{NSEvent.removeMonitor(global)}
   if let local=local{NSEvent.removeMonitor(local)}
   self.global=nil;self.local=nil;open=false;model=nil
   guard let w=panel else{return}
   panel=nil
   if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {w.orderOut(nil);return}
   NSAnimationContext.runAnimationGroup({a in a.duration=0.11;w.animator().alphaValue=0},completionHandler:{w.orderOut(nil)})
 }
}
