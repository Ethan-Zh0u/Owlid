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
       ForEach(Page.allCases.filter{isPro || $0 == .home || $0 == .general}){page in
         if page == .display {Divider().padding(.horizontal,10).padding(.vertical,11)}
         Button{m.page=page}label:{
           HStack(spacing:10){
             Image(systemName:page.icon).frame(width:20).font(.system(size:15))
             Text(page.rawValue).font(.system(size:14,weight:page == m.page ? .semibold:.regular))
             Spacer()
           }.padding(.horizontal,12).frame(height:37).contentShape(Rectangle())
           .background(page == m.page ? Color.typeInk.opacity(0.105):Color.clear,in:RoundedRectangle(cornerRadius:10))
         }.buttonStyle(.plain).padding(.vertical,2).accessibilityAddTraits(page == m.page ? .isSelected:[])
       }
       Spacer()
       Button{
         m.app.quick.show(m.app,nearButton:false)
       }label:{
         HStack(spacing:10){Image(systemName:"menubar.arrow.up.rectangle").frame(width:20);Text("快捷菜单");Spacer();Image(systemName:"chevron.up.chevron.down").font(.caption)}
           .contentShape(Rectangle()).padding(.horizontal,11).frame(height:35)
       }.buttonStyle(.plain)
       Divider().padding(.vertical,12).padding(.horizontal,9)
       HStack(spacing:8){
         Circle().fill(m.lid==true ? Color.warm:Color.secondary).frame(width:7,height:7)
         Text(m.busy ? "等待系统授权" : m.lid == nil ? "状态未知":m.lid==true ? "合盖保持唤醒":"合盖允许睡眠")
          .font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk)
       }.padding(.horizontal,10).padding(.bottom,22)
     }.padding(.horizontal,14).frame(width:182).background(Color.pane)
     Rectangle().fill(Color.rule).frame(width:0.65)
     VStack(alignment:.leading,spacing:17){
       HStack{
         Text(m.page == .home ? "合盖，依然清醒" : m.page.rawValue).font(.system(size:22,weight:.semibold)).accessibilityAddTraits(.isHeader)
         Spacer()
         if m.page == .curve && m.draft != nil {
           HStack(spacing:7){Text("调速预设").foregroundStyle(Color.softInk)
           Menu(presetLabel(m.name)){
             ForEach(loadPresets().keys.sorted(),id:\.self){key in
               Button{m.preset(key)}label:{if key==m.name{Label(presetLabel(key),systemImage:"checkmark")}else{Text(presetLabel(key))}}
             }
             Divider()
             Button("复制为新预设…"){SettingsWindowManager.shared.duplicate(m,m.controller)}
           }.frame(width:119)}
         }
         if m.page == .home && isPro {
           Label("MacBook Pro",systemImage:"laptopcomputer").font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk)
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
      Row("laptopcomputer","合盖保持唤醒",m.lid==nil ? "无法读取电源设置" : "合盖后继续运行。仅使用内屏时，同时阻止屏幕闲置睡眠。"){
        if m.busy{ProgressView().controlSize(.small)}
        else{Flip("合盖保持唤醒",m.lid==true,m.setLid).disabled(m.lid==nil)}
      }
      Line()
      Row("sun.min","合盖时内屏亮度调至 0",m.dimIssue ?? (m.dim && m.lid != true ? "等待开启「合盖保持唤醒」。" : "仅在保持唤醒时生效，开盖后恢复亮度。")){
        Flip("合盖亮度调至零",m.dim){_ in m.app.toggleDim()}
      }
      Line()
      Row("circle.lefthalf.filled","合盖毛玻璃",m.glassIssue ?? "整个内屏随合盖渐渐虚化，转轴附近保持清晰。"){
        Button("预览"){m.app.previewGlass()}
          .controlSize(.small).help("在内屏模拟一次合盖和开盖")
          .accessibilityLabel("预览合盖毛玻璃")
        Flip("合盖毛玻璃",m.glass,m.app.setGlass)
      }
    }
    if m.lid==true {
      Label("退出应用后仍保持唤醒。放入包中前请先关闭。",systemImage:"exclamationmark.triangle").font(.callout).foregroundStyle(Color.softInk)
    }
    if isPro{
      HStack{
        Sub("实时监测");Spacer()
        Button{m.page = .curve}label:{HStack(spacing:4){Text("风扇曲线");Image(systemName:"chevron.right").font(.caption)}}.buttonStyle(.plain).foregroundStyle(Color.softInk)
      }
      VStack(spacing:0){
       Line()
       HStack(spacing:0){
         let controlSensor = m.draft?.mode == "curve" ? m.controlSensor : nil
         let temperatureKey = controlSensor ?? "cpu"
         let temperatureLabel = controlSensor.map { "调速依据 · \(Thermal.label($0))" } ?? "温度监测 · CPU 最高温"
         metric("thermometer.medium",temperatureLabel,m.scale.text(m.thermal.read(temperatureKey)))
         ForEach(m.readings,id:\.id){fan in
           Divider().frame(height:39)
           metric("fan",fanLabel(fan.id,m.readings.count),String(Int(fan.rpm))+" RPM")
         }
       }.padding(.vertical,19)
      }
    }
    Text("合盖后，macOS 仍可能停用内置显示屏。").font(.system(size:12)).foregroundStyle(Color.softInk).padding(.leading,4)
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
   let groups=Dictionary(grouping:keys.filter{$0.hasPrefix("T")},by:{String($0.prefix(2))})
   Menu(Thermal.label(current)){
     if canHide{entry("off")}
     ForEach(keys.filter{!$0.hasPrefix("T")},id:\.self){key in entry(key)}
     Divider()
     ForEach(groups.keys.sorted(),id:\.self){group in
       Menu(["Tp":"性能核组","Te":"能效核组","Tg":"GPU","TB":"电池"][group] ?? "其他 · "+group){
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
  ScrollView{
   VStack(alignment:.leading,spacing:14){
    Surface{
      ZStack{

        HStack(spacing:15){
         Text("菜单栏预览").font(.system(size:13,weight:.medium))
         Spacer()
         HStack(spacing:15){
          if !m.barTitle.isEmpty,let image=barImage(m.barTitle,compact:false){
            Image(nsImage:image).renderingMode(.template)
          }else{Image(systemName:m.lid==true ? "sun.max.fill":"laptopcomputer")}
          Image(systemName:"wifi");Image(systemName:"battery.75")
          Text(Date(),style:.time).fontWeight(.medium)
         }.padding(.horizontal,15).frame(height:38).background(.regularMaterial,in:Capsule()).overlay(Capsule().stroke(Color.rule))
        }.padding(18)
      }
    }
    Sub("显示内容")
    Surface{
      Row("thermometer.medium","温度来源"){
        SensorSelect(keys:m.sensors,current:m.bar.sensor,canHide:true){s in m.change{$0.sensor=s}}
      }
      Line()
      Row("fan","风扇转速"){
        Picker("风扇转速",selection:Binding(get:{m.bar.fan},set:{s in m.change{$0.fan=s}})){
          Text("不显示转速").tag("off")
          ForEach(m.readings,id:\.id){f in Text(fanLabel(f.id,m.readings.count)).tag(String(f.id))}
          if m.readings.count>1 {Text("同时显示左右风扇").tag("both")}
          Text("实时最高转速").tag("fast")
        }.labelsHidden().frame(width:183)
      }
    }
    Sub("单位")
    Surface{
      Row("ruler","菜单栏显示单位","关闭后仅隐藏数字旁的单位。"){
        Flip("菜单栏显示单位",m.bar.units){on in m.change{$0.units=on}}
      }
      Line()
      Row("thermometer","温度单位"){
        Picker("温度单位",selection:Binding(get:{m.scale},set:{unit in m.change{$0.scale=unit}})){
          ForEach(Scale.allCases,id:\.self){s in Text(s.label).tag(s)}
        }.pickerStyle(.segmented).frame(width:193).labelsHidden()
      }
      Line()
      Row("gauge.medium","转速单位"){Text("RPM").foregroundStyle(Color.softInk)}
    }
    Text("温度单位也会用于曲线编辑。更换菜单栏传感器不会改变调速依据。")
       .foregroundStyle(Color.softInk).font(.callout).padding(.leading,4)
   }
  }
 }
}
struct General:View{
 @EnvironmentObject var m:EditorModel
 var body:some View{
  ScrollView{
   VStack(alignment:.leading,spacing:12){
    Sub("启动与运行")
    Surface{
     Row("power","登录时自动启动","登录后在后台启动，不自动打开主界面。"){
       Flip("登录时自动启动",m.login){_ in m.app.toggleLogin()}
     }
     Line()
     Row("dock.rectangle","在 Dock 中显示图标","关闭后仍可从菜单栏打开主界面。"){
       Flip("在 Dock 中显示图标",m.dockIcon,m.app.setDockIcon)
     }
     Line()
     Row("macwindow","关闭窗口后继续运行"){Text("已开启").foregroundStyle(Color.softInk)}
    }
    if isPro{
      Sub("风扇与传感器")
      Surface{
        Row("lock.shield","风扇控制组件"){
          if writableSMCPath != nil {Label("已安装",systemImage:"checkmark.circle").foregroundStyle(Color.softInk)}
          else {Button("一次性授权…"){m.app.authorizeSystemSetup()}.help("一次授权安装风扇组件并保留当前合盖睡眠设置")}
        }
        Line()
        Row("thermometer.medium","温度传感器"){Button("重新检测"){m.app.scan()}}
        Line()
        Row("arrow.counterclockwise","内置风扇预设"){Button("恢复默认…"){m.app.restoreBuiltinPresets()}}
      }
    }
    Sub("关于")
    Surface{
      Row("laptopcomputer","Owlid","合盖控制与温度监测"){Text("版本 "+appVersion).foregroundStyle(Color.softInk)}
    }
    HStack{Spacer();Button("退出应用"){m.app.quitApp()}}
   }
  }
 }
}
struct FanControls: View {
  @EnvironmentObject var m:EditorModel
  var compact=false

  var body: some View {
    if m.fanMode.showsPicker {
      let behavior = fanControlBehavior(enabled:m.enabled, onlyClosed:m.onlyClosed, preset:m.name)
      HStack(spacing:compact ? 8:14) {
        if compact {
          Image(systemName:"fan").font(.system(size:16,weight:.medium)).frame(width:20)
          Text("风扇").font(.system(size:14,weight:.medium)).fixedSize()
          Spacer(minLength:0)
        }
        Picker("风扇控制",selection:Binding(get:{m.fanMode},set:m.selectFanMode)){
          Text("系统自动").tag(FanControlState.system)
          Text(compact ? "自定义":"自定义调速").tag(FanControlState.custom)
        }
        .pickerStyle(.segmented).labelsHidden()
        .frame(width:compact ? 158:220)
        .controlSize(compact ? .regular:.large)
        .tint(Color.ink(0x1c1c1e,0x89745b))
        .accessibilityLabel("风扇控制")
        if !compact {
          Spacer()
          VStack(alignment:.trailing,spacing:2) {
            HStack(spacing:6) {
              Text("合盖时按曲线自动控温")
              Flip("合盖时按曲线自动控温，开盖时使用 macOS 系统自动控温",m.onlyClosed){_ in m.app.toggleClosed()}
            }
            Text("开盖时：\(behavior.open)").font(.caption).foregroundStyle(Color.softInk)
            Text("合盖时：\(behavior.closed)").font(.caption).foregroundStyle(Color.softInk)
            if m.onlyClosed { Text("macOS 系统自动控温不使用 Owlid 曲线").font(.caption).foregroundStyle(Color.softInk) }
          }
        }
      }.frame(height:compact ? 48:nil).padding(.leading,compact ? 15:0).padding(.trailing,compact ? 10:0)
      if compact {
        HStack(spacing:8) {
          Text("合盖时按曲线自动控温").font(.system(size:13,weight:.medium))
          Spacer()
          Flip("合盖时按曲线自动控温，开盖时使用 macOS 系统自动控温",m.onlyClosed){_ in m.app.toggleClosed()}
        }.frame(height:38).padding(.horizontal,15)
        VStack(alignment:.leading,spacing:2) {
          Text("开盖时：\(behavior.open)")
          Text("合盖时：\(behavior.closed)")
          if m.onlyClosed { Text("macOS 系统自动控温不使用 Owlid 曲线") }
        }.font(.caption).foregroundStyle(Color.softInk).padding(.horizontal,15).padding(.bottom,6)
      }
      if !m.stateText.isEmpty {
        Text(m.stateText).font(compact ? .caption:.body).foregroundStyle(Color.softInk)
          .fixedSize(horizontal:false,vertical:true).padding(.horizontal,compact ? 15:0).padding(.bottom,compact ? 10:0)
      }
    } else {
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
          Button("立即重试"){m.app.restoreSystemFans()}
        } else {
          Button("重新检测"){m.app.scan()}
        }
      }
      .controlSize(compact ? .regular:.large)
      .frame(maxWidth:.infinity,alignment:.leading)
      .padding(compact ? 14:12)
      .background(Color.warm.opacity(compact ? 0:0.08),in:RoundedRectangle(cornerRadius:12))
    }
  }
  @ViewBuilder private var recoveryButtons:some View {
    Button("恢复系统自动"){m.selectFanMode(.system)}.fixedSize()
    Button("恢复并启用自定义"){m.selectFanMode(.custom)}.fixedSize()
  }
}

struct Curves:View{
 @EnvironmentObject var m:EditorModel
 let compact:Bool
 var body:some View{
   VStack(alignment:.leading,spacing:14){
     FanControls()
     Divider()
     if let draft=m.draft {
       FanPanel(d:draft,compact:compact).id(ObjectIdentifier(draft))
     }else{
       if m.fanMode.showsPicker { Text("未检测到可用风扇。").foregroundStyle(Color.softInk) }
       Spacer()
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
     HStack(spacing:10){
       Picker("调速方式",selection:$d.mode){
         Text("温度曲线").tag("curve")
         Text("固定转速").tag("fixed")
       }.labelsHidden().pickerStyle(.segmented).frame(width:185)
        .disabled(d.mode=="curve" && d.error != nil)
        .onChange(of:d.mode){ _ in m.flush() }
       Spacer(minLength:0)
       if d.mode=="curve"{
        if !compact { Text("调速依据").foregroundStyle(Color.softInk) }
        SensorSelect(keys:m.sensors.filter{["cpu","mean","gpu"].contains($0) || $0.hasPrefix("Te") || $0.hasPrefix("Tp") || $0.hasPrefix("Tg")},current:d.sensor,menuWidth:compact ? 174:183){s in d.sensor=s}
          .accessibilityLabel("调速依据").onChange(of:d.sensor){ _ in m.flush() }
       }
     }
     if d.mode=="curve"{
       Surface{
        VStack(spacing:17){
         HStack(spacing:8){
           Text("目标转速 · RPM").foregroundStyle(Color.softInk)
           Spacer()
           if let t=t,d.error==nil{
             if d.sensor != "cpu" {
               Text("CPU 最高 "+u.text(m.thermal.read("cpu"))).foregroundStyle(Color.softInk)
             }
             Circle().fill(Color.warm).frame(width:8,height:8)
             let applied=m.dirty ? nil : m.appliedTargets.values.max()
             let label=applied == nil ? "仅预览" : (m.heatProtection ? "高温保护 · 全速" : "目标")
             Text(label+"  "+u.text(t)+"  →  "+String(Int(applied ?? curveToRPM(v,t).rounded()))+" RPM").fontWeight(.medium)
           }
         }.monospacedDigit()
         CurveEditor(d:d,t:t,u:u,applied:m.dirty ? nil : m.appliedTargets.values.max())
        }.padding(.horizontal,18).padding(.vertical,16)
       }.frame(minHeight:398,maxHeight:.infinity)
     }else{
       Surface{
         Row("gauge.medium","固定转速",d.error ?? String(Int(f.min))+" – "+String(Int(f.max))+" RPM"){
           TextField("目标转速",text:$d.rpm).onSubmit{m.flush()}.frame(width:87).textFieldStyle(.roundedBorder);Text("RPM")
         }
         if m.heatProtection {
           Label("高温保护中，已请求各风扇以最高转速运行",systemImage:"thermometer.high")
         } else {
           Text("固定转速不会随温度逐渐升高。切回温度曲线时会保留原有节点。")
             .font(.callout).foregroundStyle(Color.softInk).padding(.horizontal,16).padding(.bottom,14)
         }
       }
       Spacer()
     }
     Divider()
     HStack(spacing:12){
       ForEach(m.readings,id:\.id){ reading in
         let side=m.readings.count==1 ? "实际" : reading.id==0 ? "左":"右"
         Text(side+" "+String(Int(reading.rpm))+" RPM")
           .monospacedDigit().help("最高 "+String(Int(reading.max))+" RPM")
       }
       Spacer(minLength:4)
       if let issue=m.saveIssue {
         Text(issue).foregroundStyle(Color.warm)
       }else if d.error != nil {
         Text("未应用").foregroundStyle(Color.warm)
       }else if d.dragging || m.dirty {
         Text(d.dragging ? "松开即保存":"编辑中").foregroundStyle(Color.softInk)
       }else{
         Text(m.saved ? "已自动保存":m.readings.count>1 ? "双风扇联动":"自动保存")
           .foregroundStyle(Color.softInk)
       }
       if m.dirty || m.previous != nil {
         Button(m.dirty ? "还原":"撤销"){m.undoEdit()}.buttonStyle(.plain)
       }
     }.font(.callout)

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
       RuleMark(x:.value("节点温度",x),yStart:.value("底部",max(0,f.min-260)),yEnd:.value("节点转速",y))
         .foregroundStyle(focusedIndex == i ? Color.warm : Color.softInk.opacity(0.42))
         .lineStyle(.init(lineWidth:1,dash:[2,3]))
       AreaMark(x:.value("温度",x),yStart:.value("下限",f.min),yEnd:.value("转速",y))
         .foregroundStyle(LinearGradient(colors:[Color.typeInk.opacity(0.08),Color.typeInk.opacity(0.012)],startPoint:.top,endPoint:.bottom))
       LineMark(x:.value("温度",x),y:.value("转速",y)).foregroundStyle(Color.typeInk).lineStyle(.init(lineWidth:2))
       PointMark(x:.value("温度",x),y:.value("转速",y)).foregroundStyle(focusedIndex == i ? Color.warm:Color.typeInk).symbolSize(focusedIndex == i ? 205:130)
        .annotation(position:.top,spacing:6){Text(String(i+1)).font(.system(size:12,weight:.semibold,design:.rounded)).foregroundStyle(Color.softInk)}
     }
     if let first=points.first,let last=points.last {
       RuleMark(xStart:.value("起点",u.show(lower)),xEnd:.value("首节点",u.show(first[0])),y:.value("起始转速",first[1]))
         .foregroundStyle(Color.typeInk.opacity(0.7)).lineStyle(.init(lineWidth:1.5,dash:[3,3]))
       RuleMark(xStart:.value("末节点",u.show(last[0])),xEnd:.value("终点",u.show(upper)),y:.value("末段转速",last[1]))
         .foregroundStyle(Color.typeInk.opacity(0.7)).lineStyle(.init(lineWidth:1.5,dash:[3,3]))
     }
     if let temp=t {
       RuleMark(x:.value("当前温度",u.show(temp))).foregroundStyle(Color.warm.opacity(0.6)).lineStyle(.init(lineWidth:1,dash:[3,3]))
       PointMark(x:.value("当前温度",u.show(temp)),y:.value("目标",applied ?? curveToRPM(points,temp))).symbolSize(98).foregroundStyle(Color.warm)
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
            Text("拖动圆点调整温度和转速，右键可插入或删除节点")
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
              if i>0 { Button("在左侧插入节点") { d.insert(i-1);m.flush() } }
              if i+1<d.nodes.count { Button("在右侧插入节点") { d.insert(i);m.flush() } }
              Divider()
              Button("删除节点") { d.nodes.removeAll{$0.id==node.id};m.flush() }.disabled(d.nodes.count<=2)
            }
            .accessibilityLabel("节点 \(i+1)，\(node.temp)\(u.symbol)，\(node.rpm) RPM")
            .accessibilityHint("拖动调整，或使用下方的温度和转速输入框")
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
        Text("转速 RPM").frame(height:30)
        Text("温度 "+u.symbol).frame(height:30)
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
              .accessibilityLabel("节点 \(i+1) 目标转速 RPM")
            TextField("温度",text:$node.temp).focused($focus,equals:.temp(node.id))
              .frame(height:30)
              .accessibilityLabel("节点 \(i+1) 温度 "+u.symbol)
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
