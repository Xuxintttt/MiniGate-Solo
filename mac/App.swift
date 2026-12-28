import AppKit
import WebKit
import Foundation

let fm=FileManager.default
let root=fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MiniCage")
let native=root.appendingPathComponent("Native")
let packages = root.appendingPathComponent("Packages")
let candidates=(try? fm.contentsOfDirectory(at:packages,includingPropertiesForKeys:nil)) ?? []
let managed=candidates.filter{$0.lastPathComponent.hasPrefix("Application-") && fm.fileExists(atPath:$0.appendingPathComponent("Claude.app").path)}.sorted{$0.lastPathComponent<$1.lastPathComponent}.last
let official=managed?.appendingPathComponent("Claude.app") ?? URL(fileURLWithPath:"/Applications/Claude.app")
let package=candidates.filter{$0.pathExtension=="zip" && $0.lastPathComponent.hasPrefix("Claude-")}.last ?? official
let settingsFile="/Library/MiniGateSolo/machine.json"
func paired()->[String:Any]{
 guard ownedFile(settingsFile),let b=try? Data(contentsOf:URL(fileURLWithPath:settingsFile)),let d=try? JSONSerialization.jsonObject(with:b) as? [String:Any],let u=d["UID"] as? Int,u==Int(getuid()),d["Version"] as? String=="2.1.0" else{return [:]}
 return d
}
func controlPresent()->Bool{ownedFile("/Library/MiniGateSolo/enabled")}
let hold=URL(fileURLWithPath:"/Library/MiniGateSolo/stop")

let statusPath="/private/var/run/minigate-solo.status"
let entries=[("egress_policy","整机出站约束"),("proxy_transport","终端检测通道"),("dns_transport","DNS 与解析约束"),("guest_settings","系统时区与时钟"),("browser_settings","浏览器时区与平台"),("filesystem_boundary","工作区与私有目录"),("management_boundary","宿主管理接口"),("fail_closed","代理故障关闭"),("udp_policy","UDP 与 WebRTC"),("ipv6_policy","IPv6 出站约束"),("exit_consistency","已保存的出口规则")]
private final class Caption:NSTextField {
 override var stringValue:String {
    get{super.stringValue}
    set{if super.stringValue != newValue {super.stringValue=newValue}}
 }
}
func label(_ s:String,_ n:CGFloat,_ weight:NSFont.Weight = .regular,_ color:NSColor = ink)->NSTextField{
 let v=Caption(labelWithString:s);v.font=NSFont.systemFont(ofSize:n,weight:weight);v.textColor=color;v.lineBreakMode = .byTruncatingTail;v.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);return v
}
func h(_ views:[NSView],_ gap:CGFloat=10)->NSStackView{
 let s=NSStackView(views:views);s.orientation = .horizontal;s.spacing=gap;s.alignment = .centerY;return s
}
func pad()->NSView{let p=NSView();p.setContentHuggingPriority(.defaultLow,for:.horizontal);return p}
func fixed(_ v:NSView,_ n:CGFloat){v.widthAnchor.constraint(equalToConstant:n).isActive=true}
func panelCounters(_ totals:[Int],width:CGFloat,font:NSFont)->String {
    let labels=["TCP","DoH","UDP 拒绝","公网 STUN 拒绝"]
    func fits(_ s:String)->Bool {
        (s as NSString).size(withAttributes:[.font:font]).width+8 <= width
    }
    let entries=zip(labels,totals).map { "\($0)  \($1)" }
    let line=entries.joined(separator:"     ")
    if fits(line) {return line}
    func short(_ n:Int)->String {
        if n>=100000000 {return String(format:"%.1f亿",Double(n)/1e8)}
        if n>=10000 {return String(format:"%.1f万",Double(n)/1e4)}
        return String(n)
    }
    func pair(_ i:Int)->String {
        let row=entries[i]+"    "+entries[i+1]
        if fits(row) {return row}
        return labels[i]+" "+short(totals[i])+"   "+labels[i+1]+" "+short(totals[i+1])
    }
    return pair(0)+"\n"+pair(2)
}
func ownedFile(_ path:String)->Bool{
 var s=stat()
 return lstat(path,&s)==0 && s.st_uid==0 && (s.st_mode & S_IFMT)==S_IFREG && (s.st_mode&0o022)==0
}
func trustedStatus()->[String:Any]{
 guard ownedFile(statusPath),let b=try? Data(contentsOf:URL(fileURLWithPath:statusPath)),let o=try? JSONSerialization.jsonObject(with:b) as? [String:Any],let t=o["time"] as? Int,abs(Int(Date().timeIntervalSince1970)-t)<7 else{return [:]}
 if o["open"] as? Bool==true {
    guard let build=o["build"] as? String, ["4.7.0","4.7.2","4.7.3","4.7.4"].contains(build) else{return [:]}
    guard let pid=(o["relayPID"] as? NSNumber)?.int32Value, pid>1, (kill(pid,0)==0 || errno==EPERM), !ownedFile(solo+"/recheck") else{return [:]}
 }
 return o
}
func lanStatus(_ config:[String:Any])->[String:Any]{
 let path="/private/var/run/minigate-solo.lan"
 guard controlPresent(),ownedFile(path),config["LanBinding"] is String,
       let data=try? Data(contentsOf:URL(fileURLWithPath:path)),data.count<=512,
       let s=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
       let time=s["time"] as? Int,abs(Int(Date().timeIntervalSince1970)-time)<7,
       let ip=s["mac"] as? String,ip==config["Mac"] as? String,
       IPv4Text(ip),let peer=s["peer"] as? String,peer.isEmpty || IPv4Text(peer) else{return [:]}
 return s
}
func IPv4Text(_ s:String)->Bool{
 let parts=s.split(separator:".",omittingEmptySubsequences:false)
 return parts.count==4 && parts.allSatisfy{ part in
    guard let octet=UInt8(part) else{return false}
    return String(octet)==String(part)
 }
}
func verified(_ d:[String:Any],pairedOK:Bool = !paired().isEmpty)->Bool{
 guard d["version"] as? String=="2.1.0",pairedOK,controlPresent(),d["open"] as? Bool==true,let until=d["until"] as? Int,until>Int(Date().timeIntervalSince1970),let a=d["checks"] as? [String:String],a.count==11,entries.allSatisfy({!(a[$0.0] ?? "").isEmpty}),!fm.fileExists(atPath:hold.path) else{return false}
 return true
}
func officialOK()->Bool{
 guard official.resolvingSymlinksInPath().path==official.path, native.resolvingSymlinksInPath().path==native.path, fm.fileExists(atPath:official.path) else{return false}
 for name in ["","Work","Profile","tmp","Config"]{
    let dir=name.isEmpty ? native : native.appendingPathComponent(name)
    var st=stat()
    guard lstat(dir.path,&st)==0 && (st.st_mode & S_IFMT)==S_IFDIR && st.st_uid==getuid() && st.st_mode&0o077==0 else{return false}
 }
 let check=Process();check.executableURL=URL(fileURLWithPath:"/usr/bin/codesign")
 check.arguments=["--verify","--deep","--strict","-R=anchor apple generic and identifier \"com.anthropic.claudefordesktop\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\"",official.path]
 check.standardOutput=FileHandle.nullDevice;check.standardError=FileHandle.nullDevice
 do {try check.run();check.waitUntilExit();return check.terminationStatus==0}catch{return false}
}

let detail=[
 "关闭普通默认网关，核对物理网卡、虚拟网卡和本机防火墙",
 "比较独立检测通道与普通应用的公网出口",
 "检查隧道内的加密解析，拒绝其他 53 和 853 端口",
 "核对本机时钟、指定时区及自动时区开关",
 "用 WebKit 实测时区、UTC 偏移和浏览器平台",
 "检查工作目录权限、网络挂载及应用签名",
 "检查局域网管理端口、回环端口和元数据访问",
 "在放行前验证网络、网页和域名解析能否被阻断",
 "要求网关拒绝 STUN，检查 WebRTC 是否暴露地址",
 "检查物理接口和虚拟接口上的 IPv6 路由",
 "核对固定出口地址、地区和服务器端的两套规则"
]
let solo="/Library/MiniGateSolo"
let brand="MiniGate Solo"
let locationTool="/usr/sbin/networksetup"
func runLocal(_ path:String,_ args:[String])->(Bool,String) {
    let p=Process(),data=Pipe()
    p.executableURL=URL(fileURLWithPath:path)
    p.arguments=args;p.standardOutput=data;p.standardError=data;p.standardInput=FileHandle.nullDevice
    do{try p.run()}catch{return (false,"无法启动本机组件")}
    let out=String(data:data.fileHandleForReading.readDataToEndOfFile(),encoding:.utf8) ?? ""
    p.waitUntilExit()
    return (p.terminationStatus==0,out.trimmingCharacters(in:.whitespacesAndNewlines))
}
final class PageClip:NSClipView {override var isFlipped:Bool{true}}
final class Gate:NSObject,NSApplicationDelegate,NSWindowDelegate,WKNavigationDelegate{
 lazy var safetyReview=SafetyReview()
 @objc func showSafety(){safetyReview.show()}
 lazy var fileControl=FileControl(self)
 @objc func fileSettings(){fileControl.show()}
 lazy var networkSetup=NetworkSetup(self)
 @objc func networkSettings(){networkSetup.show()}
 let locationPrivacy=LocationPrivacy()
 private func openRequested(_ ids:[String],rounds:Int){
    guard !ids.isEmpty else{return}
    guard rounds>0 else{fileSettings();fileControl.message("受管启动超时，请检查网络与应用状态。",true);return}
    DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
        if !self.busy && self.currentLocation=="MiniGateSolo" && verified(trustedStatus()) {
            self.fileControl.openOrFocus(ids[0])
            self.openRequested(Array(ids.dropFirst()),rounds:rounds-1)
        } else {self.openRequested(ids,rounds:rounds-1)}
    }
 }
 var win:NSWindow!,tray:NSStatusItem!,menuText:NSMenuItem!,actMenu:NSMenuItem!,retryMenu:NSMenuItem!
 let header=StoryHeadline(labelWithString:"")
 var info=label("",13,.regular,gray)
 var stats=label("",12,.medium,gray)
 var foot=label("",12,.regular,gray)
 var count=label("0 / 11",13,.semibold,gray)
 var dnsInfo=label("",12,.medium,gray)
 var health=label("",12,.medium,gray)
 var connection=label("MAC  /  SOLO",11,.bold,sea)
 var statusBadge=label("   本机控制   ",12,.semibold,sea)
 var launch:InkButton!,toggle:InkButton!,retry:InkButton!,help:InkButton!
 var checksTab:InkButton!,networkTab:InkButton!
 var rows=[(NSTextField,NSTextField,NSImageView)]()
 let passedStar=Mark.star.image(15,ink,gold),waitingStar=Mark.star.image(15,gray,sheet)
 var pages=[NSButton]()
 var browser:NSWindow?,web:WKWebView?
 private weak var rtcLine:NSTextField?
 private var rtcBase:Int?
 var client:Process?,busy=false,wasOpen=false,allowExit=false,confirming=false,releasing=false
 var currentLocation="",lastLocationTime=Date.distantPast,updating=false
 private var entrance=[(NSView,Int,Int)]()
 func arrivals()->[(NSView,DawnArrival)] {
    guard let host=win.contentView else{return []}
    return entrance.map{v,k,i in
        (v,DawnArrival(kind:k,index:i,rect:v.convert(v.bounds,to:host),bounds:host.bounds))
    }
 }
 weak var dawn:Dawn?
 private var routeIsEmerging=false
 let prince=PrincePlayer(frame:.zero)
 let statusCard=Landscape(frame:.zero),orbit=OrbitIndicator(frame:.zero)
 let network=NetworkView(frame:.zero),chartScroll=NSScrollView(),scroll=NSScrollView()
 lazy var music=MusicControl(network)
 let players=PlayerShelf()
 var panelOpen=false,motionWasActive=false,checking=false,wantsEntry=false,lastTray:Mark?
 private var resizing=false
 private var samplingActivity: NSObjectProtocol?
 #if PANEL_TESTS
 var testingPlayer:ContinuityPlayer?
 var holdsSamplingActivity:Bool {samplingActivity != nil}
 #endif
 func applicationDidFinishLaunching(_ n:Notification){
  // Estimate the icon position from the pointer before laying out the window.
  let launchPoint=NSEvent.mouseLocation
  let main=NSMenu(),top=NSMenuItem();main.addItem(top)
  let file=NSMenu();top.submenu=file
  file.addItem(withTitle:"网络总览",action:#selector(overview),keyEquivalent:"1").target=self
  file.addItem(withTitle:"连接检查",action:#selector(inspect),keyEquivalent:"2").target=self
  file.addItem(withTitle:"向孩子们打招呼",action:#selector(replayScene),keyEquivalent:"3").target=self
  file.addItem(withTitle:"开关音乐律动",action:#selector(MusicControl.toggle),keyEquivalent:"4").target=music
  file.addItem(withTitle:"局域网连接…",action:#selector(lanInfo),keyEquivalent:"5").target=self
  file.addItem(withTitle:"连接保护与浏览器检查…",action:#selector(showSafety),keyEquivalent:"0").target=self
  file.addItem(withTitle:"浏览器与出口详情…",action:#selector(browserEvidence),keyEquivalent:"6").target=self
  file.addItem(withTitle:"文件保护…",action:#selector(fileSettings),keyEquivalent:"7").target=self
  file.addItem(withTitle:"定位隐私…",action:#selector(LocationPrivacy.show),keyEquivalent:"8").target=locationPrivacy
  file.addItem(withTitle:"配置网络…",action:#selector(networkSettings),keyEquivalent:"9").target=self
  file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
  file.addItem(withTitle:"退出 MiniGate Solo…",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
  let edit=NSMenuItem();main.addItem(edit);let em=NSMenu(title:"编辑");edit.submenu=em
  em.addItem(withTitle:"拷贝",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
  em.addItem(withTitle:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
  em.addItem(withTitle:"全选",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
  let musicItem=NSMenuItem();main.addItem(musicItem);musicItem.submenu=music.menu()
  network.musicMenu=music.menu()
  NSApp.mainMenu=main
  tray=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
  let m=NSMenu();m.autoenablesItems=false;menuText=m.addItem(withTitle:"检查中",action:nil,keyEquivalent:"");menuText.isEnabled=false
  m.addItem(.separator())
  actMenu=m.addItem(withTitle:"连接境外网络",action:#selector(change),keyEquivalent:"");actMenu.target=self
  retryMenu=m.addItem(withTitle:"重新核验",action:#selector(resume),keyEquivalent:"");retryMenu.target=self
  m.addItem(withTitle:"配置网络…",action:#selector(networkSettings),keyEquivalent:"").target=self
  m.addItem(withTitle:"局域网连接…",action:#selector(lanInfo),keyEquivalent:"").target=self
  m.addItem(withTitle:"连接保护与浏览器检查…",action:#selector(showSafety),keyEquivalent:"").target=self
  m.addItem(withTitle:"浏览器与出口详情…",action:#selector(browserEvidence),keyEquivalent:"").target=self
  m.addItem(withTitle:"文件保护…",action:#selector(fileSettings),keyEquivalent:"").target=self
  m.addItem(withTitle:"定位隐私…",action:#selector(LocationPrivacy.show),keyEquivalent:"").target=locationPrivacy
  actMenu.image=Mark.globe.image(16);retryMenu.image=Mark.retry.image(16)
  for (t,a,mark) in [("网络总览",#selector(overview),Mark.waves),("连接检查",#selector(inspect),Mark.list),("使用说明",#selector(explain),Mark.help)]{
    let item=m.addItem(withTitle:t,action:a,keyEquivalent:"");item.target=self;item.image=mark.image(16)
  }
  m.addItem(withTitle:"音乐律动",action:nil,keyEquivalent:"").submenu=music.menu()
  m.addItem(.separator());m.addItem(withTitle:"退出 MiniGate Solo…",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");tray.menu=m
  let frame=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1180,height:800)
  let width=min(frame.width-24,942),height=min(frame.height-41,768)
  let compact=height<735
  win=NSWindow(contentRect:NSRect(x:0,y:0,width:width,height:height),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
  win.title=brand+"   ·   整机网络";win.delegate=self;win.isReleasedWhenClosed=false
  win.minSize=NSSize(width:810,height:555);win.appearance=NSAppearance(named:.aqua)
  win.backgroundColor=paper
  win.contentView=PaperView(frame:win.contentView!.bounds)
  let body=NSStackView();body.orientation = .vertical;body.alignment = .leading;body.spacing=compact ? 7:11
  let p=win.contentView!
  p.wantsLayer=true
  p.addSubview(body);body.translatesAutoresizingMaskIntoConstraints=false
  let margin:CGFloat = compact ? 12:17
  NSLayoutConstraint.activate([body.topAnchor.constraint(equalTo:p.topAnchor,constant:margin),body.bottomAnchor.constraint(equalTo:p.bottomAnchor,constant:-margin),body.leadingAnchor.constraint(equalTo:p.leadingAnchor,constant:22),body.trailingAnchor.constraint(equalTo:p.trailingAnchor,constant:-22)])
  func add(_ v:NSView){body.addArrangedSubview(v);v.widthAnchor.constraint(equalTo:body.widthAnchor).isActive=true}
  let logo=NSImageView()
  logo.image=NSImage(contentsOfFile:Bundle.main.path(forResource:"AppIcon",ofType:"icns") ?? "") ?? NSApp.applicationIconImage
  logo.addGestureRecognizer(NSClickGestureRecognizer(target:self,action:#selector(showDawn)))
  logo.toolTip="重看星云开场"
  logo.imageScaling = .scaleProportionallyUpOrDown;fixed(logo,38);logo.heightAnchor.constraint(equalToConstant:38).isActive=true
  let title=label(brand,19,.bold)
  help=actionButton("",self,#selector(explain),.help,32,.help);help.toolTip="切换说明与本机恢复"
  let version=label(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "4.7.4",12,.semibold,gray)
  let access=actionButton("文件保护",self,#selector(fileSettings),.lock,96)
  access.toolTip="文件权限与受管应用  ⌘7"
  let mast=h([logo,title,version,pad(),access,orbit,statusBadge,help],8)
  add(mast)
  statusCard.heightAnchor.constraint(equalToConstant:compact ? 128:148).isActive=true
  header.font=StoryWord.font(29)
  header.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
  header.stringValue="核对网络"
  header.textColor=sheet;connection.textColor=pigment(0xFFE776);info.textColor=sheet
  let setup=NSButton(title:"配置网络 ↗",target:self,action:#selector(networkSettings))
  setup.isBordered=false;setup.setButtonType(.momentaryChange)
  setup.attributedTitle=NSAttributedString(string:setup.title,attributes:[.font:NSFont.systemFont(ofSize:12,weight:.semibold),.foregroundColor:sheet,.underlineStyle:NSUnderlineStyle.single.rawValue])
  setup.setAccessibilityLabel("配置网络");setup.toolTip="直连时初始化双 IP 服务器或手动配置，连接后查看本轮核验结果  ⌘9"
  fixed(setup,70);setup.heightAnchor.constraint(equalToConstant:21).isActive=true
  let line=h([setup,connection],10)
  let head=NSStackView(views:[line,header,info]);head.orientation = .vertical;head.alignment = .leading;head.spacing=6
  toggle=actionButton("连接境外网络",self,#selector(change),.globe,168,.primary)
  toggle.fillColor=pigment(0xFFE269)
  for v:NSView in [head,toggle] {statusCard.addSubview(v);v.translatesAutoresizingMaskIntoConstraints=false}
  NSLayoutConstraint.activate([
    head.centerYAnchor.constraint(equalTo:statusCard.centerYAnchor),
    head.leadingAnchor.constraint(equalTo:statusCard.leadingAnchor,constant:25),
    head.trailingAnchor.constraint(equalTo:statusCard.trailingAnchor,constant:-437),
    line.widthAnchor.constraint(lessThanOrEqualTo:head.widthAnchor),
    info.widthAnchor.constraint(equalTo:head.widthAnchor),
    toggle.centerYAnchor.constraint(equalTo:statusCard.centerYAnchor),
    toggle.trailingAnchor.constraint(equalTo:statusCard.trailingAnchor,constant:-19)])
  statusCard.onPlay={ [weak self] in self?.replayScene() }
  add(statusCard)
  launch=actionButton("打开 Claude",self,#selector(start),.launch,112,.launch)
  retry=actionButton("重新核验",self,#selector(resume),.retry,90)
  networkTab=actionButton("网络总览",self,#selector(overview),.waves,106,.tab)
  checksTab=actionButton("连接检查",self,#selector(inspect),.list,106,.tab)
  networkTab.toolTip="网络路径与整机网卡速率  ⌘1";checksTab.toolTip="查看 11 项检查结果  ⌘2"
  networkTab.chosen=true
  stats.maximumNumberOfLines=2
  stats.cell?.usesSingleLineMode=false
  stats.alignment = .right
  let locationEntry=actionButton("定位 · 开锁",locationPrivacy,#selector(LocationPrivacy.toggleLock),.unlocked,124)
  locationPrivacy.attach(locationEntry, preview:capturing)
  let tabs=h([networkTab,checksTab,count,locationEntry,pad(),stats,retry],8)
  add(tabs)
  let viewport=NSView()
  for sc in [chartScroll,scroll] {
    sc.contentView=PageClip()
    sc.drawsBackground=true;sc.backgroundColor=sheet;sc.wantsLayer=true
    sc.layer?.cornerRadius=13;sc.layer?.borderWidth=1.2;sc.layer?.borderColor=thread.cgColor
    sc.layer?.masksToBounds=true
    sc.hasVerticalScroller=true;sc.autohidesScrollers=true;sc.hasHorizontalScroller=false
    sc.translatesAutoresizingMaskIntoConstraints=false
    viewport.addSubview(sc)
    NSLayoutConstraint.activate([sc.leadingAnchor.constraint(equalTo:viewport.leadingAnchor),sc.trailingAnchor.constraint(equalTo:viewport.trailingAnchor),sc.topAnchor.constraint(equalTo:viewport.topAnchor),sc.bottomAnchor.constraint(equalTo:viewport.bottomAnchor)])
  }
  chartScroll.documentView=network
  network.translatesAutoresizingMaskIntoConstraints=false
  let clip=chartScroll.contentView
  clip.postsBoundsChangedNotifications=true
  NotificationCenter.default.addObserver(self,selector:#selector(musicVisibility),name:NSView.boundsDidChangeNotification,object:clip)
  let heightMatch=network.heightAnchor.constraint(equalTo:clip.heightAnchor)
  heightMatch.priority = .init(240)
  NSLayoutConstraint.activate([network.leadingAnchor.constraint(equalTo:clip.leadingAnchor),network.topAnchor.constraint(equalTo:clip.topAnchor),network.widthAnchor.constraint(equalTo:clip.widthAnchor),heightMatch,network.heightAnchor.constraint(greaterThanOrEqualToConstant:300)])
  let list=NSStackView();list.orientation = .vertical;list.alignment = .leading;list.spacing=0
  for (i,entry) in entries.enumerated(){
    let num=label(String(format:"%02d",i+1),11,.medium,gray);num.font=NSFont.monospacedDigitSystemFont(ofSize:11,weight:.medium);fixed(num,21)
    let title=label(entry.1,13,.semibold);fixed(title,130)
    let badge=label("待核验",12,.semibold,gray);fixed(badge,51)
    let star=NSImageView()
    fixed(star,15);star.heightAnchor.constraint(equalToConstant:16).isActive=true
    let why=label(detail[i],12,.regular,gray)
    let gap=NSView();fixed(gap,10)
    let tail=NSView();fixed(tail,15)
    let row=h([gap,num,title,star,badge,why,pad(),tail],8)
    row.heightAnchor.constraint(equalToConstant:compact ? 26:32).isActive=true
    list.addArrangedSubview(row);row.widthAnchor.constraint(equalTo:list.widthAnchor).isActive=true
    if i<entries.count-1{
        let sep=NSView();sep.wantsLayer=true;sep.layer?.backgroundColor=pigment(0xE6DFCC).cgColor
        list.addArrangedSubview(sep)
        sep.heightAnchor.constraint(equalToConstant:1).isActive=true
        sep.widthAnchor.constraint(equalTo:list.widthAnchor).isActive=true
    }
    rows.append((badge,why,star))
  }
  scroll.documentView=list;list.translatesAutoresizingMaskIntoConstraints=false
  NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),list.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),list.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor)])
  scroll.isHidden=true
  add(viewport);viewport.heightAnchor.constraint(greaterThanOrEqualToConstant:122).isActive=true
  func note(_ v:NSTextField,_ m:Mark) -> NSStackView {
    let mark=NSImageView()
    mark.image=m.image(15,ink,violet)
    fixed(mark,16)
    return h([mark,v,pad()],7)
  }
  let healthLine=note(health,.clock),dnsLine=note(dnsInfo,.dns)
  let safety=NSButton(title:"断线与浏览器检查",target:self,action:#selector(showSafety))
  safety.bezelStyle = .inline;safety.font=NSFont.systemFont(ofSize:12,weight:.semibold)
  safety.toolTip="查看断线恢复、核对标签页和复测默认浏览器 DNS（⌘0）"
  safety.setContentCompressionResistancePriority(.required,for:.horizontal)
  dnsLine.addArrangedSubview(safety)
  add(healthLine);add(dnsLine)
  let tools=h([],6)
  let marks:[Mark]=[.globe,.meter,.dns,.secure,.radio,.download]
  let widths:[CGFloat]=[84,84,85,85,87,84]
  for (i,title) in ["出口地址","网络评分","DNS 检测","DoH 核验","WebRTC","官方下载"].enumerated(){
    let b=actionButton(title,self,#selector(openPage(_:)),marks[i],widths[i])
    if i==4{b.toolTip="公网 UDP 默认阻断。查看 WebRTC 证据与浏览器环境请按 ⌘6"}
    b.tag=i;pages.append(b);tools.addArrangedSubview(b)
  }
  tools.addArrangedSubview(pad())
  let folder=actionButton("工作目录",self,#selector(work),.folder,86)
  tools.addArrangedSubview(folder);tools.addArrangedSubview(launch)
  foot.maximumNumberOfLines=2
  foot.cell?.usesSingleLineMode=false
  foot.lineBreakMode = .byWordWrapping
  foot.setContentHuggingPriority(.defaultLow,for:.horizontal)
  let infoMark=NSImageView()
  infoMark.image=Mark.info.image(15,ink,violet)
  fixed(infoMark,16)
  let footLine=h([infoMark,foot],7)
  let lastLine=h([footLine]+players.buttons,6)
  footLine.distribution = .fill
  lastLine.distribution = .fill
  add(tools);add(lastLine)
  players.buttons.last!.trailingAnchor.constraint(equalTo:launch.trailingAnchor).isActive=true
  for stack in [body,mast,tabs,tools,lastLine] {
    stack.wantsLayer=true
    stack.clipsToBounds=false
    stack.layer?.masksToBounds=false
  }
  func collect(_ kind:Int,_ group:[NSView]) {
    for (idx,v) in group.enumerated(){
        v.wantsLayer=true
        entrance.append((v,kind,idx))
    }
  }
  collect(0,[statusCard])
  collect(1,[viewport])
  collect(2,[logo,title,version,access,orbit,statusBadge,help])
  collect(3,[networkTab,checksTab,count,locationEntry,stats,retry])
  collect(4,[healthLine,dnsLine,footLine])
  collect(5,pages+[folder,launch]+players.buttons)
  NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(motionChange(_:)),name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
  NotificationCenter.default.addObserver(self,selector:#selector(motionChange(_:)),name:.NSProcessInfoPowerStateDidChange,object:nil)
  prince.attach(p,sky:statusCard,chart:chartScroll,network:network)
  win.center();tick()
  if CommandLine.arguments.contains("--safety") && !capturing {
      DispatchQueue.main.asyncAfter(deadline:.now()+0.8){ self.showSafety() }
  }
  if CommandLine.arguments.contains("--files") && !capturing {
      DispatchQueue.main.asyncAfter(deadline:.now()+1.0){ self.fileSettings() }
  }
  if CommandLine.arguments.contains("--location") && !capturing {
      DispatchQueue.main.asyncAfter(deadline:.now()+1.0){ self.locationPrivacy.show() }
  }
  if !capturing {
      let onboarding=ownedFile(solo+"/network.py") && ownedFile(solo+"/solo.py") && !fm.fileExists(atPath:settingsFile)
      if CommandLine.arguments.contains("--network-setup") {
          DispatchQueue.main.asyncAfter(deadline:.now()+0.8){self.networkSettings()}
      }
      let startup=[("--open-claude",RuleBook.claudeID),("--open-chatgpt",RuleBook.chatID)]
          .filter{CommandLine.arguments.contains($0.0)}.map{$0.1}
      if !onboarding && !startup.isEmpty {openRequested(startup,rounds:65)}
  }
  if capturing {
    panelOpen=true
    win.setFrameOrigin(NSPoint(x:-17000,y:-17000));win.orderBack(nil)
    tick()
  }else{
    // Keep the first unanimated layout out of the window server's first frame.
    if allowMotion {win.alphaValue=0}
    present()
    playDawn(from:launchPoint)
    if dawn?.superview == nil {win.alphaValue=1}
  }
  #if PANEL_TESTS
  if capturing && CommandLine.arguments.contains("--verify-safety") {verifySafety();return}
  if capturing && CommandLine.arguments.contains("--verify-lock-row") {
      verifyPrivacyLayout(window:win,entry:locationEntry,privacy:locationPrivacy)
      exit(0)
  }
  #endif
  if CommandLine.arguments.contains("--verify-local") {
    let result=officialOK() && verified(trustedStatus())
    FileHandle.standardOutput.write(Data((result ? "verified\n":"incomplete\n").utf8))
    exit(result ? 0:1)
  }
  if capturing && CommandLine.arguments.contains("--network-setup") {
    networkSetup.show(preview:true)
    DispatchQueue.main.asyncAfter(deadline:.now()+0.6){exit(self.networkSetup.capture() ? 0:1)}
    return
  }
  #if PANEL_TESTS
  if capturing && CommandLine.arguments.contains("--test-files") {
      fileSettings()
      DispatchQueue.main.asyncAfter(deadline:.now()+2.0){self.fileControl.capture(FileManager.default.currentDirectoryPath+"/files.png");exit(0)}
      return
  }
  if capturing && CommandLine.arguments.contains("--test-background") {startBackgroundTest()}
  if capturing && CommandLine.arguments.contains("--time-prince") {startCompanionTest()}
  let delay:Double = CommandLine.arguments.contains("--full-minute") || CommandLine.arguments.contains("--time-prince") ? 62.7:7.5
  DispatchQueue.main.asyncAfter(deadline:.now()+delay){self.inspectLayout();exit(0)}
  #else
  if CommandLine.arguments.contains("--preview") || CommandLine.arguments.contains("--capture") {
   DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
    defer {if CommandLine.arguments.contains("--capture"){NSApp.terminate(nil)}}
    guard let v=self.win.contentView,let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds) else{return}
    v.cacheDisplay(in:v.bounds,to:rep)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
    self.win.backgroundColor.setFill()
    NSRect(x:0,y:0,width:rep.pixelsWide,height:rep.pixelsHigh).fill(using:.destinationOver)
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using:.png,properties:[:])?.write(to:fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/MiniGateSolo.dev3/panel352.png"))
   }
  }
  #endif
  let refresh=Timer(timeInterval:1,repeats:true){[weak self] _ in self?.tick()}
  refresh.tolerance=0.04
  RunLoop.main.add(refresh,forMode:.common)
 }
 func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{present();return true}
 var capturing:Bool {CommandLine.arguments.contains("--capture") || CommandLine.arguments.contains("--verify-local")}
 var viewing:Bool {win != nil && win.isVisible && !NSApp.isHidden && !win.isMiniaturized && (capturing || win.occlusionState.contains(.visible))}
 var allowMotion:Bool {!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled}
 var canMove:Bool {panelOpen && viewing && allowMotion}
 func applicationDidResignActive(_ n:Notification){if toggle != nil {refreshMotion()}}
 func applicationDidBecomeActive(_ n:Notification){if toggle != nil {refreshMotion();locationPrivacy.refresh();players.refresh(following:music.following)}}
 func applicationDidHide(_ n:Notification){dawn?.cancel();if toggle != nil {refreshMotion()}}
 func applicationDidUnhide(_ n:Notification){if toggle != nil {tick()}}
 @objc func showDawn() {playDawn(from:nil)}
 private func playDawn(from point:CGPoint?) {
    guard let v=win.contentView,win.isVisible,!win.isMiniaturized,allowMotion,dawn?.superview==nil else{return}
    v.layoutSubtreeIfNeeded()
    let d=Dawn(frame:v.bounds)
    dawn=d
    v.addSubview(d,positioned:.above,relativeTo:nil)
    routeIsEmerging=false
    d.start(arrivals(),launchPoint:point)
    musicVisibility()
    guard d.superview != nil else {musicVisibility();return}
    let start=CACurrentMediaTime()
    let hop=start+DawnScore.greeting
    if !chartScroll.isHidden {network.greetNames(at:hop)}
    // A transparent parent window can suspend the existing display links and
    // remove pending hops. Let music drive the layers before the first grains settle.
    let cue=Timer(timeInterval:DawnScore.artwork,repeats:false){ [weak self,weak d] _ in
        guard let self=self,let d=d,self.dawn === d,d.superview != nil else{return}
        self.routeIsEmerging=true
        if self.canMove {
            if !self.chartScroll.isHidden && CACurrentMediaTime()<hop {
                self.network.greetNames(at:hop)
            }
        }
        self.musicVisibility()
    }
    let hello=Timer(timeInterval:DawnScore.artwork+1.13,repeats:false){ [weak self,weak d] _ in
        guard let self=self,let d=d,self.dawn === d,d.superview != nil,self.canMove else{return}
        self.statusCard.greet()
        if !self.chartScroll.isHidden && CACurrentMediaTime()<hop {self.network.greetNames(at:hop)}
    }
    RunLoop.main.add(hello,forMode:.common)
    d.onFinish={ [weak self] in
        cue.invalidate()
        hello.invalidate()
        self?.routeIsEmerging=false
        if CACurrentMediaTime()-start<Double(DawnScore.duration)-0.1 {self?.network.stillNames()}
        DispatchQueue.main.async { [weak self] in self?.musicVisibility() }
    }
    RunLoop.main.add(cue,forMode:.common)
 }
 private var fullLAN="",shortLAN="",exitLine=""
 private func fitNetworkLabels() {
    guard let width=win?.contentView?.bounds.width, width>0 else{return}
    // The inset and reserved space include the setup link, artwork and switch.
    if !shortLAN.isEmpty {
        let need=(fullLAN as NSString).size(withAttributes:[.font:connection.font!]).width
        connection.stringValue=need+595<=width ? fullLAN:shortLAN
    }
    if !exitLine.isEmpty {
        let free=width-514
        let size=([13.0,12.5,12.0,11.5,11.0] as [CGFloat]).first {
            (exitLine as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:$0)]).width<=free
        } ?? 11.0
        if info.font?.pointSize != size {info.font=NSFont.systemFont(ofSize:size)}
    }
 }
 func windowWillMove(_ n:Notification){dawn?.cancel()}
 func windowDidResize(_ n:Notification){fitNetworkLabels()}
 func windowWillStartLiveResize(_ n:Notification){resizing=true;dawn?.cancel();musicVisibility()}
 func windowDidEndLiveResize(_ n:Notification){resizing=false;musicVisibility()}
 @objc func musicVisibility(){
    var permitted = !capturing
    #if PANEL_TESTS
    permitted = testingPlayer != nil
    #endif
    let visible = canMove && !chartScroll.isHidden && !resizing
    let settled = dawn?.superview==nil
    prince.update(visible && settled)
    music.update(visible && (settled || routeIsEmerging),tracking:permitted && panelOpen && allowMotion)
 }
 // Keep the real one-second counters on schedule when AppKit has no
 // visible pixels. This activity allows both idle system and display sleep.
 private func backgroundSampling(_ needed:Bool){
    if needed && samplingActivity==nil {
        samplingActivity=ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,
            reason:"在面板打开期间连续采样最近一分钟网卡速率")
    }else if !needed,let token=samplingActivity {
        ProcessInfo.processInfo.endActivity(token)
        samplingActivity=nil
    }
 }
 func applicationWillTerminate(_ notification:Notification){panelOpen=false;music.update(false);backgroundSampling(false)}
 @objc func present(){
    if !panelOpen {wantsEntry=true}
    panelOpen=true
    NSApp.activate(ignoringOtherApps:true);win.makeKeyAndOrderFront(nil)
    win.contentView?.layoutSubtreeIfNeeded()
    tick()
 }
 @objc func replayScene(){
    dawn?.cancel()
    if !viewing {present()}
    if canMove {statusCard.greet()}
 }
 @objc func overview(){page(false);present()}
 @objc func inspect(){page(true);present()}
 func page(_ list:Bool){
    dawn?.cancel()
    networkTab.chosen = !list;checksTab.chosen=list
    networkTab.setAccessibilityValue(list ? "":"已选中")
    checksTab.setAccessibilityValue(list ? "已选中":"")
    scroll.isHidden = !list;chartScroll.isHidden=list
    win.contentView?.layoutSubtreeIfNeeded()
    refreshMotion()
 }
 @objc func motionChange(_ n:Notification){refreshMotion()}
 func windowDidChangeOcclusionState(_ n:Notification){
    guard win != nil,toggle != nil,networkTab != nil else{return}
    refreshMotion()
    if viewing {tick()}
 }
 func windowWillClose(_ n:Notification){panelOpen=false;wantsEntry=false;refreshMotion(stop:true)}
 func windowDidMiniaturize(_ n:Notification){refreshMotion()}
 func windowDidDeminiaturize(_ n:Notification){tick()}
 func refreshMotion(stop:Bool=false) {
    let active = !stop && canMove
    let open = !stop && panelOpen
    backgroundSampling(open && !viewing)
    if stop || !allowMotion || win.isMiniaturized || !win.isVisible {dawn?.cancel()}
    if active {
        statusCard.animate(entry:wantsEntry,review:checking)
    } else if motionWasActive || !open || !allowMotion {
        statusCard.settle(continuing:open && allowMotion)
    }
    motionWasActive=active
    if viewing {wantsEntry=false}
    network.setMotion(active && !chartScroll.isHidden,visible:open && viewing && !chartScroll.isHidden)
    if stop {prince.update(false);music.update(false)} else {musicVisibility()}
    orbit.show(check:checking,color:checking ? amber:(statusCard.mode == .verified ? gold:statusCard.mode.accent),animate:active)
 }
 func tick(){
    if viewing || capturing {players.refresh(following:music.following)}
    if Date().timeIntervalSince(lastLocationTime)>3 && !updating{
        updating=true
        DispatchQueue.global(qos:.utility).async{[weak self] in
           let (_,v)=runLocal(locationTool,["-getcurrentlocation"])
           DispatchQueue.main.async{
               guard let self=self else{return}
               self.updating=false;self.lastLocationTime=Date()
               if self.currentLocation != v {self.currentLocation=v;self.tick()}
           }
        }
    }
    let d=trustedStatus(),enabled=controlPresent(),stopping=ownedFile(solo+"/stop")
    let ordinary = !enabled && !stopping && currentLocation=="Automatic"
    let config=paired()
    let configOK = !config.isEmpty
    let ok=verified(d,pairedOK:configOK) && !stopping && currentLocation=="MiniGateSolo"
    let checks=enabled ? (d["checks"] as? [String:String] ?? [:]).filter{!$0.value.isEmpty}:[:]
    let state=d["stage"] as? String ?? "等待独立网关更新，普通直连保持关闭"
    let setupOK = configOK && ownedFile(solo+"/solo.py")
    let conflict = !enabled && !ordinary && !currentLocation.isEmpty && currentLocation != "MiniGateSolo"
    let mode:GateMode = ordinary ? .direct:(ok ? .verified:(stopping ? .restoring:(conflict ? .conflict:(enabled ? .locked:.waiting))))
    let rechecking = enabled && (state.contains("正在初始化服务器") || state.contains("11 项证据齐全") || state.hasPrefix("正在复核") || state.hasPrefix("正在核验") || state.contains("执行 11 项检查") || state.hasPrefix("保持断网 · 测试"))
    checking = busy || stopping || rechecking || currentLocation.isEmpty
    let color=mode.accent
    statusCard.mode=mode
    header.stringValue=ordinary ? "国内直连" : (ok ? "境外网络已连接":(stopping ? "正在恢复直连":(conflict ? "其他网络位置生效":(enabled ? "保护中，尚未放行":"正在核对网络"))))
    let lan=lanStatus(config)
    let region=d["country"] as? String ?? ""
    let tag=ordinary ? "本地网络   /   WI-FI" : (ok ? (region.isEmpty ? "受控网络" : "受控网络   /   "+region) : "整机网络   /   SOLO")
    if let ip=lan["mac"] as? String,let peer=lan["peer"] as? String {
        fullLAN="Mac  "+ip+"   ·   "+(peer.isEmpty ? "等待 Windows":"已识别 Windows")+"   ·   ⌘5"
        shortLAN="Mac  "+ip+"   ·   ⌘5"
    } else {shortLAN="";fullLAN="";connection.stringValue=tag}
    connection.toolTip="按 ⌘5 查看 SSH 和屏幕共享地址，或在保护下重新获取 Wi-Fi 地址"
    statusBadge.stringValue=checking ? (releasing || stopping ? "正在复查并恢复" : (busy ? "正在处理":(rechecking ? "正在核验出口":"正在核对网络"))) : (ordinary ? "本机控制" : (ok ? "固定出口已核验" : (conflict ? "请核对网络位置":"等待核验")))
    statusBadge.textColor = checking ? amber:color
    if panelOpen {network.update(status:d,mode:mode,enabled:enabled)}
    refreshMotion()
    var subtitle=ordinary ? NetworkSetup.target(config) : (ok ? (d["description"] as? String ?? "固定 IPv4 已核验") : (conflict ? "请先断开旧版，并切回自动网络位置。" : state))
    if !setupOK {subtitle=ownedFile(solo+"/network.py") ? "按 ⌘9 配置服务器和固定出口。" : "请先安装 MiniGate Solo 配套服务。"}
    info.toolTip=subtitle
    if ok && subtitle.contains("/") {
        let fields=subtitle.components(separatedBy:" / ").map{$0.trimmingCharacters(in:.whitespaces)}
        subtitle=fields.joined(separator:" · ")
    }
    exitLine=ok ? subtitle:""
    if !ok && info.font?.pointSize != 13 {info.font=NSFont.systemFont(ofSize:13)}
    fitNetworkLabels()
    info.stringValue=subtitle
    networkSetup.refresh(config:config,status:d,verified:ok,ordinary:ordinary)

    count.stringValue=ordinary ? "共 11 项" : (!ok && checks.count==11 ? "待确认":"\(checks.count) / 11")
    count.textColor=ok ? violet:gray
    func num(_ s:String)->Int{d[s] as? Int ?? 0}
    let lastTimes=d["checked"] as? [String:Int] ?? [:]
    let now=Int(Date().timeIntervalSince1970)
    let secondsLeft=max(0,num("until")-now)
    health.stringValue=ordinary ? "连接前请关闭自动时区，并将本机时区设为配置值。系统语言保持不变。" : (ok ? "授权剩余 \(secondsLeft) 秒    ·    每 \(num("interval")) 秒复查    ·    本机核验 \(num("serial")) 次    ·    服务器双层规则已核对" : (enabled ? state : info.stringValue))
    health.toolTip=health.stringValue
    dnsInfo.stringValue=ok ? "DNS    ·    \(d["dnsObservation"] as? String ?? "正在复核")    ·    上游失败 \(num("dnsFailed"))    ·    策略拒绝 \(num("dnsRefused"))" : (ordinary ? "只有全部检查通过才放行。境外模式下禁止公网 UDP、IPv6 和旁路 DNS。" : "意外掉线会保持阻断并自动重试。需要恢复本地网络时，请主动断开。")
    let totals=[num("tcp"),num("doh"),num("udp"),num("stun")]
    let full=panelCounters(totals, width:CGFloat.greatestFiniteMagnitude, font:stats.font!)
    stats.stringValue=enabled ? panelCounters(totals,width:win.contentView!.bounds.width-560,font:stats.font!) : "连接后自动检测"
    stats.toolTip=(enabled ? full+"\n" : "")+"按 ⌘6 查看详情。公网 STUN 仅计入被拒的 Binding 请求报文，单列的自检报文有 \(num("stunProbe")) 个。"
    if !scroll.isHidden && (viewing || capturing) {for i in entries.indices{
        let (badge,why,star)=rows[i];star.image=ok ? passedStar:waitingStar;let summary=checks[entries[i].0] ?? ""
        badge.stringValue=summary.isEmpty ? (ordinary ? "待连接":"待核验") : (ok ? (entries[i].0=="udp_policy" ? "已阻断":"已通过") : "已检测");badge.textColor=ok ? violet:gray
        let seconds=max(0,now-(lastTimes[entries[i].0] ?? now))
        let freshness = i==7 ? "启动演练" : (seconds<60 ? String(seconds)+" 秒前" : String(seconds/60)+" 分钟前")
        why.stringValue=summary.isEmpty ? detail[i] : summary+"  ·  "+freshness;why.toolTip=why.stringValue
    }}
    if !busy{foot.stringValue=ok && !scroll.isHidden ? "⌘0 断线与浏览器检查　⌘6 出口详情　⌘7 文件保护　⌘8 定位隐私" : ordinary ? "连接前先退出 Claude。按 ⌘0 检查浏览器。恢复直连需要本机密码，并会先清理相关网页和进程。" : "⌘8 查看定位锁。关闭窗口继续保护。主动断开或按 ⌘Q 退出时，必须验证密码并完成 Claude 清理。"}
    let progress="/private/var/run/minigate-solo.cleaning"
    if releasing && ownedFile(progress),let data=try? Data(contentsOf:URL(fileURLWithPath:progress)),let item=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let at=item["time"] as? Int,abs(at-now)<80,let stage=item["stage"] as? String{
        foot.stringValue=stage+"    ·    复查通过前不恢复直连"
        health.stringValue=stage
        statusBadge.stringValue="正在复查"
    }
    if menuText.title != header.stringValue {menuText.title=header.stringValue}
    let glyph:Mark=ok ? .star:(ordinary ? .globe:(checking ? .clock:.lock))
    if glyph != lastTray {
        lastTray=glyph
        tray.button?.image=glyph.image(18,.black,.black,template:true)
    }
    tray.button?.toolTip=header.stringValue
    let disconnect=enabled || currentLocation=="MiniGateSolo"
    let needsSetup=ordinary && !configOK && ownedFile(solo+"/network.py")
    let nextTitle=disconnect ? "断开并恢复直连":(needsSetup ? "配置网络":"连接境外网络")
    if toggle.title != nextTitle {toggle.title=nextTitle;toggle.setAccessibilityLabel(nextTitle)}
    if toggle.mark != (disconnect ? Mark.retry:Mark.globe) {toggle.mark=disconnect ? .retry:.globe}
    health.toolTip=health.stringValue;dnsInfo.toolTip=dnsInfo.stringValue;foot.toolTip=foot.stringValue
    toggle.isEnabled = !busy && !conflict && (enabled || needsSetup || (setupOK && !currentLocation.isEmpty))
    launch.isEnabled=ok && !busy;retry.isEnabled = enabled && !busy && !stopping
    pages.forEach{$0.isEnabled=ok && !busy}
    if actMenu.title != toggle.title {actMenu.title=toggle.title}
    if actMenu.isEnabled != toggle.isEnabled {actMenu.isEnabled=toggle.isEnabled}
    if retryMenu.isEnabled != retry.isEnabled {retryMenu.isEnabled=retry.isEnabled}
    if let line=rtcLine,let start=rtcBase,let now=d["stun"] as? Int,now>=start,ok {
        let delta=now-start
        line.stringValue=delta==0 ? "公网 UDP 已阻断，等待 STUN 尝试  ·  详情 ⌘6" : "打开后全机已拦截 \(delta) 个公网 STUN 报文  ·  详情 ⌘6"
    }
    if wasOpen && !ok{web?.stopLoading();browser?.close();web=nil;rtcBase=nil;rtcLine=nil}
    wasOpen=ok
 }
 @objc func explain(){
    show("网络总览（⌘1）显示本机活动网卡的收发速率，包含局域网流量。连接检查（⌘2）列出 11 项结果。按 ⌘0 查看无线质量、服务器安全、日志、断线恢复、检查浏览器和复测 DNS。按 ⌘6 查看 WebRTC 拦截和本机 WebKit 的浏览器信息。实心星表示本轮全部通过，空心星表示尚未放行。在深蓝横幅内移动鼠标，孩子会看向光标。点月亮船或按 ⌘3 跟他们打招呼。⌘7 添加文件规则并受管启动 ChatGPT 或 Claude。点左上角图标可以重看星云开场。\n\n「工作目录」下方的两张票可打开网易云音乐或 QQ 音乐。灰色票面表示应用已打开，金色声波表示正在跟拍。点「退出」会一并关闭该播放器的后台进程。右键点路径插画或打开「音乐律动」菜单，可以调节强度、指定播放器或无声预览。按 ⌘4 开关。主拍稳定后每拍跳一次，默认提前 160 毫秒起势，最高点对准鼓点。未锁定时轻摇。弦乐等持续音带动背景笔触。「节拍对齐」显示每拍时长。切页、切换应用或最小化后继续跟拍、记录网速。关窗口停止两项采样。首次跟随播放时请允许系统音频录制。\n\n按 ⌘8 查看定位隐私。落锁关闭系统定位服务，开锁停止守护，不主动开启定位。\n\n按 ⌘9 选择雨云首尔自动配置，或为已有服务器手动填写资料。自动模式会先核对主机指纹和服务器环境，授权后再切换受控网络。请先退出 Claude，关闭自动时区并设置目标时区。连接后先禁止直连，全部 11 项检查通过后放行。掉线时保持保护并重试。\n\n关闭窗口继续保护。主动断开或按 ⌘Q 时先保存工作，再确认并输入本机登录密码。程序会在保护下关闭 Claude 相关网页、桌面版、Claude Code 和子进程，必要时强制结束残留。复查失败不会切回直连。其他网页和登录资料保留。\n\n首次检查浏览器时，系统可能要求允许自动化。若面板打不开，可用安装包内的 Disconnect.command 恢复，也需要验证密码和清理。")
 }
 func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
    if allowExit || CommandLine.arguments.contains("--capture"){return .terminateNow}
    if busy || confirming {return .terminateCancel}
    if controlPresent() || ownedFile(solo+"/stop") || currentLocation=="MiniGateSolo" {
        DispatchQueue.main.async{[weak self] in self?.requestRelease(true)}
        return .terminateCancel
    }
    return .terminateNow
 }
 func requestRelease(_ quit:Bool) {
    guard !busy && !confirming else{return}
    present()
    confirming=true
    // Run off the event loop. The privileged release path independently
    // repeats the entire inspection; no UI snapshot grants permission.
    DispatchQueue.global(qos:.userInitiated).async{[weak self] in
        let scope=BrowserReport.read(false)
        DispatchQueue.main.async {
            guard let self else{return}
            guard let scope else{self.confirming=false;self.show("无法确认浏览器范围，保留保护。请关闭浏览器后再试。");return}
            if scope.unsupported+scope.held>0{
                self.confirming=false;self.show(scope.summary+"\n\n暂不恢复直连。请按 ⌘0 查看范围，保存并退出无法核对的浏览器。");return
            }
            if scope.rows.isEmpty{self.confirmRelease(quit,scope);return}
            let alert=NSAlert()
            alert.messageText="恢复直连前，先核对网页"
            alert.informativeText=scope.summary+"\n\n下一步只读核对 Claude 标签页，不保存网址。内嵌网页和未识别的浏览器请自行检查。此时不会关闭网页。"
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"核对网页")
            guard alert.runModal() == .alertSecondButtonReturn else{self.confirming=false;return}
            DispatchQueue.global(qos:.userInitiated).async {
                let info=BrowserReport.read(true)
                DispatchQueue.main.async {
                    guard let info,info.ready else{
                        self.confirming=false;self.show((info?.summary ?? "无法核对网页。")+"\n\n请检查自动化权限，或保存并退出相关浏览器。没有断开网络。");return
                    }
                    self.confirmRelease(quit,info)
                }
            }
        }
    }
 }
 private func confirmRelease(_ quit:Bool,_ scope:BrowserReport){
    defer {confirming=false}
    guard !busy,controlPresent() || currentLocation=="MiniGateSolo" else{return}
    let a=NSAlert()
    a.messageText=quit ? "清理 Claude、恢复直连并退出？" : "清理 Claude 并恢复国内直连？"
    a.informativeText=scope.summary+"\n\n请先保存工作。确认密码后，会保持当前网络保护，关闭 Claude 网页、桌面版、Claude Code 和子进程。等待正常退出后，仍在运行的相关进程会被强制结束，未保存的内容可能丢失。\n\nChatGPT 等其他应用不会自动退出，恢复直连后可能使用本地网络。请先退出需要保护的应用。无法确认 Claude 清理完成时继续保护。"
    a.alertStyle = .warning
    a.addButton(withTitle:"取消")
    a.addButton(withTitle:"继续验证")
    guard a.runModal() == .alertSecondButtonReturn else{return}
    let prompt=NSAlert()
    prompt.messageText="验证本机登录密码"
    prompt.informativeText="请输入当前 Mac 登录账户的密码。仅供本次验证，程序不保存此密码。"
    let field=NSSecureTextField(frame:NSRect(x:0,y:0,width:330,height:30))
    field.placeholderString="本机登录密码"
    field.font=NSFont.systemFont(ofSize:15)
    field.isAutomaticTextCompletionEnabled=false
    prompt.accessoryView=field
    prompt.addButton(withTitle:quit ? "验证并退出":"验证并断开")
    prompt.addButton(withTitle:"取消")
    prompt.window.initialFirstResponder=field
    guard prompt.runModal() == .alertFirstButtonReturn else{field.stringValue="";return}
    var secret=Data(field.stringValue.utf8)
    field.stringValue=""
    defer{secret.resetBytes(in:0..<secret.count)}
    guard !secret.isEmpty,secret.count<=1024 else{show("请输入有效的本机登录密码。网络模式没有改变。");return}
    guard ownedFile(solo+"/release.py") && ownedFile(solo+"/solo.py") else{show("恢复组件需要修复，未切换网络。");return}
    let p=Process(),input=Pipe(),output=Pipe()
    p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
    p.arguments=["-I",solo+"/release.py","--panel"]
    p.standardInput=input;p.standardOutput=output;p.standardError=output
    p.environment=["PATH":"/usr/bin:/usr/sbin:/bin:/sbin","LC_ALL":"C"]
    busy=true;releasing=true;foot.stringValue="正在核验密码。核验通过后才清理，完成前保持保护。";tick()
    do{
        try p.run()
        try input.fileHandleForWriting.write(contentsOf:secret)
        try input.fileHandleForWriting.close()
    } catch {
        try? input.fileHandleForWriting.close()
        busy=false;releasing=false;tick();show("本机恢复工具未能启动。请核对面板状态。");return
    }
    DispatchQueue.global(qos:.userInitiated).async{[weak self] in
        let message=String(data:output.fileHandleForReading.readDataToEndOfFile(),encoding:.utf8) ?? ""
        p.waitUntilExit()
        let verifiedExit=p.terminationStatus==0 && !controlPresent() && runLocal(locationTool,["-getcurrentlocation"]).1=="Automatic"
        DispatchQueue.main.async{
            guard let self=self else{return}
            self.busy=false;self.releasing=false;self.lastLocationTime=Date.distantPast
            if verifiedExit{self.currentLocation="Automatic"}
            self.tick()
            if !verifiedExit {
                self.show("未能完成切换。\n"+String(message.trimmingCharacters(in:.whitespacesAndNewlines).prefix(250)))
                return
            }
            if quit{self.allowExit=true;NSApp.terminate(nil)}
        }
    }
 }
 @objc func change(){
    guard !busy && toggle.isEnabled else{return}
    if controlPresent() || currentLocation=="MiniGateSolo"{requestRelease(false)}
    else if paired().isEmpty {networkSettings()}
    else {action("connect")}
 }
 @objc func resume(){ if controlPresent() && !busy{action("recheck")} }
 @objc func lanInfo(){
    guard !busy && !confirming else{return}
    present()
    let config=paired(),lan=lanStatus(config),enabled=controlPresent()
    guard let nic=config["Nic"] as? String,nic.range(of:"^en[0-9]{1,3}$",options:.regularExpression) != nil else{
        show("请先按 ⌘9 配置网络。");return
    }
    let (_,actual)=runLocal("/usr/sbin/ipconfig",["getifaddr",nic])
    let ip=IPv4Text(actual) ? actual:""
    let alert=NSAlert()
    alert.messageText=ip.isEmpty ? "正在等待 Wi-Fi 地址":"Mac 地址    "+ip
    let note:String
    if !enabled {note="现在使用直连。MiniGate 的管理限制仅在保护开启时生效。"}
    else if config["LanBinding"] == nil {note="尚未登记 Windows 无线网卡。"}
    else if ip.isEmpty || ip != lan["mac"] as? String {note="地址正在更新或尚未通过核对，请稍后再试。"}
    else if let peer=lan["peer"] as? String,!peer.isEmpty {note="已允许 Windows  "+peer+"  访问这台 Mac。"}
    else {note="等待已登记的 Windows。请从同一 Wi-Fi 连接上方地址，首次识别可能需要几秒。"}
    alert.informativeText=config["LanBinding"] == nil ? note+"\n\n新机安装不会开启远程登录或屏幕共享，也不会复制其他电脑的配对。自动换网取址需另行配对。" : note+"\n\nSSH 使用端口 22，屏幕共享使用端口 5900。已配对的 VNC C++ 2.1 会自动查找本机，其他客户端可复制地址。登录仍需 Mac 账户授权。\n\n换网或同名热点连续出现地址、路由异常时，会尝试自动取址。按 ⌘0 查看安全日志。若仍显示旧地址，可点「重新取址」。取址时保留保护，短暂中断连接，之后重新核验 11 项。"
    alert.addButton(withTitle:"完成")
    alert.addButton(withTitle:"复制 Mac 地址").isEnabled = !ip.isEmpty
    let renew=alert.addButton(withTitle:"重新取址…")
    renew.isEnabled=enabled && config["LanBinding"] != nil && config["WiFiDHCP"] as? Bool==true && !ownedFile(solo+"/stop")
    let choice=alert.runModal()
    if choice == .alertSecondButtonReturn && !ip.isEmpty {
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(ip,forType:.string)
    } else if choice == .alertThirdButtonReturn && renew.isEnabled {action("renew")}
 }
 func action(_ mode:String){
    guard ["connect","recheck","renew"].contains(mode),ownedFile(solo+"/solo.py") else{return}
    busy=true;foot.stringValue=mode=="renew" ? "等待本机授权。" : "正在核对本机服务…";tick()
    let prompt=mode=="renew" ? "在保护下重新获取 Wi-Fi 地址并核验出口":"启动受保护的整机网络并核验出口"
    let statement="do shell script \"/usr/bin/python3 -I /Library/MiniGateSolo/solo.py "+mode+"\" with administrator privileges with prompt \"MiniGate Solo  ·  "+prompt+"\""
    DispatchQueue.global(qos:.userInitiated).async{[weak self] in
        let ok:Bool, result:String
        switch mode=="renew" ? PanelLink.Result.unavailable : PanelLink.send(mode=="connect" ? .connect : .recheck) {
        case .accepted: ok=true;result=""
        case .unavailable: (ok,result)=runLocal("/usr/bin/osascript",["-e",statement])
        case .rejected: ok=false;result="应用与本机服务不匹配，未执行切换。请核对面板版本。"
        case .secure,.disabled,.enabled,.changed,.initial,.failed: ok=false;result="操作未确认完成，请检查当前网络状态。没有自动重复执行。"
        }
        DispatchQueue.main.async{
            guard let self=self else{return}
            self.busy=false;self.lastLocationTime=Date.distantPast;self.tick()
            if !ok && !result.contains("-128"){self.show("没有完成切换。\n"+String(result.prefix(240)))}
        }
    }
 }
 @objc func work(){NSWorkspace.shared.open(native.appendingPathComponent("Work"))}
 @objc func reveal(){NSWorkspace.shared.activateFileViewerSelecting([package])}
 func show(_ message:String){let a=NSAlert();a.messageText=message;a.runModal()}
 @objc func start(){
    guard !busy && currentLocation=="MiniGateSolo" && verified(trustedStatus()) else{return}
    fileControl.openOrFocus(RuleBook.claudeID)
 }
 private var readingEvidence=false
 @objc func browserEvidence(){
    guard !readingEvidence, !busy else{return}
    guard verified(trustedStatus()),ownedFile(solo+"/WebProbe") else{show("请在 11 项检查通过后查看浏览器与出口详情。");return}
    readingEvidence=true
    DispatchQueue.global(qos:.userInitiated).async { [weak self] in
        let output=runLocal(solo+"/WebProbe",["--device"])
        let result=(try? JSONSerialization.jsonObject(with:Data(output.1.utf8))) as? [String:Any] ?? [:]
        DispatchQueue.main.async{ [weak self] in
            guard let self=self else{return}
            self.readingEvidence=false
            let status=trustedStatus()
            guard verified(status) else {self.show("核验状态已变化，请等重新放行后再查看。");return}
            let a=NSAlert()
            a.messageText="浏览器与出口详情"
            a.informativeText=self.evidenceText(status,result)
            a.addButton(withTitle:"完成")
            a.addButton(withTitle:"断线与浏览器检查")
            if a.runModal() == .alertSecondButtonReturn {self.showSafety()}
        }
    }
 }
 func evidenceText(_ status:[String:Any],_ result:[String:Any])->String{
    let ice=status["ice"] as? [String:String] ?? [:]
    let path=ice["path"]=="native" ? "已比对普通应用与独立检测通道" : "启动核验，仅独立检测通道"
    let host=["mdns":"只观察到 mDNS 名称","none":"观察期未获得候选"][ice["candidate"] ?? ""] ?? "缺少候选记录"
    let timing=["complete":"收集完成","window":"3.2 秒结束时仍在收集"][ice["state"] ?? ""] ?? "未取得收集状态"
    func count(_ k:String)->String{ (status[k] as? Int).map{String($0)} ?? "—" }
    var items=["HTTPS 出口  ·  \(path)",status["description"] as? String ?? "暂无脱敏出口",
        "\nWebRTC  ·  公网 UDP 已阻断\n\(host)，\(timing)。\n拦截发往公网的 STUN 报文 \(count("stun")) 个，自检 \(count("stunProbe")) 个。重传会重复计数。",
        "外部网页可能显示无响应。此模式不提供公网 UDP 转发。不能据此判断 UDP 出口与 HTTPS 出口一致。",
        "\nDNS  ·  隧道内加密解析\n\(status["dnsObservation"] as? String ?? "正在核验反向解析")。PTR 缺失不等于 DNS 泄露。"]
    if result["result"] as? String=="ok",let d=result["device"] as? [String:Any]{
        func api(_ k:String)->String{guard let yes=d[k] as? Bool else{return "未知"};return yes ? "可见":"未提供"}
        func pixels(_ k:String)->String{["ok":"读回一致","different":"读回有差异","unavailable":"未提供","blocked":"读取受限"][d[k] as? String ?? ""] ?? "未知"}
        let platform=result["platform"] as? String ?? "未知"
        items.append("\n本地 WebKit  ·  \(platform)\n\(result["tz"] as? String ?? "未知")  ·  \(result["lang"] as? String ?? "未知")\nCanvas \(pixels("canvas"))  ·  WebGL \(pixels("webgl"))\nWebRTC \(api("rtcAPI"))  ·  Web Audio \(api("audio"))\nWebGPU \(api("webgpu"))  ·  客户端提示 \(api("hints"))  ·  屏幕 \(api("screen"))")
    }else{items.append("\n未能读取本机 WebKit 能力。")}
    items.append("能力检查使用空白页，不保存指纹。它不代表其他应用的配置，也无法判定是否使用了指纹浏览器。")
    return items.joined(separator:"\n")
 }
 @objc func openPage(_ b:NSButton){
    guard verified(trustedStatus()) else{return}
    let u=["https://api.ipify.org/","https://ipnet.coffee/ip","https://ipnet.coffee/dns","https://1.1.1.1/help","https://ipnet.coffee/webrtc","https://claude.com/download"][b.tag]
    let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent()
    let w=WKWebView(frame:NSRect(x:0,y:0,width:1024,height:660),configuration:config)
    w.navigationDelegate=self
    let panel=NSWindow(contentRect:w.frame,styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
    panel.title=b.title;panel.isReleasedWhenClosed=false
    let frame=PaperView(frame:w.frame)
    panel.contentView=frame;panel.appearance=NSAppearance(named:.aqua)
    let mark=NSImageView();mark.image=passedStar;fixed(mark,18)
    let hint=label(b.tag==4 ? "公网 UDP 已阻断，STUN 可能无响应  ·  详情 ⌘6" : (b.tag==2 ? "权威 DNS 结果与公共 DoH 可达性分开判断" : "独立浏览窗口"),12,.medium,gray)
    rtcBase=b.tag==4 ? trustedStatus()["stun"] as? Int : nil
    rtcLine=b.tag==4 ? hint:nil
    if b.tag==4 {hint.toolTip="本窗口打开后整机拦截的报文增量，含重传，不含自检。无法归因至单一页面。"}
    let line=h([mark,label(b.title,14,.bold),hint,pad(),label("MiniGate Solo",12,.semibold,violet)])
    frame.addSubview(line);frame.addSubview(w)
    line.translatesAutoresizingMaskIntoConstraints=false;w.translatesAutoresizingMaskIntoConstraints=false
    NSLayoutConstraint.activate([line.leadingAnchor.constraint(equalTo:frame.leadingAnchor,constant:16),line.trailingAnchor.constraint(equalTo:frame.trailingAnchor,constant:-16),line.topAnchor.constraint(equalTo:frame.topAnchor,constant:10),w.leadingAnchor.constraint(equalTo:frame.leadingAnchor),w.trailingAnchor.constraint(equalTo:frame.trailingAnchor),w.topAnchor.constraint(equalTo:frame.topAnchor,constant:39),w.bottomAnchor.constraint(equalTo:frame.bottomAnchor)])
    panel.contentMinSize=NSSize(width:440,height:240)
    panel.center();panel.makeKeyAndOrderFront(nil)
    browser?.close();browser=panel;web=w;w.load(URLRequest(url:URL(string:u)!))
 }
 func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
   decisionHandler(verified(trustedStatus()) && action.request.url?.scheme=="https" ? .allow:.cancel)
 }
 func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){browser?.title="页面未能连接 · 可重新打开"}
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1]=="--session-chat"{exit(startLabelledApplication(0))}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1]=="--session-claude"{exit(startLabelledApplication(1))}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1]=="--check-location" {
    let state=LocationSnapshot.inspect()
    print(state.report)
    exit(state == .locked ? 0:1)
}
if CommandLine.arguments.contains("--browser-scope") || CommandLine.arguments.contains("--review-browsers"){
    let inspect=CommandLine.arguments.contains("--review-browsers")
    guard let info=BrowserReport.read(inspect) else{print("无法核对浏览器");exit(2)}
    print(info.summary)
    exit(info.held==0 && info.unsupported==0 ? 0:1)
}
if CommandLine.arguments.contains("--check-browser-dns"){
    _=NSApplication.shared
    BrowserDNS.check{good,report in print(report);exit(good ? 0:1)}
    RunLoop.main.run(until:Date().addingTimeInterval(23));exit(2)
}
if CommandLine.arguments.count==2 && CommandLine.arguments[1]=="--check-server-status" {
    let v=trustedStatus()
    guard verified(v),let result=SoloServerStats.read(v) else{print("no current server observation");exit(1)}
    print("key session, monitor available; mac \(result["mac"]) admin \(result["admin"]) errors \(result["errors"])")
    exit(0)
}
if CommandLine.arguments.count==2 && CommandLine.arguments[1]=="--check-quality" {
    let status=trustedStatus()
    if let x=RadioObservation.current(){print(x.rates+" · "+x.counts)}else{print("no recent wireless samples")}
    if verified(status),let stats=LinkReading.current(status){print(stats.summary);exit(0)}
    print("control socket measurements unavailable");exit(1)
}
if CommandLine.arguments.count==2 && CommandLine.arguments[1]=="--check-journal" {
    guard let rows=SecurityEvent.decode(PanelLink.securityHistory()) else{print("journal unavailable");exit(1)}
    print("approved local journal, events \(rows.count)")
    exit(0)
}
if CommandLine.arguments.contains("--check-actions") {
    let good=PanelLink.send(.status) == .accepted
    print(good ? "approved local panel":"not authorized")
    exit(good ? 0 : 1)
}
let app=NSApplication.shared
let gate=Gate()
app.setActivationPolicy(.regular)
app.delegate=gate
app.run()
