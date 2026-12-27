import Foundation

// Scalar motion data only. A display frame can skip audio blocks without losing
// the time of the last kick, or starting the same jump a second time.
struct MusicFrame {
    var time = 0.0
    var presence = 0.0
    var beat = 0
    var beatTime = -10.0
    var strength = 0.0
    var accentTime = -10.0
    var accent = 0.0
    var voice = 0.0
    var shimmer = 0.0
    var inputTime = 0.0
    var submitted = 0.0
    var hintTime = -10.0
    var hintWeight = 0.0
    var quiet = 0.0
    var bow = BowFrame()
    var pulse: PulsePoint?
    var regularity = 0.0
    var period = 0.50
    var presentation = 0.0
}

enum MusicStyle: Int, CaseIterable {
    case off, gentle, natural, lively
    var name: String { ["关闭", "轻柔", "自然", "活泼"][rawValue] }
    var amount: Double { [0, 0.56, 1, 1.28][rawValue] }
}

private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

// Two-pole Butterworth sections. Coefficients are set once for the actual
// device rate. These filters are separate from the small spectral window.
private struct Section {
    private let b0, b1, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0
    init(_ cut: Double, _ rate: Double, high: Bool = false) {
        let k = tan(.pi * min(0.43, cut/rate))
        let norm = 1 / (1 + sqrt(2.0)*k + k*k)
        b0 = (high ? 1 : k*k)*norm
        b1 = (high ? -2 : 2)*b0
        a1 = 2*(k*k - 1)*norm
        a2 = (1 - sqrt(2.0)*k + k*k)*norm
    }
    @inline(__always) mutating func pass(_ x: Double) -> Double {
        let y = b0*x + z1
        z1 = b1*x - a1*y + z2
        z2 = b0*x - a2*y
        return y
    }
}

struct MusicMeter {
    // Input is float PCM from the private mono mix. The percussion path
    // overlaps two half-windows for a 5 ms hop without
    // letting the phase of a bass note dominate its energy estimate.
    private var dc, low, bodyHP, bodyLP, top: Section
    private var n = 0
    private var wide = 0.0, bass = 0.0, body = 0.0, high = 0.0
    private var prior = SIMD4<Double>.zero
    private let length: Int
    private let step: Double
    private var detector = MusicDetector()
    private let strings: StringMeter
    private var scanner = PulseScanner()
    var frame: MusicFrame {
        var value = detector.frame
        value.bow = strings.motion
        value.pulse = scanner.event
        return value
    }
    var partial: Int { n }
    init(rate: Double) {
        length = Int((rate/200).rounded())
        step = Double(length)/rate
        strings = StringMeter(rate:rate)
        dc = Section(28,rate,high:true)
        low = Section(156,rate)
        bodyHP = Section(290,rate,high:true)
        bodyLP = Section(2900,rate)
        top = Section(4900,rate,high:true)
    }

    mutating func push(_ samples: UnsafeBufferPointer<Float>) {
        for raw in samples {
            let x = dc.pass(raw.isFinite ? Double(raw) : 0)
            let b = low.pass(x), m = bodyLP.pass(bodyHP.pass(x)), h = top.pass(x)
            wide += x*x
            bass += b*b
            body += m*m
            high += h*h
            n += 1
            if n == length {
                let current = SIMD4(wide,bass,body,high)
                let power = (prior+current) / Double(2*n)
                let rms = power.squareRoot()
                detector.read(level:rms.x,low:rms.y,middle:rms.z,high:rms.w,dt:step)
                scanner.read(rms,time:detector.frame.time)
                prior = current
                n=0
                wide=0
                bass=0
                body=0
                high=0
            }
        }
        strings.push(samples,audible:detector.frame.presence > 0)
    }
}

struct MusicDetector {
    private(set) var frame = MusicFrame()
    private var bassFloor = 0.0, bodyFloor = 0.0, levelFloor = 0.0
    private var fastLow = 0.0, fastBody = 0.0, fastWide = 0.0
    private var levelPeak = 0.001, bodyPeak = 0.001, highPeak = 0.001
    private var previousTop = 0.0, silence = 0.0
    private var tempo = 0.46, confidence = 0
    private var edge = false

    // All thresholds except the quiet gate are relative to recent energy.
    // A sustained note fades into its baseline. A high-only attack does not
    // trigger a vessel. A low attack can still ripple between two main beats.
    mutating func read(level: Double, low: Double, middle: Double, high: Double, dt: Double = 0.01) {
        if level > 0.00016 {
            silence = 0
        } else {
            silence += dt
            if silence > 0.85 {
                if frame.presence > 0 || frame.time > 0 { self = MusicDetector() }
                return
            }
        }
        if level <= 0.00016 && frame.presence == 0 { return }
        frame.time += dt
        frame.quiet = silence
        frame.presence = silence < 0.18 ? min(1,frame.presence+dt*5.5) : max(0,frame.presence-dt*1.65)
        // Keep the same wall-clock release and adaptation at both hop sizes.
        let half = dt < 0.0075
        func decay(_ coefficient: Double) -> Double { half ? sqrt(coefficient) : coefficient }
        levelPeak = max(level,0.0008,levelPeak*decay(0.993))
        bodyPeak = max(middle,0.00045,bodyPeak*decay(0.989))
        highPeak = max(high,0.00025,highPeak*decay(0.986))
        fastLow += (low-fastLow)*(half ? 0.49:0.61)
        fastBody += (middle-fastBody)*(half ? 0.42:0.53)
        fastWide += (level-fastWide)*(half ? 0.48:0.59)
        let bassRise = (fastLow-bassFloor)/max(bassFloor,levelPeak*0.13)
        let midRise = (fastBody-bodyFloor)/max(bodyFloor,levelPeak*0.20)
        let rise = (fastWide-levelFloor)/max(levelFloor,levelPeak*0.20)
        let weight = fastLow/levelPeak
        let kick = weight > 0.23 && bassRise > 0.54 && (rise > 0.11 || bassRise > 1.16)
        let attack = kick || (rise > 0.52 && midRise > 0.43 && fastBody > levelPeak*0.17)
        // Weak transients are timing evidence, never standalone dance cues.
        // This also gives the clock a chance to recover a missing backbeat.
        let support = (bassRise > 0.32 && weight > 0.16 && rise > 0.09)
            || (rise > 0.25 && midRise > 0.24 && fastBody > levelPeak*0.11)
        if support && frame.time-frame.hintTime > 0.14 && fastWide > 0.00025 {
            frame.hintTime = frame.time
            frame.hintWeight = min(0.63,0.3+max(bassRise,rise)*0.24)
        }
        let gap = frame.time-frame.beatTime
        let spacing = confidence >= 3 ? max(0.21,tempo*0.64) : 0.225
        if attack && !edge && gap > spacing && fastWide > 0.00026 {
            // Refine the refractory interval from real onsets. There is no
            // free-running BPM clock to keep bouncing through a quiet passage.
            if gap > 0.28 && gap < 0.92 {
                if abs(gap-tempo) < tempo*0.18 {
                    tempo += (gap-tempo)*0.28
                    confidence = min(6,confidence+1)
                } else {
                    confidence = max(0,confidence-2)
                    if confidence == 0 { tempo = gap }
                }
            } else { confidence = 0 }
            frame.beat += 1
            frame.beatTime = frame.time
            frame.strength = 0.58 + 0.42*clamp01(max(bassRise*0.52,rise*0.78))
        }
        if attack { edge = true }
        else if bassRise < 0.24 && rise < 0.22 { edge = false }
        if kick && frame.time-frame.accentTime > 0.165 && bassRise > 0.80 && weight > 0.34 {
            frame.accentTime = frame.time
            frame.accent = 0.46+0.54*clamp01((weight-0.32)*1.3 + (bassRise-0.85)*0.2)
        }
        let mouth = clamp01((middle/bodyPeak-0.15)*1.28) * clamp01(middle/(0.16*levelPeak))
        frame.voice += (mouth-frame.voice)*(1-decay(mouth > frame.voice ? 0.66 : 0.865))
        let sparkle = clamp01((high*0.6 + max(0,high-previousTop)*0.75)/highPeak)
            * clamp01(high/(0.075*levelPeak))
        frame.shimmer = max(sparkle,frame.shimmer*decay(0.911))
        previousTop = high
        bassFloor += (low-bassFloor)*(1-decay(0.928))
        bodyFloor += (middle-bodyFloor)*(1-decay(0.918))
        levelFloor += (level-levelFloor)*(1-decay(0.926))
    }
}
