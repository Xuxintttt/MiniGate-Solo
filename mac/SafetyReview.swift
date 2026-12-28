import AppKit
import SwiftUI
import CryptoKit
import Foundation

// Scope and review come from the same engine used for authenticated disconnect.
// Neither the CLI nor the panel receives tab URLs, titles, or browser histories.
struct BrowserReport: Decodable {
    struct Row: Decodable {
        let name:String
        let state:String
        let matches:Int
        var text:String {
            switch state {
            case "checked":return name+" · 已核对，Claude 标签页 \(matches) 个"
            case "manual":return name+" · 无法自动核对，请保存并退出"
            case "duplicate":return name+" · 多个实例，请保存并退出"
            case "held":return name+" · 未能读取全部标签页"
            default:return name+" · 已发现，尚未检查网页"
            }
        }
    }
    let browsers:Int, held:Int, unsupported:Int, remaining:Int, closed:Int
    let rows:[Row]
    var valid:Bool {
        guard rows.count<=80, closed==0, [browsers,held,unsupported,remaining].allSatisfy({(0...100000).contains($0)}),
        rows.count == browsers+unsupported,
        rows.allSatisfy({$0.name.count<=40 && !$0.name.isEmpty && $0.name.rangeOfCharacter(from:.controlCharacters)==nil &&
            (0...100000).contains($0.matches) && ["checked","pending","manual","held","duplicate"].contains($0.state)}),
        rows.filter({$0.state=="manual"}).count==unsupported,
        rows.filter({$0.state=="held" || $0.state=="duplicate"}).count==held else{return false}
        return held>0 || rows.reduce(0,{$0+$1.matches})==remaining
    }
    var ready:Bool {valid && unsupported==0 && held==0 && rows.allSatisfy{$0.state=="checked"}}
    var summary:String {
        if rows.isEmpty{return "未发现正在运行的独立浏览器。不会检查其他应用内嵌的网页。"}
        let lines=rows.prefix(5).map{$0.text}.joined(separator:"\n")
        return lines+(rows.count>5 ? "\n另有 \(rows.count-5) 个，请按 ⌘0 查看。":"")
    }
    static func read(_ inspect:Bool)->BrowserReport? {
        let path=solo+"/browser.js"
        guard ownedFile(path) else{return nil}
        let proc=Process(),pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
        proc.arguments=["-l","JavaScript",path,inspect ? "review":"scope"]
        proc.standardInput=FileHandle.nullDevice;proc.standardOutput=pipe;proc.standardError=FileHandle.nullDevice
        do{try proc.run()}catch{return nil}
        let until=ProcessInfo.processInfo.systemUptime+(inspect ? 25:6)
        while proc.isRunning && ProcessInfo.processInfo.systemUptime<until{Thread.sleep(forTimeInterval:0.05)}
        if proc.isRunning {proc.terminate();return nil}
        let data=pipe.fileHandleForReading.readDataToEndOfFile()
        guard proc.terminationStatus==0,data.count<16000,let result=try? JSONDecoder().decode(BrowserReport.self,from:data),
            result.valid, !inspect || !result.rows.contains(where:{$0.state=="pending"}) else{return nil}
        return result
    }
}

struct RecoveryReport:Decodable {
    let phase:String, cause:String, count:Int, at:Int
    let elapsed:Int?,instance:String?
    static func current()->RecoveryReport? {
        let path="/private/var/run/minigate-solo.recovery"
        guard controlPresent(),ownedFile(path),let d=try? Data(contentsOf:URL(fileURLWithPath:path)),d.count<1024,
              let r=try? JSONDecoder().decode(RecoveryReport.self,from:d), r.count>=0, r.at>0 else{return nil}
        return r
    }
    func describe(session:String?)->String {
        let reasons=["wifi":"换网取址","relay":"网关异常退出","guard":"独立守护中断","timeout":"转发心跳超时","link":"网络或隧道中断","recheck":"手动复查","wake":"唤醒后复查"]
        let causeText=reasons[cause] ?? "连接复查"
        let hour=Date(timeIntervalSince1970:TimeInterval(at)).formatted(date:.omitted,time:.standard)
        let n="本次服务运行期间中断 \(count) 次"
        if phase=="checking" && session==nil {return "\(hour)  \(causeText) · 等待重新放行。\(n)"}
        guard let session,instance==session else{return "正在等待本轮核验结果。"}
        if phase=="first" {return "\(hour)  首次放行。\(n)"}
        guard phase=="restored",let elapsed,elapsed>=0 else{return "本轮恢复详情暂不可用。"}
        return "\(hour)  \(causeText) · 约 "+String(format:"%.1f",Double(elapsed)/1000)+" 秒后重新通过核验。"+n
    }
}

// Trigger a single non-personal DNS lookup in the user's actual browser.
// Rendering the local page is not by itself a positive result.
enum BrowserDNS {
    static func session(_ s:[String:Any])->String? {
        guard verified(s),let id=s["instance"] as? String, (16...20).contains(id.count),
              id.allSatisfy({$0.isNumber}) else{return nil}
        return id
    }
    static func handler()->URL? {
        guard let u=URL(string:"https://example.com/") else{return nil}
        return NSWorkspace.shared.urlForApplication(toOpen:u)
    }
    static func check(_ reply:@escaping (Bool,String)->Void) {
        guard let start=session(trustedStatus()),let app=handler() else{
            reply(false,"需要当前网关已放行，且系统有默认浏览器。");return
        }
        let token=UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
        let tag=SHA256.hash(data:Data(token.utf8)).map{String(format:"%02x",$0)}.joined()
        let host="solo-check-"+token+".example.com"
        let html="""
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https://\(host); style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <title>MiniGate Solo · 浏览器 DNS 复测</title><style>
        body{font:17px/1.8 -apple-system,sans-serif;color:#243b41;background:#f5faf8;max-width:34em;margin:16vh auto;padding:24px}
        strong{color:#147365}h1{font-size:28px}</style></head>
        <body><strong>MiniGate Solo</strong><h1>浏览器 DNS 复测</h1>
        本页只触发一次随机测试域名的查询。域名没有网页是正常的。<br>
        请回到 MiniGate Solo 按 ⌘0 查看核对结果。此页可以关闭。
        <img src="https://\(host)/" width="1" height="1" alt=""></body></html>
        """
        let dir=fm.temporaryDirectory.appendingPathComponent("Solo-Check-"+UUID().uuidString,isDirectory:true)
        let file=dir.appendingPathComponent("Browser-DNS.html")
        func removePage(){try? fm.removeItem(at:file);try? fm.removeItem(at:dir)}
        do{
            try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            try Data(html.utf8).write(to:file,options:.withoutOverwriting)
        }catch{try? fm.removeItem(at:dir);reply(false,"无法准备本地测试页。");return}
        let opts=NSWorkspace.OpenConfiguration()
        opts.activates=false
        guard session(trustedStatus())==start else{removePage();reply(false,"连接变化，已取消。");return}
        var finished=false
        var opened=false
        let end=ProcessInfo.processInfo.systemUptime+19
        func done(_ good:Bool,_ desc:String){
            guard !finished else{return}
            finished=true;removePage();reply(good,desc)
        }
        func waitForReceipt(){
            guard !finished else{return}
            let s=trustedStatus()
            guard session(s)==start else{done(false,"连接已变化，本轮作废。");return}
            if opened && (s["dnsSample"] as? String)==tag {
                done(true,"网关收到了本次查询，并通过隧道内的加密 DNS 取得答复。仅适用于这次取样。");return
            }
            if ProcessInfo.processInfo.systemUptime>=end{
                done(false,"未取得匹配的答复。浏览器可能自选加密 DNS、拦截测试资源或超时。无法据此认定泄露。");return
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35){waitForReceipt()}
        }
        NSWorkspace.shared.open([file],withApplicationAt:app,configuration:opts){app,error in
            DispatchQueue.main.async{
                guard app != nil,error==nil else{done(false,"无法在默认浏览器打开测试页。");return}
                opened=true
            }
        }
        waitForReceipt()
    }
}

struct RadioObservation: Decodable,Equatable {
    let signal,rate,receive,failed,resend,frames,samples,age:Int
    static func current()->Self? {
        let policy="/Library/MiniGateSolo/policy.py"
        guard ownedFile(policy) else{return nil}
        let (ok,raw)=runLocal("/usr/bin/python3",["-I","-B",policy,"--wifi-summary"])
        guard ok,raw.utf8.count<=512,let x=try? JSONDecoder().decode(Self.self,from:Data(raw.utf8)),x.valid else{return nil}
        return x
    }
    var valid:Bool {(-120 ... -1).contains(signal) && (1...6).contains(samples) && (0...30).contains(age) &&
        [rate,receive].allSatisfy{(0...100000).contains($0)} && [frames,resend,failed].allSatisfy{(0...10000000).contains($0)}}
    var rates:String {String(format:"发送 %.1f  ·  接收 %.1f Mbps",Double(rate)/10,Double(receive)/10)}
    var counts:String {"信号 \(signal) dBm   ·   重传 \(resend) 次   ·   发送失败 \(failed) 次"}
    var warning:Bool {samples>=2 && frames>=4 && (failed>=4 || (rate<=120 && resend>=8))}
}

struct LinkReading:Equatable {
    let rtt,retrans,ssh,retries:Int
    let stagger:Bool
    static func current(_ status:[String:Any])->Self?{
        guard let s=status["link"] as? [String:Int],let r=s["RTT"],let n=s["Retrans"],
              let a=status["sshMS"] as? Int, let retries=status["dnsControlRetries"] as? Int,
              (0...600000).contains(r),n>=0,(0...60000).contains(a),retries>=0 else{return nil}
        return Self(rtt:r,retrans:n,ssh:a,retries:retries,stagger:status["stagger"] as? Bool == true)
    }
    var summary:String {"主通道 RTT \(rtt) ms   ·   TCP 累计重传 \(retrans) 次\nSSH 握手 \(ssh) ms   ·   DNS 对照补试 \(retries) 次"}
}

final class SafetyReview:ObservableObject {
    @Published var radio:RadioObservation?
    @Published var link:LinkReading?
    @Published var measuring=false
    @Published var radioTime=""
    private var lastRadio=Date.distantPast
    func sampleRadio(){
        guard !measuring,Date().timeIntervalSince(lastRadio)>20 else{return}
        lastRadio=Date();measuring=true
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let x=RadioObservation.current()
            DispatchQueue.main.async { [weak self] in
                guard let self else{return}
                self.radio=x;self.measuring=false
                self.radioTime=Date().addingTimeInterval(-Double(x?.age ?? 0)).formatted(date:.omitted,time:.standard)
            }
        }
    }
    private var win:NSWindow?
    private var timer:Timer?
    @Published var issues=false
    @Published var logLimit=15
    @Published var showEvents=false
    @Published var loading=false
    @Published var logError=false
    @Published var events=[SecurityEvent]()
    @Published var eventHint="按本机时区显示，最新在前"
    func loadEvents(){
        guard !loading else{return}
        loading=true
        DispatchQueue.global(qos:.utility).async {
            let records=SecurityEvent.decode(PanelLink.securityHistory())
            DispatchQueue.main.async {
                self.events=records ?? []
                self.logError=records==nil
                self.eventHint=records==nil ? "读取失败":"本机时间 · 最新在前 · 共 \(self.events.count) 条"
                self.loading=false
            }
        }
    }
    @Published var recovery="正在读取本机状态"
    @Published var security:SoloServerStats?
    @Published var active=false
    @Published var reading=false
    @Published var probing=false
    @Published var result="未测试。此项用于诊断，不改变放行条件。"
    @Published var note="正在识别独立浏览器…"
    @Published var detail:[BrowserReport.Row]=[]
    @Published var warning=false
    @Published var positive=false
    @Published var currentBrowser="默认浏览器"
    private var sampledSession:String?
    func refresh(){
        let status=trustedStatus()
        let current=BrowserDNS.session(status)
        let on=current != nil
        let stats=on ? SoloServerStats.read(status):nil
        let sampled=on ? LinkReading.current(status):nil
        if link != sampled{link=sampled}
        if !showEvents{sampleRadio()}
        if security != stats {security=stats}
        let next=RecoveryReport.current()?.describe(session:current) ?? (controlPresent() ? "正在等待本轮独立核验。" : "启用保护后显示最近一次中断和重新放行用时。")
        if active != on{active=on}
        if recovery != next{recovery=next}
        if positive && sampledSession != current{positive=false;result="本次连接已变更，请重新测试。"}
    }
    func inspect(_ pages:Bool){
        guard !reading else{return}
        reading=true;note=pages ? "正在核对网页，可能需要允许自动化…":"正在识别独立浏览器…"
        detail=[];warning=false
        DispatchQueue.global(qos:.userInitiated).async {
            let data=BrowserReport.read(pages)
            DispatchQueue.main.async {
                self.reading=false
                guard let data else{self.warning=true;self.note="未取得完整结果。请保存网页并退出浏览器后复核。";return}
                self.detail=data.rows
                self.warning=data.held+data.unsupported>0
                let time=Date().formatted(date:.omitted,time:.standard)
                if self.warning{self.note=time+"  有浏览器无法核对，恢复直连前请先处理。"}
                else if data.rows.isEmpty{self.note=time+"  未发现正在运行的独立浏览器。"}
                else{self.note=time+(pages ? "  已检查本次可见标签页，未关闭任何网页。":"  仅识别运行中的浏览器，未读取标签页。")}
            }
        }
    }
    func sample(){
        guard active && !probing else{return}
        probing=true;positive=false;sampledSession=BrowserDNS.session(trustedStatus());result="请稍候，正在比对本轮查询…"
        BrowserDNS.check {good,text in
            self.result=text;self.positive=good;self.probing=false;self.refresh()
        }
    }
    func show(){
        if win==nil{
            let controller=NSHostingController(rootView:SafetyView(model:self))
            let w=NSWindow(contentViewController:controller)
            w.title="连接保护与浏览器检查";w.styleMask=[.titled,.closable,.resizable,.miniaturizable]
            w.isReleasedWhenClosed=false
            let height=min(610,(NSScreen.main?.visibleFrame.height ?? 730)-68)
            w.setContentSize(NSSize(width:620,height:max(400,min(590,height))))
            w.contentMinSize=NSSize(width:520,height:380);w.center();win=w
        }
        currentBrowser=BrowserDNS.handler()?.deletingPathExtension().lastPathComponent ?? "默认浏览器"
        refresh()
        if win?.isVisible != true {if showEvents{loadEvents()}else{inspect(false)}}
        win?.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        timer?.invalidate()
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] t in
            guard let self,self.win?.isVisible==true else{t.invalidate();return}
            self.refresh()
        }
    }
}

struct SafetyView:View {
    @ObservedObject var model:SafetyReview
    @ViewBuilder func section<Content: View>(_ title:String,_ symbol:String,@ViewBuilder content:()->Content)->some View {
        VStack(alignment:.leading,spacing:10) {
            Label(title,systemImage:symbol).font(.system(size:15,weight:.semibold))
            content()
        }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
        .background(.background,in:RoundedRectangle(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(.secondary.opacity(0.14)))
    }
    var body:some View {
        if model.showEvents { EventList(model:model) }
        else {overview}
    }
    var overview:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:13){
                section("异常断线与恢复","shield.lefthalf.filled") {
                    Label(model.active ? "当前已放行 · 11 项核验通过":"当前未确认放行", systemImage:model.active ? "checkmark.circle.fill":"minus.circle")
                        .foregroundStyle(model.active ? Color.green:Color.secondary).font(.headline)
                    Text(model.recovery).fixedSize(horizontal:false,vertical:true)
                    Button("查看安全日志"){model.showEvents=true;model.loadEvents()}
                    Text("用时从系统发现中断算起。主动恢复直连和意外断线是两种操作。").font(.callout).foregroundStyle(.secondary)
                }
                section("无线与主通道","waveform.path.ecg"){
                    if let x=model.radio {
                        Text(x.rates).font(.body.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
                        Text(x.counts).font(.callout.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
                        if x.warning {
                            Label("无线重传或发送失败较多。请检查热点位置，或对比 5 GHz 频段。",systemImage:"wifi.exclamationmark").font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                        }
                        Text("本地 Wi-Fi 速率及每采样计数的中位数 · 最近 \(x.samples) 个样本 · \(model.radioTime)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    } else {
                        Text(model.measuring ? "正在读取无线质量…" : "当前没有可用的近期 Wi-Fi 样本。").font(.callout).foregroundStyle(.secondary)
                    }
                    if let d=model.link {
                        Divider()
                        Text(d.summary).font(.callout.monospacedDigit()).fixedSize(horizontal:false,vertical:true)
                        if d.stagger {Text("本轮已错开出口探测，全部核验条件保持不变。").font(.caption).foregroundStyle(.secondary)}
                    }
                    Text("仅作诊断。无线速率不代表蜂窝网速，未取到样本时不推断原因。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                section("服务器安全","lock.shield"){
                    if let data=model.security { SoloServerSummary(stat:data) }
                    else {
                        Text("当前没有新鲜的服务器统计。需要启用专用密钥并连接配套的监控服务。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
                section("恢复直连前的网页检查","macwindow.on.rectangle") {
                    Text(model.note).foregroundStyle(model.warning ? Color.orange:Color.secondary)
                    ForEach(Array(model.detail.enumerated()),id:\.offset){ _,d in
                        Text(d.text).font(.body).fixedSize(horizontal:false,vertical:true)
                    }
                    HStack{
                        Button("刷新范围"){model.inspect(false)}
                        Button("只读核对标签页"){model.inspect(true)}.buttonStyle(.borderedProminent)
                        if model.reading{ProgressView().controlSize(.small)}
                    }.disabled(model.reading)
                    Text("只统计相关标签页，不保存标题和网址。内嵌网页及系统未识别的浏览器请自行检查。实际断开时会再次核对。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                section("默认浏览器 DNS 复测","network") {
                    Text(model.result).foregroundStyle(model.positive ? Color.green:Color.primary).fixedSize(horizontal:false,vertical:true)
                    HStack {
                        Button("用 \(model.currentBrowser) 复测"){model.sample()}.disabled(!model.active || model.probing)
                        if model.probing{ProgressView().controlSize(.small)}
                    }
                    Text("仅在保护放行后可用。打开一张临时本地页，查询 example.com 的随机子域名，最多等 19 秒。解析服务与网页出口可以不同。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
        }.frame(minWidth:510,idealWidth:620,minHeight:380,idealHeight:590).background(Color(nsColor:.windowBackgroundColor))
    }
}


// Privacy boundary: display a closed vocabulary. The service never returns
// arbitrary log messages, network addresses or user-selected files.
struct SecurityEvent: Decodable, Equatable {
    let code:String, at:Int, wifi:String, filter:String
    let ms,tcp,ssh,first,rx,tx,retry:Int?
    let pin:Bool?
    let budget,keyms,rtt,retr,sent,tries,checkms,a1,an:Int?
    let target,issue:String?
    let signal,rate,receive,resend,failed,frames,samples,age:Int?
    static let targets=["ns":"DNS NS","ptr":"DNS PTR","ip4":"IPv4 出口对照","dual":"双栈站点出口对照","region":"地区对照","web":"WebKit 出口页","compare":"WebKit 对照页"]
    static let reasons=["timeout":"本地等待超时","tls":"TLS 核验失败","transport":"传输中断","upstream":"上游返回 SERVFAIL","command":"对照进程未完成","permit":"许可失效","invalid":"响应无效","http":"HTTP 状态或格式异常","cancelled":"已取消","unknown":"原因待核对","evidence":"本轮隧道证据不足","record":"缺少有效记录","rcode":"解析状态异常","validation":"核验未通过"]
    var radio:RadioObservation?{
        guard let signal,let rate,let receive,let resend,let failed,let frames,let samples,let age else{return nil}
        let x=RadioObservation(signal:signal,rate:rate,receive:receive,failed:failed,resend:resend,frames:frames,samples:samples,age:age)
        return x.valid ? x:nil
    }
    var safe:Bool {
        guard code != "radio" || radio != nil else{return false}
        guard (target==nil && issue==nil) || (Self.targets[target ?? ""] != nil && Self.reasons[issue ?? ""] != nil) else{return false}
        return [budget,keyms,rtt,retr,sent,tries,checkms,a1,an].allSatisfy{($0 ?? 0) >= -1 && ($0 ?? 0)<1099511627776}
    }
    static let names:[String:String] = [
        "radio":"Wi-Fi 质量快照","requested":"已请求建立受保护连接","locked":"守护已加载拒绝规则",
        "wifi_down":"等待 Wi-Fi 链路或受控地址","wifi_up":"受控网络地址恢复","wifi_change":"发起换网或重新取址",
        "dhcp_auto":"本地链路连续异常，自动重新取址",
        "dhcp_start":"正在获取局域网地址","dhcp_ok":"取址完成，等待核验","dhcp_failed":"Wi-Fi 取址失败或配置不符合要求",
        "opened":"首次通过 11 项核验","restored":"重新通过 11 项核验","recheck":"手动复查",
        "wake":"系统唤醒或时间发生变化","guard":"独立守护异常","relay":"转发进程异常退出","timeout":"本机心跳超时",
        "link":"连接中断，原因未确定","cancelled":"本轮连接已取消","local_config":"本机凭据或参数检查失败",
        "host_key":"服务器主机指纹异常，已拒绝","auth_denied":"服务器拒绝身份验证",
        "limit_hint":"收到 SSH 限流提示，待服务端确认","unreachable":"链路、地址或路由不可用",
        "ssh_heartbeat":"已建立的 SSH 通道未响应","ssh_closed":"SSH 通道中断","ssh_failure":"SSH 检查失败",
        "dns":"DNS 或加密解析核验失败","webrtc":"WebRTC 或 STUN 核验未通过","ipv6":"IPv6 保护核验失败",
        "firewall":"本机防火墙核验失败","route":"网卡或路由变化","identity":"组件完整性核验失败",
        "exit":"固定出口核验未通过","server_policy":"服务器策略核验失败","profile":"配置或钥匙串状态变化",
        "clock":"系统时钟或时区异常","proof":"本轮安全核验未通过","direct_approved":"通过密码与清理复查，已恢复直连",
        "direct_hold":"切换中止，保护已重新启用","direct_denied":"直连授权未通过",
        "daily":"连续运行满 24 小时，重新全检"
    ]
    static let failures = ["timeout":"超时","reset":"被重置","refused":"被拒绝","eof":"对端提前关闭","other":"失败"]
    var title:String {
        if let target,let issue,let t=Self.targets[target],let r=Self.reasons[issue]{return t+" · "+r}
        if code=="ssh_timeout"{
            if pin==true{return "SSH 握手超时 · 已核对主机指纹"}
            if first == -1{return "SSH 握手超时 · 未收到首字节"}
            if let first,first>=0{return "SSH 握手超时 · 已收到响应，尚未核对指纹"}
        }
        if let label=Self.names[code] {return label}
        let bits=code.split(separator:"_")
        if bits.count==2,let cause=Self.failures[String(bits[1])] {
            if bits[0]=="tcp"{return "TCP 建连"+cause}
            if bits[0]=="ssh"{return "SSH 握手"+cause}
        }
        return "未分类事件"
    }
    var normal:Bool {if code=="radio"{return radio?.warning != true};return ["opened","restored","requested","locked","dhcp_ok","dhcp_start","recheck","daily"].contains(code)}
    var timeText:String {Date(timeIntervalSince1970:TimeInterval(at)).formatted(date:.abbreviated,time:.standard)}
    var line:String {
        if let x=radio {return x.rates+"   ·   "+x.counts}
        var info=[["blocked":"已核对阻断规则","checked":"11 项通过","direct":"已恢复直连"][filter] ?? "未确认过滤状态"]
        if wifi=="up"{info.append("Wi-Fi 接口活跃")}else if wifi=="down"{info.append("Wi-Fi 未连接")}
        if let ms,ms>0{info.append(String(format:"恢复 %.1f 秒",Double(ms)/1000))}
        if let retry,retry>0{info.append("本轮中断或失败 \(retry) 次")}
        return info.joined(separator:"  ·  ")
    }
    var measure:String {
        if let x=radio {return "近 \(x.samples) 个无线样本的中位数"+(x.warning ? " · 无线重传或失败较多":"")}
        var text=[String]()
        if let tries,let checkms{
            text.append("对照 \(tries) 次 · 共 \(checkms) ms")
            if tries>1,let a1,let an{text.append("首轮 \(a1) ms / 末轮 \(an) ms")}
        }
        if let tcp,tcp>=0{text.append("TCP \(tcp) ms")}
        if let ssh,ssh>=0{
            text.append("SSH \(ssh) ms")
            if let first{text.append(first>=0 ? "首字节 \(first) ms":"未收到首字节")}
            if let rx,let tx{text.append("握手收 \(rx) B / 发 \(tx) B")}
            if let keyms,keyms>=0, pin==true{text.append("指纹 \(keyms) ms")}else if pin==true{text.append("已核对指纹")}
            if let budget,budget>0{text.append("握手上限 \(budget) ms")}
        }
        if let rtt,let retr{text.append("主通道 RTT \(rtt) ms · TCP 累计重传 \(retr) 次")}
        return text.joined(separator:"  ·  ")
    }
    static func decode(_ data:Data?)->[Self]? {
        guard let data,data.count<=96*1024,let list=try? JSONDecoder().decode([Self].self,from:data),list.count<=300,
              list.allSatisfy({$0.safe && $0.at>0 && $0.at<32503680000 && $0.code.count<32 &&
                ["up","down","unknown"].contains($0.wifi) && ["blocked","checked","unknown","direct"].contains($0.filter) &&
                [$0.tcp,$0.ssh,$0.ms,$0.first,$0.rx,$0.tx,$0.retry].allSatisfy({($0 ?? 0) >= -1 && ($0 ?? 0)<1099511627776})})
        else{return nil}
        return Array(list.reversed())
    }
}

struct EventList:View {
    @ObservedObject var model:SafetyReview
    var body:some View{
        let rows=model.issues ? model.events.filter{!$0.normal}:model.events
        VStack(alignment:.leading,spacing:10){
            HStack{
                Text("安全日志").font(.title2.bold())
                Spacer()
                Button("刷新"){model.loadEvents()}.disabled(model.loading)
                Button("返回检查"){model.showEvents=false}
            }
            HStack{
                Text(model.eventHint).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Toggle("只看异常和直连",isOn:$model.issues).toggleStyle(.checkbox)
            }
            ScrollView{
                LazyVStack(alignment:.leading,spacing:9) {
                    if rows.isEmpty {
                        Text(model.loading ? "正在读取…":(model.logError ? "暂时无法读取本机日志，请稍后刷新。":(model.issues ? "当前记录中没有异常或直连事件。":"尚无新版记录。下次启动保护后会自动记录。")))
                            .foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,22)
                    }
                    ForEach(Array(rows.prefix(model.logLimit).enumerated()),id:\.offset){_,e in
                        VStack(alignment:.leading,spacing:5){
                            Text(e.timeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Label(e.title,systemImage:e.normal ? "checkmark.circle":"exclamationmark.circle").font(.headline)
                            Text(e.line).font(.callout)
                            if !e.measure.isEmpty {Text(e.measure).font(.callout.monospacedDigit()).foregroundStyle(.secondary)}
                        }.fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(12)
                        .background(.background,in:RoundedRectangle(cornerRadius:12))
                    }
                    if rows.count>model.logLimit{Button("显示更多"){model.logLimit+=30}}
                }.padding(.trailing,4)
            }.textSelection(.enabled)
            Text("只保留最近 300 条，最多 96 KiB。Wi-Fi 在本机取样，不能据此判定手机蜂窝网络或运营商故障。规则读回不等于连续抓包。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(18).frame(minWidth:510,idealWidth:620,minHeight:380,idealHeight:590).background(Color(nsColor:.windowBackgroundColor))
    }
}


struct SoloServerStats: Equatable {
    let values:[String:Int]
    static let fields:Set<String>=["version","since","updated","failed","invalid","penalties","blocked","active","mac","admin","unknown","other","maxstart","errors","lastAlert","lastMac","lastAdmin"]
    static func read(_ raw:[String:Any],_ now:Int=Int(Date().timeIntervalSince1970))->Self?{
        guard let m=raw["serverSecurity"] as? [String:Int],Set(m.keys)==fields,
              m.values.allSatisfy({$0>=0 && $0 <= 4503599627370496}),m["version"]==1,
              let update=m["updated"], let boot=m["since"],boot>0,boot<=update,now-update >= -10,now-update<=65,
              ["lastAlert","lastMac","lastAdmin"].allSatisfy({(m[$0] ?? Int.max)<=update+1}) else{return nil}
        return Self(values:m)
    }
    subscript(_ key:String)->Int {values[key] ?? 0}
    func date(_ k:String)->String{
        let t=self[k];guard t>0 && t<32503680000 else{return "尚未记录"}
        return Date(timeIntervalSince1970:TimeInterval(t)).formatted(date:.abbreviated,time:.standard)
    }
}
struct SoloServerSummary:View{
    let stat:SoloServerStats
    func cell(_ label:String,_ key:String)->some View{
        VStack(alignment:.leading,spacing:3){
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(String(stat[key])).font(.system(size:19,weight:.semibold,design:.rounded)).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading).padding(9)
         .background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9){
            Label("本次隧道使用专用密钥",systemImage:"key.fill").font(.headline)
            Text("统计自 "+stat.date("since")+"   ·   更新于 "+stat.date("updated")).font(.caption).foregroundStyle(.secondary)
            if stat["unknown"]>0 || stat["other"]>0 || stat["errors"]>0{
                Text("请核对服务器记录。未登记的登录 \(stat["unknown"]) 次，密码登录 \(stat["other"]) 次，防护异常 \(stat["errors"]) 次。").font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            HStack{cell("无效用户名","invalid");cell("认证失败","failed");cell("受限来源","active")}
            HStack{cell("已拦截连接包","blocked");cell("累计限制","penalties");cell("SSH 并发拒绝","maxstart")}
            Text("已登记的密钥登录   Mac \(stat["mac"]) 次   ·   Windows \(stat["admin"]) 次")
            Text("无效用户名与认证失败可能来自同一次尝试。监控中断不会触发直连。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

