import Foundation

// The beat grid follows recurring accents, not every local change in
// volume. The audio callback extracts only the latest transient, with a
// bounded cost per hop. Tempo and phase decisions run on the UI side.
struct PulsePoint {
    var time = -10.0
    var weight = 0.0
    var bass = 0.0
    var edge = 0.0
}

struct PulseScanner {
    private var fast = SIMD4<Double>.zero
    private var mean = SIMD4<Double>.zero
    private var peak = SIMD4<Double>(repeating:0.0004)
    private var previous = 0.0, maximum = 0.0
    private var began = -1.0, lastEdge = -1.0
    private var candidate = PulsePoint()
    private(set) var event = PulsePoint()

    mutating func read(_ levels: SIMD4<Double>, time: Double) {
        guard time > 0 else {
            if previous > 0 || event.time > 0 { self = PulseScanner() }
            return
        }
        fast += 0.56*(levels-fast)
        peak = pointwiseMax(levels,pointwiseMax(SIMD4<Double>(repeating:0.0004),peak*0.994))
        let ratio = pointwiseMax(.zero,pointwiseMin(SIMD4<Double>(repeating:2),(fast-mean)/(mean+peak*0.15)))
        mean += (fast-mean)*0.113
        let size = ratio.x*0.15+ratio.y*0.40+ratio.z*0.16+ratio.w*0.29
        if size > 0.115 && (previous <= 0.115 || time-began > 0.058) { began = time }
        if size > previous && size > 0.13 && size > maximum && fast.x > 0.00022 {
            // Pick the leading edge of the strongest part of a short
            // attack. This keeps high and low portions of one hit together.
            if time-lastEdge > 0.057 { lastEdge = time }
            maximum = size
            let origin = max(began,lastEdge,time-0.020)
            candidate = PulsePoint(time:origin, weight:size, bass:ratio.y,edge:ratio.w)
        }
        if maximum > 0 && (size < maximum*0.78 || time-lastEdge >= 0.035) {
            // The initial buffer often begins partway through an already
            // loud sound. Do not make the attachment time a phase reference.
            if candidate.time > 0.070 && candidate.time-event.time >= 0.066 { event = candidate }
            maximum = 0
        }
        previous = size
    }
}

// Estimate the phase from the concentration of weighted attack times on
// the unit circle. The second harmonic allows a softer offbeat halfway
// between principal beats. Regression then refines the period using the
// strongest nearby event in each cycle. No song-specific tempo or phase.
private struct GridFit {
    var period = 0.0, anchor = 0.0, score = 0.0, purity = 0.0
    var coverage = 0.0, deviation = 1.0, count = 0, span = 0
    var recent = 0, strong = 0, elapsed = 0.0, weight = 0.0
    var canStart: Bool {
        guard count >= 3, span >= 2, recent >= 2, strong >= 3 else { return false }
        if count == 3 {
            return span == 2 && deviation < 0.001 && purity > 0.94 && coverage > 0.95
        }
        if count == 4 {
            return strong == 4 && coverage >= 0.92 && deviation < 0.009 && purity >= 0.79
        }
        return strong >= 4 && coverage >= 0.67 && deviation < min(period*0.056,0.022) &&
            purity > (count<7 ? 0.77:0.65) && score > 0.44
    }
}

private struct PulseHistory {
    struct Entry {
        let at: Double
        let power: Double
    }
    var events = [Entry]()
    mutating func append(_ point: PulsePoint) {
        guard point.time >= 0, point.weight > 0.09 else {return}
        let strength = min(1.55,point.weight)*(1+0.06*min(1,point.bass))
        let value = Entry(at:point.time,power:strength*sqrt(strength))
        if let e = events.last, point.time-e.at < 0.060 {
            if value.power > e.power && point.time >= e.at { events[events.count-1] = value }
            return
        }
        events.append(value)
        while events.count > 170 || events[0].at < point.time-12 { events.removeFirst() }
    }

    private func fitted(_ p:Double, phase:Double, start:Int,
                        at now:Double, total:Double, coherence:Double) -> GridFit {
        let first = events[start].at
        let gate = min(0.074,p*0.15)
        var root = phase, period = p, result = GridFit()
        for pass in 0...1 {
            var w=0.0, wx=0.0, wy=0.0, wxx=0.0, wxy=0.0, wyy=0.0
            var earliest = -999, latest = -999, recent = 0, count=0
            var current = Int.min, high = 0.0, offset = 0.0, mass = 0.0
            var aligned = 0.0, even = 0.0, strong = 0
            func closeCycle() {
                guard high > 0 else { return }
                let x=Double(current), y=offset
                w += high; wx += high*x; wy += high*y
                wxx += high*x*x; wxy += high*x*y; wyy += high*y*y
                aligned += mass
                if current%2 == 0 { even += mass }
                if mass > 0.21 { strong += 1 }
                if count == 0 { earliest = current }
                latest = current; count += 1
                if root+x*period > now-period*3.22 {recent += 1}
            }
            for i in start..<events.count {
                let e=events[i]
                let k=Int(((e.at-root)/period).rounded())
                let d=e.at-(root+Double(k)*period)
                guard abs(d)<gate else {continue}
                if k != current {
                    closeCycle()
                    current=k; high=0
                }
                let fit=e.power*(1-0.73*(d/gate)*(d/gate))
                if fit>high { high=fit; offset=d; mass=e.power }
            }
            closeCycle()
            let variance = w*wxx-wx*wx
            guard count>=3, variance>0.0000001 else { return GridFit() }
            let slope = (w*wxy-wx*wy)/variance
            let bias = (wy-slope*wx)/w
            let deviation = sqrt(max(0,(wyy-bias*wy-slope*wxy)/w))
            let span = latest-earliest
            let coverage = Double(count)/Double(span+1)
            let purity = aligned/max(total,0.00001)
            root += bias
            period += max(-0.016,min(0.016,slope))
            if pass==1 {
                let consistency = exp(-0.45*pow(deviation/0.026,2))
                let pace = 1-0.11*min(1,abs(log2(period/0.53)))
                let balance = min(even,aligned-even)/max(0.001,aligned)
                let evenness = period < 0.45 ? min(1,0.56+1.72*balance):1
                let fit = (0.5*coherence+0.5*purity)*(0.43+0.57*coverage)*consistency*pace*evenness
                result = GridFit(period:period,anchor:root,score:fit,purity:purity,
                                 coverage:coverage,deviation:deviation,count:count,span:span,
                                 recent:recent,strong:strong,elapsed:now-first,weight:aligned)
            }
        }
        return result
    }

    func best(at now: Double, seconds:Double, near established:Double=0) -> GridFit {
        guard events.count>=3 else {return GridFit()}
        let first=events.firstIndex { $0.at >= now-seconds } ?? events.count
        guard first+2 < events.count else {return GridFit()}
        var total=0.0
        for i in first..<events.count { total += events[i].power }
        guard total>0.35 else {return GridFit()}
        var winner=GridFit()
        let middle = established > 0 ? Int((60/established).rounded()):0
        let range = middle > 0 ? max(65,middle-4)...min(195,middle+4) : 66...192
        for bpm in range {
            let p=60.0/Double(bpm)
            let scale=2*Double.pi/p
            var x=0.0,y=0.0,x2=0.0,y2=0.0
            for i in first..<events.count {
                let e=events[i]
                let phase=(e.at-now)*scale
                let a=cos(phase), b=sin(phase)
                x+=a*e.power; y+=b*e.power
                x2+=(a*a-b*b)*e.power; y2+=2*a*b*e.power
            }
            let base=hypot(x,y)/total, sub=hypot(x2,y2)/total
            let coherence=0.80*base+0.20*sub
            if established == 0 && coherence < 0.30 {continue}
            var angle=atan2(y,x)
            if sub>0.48 {
                var half=0.5*atan2(y2,x2)
                if cos(half-angle)<0 {half += .pi}
                angle=half
            }
            let fit=fitted(p,phase:now+angle/scale,start:first,at:now,total:total,coherence:coherence)
            guard (0.307...0.924).contains(fit.period),
                  established>0 || fit.canStart else { continue }
            if fit.score>winner.score {winner=fit}
        }
        return winner
    }
}

// A launch is committed once, at the start of its preparation. Later
// observations correct the following cycle. A surprise transient can still
// light the road but cannot request another jump.
struct BeatClock {
    static let immediate = -999
    static let preparation = 0.160
    private var history = PulseHistory()
    private var lastInput = MusicFrame(), lastEvent = -1.0
    private var rival = GridFit(), rivalSince = -10.0, lastQuality = -1.0
    private var lastChange = -10.0
    private var tentative = GridFit(), verifyAt = -1.0, verifyLeft = 0, conflicting = 0.0
    private var lastFit = -10.0, lastSupport = -10.0, lastStrong = -10.0
    private var next = -10.0, anchor = -10.0, launched = -10.0
    private var lastPeak = -10.0, power = 0.0, lastPeriod = 0.5
    private var slot = 0, seen = 0, confirmed = false
    private var low = [0.68,0.42,0.58,0.42]
    private var aligned = 0, confidence = 0.0, meanGain = 0.75
    private(set) var period = 0.0, error = 0.0, measuredLead = 0.0
    private(set) var forecasts = 0, corrections = 0
    private(set) var isPredicting = false
    var active: Bool { period > 0 }
    var bpm: Int { active ? Int((60/period).rounded()):0 }
    var nextBeat: Double { next }

    private mutating func release() {
        period=0
        next = -10; anchor = -10; lastSupport = -10
        aligned=0; confidence=0; isPredicting=false
        tentative=GridFit(); conflicting=0
    }

    private mutating func acquire(_ fit:GridFit, at now:Double) {
        period = fit.period
        next = fit.anchor + floor((now-fit.anchor)/period+1)*period
        anchor = next-period
        lastSupport = now
        lastQuality = now
        lastChange = now
        rival = GridFit()
        tentative=GridFit(); conflicting=0
        aligned = fit.count
        confidence = min(1,fit.score*1.14)
        lastFit=now
        slot=0
        low=[0.62,0.43,0.56,0.43]
    }

    private mutating func observe(_ point:PulsePoint, at now:Double) {
        guard point.time>=0, point.time>lastEvent+0.03 else {return}
        lastEvent=point.time
        history.append(point)
        if point.weight > 0.31 { lastStrong=point.time }
        // Validate against an attack that was *not* used for estimation.
        // A chance fit in a free phrase must not make the boat take off.
        if !active && tentative.period>0 {
            let radius=min(0.036,tentative.period*0.085)
            if abs(point.time-verifyAt)<radius && point.weight>0.24 {
                verifyLeft-=1
                if verifyLeft>0 {verifyAt+=tentative.period}
                else {acquire(tentative,at:now)}
                return
            }
            if point.time<verifyAt+radius { return }
            tentative=GridFit()
        }
        if active {
            let d = (point.time-anchor)/period
            let n = Int(d.rounded())
            let offset=point.time-(anchor+Double(n)*period)
            let tolerance = min(0.075,period*0.15)
            if abs(offset)>tolerance && abs(offset)<period*0.39 && point.weight>0.62 {
                conflicting+=min(1,point.weight)
            }
            if abs(offset) < tolerance && point.weight > 0.135 && point.time-lastSupport > period*0.46 {
                let confidenceGain = min(1,point.weight*1.25)
                conflicting=max(0,conflicting-1.28*confidenceGain)
                lastSupport=point.time
                aligned+=1
                confidence=min(1,0.91*confidence+0.09*(0.48+0.52*confidenceGain))
                meanGain=0.78*meanGain+0.22*confidenceGain
                let idx=((slot+n)%4+4)%4
                low[idx]=0.53*low[idx]+0.47*min(1,point.bass*0.72)
                if !confirmed && abs(point.time-launched) <= tolerance {
                    confirmed=true
                    corrections+=1
                    error=point.time-launched
                    measuredLead=point.time-lastPeak
                }
                let drift = min(0.036,max(-0.036,offset))
                let correction = drift*(aligned>8 ? 0.115:0.22)*confidenceGain
                next += correction
                anchor += correction
            }
        }
        guard now-lastFit >= (active ? 0.32:0.082) else {return}
        lastFit=now
        if active {
            let fit=history.best(at:point.time,seconds:10,near:period)
            if fit.count>=4 && fit.purity>0.32 && fit.score>0.18 &&
                abs(fit.period-period)<period*0.054 {
                let predicted = fit.anchor+((next-fit.anchor)/fit.period).rounded()*fit.period
                let offset=predicted-next
                if abs(offset) < period*0.22 {
                    if fit.purity>0.41 && fit.score>0.25 && fit.recent>=1 { lastQuality=now }
                    let adjustment=max(-0.0024,min(0.0024,(fit.period-period)*(aligned>14 ? 0.20:0.48)))
                    let shift=max(-0.008,min(0.008,offset*(aligned>14 ? 0.19:0.34)))
                    period+=adjustment
                    next+=shift
                    anchor=next-period
                }
            }
            // A new speed has to be independently convincing across
            // several observations. A single displaced snare cannot switch it.
            if now-lastChange > 2.0 {
                let fresh=history.best(at:point.time,seconds:3.6)
                if fresh.count>=5 && fresh.score>0.62 && fresh.purity>0.75 &&
                    fresh.coverage>0.79 && abs(fresh.period-period)>period*0.053 {
                    if abs(rival.period-fresh.period)>0.025*fresh.period {
                        rival=fresh; rivalSince=now
                    } else if now-rivalSince>min(0.64,fresh.period*1.33) {
                        history.events.removeAll { $0.at < now-3.6 }
                        acquire(fresh,at:now)
                    }
                } else { rival=GridFit() }
            }
        } else {
            var fit=history.best(at:point.time,seconds:7.8)
            if !fit.canStart && now-lastStrong<0.5 {
                let fresh=history.best(at:point.time,seconds:3.35)
                if fresh.score>0.65 && fresh.deviation<0.011 && fresh.purity>0.80 {fit=fresh}
            }
            if fit.canStart {
                if fit.deviation<0.0008 && fit.purity>0.96 && fit.coverage>0.99 {
                    acquire(fit,at:now)
                } else {
                    tentative=fit
                    // A looser phase fit or a run with missing cycles needs
                    // two independent confirmations before it can move a craft.
                    verifyLeft=fit.score>=0.66 && fit.coverage>=0.80 && fit.deviation<0.018 ? 1:2
                    verifyAt=fit.anchor+(floor((point.time+0.075-fit.anchor)/fit.period)+1)*fit.period
                }
            }
        }
    }

    mutating func advance(_ m:MusicFrame, leadMS:Int) -> MusicFrame {
        if m.presence <= 0 || m.time+0.10<lastInput.time {
            self=BeatClock()
        }
        guard m.presence>0 else {return m}
        let beat=m.beat != lastInput.beat
        let accent=m.accentTime != lastInput.accentTime
        defer { lastInput=m }
        if leadMS == Self.immediate { return m }
        if let pulse=m.pulse {
            observe(pulse,at:m.time)
        } else if beat || accent {
            let at = beat ? m.beatTime:m.accentTime
            let bass=abs(m.accentTime-at)<0.065 ? m.accent:0
            let bowed=m.bow.pressure>0.23 && bass==0 && m.strength<0.89
            observe(PulsePoint(time:at,weight:bowed ? 0.23:max(0.72,m.strength),bass:bass),at:m.time)
        } else if m.hintTime != lastInput.hintTime && m.hintWeight>0 {
            observe(PulsePoint(time:m.hintTime,weight:m.hintWeight*0.6),at:m.time)
        }
        if active {
            // A well established pulse can cross a quiet measure when the
            // broader pattern still agrees. A new or weakening grid cannot.
            let trusted = aligned>=6 && m.time-lastQuality < 2.1
            let patience = trusted ? 8.20:(aligned>=8 ? 4.2:2.45)
            if conflicting>3.35 || m.time-lastSupport > period*patience || m.quiet>0.19 ||
               m.time-lastEvent>max(1.25,period*3.55) ||
               m.time-lastQuality>max(3.0,period*7.5) { release() }
        }
        if active {
            let lead=min(period*0.72,Double(leadMS)*0.001)
            let peak=next-lead
            if m.time>=peak-Self.preparation {
                let missing = max(0,(next-lastSupport)/period-1.15)
                let enoughRoom=peak-lastPeak>max(0.22,period*0.63)
                if enoughRoom && m.time<peak-0.048 && m.quiet<0.12 {
                    seen+=1
                    forecasts+=1
                    launched=next
                    lastPeak=peak
                    confirmed=false
                    lastPeriod=period
                    let beatInBar = low[(slot+1)%4]
                    let dynamics=0.72+0.12*meanGain+0.22*beatInBar
                    power=min(1,dynamics)*(1-min(0.46,missing*0.18))
                    isPredicting=true
                }
                anchor=next
                next+=period
                slot=(slot+1)%4
            }
        }
        var pose=m
        pose.beat=seen
        pose.beatTime=lastPeak
        pose.strength=power
        pose.period=lastPeriod
        pose.regularity=active ? confidence:0
        return pose
    }
}
