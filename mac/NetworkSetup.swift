import AppKit
import Darwin

/// Direct mode edits only the intended server. Live results always come from Relay.
final class NetworkSetup: NSObject, NSWindowDelegate {
    private weak var owner: Gate?
    private var window: NSWindow?
    private var form: [String:NSTextField] = [:]
    private var facts: [String:NSTextField] = [:]
    private var subtitle: NSTextField?
    private var note: NSTextField?
    private var state: NSTextField?
    private var previous: NSButton?
    private var save: NSButton?
    private var done: NSButton?
    private var editing = false
    private var automatic = true
    private var method:NSButton?
    private var submitting = false
    private var preview = false
    private let width: CGFloat = 648
    private let backend = "/Library/MiniGateSolo/network.py"

    init(_ gate: Gate) { owner=gate; super.init() }

    static func target(_ config:[String:Any]) -> String {
        let pieces = ["ExitMasked","Country","Zone"].compactMap{config[$0] as? String}.filter{!$0.isEmpty}
        if pieces.isEmpty {return "尚未配置网络"}
        let prefix = config["ExitMasked"] == nil ? "已保存的网络 · " : "目标出口 · "
        return prefix+pieces.joined(separator:" · ")+" · 待核验"
    }

    private var available: Bool {
        guard let gate=owner, gate.currentLocation=="Automatic", !controlPresent(), !ownedFile(solo+"/stop"),
              ownedFile(backend), ownedFile(solo+"/solo.py") else{return false}
        return !fm.fileExists(atPath:settingsFile) || !paired().isEmpty
    }

    func show(preview:Bool=false) {
        guard let gate=owner else{return}
        if let w=window, w.isVisible {
            if !self.preview {NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)}
            return
        }
        self.preview=preview
        automatic = !CommandLine.arguments.contains("--manual-setup")
        if !preview {gate.dawn?.cancel()}
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:width,height:586),
                       styleMask:[.titled,.closable],backing:.buffered,defer:false)
        w.title="MiniGate Solo   ·   配置网络";w.delegate=self;w.isReleasedWhenClosed=false
        w.isRestorable=false;w.appearance=NSAppearance(named:.aqua);w.backgroundColor=paper
        window=w
        let config=preview ? [:] : paired()
        let status=preview ? [:] : trustedStatus()
        let direct=preview || available
        build(edit:direct,config:config)
        render(config:config,status:status,passed:!preview && gate.currentLocation=="MiniGateSolo" && verified(status))
        if preview {
            w.setFrameOrigin(NSPoint(x:-17000,y:-17000));w.orderBack(nil)
        } else {
            w.center()
            NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)
            if direct {w.makeFirstResponder(form["Host"])}
        }
    }

    func refresh(config:[String:Any],status:[String:Any],verified:Bool,ordinary:Bool) {
        guard let w=window,w.isVisible,!preview,!submitting else{return}
        let direct=ordinary && available
        if editing != direct {build(edit:direct,config:config)}
        render(config:config,status:status,passed:verified)
    }

    private func render(config:[String:Any], status:[String:Any], passed:Bool) {
        if editing {
            state?.stringValue=automatic ? "首尔   /   自动配置":"直连   /   手动配置"
            subtitle?.stringValue=automatic ? "适用于单网卡、双固定公网 IPv4 的专用 Linux 云服务器。" : (config.isEmpty ? "用于已有选源和双层规则的服务器。" : Self.target(config))
            subtitle?.toolTip=subtitle?.stringValue
            previous?.isHidden=config["HasPrevious"] as? Bool != true
            let ready = owner?.busy == false && !submitting
            previous?.isEnabled=ready && !preview
            save?.isEnabled=ready
            method?.isEnabled=ready
            return
        }
        state?.stringValue=passed ? "只读   /   本轮已核验":"只读   /   未放行"
        state?.textColor=passed ? violet:amber
        subtitle?.stringValue=passed ? (status["description"] as? String ?? "本轮检查已通过") : Self.target(config)
        for (key,value) in facts {
            value.stringValue=passed ? (status[key] as? String ?? "未报告") : "待核验"
        }
        facts["policy"]?.stringValue=passed ? "服务器双层规则已核对":"待核验"
        if !ownedFile(backend) || !ownedFile(solo+"/solo.py") {
            note?.stringValue="请安装与面板匹配的 MiniGate Solo 服务，再配置网络。"
        } else if fm.fileExists(atPath:settingsFile) && config.isEmpty {
            note?.stringValue="无法读取当前账户的配置。请核对安装账户和本机服务。"
        } else {
            note?.stringValue=passed ? "修改网络或初始化服务器前，请先正常断开，回到本地直连。" : (status["stage"] as? String ?? "仅在本地直连时可以更改网络。")
        }
    }

    private func build(edit:Bool,config:[String:Any]) {
        guard let w=window else{return}
        clearPasswords()
        editing=edit
        form.removeAll();facts.removeAll();previous=nil;save=nil;method=nil
        let height:CGFloat=edit ? 586:394
        let view=PaperView(frame:NSRect(x:0,y:0,width:width,height:height))
        w.setContentSize(view.frame.size);w.contentView=view
        func place(_ item:NSView,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat) {
            item.frame=NSRect(x:x,y:y,width:width,height:height)
            view.addSubview(item)
        }
        @discardableResult func text(_ s:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ span:CGFloat,
                                     _ weight:NSFont.Weight = .regular,_ color:NSColor=gray,
                                     _ right:Bool=false)->NSTextField {
            let item=label(s,size,weight,color)
            item.alignment=right ? .right:.left
            place(item,x,y,span,ceil(size*1.45)+2)
            return item
        }
        func section(_ y:CGFloat,_ height:CGFloat) {
            let box=NSView();box.wantsLayer=true;box.layer?.backgroundColor=sheet.cgColor
            box.layer?.borderColor=thread.cgColor;box.layer?.borderWidth=1;box.layer?.cornerRadius=12
            place(box,20,y,608,height)
        }
        @discardableResult func button(_ title:String,_ sel:Selector,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,
                                       _ mark:Mark,_ strong:Bool=false)->NSButton {
            let b=InkButton(title:title,target:self,action:sel)
            b.style=strong ? .launch:.tool;b.mark=mark;b.isBordered=false
            b.setButtonType(.momentaryChange);b.setAccessibilityLabel(title)
            place(b,x,y,width,34)
            return b
        }
        func input(_ key:String,_ name:String,_ prompt:String,_ x:CGFloat,_ y:CGFloat,
                   _ width:CGFloat=277,_ secure:Bool=false) {
            text(name,x,y,12,width,.medium)
            let field:NSTextField=secure ? NSSecureTextField(frame:.zero):NSTextField(frame:.zero)
            field.placeholderString=prompt
            field.font=key=="ServerKey" ? NSFont.monospacedSystemFont(ofSize:13,weight:.regular) : NSFont.systemFont(ofSize:14)
            field.isAutomaticTextCompletionEnabled=false
            field.cell?.usesSingleLineMode=true
            field.cell?.isScrollable=true
            field.bezelStyle = .roundedBezel
            field.setAccessibilityLabel(name)
            if ["Host","Zone","Country"].contains(key) {
                field.stringValue=config[key=="Host" ? "Endpoint":key] as? String ?? ""
            }
            place(field,x,y+19,width,27)
            form[key]=field
        }
        let globe=NSImageView()
        globe.image=Mark.globe.image(26,sea,redClay)
        place(globe,22,17,28,28)
        text(edit ? "配置网络":"网络详情",59,14,21,290,.bold,ink)
        state=text("",342,21,13,282,.semibold,sea,true)
        subtitle=text("",23,49,13,edit ? 415:602)
        if edit {
            method=button(automatic ? "切换到手动配置":"雨云首尔自动配置",#selector(changeMode),452,41,175,.retry)
        }
        if edit && automatic {
            section(82,178)
            text("服务器登录",38,94,15,200,.semibold,ink)
            text("SSH  ·  TCP 22",360,95,12,249,.medium,sea,true)
            input("Host","管理 IP","可登录 SSH 的普通公网 IPv4",38,126)
            input("Exit","出口 IP","同一台服务器的另一个公网 IPv4",333,126)
            input("ServerUser","服务器账号","root 或免交互 sudo 管理员",38,184)
            input("Password","服务器密码","核实主机指纹后才会发送",333,184,277,true)
            section(270,160)
            text("确认后自动执行",38,282,15,212,.semibold,ink)
            text("KR   /   Asia/Seoul",338,283,12,271,.semibold,sea,true)
            let steps=[
                ("01","核对主机","确认指纹，检查两个地址和现有网络规则。"),
                ("02","配置服务器","备份路由，设置出口选源和两层防火墙。"),
                ("03","验证与放行","重新连接 SSH，全部 11 项通过后保留配置。")]
            for (i,row) in steps.enumerated(){
                let y=CGFloat(318+i*35)
                text(row.0,39,y,13,33,.bold,sea)
                text(row.1,76,y-1,14,119,.semibold,ink)
                text(row.2,205,y,13,402)
            }
            text("请先退出 Claude，关闭自动时区，并将 Mac 时区设为首尔。",24,452,12,439,.medium,ink)
            button("日期与时间…",#selector(openDateTime),480,443,145,.clock)
            previous=button("切回上一配置…",#selector(restore),21,536,152,.retry)
            save=button("检查服务器…",#selector(store),466,536,161,.secure,true)
        } else if edit {
            section(78,182)
            text("固定出口",38,89,14,230,.semibold,ink)
            text("SSH  ·  TCP 22    /    双层规则",320,90,12,289,.medium,sea,true)
            input("Host","服务器入口 IPv4","SSH 公网地址",38,116)
            input("Exit","预期出口 IPv4","不同于入口的固定公网地址",333,116)
            input("Country","出口国家或地区","两位代码，如 JP",38,170)
            input("Zone","目标时区","IANA 名称，如 Asia/Tokyo",333,170)
            text("在系统设置中关闭自动时区，手动选择与目标相同的时区。",38,229,12,415)
            button("日期与时间…",#selector(openDateTime),477,220,134,.clock)
            section(270,154)
            text("服务器登录",38,281,14,210,.semibold,ink)
            text("请从可信的独立渠道核对 SSH 主机指纹",277,282,12,332,.medium,sea,true)
            input("ServerKey","SSH 主机指纹","SHA256:…",38,307,572)
            input("ServerUser","SSH 用户名","服务器账户",38,362)
            input("Password","SSH 密码","保存在本机系统钥匙串",333,362,277,true)
            input("AdminPassword","本机管理员登录密码","仅供本次授权，使用后清空",24,439,286,true)
            text("保存只做本地检查，不切换网络。",327,442,12,298,.semibold,ink)
            text("回到主窗口连接后，系统才会核验出口。",327,464,12,298)
            previous=button("切回上一配置…",#selector(restore),21,536,152,.retry)
            save=button(config.isEmpty ? "保存网络":"替换网络…",#selector(store),501,536,126,.secure,true)
        } else {
            section(80,204)
            let rows=[("exitMasked","实测出口 IPv4"),("country","出口国家或地区"),("zone","浏览器时区"),
                      ("language","浏览器语言（仅展示）"),("policy","服务端规则")]
            for (i,pair) in rows.enumerated() {
                let y=CGFloat(99+i*37)
                text(pair.1,40,y,13,185,.medium)
                facts[pair.0]=text("",226,y,14,380,.semibold,ink,true)
            }
        }
        note=text(edit ? (automatic ? "预检不会修改服务器。启用临时规则后，180 秒内未完成确认将尝试回退。":"请为服务器和 Mac 使用不同的密码。切回上一配置时只需验证本机密码。"):"",23,edit ? 496:305,12,602,.medium)
        note?.maximumNumberOfLines=2;note?.cell?.usesSingleLineMode=false
        note?.lineBreakMode = .byWordWrapping
        note?.frame.size.height=36
        done=button(edit ? "关闭":"完成",#selector(close),edit ? (automatic ? 363:401):526,edit ? 536:345,96,.info)
        done?.keyEquivalent="\u{1b}"
        w.recalculateKeyViewLoop()
    }

    @objc private func changeMode() {
        guard editing,!submitting,owner?.confirming==false else{return}
        let current = ["Host","Exit","ServerUser"].compactMap { key in
            form[key].map { (key,$0.stringValue) }
        }
        automatic.toggle()
        build(edit:true,config:paired())
        for (key,value) in current {form[key]?.stringValue=value}
        owner?.tick()
    }

    private func adminPrompt(_ gate:Gate,restore:Bool)->String? {
        let alert=NSAlert()
        alert.messageText="授权 MiniGate Solo"
        alert.informativeText=restore ? "请输入当前 Mac 管理员登录密码以恢复上一配置。" :
            "请用当前 Mac 管理员的登录密码授权本机检查。密码仅用于这次本机验证，不会发到服务器。\n\n接下来先核对主机指纹，再由你确认服务器变更。"
        let input=NSSecureTextField(frame:NSRect(x:0,y:0,width:340,height:28))
        input.placeholderString="Mac 登录密码"
        input.setAccessibilityLabel("当前 Mac 登录密码")
        input.isAutomaticTextCompletionEnabled=false
        alert.accessoryView=input
        alert.addButton(withTitle:"继续")
        alert.addButton(withTitle:"取消")
        alert.window.initialFirstResponder=input
        gate.confirming=true
        defer {gate.confirming=false;input.stringValue=""}
        guard alert.runModal() == .alertFirstButtonReturn,!input.stringValue.isEmpty else {return nil}
        return input.stringValue
    }

    private func approve(_ event:[String:Any])->Bool {
        guard let gate=owner,available,submitting,let kind=event["Kind"] as? String else{return false}
        let host=form["Host"]?.stringValue.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        let egress=form["Exit"]?.stringValue.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        let a=NSAlert()
        a.alertStyle = .warning
        a.addButton(withTitle:"取消")
        let existing=event["Existing"] as? Bool == true
        if kind=="fingerprint" {
            guard let key=event["Key"] as? String,key.range(of:"^SHA256:[A-Za-z0-9+/]{43}$",options:.regularExpression) != nil,
                  let alg=event["Algorithm"] as? String else{return false}
            let file:String
            switch alg {
            case "ssh-ed25519":file="ed25519"
            case "ssh-rsa":file="rsa"
            case "ecdsa-sha2-nistp256","ecdsa-sha2-nistp384","ecdsa-sha2-nistp521": file="ecdsa"
            default:return false
            }
            a.messageText="核对 \(host) 的 SSH 主机指纹"
            a.informativeText="还没有发送 SSH 密码。请在雨云控制台登录该服务器，运行下方命令，逐字核对指纹。确认后只读检查服务器及 SSH 转发。两分钟内未确认将取消。"
            let view=NSView(frame:NSRect(x:0,y:0,width:484,height:92))
            let lines=["服务器返回 · "+alg,key,"在云控制台中执行","ssh-keygen -lf /etc/ssh/ssh_host_\(file)_key.pub -E sha256"]
            for (i,line) in lines.enumerated(){
                let item=NSTextField(labelWithString:line)
                item.isSelectable=true
                item.font=i%2==0 ? NSFont.systemFont(ofSize:12,weight:.semibold):NSFont.monospacedSystemFont(ofSize:12.5,weight:.regular)
                item.textColor=i%2==0 ? .secondaryLabelColor:.labelColor
                item.frame=NSRect(x:0,y:CGFloat(70-23*i),width:484,height:21)
                view.addSubview(item)
            }
            a.accessoryView=view
            a.addButton(withTitle:"指纹一致，开始预检")
        } else if kind=="plan" {
            let ip="SSH 管理 \(host)  →  出口 \(egress)  ·  KR"
            let local=paired().isEmpty ? "保存本机配置" : "替换本机配置并保留上一组"
            let tail="\n\n确认后\(local)，关闭本机直连并自动检查 11 项。失败时本机保持阻断，请在面板主动恢复直连。"
            if existing {
                a.messageText="复用已核验的服务器配置？"
                a.informativeText=ip+"\n\n选源和双层规则符合要求。本次不会改写服务器。"+tail
                a.addButton(withTitle:"复用并连接")
            } else {
                guard let nic=event["NIC"] as? String,nic.range(of:"^[A-Za-z][A-Za-z0-9_.-]{0,14}$",options:.regularExpression) != nil else{return false}
                let old=event["Stale"] as? Bool == true ? "\n• 清理上次重启后未生效的临时配置。" : ""
                let packages=event["Package"] as? Bool == true ? "\n• 从系统软件源安装 nftables 和必要依赖。回退不会卸载软件包。" : ""
                a.messageText="配置这台专用服务器并连接？"
                a.informativeText=ip+"\n\n网卡 \(nic) 已有两个地址。只在你有权管理的专用服务器上执行。请确认可以通过云控制台救援。SSH 登录资料保存在本机系统钥匙串。"
                  + old + packages + "\n• 备份默认路由，设置首选源地址。\n• 安装两项开机服务和两层出站规则，保留入口 SSH 回包。其他服务和 IPv6 可能中断。\n• 变更前启动 180 秒回退计时器。11 项通过才确认规则。"+tail
                a.addButton(withTitle:"授权配置并连接")
            }
        } else {return false}
        gate.confirming=true
        defer {gate.confirming=false}
        guard a.runModal() == .alertSecondButtonReturn,available else{return false}
        message(kind=="fingerprint" ? "正在核对网卡、路由、服务与规则，尚未修改服务器…" : "正在保存配置并启动受控网络，请在主窗口查看进度…")
        return true
    }

    // Only newline-delimited events from the installed bridge may open a
    // confirmation. Neither password travels through a command argument.
    private func converse(_ process:Process,_ input:Pipe,_ output:Pipe) {
        let writer=input.fileHandleForWriting
        let reader=output.fileHandleForReading
        defer {try? writer.close();try? reader.close()}
        var pending=["fingerprint","plan"],detail="未确认完成，请检查主窗口状态。"
        var started=false
        loop:while true {
            var line=Data()
            while line.count<4096 {
                var byte:UInt8=0
                let received=Darwin.read(reader.fileDescriptor,&byte,1)
                if received<0 && errno==EINTR {continue}
                if received != 1 {break loop}
                if byte==10 {break}
                line.append(byte)
            }
            guard line.count<4096,let obj=try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                  let kind=obj["Kind"] as? String else{break}
            if kind=="error" {
                detail=String((obj["Message"] as? String ?? detail).prefix(250));break
            }
            if kind=="started" && pending.isEmpty {
                started=true;detail="已启动受控网络，正在核验。";break
            }
            guard pending.first==kind else{break}
            pending.removeFirst()
            let accepted=DispatchQueue.main.sync{self.approve(obj)}
            let response=accepted ? kind+"-accepted\n":"cancel\n"
            do {try writer.write(contentsOf:Data(response.utf8))}
            catch {detail="确认已超时，请重新预检。";break}
            if !accepted {detail="已取消，未修改服务器或切换网络。";break}
        }
        try? writer.close()
        process.waitUntilExit()
        let success=started && process.terminationReason == .exit && process.terminationStatus==0
        let finalMessage=detail
        DispatchQueue.main.async {
            self.finish(success,finalMessage)
            if success {
                self.owner?.lastLocationTime=Date.distantPast
                self.window?.close()
                self.owner?.inspect()
            }
        }
    }

    @objc private func openDateTime() {
        if let url=URL(string:"x-apple.systempreferences:com.apple.Date-Time-Settings.extension"),
           NSWorkspace.shared.open(url) {return}
        NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))
    }

    private func clearPasswords() {
        window?.makeFirstResponder(nil)
        for key in ["Password","AdminPassword"] {form[key]?.stringValue=""}
    }
    private func message(_ value:String, _ error:Bool=false) {
        note?.textColor=error ? redClay:sea
        note?.stringValue=value
        note?.toolTip=value
    }
    @objc private func close(){window?.performClose(nil)}
    func windowShouldClose(_ sender:NSWindow)->Bool { !submitting }
    func windowWillClose(_ notification:Notification) {
        clearPasswords()
        form.removeAll();facts.removeAll()
        window=nil
    }

    @objc private func store(){commit(previous:false)}
    @objc private func restore(){commit(previous:true)}
    private func commit(previous:Bool) {
        guard let gate=owner,editing,!preview,!submitting,!gate.busy,!gate.confirming,available else{return}
        window?.makeFirstResponder(nil)
        let existing=paired()
        if existing.isEmpty && !officialOK() {
            message("请先安装签名完整的官方 Claude 并检查本机工作目录。定位隐私可独立使用。",true)
            return
        }
        if previous && existing["HasPrevious"] as? Bool != true {return}
        func field(_ key:String)->String {
            let value=form[key]?.stringValue ?? ""
            return ["Password","AdminPassword"].contains(key) ? value:value.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        func fail(_ key:String,_ reason:String) {
            message(reason,true)
            window?.makeFirstResponder(form[key])
        }
        let wizard=automatic && !previous
        var payload=[String:String]()
        if previous {
            payload["Action"]="previous"
        } else {
            let host=field("Host"), exit=field("Exit"), country=field("Country").uppercased()
            let zone=field("Zone"), key=field("ServerKey"), user=field("ServerUser")
            guard IPv4Text(host) else{return fail("Host","请输入正确的入口 IPv4 地址。")}
            guard IPv4Text(exit),exit != host else{return fail("Exit","请输入与入口不同的出口 IPv4 地址。")}
            if !wizard {
                guard country.range(of:"^[A-Z]{2}$",options:.regularExpression) != nil,
                  !["CN","XX","ZZ"].contains(country) else{return fail("Country","请填写允许的两位出口国家或地区代码。")}
                guard TimeZone.knownTimeZoneIdentifiers.contains(zone) else{return fail("Zone","请填写系统支持的完整 IANA 时区名称，注意大小写。")}
                guard key.range(of:"^SHA256:[A-Za-z0-9+/]{43}$",options:.regularExpression) != nil else{return fail("ServerKey","请核对 SSH 主机指纹，需包含 SHA256: 前缀和 43 位摘要。")}
            }
            guard user.range(of:"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}$",options:.regularExpression) != nil else{return fail("ServerUser","请核对 SSH 用户名。")}
            guard !field("Password").isEmpty else{return fail("Password","请输入服务器的 SSH 密码。")}
            payload=["Host":host,"Exit":exit,"ServerUser":user]
            if !wizard {payload["Country"]=country;payload["Zone"]=zone;payload["ServerKey"]=key}
        }
        var local=field("AdminPassword")
        if automatic {
            guard let supplied=adminPrompt(gate,restore:previous),available,editing,!gate.busy else{clearPasswords();return}
            local=supplied
        }
        guard !local.isEmpty else{return fail("AdminPassword","请输入本机管理员登录密码。")}
        if previous || (!wizard && !existing.isEmpty) {
            let prompt=NSAlert()
            prompt.messageText=previous ? "切回上一份网络配置？":"替换当前网络配置？"
            prompt.informativeText="只更改下次连接使用的配置，当前网络仍为本地直连。"
            prompt.addButton(withTitle:"取消");prompt.addButton(withTitle:previous ? "切回":"替换")
            gate.confirming=true
            let confirmed=prompt.runModal() == .alertSecondButtonReturn
            gate.confirming=false
            guard confirmed,available,!gate.busy,editing else{clearPasswords();return}
        }
        if !previous {payload["Password"]=field("Password")}
        payload["AdminPassword"]=local;local=""
        clearPasswords()
        guard var data=try? JSONSerialization.data(withJSONObject:payload) else {message("无法读取配置。",true);return}
        payload.removeAll()
        defer {data.resetBytes(in:0..<data.count)}
        guard data.count<=8192 else{message("内容过长，请核对密码和网络参数。",true);return}
        let p=Process(),pipe=Pipe(),output=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        p.arguments=["-I",backend,wizard ? "--seoul":"--panel"]
        p.environment=["PATH":"/usr/bin:/usr/sbin:/bin:/sbin","LC_ALL":"C"]
        p.standardInput=pipe;p.standardOutput=output;p.standardError=output
        submitting=true;gate.busy=true;method?.isEnabled=false
        for item in form.values {item.isEnabled=false}
        save?.isEnabled=false;self.previous?.isEnabled=false;done?.isEnabled=false
        message("正在验证本机授权和网络参数…");gate.tick()
        do {
            try p.run()
            let writer=pipe.fileHandleForWriting
            _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
            if wizard {data.append(10)}
            try writer.write(contentsOf:data)
            if wizard {
                message("正在核对 Mac 授权与 SSH 主机身份…")
                DispatchQueue.global(qos:.userInitiated).async {self.converse(p,pipe,output)}
                return
            }
            try writer.close()
        } catch {
            try? pipe.fileHandleForWriting.close()
            if !p.isRunning {finish(false,"无法运行配置服务，请核对安装。");return}
        }
        DispatchQueue.global(qos:.userInitiated).async {
            let raw=output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text=String(decoding:raw.prefix(512),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            let ok=p.terminationReason == .exit && p.terminationStatus==0
            DispatchQueue.main.async {self.finish(ok,text)}
        }
    }

    private func finish(_ success:Bool,_ detail:String) {
        submitting=false;owner?.busy=false
        if success {build(edit:available,config:paired())}
        method?.isEnabled=true
        for item in form.values {item.isEnabled=true}
        done?.isEnabled=true
        owner?.tick()
        message(detail.isEmpty ? (success ? "已保存在本机，返回主窗口连接后核验。":"配置未确认，请检查本机服务。") : detail,!success)
    }

    /// No live profile or command is available in capture mode.
    func capture()->Bool {
        guard preview, let v=window?.contentView,form.values.allSatisfy({$0.stringValue.isEmpty}) else{return false}
        v.layoutSubtreeIfNeeded()
        guard let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds) else{return false}
        v.cacheDisplay(in:v.bounds,to:rep)
        guard let data=rep.representation(using:.png,properties:[:]) else{return false}
        do {
            try data.write(to:URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("network-setup.png"),options:.atomic)
            return true
        } catch {return false}
    }
}
