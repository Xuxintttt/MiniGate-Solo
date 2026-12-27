import AppKit
import Metal
import QuartzCore

// Shared timing for the live panel and the offline preview.
private func ease(_ t:CGFloat,_ start:CGFloat,_ end:CGFloat)->CGFloat {
    let x=max(0,min(1,(t-start)/(end-start)))
    return x*x*x*(x*(6*x-15)+10)
}

struct DawnScore {
    static let lead:CGFloat=1
    // Start of the residual wind, last landing, and the sole native handoff.
    static let coda=SIMD4<Float>(4.34,5.47,5.51,6.035)
    static let duration:CGFloat=6.075
    static let greeting:Double=3.87
    static let artwork:Double=2.12
    // Wall seconds, original fluid phase, instantaneous playback rate.
    // Cubic Hermite segments preserve velocity at the hand-off. From 1.65s
    // onwards the approved cloud and all arrivals run at native speed.
    private static let cues:[(CGFloat,CGFloat,CGFloat)]=[
        (0,0,0.052),(0.38,0.032,0.116),(0.75,0.092,0.231),
        (1.08,0.204,0.465),(1.39,0.415,0.816),
        (1.65,0.65,1)
    ]
    static func phase(_ seconds:CGFloat)->CGFloat {
        guard seconds>0 else{return 0}
        guard seconds<1.65 else{return seconds-lead}
        for j in 1..<cues.count where seconds<=cues[j].0 {
            let (a,x,u)=cues[j-1],(b,y,v)=cues[j]
            let dt=b-a, q=(seconds-a)/dt, f=1-q
            return x+(y-x)*q*q*(3-2*q)+dt*q*f*(u*f-v*q)
        }
        return seconds-lead
    }
}

// The foundation is drawn from our own existing layer tree at layout time.
// This samples neither the desktop nor any other application's windows.
@MainActor private func materialImage(_ host:NSView)->CGImage? {
    let bounds=host.bounds
    let factor=min(1.5,1760/max(bounds.width,bounds.height))
    let w=Int((bounds.width*factor).rounded()),h=Int((bounds.height*factor).rounded())
    guard let root=host.layer,w>0,h>0,
          let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                          space:CGColorSpace(name:CGColorSpace.sRGB)!,
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
    c.translateBy(x:0,y:CGFloat(h))
    c.scaleBy(x:CGFloat(w)/bounds.width,y:-CGFloat(h)/bounds.height)
    root.render(in:c)
    return c.makeImage()
}

// The same route describes a live AppKit component and the pigment that
// precedes it. The six groups are the sky, network, title, tabs, text and tools.
struct DawnArrival {
    let kind:Int
    let index:Int
    let rect:CGRect
    let bounds:CGRect
    // Keep the actual widgets invisible until the second pass has ended.
    // The front layer stays opaque during the whole pointillist stage.
    func pose(_ t:CGFloat)->(CGPoint,Pose,CGFloat) {
        let alpha=ease(t+Double(DawnScore.lead),5.34,5.51)
        return (CGPoint(x:rect.midX,y:rect.midY),Pose(),alpha)
    }
    func reveal(_ t:CGFloat)->CGFloat {1.16}
}

private final class SkipOpening:NSView {
    weak var scene:Dawn?
    override func mouseDown(with event:NSEvent){scene?.cancel()}
}
// The transparent, borderless flight exists only for the journey between
// the icon and the window. It never samples the desktop or Finder.
private final class FlightView:NSView {
    weak var owner:Dawn?
    private let picture=CALayer()
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        picture.frame=bounds
        picture.contentsGravity = .resize
        layer?.addSublayer(picture)
    }
    required init?(coder:NSCoder){fatalError()}
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool {true}
    override func mouseDown(with event:NSEvent){owner?.cancel()}
    func present(_ image:CGImage) {picture.contents=image}
}

private struct FlightPath {
    var surface, panel:CGSize
    var inset, offset:CGPoint
    var iconRatio:Double

    func draw(_ engine:NebulaEngine,at t:Double,live:MTLTexture?=nil) throws -> CGImage {
        try engine.snapshot(size:surface,time:t,offset:offset,inset:inset,panel:panel,iconRatio:iconRatio,live:live)
    }
}

final class Dawn:NSView {
    var onFinish:(()->Void)?
    override var isFlipped:Bool {true}
    private var origin:CFTimeInterval=0
    private var finished=false
    private var components=[CALayer]()
    private var preparedGrains=0
    private weak var companion:PrincePlayer?
    private let skip=SkipOpening(frame:.zero)
    private weak var panelWindow:NSWindow?
    private var flight:NSPanel?
    private var path:FlightPath?
    private let gas=CALayer()
    private var engine:NebulaEngine?
    private var art:LivePigment?
    private(set) var liveFrames=0
    #if DAWN_PROFILING
    private var liveCosts=[Double]()
    #endif
    private let worker=DispatchQueue(label:"MiniGate.Dawn.draw",qos:.userInteractive)
    private var link:CADisplayLink?
    private var end:Timer?
    private var fallback:Timer?
    private var inProgress=false
    private var replay=false
    private var lastTick=0.0
    private(set) var framesRendered=0
    #if DAWN_PROFILING
    private var durations=[Double](), gpu=[Double](), lastShown=0.0
    #endif
    var isFlying:Bool {flight != nil}

    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        layer?.masksToBounds=true
        gas.frame=bounds
        gas.contentsGravity = .resize
        layer?.addSublayer(gas)
    }
    required init?(coder:NSCoder){fatalError()}
    override func hitTest(_ point:NSPoint)->NSView? {nil}

    private func endFlight() {
        if let overlay=flight {
            flight=nil
            overlay.orderOut(nil)
            overlay.contentView=nil
            overlay.close()
        }
    }
    private func stopCloud() {
        #if DAWN_PROFILING
        if durations.count>6 {
            let sorted=durations.sorted()
            if let g=engine?.activeGPU.sorted(),g.count>10 {
                print("active grain frames",g.count,"GPU mean",g.reduce(0,+)/Double(g.count),"P95",g[g.count*95/100],"max",g.last!)
            }
            print("first pass fraction",engine?.firstPassFraction ?? 0, "reserve cells",engine?.heldCells ?? 0)
            print("paint particles",preparedGrains,"grain buffer + scratch MiB",engine?.grainMB ?? 0,
                  "sampled device allocation MiB",engine?.allocatedMB ?? 0)
            print("frames",framesRendered,"first ms",durations.first!,"largest gap",sorted.last!,
                  "p95",sorted[sorted.count*95/100],"GPU ms mean",gpu.reduce(0,+)/Double(gpu.count),
                  "GPU p95",gpu.sorted()[gpu.count*95/100],"over 25ms",durations.filter{$0>25}.count,
                  "last size",engine?.lastSize ?? .zero)
            durations.removeAll()
        }
        #endif
        #if DAWN_PROFILING
        let times=liveCosts.sorted()
        if times.count>4 {print("Live source",times.count,"frames, ms p50",times[times.count/2],"p95",times[times.count*95/100],"max",times.last!)}
        #endif
        art?.invalidate()
        art=nil
        link?.invalidate()
        link=nil
        fallback?.invalidate()
        fallback=nil
        engine=nil
        path=nil
        gas.contents=nil
        endFlight()
    }
    func cancel() {
        guard !finished else{return}
        finished=true
        end?.invalidate()
        end=nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        companion?.commitLanding()
        companion=nil
        stopCloud()
        for part in components {part.removeAnimation(forKey:"arrive")}
        components.removeAll()
        skip.removeFromSuperview()
        removeFromSuperview()
        panelWindow?.alphaValue=1
        panelWindow=nil
        CATransaction.commit()
        let complete=onFinish
        onFinish=nil
        complete?()
    }

    // Resolve one desktop layout record once. Replays start at the live
    // toolbar icon and do not perform any desktop lookup.
    private func prepare(_ host:NSView,_ live:[(NSView,DawnArrival)],_ start:CGPoint?) throws -> CGImage {
        guard let win=host.window,bounds.width>0,bounds.height>0 else {throw CocoaError(.coderInvalidValue)}
        panelWindow=win
        replay=start==nil
        let rect=win.convertToScreen(host.convert(host.bounds,to:nil))
        let logo=live.first{$0.1.kind==2 && $0.1.index==0}?.0
        let badge=logo.map {win.convertToScreen($0.convert($0.bounds,to:nil))}
        let screen=win.screen ?? NSScreen.main
        let desktop=start.map{DesktopIconOrigin.resolve(fallback:$0)}
        #if DAWN_PROFILING
        if let d=desktop { print("desktop record",d.exact,"icon side",d.side) }
        #endif
        var anchor=desktop?.point ?? CGPoint(x:badge?.midX ?? rect.midX,y:badge?.midY ?? rect.midY)
        if let visible=screen?.frame,rect.intersects(visible) {
            // Keyboard launch, screen switch or a pointer on a different display.
            if !visible.contains(anchor) {anchor=CGPoint(x:rect.midX,y:rect.midY)}
        } else {anchor=CGPoint(x:rect.midX,y:rect.midY)}
        let side:CGFloat=replay ? min(badge?.width ?? 40,badge?.height ?? 40) : (desktop?.side ?? 64)
        let source=CGRect(x:anchor.x-side,y:anchor.y-side,width:2*side,height:2*side)
        var box=rect.insetBy(dx:-rect.width*0.19,dy:-rect.height*0.22).union(source)
        if let visible=screen?.frame,rect.intersects(visible) {
            box=box.intersection(visible).union(rect)
        }
        box=box.integral
        let dst=CGPoint(x:rect.minX-box.minX,y:box.maxY-rect.maxY)
        let offset=CGPoint(x:(anchor.x-rect.midX)/rect.width,y:(rect.midY-anchor.y)/rect.height)
        let scale=min(1.32,1420/max(box.width,box.height),sqrt(1_420_000/(box.width*box.height)))
        let path=FlightPath(surface:CGSize(width:box.width*scale,height:box.height*scale),
                            panel:CGSize(width:rect.width*scale,height:rect.height*scale),
                            inset:CGPoint(x:dst.x*scale,y:dst.y*scale),offset:offset,iconRatio:side/rect.width)
        var ideal=NSRect(x:0,y:0,width:512,height:512)
        let icon=Bundle.main.url(forResource:"AppIcon",withExtension:"icns")
            .flatMap {NSImage(contentsOf:$0)}?.cgImage(forProposedRect:&ideal,context:nil,hints:nil)
        let renderer=try NebulaEngine(icon:icon,adaptive:true)
        if let actor=host.subviews.compactMap({$0 as? PrincePlayer}).first,
           actor.prepareLanding(seconds:Double(DawnScore.duration)) {companion=actor}
        let page:CGImage?
        if let actor=companion {
            page=actor.withLanding {materialImage(host)}
        } else {page=materialImage(host)}
        renderer.bind(live.map{$0.1},canvas:page,figure:companion?.openingFigure)
        let frame=try path.draw(renderer,at:0)
        preparedGrains=renderer.pigmentCount
        guard preparedGrains>0 else{throw CocoaError(.coderInvalidValue)}
        self.path=path
        engine=renderer
        art=renderer.liveSource(host,ignoring:self)
        _=art?.paint(time:0,at:CACurrentMediaTime())
        let overlay=NSPanel(contentRect:box,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        overlay.isReleasedWhenClosed=false
        overlay.isOpaque=false
        overlay.backgroundColor = .clear
        overlay.level=win.level
        overlay.hasShadow=false
        overlay.isFloatingPanel=false
        overlay.hidesOnDeactivate=false
        overlay.animationBehavior = .none
        overlay.isMovable=false
        overlay.isExcludedFromWindowsMenu=true
        overlay.collectionBehavior=[.transient,.ignoresCycle]
        let surface=FlightView(frame:CGRect(origin:.zero,size:box.size))
        surface.owner=self
        overlay.contentView=surface
        flight=overlay
        // The same projected image is placed above the real controls at
        // handoff. The extra margin is clipped by the panel, never rescaled.
        gas.frame=CGRect(x:-dst.x,y:-dst.y,width:box.width,height:box.height)
        return frame
    }

    private func show(_ image:CGImage,at t:Double) {
        guard !finished,engine != nil else{return}
        #if DAWN_PROFILING
        let mark=CACurrentMediaTime()
        if framesRendered>0 {
            let dt=(mark-lastShown)*1000
            if dt>25 {print("long interval",dt,"at",t)}
            durations.append(dt)
            gpu.append(engine?.gpuMilliseconds ?? 0)
        }
        lastShown=mark
        #endif
        framesRendered+=1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let overlay=flight {
            (overlay.contentView as? FlightView)?.present(image)
            if t==0,let win=panelWindow {
                overlay.order(.above,relativeTo:win.windowNumber)
            }
            let old=replay ? 1-ease(t,0.10,0.94):0
            panelWindow?.alphaValue=max(old,ease(DawnScore.phase(t),1.62,1.91))
        }
        if DawnScore.phase(t)>=1.57 {
            companion?.mountLanding()
            gas.contents=image
        }
        if DawnScore.phase(t)>=1.91 {endFlight()}
        CATransaction.commit()
    }
    @objc private func tick(_ sender:CADisplayLink) {
        let now=CACurrentMediaTime()
        lastTick=now
        render(at:min(now+1.0/60,max(now,sender.targetTimestamp))-origin)
    }
    private func render(at t:Double) {
        guard !finished, let workerEngine=engine,let path=path else{return}
        // Keep handoff on the AppKit timeline even when a GPU frame is late.
        if DawnScore.phase(t)>=1.99 && flight != nil {
            guard gas.contents != nil else {cancel();return}
            panelWindow?.alphaValue=1
            endFlight()
        }
        if t>=DawnScore.duration-0.02 {
            companion?.followOpening(t)
            cancel()
            return
        }
        guard !inProgress,t>0 else{return}
        inProgress=true
        let live:MTLTexture?
        if t>=DawnScore.artwork {
            let began=CACurrentMediaTime()
            companion?.followOpening(t)
            if let art=art,art.paint(time:t,at:began) {
                live=art.texture; liveFrames+=1
            } else {
                live=nil
            }
            #if DAWN_PROFILING
            liveCosts.append(1000*(CACurrentMediaTime()-began))
            #endif
        } else {live=nil}
        // Back pressure is one job. Never queue catch-up frames or perform
        // GPU waits on the UI thread once the first frame has been prepared.
        worker.async { [weak self] in
            let frame=autoreleasepool {try? path.draw(workerEngine,at:t,live:live)}
            RunLoop.main.perform(inModes:[.common]) { [weak self] in
                guard let self=self,!self.finished,self.engine != nil else{return}
                self.inProgress=false
                guard let image=frame else {self.cancel();return}
                self.show(image,at:t)
            }
        }
    }
    private func startClock() {
        let display=(panelWindow?.screen ?? NSScreen.main)?.displayLink(target:self,selector:#selector(tick(_:)))
        display?.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:60,preferred:60)
        display?.add(to:.main,forMode:.common)
        link=display
        lastTick=origin
        // Guarantee restoration even if display callbacks are suspended.
        let recovery=Timer(timeInterval:1.0/30,repeats:true){[weak self] _ in
            guard let self=self else{return}
            let now=CACurrentMediaTime()
            if now-self.lastTick>0.10 {self.render(at:now-self.origin)}
        }
        fallback=recovery
        RunLoop.main.add(recovery,forMode:.common)
    }
    func start(_ live:[(NSView,DawnArrival)],launchPoint:CGPoint?=nil) {
        guard !finished,origin==0 else{return}
        guard let host=superview else{cancel();return}
        // Finish AppKit's first layout and raster pass while the real
        // window is still transparent, before the opening clock starts.
        host.layoutSubtreeIfNeeded()
        host.window?.display()
        CATransaction.flush()
        // A single front layer handles the handoff; the controls keep
        // their own live display links underneath the travelling pigment.
        if host.subviews.last !== self {host.addSubview(self,positioned:.above,relativeTo:nil)}
        let first:CGImage
        do {first=try prepare(host,live,launchPoint)}
        catch {cancel();return}
        skip.frame=host.bounds;skip.scene=self
        host.addSubview(skip,positioned:.above,relativeTo:nil)
        let length=Double(DawnScore.duration)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var tracks=[(CALayer,CAAnimation)]()
        let n=Int(ceil(length*48))
        func animation(_ path:String,_ values:[Any])->CAKeyframeAnimation {
            let a=CAKeyframeAnimation(keyPath:path)
            a.values=values
            a.duration=length
            a.calculationMode = .linear
            a.fillMode = .backwards
            return a
        }
        func tween(_ l:CALayer,_ matrices:[NSValue],_ alpha:[NSNumber]) {
            let group=CAAnimationGroup()
            group.animations=[animation("opacity",alpha)]
            if !matrices.isEmpty {group.animations?.append(animation("transform",matrices))}
            group.duration=length
            group.timingFunction=CAMediaTimingFunction(name:.linear)
            group.fillMode = .backwards
            tracks.append((l,group))
        }
        host.layoutSubtreeIfNeeded()
        for (view,part) in live {
            guard let l=view.layer,let parent=view.superview else{continue}
            components.append(l)
            let direction:CGFloat=parent.isFlipped ? 1:-1
            let ax=view.bounds.width*(0.5-l.anchorPoint.x)
            let ay=view.bounds.height*(0.5-l.anchorPoint.y)
            var matrices=[NSValue](),alpha=[NSNumber]()
            for k in 0...n {
                let t=DawnScore.phase(CGFloat(k)*DawnScore.duration/CGFloat(n))
                let (center,pose,opacity)=replay && t<0.19
                    ? (CGPoint(x:part.rect.midX,y:part.rect.midY),Pose(),CGFloat(1))
                    : part.pose(t)
                var m=pose
                m.x=center.x-part.rect.midX
                m.y=(center.y-part.rect.midY)*direction
                m.angle*=direction
                matrices.append(NSValue(caTransform3D:m.matrix(ax,ay)))
                alpha.append(NSNumber(value:Double(opacity)))
            }
            tween(l,matrices,alpha)
        }
        show(first,at:0)
        origin=CACurrentMediaTime()
        for (l,group) in tracks {
            group.beginTime=l.convertTime(origin,from:nil)
            l.add(group,forKey:components.contains(l) ? "arrive":"dawn")
        }
        CATransaction.commit()
        let end=Timer(timeInterval:length+0.04,repeats:false){[weak self] _ in self?.cancel()}
        self.end=end
        RunLoop.main.add(end,forMode:.common)
        startClock()
    }
}

import Darwin

// One read at launch. No directory listing, Finder events, or cached coordinates.
@MainActor enum DesktopIconOrigin {
    private static let limit=4*1024*1024

    static func resolve(fallback:CGPoint) -> (point:CGPoint,side:CGFloat,exact:Bool) {
        let settings=UserDefaults(suiteName:"com.apple.finder")?.dictionary(forKey:"DesktopViewSettings")
        let options=settings?["IconViewSettings"] as? [String:Any]
        let value=(options?["iconSize"] as? NSNumber)?.doubleValue ?? 64
        let side:CGFloat=value.isFinite && (16...256).contains(value) ? CGFloat(value):64
        let screens=NSScreen.screens
        let name=Bundle.main.bundleURL.lastPathComponent
        guard screens.count==1,let screen=screens.first?.frame,name.hasSuffix(".app"),
              let desktop=FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first,
              let bytes=layout(in:desktop,name:name),
              let point=record(name:name,data:bytes,screen:screen),
              screen.contains(CGRect(x:point.x-side/2,y:point.y-side/2,width:side,height:side))
        else {return (fallback,side,false)}
        return (point,side,true)
    }

    private static func layout(in desktop:URL,name:String) -> Data? {
        let dir=desktop.withUnsafeFileSystemRepresentation { ptr -> Int32 in
            guard let ptr=ptr else{return -1}
            return Darwin.open(ptr,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        }
        guard dir>=0 else{return nil}
        defer {_=Darwin.close(dir)}
        // Ignore stale records for removed icons. A Finder alias is a regular
        // file. Never open the desktop item or follow a file-system symlink.
        var item=stat()
        guard name.withCString({Darwin.fstatat(dir,$0,&item,AT_SYMLINK_NOFOLLOW)})==0 else{return nil}
        let kind=item.st_mode & mode_t(S_IFMT)
        guard kind==mode_t(S_IFREG) || kind==mode_t(S_IFDIR) else{return nil}
        let fd=Darwin.openat(dir,".DS_Store",O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{return nil}
        defer {_=Darwin.close(fd)}
        var before=stat()
        guard Darwin.fstat(fd,&before)==0,
              before.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),
              before.st_uid==geteuid(),before.st_nlink==1,
              before.st_size>=8,before.st_size<=off_t(limit) else{return nil}
        let size=Int(before.st_size)
        var bytes=Data(count:size)
        let complete=bytes.withUnsafeMutableBytes { (buf:UnsafeMutableRawBufferPointer) -> Bool in
            guard let start=buf.baseAddress else{return false}
            var offset=0
            while offset<size {
                let got=Darwin.read(fd,start.advanced(by:offset),size-offset)
                if got<0 && errno==EINTR {continue}
                guard got>0 else{return false}
                offset+=got
            }
            return true
        }
        // Reject a concurrent Finder write or rename instead of consuming a
        // mixture of layouts. Check the name again relative to the same dir.
        var after=stat()
        guard complete,Darwin.fstatat(dir,".DS_Store",&after,AT_SYMLINK_NOFOLLOW)==0,
              before.st_dev==after.st_dev,before.st_ino==after.st_ino,
              before.st_size==after.st_size,
              before.st_mtimespec.tv_sec==after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec==after.st_mtimespec.tv_nsec else{return nil}
        return bytes
    }

    // Accept the observed Bud1 desktop layout only. The Finder record uses
    // a UTF-16 code-unit count and big-endian, case-sensitive on-disk bytes.
    static func record(name:String,data:Data,screen:CGRect) -> CGPoint? {
        guard (1...255).contains(name.utf16.count),!name.contains("/"),!name.utf8.contains(0),
              data.count<=limit,data.starts(with:[0,0,0,1,0x42,0x75,0x64,0x31] as [UInt8]),
              screen.width.isFinite,screen.height.isFinite,screen.width>0,screen.height>0,
              screen.minX.isFinite,screen.maxY.isFinite else{return nil}
        var key=Data([0,0,0,UInt8(name.utf16.count)])
        for u in name.utf16 {
            key.append(UInt8(u>>8));key.append(UInt8(truncatingIfNeeded:u))
        }
        key.append(contentsOf:"dilcblob".utf8)
        func word(_ i:Int)->UInt32 {
            let top=(UInt32(data[i])<<24) | (UInt32(data[i+1])<<16)
            return top | (UInt32(data[i+2])<<8) | UInt32(data[i+3])
        }
        var cursor=data.startIndex+8
        var result:CGPoint?
        while cursor<data.endIndex,
              let hit=data.range(of:key,options:[],in:cursor..<data.endIndex) {
            let length=hit.upperBound
            guard data.endIndex-length>=36,word(length)==32 else{return nil}
            let payload=length+4
            let dx=CGFloat(Int32(bitPattern:word(payload+8)))
            let dy=CGFloat(Int32(bitPattern:word(payload+12)))
            let left=dx<0 ? screen.width+dx:dx
            let top=dy<0 ? screen.height+dy:dy
            // Independent normalized coordinates, truncated to 1/100000,
            // reject stale offsets when the screen dimensions have changed.
            guard left>0,left<screen.width,top>0,top<screen.height,
                  abs(left*100000/screen.width-CGFloat(word(payload+16)))<=1.000001,
                  abs(top*100000/screen.height-CGFloat(word(payload+20)))<=1.000001
            else{return nil}
            let point=CGPoint(x:screen.minX+left,y:screen.maxY-top)
            if let result=result,result != point {return nil}
            result=point
            cursor=payload+32
        }
        return result
    }
}
