// Offline numeric tests. No player control, permission prompts or sound files.
import Foundation

@main
struct MeterTests {
    // Drive the same 5 ms level interface as the four analysis filters.
    // Sample it in irregular batches, as when two display refreshes share
    // an audio packet. The grid has no knowledge of the test spacing.
    static func pulseLevels(spacing:Int, uneven:Bool=false) {
        var scanner=PulseScanner(), tracker=BeatClock()
        var time=0.0, upcoming=43, start=0, old = -10.0, count=0
        var f=MusicFrame(presence:1)
        var jitter=[Double](), gaps=[Double]()
        var random:UInt32=129501
        for hop in 1...(spacing*60) {
            time=Double(hop)*0.005
            if hop==upcoming {
                start=hop
                random=random &* 1664525 &+ 1013904223
                upcoming += uneven ? 52+Int((random>>10)%128):spacing
            }
            let hit = start>0 && hop-start<9
            let change = 0.012+0.004*sin(time*3.8)
            let value=SIMD4<Double>(hit ? 0.19:0.038,hit ? 0.14:0.009,change,hit ? 0.039:0.004)
            scanner.read(value,time:time)
            if hop%7==0 { f.pulse=scanner.event }
            if hop%10==0 || hop%10==3 || hop%10==7 {
                f.time=time
                let pose=tracker.advance(f,leadMS:0)
                if pose.beatTime != old {
                    if old > 0 { gaps.append(pose.beatTime-old) }
                    old=pose.beatTime
                    count+=1
                    let k=(old-0.215)/(Double(spacing)*0.005)
                    jitter.append(abs(k-k.rounded())*Double(spacing)*5)
                }
            }
        }
        print("Level batches",spacing,"uneven",uneven,"jumps",count,"median phase error ms",jitter.isEmpty ? -1:jitter.sorted()[jitter.count/2])
        if uneven {
            precondition(count < 9)
        } else {
            precondition(count>=52 && count<=57)
            precondition((jitter.max() ?? 999)<6)
            precondition(gaps.allSatisfy{abs($0-Double(spacing)*0.005)<0.012})
        }
    }
    static func sustainedWithDrums(_ spacing: Double) {
        // Stable attacks with uneven timing, interleaved weaker swells,
        // an omitted attack, and continuous background sustain.
        var f = MusicFrame(presence:1,accent:0.84,voice:0.5)
        f.bow.pressure = 0.65
        var predict = BeatClock(), shown = 0, onsets = 0, lifts = 0
        var hit = 0.22, prior = -2.0, windups = [Double]()
        let end = hit+spacing*35+0.07
        for n in 0..<Int(end*30) {
            f.time = Double(n)/30
            if f.time >= hit {
                if onsets != 19 {
                    f.beat += 1
                    f.beatTime = hit
                    f.accentTime = hit
                    f.strength = 0.83
                }
                onsets += 1
                hit = 0.22+spacing*Double(onsets)+0.009*sin(2.51*Double(onsets))
            } else if hit-f.time < 0.52*spacing && f.time-f.hintTime > 0.86*spacing {
                f.hintTime = f.time
                f.hintWeight = 0.43
            }
            let pose = predict.advance(f,leadMS:0)
            if pose.beat != shown {
                shown = pose.beat
                precondition(pose.beatTime-prior > 0.145)
                prior = pose.beatTime
                if predict.isPredicting {
                    let lead = pose.beatTime-f.time
                    windups.append(lead)
                    if (0.118...0.161).contains(lead) { lifts += 1 }
                }
            }
        }
        print("Mixed sustain",spacing,"attacks",onsets,"jumps",shown,"windups",lifts,"confirmed",predict.corrections)
        precondition((30...33).contains(shown) && lifts >= 27 && predict.corrections >= 27)
        precondition(windups.allSatisfy { $0 <= 0.161 && $0 >= 0.115 })
    }
    // Nonperiodic transients must not be taken as a continuous metronome.
    static func scattered(sustained: Bool) -> Int {
        var random: UInt32 = 20511
        func fraction() -> Double {
            random = random &* 1664525 &+ 1013904223
            return Double(random >> 8)/16777216
        }
        var f = MusicFrame(presence:1), clock = BeatClock()
        var hit = 0.18, detail = 0.35, displayed = 0
        for n in 0..<3900 {
            f.time = Double(n)/30
            f.bow.pressure = sustained ? 0.62:0
            if f.time >= hit {
                f.beatTime = hit
                f.beat += 1
                f.strength = 0.64+0.34*fraction()
                if !sustained && fraction() > 0.58 {
                    f.accent = 0.7
                    f.accentTime = hit
                }
                hit += 0.240+0.70*fraction()
            }
            if f.time >= detail {
                f.hintTime = detail
                f.hintWeight = 0.4
                detail += 0.143+0.31*fraction()
            }
            displayed = clock.advance(f,leadMS:0).beat
        }
        print("Scattered, sustained",sustained,"events",f.beat,"shown",displayed,"predictions",clock.forecasts,"matches",clock.corrections)
        return clock.forecasts
    }
    // Only dimensionless spectral shapes enter the tracker. No musical
    // score, audio synthesis, playback or external reference is involved.
    static func checkBows(binHz: Double) {
        let count = Int(4500/binHz)+5
        let meter = BowTracker(binHz:binHz,hop:0.015,bins:count)
        func shape(_ frequency: Double, _ level: Double, count n: Int = 6, noise: Double = 0) -> BowFrame {
            var bins = [Float](repeating:Float(noise),count:count)
            if frequency > 0 {
                for multiple in 1...n {
                    let x = frequency/binHz*Double(multiple)
                    let center = Int(x.rounded())
                    for slot in (center-2)...(center+2) where bins.indices.contains(slot) {
                        let d = Double(slot)-x
                        bins[slot] += Float(level*exp(-0.88*d*d)/(0.50+0.50*Double(multiple)))
                    }
                }
            }
            bins.withUnsafeBufferPointer { meter.read($0) }
            return meter.motion
        }
        for i in 0..<80 {
            let isolated = shape(345,0.05,count:1)
            precondition(isolated.pressure == 0)
            let crash = shape(0,0,noise:(i%4 == 1 ? 0.11:0.002))
            precondition(crash.pressure == 0)
        }
        meter.reset()
        for i in 0..<80 {
            let short = shape(251,i%14 < 2 ? 0.11:0)
            precondition(short.pressure < 0.03)
        }
        var onset = -1
        for i in 0..<42 {
            let f = shape(210,0.013)
            if f.pressure > 0.12 && onset < 0 { onset = i }
        }
        let low = meter.motion
        precondition((2...9).contains(onset) && low.pressure > 0.65 && low.register < -0.15)
        var rising = 0.0, falling = 0.0, change = 0.0
        for i in 0..<56 {
            let f = shape(210+Double(i)*5.7,0.02+0.001*Double(i))
            rising = max(rising,f.bend)
            change = max(change,f.swell)
        }
        let high = meter.motion
        for i in 0..<55 {
            let f = shape(525-Double(i)*5.7,0.068-0.001*Double(i))
            falling = min(falling,f.bend)
        }
        let thin = meter.motion
        print("Sustain",binHz,"Hz/bin, attack step",onset,"rise / fall",rising,falling,"levels",low.pressure,high.pressure,thin.pressure)
        precondition(high.register > 0.12 && rising > 0.48 && falling < -0.48 && change > 0.1)
        precondition(high.travel > low.travel+1 && thin.pressure < high.pressure-0.18)
        for _ in 0..<40 { _ = shape(218,0.045) }
        let before = meter.motion
        let overlap = shape(218,0.045,noise:0.028)
        precondition(overlap.pressure > before.pressure*0.70 && overlap.pressure <= before.pressure+0.02)
        for _ in 0..<40 { _ = shape(0,0) }
        let stopped = meter.motion
        for _ in 0..<40 { _ = shape(0,0,noise:0.011) }
        precondition(stopped.pressure == 0 && meter.motion.travel == stopped.travel)
    }

    static func checkForecast(period: Double, lead: Int, omit: Int = -1) {
        var input = MusicFrame(), predictor = BeatClock()
        var first = -1.0, next = 0.16, prior = -1.0, actual = 0, previous = 0
        var advance = [Double]()
        input.presence = 1
        input.strength = 1
        input.accent = 0.84
        for frame in 0..<Int(ceil((0.16+period*23+0.044)*30)) {
            input.time = Double(frame)/30
            if input.time >= next {
                if actual != omit {
                    input.beat += 1
                    input.beatTime = next
                    input.accentTime = next
                }
                actual += 1
                next += period
            }
            let output = predictor.advance(input,leadMS:lead)
            if output.beat != previous && output.beatTime <= 0.16+period*23+0.044 {
                if first < 0 { first = input.time }
                precondition(input.time-prior > 0.12, "double hit")
                if predictor.isPredicting {
                    // The first three points establish the pulse. No retroactive jumps.
                    let target = 0.16+period*Double(output.beat+2)
                    advance.append(target-output.beatTime)
                }
                previous = output.beat
                prior = input.time
            }
        }
        print("Grid",Int((60/period).rounded()),"BPM",lead,"ms, predictions",advance.count,"confirmed",predictor.corrections,"jumps",previous)
        precondition(first >= 0.16+period*2 && previous == 21)
        precondition(advance.count>=19 && predictor.corrections>=18)
        precondition(advance.allSatisfy{abs($0-Double(lead)*0.001)<0.001})
        input.presence = 0
        _ = predictor.advance(input,leadMS:lead)
        precondition(!predictor.active)
    }
    static func main() {
        for step in [65,87,100,117,142,173] { pulseLevels(spacing:step) }
        pulseLevels(spacing:135,uneven:true)
        precondition(scattered(sustained:false) < 15)
        precondition(scattered(sustained:true) < 4)
        for spacing in [0.34,0.49,0.68,0.83] { sustainedWithDrums(spacing) }
        for size in [44100.0/2048,48000.0/2048,32000.0/1024,8000.0/512] { checkBows(binHz:size) }
        for step in [0.34,0.40,0.47,0.50,0.61,0.83] { checkForecast(period:step,lead:0); checkForecast(period:step,lead:160) }
        checkForecast(period:0.5,lead:80,omit:12)
        checkForecast(period:0.5,lead:0)
        checkForecast(period:0.5,lead:-20)
        checkForecast(period:0.47,lead:240)
        var tracker = BeatClock(), reading = MusicFrame()
        reading.presence = 1
        reading.strength = 0.89
        var upcoming = 0.24, number = 0, previousCrest = -10.0
        for n in 0..<460 {
            reading.time = Double(n)/30
            if reading.time >= upcoming {
                reading.beatTime = upcoming
                reading.beat += 1
                number += 1
                upcoming += (number < 12 ? 0.49 : 0.366) + Double(number%3-1)*0.012
            }
            let pose = tracker.advance(reading,leadMS:0)
            if pose.beatTime != previousCrest {
                precondition(pose.beatTime-previousCrest>0.125)
                previousCrest = pose.beatTime
            }
        }
        print("Reacquired after jitter and tempo change",tracker.bpm,"BPM")
        precondition((158...170).contains(tracker.bpm))
        for _ in 0..<85 {
            reading.time += 1.0/30
            _ = tracker.advance(reading,leadMS:0)
        }
        precondition(!tracker.active)
        for id in ["com.netease.163music","com.netease.163music.helper.renderer",
                   "com.apple.Music","com.tencent.QQMusicMac","com.spotify.client",
                   "com.colliderli.iina","org.videolan.vlc"] {
            precondition(PlayerCatalog.title(for:id,selected:nil) != nil)
        }
        for id in ["com.netease.163music2","com.apple.MusicLibrary","com.apple.Safari",
                   "com.tencent.xinWeChat","us.zoom.xos","com.apple.systemsoundserver",""] {
            precondition(PlayerCatalog.title(for:id,selected:nil) == nil)
        }
        precondition(PlayerCatalog.title(for:"my.player.helper",selected:"my.player") != nil)
        precondition(PlayerCatalog.title(for:"com.apple.music",selected:"my.player") == nil)
        precondition(PlayerCatalog.title(for:"my.player",selected:"") == nil)
        for player in PanelPlayer.allCases {
            for id in player.identifiers {
                precondition(PanelPlayer.main(id.uppercased()) == player)
                for suffix in ["",".helper",".helper.renderer",".Renderer",".helper.audio"] {
                    let key = id.uppercased()+suffix
                    precondition(PlayerCatalog.audioTitle(bundle:key,selected:nil,process:{fatalError()}) == player.title)
                    precondition(PlayerCatalog.title(for:key,selected:id) == player.title)
                    if !suffix.isEmpty { precondition(PanelPlayer.main(key) == nil) }
                }
                precondition(PlayerCatalog.title(for:id+".helperXYZ",selected:nil) == nil)
                precondition(PlayerCatalog.title(for:id+".other",selected:nil) == nil)
            }
        }
        for id in ["com.tencent.qq","com.tencent.mqq","com.tencent.QQMusicMacBeta","com.tencent.QQMusicMac2","com.tencent.xinWeChat",""] {
            precondition(PanelPlayer.main(id) == nil)
            precondition(PlayerCatalog.audioTitle(bundle:id,selected:nil,process:{nil}) == nil)
        }
        precondition(PlayerCatalog.title(for:"com.tencent.QQMusicMac",selected:"com.netease.163music") == nil)
        precondition(PlayerCatalog.title(for:"com.netease.163music",selected:"com.tencent.QQMusicMac") == nil)
        print("Player allowlist, helper and explicit selection passed")

        for step in [31,38,50,69,89] {
            var meter = MusicDetector()
            let interval = step*2
            for n in 0..<(interval*24) {
                let peak = n%interval < 10
                let volume: Double = n < interval*12 ? 0.043:0.29
                meter.read(level:volume*(peak ? 1.0:0.32),low:volume*(peak ? 0.84:0.04),
                           middle:volume*0.21,high:volume*(n%14 == 0 ? 0.12:0.015),dt:0.005)
                precondition(meter.frame.beat == 1+n/interval,"onset lost at \(step), \(n)")
                if n%interval == 6 {
                    precondition(meter.frame.time-meter.frame.accentTime < 0.05)
                    precondition(meter.frame.accent > 0)
                }
                precondition((0...1).contains(meter.frame.shimmer) && (0...1).contains(meter.frame.voice))
            }
            print("Attack spacing",step*10,"ms —",meter.frame.beat,"detected")
        }
        var d = MusicDetector()
        for _ in 0..<100 { d.read(level:0.00001,low:0,middle:0,high:0) }
        precondition(d.frame.presence == 0)
        for _ in 0..<100 { d.read(level:0.2,low:0,middle:0,high:0.2) }
        precondition(d.frame.beat == 0 && d.frame.shimmer > 0.5 && d.frame.voice == 0)
        for _ in 0..<100 { d.read(level:0.4,low:0,middle:0.4,high:0) }
        precondition(d.frame.voice > 0.9 && d.frame.shimmer < 0.005 && d.frame.accent == 0)
        let idle = d.frame.beat
        for _ in 0..<400 { d.read(level:0.4,low:0,middle:0.4,high:0) }
        precondition(d.frame.beat == idle)
        for _ in 0..<100 { d.read(level:0,low:0,middle:0,high:0) }
        precondition(d.frame.beat == 0 && d.frame.presence == 0 && d.frame.time == 0)
        d.read(level:0.1,low:0.1,middle:0,high:0)
        precondition(d.frame.beat == 1 && d.frame.accent > 0.5)
        print("Sustained input, brightness, mouth, quiet gate and restart passed")
        var stamp = MusicFrame()
        stamp.time = 2
        stamp.inputTime = 19
        stamp.presence=1
        var timeline=PlaybackTimeline()
        let wired=MusicClock.stamp(stamp,latency:0.005)
        timeline.record(wired,now:19.004)
        precondition(abs(timeline.sample(at:19.015).time-2.010)<0.00001)
        let wireless=MusicClock.target(stamp,latency:0.130)
        precondition(abs(wireless-19.119)<0.00001)
        timeline.record(MusicClock.stamp(stamp,latency:0.130),now:wireless)
        precondition(abs(timeline.sample(at:19.13).time-2)<0.00001)
        var lastFrame=2.0
        for i in 1...360 {
            let age = Double(i)/60
            if i%2==0 {
                stamp.time=2+age
                stamp.inputTime=19+age+0.001*sin(age*61)
                timeline.record(MusicClock.stamp(stamp,latency:0.13),now:19.119+age)
            }
            let t=timeline.sample(at:19.13+age).time
            precondition((0.015...0.018).contains(t-lastFrame))
            lastFrame=t
        }
        print("Clock, 360 display targets from 180 inputs, and delayed output scheduling passed")

        // Single-sample impulse response and zero padding probe filter state,
        // boundary handling and decay. They never go to an output device.
        for rate in [44100,48000,96000] {
            var meter = MusicMeter(rate:Double(rate))
            var values = [Float](repeating:0,count:rate/100)
            values[7] = .nan
            values[8] = .infinity
            values[36] = 1
            values.withUnsafeBufferPointer {
                meter.push(UnsafeBufferPointer(rebasing:$0.prefix(43)))
                precondition(meter.frame.time == 0)
                meter.push(UnsafeBufferPointer(rebasing:$0.dropFirst(43)))
            }
            precondition(meter.frame.presence > 0 && meter.frame.shimmer > 0.1)
            let zeros = [Float](repeating:0,count:rate)
            zeros.withUnsafeBufferPointer { meter.push($0) }
            precondition(meter.frame.presence == 0)
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<1000 { values.withUnsafeBufferPointer { meter.push($0) } }
            let elapsed = ProcessInfo.processInfo.systemUptime-start
            precondition(meter.frame.shimmer.isFinite && meter.frame.presence > 0.9)
            print("Sample rate",rate,"10 s filter + detector, ms",elapsed*1000)
        }
    }
}
