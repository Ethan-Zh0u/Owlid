// Read-only. Do not use a power assertion here: the probe must allow sleep.
import AppKit
import IOKit

func read(_ tool:String, _ args:[String]) -> String {
    let process=Process(), pipe=Pipe()
    process.executableURL=URL(fileURLWithPath:tool)
    process.arguments=args
    process.standardOutput=pipe
    process.standardError=FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data=pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus==0 ? String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines) : ""
}
@main struct LidProbe {
    static func main() {
        let args=CommandLine.arguments
        guard args.count==3, let seconds=Int(args[2]), (1...3600).contains(seconds) else {
            print("Usage: LidProbe /path/to/Owlid.app 120"); exit(2)
        }
        let smc=args[1]+"/Contents/MacOS/smc"
        let sensor=LidSensor(), root=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPMrootDomain"))
        defer { if root != 0 { IOObjectRelease(root) } }
        typealias Get = @convention(c) (UInt32,UnsafeMutablePointer<Float>) -> Int32
        let get=dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",RTLD_NOW)
            .flatMap{dlsym($0,"DisplayServicesGetBrightness")}.map{unsafeBitCast($0,to:Get.self)}
        let keys=read(smc,["-temps"]).split(separator:"\n").compactMap { line -> String? in
            guard let k=line.split(separator:" ").first,k.count==4,k.hasPrefix("Tp") || k.hasPrefix("Te") else{return nil}
            return String(k)
        }
        let modes=(0...1).map { read(smc,["-r","F\($0)md"]).isEmpty ? "F\($0)Md":"F\($0)md" }
        let start=Date()
        print("unix,angle,closed,disabled,onlineCount,builtinOnline,active,asleep,brightness,displayHold,dimEnabled,leftMode,rightMode,leftRPM,leftTarget,rightRPM,rightTarget,cpuPeak,Tp0P")
        while Date().timeIntervalSince(start)<Double(seconds) {
            let t=Date()
            let closed=IORegistryEntryCreateCFProperty(root,"AppleClamshellState" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? Bool
            var ids=[UInt32](repeating:0,count:32),n:UInt32=0
            let ok=CGGetOnlineDisplayList(32,&ids,&n) == .success
            let panel=ids.prefix(Int(n)).first(where:{ CGDisplayIsBuiltin($0) != 0 })
            var fields=[String(format:"%.3f",t.timeIntervalSince1970),sensor.readAngle().map{String(Int($0))} ?? "",closed.map{$0 ? "1":"0"} ?? ""]
            let power=read("/usr/bin/pmset",["-g"]).split(separator:"\n").map{$0.split(whereSeparator:\.isWhitespace)}
            fields.append(power.first{$0.first=="SleepDisabled"}?.last.map{String($0)} ?? "")
            fields += [ok ? String(n):"",ok ? (panel==nil ? "0":"1"):""]
            var b:Float=0
            if let id=panel {
                fields += [String(CGDisplayIsActive(id)),String(CGDisplayIsAsleep(id)),get?(id,&b)==0 ? String(format:"%.3f",b):""]
            } else { fields += ["","",""] }
            let holds=read("/usr/bin/pmset",["-g","assertions"])
            fields.append(holds.isEmpty ? "" : (holds.split(separator:"\n").contains{ $0.contains("(LidControl)") && $0.contains("PreventUserIdleDisplaySleep") } ? "1":"0"))
            let prefs=UserDefaults(suiteName:"local.ethan.LidControl")
            fields.append(prefs?.bool(forKey:"dimClosed")==true ? "1":"0")
            fields += modes.map{read(smc,["-r",$0])}
            let samples=read(smc,["-sample"]+keys).split(separator:"\n")
            for id in 0...1 {
                // Both helper versions report current, minimum, maximum and
                // target in that order, with different localized field names.
                let fanID = String(id) + ":"
                let rows = samples.map { $0.split(separator: " ") }
                let row = rows.first { fields in
                    fields.count == 7 && String(fields[1]) == fanID && fields[3] == "RPM"
                }
                for index in [2, 6] {
                    let pair = row?[index].split(separator: "=", maxSplits: 1) ?? []
                    fields.append(pair.count == 2 && Double(pair[1]) != nil ? String(pair[1]) : "")
                }
            }
            let temps=samples.filter{$0.hasPrefix("Tp") || $0.hasPrefix("Te")}
            let peak=temps.compactMap{$0.split(separator:" ").last.flatMap{Double($0)}}.filter{(10...130).contains($0)}.max()
            fields.append(peak.map{String($0)} ?? "")
            fields.append(temps.first{$0.hasPrefix("Tp0P ")}?.split(separator:" ").last.map{String($0)} ?? "")
            print(fields.joined(separator:",")); fflush(stdout)
            Thread.sleep(until:t.addingTimeInterval(1))
        }
    }
}
