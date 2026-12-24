import AppKit
import SwiftUI
import Charts

// Warm paper and ink follow the system appearance.
extension Color {
  static func ink(_ day:Int,_ night:Int)->Color {
    Color(nsColor:NSColor(name:nil){ appearance in
      let v=appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? night:day
      return NSColor(srgbRed:CGFloat(v>>16)/255,green:CGFloat((v>>8)&255)/255,blue:CGFloat(v&255)/255,alpha:1)
    })
  }
  static let sheet=ink(0xf6f5f0,0x101012)
  static let pane=ink(0xedece7,0x1c1c1e)
  static let surface=ink(0xfcfbf8,0x1c1c1e)
  static let rule=ink(0xdeddd8,0x414243)
  static let typeInk=ink(0x1c1c1e,0xf6f5f0)
  static let softInk=ink(0x626462,0xb1b2b1)
  static let warm=ink(0x63503a,0xffe8c5)
}
struct Surface<Content:View>:View{
  @ViewBuilder var content:()->Content
  var body:some View{
    VStack(spacing:0){content()}.frame(maxWidth:.infinity)
    .background(Color.surface,in:RoundedRectangle(cornerRadius:15))
    .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(Color.rule,lineWidth:0.8))
  }
}
struct Row<End:View>:View{
  let icon:String,title:String
  var note:String?
  @ViewBuilder var end:()->End
  init(_ icon:String,_ title:String,_ note:String?=nil,@ViewBuilder end:@escaping ()->End){
    self.icon=icon;self.title=title;self.note=note;self.end=end
  }
  var body:some View{
    HStack(spacing:12){
      Image(systemName:icon).font(.system(size:16,weight:.medium)).frame(width:21).accessibilityHidden(true)
      VStack(alignment:.leading,spacing:4){
        Text(title).font(.system(size:14,weight:.medium))
        if let note=note {Text(note).font(.system(size:12)).foregroundStyle(Color.softInk).fixedSize(horizontal:false,vertical:true)}
      }
      Spacer(minLength:8)
      end()
    }.padding(.horizontal,17).padding(.vertical,note == nil ? 13:15)
  }
}
struct Line:View {var body:some View{Rectangle().fill(Color.rule).frame(height:0.6).padding(.horizontal,16)}}
struct Sub:View {let text:String;init(_ t:String){text=t}
 var body:some View{Text(text).font(.system(size:13,weight:.semibold)).foregroundStyle(Color.softInk).padding(.leading,4)}
}
struct DotMatrixText:View {
 let text:String
 let size:CGFloat
 init(_ text:String,size:CGFloat=22){self.text=text;self.size=size}
 var body:some View{
   let font=Font.custom("Georgia-BoldItalic",size:size)
   Text(text)
     .font(font)
     .foregroundStyle(.clear)
     .overlay {
       Canvas { context, canvasSize in
         let spacing:CGFloat=1.75
         let radius:CGFloat=0.82
         var dots=Path()
         var y=radius
         while y < canvasSize.height {
           var x=radius
           while x < canvasSize.width {
             dots.addEllipse(in:CGRect(x:x-radius,y:y-radius,width:radius*2,height:radius*2))
             x += spacing
           }
           y += spacing
         }
         context.fill(dots,with:.color(.typeInk))
       }
     }
     .mask(Text(text).font(font).foregroundStyle(.white))
 }
}
struct Flip:View {
  var title:String;var value:Bool;var action:(Bool)->Void
  init(_ title:String,_ value:Bool,_ action:@escaping(Bool)->Void){self.title=title;self.value=value;self.action=action}
  var body:some View{Toggle(title,isOn:Binding(get:{value},set:action)).labelsHidden().toggleStyle(.switch).tint(Color.ink(0x1c1c1e,0x8d7b64)).accessibilityLabel(title)}
}
struct Desk:View {
 @EnvironmentObject var m:EditorModel
 var body:some View{
   HStack(spacing:0){
     VStack(alignment:.leading,spacing:0){
       BrandHeader()
       ForEach(Page.allCases.filter{fanControlAvailable || $0 == .home || $0 == .display || $0 == .general}){page in
         if page == .display {Divider().padding(.horizontal,10).padding(.vertical,11)}
         Button{m.page=page}label:{
           HStack(spacing:10){
             Image(systemName:page.icon).frame(width:20).font(.system(size:15))
             Text(L(page.rawValue)).font(.system(size:14,weight:page == m.page ? .semibold:.regular))
             Spacer()
           }.padding(.horizontal,12).frame(height:37).contentShape(Rectangle())
           .background(page == m.page ? Color.typeInk.opacity(0.105):Color.clear,in:RoundedRectangle(cornerRadius:10))
         }.buttonStyle(.plain).padding(.vertical,2).accessibilityAddTraits(page == m.page ? .isSelected:[])
       }
       Spacer()
       Button{
         m.app.quick.show(m.app,nearButton:false)
       }label:{
         HStack(spacing:10){Image(systemName:"menubar.arrow.up.rectangle").frame(width:20);Text(L("Quick menu"));Spacer();Image(systemName:"chevron.up.chevron.down").font(.caption)}
           .contentShape(Rectangle()).padding(.horizontal,11).frame(height:35)
       }.buttonStyle(.plain)
       Divider().padding(.vertical,12).padding(.horizontal,9)
       HStack(spacing:8){
         Circle().fill(m.lid==true ? Color.warm:Color.secondary).frame(width:7,height:7)
         Text(L(m.busy ? "Waiting for system authorization" : m.lid == nil ? "Status unknown":m.lid==true ? "Keep awake with lid closed":"Sleep allowed with lid closed"))
          .font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk)
       }.padding(.horizontal,10).padding(.bottom,22)
     }.padding(.horizontal,14).frame(width:182).background(Color.pane)
     Rectangle().fill(Color.rule).frame(width:0.65)
     VStack(alignment:.leading,spacing:17){
       HStack{
         if m.page == .home {
           DotMatrixText(L("Awake with the lid closed"))
             .accessibilityAddTraits(.isHeader)
         } else {
           Text(L(m.page.rawValue)).font(.system(size:22,weight:.semibold)).accessibilityAddTraits(.isHeader)
         }
         Spacer()
         if m.page == .curve && m.draft != nil {
           HStack(spacing:7){Text(L("Fan preset")).foregroundStyle(Color.softInk)
           Menu(presetLabel(m.name)){
             ForEach(loadPresets().keys.sorted(),id:\.self){key in
               Button{m.preset(key)}label:{if key==m.name{Label(presetLabel(key),systemImage:"checkmark")}else{Text(presetLabel(key))}}
             }
             Divider()
             Button(L("Duplicate as new preset…")){SettingsWindowManager.shared.duplicate(m,m.controller)}
           }.frame(width:119)}
         }
         if m.page == .home, let modelName = hardwareProfile.displayName {
           Label(L(modelName),systemImage:"laptopcomputer").font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk)
         }
       }.frame(height:32)
       switch m.page{
       case .home:Home()
       case .curve:
         GeometryReader{box in
           ScrollView{Curves(compact:box.size.width<610).frame(minHeight:max(615,box.size.height)).padding(.horizontal,2)}
         }
       case .display:DisplayPage()
       case .general:General()
       }
     }.padding(.horizontal,29).padding(.top,31).padding(.bottom,24)
     .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
     .background(Color.sheet)
   }.foregroundStyle(Color.typeInk).tint(Color.ink(0x1c1c1e,0xc8b89f)).ignoresSafeArea().frame(minWidth:750,minHeight:540)
 }
}

struct Home:View{
 @EnvironmentObject var m:EditorModel
 var body:some View{
  ScrollView{
   VStack(alignment:.leading,spacing:18){
    OwlMark(lit:m.lid==true).frame(maxWidth:.infinity).frame(height:188)
    Surface{
      Row("laptopcomputer",L("Keep awake with lid closed"),m.lid==nil ? L("Power settings are unavailable") : L("Keeps running with the lid closed. With only the internal display online, it also prevents display idle sleep.")){
        if m.busy{ProgressView().controlSize(.small)}
        else{Flip(L("Keep awake with lid closed"),m.lid==true,m.setLid).disabled(m.lid==nil)}
      }
      Line()
      Row("sun.min",L("Set internal display brightness to 0 when closed"),m.dimIssue ?? (m.dim && m.lid != true ? L("Waiting for Keep awake with lid closed.") : L("Works while closed-lid wake is active and restores brightness after opening."))){
        Flip(L("Set closed-lid brightness to zero"),m.dim){_ in m.app.toggleDim()}
      }
      Line()
      Row("circle.lefthalf.filled",L("Lid glass"),m.glassIssue ?? L("Gradually blurs the internal display as the lid closes while keeping the hinge area clear.")){
        Button(L("Preview")){m.app.previewGlass()}
          .controlSize(.small).help(L("Simulate one close and open cycle on the internal display"))
          .accessibilityLabel(L("Preview lid glass"))
        Flip(L("Lid glass"),m.glass,m.app.setGlass)
      }
    }
    if m.lid==true {
      Label(L("Wake remains enabled after the app exits. Turn it off before putting the Mac in a bag, or at least leave the bag partially open."),systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(Color.softInk)
    }
    if fanControlAvailable{
      HStack{
        Sub(L("Live monitor"));Spacer()
        Button{m.page = .curve}label:{HStack(spacing:4){Text(L("Fan curve"));Image(systemName:"chevron.right").font(.caption)}}.buttonStyle(.plain).foregroundStyle(Color.softInk)
      }
      VStack(spacing:0){
       Line()
       HStack(spacing:0){
         let controlSensor = m.draft?.mode == "curve" ? m.controlSensor : nil
         let temperatureKey = controlSensor ?? "cpu"
         let temperatureLabel = controlSensor.map { L("Control source") + " · " + Thermal.label($0) } ?? L("Temperature monitor · CPU maximum")
         metric("thermometer.medium",temperatureLabel,m.scale.text(m.thermal.read(temperatureKey)))
         ForEach(m.readings,id:\.id){fan in
           Divider().frame(height:39)
           metric("fan",fanLabel(fan.id,m.readings.count),String(Int(fan.rpm))+" RPM")
         }
       }.padding(.vertical,19)
      }
    }
    Text(L("macOS can still disable the internal display after the lid closes.")).font(.system(size:12)).foregroundStyle(Color.softInk).padding(.leading,4)
   }.padding(.bottom,6)
  }.scrollIndicators(.hidden)
 }
 func metric(_ symbol:String,_ name:String,_ value:String)->some View{
   VStack(alignment:.leading,spacing:6){
     Label(name,systemImage:symbol).font(.system(size:12)).foregroundStyle(Color.softInk)
     Text(value).font(.system(size:20,weight:.medium,design:.rounded)).monospacedDigit()
   }.frame(maxWidth:.infinity)
 }
}
struct SensorSelect:View{
 let keys:[String]
 let current:String
 var canHide=false
 var menuWidth:CGFloat=183
 var set:(String)->Void
 var body:some View{
  let groups=Dictionary(grouping:keys.filter{$0.hasPrefix("T")},by:{String($0.prefix(2)).lowercased()})
   Menu(Thermal.label(current)){
     if canHide{entry("off")}
     ForEach(keys.filter{!$0.hasPrefix("T")},id:\.self){key in entry(key)}
     Divider()
     ForEach(groups.keys.sorted(),id:\.self){group in
      Menu(L(["tp":"Performance cores","te":"Efficiency cores","tg":"GPU","tb":"Battery"][group] ?? "Other · "+group)){
         ForEach(groups[group] ?? [],id:\.self){key in entry(key)}
       }
     }
   }.frame(width:menuWidth,alignment:.trailing)
 }
 func entry(_ key:String)->some View{
   Button{set(key)}label:{if current==key{Label(Thermal.label(key),systemImage:"checkmark")}else{Text(Thermal.label(key))}}
 }
}
struct DisplayPage:View{
 @EnvironmentObject var m:EditorModel
 var body:some View{
  let currentDisplay = m.bar.effectiveDisplay(fanAvailable:fanControlAvailable)
   ScrollView{
    VStack(alignment:.leading,spacing:14){
     Surface{
       let preview = m.bar.effectiveDisplay(fanAvailable: fanControlAvailable) == .owlid || m.barTitle.isEmpty
         ? owlWordmarkImage(compact:false)
         : barImage(m.barTitle,compact:false)
       HStack(spacing:15){
        Text(L("Menu bar preview")).font(.system(size:13,weight:.medium))
        Spacer()
        HStack(spacing:15){
         if let image=preview { Image(nsImage:image).renderingMode(.template) }
         Image(systemName:"wifi");Image(systemName:"battery.75")
         Text(Date(),style:.time).fontWeight(.medium)
        }.padding(.horizontal,15).frame(height:38).background(.regularMaterial,in:Capsule()).overlay(Capsule().stroke(Color.rule))
       }.padding(18)
     }
     Sub(L("Displayed content"))
     Surface{
       Row("menubar.rectangle",L("Menu bar content"),L("Choose what appears beside the menu bar icons.")){
         Picker(L("Menu bar content"),selection:Binding(get:{currentDisplay},set:{value in
           m.change{
             $0.display=value
             if value == .temperature && $0.sensor == "off" {$0.sensor="cpu"}
             if value == .fanSpeed && $0.fan == "off" {$0.fan="fast"}
           }
         })){
           ForEach(BarDisplay.options(fanAvailable:fanControlAvailable),id:\.self){display in
             Text(display.label()).tag(display)
           }
         }.labelsHidden().frame(width:205)
       }
       if currentDisplay != .owlid {
         Line()
         if currentDisplay == .temperature || currentDisplay == .readings {
           Row("thermometer.medium",L("Temperature source")){
             if m.sensors.isEmpty {
               Text(L("Temperature source unavailable")).foregroundStyle(Color.softInk)
             } else {
               SensorSelect(keys:m.sensors,current:m.bar.sensor,canHide:currentDisplay == .readings){s in m.change{$0.sensor=s}}
             }
           }
         }
         if fanControlAvailable && (currentDisplay == .fanSpeed || currentDisplay == .readings) {
           Line()
           Row("fan",L("Fan speed")){
             Picker(L("Fan speed"),selection:Binding(get:{m.bar.fan},set:{s in m.change{$0.fan=s}})){
               Text(L("Hide fan speed")).tag("off")
               ForEach(m.readings,id:\.id){f in Text(fanLabel(f.id,m.readings.count)).tag(String(f.id))}
               if m.readings.count>1 {Text(L("Show both fans")).tag("both")}
               Text(L("Highest current speed")).tag("fast")
             }.labelsHidden().frame(width:183)
           }
         }
       }
     }
     if currentDisplay != .owlid {
       Sub(L("Units"))
       Surface{
         Row("ruler",L("Show menu bar units"),L("Turning this off hides units beside the numbers.")){
           Flip(L("Show menu bar units"),m.bar.units){on in m.change{$0.units=on}}
         }
         Line()
         Row("thermometer",L("Temperature unit")){
           Picker(L("Temperature unit"),selection:Binding(get:{m.scale},set:{unit in m.change{$0.scale=unit}})){
             ForEach(Scale.allCases,id:\.self){s in Text(s.label).tag(s)}
           }.pickerStyle(.segmented).frame(width:193).labelsHidden()
         }
         if fanControlAvailable {
           Line()
           Row("gauge.medium",L("Speed unit")){Text(L("RPM")).foregroundStyle(Color.softInk)}
         }
       }
       Text(L("The temperature unit is also used in the curve editor. Changing the menu bar sensor does not change the control source."))
          .foregroundStyle(Color.softInk).font(.callout).padding(.leading,4)
     }
    }
   }
 }
}
struct General:View{
 @EnvironmentObject var m:EditorModel
 var body:some View{
  ScrollView{
   VStack(alignment:.leading,spacing:12){
    Sub(L("Startup and runtime"))
    Surface{
     Row("power",L("Launch at login"),L("Starts in the background at login without opening the main window.")){
       Flip(L("Launch at login"),m.login){_ in m.app.toggleLogin()}
     }
     Line()
     Row("dock.rectangle",L("Show icon in Dock"),L("The main window remains available from the menu bar when this is off.")){
       Flip(L("Show icon in Dock"),m.dockIcon,m.app.setDockIcon)
     }
     Line()
     Row("macwindow",L("Keep running after closing the window")){Text(L("Enabled")).foregroundStyle(Color.softInk)}
    }
    if fanControlAvailable{
      Sub(L("Fans and sensors"))
      Surface{
        Row("lock.shield",L("Fan control helper")){
          if writableSMCPath != nil {Label(L("Installed"),systemImage:"checkmark.circle").foregroundStyle(Color.softInk)}
          else {Button(L("Authorize once…")){m.app.authorizeSystemSetup()}.help(L("Install the fan helper once and preserve the current closed-lid sleep setting"))}
        }
        Line()
        Row("thermometer.medium",L("Temperature sensors")){Button(L("Rescan")){m.app.scan()}}
        Line()
        Row("arrow.counterclockwise",L("Built-in fan presets")){Button(L("Restore defaults…")){m.app.restoreBuiltinPresets()}}
      }
    }
     Sub(L("Language"))
     Surface{
       Row("globe",L("Language"),L("Choose the language used by the local app.")){
         Picker(L("Language"),selection:Binding(get:{m.language},set:m.setLanguage)){
           ForEach(AppLanguage.allCases,id:\.self){ language in
             Text(language.displayName).tag(language)
           }
         }.pickerStyle(.segmented).frame(width:174).labelsHidden()
       }
     }
     Sub(L("About"))
    Surface{
     Row("laptopcomputer",L("Owlid"),L("Lid control and temperature monitoring")){Text(L("Version ")+appVersion).foregroundStyle(Color.softInk)}
    }
    HStack{Spacer();Button(L("Quit app")){m.app.quitApp()}}
   }
  }
 }
}
struct FanControls: View {
  @EnvironmentObject var m:EditorModel
  var compact=false

  var body: some View {
    if fanControlAvailable && m.fanMode.showsPicker {
      let behavior = fanControlBehavior(enabled:m.enabled, onlyClosed:m.onlyClosed, preset:m.name)
      if compact {
        // Keep the compact card on one stable vertical layout. ViewThatFits
        // can switch between horizontal and vertical arrangements when live
        // status text changes its measured width.
        VStack(alignment:.leading,spacing:8) {
          fanLabel.frame(width:CompactView.cardContentWidth,alignment:.leading)
          modePicker.frame(width:CompactView.cardContentWidth)
        }
        .frame(width:CompactView.cardContentWidth,alignment:.leading)
        .padding(.horizontal,15)
        .padding(.vertical,8)
      } else {
        let controlWidth:CGFloat = m.language == .chinese ? 220:300
        HStack(spacing:14) {
          modePicker.frame(width:controlWidth)
          curveBehavior(behavior)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
      }
      if compact {
        HStack(spacing:8) {
          Text(L("Use the curve with the lid closed")).font(.system(size:13,weight:.medium))
            .frame(width:CompactView.cardContentWidth - 8 - 44,alignment:.leading)
            .fixedSize(horizontal:false,vertical:true)
          Flip(L("Use the curve when closed and macOS system thermal control when open"),m.onlyClosed){_ in m.app.toggleClosed()}
            .frame(width:44)
        }.frame(width:CompactView.cardContentWidth,height:38,alignment:.leading).padding(.horizontal,15)
        VStack(alignment:.leading,spacing:2) {
          Text(L("Open lid: ") + behavior.open)
          Text(L("Closed lid: ") + behavior.closed)
          if m.onlyClosed { Text(L("macOS system thermal control does not use the Owlid curve")) }
        }.font(.caption).foregroundStyle(Color.softInk)
          .frame(width:CompactView.cardContentWidth,alignment:.leading)
          .fixedSize(horizontal:false,vertical:true)
          .padding(.horizontal,15).padding(.bottom,6)
      }
      if !m.stateText.isEmpty {
        Text(m.stateText).font(compact ? .caption:.body).foregroundStyle(Color.softInk)
          .fixedSize(horizontal:false,vertical:true)
          .frame(width:compact ? CompactView.cardContentWidth : nil,alignment:.leading)
          .padding(.horizontal,compact ? 15:0).padding(.bottom,compact ? 10:0)
      }
    } else if fanControlAvailable {
      VStack(alignment:.leading,spacing:8) {
        Label(m.fanNotice,systemImage:m.fanMode == .retrying ? "arrow.clockwise" : "exclamationmark.triangle")
          .font(.system(size:14,weight:.semibold))
        Text(m.stateText).foregroundStyle(Color.softInk).font(compact ? .callout:.body)
          .fixedSize(horizontal:false,vertical:true)
        if m.fanMode == .manual {
          ViewThatFits(in:.horizontal) {
            HStack(spacing:10) { recoveryButtons }
            VStack(alignment:.leading,spacing:8) { recoveryButtons }
          }
        } else if m.fanMode == .retrying {
          Button(L("Retry now")){m.app.restoreSystemFans()}
        } else {
          Button(L("Rescan")){m.app.scan()}
        }
      }
      .controlSize(compact ? .regular:.large)
      .frame(width:compact ? CompactView.cardContentWidth : nil,alignment:.leading)
      .padding(compact ? 14:12)
      .background(Color.warm.opacity(compact ? 0:0.08),in:RoundedRectangle(cornerRadius:12))
    }
  }
  private var fanLabel:some View {
    HStack(spacing:8) {
      Image(systemName:"fan").font(.system(size:16,weight:.medium)).frame(width:20)
      Text(L("Fans")).font(.system(size:14,weight:.medium)).fixedSize()
    }
  }
  private var modePicker:some View {
    Picker(L("Fan control"),selection:Binding(get:{m.fanMode},set:m.selectFanMode)){
      Text(L("System automatic")).fixedSize(horizontal:true,vertical:false).tag(FanControlState.system)
      Text(L(compact ? "Custom":"Custom control")).fixedSize(horizontal:true,vertical:false).tag(FanControlState.custom)
    }
    .pickerStyle(.segmented).labelsHidden()
    .controlSize(compact ? .regular:.large)
    .tint(Color.ink(0x1c1c1e,0x89745b))
      .accessibilityLabel(L("Fan control"))
  }
  private func curveBehavior(_ behavior:(open:String,closed:String))->some View {
    VStack(alignment:.trailing,spacing:2) {
      HStack(spacing:6) {
        Text(L("Use the curve with the lid closed"))
        Flip(L("Use the curve when closed and macOS system thermal control when open"),m.onlyClosed){_ in m.app.toggleClosed()}
      }
      Text(L("Open lid: ") + behavior.open).font(.caption).foregroundStyle(Color.softInk)
      Text(L("Closed lid: ") + behavior.closed).font(.caption).foregroundStyle(Color.softInk)
      if m.onlyClosed { Text(L("macOS system thermal control does not use the Owlid curve")).font(.caption).foregroundStyle(Color.softInk) }
    }
    .fixedSize(horizontal:false,vertical:true)
    .frame(maxWidth:.infinity,alignment:.trailing)
    .layoutPriority(0)
  }
  @ViewBuilder private var recoveryButtons:some View {
    Button(L("Restore system automatic")){m.selectFanMode(.system)}.fixedSize()
    Button(L("Restore and enable custom control")){m.selectFanMode(.custom)}.fixedSize()
  }
}

struct Curves:View{
 @EnvironmentObject var m:EditorModel
 let compact:Bool
 var body:some View{
   if fanControlAvailable {
     VStack(alignment:.leading,spacing:14){
       FanControls()
       Divider()
       if let draft=m.draft {
         FanPanel(d:draft,compact:compact).id(ObjectIdentifier(draft))
       }else{
         if m.fanMode.showsPicker { Text(L("No usable fans detected.")).foregroundStyle(Color.softInk) }
         Spacer()
       }
     }
   }
 }
}
struct FanPanel:View{
  @EnvironmentObject var m:EditorModel
  @ObservedObject var d:FanDraft
  let compact:Bool
  var body:some View{
   let v=d.points
   let t=m.thermal.read(d.sensor)
   let f=d.fan
   let u=m.scale
   VStack(spacing:14){
     ViewThatFits(in:.horizontal) {
       HStack(spacing:10) {
         modePicker.frame(width:modeWidth)
         Spacer(minLength:0)
         if d.mode=="curve" { sourcePicker }
       }
       VStack(alignment:.leading,spacing:8) {
         modePicker.frame(width:modeWidth)
         if d.mode=="curve" { sourcePicker }
       }
     }.frame(maxWidth:.infinity,alignment:.leading)
     if d.mode=="curve"{
       Surface{
        VStack(spacing:17){
         HStack(spacing:8){
           Text(L("Target speed · RPM")).foregroundStyle(Color.softInk)
           Spacer()
           if let t=t,d.error==nil{
             if d.sensor != "cpu" {
               Text(L("CPU maximum")+" "+u.text(m.thermal.read("cpu"))).foregroundStyle(Color.softInk)
             }
             Circle().fill(Color.warm).frame(width:8,height:8)
             let applied=m.dirty ? nil : m.appliedTargets.values.max()
             let label=applied == nil ? L("Preview only") : (m.heatProtection ? L("Thermal protection · Full speed") : L("Target"))
             Text(label+"  "+u.text(t)+"  →  "+String(Int(applied ?? curveToRPM(v,t).rounded()))+" RPM").fontWeight(.medium)
           }
         }.monospacedDigit()
         CurveEditor(d:d,t:t,u:u,applied:m.dirty ? nil : m.appliedTargets.values.max())
        }.padding(.horizontal,18).padding(.vertical,16)
       }.frame(minHeight:398,maxHeight:.infinity)
     }else{
       Surface{
         Row("gauge.medium",L("Fixed speed"),d.error ?? String(Int(f.min))+" – "+String(Int(f.max))+" RPM"){
           TextField("TargetSpeed",text:$d.rpm).onSubmit{m.flush()}.frame(width:87).textFieldStyle(.roundedBorder);Text(L("RPM"))
         }
         if m.heatProtection {
           Label(L("Thermal protection is active. Each fan has been requested to run at its maximum speed."),systemImage:"thermometer.high")
         } else {
           Text(L("Fixed speed does not rise with temperature. Existing nodes are kept when you switch back to a temperature curve."))
             .font(.callout).foregroundStyle(Color.softInk).padding(.horizontal,16).padding(.bottom,14)
         }
       }
       Spacer()
     }
     Divider()
     HStack(spacing:12){
       ForEach(m.readings,id:\.id){ reading in
         let side=m.readings.count==1 ? L("Actual") : reading.id==0 ? L("Left"):L("Right")
         Text(side+" "+String(Int(reading.rpm))+" RPM")
           .monospacedDigit().help(L("Maximum ")+String(Int(reading.max))+" RPM")
       }
       Spacer(minLength:4)
       if let issue=m.saveIssue {
         Text(issue).foregroundStyle(Color.warm)
       }else if d.error != nil {
         Text(L("Not applied")).foregroundStyle(Color.warm)
       }else if d.dragging || m.dirty {
         Text(L(d.dragging ? "Release to save":"Editing")).foregroundStyle(Color.softInk)
       }else{
         Text(L(m.saved ? "Saved automatically":m.readings.count>1 ? "Both fans linked":"Auto-save"))
           .foregroundStyle(Color.softInk)
       }
       if m.dirty || m.previous != nil {
         Button(L(m.dirty ? "Restore":"Undo")){m.undoEdit()}.buttonStyle(.plain)
       }
     }.font(.callout)

   }
  }
  private var modeWidth:CGFloat { m.language == .chinese ? 185:255 }
  private var modePicker:some View {
    Picker(L("Control mode"),selection:$d.mode){
      Text(L("Temperature curve")).fixedSize(horizontal:true,vertical:false).tag("curve")
      Text(L("Fixed speed")).fixedSize(horizontal:true,vertical:false).tag("fixed")
    }.labelsHidden().pickerStyle(.segmented)
      .disabled(d.mode=="curve" && d.error != nil)
      .onChange(of:d.mode){ _ in m.flush() }
  }
  private var sourcePicker:some View {
    HStack(spacing:10) {
      if !compact { Text(L("Control source")).foregroundStyle(Color.softInk) }
      SensorSelect(keys:m.sensors.filter{["cpu","mean","gpu"].contains($0) || $0.hasPrefix("Te") || $0.hasPrefix("Tp") || $0.hasPrefix("Tg")},current:d.sensor,menuWidth:compact ? 174:183){s in d.sensor=s}
        .accessibilityLabel(L("Control source")).onChange(of:d.sensor){ _ in m.flush() }
    }
  }
}
struct CurveChart:View{
 let points:[[Double]]
 let t:Double?
 let f:FanInfo
 let u:Scale
 var applied:Double?=nil
 var focusedIndex:Int?=nil
 var onPlot:(CGRect)->Void = { _ in }
 var rpmMin:Double { max(0,f.min-260) }
 var rpmMax:Double { max(f.max+780,f.min+1) }
 func location(_ point:[Double],in plot:CGRect)->CGPoint {
   CGPoint(x:plot.minX+(point[0]-lower)/(upper-lower)*plot.width,
           y:plot.maxY-(point[1]-rpmMin)/(rpmMax-rpmMin)*plot.height)
 }
 var lower:Double{min(35,(points.first?.first ?? 45)-5,(t ?? 45)-5)}
 var upper:Double{max(115,ceil((t ?? 90)/10)*10+5)}
 var ticks:[Double]{
   let step:Double = u == .celsius ? 10:20
   return Array(stride(from:ceil(u.show(lower)/step)*step,through:u.show(upper)-2,by:step))
 }
 var body:some View{
   Chart{
     ForEach(points.indices,id:\.self){i in
       let x=u.show(points[i][0])
       let y=points[i][1]
       RuleMark(x:.value("Node temperature",x),yStart:.value("Bottom",max(0,f.min-260)),yEnd:.value("Node speed",y))
         .foregroundStyle(focusedIndex == i ? Color.warm : Color.softInk.opacity(0.42))
         .lineStyle(.init(lineWidth:1,dash:[2,3]))
       AreaMark(x:.value("Temperature",x),yStart:.value("Lower limit",f.min),yEnd:.value("Speed",y))
         .foregroundStyle(LinearGradient(colors:[Color.typeInk.opacity(0.08),Color.typeInk.opacity(0.012)],startPoint:.top,endPoint:.bottom))
       LineMark(x:.value("Temperature",x),y:.value("Speed",y)).foregroundStyle(Color.typeInk).lineStyle(.init(lineWidth:2))
       PointMark(x:.value("Temperature",x),y:.value("Speed",y)).foregroundStyle(focusedIndex == i ? Color.warm:Color.typeInk).symbolSize(focusedIndex == i ? 205:130)
        .annotation(position:.top,spacing:6){Text(String(i+1)).font(.system(size:12,weight:.semibold,design:.rounded)).foregroundStyle(Color.softInk)}
     }
     if let first=points.first,let last=points.last {
       RuleMark(xStart:.value("Start",u.show(lower)),xEnd:.value("First node",u.show(first[0])),y:.value("Starting speed",first[1]))
         .foregroundStyle(Color.typeInk.opacity(0.7)).lineStyle(.init(lineWidth:1.5,dash:[3,3]))
       RuleMark(xStart:.value("Last node",u.show(last[0])),xEnd:.value("End",u.show(upper)),y:.value("Ending speed",last[1]))
         .foregroundStyle(Color.typeInk.opacity(0.7)).lineStyle(.init(lineWidth:1.5,dash:[3,3]))
     }
     if let temp=t {
       RuleMark(x:.value("Current temperature",u.show(temp))).foregroundStyle(Color.warm.opacity(0.6)).lineStyle(.init(lineWidth:1,dash:[3,3]))
       PointMark(x:.value("Current temperature",u.show(temp)),y:.value("Target",applied ?? curveToRPM(points,temp))).symbolSize(98).foregroundStyle(Color.warm)
     }
   }.chartYScale(domain:rpmMin...rpmMax)
    .chartXScale(domain:u.show(lower)...u.show(upper))
    .chartOverlay { proxy in
      GeometryReader { bounds in
        let frame=bounds[proxy.plotAreaFrame]
        Color.clear
          .onAppear { onPlot(frame) }
          .onChange(of:frame,perform:onPlot)
      }.allowsHitTesting(false)
    }
    .chartXAxis {
      AxisMarks(preset:.aligned,values:ticks) { value in
        AxisGridLine()
        AxisTick()
        AxisValueLabel(centered:false,anchor:.top,offsetsMarks:false,horizontalSpacing:0) {
          if let x=value.as(Double.self) { Text(String(Int(x))+u.symbol) }
        }
      }
    }
    .chartYAxis{AxisMarks(position:.leading,values:.automatic(desiredCount:6)){_ in AxisGridLine();AxisValueLabel()}}
 }
}

// Pack overlapping fields around their original center, leaving unrelated
// nodes aligned. Subtracting the gap turns this into isotonic regression.
func curveColumns(_ anchors:[CGFloat],width:CGFloat,gap:CGFloat=76) -> [CGFloat] {
  let limit=width-(gap/2-1)-gap*CGFloat(anchors.count-1)
  var groups:[(mean:CGFloat,count:Int)]=[]
  for (i,x) in anchors.enumerated() {
    var mean=x-CGFloat(i)*gap
    var count=1
    while let last=groups.last,last.mean>mean {
      groups.removeLast()
      mean=(last.mean*CGFloat(last.count)+mean*CGFloat(count))/CGFloat(count+last.count)
      count+=last.count
    }
    groups.append((mean,count))
  }
  var columns:[CGFloat]=[]
  for group in groups {
    let base=min(limit,max(66+gap/2,group.mean))
    for _ in 0..<group.count { columns.append(base+gap*CGFloat(columns.count)) }
  }
  return columns
}

private struct CurveEditor:View {
  @EnvironmentObject var m:EditorModel
  @ObservedObject var d:FanDraft
  let t:Double?
  let u:Scale
  let applied:Double?
  @State private var plot=CGRect.zero
  @State private var hovered:UUID?
  @GestureState private var dragging:UUID?
  @State private var dragStart:DragStart?
  private struct DragStart {
    let node:Node
    let origin:CGPoint
    let temperature:Double
    let rpm:Double
    let degreesPerPoint:Double
    let rpmPerPoint:Double
  }
  @State private var previous:[[Double]]=[]
  @FocusState private var focus:Field?
  private enum Field:Hashable { case rpm(UUID), temp(UUID) }
  private var selected:Int? {
    if let id=dragging ?? hovered { return d.nodes.firstIndex { $0.id==id } }
    return d.nodes.firstIndex { focus == .rpm($0.id) || focus == .temp($0.id) }
  }

  var body:some View {
    GeometryReader { box in
      let width=max(box.size.width,CGFloat(d.nodes.count)*64+70)
      let points=d.error == nil ? d.points:previous
      let chart=CurveChart(points:points,t:t,f:d.fan,u:u,applied:applied,focusedIndex:selected) { frame in
        if !frame.isEmpty && frame != plot { plot=frame }
      }
      let centers=points.map { chart.location($0,in:plot) }
      ScrollView(.horizontal) {
        VStack(spacing:0) {
          chart
            .opacity(d.error == nil ? 1:0.42)
            .overlay(alignment:.topLeading) {
              if d.error==nil && !plot.isEmpty {
                handles(chart,centers:centers)
              }
            }
            .coordinateSpace(name:"curvePlot")
            .overlay(alignment:.center) {
              if let issue=d.error {
                Label(issue,systemImage:"exclamationmark.circle")
                  .padding(9).background(Color.surface,in:RoundedRectangle(cornerRadius:9))
                  .foregroundStyle(Color.warm)
              }
            }
          fields(width:width,anchors:centers.map(\.x))
          HStack(spacing:5) {
            Image(systemName:"hand.draw")
            Text(L("Drag a point to adjust temperature and speed. Right-click to insert or remove a node."))
          }.font(.system(size:12)).foregroundStyle(Color.softInk)
            .frame(maxWidth:.infinity,alignment:.leading).padding(.top,8)
        }
        .frame(width:width,height:box.size.height-(width>box.size.width ? 12:0))
      }
    }
    .onAppear { if d.error == nil { previous=d.points } }
    .onSubmit { m.flush() }
    .onChange(of:dragging) { id in
      if id==nil && d.dragging {d.dragging=false;dragStart=nil;m.flush()}
    }
    .onDisappear { if d.dragging {d.dragging=false;m.flush()} }
    .onChange(of:d.points) { value in if d.error == nil { previous=value } }
  }

  private func handles(_ chart:CurveChart,centers:[CGPoint]) -> some View {
    ZStack(alignment:.topLeading) {
      ForEach(d.nodes) { node in
        if let i=d.nodes.firstIndex(where:{$0.id == node.id}),centers.indices.contains(i) {
          let active=selected==i
          Circle()
            .fill(Color.surface)
            .overlay(Circle().strokeBorder(active ? Color.warm:Color.typeInk,lineWidth:2.5))
            .frame(width:active ? 16:13,height:active ? 16:13)
            .shadow(color:Color.black.opacity(0.12),radius:2,y:1)
            .frame(width:32,height:32)
            .contentShape(Circle())
            .gesture(drag(node,chart:chart))
            .onHover { inside in
              if inside { hovered=node.id }
              else if hovered==node.id { hovered=nil }
            }
            .contextMenu {
              if i>0 { Button(L("Insert node on the left")) { d.insert(i-1);m.flush() } }
              if i+1<d.nodes.count { Button(L("Insert node on the right")) { d.insert(i);m.flush() } }
              Divider()
              Button(L("Delete node")) { d.nodes.removeAll{$0.id==node.id};m.flush() }.disabled(d.nodes.count<=2)
            }
            .accessibilityLabel(L("Node \(i+1)，\(node.temp)\(u.symbol)，\(node.rpm) RPM"))
            .accessibilityHint("Drag to adjust, or use the temperature and speed fields below.")
            .position(centers[i])
        }
      }
    }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
  }

  private func drag(_ node:Node,chart:CurveChart) -> some Gesture {
    DragGesture(minimumDistance:1,coordinateSpace:.named("curvePlot"))
      .updating($dragging) { _,state,_ in state=node.id }
      .onChanged { value in
        guard let pair=node.pair,plot.width>0,plot.height>0 else { return }
        if dragStart?.node.id != node.id || dragStart?.origin != value.startLocation {
          d.dragging=true;focus=nil
          dragStart=DragStart(node:node,origin:value.startLocation,
            temperature:u.show(pair[0]),rpm:pair[1],
            degreesPerPoint:(u.show(chart.upper)-u.show(chart.lower))/plot.width,
            rpmPerPoint:(chart.rpmMax-chart.rpmMin)/plot.height)
        }
        guard let start=dragStart else { return }
        let dx=value.translation.width,dy=value.translation.height
        d.move(start.node,temperature:abs(dx)<2 ? nil:start.temperature+dx*start.degreesPerPoint,
               rpm:abs(dy)<2 ? nil:start.rpm-dy*start.rpmPerPoint)
      }
      .onEnded { _ in dragStart=nil;d.dragging=false;m.flush() }
  }

  private func fields(width:CGFloat,anchors:[CGFloat]) -> some View {
    let xs=anchors.count == d.nodes.count ? anchors:d.nodes.indices.map {104+CGFloat($0)*76}
    let closest=zip(xs,xs.dropFirst()).map { $1-$0 }.min() ?? 76
    let gap=max(64,min(76,closest,(width-70)/CGFloat(max(d.nodes.count,1))))
    let columnWidth=gap-7
    let columns=curveColumns(xs,width:width,gap:gap)
    return ZStack(alignment:.topLeading) {
      VStack(alignment:.leading,spacing:6) {
        Text(L("Speed RPM")).frame(height:30)
        Text("Temperature "+u.symbol).frame(height:30)
      }.font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk).padding(.top,21)
      ForEach($d.nodes) { $node in
        let i=d.nodes.firstIndex(where:{$0.id == node.id}) ?? 0
        if columns.indices.contains(i) {
          Path { line in
            line.move(to:CGPoint(x:xs[i],y:2))
            line.addLine(to:CGPoint(x:columns[i],y:18))
          }
          .stroke(selected == i ? Color.warm:Color.softInk.opacity(0.55),lineWidth:1)
          .allowsHitTesting(false)
          VStack(spacing:6) {
            TextField("RPM",text:$node.rpm).focused($focus,equals:.rpm(node.id))
              .frame(height:30).fontWeight(.medium)
              .accessibilityLabel(L("Node \(i+1) Target speed RPM"))
            TextField("Temperature",text:$node.temp).focused($focus,equals:.temp(node.id))
              .frame(height:30)
              .accessibilityLabel("Node \(i+1) Temperature "+u.symbol)
          }
          .overlay {
            if selected==i {
              RoundedRectangle(cornerRadius:8).stroke(Color.warm.opacity(0.6),lineWidth:1)
                .padding(-2).allowsHitTesting(false)
            }
          }
          .frame(width:columnWidth).font(.system(size:gap<70 ? 13:14)).monospacedDigit().multilineTextAlignment(.center)
          .textFieldStyle(.roundedBorder).controlSize(.regular)
          .offset(x:columns[i]-columnWidth/2,y:21)
        }
      }
    }.frame(width:width,height:90,alignment:.topLeading)
  }
}
