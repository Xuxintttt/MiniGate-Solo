import AppKit
import QuartzCore
import SwiftUI

// Only numeric motion controls. The acceptance build must never open a tap.
final class ContinuityPlayer: PlayerInput {
    var onFrame: ((MusicFrame)->Void)?
    var onStatus: ((String)->Void)?
    var active=false, starts=0, stops=0
    func update(_ enabled:Bool, selected:String?) {
        if enabled != active {
            if enabled {starts+=1} else {stops+=1}
            active=enabled
        }
    }
}

// Compile separately with -D PANEL_TESTS. Off-screen, read-only, no connect,
// disconnect, launching clients, opening web pages, or changing gateway state.
extension Gate {
    // Presentation layers and CADisplayLink can stop when all displays
    // are sleeping. Report an unavailable live test separately from a
    // failed animation check. Never wake the display on the user's behalf.
    private func requireDisplayForTiming() {
        let display=CGMainDisplayID()
        if CGDisplayIsAsleep(display) != 0 || CGDisplayIsActive(display)==0 {
            let note="No active display for live timing. Use --load-prince for offline drawing.\n"
            FileHandle.standardError.write(Data(note.utf8))
            exit(77)
        }
    }
    func startBackgroundTest() {
        requireDisplayForTiming()
        precondition(CommandLine.arguments.contains("--full-minute") && allowMotion && capturing)
        let fake=ContinuityPlayer()
        testingPlayer=fake
        let suite="test.local.minigate.background."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        music=MusicControl(network,defaults:prefs,input:fake)
        refreshMotion()
        let origin=MusicClock.now(), sheetOrigin=statusCard.mist.elapsed
        // A run-loop Timer may be coalesced while the test window is
        // ordered out. Feed the test's numeric samples on a strict 30 Hz
        // dispatcher, like the input callback independent of view redraws.
        var lastInput=origin, largestGap=0.0, samples=0
        let timer=DispatchSource.makeTimerSource(flags:.strict,queue:.main)
        timer.schedule(deadline:.now(),repeating:.nanoseconds(33_333_333),leeway:.milliseconds(1))
        timer.setEventHandler {
            guard fake.active else {return}
            let now=MusicClock.now(), t=now-origin
            largestGap=max(largestGap,now-lastInput)
            lastInput=now
            samples+=1
            let slot=Int(t*2)
            var m=MusicFrame(time:t,presence:1,beat:slot+1,beatTime:Double(slot)*0.5,
                             strength:0.95,bow:MusicPreview.sweep(t))
            m.presentation=now
            fake.onFrame?(m)
        }
        timer.activate()
        var count=0, launches=0, phase=0.0, lastEnd=0.0, princeCount=0
        func hide(_ tab:Bool) {
            let control=self.music
            precondition(control.beatClock.bpm==120 && control.runningDisplayLink && self.network.concert != nil)
            count=control.displayCount
            precondition(self.prince.playing && self.prince.costs.count>princeCount)
            princeCount=self.prince.costs.count
            largestGap=0
            samples=0
            launches=control.beatClock.forecasts
            phase=control.strokePhase
            lastEnd=self.network.trafficLog.last!.end
            if tab { self.page(true) } else {
                self.win.orderOut(nil)
                self.refreshMotion()
                precondition(self.holdsSamplingActivity)
            }
            precondition(self.statusCard.moving==tab)
            precondition(!self.prince.playing && !self.prince.hasImage)
            precondition(!control.runningDisplayLink && self.network.concert==nil && fake.active)
        }
        func show(_ tab:Bool, seconds:Int) {
            let control=self.music
            let beats=control.beatClock.forecasts-launches
            let dt=self.network.trafficLog.last!.end-lastEnd
            print("Background",tab ? "checks":"covered",seconds,"s, new launches",beats,
                  "traffic seconds",dt,"hidden draws",control.displayCount-count,"tap starts",fake.starts)
            print("Hidden phase delta",control.strokePhase-phase,"chart parked",self.network.chartEnd==lastEnd,
                  "unanimated",self.network.chartGlide==nil,"timer seconds",MusicClock.now()-origin)
            print("Hidden companion draws",self.prince.costs.count-princeCount,
                  "samples",samples,"longest input gap ms",largestGap*1000)
            fflush(stdout)
            precondition(self.prince.costs.count==princeCount && !self.prince.playing && !self.prince.hasImage)
            precondition(control.displayCount==count && control.strokePhase>phase+Double(seconds)*2)
            precondition(abs(beats-2*seconds)<=1 && abs(dt-Double(seconds))<1.4)
            precondition(self.network.chartEnd==lastEnd && self.network.chartGlide==nil)
            if tab { self.page(false) } else {
                self.win.orderBack(nil)
                self.refreshMotion()
            }
            let t=MusicClock.now()-origin
            print("Resumed display",!self.holdsSamplingActivity,control.runningDisplayLink,self.network.concert != nil,
                  "music lag",control.animationTime-t,"tempo",control.beatClock.bpm as Any,
                  "mist lag",self.statusCard.mist.elapsed-sheetOrigin-t,
                  "chart current",self.network.chartEnd==self.network.trafficLog.last?.end,
                  "glide",self.network.chartGlide as Any,"mist",self.statusCard.moving,
                  "captures",fake.starts,fake.stops,"companion",self.prince.playing)
            fflush(stdout)
            precondition(!self.holdsSamplingActivity && control.runningDisplayLink && self.network.concert != nil)
            precondition(abs(control.animationTime-t)<0.09 && control.beatClock.bpm==120)
            precondition(abs(self.statusCard.mist.elapsed-sheetOrigin-t)<0.12)
            precondition(self.network.chartEnd==self.network.trafficLog.last?.end && (self.network.chartGlide ?? 0)<=1.04)
            precondition(self.statusCard.moving && fake.starts==1 && fake.stops==0)
            precondition(self.prince.playing)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+5.25){
            let count=self.music.displayCount
            self.applicationDidResignActive(Notification(name:NSApplication.didResignActiveNotification))
            precondition(self.music.runningDisplayLink && self.network.chartGlide != nil && self.statusCard.moving)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.52) {
                let added=self.music.displayCount-count
                print("Visible after focus loss, display callbacks in 520 ms",added)
                precondition(added>=12 && fake.starts==1 && fake.stops==0)
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+7.33){hide(true)}
        DispatchQueue.main.asyncAfter(deadline:.now()+19.33){show(true,seconds:12)}
        DispatchQueue.main.asyncAfter(deadline:.now()+22.33){hide(false)}
        DispatchQueue.main.asyncAfter(deadline:.now()+41.33){show(false,seconds:19)}
        DispatchQueue.main.asyncAfter(deadline:.now()+43.33){hide(true)}
        DispatchQueue.main.asyncAfter(deadline:.now()+54.33){show(true,seconds:11)}
        DispatchQueue.main.asyncAfter(deadline:.now()+61.55){
            let data=self.network.trafficLog
            let span=data.last!.end-data.first!.start
            let worst=data.map{$0.end-$0.start}.max()!
            let n=self.music.beatClock.forecasts
            print("Continuous samples",data.count,"span",span,"max dt",worst,"planned",n)
            precondition(data.count>=57 && span>=59.95 && worst<1.95)
            precondition(zip(data,data.dropFirst()).allSatisfy{$0.end==$1.start})
            precondition(self.network.chartEnd==data.last!.end && self.music.beatClock.bpm==120 && n>=116)
            precondition(self.prince.playing && self.prince.costs.count>princeCount)
            timer.cancel()
            self.testingPlayer=nil
            self.refreshMotion()
            precondition(fake.starts==1 && fake.stops==1 && !self.music.runningDisplayLink)
            prefs.removePersistentDomain(forName:suite)
        }
    }
    private func captureLettering() {
        let card=statusCard
        // Transparent foreground for a full-width movie with the same type,
        // button, scale and placement as this build. No desktop capture.
        let rep=card.bitmapImageRepForCachingDisplay(in:card.bounds)!
        rep.size=NSSize(width:rep.pixelsWide,height:rep.pixelsHigh)
        let c=NSGraphicsContext(bitmapImageRep:rep)!.cgContext
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:c,flipped:true)
        c.translateBy(x:0,y:CGFloat(rep.pixelsHigh))
        c.scaleBy(x:CGFloat(rep.pixelsWide)/card.bounds.width,y:-CGFloat(rep.pixelsHigh)/card.bounds.height)
        c.clear(card.bounds)
        for view:NSView in [connection,header,info,toggle] {
            let r=view.convert(view.bounds,to:card)
            onCanvas(r.minX,r.minY){view.draw(view.bounds)}
        }
        NSGraphicsContext.restoreGraphicsState()
        try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"type.png"))
    }
    private func checkMist() {
        let m=statusCard.mist
        precondition(m.attached && m.tracks.count==2 && m.tracks.allSatisfy{$0.repeatCount==0 && !$0.autoreverses})
        precondition(m.bounds.width==statusCard.bounds.width-2)
        func sample() -> [UInt8] {
            requireDisplayForTiming()
            let w=Int(m.bounds.width),h=Int(m.bounds.height)
            let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            m.layer!.presentation()!.render(in:c)
            return Array(UnsafeBufferPointer(start:c.data!.assumingMemoryBound(to:UInt8.self),count:w*h*4))
        }
        // Read successive *presentation* frames. On a rollover the model
        // may have already advanced while the screen still shows the old
        // page. Compare actual pixels as well as the transform displacement.
        let long=CommandLine.arguments.contains("--full-minute")
        let before=sample(),startPage=m.sheetNumber,w=Int(m.bounds.width)
        let start=CACurrentMediaTime()
        var after=before,x=m.offset!,travel:CGFloat=0,largest=0.0,rolls=0
        repeat {
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.05))
            let prev=after
            after=sample()
            let new=m.offset!
            var shift=x-new
            if shift < -m.stripAdvance/2 {shift+=m.stripAdvance;rolls+=1}
            precondition(abs(shift)<4)
            travel+=shift;x=new
            var total=0
            for i in stride(from:0,to:after.count,by:4) {total+=abs(Int(after[i])-Int(prev[i]))}
            largest=max(largest,Double(total)*4/Double(after.count))
        } while CACurrentMediaTime()-start < (long ? 3.6:0.95)
        let speed=travel/(CACurrentMediaTime()-start)
        print("Mist pages",startPage,m.sheetNumber,"rollovers",rolls,"pt/s",speed,"max mean pixel step",largest)
        precondition(speed>2 && speed<11 && largest<8)
        if long {precondition(m.sheetNumber==startPage+1 && rolls==1)}
        var differences=[0,0,0,0]
        for i in stride(from:0,to:before.count,by:4) where abs(Int(before[i])-Int(after[i]))>1 {
            differences[(i/4%w)*4/w]+=1
        }
        print("Mist changed pixels from left to right",differences)
        precondition(differences.allSatisfy{$0>1000})
    }
    private func captureRouteSamples() {
        // Isolated examples, never an assertion about a real connection.
        let view=NetworkView(frame:NSRect(x:0,y:0,width:898,height:300))
        for (index,mode) in [GateMode.verified,.direct,.waiting,.locked,.conflict,.restoring].enumerated() {
            view.update(status:[:],mode:mode,enabled:false)
            view.layoutSubtreeIfNeeded()
            let rect=NSRect(x:0,y:0,width:view.bounds.width,height:RouteLayout.split(300)+3)
            let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1796,pixelsHigh:Int(rect.height*2),
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            rep.size=rect.size
            view.cacheDisplay(in:rect,to:rep)
            try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"route-sample-\(index).png"))
        }
    }
    func inspectLayout() {
        guard CommandLine.arguments.contains("--capture") else{fatalError("use --capture")}
        let localMenu=NSApp.mainMenu?.items.first?.submenu?.items.first(where:{$0.action == #selector(Gate.lanInfo)})
        precondition(NSApp.mainMenu?.items.first?.submenu?.items.contains(where:{$0.keyEquivalent=="0" && $0.action == #selector(Gate.showSafety)}) == true)
        precondition(tray.menu?.items.contains(where:{$0.action == #selector(Gate.showSafety)})==true)
        precondition(localMenu?.keyEquivalent=="5" && tray.menu?.items.contains(where:{$0.action == #selector(Gate.lanInfo)})==true)
        let setupMenu=NSApp.mainMenu?.items.first?.submenu?.items.first(where:{$0.action == #selector(Gate.networkSettings)})
        precondition(setupMenu?.keyEquivalent=="9" && tray.menu?.items.contains(where:{$0.action == #selector(Gate.networkSettings)})==true)
        let demo=NetworkSetup.target(["Country":"JP","Zone":"Asia/Tokyo","ExitMasked":"192.0.•••.1","Endpoint":"192.0.2.2"])
        precondition(demo.contains("192.0.•••.1") && demo.contains("JP") && demo.contains("Asia/Tokyo") && demo.contains("待核验") && !demo.contains("192.0.2.2"))
        precondition(entries.count==11 && entries.allSatisfy{!$0.1.contains("语言")})
        precondition(IPv4Text("10.42.12.34") && !IPv4Text("10.42.12.034") && !IPv4Text("10.42.12.256"))
        if let address=lanStatus(paired())["mac"] as? String {
            precondition(connection.stringValue.contains(address))
            print("Current protected Mac address visible in header. Both LAN menu entries passed.")
        }
        let v=win.contentView!
        func snap(_ name:String) {
            v.layoutSubtreeIfNeeded()
            let tickets=players.buttons
            precondition(tickets.map(\.player) == [.netease,.qq])
            let row=launch.convert(launch.bounds,to:v)
            let note=foot.convert(foot.bounds,to:v)
            var edge=note.maxX
            for b in tickets {
                let r=b.convert(b.bounds,to:v)
                precondition(v.bounds.contains(r) && r.minX>edge && r.minY>row.maxY)
                precondition(b.target === players && b.action != nil)
                let center=CGPoint(x:b.bounds.midX,y:b.bounds.midY)
                precondition(v.hitTest(b.convert(center,to:v.superview)) === b)
                edge=r.maxX
            }
            precondition(abs(edge-row.maxX)<1,"Ticket edge \(edge), expected \(row.maxX) in \(name)")
            let textSize=foot.cell!.cellSize(forBounds:NSRect(x:0,y:0,width:note.width,height:160))
            precondition(textSize.height<=note.height+1,"Footer clipped in \(name)")
            if connection.stringValue.contains("⌘5") {
                let needed=(connection.stringValue as NSString).size(withAttributes:[.font:connection.font!]).width
                precondition(needed<=connection.bounds.width,"LAN caption truncated in \(name) at \(connection.bounds.width) for \(needed)")
                print("LAN caption",name,"available",connection.bounds.width,"needed",needed)
            }
            if info.stringValue.contains("双层规则") {
                let required=(info.stringValue as NSString).size(withAttributes:[.font:info.font!]).width
                precondition(required<=info.bounds.width,"Exit summary clipped at \(name)")
            }
            let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
            v.cacheDisplay(in:v.bounds,to:rep)
            try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name+".png"))
            print(name,Int(v.bounds.width),Int(v.bounds.height),"viewport",Int(chartScroll.bounds.height),
                  "chart",Int(network.bounds.height),"checks",Int(scroll.documentView!.bounds.height))
            precondition(network.bounds.height>=299 && network.bounds.width>=720 && rows.count==11)
            precondition(toggle.frame.minX>statusCard.bounds.width-200 && toggle.frame.width>=166)
        }
        func tracks(_ v:NSView)->Int {
            let layers = v.subviews.reduce(0) {$0+tracks($1)}
            return layers + (v.layer?.animation(forKey:"voyage") != nil ? 1:0)
        }
        func layers(_ v:NSView, _ key:String)->[CALayer] {
            var found=v.subviews.flatMap {layers($0,key)}
            if let l=v.layer, l.animation(forKey:key) != nil { found.append(l) }
            return found
        }
        page(false)
        if CommandLine.arguments.contains("--full-minute") || CommandLine.arguments.contains("--test-compositor") {
            requireDisplayForTiming()
            if canMove {checkMist()}
            let scrolls=layers(network,"scroll")
            let actors=layers(statusCard,"voyage")
            print("CA live tracks",scrolls.count,actors.count)
            if let plane=scrolls.first(where:{($0.animation(forKey:"scroll") as? CAKeyframeAnimation)?.keyPath=="transform"}),
               let actor=actors.first(where:{ $0.bounds.width==212 }) {
                // This deliberate main thread stall is confined to the test.
                let old=plane.presentation()?.transform.m41 ?? -1
                let y=actor.presentation()?.transform.m42 ?? -1
                CATransaction.flush()
                Thread.sleep(forTimeInterval:0.18)
                CATransaction.flush()
                let new=plane.presentation()?.transform.m41 ?? -1
                let y2=actor.presentation()?.transform.m42 ?? -1
                print("180 ms across transactions, strip X",old,new,"boat Y",y,y2)
                var x=[CGFloat](),b=[CGFloat]()
                for _ in 0..<25 {
                    RunLoop.current.run(until:Date(timeIntervalSinceNow:1/60.0))
                    x.append(plane.presentation()?.transform.m41 ?? -1)
                    b.append(actor.presentation()?.transform.m42 ?? -1)
                }
                print("distinct positions over 25 run-loop turns",Set(x).count,Set(b).count)
                print("first",x.first!,b.first!,"last",x.last!,b.last!)
                precondition(Set(x).count > 3 && Set(b).count > 3)
            }
        }
        if CommandLine.arguments.contains("--load-prince") {loadCompanion()}
        let companion=CommandLine.arguments.contains("--test-prince")
        if companion {
            precondition(prince.playing && prince.hasImage)
            precondition(tray.menu?.item(withTitle:"小王子的旅程")==nil && NSApp.mainMenu?.item(withTitle:"小王子的旅程")==nil)
            prince.update(false)
            precondition(!prince.playing && !prince.hasImage)
        }
        snap("actual")
        if companion {
            prince.update(true)
            for button in [networkTab!,checksTab!,toggle!,retry!,help!] {
                let center=CGPoint(x:button.bounds.midX,y:button.bounds.midY)
                let spot=button.convert(center,to:prince)
                precondition(prince.hitTest(spot)==nil)
                let result=v.hitTest(button.convert(center,to:v.superview))
                precondition(result===button || result?.isDescendant(of:button)==true)
            }
            print("Five controls under the companion receive their original clicks")
            captureCompanion("pose",PrinceJourney.highlights)
        }
        if canMove && CommandLine.arguments.contains("--test-music") {
            precondition(network.concert == nil && network.canShowMusic)
            network.perform(MusicPreview.frame(at:2.0),style:.natural)
            guard let scene = network.concert else { fatalError("missing music strip") }
            precondition(scene.root.contentsAreFlipped() && scene.root.frame.maxY == RouteLayout.sky(network.bounds.height))
            CATransaction.flush()
            let layer=v.layer!
            let w=Int(v.bounds.width)*2, h=Int(v.bounds.height)*2
            let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                              space:CGColorSpace(name:CGColorSpace.sRGB)!,
                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x:0,y:CGFloat(h));ctx.scaleBy(x:2,y:-2)
            layer.render(in:ctx)
            let rep=NSBitmapImageRep(cgImage:ctx.makeImage()!)
            try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"music-window.png"))
            page(true)
            precondition(network.concert == nil && scene.root.superlayer == nil)
            page(false)
            print("Attached music layer, flipped frame and tab switch passed",scene.bounds)
        }
        captureLettering()
        captureRouteSamples()
        let pieces:[[String:Any]]=arrivals().map{_,a in
            ["kind":a.kind,"index":a.index,"x":a.rect.minX,"y":a.rect.minY,
             "w":a.rect.width,"h":a.rect.height]
        }
        let expectedArrivals=[1,1,7,6,3,10]
        precondition(pieces.count==expectedArrivals.reduce(0,+))
        for (i,n) in expectedArrivals.enumerated() {
            precondition(pieces.filter { $0["kind"] as? Int == i }.count==n)
        }
        try! JSONSerialization.data(withJSONObject:pieces).write(to:URL(fileURLWithPath:"arrivals.json"))
        page(true)
        precondition(layers(network,"scroll").isEmpty)
        tick()
        snap("items")
        if companion {precondition(!prince.playing && !prince.hasImage)}
        precondition(chartScroll.isHidden && !scroll.isHidden)
        win.setContentSize(NSSize(width:810,height:530))
        snap("small-list")
        page(false)
        tick()
        snap("small")
        if companion {
            captureCompanion("narrow",[1.4,10.6,17.1,24.3,25.2,31.2,38.2,43.36])
            chartScroll.contentView.scroll(to:CGPoint(x:0,y:73))
            chartScroll.reflectScrolledClipView(chartScroll.contentView)
            captureCompanion("scroll",[38.2])
            chartScroll.contentView.scroll(to:.zero)
        }
        win.setContentSize(NSSize(width:1100,height:810))
        snap("large")
        if companion {captureCompanion("wide",[4.1,15.1,25.2,28.9,38.1])}
        precondition(!chartScroll.isHidden && scroll.isHidden)
        let before=CACurrentMediaTime()
        statusCard.animate(entry:true,review:false)
        precondition(statusCard.moving)
        statusCard.animate(entry:false,review:true)
        statusCard.animate(entry:false,review:false)
        precondition(statusCard.moving, "fast checks may not cut off the greeting")
        statusCard.settle()
        precondition(!statusCard.moving && statusCard.mist.tracks.isEmpty)
        let frozen=statusCard.mist.elapsed
        let start=CACurrentMediaTime()
        statusCard.animate(entry:false,review:true)
        precondition(abs(statusCard.mist.elapsed-frozen)<0.05)
        orbit.show(check:true,color:amber,animate:true)
        CATransaction.flush()
        let dt=CACurrentMediaTime()-start
        precondition(statusCard.moving && orbit.turning)
        print("scene tracks",tracks(statusCard),"spinner tracks",tracks(orbit),"start time ms",dt*1000)
        precondition(tracks(statusCard)>25 && tracks(orbit)==2)
        statusCard.animate(entry:false,review:false)
        orbit.show(check:false,color:amber,animate:false)
        precondition(statusCard.moving && !orbit.turning)
        let phase=statusCard.clockOrigin
        func point(_ x:CGFloat,_ y:CGFloat) {
            let pt=statusCard.convert(NSPoint(x:x,y:y),to:nil)
            let event=NSEvent.mouseEvent(with:.mouseMoved,location:pt,modifierFlags:[],timestamp:0,
                windowNumber:win.windowNumber,context:nil,eventNumber:0,clickCount:0,pressure:0)!
            statusCard.mouseMoved(with:event)
            statusCard.applyAttention()
        }
        let w=statusCard.bounds.width,h=statusCard.bounds.height
        point(5,4)
        precondition(statusCard.targets.count==21)
        precondition(statusCard.targets.allSatisfy{$0.x<0 && $0.y<0})
        point(w-8,h-7)
        precondition(statusCard.targets.allSatisfy{$0.x>0 && $0.y>0})
        point(w-304,h/2)
        precondition(statusCard.targets.contains{$0.x>0} && statusCard.targets.contains{$0.x<0})
        point(-1,-3)
        precondition(statusCard.targets.allSatisfy{$0.x==0 && $0.y==0})
        for _ in 0..<10 {statusCard.greet()}
        precondition(phase == statusCard.clockOrigin && statusCard.moving)
        print("pointer direction, 21 joints, exit reset and continuous phase passed")
        statusCard.animate(entry:true,review:true)
        orbit.show(check:true,color:amber,animate:true)
        motionWasActive=true
        refreshMotion(stop:true)
        precondition(!statusCard.moving && !orbit.turning && statusCard.mist.tracks.isEmpty)
        precondition(layers(network,"hop").isEmpty && layers(network,"scroll").isEmpty)
        print("motion stop and restart passed",CACurrentMediaTime()-before)
        if CommandLine.arguments.contains("--test-compositor") && allowMotion {
            // Exercise the installed panel's music path with numeric frames.
            // No Core Audio input or permissions are required in this test.
            let liveCheck=CommandLine.arguments.contains("--test-live-paint")
            let testPlayer=ContinuityPlayer()
            let testName="test.local.minigate.formation."+UUID().uuidString
            let settings=UserDefaults(suiteName:testName)!
            var pulse:Timer?
            var frameValues=Set<Int>(), stamps=0
            if liveCheck {
                testingPlayer=testPlayer
                music=MusicControl(network,defaults:settings,input:testPlayer)
                refreshMotion()
                let first=MusicClock.now()
                let tick=Timer(timeInterval:1.0/30,repeats:true){[weak self] _ in
                    guard let self=self,testPlayer.active else{return}
                    let latest=MusicClock.now()
                    let dt=latest-first
                    var frame=MusicPreview.frame(at:dt+0.25)
                    frame.presentation=latest
                    testPlayer.onFrame?(frame)
                    if dt>=3.68 && dt<5.15, let concert=self.network.concert {
                        frameValues.insert(Int((concert.moonY*100).rounded()))
                        stamps+=1
                    }
                }
                pulse=tick
                RunLoop.main.add(tick,forMode:.common)
            }

            let begin=CACurrentMediaTime()
            showDawn()
            CATransaction.flush()
            precondition(layers(network,"hop").count==3)
            let setup=CACurrentMediaTime()-begin
            precondition(dawn != nil)
            precondition(prince.planning && !prince.playing)
            let initialClock=prince.handoffClock
            let epoch=Date()
            let lead=Double(DawnScore.lead)
            func advance(to elapsed:TimeInterval) {
                RunLoop.current.run(until:epoch.addingTimeInterval(elapsed))
            }
            let initial=dawn?.framesRendered ?? 0
            print("initial frames",initial,"setup ms",setup*1000)
            precondition(initial==1 && dawn?.isFlying==true)
            let arriving=layers(v,"arrive")
            print("entering",arriving.count,"control layers")
            precondition(arriving.count==pieces.count)
            // The logo replay begins over the existing interface.
            advance(to:0.12)
            precondition(arriving.contains{($0.presentation()?.opacity ?? 0)>0.20})
            advance(to:lead+0.48)
            let early=dawn?.framesRendered ?? 0
            precondition(early>initial && dawn?.isFlying==true)
            precondition(arriving.allSatisfy{($0.presentation()?.opacity ?? 1)<0.01})
            advance(to:lead+1.72)
            let flight=dawn?.framesRendered ?? 0
            precondition(flight>early && dawn?.isFlying==true)
            advance(to:lead+2.25)
            print("rendered frames",early,flight,dawn?.framesRendered ?? 0)
            precondition(dawn?.isFlying==false && win.alphaValue>0.999)
            advance(to:lead+2.61)
            print("component progress",arriving.map{String(format:"%.2f",$0.presentation()?.opacity ?? -1)})
            precondition(arriving.allSatisfy{($0.presentation()?.opacity ?? 1)<0.01})
            precondition(prince.planning && prince.inkOpacity==1)
            precondition(prince.currentPose?.hip==prince.stagedPose?.hip && prince.handoffClock>initialClock+3)
            advance(to:DawnScore.greeting+0.12)
            precondition(layers(network,"hop").count==3)
            let movingClock=prince.handoffClock
            advance(to:4.64)
            precondition(arriving.allSatisfy{($0.presentation()?.opacity ?? 1)<0.01})
            precondition(prince.handoffClock>movingClock+0.5)
            precondition((dawn?.liveFrames ?? 0)>24)
            advance(to:5.65)
            precondition(arriving.allSatisfy{($0.presentation()?.opacity ?? 0)>0.99})
            precondition(prince.currentPose?.hip==prince.stagedPose?.hip && prince.handoffClock>initialClock+3)
            if liveCheck {
                print("Moving concert during the incomplete painting",stamps,"samples",frameValues.count,"distinct heights, display ticks",music.displayCount)
                precondition(music.displayCount>24 && testPlayer.active && network.concert != nil)
                precondition(stamps>=15 && frameValues.count>=12)
            }
            print("Moving artwork, live grains, uninterrupted tour and handoff passed")
            precondition(layers(network,"hop").isEmpty)
            advance(to:Double(DawnScore.duration)+0.86)
            precondition(!prince.planning)
            precondition(layers(v,"arrive").isEmpty && win.alphaValue>0.999)
            precondition(layers(network,"hop").isEmpty)
            precondition(dawn?.superview == nil)
            showDawn()
            precondition(dawn != nil)
            dawn?.cancel()
            precondition(dawn?.superview==nil && layers(network,"hop").isEmpty)
            precondition(layers(v,"arrive").isEmpty && win.alphaValue>0.999)
            if liveCheck {
                pulse?.invalidate()
                testingPlayer=nil
                musicVisibility()
                precondition(!testPlayer.active && !music.runningDisplayLink)
                settings.removePersistentDomain(forName:testName)
            }
            print("opening, removal and skipping passed")
        }
    }
}

extension Gate {
    // Measure scheduled display intervals on the real screen. Test inputs are
    // numeric movement controls only, and this window remains off screen.
    func startCompanionTest() {
        requireDisplayForTiming()
        precondition(capturing && allowMotion && !CommandLine.arguments.contains("--test-background"))
        let input=ContinuityPlayer()
        testingPlayer=input
        music=MusicControl(network,defaults:UserDefaults(suiteName:UUID().uuidString)!,input:input)
        refreshMotion()
        let origin=MusicClock.now()
        let timer=Timer(timeInterval:1/30,repeats:true) { _ in
            let now=MusicClock.now()
            let t=now-origin
            var m=MusicPreview.frame(at:t.truncatingRemainder(dividingBy:12))
            m.time=t; m.beat=Int(t*2)+1; m.beatTime=floor(t*2)*0.5
            m.accentTime=floor(t)-0.026; m.presentation=now
            m.presence=1
            m.bow=MusicPreview.sweep(t)
            input.onFrame?(m)
        }
        RunLoop.main.add(timer,forMode:.common)
        DispatchQueue.main.asyncAfter(deadline:.now()+62) {
            timer.invalidate()
            self.requireDisplayForTiming()
            precondition(self.network.concert != nil && self.prince.hasImage && self.prince.playing)
            let xs=self.prince.intervals.dropFirst(60).sorted(), times=self.prince.costs.dropFirst(60).sorted()
            let span=xs.reduce(0,+)
            print("Target timeline seconds",span,"calls",xs.count)
            precondition(xs.count>1550 && times.count>1550 && span>=57,
                         "Keep the display awake for this 62-second measurement")
            func stats(_ x:[Double]) -> String {
                let p=x.count-1
                return String(format:"n=%d mean=%.3f median=%.3f P95=%.3f max=%.3f",
                    x.count,1000*x.reduce(0,+)/Double(x.count),1000*x[p/2],1000*x[95*p/100],1000*x[p])
            }
            print("Prince target intervals ms",stats(xs),"gaps over 25ms",xs.filter{$0>0.025}.count)
            print("Prince CPU-side frame cost ms",stats(times))
            print("Prince rasterization ms",stats(self.prince.inkTimes.dropFirst(60).sorted()))
            precondition(xs[95*xs.count/100]<0.04)
            self.testingPlayer=nil
            self.refreshMotion()
            precondition(!self.music.runningDisplayLink)
        }
    }
    // Offline stress test. Submit the same window/layer and all six poses
    // at 120 timestamps per second. It does not ask the display to wake up
    // and reports work times only, never an observed screen refresh rate.
    private func loadCompanion() {
        precondition(!CommandLine.arguments.contains("--time-prince") && prince.playing)
        precondition(!CommandLine.arguments.contains("--test-background"))
        let n=Int(120*PrinceJourney.duration)
        var lead=[Double](), total=[Double]()
        for i in 0..<n {
            autoreleasepool {
                let t=Double(i)/120
                let begin=CACurrentMediaTime()
                network.perform(MusicPreview.frame(at:t.truncatingRemainder(dividingBy:12)),style:.natural)
                let draw=CACurrentMediaTime()
                prince.poseForTest(t)
                let finish=CACurrentMediaTime()
                CATransaction.flush()
                precondition(prince.hasImage)
                lead.append((finish-draw)*1000)
                total.append((CACurrentMediaTime()-begin)*1000)
            }
        }
        network.silence()
        func report(_ name:String, _ data:[Double]) {
            let d=data.sorted()
            print(name,"offline frames",d.count,"median ms",d[n/2],"P95",d[95*n/100],"P99",d[99*n/100],
                  "longer than 8.33ms",d.filter{$0>1000.0/120}.count)
        }
        report("Prince layer",lead)
        report("Prince plus music and flush",total)
    }
    func captureCompanion(_ prefix:String,_ times:[Double]) {
        let v=win.contentView!
        v.layoutSubtreeIfNeeded()
        guard let stage=prince.stage else {preconditionFailure("no windowsill")}
        print(prefix,"sky",stage.sky,"paper",stage.sea,"travel",stage.span,"gutter",stage.floorSpace)
        precondition(prince.hitTest(.zero)==nil && prince.playing)
        for t in times {
            autoreleasepool {
                network.perform(MusicPreview.frame(at:2.01),style:.natural)
                prince.poseForTest(t)
                CATransaction.flush()
                let w=Int(v.bounds.width)*2,h=Int(v.bounds.height)*2
                let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                  space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x:0,y:CGFloat(h));ctx.scaleBy(x:2,y:-2)
                v.layer!.render(in:ctx)
                let rep=NSBitmapImageRep(cgImage:ctx.makeImage()!)
                let name=String(format:"%@-%03d.png",prefix,Int((t*10).rounded()))
                try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name))
            }
        }
        network.silence()
    }
}


extension Gate {
    func verifySafety() {
        let mock=SafetyReview()
        mock.currentBrowser="Safari"
        mock.recovery="15:04:02  网关异常退出 · 约 9.8 秒后重新通过核验。本次服务运行期间中断 1 次"
        mock.active=true
        mock.link=LinkReading(rtt:178,retrans:3,ssh:1215,retries:1,stagger:true)
        let quality=RadioObservation(signal:-28,rate:55,receive:10,failed:14,resend:130,frames:28,samples:4,age:2)
        precondition(quality.valid && quality.warning)
        mock.radio=quality;mock.radioTime="15:04:01"
        let incident=Data(#"[{"code":"dns","at":1760000002,"wifi":"up","filter":"blocked","target":"ptr","issue":"timeout","tries":2,"a1":4200,"an":4200,"checkms":8520},{"code":"ssh_timeout","at":1760000003,"wifi":"up","filter":"blocked","pin":true,"ssh":15000,"first":220,"budget":15000,"keyms":775},{"code":"radio","at":1760000005,"wifi":"unknown","filter":"unknown","signal":-28,"rate":55,"receive":10,"failed":14,"resend":130,"frames":28,"samples":4,"age":2}]"#.utf8)
        let labels=SecurityEvent.decode(incident)!
        precondition(labels[0].radio?.warning==true && labels[1].title.contains("指纹") && labels[2].title.contains("PTR") && labels[2].measure.contains("8520"))
        precondition(SecurityEvent.decode(Data(#"[{"code":"dns","at":1760000002,"wifi":"up","filter":"unknown","target":"unexpected","issue":"private"}]"#.utf8))==nil)
        var metrics=Dictionary(uniqueKeysWithValues:SoloServerStats.fields.map{($0,0)})
        let now=Int(Date().timeIntervalSince1970)
        metrics["version"]=1;metrics["since"]=now-3200;metrics["updated"]=now-5;metrics["invalid"]=37;metrics["failed"]=4
        metrics["mac"]=4;metrics["admin"]=1;metrics["penalties"]=3;metrics["active"]=1;metrics["blocked"]=19
        mock.security=SoloServerStats.read(["serverSecurity":metrics],now)
        precondition(mock.security != nil && SoloServerStats.read(["serverSecurity":metrics],now+90)==nil)
        metrics["bad"]=42
        precondition(SoloServerStats.read(["serverSecurity":metrics],now)==nil)
        mock.note="示例 · 有浏览器无法核对，恢复直连前请先处理。"
        mock.warning=true
        mock.detail=[.init(name:"Safari",state:"checked",matches:1),.init(name:"其他浏览器",state:"manual",matches:0)]
        let blocked=BrowserReport(browsers:1,held:0,unsupported:1,remaining:1,closed:0,rows:mock.detail)
        precondition(blocked.valid && !blocked.ready)
        let ok=BrowserReport(browsers:1,held:0,unsupported:0,remaining:1,closed:0,rows:[mock.detail[0]])
        precondition(ok.ready)
        let invisible=BrowserReport(browsers:2,held:0,unsupported:0,remaining:1,closed:0,rows:[mock.detail[0]])
        precondition(!invisible.valid && !invisible.ready)
        precondition(!BrowserReport(browsers:1,held:0,unsupported:0,remaining:0,closed:0,rows:[.init(name:"Safari",state:"pending",matches:0)]).ready)
        let history=RecoveryReport(phase:"restored",cause:"guard",count:1,at:100,elapsed:4500,instance:"A")
        precondition(history.describe(session:"A").contains("4.5") && !history.describe(session:"B").contains("4.5"))
        let journal=Data(#"[{"code":"ssh_timeout","at":1750000012,"wifi":"up","filter":"blocked","tcp":270,"ssh":11001,"first":260,"rx":43,"tx":860,"pin":false,"retry":1},{"code":"limit_hint","at":1750000022,"wifi":"up","filter":"blocked","tcp":184,"ssh":301,"first":301,"rx":22,"tx":12,"pin":false,"retry":2},{"code":"restored","at":1750000035,"wifi":"up","filter":"checked","ms":23000,"retry":2}]"#.utf8)
        let entries=SecurityEvent.decode(journal)!
        precondition(entries.count==3 && entries[1].title.contains("待服务端确认") && entries[2].measure.contains("11001") && entries[0].line.contains("23.0"))
        precondition(SecurityEvent.decode(Data(count:98305))==nil && SecurityEvent.decode(Data("{}".utf8))==nil)
        mock.events=labels+entries;mock.eventHint="示例数据 · 共 6 条"
        let eventHost=NSHostingController(rootView:EventList(model:mock))
        let logWindow=NSWindow(contentViewController:eventHost)
        logWindow.setContentSize(NSSize(width:620,height:590))
        logWindow.setFrameOrigin(NSPoint(x:-15000,y:-15000));logWindow.orderBack(nil)
        let host=NSHostingController(rootView:SafetyView(model:mock))
        let sheet=NSWindow(contentViewController:host)
        sheet.setContentSize(NSSize(width:620,height:665))
        sheet.setFrameOrigin(NSPoint(x:-14000,y:-14000));sheet.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
            let v=sheet.contentView!
            v.layoutSubtreeIfNeeded()
            let image=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
            v.cacheDisplay(in:v.bounds,to:image)
            try! image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"safety-example.png"))
            let logView=logWindow.contentView!
            logView.layoutSubtreeIfNeeded()
            let shot=logView.bitmapImageRepForCachingDisplay(in:logView.bounds)!
            logView.cacheDisplay(in:logView.bounds,to:shot)
            try! shot.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"security-example.png"))
            print("Safety review: incomplete, unknown, pending, checked, expired session and offscreen rendering passed")
            exit(0)
        }
    }
}
