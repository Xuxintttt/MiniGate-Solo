import AppKit
import CoreLocation

// Only a switch read, off the main thread. The panel never requests a fix,
// creates a CLLocationManager instance or asks for location authorization.
enum LocationSnapshot: String, CaseIterable {
    case checking, open, inactive, initial, locking, locked, unlocking, drift, conflict, unavailable, rejected, failed
    static func match(_ result:PanelLink.Result, enabled:Bool) -> Self {
        switch result {
        case .secure:return enabled ? .drift : .locked
        case .initial:return .initial
        case .changed:return .drift
        case .disabled:return enabled ? .conflict : .inactive
        case .enabled:return enabled ? .open : .conflict
        case .rejected:return .rejected
        case .unavailable:return .unavailable
        default:return .failed
        }
    }
    static func inspect() -> Self {
        let result=PanelLink.send(.locationCheck)
        return match(result, enabled:CLLocationManager.locationServicesEnabled())
    }
    var report:String { "location=\(rawValue) locked=\(self == .locked)" }
    var title:String {
        switch self {
        case .checking:return "核验定位中"
        case .open,.inactive,.initial:return "定位 · 开锁"
        case .locking:return "正在落锁"
        case .locked:return "定位 · 落锁"
        case .unlocking:return "正在开锁"
        case .drift:return "定位已变化"
        default:return "定位待核验"
        }
    }
    var busy:Bool {self == .checking || self == .locking || self == .unlocking}
    var alert:Bool {!busy && self != .initial && self != .open && self != .inactive && self != .locked}
    var headline:String {
        switch self {
        case .initial:return "尚未保存定位偏好"
        case .open:return "系统定位已开启"
        case .inactive:return "系统定位已关闭"
        case .locked:return "定位已落锁"
        case .drift:return "定位保护需要复查"
        case .conflict:return "两项检查结果不一致"
        case .unavailable:return "本机服务不可用"
        case .rejected:return "无法确认本机授权"
        case .failed:return "尚未确认保护生效"
        default:return title
        }
    }
    var note:String {
        switch self {
        case .initial:return "系统未保存定位开关，点击落锁可尝试关闭。只有完成核验后才显示落锁。"
        case .open:return "落锁会关闭这台 Mac 的定位服务。之前获准的应用也无法通过该服务取得新的位置。"
        case .inactive:return "Solo 已开锁，系统定位仍然关闭。需要使用定位时，请自行前往系统设置开启。"
        case .locked:return "系统开关和本机配置都已核对。开锁仅停止守护，系统定位仍保持关闭。"
        case .drift:return "检测到定位配置变化。请核对系统设置并重新落锁，或停止守护。"
        case .unavailable,.rejected:return "请使用安装账户打开“应用程序”中的 MiniGate Solo。也可直接在系统设置中关闭定位服务。"
        case .conflict,.failed:return "请前往系统设置的“隐私与安全”中核对定位服务，关闭后重新检查。"
        default:return "正在核对 macOS 定位开关和本机设置，不会请求设备坐标。"
        }
    }
    var action:String {
        switch self {
        case .locked:return "开锁"
        case .open,.inactive,.initial:return "落锁"
        case .drift:return "重新落锁"
        case .conflict,.unavailable,.rejected,.failed:return "重新检查"
        default:return "请稍候"
        }
    }
    var operation:PanelLink.Op {
        switch self {
        case .locked:return .locationUnlock
        case .open,.inactive,.initial:return .locationLock
        case .drift:return .locationRepair
        default:return .locationCheck
        }
    }
}

// Requests are serialized. A stalled read cannot leave a green lock on screen.
// No blind mutation after a timeout. A late reply must be confirmed afresh.
@MainActor
final class LocationPrivacy: NSObject {
    nonisolated override init() { super.init() }
    private weak var entry:InkButton?
    private var window:NSWindow?
    private var heading:NSTextField?, detail:NSTextField?, guardStatus:NSTextField?, badge:NSImageView?
    private var change:InkButton?, stop:InkButton?
    private var timer:Timer?
    private let worker=DispatchQueue(label:"local.minigate.privacy",qos:.utility)
    private var preview=false
    private var pending=false
    private var pendingClick=false
    private var generation=0
    private var lastRepair=Date.distantPast
    private(set) var state=LocationSnapshot.checking

    func attach(_ button:InkButton, preview:Bool) {
        self.preview=preview
        entry=button
        render(preview ? .open : .checking)
        if preview{return}
        refresh()
        let t=Timer(timeInterval:5,target:self,selector:#selector(refresh),userInfo:nil,repeats:true)
        t.tolerance=0.4
        RunLoop.main.add(t,forMode:.common)
        timer=t
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(woke),name:NSWorkspace.didWakeNotification,object:nil)
    }
    @objc private func woke(){
        if preview{return}
        render(.checking)
        refresh()
    }
    @objc func refresh() {
        guard !preview && !pending else{return}
        perform(.locationCheck)
    }
    @objc func toggleLock() {
        guard !preview && !state.busy else{return}
        if pending {pendingClick=true;return}
        if state.alert && state != .drift { show();return }
        perform(state.operation)
    }
    @objc private func primary() {
        if state.alert && state != .drift {refresh()}else{toggleLock()}
    }
    @objc private func disarm() {
        if !pending && !preview && state == .drift {perform(.locationUnlock)}
    }
    private func perform(_ op:PanelLink.Op) {
        guard !pending && !preview else{return}
        let before=state
        let reading=op == .locationCheck
        pending=true
        generation &+= 1
        let id=generation
        if !reading {render(op == .locationUnlock ? .unlocking:.locking)}
        let deadline:Double = reading ? 7:22
        DispatchQueue.main.asyncAfter(deadline:.now()+deadline) { [weak self] in
            guard let self, self.pending, self.generation==id else{return}
            self.pendingClick=false
            self.render(.failed)
        }
        worker.async { [weak self] in
            let reply:PanelLink.Result=reading ? .accepted:PanelLink.send(op)
            var check=LocationSnapshot.inspect()
            if !reading && reply == .accepted {
                // The new daemon may need a moment to publish its state.
                for _ in 0..<4 {
                    if op == .locationUnlock ? (check == .inactive || check == .open || check == .initial) : check == .locked { break }
                    if check == .unavailable || check == .rejected || check == .failed {break}
                    Thread.sleep(forTimeInterval:0.25)
                    check=LocationSnapshot.inspect()
                }
            }
            let verified=check
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation==id else{return}
                self.pending=false
                let click=self.pendingClick
                self.pendingClick=false
                self.render(verified)
                if !reading && (reply != .accepted || verified.alert || (op == .locationUnlock) == (verified == .locked)) {
                    if op != .locationRepair || click {
                        self.presentDetails()
                        self.detail?.stringValue="操作未完成，请核对当前状态。"+verified.note
                    }
                    return
                }
                if click && reading && before == verified { self.toggleLock();return }
                // A positive, authenticated drift result is required for repair.
                if reading && verified == .drift && Date().timeIntervalSince(self.lastRepair)>60 {
                    self.lastRepair=Date()
                    self.perform(.locationRepair)
                }
            }
        }
    }
    private func render(_ next:LocationSnapshot) {
        state=next
        let mark:Mark=next.busy ? .clock : next.alert ? .caution : next == .locked ? .lock:.unlocked
        let color=next.alert ? amber : next == .locked ? sea:ink
        if let b=entry {
            b.title=next.title
            b.mark=mark
            b.style=next == .locked ? .launch:.tool
            b.isEnabled = !next.busy
            b.setAccessibilityLabel(next.headline+"，"+next.action)
            b.toolTip=next.note+"  ⌘8 查看定位隐私"
            b.needsDisplay=true
        }
        heading?.stringValue=next.headline
        heading?.textColor=color
        detail?.stringValue=next.note
        badge?.image=mark.image(34,color,gold)
        guardStatus?.stringValue=next == .locked ? "守护中   ·   Solo 运行时定期复查" :
            next.alert ? "待核验   ·   请检查系统定位" :
            next.busy ? "正在核验   ·   不读取位置" : "已开锁   ·   由系统设置决定"
        guardStatus?.textColor=color
        change?.title=next.action
        change?.setAccessibilityLabel(next.action)
        change?.mark=next == .locked ? .unlocked:next.alert ? .retry:.lock
        change?.isEnabled = !next.busy
        stop?.isHidden=next != .drift
    }
    @objc func show() {
        presentDetails()
        refresh()
    }
    private func presentDetails() {
        if window==nil {buildWindow()}
        if !preview { NSApp.activate();window?.makeKeyAndOrderFront(nil) }
    }
    @objc private func settings() {
        if preview{return}
        if let link=URL(string:"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocationServices"),
           NSWorkspace.shared.open(link){return}
        NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))
    }

    #if PANEL_TESTS
    func testLayout(_ value:LocationSnapshot)->NSView {
        precondition(preview)
        if window==nil { buildWindow() }
        render(value)
        window!.contentView!.layoutSubtreeIfNeeded()
        return window!.contentView!
    }
    #endif

    private func buildWindow() {
        let panel=NSWindow(contentRect:NSRect(x:0,y:0,width:542,height:370),
            styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        panel.title="MiniGate Solo · 定位隐私"
        panel.appearance=NSAppearance(named:.aqua)
        panel.isReleasedWhenClosed=false
        panel.backgroundColor=sheet
        let root=NSView(frame:NSRect(x:0,y:0,width:542,height:370))
        panel.contentView=root
        func place(_ view:NSView,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) {
            root.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:x),
                view.topAnchor.constraint(equalTo:root.topAnchor,constant:y),
                view.widthAnchor.constraint(equalToConstant:w),
                view.heightAnchor.constraint(equalToConstant:h)])
        }
        func paragraph(_ value:String,_ font:CGFloat,_ color:NSColor)->NSTextField{
            let text=NSTextField(wrappingLabelWithString:value)
            text.font = .systemFont(ofSize:font)
            text.textColor=color
            text.maximumNumberOfLines=3
            return text
        }
        let icon=NSImageView()
        let title=label("",23,.semibold)
        let status=label("",13,.medium)
        let description=paragraph("",15,ink)
        badge=icon;heading=title;guardStatus=status;detail=description
        place(icon,26,31,46,46)
        place(title,87,24,426,32)
        place(status,88,60,426,21)
        place(description,30,103,482,64)
        let inset=NSBox()
        inset.boxType = .custom;inset.fillColor=paper;inset.borderWidth=0;inset.cornerRadius=12
        place(inset,24,169,494,116)
        place(label("保护范围",14,.semibold),40,182,457,22)
        place(paragraph("地图、天气和“查找我的 Mac”等功能可能受影响。网站仍可按 IP 推测地区，旧照片和文件可能带有位置。紧急服务可能例外。",13,gray),40,211,458,66)
        let system=actionButton("系统定位设置",self,#selector(settings),.secure,150)
        let unlock=actionButton("停止守护",self,#selector(disarm),.unlocked,116)
        let button=actionButton("落锁",self,#selector(primary),.lock,128,.launch)
        place(system,28,309,150,32)
        place(unlock,249,309,116,32)
        place(button,386,309,128,32)
        change=button;stop=unlock
        window=panel
        render(state)
        panel.center()
    }
}
