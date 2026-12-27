import AppKit
import QuartzCore

private final class PrinceDisplay: NSObject {
    weak var player:PrincePlayer?
    @objc func tick(_ sender:CADisplayLink) { player?.advance(sender) }
}

private final class PrinceCell:CALayer {
    var pose:PrincePose?
    var limit=CGRect.zero
    override func draw(in ctx:CGContext) {
        guard let p=pose else{return}
        ctx.saveGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:true)
        if ctx.ctm.d>0 {
            ctx.translateBy(x:0,y:bounds.height)
            ctx.scaleBy(x:1,y:-1)
        }
        ctx.translateBy(x:-frame.minX,y:-frame.minY)
        ctx.clip(to:limit)
        PrinceInk.draw(p)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }
}

// One transparent, non-interactive layer across both clipped pictures.
// Only the little rectangle around the moving figure is rasterised. A single
// transaction publishes both its subpixel origin and all of the new ink.
final class PrincePlayer: NSView {
    private weak var sky:Landscape?
    private weak var chart:NSScrollView?
    private weak var network:NetworkView?
    private let tile=PrinceCell()
    private var link:CADisplayLink?
    private var tour=PrinceTour()
    private var previous=0.0, fadeIn=0.0
    private var tide=PrinceTide()
    var playing:Bool { link != nil }
    override var isFlipped:Bool { true }
    override func hitTest(_ point:NSPoint)->NSView? { nil }

    func attach(_ host:NSView, sky:Landscape, chart:NSScrollView, network:NetworkView) {
        self.sky=sky
        self.chart=chart
        self.network=network
        frame=host.bounds
        autoresizingMask=[.width,.height]
        wantsLayer=true
        setAccessibilityElement(false)
        host.addSubview(self)
        tile.isHidden=true
        layer?.addSublayer(tile)
    }
    var stage:PrinceStage? {
        guard let sky=sky,let chart=chart,let network=network,
              !chart.isHidden,network.bounds.width>300 else {return nil}
        let a=sky.convert(sky.bounds,to:self)
        let clip=chart.contentView
        let viewport=clip.convert(clip.bounds,to:self)
        let b=CGRect(origin:viewport.origin,size:CGSize(width:network.bounds.width,
                      height:RouteLayout.sky(network.bounds.height)))
        guard a.height>60,b.minY>a.maxY+12 else{return nil}
        return PrinceStage(sky:a,sea:b,floorSpace:viewport.maxY-b.maxY+max(0,clip.bounds.minY))
    }

    // One itinerary from the first gust to the first native tick. The
    // completed route is predicted before the first grain leaves the icon.
    // Only the tide responds to incoming music; it uses the same state
    // across the particle rendering and the native view.
    private struct Landing {
        let itinerary:[PrinceTour]
        let scene:PrinceStage
        let offset:CGFloat
        let seconds:Double
        let bounds:CGRect
        var last=0.0
        var route:PrinceTour
        var tide:PrinceTide
        var pose:PrincePose
        var mounted=false
    }
    private var landing:Landing?
    private var carryOpacity=false
    var planning:Bool {landing != nil}
    var openingFigure:CGRect? {landing?.bounds}
    private func coverage(_ pose:PrincePose) -> CGRect {
        let h=pose.project(pose.head)
        let rect=CGRect(x:min(h.x,pose.hip.x),y:min(h.y,pose.hip.y),
                        width:abs(h.x-pose.hip.x),height:abs(h.y-pose.hip.y))
        return rect.insetBy(dx:-19*pose.scale,dy:-18*pose.scale)
    }
    @discardableResult func prepareLanding(seconds:Double) -> Bool {
        guard let stage=stage,seconds.isFinite,seconds>0,seconds<=15 else{return false}
        if landing != nil {return true}
        link?.invalidate();link=nil;previous=0
        let n=max(1,Int(ceil(60*seconds))), offset=max(0,chart?.contentView.bounds.minY ?? 0)
        let dt=seconds/Double(n)
        var predicted=tour, response=tide
        var states=[tour], safe=CGRect.null
        states.reserveCapacity(n+1)
        for i in 1...n {
            predicted.advance(dt)
            states.append(predicted)
            let x=stage.x(predicted.glide)-stage.sea.minX
            response.follow(network?.concert?.tide(at:x) ?? PrinceTide(),dt:dt)
            if i%6==0 || i==n {
                let v=adjusted(predicted.pose(stage,response),stage:stage,offset:offset).0
                let extra=v.swim>0.05 ? 0.14*stage.sea.height:1.0
                safe=safe.union(coverage(v).insetBy(dx:-1,dy:-extra))
            }
        }
        landing=Landing(itinerary:states,scene:stage,offset:offset,seconds:seconds,bounds:safe,
                        route:tour,tide:tide,pose:tour.pose(stage,tide))
        return true
    }
    func followOpening(_ seconds:Double) {
        guard var f=landing,seconds.isFinite else{return}
        let next=max(f.last,min(f.seconds,seconds))
        if next==f.last && f.mounted {return}
        let count=f.itinerary.count-1
        let step=f.seconds/Double(count)
        let i=min(count,Int(next/step))
        var current=f.itinerary[i]
        current.advance(max(0,next-Double(i)*step))
        let x=f.scene.x(current.glide)-f.scene.sea.minX
        f.tide.follow(network?.concert?.tide(at:x) ?? PrinceTide(),dt:next-f.last)
        f.pose=current.pose(f.scene,f.tide)
        f.route=current
        f.last=next;f.mounted=true
        landing=f
        paint(f.pose,in:f.scene,opacity:1,offsetOverride:f.offset)
    }

    // Render the forecast exactly once into the material image. On replay
    // the outgoing model is restored inside the same disabled transaction.
    func withLanding<T>(_ sample:()->T)->T {
        guard let f=landing else{return sample()}
        let wasHidden=tile.isHidden
        let forecast=PrinceCell()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.isHidden=true
        layer?.addSublayer(forecast)
        paint(f.pose,in:f.scene,opacity:1,offsetOverride:f.offset,on:forecast)
        let value=sample()
        forecast.removeFromSuperlayer()
        tile.isHidden=wasHidden
        CATransaction.commit()
        return value
    }
    func mountLanding() {
        guard let f=landing,!f.mounted else{return}
        paint(f.pose,in:f.scene,opacity:1,offsetOverride:f.offset)
        landing?.mounted=true
    }
    func commitLanding() {
        guard let f=landing else{return}
        mountLanding()
        tour=f.route; tide=f.tide
        landing=nil;previous=0;fadeIn=1
        carryOpacity=true
    }
    #if PANEL_TESTS || PREVIEW_TESTS
    var stagedPose:PrincePose? {
        guard let f=landing else{return nil}
        return adjusted(f.pose,stage:f.scene,offset:f.offset).0
    }
    var currentPose:PrincePose? {tile.pose}
    var inkOpacity:Float {tile.opacity}
    var currentArea:Int {landing?.route.from ?? tour.from}
    var handoffClock:Double {landing?.route.clock ?? tour.clock}
    func useSeed(_ seed:UInt64) {
        precondition(link==nil && landing==nil)
        tour=PrinceTour(seed:seed)
        tide=PrinceTide()
    }
    #endif
    // The offline renderer drives precisely the same model as the link.
    func sampleFrame(_ step:Double) {
        guard !planning, let stage=stage else{return}
        let delta=min(0.05,max(0,step))
        advancePose(delta,in:stage)
    }

    func update(_ canMove:Bool) {
        if planning {return}
        guard canMove,window != nil else {
            guard link != nil || !tile.isHidden else{return}
            link?.invalidate()
            link=nil
            previous=0
            tide=PrinceTide()
            carryOpacity=false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tile.isHidden=true
            tile.contents=nil
            tile.pose=nil
            CATransaction.commit()
            return
        }
        guard link==nil else{return}
        let driver=PrinceDisplay()
        driver.player=self
        #if PANEL_TESTS
        guard let screen=window?.screen ?? NSScreen.main else{return}
        let next=screen.displayLink(target:driver,selector:#selector(PrinceDisplay.tick(_:)))
        #else
        let next=displayLink(target:driver,selector:#selector(PrinceDisplay.tick(_:)))
        #endif
        next.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:120,preferred:120)
        link=next
        fadeIn=carryOpacity ? 1:0
        carryOpacity=false
        next.add(to:.main,forMode:.common)
    }
    deinit {link?.invalidate()}

    fileprivate func advance(_ sender:CADisplayLink) {
        guard sender===link, let stage=stage else{return}
        let now=sender.targetTimestamp
        let dt=previous==0 ? 0:min(0.05,max(0,now-previous))
        #if PANEL_TESTS
        let start=CACurrentMediaTime()
        if previous>0 {intervals.append(now-previous)}
        #endif
        previous=now
        advancePose(dt,in:stage)
        #if PANEL_TESTS
        costs.append(CACurrentMediaTime()-start)
        #endif
    }
    private func advancePose(_ dt:Double,in stage:PrinceStage) {
        fadeIn=min(1,fadeIn+dt*3.1)
        tour.advance(dt)
        let x=stage.x(tour.glide)-stage.sea.minX
        tide.follow(network?.concert?.tide(at:x) ?? PrinceTide(),dt:dt)
        paint(tour.pose(stage,tide),in:stage,opacity:fadeIn*fadeIn*(3-2*fadeIn))
    }

    private func adjusted(_ current:PrincePose,stage:PrinceStage,offset:CGFloat)->(PrincePose,CGRect) {
        var pose=current
        let sea=stage.sea
        let viewEnd=sea.maxY+stage.floorSpace-offset
        // The paper rim stays at the viewport. When the document is scrolled
        // the swimmer and lower hook travel with the actual print. Clip to
        // the viewport so the figure can never run onto the health readouts.
        var curtain=0.0
        if offset>0 {
            let u=max(0,min(1,(pose.hip.y-sea.minY-20)/46))
            curtain=u*u*(3-2*u)
            let dy=offset*curtain
            pose.hip.y-=dy
            pose.pin.y-=dy
        }
        var clip=CGRect(x:0,y:0,width:bounds.width,height:viewEnd-1)
        if curtain>0 {
            let top=sea.minY-65*(1-curtain)
            clip=clip.intersection(CGRect(x:sea.minX,y:top,width:sea.width,height:viewEnd-top))
        }
        return (pose,clip)
    }
    private func paint(_ current:PrincePose,in stage:PrinceStage,opacity:Double,offsetOverride:CGFloat?=nil,on target:PrinceCell?=nil) {
        let tile=target ?? self.tile
        #if PANEL_TESTS
        let beginInk=CACurrentMediaTime()
        #endif
        let offset=offsetOverride ?? max(0,chart?.contentView.bounds.minY ?? 0)
        let (pose,clip)=adjusted(current,stage:stage,offset:offset)
        let rect=PrinceSize.tile.offsetBy(dx:floor(pose.hip.x),dy:floor(pose.hip.y))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.isHidden=false
        tile.contentsScale=max(2,window?.backingScaleFactor ?? 2)
        tile.frame=rect
        tile.limit=clip
        tile.pose=pose
        tile.setNeedsDisplay()
        tile.displayIfNeeded()
        #if PANEL_TESTS
        inkTimes.append(CACurrentMediaTime()-beginInk)
        #endif
        tile.opacity=Float(opacity)
        CATransaction.commit()
    }
    #if PANEL_TESTS
    private(set) var intervals=[Double](), costs=[Double](), inkTimes=[Double]()
    var hasImage:Bool { !tile.isHidden && tile.contents != nil }
    func poseForTest(_ t:Double) {
        guard let stage=stage else {preconditionFailure("No stage")}
        let x=stage.x(.demo(t))-stage.sea.minX
        paint(PrinceJourney.sample(t,stage,network?.concert?.tide(at:x) ?? PrinceTide()),in:stage,opacity:1)
    }
    #endif
}
