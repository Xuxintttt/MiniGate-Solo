import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

private let fileStore = AccessStore(base:native)
private let knownPrograms = [
    AllowedProgram(id:RuleBook.chatID,title:"ChatGPT",bundle:"/Applications/ChatGPT.app",team:"2DC432GLL2"),
    AllowedProgram(id:RuleBook.claudeID,title:"Claude",bundle:official.path,team:"Q6L2SF6YDW")
]

extension AllowedProgram {
    var appURL:URL { URL(fileURLWithPath:bundle) }
    func binary() throws ->URL {
        guard RuleBook.checkID(id), let b=Bundle(url:appURL), b.bundleIdentifier == id, let bin=b.executableURL,
              appURL.resolvingSymlinksInPath().path==bundle, bin.resolvingSymlinksInPath().path==bin.path,
              bin.deletingLastPathComponent().path==bundle+"/Contents/MacOS",
              fm.isExecutableFile(atPath:bin.path) else {throw GuardNote("应用已移动或不可用，请重新核对安装位置。")}
        return bin
    }
    func verifiedBinary() throws -> URL {
        let url=try binary()
        let req="anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard runLocal("/usr/bin/codesign",["--verify","--deep","--strict","-R="+req,bundle]).0 else {throw GuardNote("应用签名或开发者身份已变化，已阻止启动。")}
        if id==RuleBook.claudeID && (!officialOK() || !ownedFile(solo+"/guest.py")) {throw GuardNote("Claude 专用工作区未通过原有校验。")}
        return url
    }
}


// Apply a single non-inheriting ACL to each selected directory, not to its
// contents. The caller is the user's panel. It has no superuser privileges.
extension AllowedProgram {
    var marker:Int32? { id==RuleBook.chatID ? 0:(id==RuleBook.claudeID ? 1:nil) }
    static func apply(_ app:Int32, _ path:String, _ value:Int32) throws {
        let actual=mg_acl(path,app,value)
        guard actual == (value == -1 ? 0 : 1) else {
            throw GuardNote("目录权限未能确认（\(actual)）。请选本机 APFS 上自己拥有的真实文件夹，并检查系统授权。")
        }
    }
    func synchronize(_ book:RuleBook) throws {
        guard let app=marker else{return}
        try fileStore.prepare()
        for folder in [fileStore.vault.path,fileStore.storage.path] {
            try Self.apply(app,folder,1);try Self.apply(app,folder,0)
        }
        for rule in book.rules[id] ?? [] {
            guard rule.mode == .hidden, try fileStore.checkedFolder(URL(fileURLWithPath:rule.path))==rule.path else {throw GuardNote("仅支持禁止访问本机文件夹。")}
            try Self.apply(app,rule.path,1)
            try Self.apply(app,rule.path,0)
        }
    }
    func isMarked(_ app:NSRunningApplication)->Bool {
        guard let tag=marker, app.bundleIdentifier==id,app.bundleURL?.resolvingSymlinksInPath().path==bundle,app.processIdentifier>0 else{return false}
        let pid=app.processIdentifier
        return mg_member(pid,tag)==1 && mg_member(pid,1-tag)==0 && mg_own_responsibility(pid)==1
    }
}

// Entry is accepted only if the native OS credential already carries the
// designated label. Neither app, nor this launcher, ever runs as administrator.
func startLabelledApplication(_ index:Int32)->Int32 {
    guard getuid()>=501, geteuid()==getuid(), mg_member(getpid(),index)==1,
          mg_member(getpid(),1-index)==0, verified(trustedStatus()),!ownedFile(solo+"/stop"),
          runLocal(locationTool,["-getcurrentlocation"]).1=="MiniGateSolo" else{return 41}
    let item=knownPrograms[Int(index)]
    guard NSRunningApplication.runningApplications(withBundleIdentifier:item.id).isEmpty else{return 42}
    // Verify both halves of the access policy with real file operations under
    // this exact identity. Listing the folders is unnecessary.
    guard access(native.appendingPathComponent("Work").path,R_OK|X_OK)==0 else{return 43}
    for folder in [fileStore.vault,fileStore.storage] {
        let fd=Darwin.open(folder.path,O_RDONLY|O_NOFOLLOW|O_DIRECTORY)
        if fd>=0{Darwin.close(fd);return 44}
        guard errno==EACCES || errno==EPERM else{return 45}
    }
    do {
        let binary=try item.verifiedBinary()
        let cfg=paired()
        guard let zone=cfg["Zone"] as? String,
              verified(trustedStatus()),!ownedFile(solo+"/stop") else{return 46}
        var args=[binary.path]
        var env=["HOME":fm.homeDirectoryForCurrentUser.path,"USER":NSUserName(),"LOGNAME":NSUserName(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","TZ":zone,"TMPDIR":NSTemporaryDirectory()]
        if index==1 {
            args += ["--user-data-dir="+native.appendingPathComponent("Profile").path,"--disable-quic","--force-webrtc-ip-handling-policy=disable_non_proxied_udp"]
            env["TMPDIR"]=native.appendingPathComponent("tmp").path+"/"
            env["CLAUDE_CONFIG_DIR"]=native.appendingPathComponent("Config").path
        }
        let pairs=env.map { $0.key+"="+$0.value }.sorted()
        guard !(args+pairs).contains(where:{$0.utf8.contains(0)}) else{return 50}
        let argv=args.map{strdup($0)}+[nil], envp=pairs.map{strdup($0)}+[nil]
        defer {argv.forEach{free($0)};envp.forEach{free($0)}}
        guard argv.dropLast().allSatisfy({$0 != nil}),envp.dropLast().allSatisfy({$0 != nil}) else{return 50}
        let pid=mg_launch_app(index,native.appendingPathComponent("Work").path,argv,envp)
        guard pid>1 else{return 51}
        for _ in 0..<48 {
            if waitpid(pid,nil,WNOHANG)==pid{return 47}
            if let app=NSRunningApplication(processIdentifier:pid),item.isMarked(app) {return 0}
            usleep(125000)
        }
        return 48
    } catch {return 49}
}

final class FileControl: ObservableObject {
    weak var gate:Gate?
    @Published var selection=RuleBook.chatID
    @Published var book=RuleBook()
    @Published var note=""
    @Published var failed=false
    @Published var busy=false
    @Published var runState="正在检查"
    @Published var hasProcess=false
    @Published var protectedStart=false
    @Published var available=false
    @Published var helper="检查中"
    @Published var power="检查中"
    @Published var loadOK=false
    @Published var currentSession=false
    private var window:NSWindow?
    private var running=[String:Process]()
    private var launchedRules=[String:[AccessRule]]()
    private var workingOn=""
    var all:[AllowedProgram]{knownPrograms+book.custom}
    var target:AllowedProgram { all.first(where:{$0.id==selection}) ?? knownPrograms[0] }
    var entries:[AccessRule] { book.rules[selection] ?? [] }
    var existing:NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier:selection).first }
    init(_ gate:Gate){self.gate=gate;reload()}
    func message(_ s:String,_ bad:Bool=false){note=s;failed=bad}
    func reload(){
        do{book=try fileStore.load()
            for p in knownPrograms {
                guard let mark=p.marker else {continue}
                try AllowedProgram.apply(mark,fileStore.storage.path,1)
                try AllowedProgram.apply(mark,fileStore.vault.path,1)
            }
            loadOK=true;if !all.contains(where:{$0.id==selection}){selection=RuleBook.chatID}}
        catch{message(error.localizedDescription,true);loadOK=false}
    }
    func modify(_ updated:RuleBook) {
        do {
            guard loadOK,try fileStore.load()==book else {reload();throw GuardNote("规则已从其他窗口更改，请重新操作。")}
            if let mark=target.marker {
                let before=entries, after=updated.rules[selection] ?? []
                let removed=before.filter{!after.contains($0)}
                let added=after.filter{!before.contains($0)}
                var undo=[(String,Int32)]()
                do {
                    for entry in added {
                        guard entry.mode == .hidden,try fileStore.checkedFolder(URL(fileURLWithPath:entry.path)) == entry.path else {throw GuardNote("仅支持本机真实目录。")}
                        let prior=mg_acl(entry.path,mark,0)
                        guard prior>=0 else{throw GuardNote("目录不允许修改权限。请选择你拥有的本机 APFS 文件夹。")}
                        try AllowedProgram.apply(mark,entry.path,1)
                        if prior==0{undo.append((entry.path,-1))}
                        try AllowedProgram.apply(mark,entry.path,0)
                    }
                    for entry in removed {
                        let url=URL(fileURLWithPath:entry.path)
                        guard try fileStore.checkedFolder(url)==entry.path else{throw GuardNote("请先恢复目录原位置，避免旧权限残留。")}
                        let prior=mg_acl(entry.path,mark,0)
                        if prior != 0 {try AllowedProgram.apply(mark,entry.path,-1);undo.append((entry.path,1))}
                    }
                    try fileStore.save(updated)
                }catch{
                    for (path,op) in undo.reversed() {if mg_acl(path,mark,op)<0 {message("权限回退未完成。请保留目录原位置后重试。",true);return}}
                    throw error
                }
            }else{try fileStore.save(updated)}
            book=updated
            message(target.marker != nil ? "已保存。受管进程新打开文件时生效，已经打开的内容无法收回。":hasProcess ? "规则已保存。完整退出该应用后，再从这里启动生效。":"已保存在本机，下次受管启动生效。")
            update()
        }catch{message(error.localizedDescription,true)}
    }
    func choose(_ value:String) {
        guard !busy else{return}
        selection=value;message("");reload();update()
    }
    func addApplication(){
        let dialog=NSOpenPanel()
        dialog.title="选择“应用程序”中有开发者签名的应用"
        dialog.directoryURL=URL(fileURLWithPath:"/Applications")
        dialog.allowedContentTypes=[.applicationBundle]
        dialog.canChooseDirectories=false
        dialog.canChooseFiles=true
        guard dialog.runModal() == .OK, let u=dialog.url else{return}
        guard u.path.hasPrefix("/Applications/"),u.pathExtension=="app",u.resolvingSymlinksInPath().path==u.path,
              let b=Bundle(url:u),let id=b.bundleIdentifier,RuleBook.checkID(id),
              !id.hasPrefix("com.apple."),!id.hasPrefix("local.minigate."),!all.contains(where:{$0.id==id}) else {message("请选择其他已安装的第三方应用。",true);return}
        let summary=runLocal("/usr/bin/codesign",["-dv","--verbose=3",u.path]).1
        guard let line=summary.split(separator:"\n").first(where:{$0.hasPrefix("TeamIdentifier=")}) else {message("未取得开发者签名。",true);return}
        let item=AllowedProgram(id:id,title:u.deletingPathExtension().lastPathComponent,bundle:u.path,team:String(line.dropFirst("TeamIdentifier=".count)))
        var next=book;next.custom.append(item)
        do{try next.validate();_=try item.verifiedBinary()}catch{message("无法核对开发者签名，或已达到 12 个附加应用的上限。",true);return}
        modify(next)
        if all.contains(item){choose(id)}
    }
    func forget(){
        guard book.custom.contains(target), !hasProcess else{return}
        var next=book;next.custom.removeAll(where:{$0.id==selection});next.rules.removeValue(forKey:selection)
        modify(next)
        if !all.contains(where:{$0.id==selection}) {choose(RuleBook.chatID)}
    }
    func addFolder(_ mode:AccessMode){
        let dialog=NSOpenPanel()
        dialog.title="为 "+target.title+" 添加"+mode.title+"目录"
        dialog.canChooseFiles=false;dialog.canChooseDirectories=true;dialog.canCreateDirectories=true
        dialog.allowsMultipleSelection=true;dialog.resolvesAliases=false
        dialog.prompt=mode.title
        guard dialog.runModal() == .OK else{return}
        do {
            var list=entries
            for u in dialog.urls {
                let path=try fileStore.checkedFolder(u)
                list.removeAll(where:{$0.path==path});list.append(.init(path:path,mode:mode))
            }
            var next=book;next.rules[selection]=list
            if target.marker==nil {let plan=try fileStore.plan(selection,next);try plan.verify(fileStore)}
            modify(next)
        } catch{message(error.localizedDescription,true)}
    }
    func remove(_ id:String){
        var next=book
        next.rules[selection]=entries.filter{$0.path != id}
        modify(next)
    }
    func update(){
        let id=selection
        let e=existing, p=running[id]
        let marked=e.map{target.isMarked($0)} ?? false
        let managed = marked || (p?.isRunning == true && e?.processIdentifier==p?.processIdentifier)
        let some = p?.isRunning == true || e != nil
        let current=marked || (managed && (launchedRules[id] ?? []) == entries)
        let state = busy && workingOn==id ? "启动检查中" :
          (managed ? (current ? "本次由 Solo 受管启动":"新规则待重启生效") :
          (e != nil ? "已运行 · 本面板未验证":"\(some ? "正在启动" : "尚未运行")"))
        if runState != state {runState=state}
        if hasProcess != some {hasProcess=some}
        if protectedStart != managed {protectedStart=managed}
        if currentSession != current {currentSession=current}
        let ready=gate?.currentLocation=="MiniGateSolo" && gate?.busy==false && verified(trustedStatus())
        if available != ready {available=ready}
    }
    func refresh(){
        reload();update()
        DispatchQueue.global(qos:.utility).async {
            let ok=PanelLink.send(.status) == .accepted
            let pm=runLocal("/usr/bin/pmset",["-g"]).1
            let awake=pm.range(of:#"(?m)^\s*sleep\s+0\b"#,options:.regularExpression) != nil
            DispatchQueue.main.async{
                self.helper=ok ? "已验证":"待授权"
                self.power=awake ? "已关闭":"查看系统设置"
            }
        }
    }
    func show() {
        if window == nil {
            let host=NSHostingController(rootView:FileControlView(model:self))
            let w=NSWindow(contentViewController:host)
            w.title="MiniGate Solo   ·   文件保护"
            w.isReleasedWhenClosed=false
            w.styleMask=[.titled,.resizable,.closable,.miniaturizable]
            w.appearance=NSAppearance(named:.aqua)
            w.setContentSize(NSSize(width:804,height:585))
            w.contentMinSize=NSSize(width:740,height:514)
            w.center();window=w
        }
        refresh()
        window?.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    func permissionPage(){
        guard let u=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
              NSWorkspace.shared.open(u) else {message("请打开系统设置 → 隐私与安全性 → 文件与文件夹。",true);return}
    }
    func protectKeys(){
        do {
            var list=entries
            var added=0
            for folder in [".ssh",".aws",".gnupg",".kube"] {
                let url=fm.homeDirectoryForCurrentUser.appendingPathComponent(folder,isDirectory:true)
                var s=stat()
                if lstat(url.path,&s) != 0 && errno == ENOENT {continue}
                let path=try fileStore.checkedFolder(url)
                if !list.contains(where:{$0.path==path}) {list.append(.init(path:path,mode:.hidden));added+=1}
            }
            guard added>0 else {message("这些密钥目录尚不存在，或已经有规则。");return}
            var next=book;next.rules[selection]=list
            if target.marker==nil {let plan=try fileStore.plan(selection,next);try plan.verify(fileStore)}
            modify(next)
        } catch {message(error.localizedDescription,true)}
    }
    func openVault(){
        do{try fileStore.prepare();NSWorkspace.shared.open(fileStore.vault)}catch{message(error.localizedDescription,true)}
    }
    func openOrFocus(_ id:String) {
        guard let gate, !gate.busy, !busy else{return}
        choose(id)
        if let e=existing {
            if protectedStart && currentSession {e.activate(options:[.activateAllWindows]);return}
            show();message("请先保存工作并完全退出 "+target.title+"，再用受管启动。现有进程不会被强制关闭。",true)
            return
        }
        guard loadOK,available,!hasProcess else{show();if loadOK{message("等待网络核验通过，或等待已有进程结束。",true)};return}
        let app=target
        let snapshot=book
        if target.marker != nil {
            do {
                try target.synchronize(snapshot)
                guard try fileStore.load()==snapshot else{throw GuardNote("配置已更新，请重试。")}
            } catch{message(error.localizedDescription,true);show();return}
            busy=true;gate.busy=true;workingOn=id;gate.tick()
            message("正在核对目录权限和官方应用身份…")
            DispatchQueue.global(qos:.userInitiated).async { [self] in
                let result=PanelLink.send(id==RuleBook.chatID ? .chat:.claude)
                DispatchQueue.main.async {
                    self.busy=false;gate.busy=false;self.workingOn="";gate.tick();self.update()
                    if result == .accepted && self.protectedStart {
                        self.message("已核对受管身份。新打开的文件应用当前目录规则。")
                        self.existing?.activate(options:[.activateAllWindows])
                    } else {
                        self.show();self.message("未能核实启动结果，请检查目录权限、安装版本和网络。没有尝试普通启动。",true)
                    }
                }
            }
            return
        }
        busy=true;gate.busy=true;workingOn=id;gate.tick()
        message("正在核对开发者签名、目录和运行规则…")
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            do {
                let exe=try app.verifiedBinary()
                let plan=try fileStore.plan(id,snapshot)
                try plan.verify(fileStore)
                let settings=paired()
                guard runLocal(locationTool,["-getcurrentlocation"]).1 == "MiniGateSolo", verified(trustedStatus()),
                      let zone=settings["Zone"] as? String else{throw GuardNote("网络状态已变化，取消启动。")}
                guard app.marker==nil else {throw GuardNote("必须从受管服务启动。")}
                let p=plan.process(exe.path,[])
                let env=["HOME":fm.homeDirectoryForCurrentUser.path,"USER":NSUserName(),"LOGNAME":NSUserName(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","TZ":zone,"TMPDIR":NSTemporaryDirectory()]
                p.environment=env;p.currentDirectoryURL=native.appendingPathComponent("Work")
                DispatchQueue.main.async {
                    defer {self.busy=false;gate.busy=false;self.workingOn="";gate.tick();self.update()}
                    do {
                        guard self.existing==nil,verified(trustedStatus()),!ownedFile(solo+"/stop"),try fileStore.load()==snapshot else {throw GuardNote("运行状态已变化，未重复启动。")}
                        p.terminationHandler={ [weak self = self] ended in
                            DispatchQueue.main.async {
                                guard let self,self.running[id]===ended else{return}
                                self.running.removeValue(forKey:id);self.launchedRules.removeValue(forKey:id)
                                if id==self.selection {
                                    if ended.terminationStatus != 0 && self.gate?.releasing==false {
                                        self.message(app.title+" 退出或与当前规则不兼容。没有自动切换到普通启动。",true)
                                    } else {self.message("本次受管进程已结束。")}
                                    self.update()
                                }
                            }
                        }
                        try p.run()
                        self.running[id]=p;self.launchedRules[id]=snapshot.rules[id] ?? []
                        self.message("已通过本机规则检查。主进程或启动方式改变后需重新核对。")
                    }catch{self.show();self.message(error.localizedDescription,true)}
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy=false;gate.busy=false;self.workingOn="";gate.tick();self.show();self.message(error.localizedDescription,true)
                }
            }
        }
    }
    #if PANEL_TESTS
    func capture(_ path:String) {
        guard let view=window?.contentView else {exit(41)}
        view.layoutSubtreeIfNeeded()
        guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{exit(42)}
        view.cacheDisplay(in:view.bounds,to:rep)
        try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path))
    }
    #endif
}

private struct FileControlView: View {
    @ObservedObject var model: FileControl
    let blue=Color(red:0.18,green:0.28,blue:0.55)
    let dark=Color(red:0.13,green:0.15,blue:0.28)
    let green=Color(red:0.04,green:0.42,blue:0.32)
    let orange=Color(red:0.63,green:0.29,blue:0.04)
    let tick=Timer.publish(every:1.5,on:.main,in:.common).autoconnect()
    private func metric(_ name:String,_ status:String, _ icon:String)->some View {
        HStack(spacing:6){Image(systemName:icon);Text(name).foregroundStyle(Color(red:0.33,green:0.36,blue:0.45));Text(status).fontWeight(.medium)}.font(.system(size:12))
    }
    private var apps:some View {
        VStack(alignment:.leading,spacing:8){
            Text("受管应用").font(.headline).padding(.horizontal,8).padding(.top,16)
            ScrollView {
                VStack(spacing:5){
                    ForEach(model.all){ item in
                        Button{model.choose(item.id)}label:{
                            HStack(spacing:9){
                                Image(nsImage:NSWorkspace.shared.icon(forFile:item.bundle)).resizable().frame(width:30,height:30)
                                Text(item.title).fontWeight(.medium).lineLimit(1)
                                Spacer()
                                if model.selection==item.id {Image(systemName:"checkmark.circle.fill").foregroundStyle(blue)}
                            }.padding(8).background(model.selection==item.id ? Color(red:0.86,green:0.90,blue:0.99) : .clear,in: RoundedRectangle(cornerRadius:9))
                        }.buttonStyle(.plain).help(item.title)
                    }
                }
            }
            Button{model.addApplication()}label:{Label("添加应用…",systemImage:"plus")}.disabled(!model.loadOK)
            if model.book.custom.contains(model.target) {
                Button("移出列表"){model.forget()}.disabled(model.hasProcess).help("只移除本面板中的配置，保留原应用")
            }
            Divider().padding(.vertical,5)
            Button{model.permissionPage()}label:{Label("文件与文件夹…",systemImage:"gearshape")}
            Button{NSWorkspace.shared.activateFileViewerSelecting([model.target.appURL])}label:{Label("在访达中显示",systemImage:"folder")}
            Text("系统授权由 macOS 确认。这里的规则只能进一步收紧访问。")
                .font(.system(size:12)).foregroundStyle(Color(red:0.33,green:0.36,blue:0.45)).fixedSize(horizontal:false,vertical:true).padding(.bottom,15)
        }.padding(.horizontal,14).frame(width:190).background(Color(red:0.94,green:0.95,blue:0.98))
        .disabled(model.busy)
    }
    private var rows:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:10){
                    Image(systemName:"lock.shield.fill").foregroundStyle(blue).frame(width:25)
                    VStack(alignment:.leading,spacing:3){
                        Text("Solo 保护目录").fontWeight(.semibold)
                        Text("始终禁止受管应用直接读写，普通访达可打开。").font(.caption).foregroundStyle(Color(red:0.33,green:0.36,blue:0.45))
                    }
                    Spacer()
                    Button("打开目录"){model.openVault()}.disabled(!model.loadOK)
                }.padding(12)
                ForEach(model.entries){rule in
                    Divider()
                    HStack(spacing:10){
                        Image(systemName:rule.mode == .hidden ? "hand.raised.fill":"eye.fill").foregroundStyle(rule.mode == .hidden ? orange:blue).frame(width:25)
                        VStack(alignment:.leading,spacing:3) {
                            Text(URL(fileURLWithPath:rule.path).lastPathComponent).fontWeight(.medium).lineLimit(1)
                            Text((rule.path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(Color(red:0.33,green:0.36,blue:0.45)).lineLimit(1).truncationMode(.middle)
                        }.help(rule.path)
                        Spacer()
                        Text(rule.mode.title).font(.caption).foregroundStyle(rule.mode == .hidden ? orange:blue)
                        Button{model.remove(rule.id)} label:{Image(systemName:"minus.circle")}.help("移除这条规则，不会删除文件").buttonStyle(.plain)
                    }.padding(12)
                }
                if model.entries.isEmpty {
                    Divider()
                    VStack(alignment:.leading,spacing:10){
                        Text("还没有为这个应用添加其他目录。未列出的文件沿用系统及应用授权。")
                        Text("如果不需要应用直接读取本机密钥，可以保护现有的 .ssh、.aws、.gnupg 和 .kube 文件夹。可能影响 Git 或云端工具。")
                        Button("保护已有的密钥目录"){model.protectKeys()}
                    }.font(.system(size:12)).foregroundStyle(Color(red:0.33,green:0.36,blue:0.45)).fixedSize(horizontal:false,vertical:true).padding(14)
                }
            }
        }.background(.white,in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).stroke(Color.black.opacity(0.09)))
    }
    private var main:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text(model.target.title).font(.system(size:23,weight:.bold)).lineLimit(1)
                    Text(model.runState).font(.system(size:13,weight:.medium)).foregroundStyle(model.currentSession ? green:(model.hasProcess ? orange:blue))
                }
                Spacer()
                Button(model.currentSession ? "切换到应用":(model.hasProcess ? "等待应用退出":"受管启动")){model.openOrFocus(model.selection)}
                    .controlSize(.large).buttonStyle(.borderedProminent).tint(blue)
                    .disabled(model.busy || !model.loadOK || !model.available || (model.hasProcess && !model.currentSession))
            }
            Text("请从这里启动。已在运行的应用须先正常退出。从 Dock 重新启动、更新后自启或独立后台服务可能不受这些规则约束。")
                .font(.system(size:12)).foregroundStyle(Color(red:0.33,green:0.36,blue:0.45)).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text("目录规则").font(.headline)
                Spacer()
                Button{model.addFolder(.hidden)}label:{Label("禁止读写…",systemImage:"lock")}
                if model.target.marker == nil {Button{model.addFolder(.readOnly)}label:{Label("仅可读取…",systemImage:"eye")}}
            }.disabled(model.busy || !model.loadOK)
            rows.disabled(model.busy || !model.loadOK)
            HStack(alignment:.top,spacing:8){
                Image(systemName:model.failed ? "exclamationmark.triangle.fill":"info.circle")
                Text(model.note.isEmpty ? (model.target.marker == nil ? "其他应用使用启动时的路径限制。部分自带沙箱的应用可能不兼容。" : "只修改所选目录的访问控制项，不改内部文件。仅约束带标记的进程，不控制剪贴板、屏幕、已打开的文件或独立后台服务。") : model.note)
                    .lineLimit(3).fixedSize(horizontal:false,vertical:true)
            }.font(.system(size:12)).foregroundStyle(model.failed ? orange:blue).frame(minHeight:35,alignment:.top)
        }.padding(20).background(Color(red:0.995,green:0.99,blue:0.966))
    }
    var body:some View {
        VStack(spacing:0){
            HStack(spacing:12){
                Image(systemName:"folder.badge.gearshape").font(.title2)
                Text("文件保护").font(.system(size:18,weight:.semibold))
                Spacer()
                Text(model.available ? "网络已核验":"网络待核验").font(.caption).fontWeight(.semibold)
                Circle().fill(model.available ? Color.mint:Color.yellow).frame(width:8,height:8)
            }.foregroundStyle(.white).padding(.horizontal,20).frame(height:54)
                .background(LinearGradient(colors:[dark,blue],startPoint:.leading,endPoint:.trailing))
            HStack(spacing:0){apps;Divider();main}.frame(maxHeight:.infinity)
            Divider()
            HStack(spacing:22){
                metric("系统自动睡眠",model.power,"moon.zzz")
                metric("连接与重新核验",model.helper,"checkmark.shield")
                Spacer()
                Button("刷新状态"){model.refresh()}.disabled(model.busy)
            }.padding(.horizontal,17).frame(height:44).background(Color.white)
        }.foregroundColor(dark).frame(minWidth:740,minHeight:514)
         .onReceive(tick){_ in model.update()}
    }
}
