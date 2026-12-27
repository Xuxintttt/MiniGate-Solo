import AppKit
import QuartzCore
import UniformTypeIdentifiers

// This is a silent animation proof. It supplies poses, never audio, and
// runs only when chosen from the menu or requested by an offline test.
enum MusicPreview {
    static let duration = 12.0
    // Silent control points for the same renderer. The middle phrase is
    // deliberately free of kicks so the response can be seen in isolation.
    static func sweep(_ t: Double) -> BowFrame {
        let x = t.truncatingRemainder(dividingBy:4.0)
        let shape = max(0,sin(.pi*min(1,x/3.67)))
        let position = -cos(1.76*x)
        return BowFrame(pressure:pow(shape,0.72),register:0.82*position,
            bend:0.89*sin(1.76*x),grain:0.4+0.5*shape,shimmer:0.5*sin(24*x),
            swell:pow(max(0,sin(.pi*min(1,x/0.83))),2),
            travel:floor(t/4)*16.0 + 8*(1-cos(.pi*min(1,x/3.67))))
    }
    static func frame(at time: Double) -> MusicFrame {
        let t = max(0,time)
        let n = Int((t+BeatClock.preparation)/0.50)
        let last = Double(n)*0.50
        let echo = (t*4).truncatingRemainder(dividingBy:1)
        let emphasis = n%4 == 0 ? 1.0 : (n%2 == 0 ? 0.78:0.54)
        let step = floor(t+BeatClock.preparation)
        let vocal = 0.49+0.31*sin(t*10+0.72)+0.23*sin(t*17)
        var frame = MusicFrame(time:t,presence:min(1,t*4,max(0,(duration-t)*2.5)),beat:n,
                          beatTime:last,strength:emphasis,accentTime:step-0.026,
                          accent:Int(step)%2 == 0 ? 1:0.64,voice:max(0,vocal),
                          shimmer:(0.21+0.76*exp(-echo*3))*(0.73+0.27*sin(t*4)),bow:sweep(t),regularity:0.93)
        if n >= 8 && n < 16 {
            frame.beat = 7
            frame.beatTime = 3.5
            frame.regularity = 0
            frame.accentTime = 2.967
        }
        return frame
    }
}

protocol PlayerInput: AnyObject {
    var onFrame: ((MusicFrame)->Void)? { get set }
    var onStatus: ((String)->Void)? { get set }
    func update(_ enabled: Bool, selected: String?)
}
@available(macOS 14.2, *)
extension PlayerListener: PlayerInput {}

// Bounded, explicitly requested numeric check. Sampling the presentation
// layer shows the last position reported by Core Animation. This still
// cannot measure light leaving the display or sound reaching a listener.
private final class MusicCheck {
    private var frames=0, inputs=0, beats=0, accents=0, bows=0, solo=0, steady=0, reports=0
    private var lastInput=MusicFrame(), lastPose=MusicFrame(), previousTarget = -1.0
    private var projected=0, matched=0, lastForecast=0, lastMatched=0
    private var intervals=[Double](), costs=[Double](), callbacks=[Double]()
    private var errors=[Double](), leads=[Double](), starts=[Double](), gaps=[Double]()
    private var modelErrors=[Double](), sampledErrors=[Double](), rates=[Double]()
    private var pairedErrors=[Double](), measuredOffset:Double?
    private var event = -10.0, model=Extremum(), sampled=Extremum()
    private var late=0, dropped=0
    private struct Extremum {
        var y=Double.infinity, when=0.0, hits=0
        mutating func check(_ value:Double?, at t:Double) {
            guard let value=value, abs(t)<0.106 else {return}
            hits+=1
            if value < y { y=value;when=t }
        }
    }
    private func flush() {
        if model.hits>=4 { modelErrors.append(model.when*1000) }
        if sampled.hits>=4 {
            sampledErrors.append(sampled.when*1000)
            if let offset=measuredOffset { pairedErrors.append((sampled.when-offset)*1000) }
        }
        measuredOffset=nil
        model=Extremum();sampled=Extremum();event = -10
    }
    private func report(_ line:String) {
        FileHandle.standardOutput.write(Data((line+"\n").utf8))
    }
    func ready(_ status:String) {
        guard reports<8 && inputs==0 else {return}
        report(status.contains("无法") ? "input unavailable":(status.contains("等待") ? "waiting for player":"player input started"))
        reports+=1
    }
    func input(_ f:MusicFrame) {
        if f.presence<=0 {lastInput=MusicFrame();return}
        inputs+=1
        if f.beat != lastInput.beat { beats+=1 }
        if f.accentTime != lastInput.accentTime { accents+=1 }
        if f.bow.pressure>0.15 {
            bows+=1
            if f.time-max(f.beatTime,f.accentTime)>0.38 {solo+=1}
        }
        lastInput=f
    }
    func pause() {
        flush();previousTarget = -1; lastForecast=0; lastMatched=0
        lastInput=MusicFrame();lastPose=MusicFrame()
    }
    func rejoin(_ clock:BeatClock) {
        // A hidden interval is never a dropped frame, a new launch or a
        // measured crest. Only compare uninterrupted presentation samples.
        previousTarget = -1
        lastForecast=clock.forecasts
        lastMatched=clock.corrections
        lastPose=MusicFrame()
        event = -10; measuredOffset=nil
        model=Extremum(); sampled=Extremum()
    }
    private func stats(_ key:String, _ xs:[Double], absolute:Bool=false) {
        if xs.isEmpty {return}
        let v=xs.sorted()
        let mid=v[(v.count-1)/2]
        let a=absolute ? v.map{abs($0)}.sorted():v
        let p95=a[Int(Double(a.count-1)*0.95)]
        let suffix=absolute ? String(format:" absMed=%.2f absP95=%.2f",a[(a.count-1)/2],p95):String(format:" p95=%.2f",p95)
        report(String(format:"%@ n=%d med=%.2f",key,xs.count,mid)+suffix)
    }
    func display(_ f:MusicFrame, clock:BeatClock, target:Double, previous:Double,
                 modelY:Double, shownY:Double?, cost:Double, begin:Double) -> Bool {
        if previousTarget>0 && target>previousTarget {
            let span=(target-previousTarget)*1000
            intervals.append(span)
            if span>25 {dropped+=1}
        }
        if begin+cost>target {late+=1}
        callbacks.append((target-begin)*1000)
        costs.append(cost*1000)
        previousTarget=target
        if clock.active { steady+=1;rates.append(Double(clock.bpm)) }
        if clock.forecasts>lastForecast {
            if event>0 {flush()}
            projected+=1
            starts.append((f.beatTime-f.time)*1000)
            if lastPose.beatTime>0 && f.beatTime>lastPose.beatTime {
                gaps.append((f.beatTime-lastPose.beatTime)*1000)
            }
            event=f.beatTime
        }
        if event>0 {
            model.check(modelY,at:f.time-event)
            sampled.check(shownY,at:previous-event)
        }
        if clock.corrections>lastMatched {
            matched+=1
            errors.append(clock.error*1000)
            leads.append(clock.measuredLead*1000)
            if event==f.beatTime { measuredOffset=clock.measuredLead }
        }
        if event>0 && previous-event>0.165 {flush()}
        lastForecast=clock.forecasts
        lastMatched=clock.corrections
        lastPose=f
        frames+=1
        if frames==1 || frames%600==0 {
            report("display=\(frames) inputs=\(inputs) events=\(beats) accents=\(accents) sustain=\(bows) awayFromAttack=\(solo)")
            report("grid=\(steady) jumps=\(projected) confirmed=\(matched) >25ms=\(dropped) deadlineMiss=\(late)")
            stats("frame ms",intervals)
            stats("draw ms",costs)
            stats("callback lead ms",callbacks)
            stats("BPM",rates)
            stats("start ms",starts)
            stats("jump spacing ms",gaps)
            stats("onset minus grid ms",errors,absolute:true)
            stats("onset minus target ms",leads,absolute:true)
            stats("model crest minus goal ms",modelErrors,absolute:true)
            stats("CA sampled crest minus goal ms",sampledErrors,absolute:true)
            stats("CA sampled crest minus matched input ms",pairedErrors,absolute:true)
        }
        return frames>=7200
    }
}

// A display link retains its target. The intermediary keeps it from
// retaining a closed window or the audio input.
private final class MusicDisplay: NSObject {
    weak var owner:MusicControl?
    @objc func advance(_ link:CADisplayLink) {owner?.display(link)}
}

// One preference shared by the application menu, status menu and right click.
// Nothing is added to the layout of the overview or to the network service.
final class MusicControl: NSObject, NSMenuDelegate {
    private weak var view: NetworkView?
    private let defaults: UserDefaults
    private let feed: PlayerInput?
    private var style: MusicStyle
    private var previous: MusicStyle = .natural
    private var status = "等待播放器出声"
    private var received = 0.0
    private var preview:Double?
    private var link:CADisplayLink?
    private var clock=BeatClock()
    private var timeline=PlaybackTimeline()
    private var motion=ConcertMotion()
    private var paint=false, lastDrawHost=0.0
    private var canDraw:Bool { enabled && paint && view?.canShowMusic == true }
    private var leadMS: Int
    private var selected: String? { defaults.string(forKey:"MusicPlayer") }
    private var enabled = false
    private var check = CommandLine.arguments.contains("--music-check") ? MusicCheck():nil

    // Having a Core Audio output open doesn't mean it's playing. Indicate a
    // single source only while the meter is receiving audible frames.
    var following: PanelPlayer? {
        guard enabled, preview == nil, style != .off, received > 0,
              MusicClock.now()-received <= 0.32 else { return nil }
        return PanelPlayer.allCases.first { $0.title == status }
    }

    init(_ view: NetworkView, defaults: UserDefaults = .standard, input: PlayerInput? = nil) {
        self.view = view
        self.defaults = defaults
        let stored = (defaults.object(forKey:"MusicLeadMS") as? Int) ?? 0
        leadMS = stored == BeatClock.immediate ? stored : max(-80,min(240,stored))
        style = (defaults.object(forKey:"MusicStyle") as? Int).flatMap(MusicStyle.init) ?? .natural
        if #available(macOS 14.2, *) { feed = input ?? PlayerListener() } else { feed = input }
        super.init()
        feed?.onFrame = { [weak self] frame in self?.receive(frame) }
        feed?.onStatus = { [weak self] message in
            guard let self = self, self.status != message else { return }
            self.status = message
            self.check?.ready(message)
        }
    }

    private func startLink() {
        guard let view = view, link == nil, canDraw else {return}
        let driver=MusicDisplay()
        driver.owner=self
        #if PANEL_TESTS
        // NSView's clock is suspended for the detached, offscreen test
        // window. Drive the same callback from its physical screen.
        guard let screen=view.window?.screen ?? NSScreen.main else { return }
        let next=screen.displayLink(target:driver,selector:#selector(MusicDisplay.advance(_:)))
        #else
        let next=view.displayLink(target:driver,selector:#selector(MusicDisplay.advance(_:)))
        #endif
        next.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:60,preferred:60)
        lastDrawHost=MusicClock.now()
        link=next
        next.add(to:.main,forMode:.common)
    }
    private func pauseDrawing() {
        guard link != nil || view?.concert != nil else { return }
        link?.invalidate()
        link=nil
        view?.parkMusic()
        check?.rejoin(clock)
    }
    private func stopSession() {
        pauseDrawing()
        received=0
        clock=BeatClock()
        timeline=PlaybackTimeline()
        motion=ConcertMotion()
        check?.pause()
        view?.silence()
    }
    private func resumeDrawing(at now:Double) {
        guard canDraw, link==nil, let v=view else {return}
        if let start=preview {
            v.perform(MusicPreview.frame(at:max(0.01,now-start)),style:style == .off ? .natural:style,motion:motion)
        } else {
            guard received>0, now-received<=0.22, style != .off else {return}
            let pose=clock.advance(timeline.sample(at:now),leadMS:leadMS)
            check?.rejoin(clock)
            v.perform(pose,style:style,motion:motion)
        }
        startLink()
    }
    private func receive(_ frame:MusicFrame) {
        guard enabled, preview==nil, style != .off, let v=view else {return}
        guard frame.presence>0 else {
            if received>0 || link != nil || v.concert != nil { stopSession() }
            return
        }
        let now=MusicClock.now()
        if received>0 && now-received>0.32 { stopSession() }
        received=now
        timeline.record(frame,now:received)
        check?.input(frame)
        // The view's display link can stop before AppKit delivers its
        // occlusion notification. Fall back to the same audio timestamps.
        if link != nil && received-lastDrawHost < 0.080 { return }
        let at=frame.presentation>0 ? frame.presentation:received
        let pose=clock.advance(timeline.sample(at:at),leadMS:leadMS)
        if !canDraw || link != nil {
            motion.advance(pose,style:style)
        } else {
            v.perform(pose,style:style,motion:motion)
            startLink()
        }
    }
    fileprivate func display(_ sender:CADisplayLink) {
        guard sender===link else {return}
        guard canDraw, let v=view else {pauseDrawing();return}
        let begin=CACurrentMediaTime()
        let now=MusicClock.now()
        lastDrawHost=now
        let target=sender.targetTimestamp
        let host=now+min(0.05,max(-0.004,target-begin))
        #if PANEL_TESTS
        displayCount+=1
        #endif
        if let start=preview {
            let t=host-start
            if t>=MusicPreview.duration {
                preview=nil
                reset()
            } else {v.perform(MusicPreview.frame(at:t),style:style == .off ? .natural:style,motion:motion)}
            return
        }
        if now-received > 0.22 || style == .off {stopSession();return}
        let sample=timeline.sample(at:host)
        let pose=clock.advance(sample,leadMS:leadMS)
        let prior=check == nil ? nil:v.concert?.presentedMoonY
        v.perform(pose,style:style,motion:motion)
        if let check=check, let scene=v.concert,
           check.display(pose,clock:clock,target:target,previous:timeline.time(at:now+sender.timestamp-begin),
                modelY:scene.moonY,shownY:prior,cost:CACurrentMediaTime()-begin,begin:begin) {
            self.check=nil
        }
    }
    deinit { link?.invalidate() }
    #if PANEL_TESTS
    private(set) var displayCount=0
    var runningDisplayLink:Bool { link != nil }
    var beatClock:BeatClock { clock }
    var animationTime:Double { motion.previous }
    var strokePhase:Double { motion.travel }
    var tracking:Bool { enabled && style != .off && preview == nil }
    func sampleForTest(_ time:Double) {
        guard link != nil, preview==nil else {return}
        let pose=clock.advance(timeline.sample(at:time),leadMS:leadMS)
        view?.perform(pose,style:style,motion:motion)
    }
    #endif

    func menu() -> NSMenu {
        let m = NSMenu(title:"音乐律动")
        m.autoenablesItems = false
        m.delegate = self
        menuNeedsUpdate(m)
        return m
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func item(_ title: String, action: Selector?) -> NSMenuItem {
            let result = m.addItem(withTitle:title,action:action,keyEquivalent:"")
            result.target = self
            result.isEnabled = action != nil
            return result
        }
        let detail: String
        if preview != nil { detail = "无声预览中" }
        else if feed == nil { detail = "跟随播放需要 macOS 14.2 或更高版本" }
        else if style == .off { detail = "已关闭" }
        else if !enabled { detail = "窗口打开且允许动态效果时启用" }
        else if !canDraw && received>0 { detail = "后台跟随 · " + status }
        else if view?.concert != nil { detail = "跟随 · " + status }
        else { detail = status }
        _ = item(detail,action:nil)
        m.addItem(.separator())
        for choice in MusicStyle.allCases {
            let entry = item(choice.name,action:#selector(choose(_:)))
            entry.state = style == choice ? .on:.off
            entry.tag = choice.rawValue
        }
        let timing = NSMenu(title:"节拍对齐")
        timing.autoenablesItems = false
        let phase = leadMS == BeatClock.immediate ? "实声跟随" : (clock.active ? "主拍 \(clock.bpm) BPM · 约 \(Int((clock.period*1000).rounded())) 毫秒一拍" : "等待稳定主拍 · 轻摇")
        let indicator = timing.addItem(withTitle:phase,action:nil,keyEquivalent:"")
        indicator.isEnabled = false
        timing.addItem(.separator())
        for ms in [BeatClock.immediate,-80,-40,-20,0,20,40,80,120,160,200,240] {
            let name: String
            switch ms {
            case BeatClock.immediate: name = "仅跟随实声"
            case 0: name = "提前 160 毫秒起势，峰值对齐鼓点"
            case ..<0: name = "峰值延后 \(-ms) 毫秒"
            default: name = "峰值提前 \(ms) 毫秒"
            }
            let entry = timing.addItem(withTitle:name,action:#selector(adjust(_:)),keyEquivalent:"")
            entry.target = self
            entry.tag = ms
            entry.state = ms == leadMS ? .on:.off
        }
        let timingItem = item("节拍对齐",action:nil)
        timingItem.isEnabled = true
        timingItem.submenu = timing
        m.addItem(.separator())
        let automatic = item("自动识别常用播放器",action:#selector(automatic))
        automatic.state = selected == nil ? .on:.off
        let name = defaults.string(forKey:"MusicPlayerLabel") ?? "播放器"
        let custom = item(selected == nil ? "指定其他播放器…" : "仅跟随「"+name+"」…",action:#selector(pick))
        custom.state = selected != nil ? .on:.off
        m.addItem(.separator())
        item(preview == nil ? "无声预览 12 秒" : "停止预览",action:#selector(demonstrate))
            .isEnabled = view?.canShowMusic == true
        _ = item("权限与重试…",action:#selector(access))
    }

    // Called from the existing display lifecycle and status refresh. The
    // watchdog also handles an audio device that suddenly stops callbacks.
    func update(_ visible: Bool, tracking:Bool? = nil) {
        enabled = tracking ?? visible
        paint = visible
        let now=MusicClock.now()
        if let start=preview, !enabled || now-start>=MusicPreview.duration {
            preview=nil
            stopSession()
        }
        let watch = enabled && style != .off && preview == nil
        if preview == nil && (!watch || now-received > 0.32) &&
           (received>0 || link != nil || view?.concert != nil) { stopSession() }
        if canDraw {resumeDrawing(at:now)} else {pauseDrawing()}
        feed?.update(watch,selected:selected)
    }
    private func reset() {
        stopSession()
        feed?.update(false,selected:selected)
        status = "等待播放器出声"
        update(paint,tracking:enabled)
    }
    @objc func toggle() { setStyle(style == .off ? previous : .off) }
    @objc private func adjust(_ sender: NSMenuItem) {
        if sender.tag == BeatClock.immediate || leadMS == BeatClock.immediate { clock = BeatClock() }
        leadMS = sender.tag
        defaults.set(leadMS,forKey:"MusicLeadMS")
    }
    @objc private func choose(_ sender: NSMenuItem) {
        guard let choice = MusicStyle(rawValue:sender.tag) else { return }
        setStyle(choice)
    }
    private func setStyle(_ choice: MusicStyle) {
        if style != .off { previous = style }
        style = choice
        defaults.set(choice.rawValue,forKey:"MusicStyle")
        if style == .off && preview != nil { preview = nil; stopSession() }
        update(paint,tracking:enabled)
    }
    @objc private func automatic() {
        defaults.removeObject(forKey:"MusicPlayer")
        defaults.removeObject(forKey:"MusicPlayerLabel")
        reset()
    }
    @objc private func pick() {
        let dialog = NSOpenPanel()
        dialog.message = "选择一个播放器。将仅分析该应用及其播放辅助进程的声音。选择浏览器会包含其中其他标签页的声音。"
        dialog.prompt = "仅跟随此应用"
        dialog.directoryURL = URL(fileURLWithPath:"/Applications")
        dialog.allowedContentTypes = [.applicationBundle]
        dialog.allowsMultipleSelection = false
        guard dialog.runModal() == .OK, let url = dialog.url,
              let id = Bundle(url:url)?.bundleIdentifier, !id.isEmpty else { return }
        defaults.set(id,forKey:"MusicPlayer")
        defaults.set(url.deletingPathExtension().lastPathComponent,forKey:"MusicPlayerLabel")
        reset()
    }
    @objc private func access() {
        let alert = NSAlert()
        alert.messageText = "跟随播放器的声音"
        alert.informativeText = "自动识别网易云音乐、音乐、QQ 音乐、Spotify 等。面板打开时，在本机分析所选播放器的声音。切到连接检查、其他应用或最小化时继续跟拍。关窗口或按 ⌘4 关闭律动即可停止。不使用麦克风，不保存或上传音频。\n\n播放时若图画没有反应，请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许 MiniGate Solo 录制系统音频，再回到这里重试。无需为此断开网络。"
        alert.addButton(withTitle:"重试")
        alert.addButton(withTitle:"知道了")
        if alert.runModal() == .alertFirstButtonReturn { reset() }
    }
    @objc func demonstrate() {
        if preview != nil {
            preview=nil
            reset()
            return
        }
        guard canDraw else {return}
        feed?.update(false,selected:selected)
        stopSession()
        preview=MusicClock.now()
        resumeDrawing(at:MusicClock.now())
    }
}
