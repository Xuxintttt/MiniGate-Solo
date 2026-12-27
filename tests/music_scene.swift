// swiftc -O -D PANEL_TESTS mac/{Theme,NetworkView,Pulse,StringMeter,MusicMeter,PlayerAudio,MusicControl,RouteConcert,Prince}.swift tests/music_scene.swift -o music-scene
import AppKit
import QuartzCore
import Darwin

private final class FakePlayer: PlayerInput {
    var onFrame: ((MusicFrame) -> Void)?
    var onStatus: ((String) -> Void)?
    private(set) var enabled = false
    private(set) var changes = 0
    func update(_ enabled: Bool, selected: String?) {
        if enabled != self.enabled { changes+=1 }
        self.enabled = enabled
    }
}

@main
struct MusicSceneTest {
    static func main() throws {
        let _ = NSApplication.shared
        let w = NSWindow(contentRect:NSRect(x:-17000,y:-17000,width:898,height:300),
                         styleMask:[.borderless],backing:.buffered,defer:false)
        let view = NetworkView(frame: w.contentView!.bounds)
        w.contentView = view
        w.setFrameOrigin(NSPoint(x:-17000,y:-17000))
        w.orderBack(nil)
        view.update(status:[:],mode:.verified,enabled:false)
        view.setMotion(true)
        view.layoutSubtreeIfNeeded()
        let suite = "test.local.minigate.music."+UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let input = FakePlayer()
        let control = MusicControl(view,defaults:defaults,input:input)
        control.update(true)
        precondition(input.enabled && view.concert == nil)
        let sound = MusicPreview.frame(at:2.0)
        input.onStatus?("网易云音乐")
        precondition(control.following == nil)
        input.onFrame?(sound)
        precondition(control.following == .netease)
        input.onFrame?(MusicFrame())
        input.onStatus?("QQ 音乐")
        precondition(control.following == nil)
        input.onFrame?(sound)
        precondition(control.following == .qq)
        guard let scene = view.concert else { fatalError("missing art") }
        print("attached geometry",scene.root.contentsAreFlipped(),scene.root.frame)
        precondition(scene.root.contentsAreFlipped() && scene.root.bounds.height==154 && scene.liveRoads==2)
        scene.update(sound,style:.natural,pointer:nil)
        let initial = scene.vessels
        let other = MusicPreview.frame(at:2.32)
        scene.update(other,style:.natural,pointer:nil)
        for (a,b) in zip(initial,scene.vessels) { precondition(a.y < b.y-12.9) }
        let road = scene.pathImage as! CGImage
        precondition(road === (view.concert?.pathImage as! CGImage))
        print("first rise",initial,"and settle",scene.vessels)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var m = sound
        for x in [1.0,897.0] {
            for y in [2.0,152.0] {
                for _ in 0..<20 {
                    m.time += 1.0/30
                    scene.update(m,style:.natural,pointer:CGPoint(x:x,y:y))
                }
                print("look at",x,y,scene.gaze)
                for p in scene.gaze {
                    precondition(x < 10 ? p.x < 0:p.x > 0)
                    precondition(y < 10 ? p.y < 0:p.y > 0)
                }
            }
        }
        for _ in 0..<24 {
            m.time += 1.0/30
            scene.update(m,style:.natural,pointer:nil)
        }
        precondition(scene.gaze[0].x > 0 && scene.gaze[4].x < 0 && scene.gaze[1].x > 0 && scene.gaze[3].x < 0)
        m.beat = 10
        for _ in 0..<24 {
            m.time += 1.0/30
            scene.update(m,style:.natural,pointer:nil)
        }
        precondition(scene.gaze[2].x < 0 && scene.gaze[4].x < 0)
        // A sustained high and low phrase, then the same clock with no
        // harmonics. No percussion or shimmer input can explain the movement.
        var phrase = MusicFrame(time:8,presence:1)
        func hold(_ level: Double, _ tone: Double) -> [(Double,Double)] {
            for _ in 0..<28 {
                phrase.time += 1.0/30
                phrase.bow = BowFrame(pressure:level,register:tone,travel:1)
                scene.update(phrase,style:.natural,pointer:nil)
            }
            return scene.bowStrokes
        }
        let lowBows = hold(0.88,-0.62)
        let highBows = hold(0.88,0.62)
        let endBows = hold(0,0)
        for i in 0..<3 {
            precondition(highBows[i].0-lowBows[i].0 > 25 && highBows[i].1-endBows[i].1 > 4)
            precondition(abs(endBows[i].0) < 0.001)
        }
        var strong = phrase
        strong.beat=12;strong.beatTime=strong.time+0.16
        strong.period=0.48;strong.regularity=0.85;strong.strength=1
        for i in 0...10 {
            strong.time=strong.beatTime-0.16+0.016*Double(i)
            scene.update(strong,style:.natural,pointer:nil)
        }
        let metered=scene.bowStrokes
        for i in 0...2 {precondition(metered[i].1 > endBows[i].1*2.5)}
        print("Background brush width at rest / on beat",endBows[0].1,metered[0].1)
        // Place the goal at different fractions of a refresh interval.
        // The drawn maximum of each vessel must be the nearest frame.
        var largest=0.0
        for fps in [30.0,50.0,60.0,90.0,120.0] {
            for period in [0.318,0.35,0.50,0.68,0.9] {
                strong.period=period
                for k in 0..<20 {
                    let offset = Double(k)/20
                    var best=[Double](repeating:0,count:3)
                    var at=best
                    for frame in -4...4 {
                        let delta=(Double(frame)+offset)/fps
                        strong.time=strong.beatTime+delta
                        let movement=Flight(strong,1)
                        for (slot,weight) in [0.92,1.04,0.98].enumerated() {
                            let y=movement.height(0,weight:weight)
                            if y>best[slot] {best[slot]=y;at[slot]=delta}
                        }
                    }
                    for t in at {
                        precondition(abs(t)*fps<=0.50001)
                        if fps==60 {largest=max(largest,abs(t)*1000)}
                    }
                }
            }
        }
        print("1,500 sampled crests: max error at 60 Hz in ms",largest)
        print("Three sustained contours, no beat, high minus low in points",highBows[0].0-lowBows[0].0)
        CATransaction.commit()
        view.update(status:[:],mode:.locked,enabled:true)
        precondition(view.concert === scene && road !== (scene.pathImage as! CGImage) && scene.liveRoads==0)
        view.update(status:[:],mode:.verified,enabled:true)
        print("all five gazes, chorus, handover, connected and blocked ribbons passed")
        precondition(impact(0) >= 0.7 && impact(0.026) == 1 && impact(0.4) == 0)
        for (w,h) in [(766.0,154.0),(898.0,154.0),(1054.0,208.0)] {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let proof = RouteConcert(CGSize(width:w,height:h),centers:RouteLayout.centers(w),links:[true,true])
            let scale = RouteLayout.actorScale(h)
            for j in 0..<720 {
                var frame = MusicPreview.frame(at:Double(j)/60)
                frame.strength=1; frame.accent=1
                proof.update(frame,style:.lively,pointer:nil)
                for (i,p) in proof.vessels.enumerated() {
                    let margin = [35.0,38,34][i]*scale
                    precondition(p.x > margin && p.x < w-margin)
                    let vertical = [30.0,30.5,34.0][i]*scale
                    precondition(p.y-vertical > 0 && p.y+vertical < h)
                    if i == 1 { precondition(p.y+26*scale < h-49) }
                }
            }
            CATransaction.commit()
            print("720 lively poses within print",w,h)
        }

        input.onFrame?(MusicFrame())
        precondition(view.concert == nil)
        precondition(control.following == nil)
        input.onFrame?(sound)
        control.toggle()
        precondition(!input.enabled && view.concert == nil)
        input.onFrame?(sound)
        precondition(view.concert == nil)
        control.toggle()
        precondition(input.enabled)
        control.demonstrate()
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.13))
        precondition(control.following == nil)
        precondition(!input.enabled && view.concert != nil)
        control.update(false)
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.10))
        precondition(!input.enabled && view.concert == nil)
        control.update(true)
        precondition(input.enabled)
        input.onFrame?(sound)
        view.setMotion(false)
        control.update(false,tracking:true)
        precondition(input.enabled && view.concert == nil && !control.runningDisplayLink)
        precondition(control.following == .qq)
        view.setMotion(true)
        control.update(true)
        precondition(view.concert != nil)
        input.onFrame?(sound)
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.66))
        control.update(true)
        precondition(view.concert == nil)
        print("permission-free preview, disabled, stale audio and visibility passed")
        let options = control.menu()
        let timing = options.item(withTitle:"节拍对齐")!.submenu!
        precondition(timing.item(withTitle:"提前 160 毫秒起势，峰值对齐鼓点")?.state == .on)
        precondition(timing.item(withTitle:"峰值提前 160 毫秒")?.state == .off)
        input.onFrame?(MusicFrame())
        var packet=MusicFrame(presence:1,strength:0.90)
        let anchor=MusicClock.now()-10.2
        for t in [0.2,0.7,1.2,1.7,2.2,2.55,2.62,2.7] {
            packet.time=t
            if t<=2.2 {
                packet.beatTime=t
                packet.beat+=1
            }
            packet.presentation=anchor+t
            input.onFrame?(packet)
            control.sampleForTest(anchor+t)
        }
        precondition(control.runningDisplayLink && view.concert!.moonY < 50.0)
        let live=control.menu().item(withTitle:"节拍对齐")!.submenu!.items[0].title
        print("Live alignment menu",live)
        precondition(live.contains("120 BPM") && live.contains("500"))
        let launches=control.beatClock.forecasts, phase=control.strokePhase
        let switches=input.changes, count=control.displayCount
        let original=view.concert!
        view.setMotion(false,visible:false)
        control.update(false,tracking:true)
        for i in 1...225 {
            let t=2.7+Double(i)/30
            packet.time=t
            packet.presentation=anchor+t
            packet.bow=MusicPreview.sweep(t)
            if i%15==0 {
                packet.beatTime=t
                packet.beat+=1
            }
            input.onFrame?(packet)
        }
        precondition(control.beatClock.bpm==120 && control.beatClock.forecasts-launches==15)
        precondition(control.displayCount==count && !control.runningDisplayLink && view.concert == nil)
        precondition(control.animationTime>10.19 && control.strokePhase>phase+15)
        view.setMotion(true)
        control.update(true,tracking:true)
        precondition(control.runningDisplayLink && view.concert===original && switches==input.changes)
        precondition(control.beatClock.bpm==120 && control.beatClock.forecasts-launches==15)
        // Artwork creation took real host time while the input above ran
        // at simulated speed. Rejoining should be on the current downslope.
        precondition(abs(control.beatClock.nextBeat-10.7)<0.001 && original.moonY<56)
        let resumed=original.moonY
        control.sampleForTest(anchor+10.4)
        precondition(original.moonY >= resumed && control.beatClock.forecasts-launches==15)
        print("Hidden for 7.5 s, 15 launches, no draws or restarts, current phase",control.animationTime)
        view.setMotion(false,visible:false)
        control.update(false,tracking:true)
        input.onFrame?(MusicFrame())
        precondition(!control.beatClock.active && control.animationTime<0)
        control.toggle()
        precondition(!input.enabled)
        control.toggle()
        precondition(input.enabled && !control.runningDisplayLink)
        view.setMotion(true)
        control.update(false)
        precondition(!input.enabled && !control.runningDisplayLink && view.concert == nil)
        control.update(true)
        print("160 ms preparation, 0 ms peak offset, display clock and cancellation passed")
        control.demonstrate()
        let previous=control.displayCount
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.77))
        print("Display link callbacks, 770 ms",control.displayCount-previous)
        precondition(control.displayCount-previous>=15)
        control.demonstrate()
        precondition(!control.runningDisplayLink)

        if CommandLine.arguments.contains("--benchmark") {
            func cpu() -> Double {
                var stats = rusage()
                getrusage(RUSAGE_SELF,&stats)
                return Double(stats.ru_utime.tv_sec + stats.ru_stime.tv_sec)
                    + Double(stats.ru_utime.tv_usec+stats.ru_stime.tv_usec)*0.000001
            }
            for active in [false,true,false,true] {
                if active { control.demonstrate() }
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.42))
                let start = CACurrentMediaTime(), initial = cpu()
                RunLoop.main.run(until:Date(timeIntervalSinceNow:5.0))
                let percent = (cpu()-initial)/(CACurrentMediaTime()-start)*100
                print("5s offscreen view, active",active,"one core %",percent)
                if active { control.demonstrate() }
            }
        }
        control.update(false)
    }
}
