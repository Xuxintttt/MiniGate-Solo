import AppKit

// A small perforated concert ticket, drawn with the panel's paper and inks.
// The entire ticket is one native button, including the action on the stub.
final class PlayerTicket: NSButton {
    enum State: String {
        case checking = "查找中", missing = "未安装", ready = "打开"
        case running = "退出", opening = "打开中", quitting = "退出中"
    }
    let player: PanelPlayer
    private(set) var phase: State = .checking
    private(set) var following = false
    private var hover = false
    private var tracking: NSTrackingArea?

    init(_ player: PanelPlayer) {
        self.player = player
        super.init(frame:.zero)
        title = ""
        isBordered = false
        focusRingType = .exterior
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant:157).isActive = true
        heightAnchor.constraint(equalToConstant:38).isActive = true
        display(.checking,following:false)
    }
    required init?(coder:NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event:NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event:NSEvent) { hover = false; needsDisplay = true }
    override func drawFocusRingMask() { rounded(bounds.insetBy(dx:2,dy:3),8,.black) }
    override var focusRingMaskBounds:NSRect { bounds }

    func display(_ state: State, following active: Bool) {
        let playing = active && state == .running
        guard title.isEmpty || state != phase || playing != following else { return }
        phase = state
        following = playing
        title = player.title + " · " + state.rawValue
        isEnabled = state == .ready || state == .running
        let description: String
        switch state {
        case .missing: description = "尚未安装" + player.title + "。装好 Mac 版后，这张票就能用了。"
        case .ready: description = "打开" + player.title + "，让画里的小船跟着旋律摇。"
        case .running:
            description = (playing ? "正在跟随节拍。" : "播放器已打开。") +
                "点此退出" + player.title + "，包括后台进程。未完成的下载可能中断。"
        default: description = title
        }
        toolTip = description
        setAccessibilityLabel(title + (playing ? "，正在跟拍" : ""))
        setAccessibilityHelp(description)
        needsDisplay = true
    }

    override func draw(_ rect:NSRect) {
        let cloud = player == .netease
        let grayTicket = phase == .running || phase == .quitting
        let muted = phase == .missing || phase == .checking
        let hot = isEnabled && hover, down = isEnabled && isHighlighted
        let edge = hot || down ? ink : (grayTicket ? pigment(0x9699A4) : (muted ? thread : pigment(cloud ? 0xBD827C:0x659D8B)))
        let dye = pigment(cloud ? 0xCC4C4B:0x167963)
        let base = grayTicket ? pigment(0xDFE0E4) : (muted ? pigment(0xF4F0E6) : pigment(cloud ? 0xFFDFD4:0xD2F0DF))
        let face = muted ? gray : ink
        let r = bounds.insetBy(dx:2,dy:3).offsetBy(dx:0,dy:down ? 1 : -0.5)
        let split = r.maxX-46
        let y = r.midY
        if !down && isEnabled {
            rounded(r.offsetBy(dx:0,dy:1.6),8,hot ? ink : edge)
        }
        rounded(r,8,base,edge,hot ? 1.4:1)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect:r,xRadius:8,yRadius:8).addClip()
        (hot ? pigment(0xFFF0BA) : sheet.withAlphaComponent(grayTicket ? 0.28:0.47)).setFill()
        NSRect(x:split,y:r.minY,width:46,height:r.height).fill()
        paperGrain(r,0.26)
        NSGraphicsContext.restoreGraphicsState()
        for i in -2...2 {
            let top = y+CGFloat(i)*4-0.75
            trace(edge,0.95,split,top,[split,top+1.5])
        }
        for point in [r.minY-0.4,r.maxY+0.4] {
            dot(edge,split,point,2.8)
            dot(paper,split,point,1.9)
        }

        // A label, concentric grooves and two glints on the vinyl. The small
        // gold equalizer only appears after audio actually reaches the meter.
        onCanvas(19,y) {
            let vinyl = muted ? pigment(0x878491) : ink
            dot(vinyl,0,0,10.8)
            for radius:CGFloat in [7.2,9.1] {
                let groove = NSBezierPath()
                groove.appendArc(withCenter:.zero,radius:radius,startAngle:186,endAngle:243)
                groove.move(to:NSPoint(x:radius,y:0))
                groove.appendArc(withCenter:.zero,radius:radius,startAngle:0,endAngle:51)
                groove.lineWidth = 0.75
                sheet.withAlphaComponent(0.55).setStroke()
                groove.stroke()
            }
            if following {
                for (i,half) in [2.0,4.3,2.8].enumerated() {
                    let x = CGFloat(i-1)*3
                    trace(gold,1.8,x,-half,[x,half])
                }
            } else {
                dot(muted ? thread : dye,0,0,5.2)
                dot(sheet,0,0,1.55)
            }
            spark(muted ? gray : (following ? amber:dye),10.2,-8.2,3.1)
            dot(muted ? thread : amber,-10,7.5,1.25)
        }
        let name = StoryWord(player.title,size:13.5,color:face)
        name.draw(x:32+(split-34-name.width)/2,y:y,offset:cloud ? 1:3)
        let action = NSAttributedString(string:phase.rawValue,attributes:[
            .font:NSFont.systemFont(ofSize:isEnabled ? 12.5:11.5,weight:.semibold),
            .foregroundColor:muted ? gray : (grayTicket ? ink : pigment(cloud ? 0x983D3B:0x116351))])
        action.draw(at:NSPoint(x:(split+(46-action.size().width)/2).rounded(),y:(y-action.size().height/2).rounded()))
    }
}
