import Foundation
import Accelerate

// A few dimensionless controls cross to the artwork. No spectrum, audio
// buffer or list of notes crosses the audio/UI boundary.
struct BowFrame {
    var pressure = 0.0     // height and spread of the brush
    var register = 0.0     // signed, low to high
    var bend = 0.0         // signed movement within a phrase
    var grain = 0.0        // energy of the upper partials
    var shimmer = 0.0      // small measured pitch deviation
    var swell = 0.0        // a change of bow
    var travel = 0.0       // accumulated arc length, stationary in rests
}

private func clipped(_ x: Double) -> Double { max(0,min(1,x)) }
private func signedUnit(_ x: Double) -> Double { max(-1,min(1,x)) }

// Follow persistent, related peaks across overlapping spectra. We want a
// bow-like contour in a mix, not an instrument label. A high isolated bin,
// a kick or a splash of noise must not set the paper in motion.
final class BowTracker {
    private let step: Double, hz: Double
    private let count: Int, lo: Int, hi: Int
    private var previous, life, locations, harmonics: [Double]
    private var runningPeak = 0.001, level = 0.0, drift = 0.0
    private var pitch = 0.0, direction = 0.0, confidence = 0.0
    private var quiet = 0.0, recentEnergy = 0.0
    private(set) var motion = BowFrame()

    init(binHz: Double, hop: Double, bins: Int) {
        step = hop
        hz = binHz
        count = min(bins-4,Int(4500/binHz))
        lo = max(3,Int((71/binHz).rounded()))
        hi = min(count-1,Int(1490/binHz))
        previous = .init(repeating:0,count:count+4)
        life = .init(repeating:0,count:count+4)
        locations = .init(repeating:0,count:count+4)
        harmonics = .init(repeating:0,count:count+4)
    }
    func reset() {
        for i in 0..<count+4 {
            previous[i] = 0
            life[i] = 0
            locations[i] = 0
            harmonics[i] = 0
        }
        pitch = 0; drift = 0; direction = 0; confidence = 0
        runningPeak = 0.001; level = 0; quiet = 0; recentEnergy = 0
        motion = BowFrame()
    }

    // Nonnegative, linear amplitudes. The window centres are spaced about
    // 15 ms apart. All working storage is allocated before the tap starts.
    func read(_ bins: UnsafeBufferPointer<Float>) {
        var power = 0.0, stable = 0.0, tonal = 0.0, high = 0.0
        var peak = 0.0, variability = 0.0
        for i in lo..<count {
            let v = Double(bins[i])
            power += v*v
            peak = max(peak,v)
            variability += max(0,v-previous[i])*max(0,v-previous[i])
            harmonics[i] = 0
        }
        let novelty = sqrt(variability/max(1e-12,power))
        let threshold = max(0.000045,peak*0.037)
        let minPart = max(0.000035,peak*0.016)
        let increment = step/0.115
        for i in lo..<count {
            let v = Double(bins[i])
            // Allow a peak to move one bin per analysis hop. Carry its age
            // only when the neighbour has comparable strength. A brief
            // wideband transient cannot inherit an entire chord.
            let prior = max(previous[i],0.85*max(previous[i-1],previous[i+1]))
            let old = max(life[i],0.94*max(life[i-1],life[i+1]))
            let l = Double(bins[i-1]), r = Double(bins[i+1])
            let floor = (Double(bins[i-3])+Double(bins[i+3])+Double(bins[i-2])+Double(bins[i+2]))*0.25
            let contrast = clipped((v-1.24*floor)/(v+0.000005))
            if v > minPart && contrast > 0.12 && prior > v*0.23 && v > prior*0.14 {
                locations[i] = min(1,old + increment*min(1,contrast*1.8))
            } else { locations[i] = 0 }
            guard v >= threshold, v > l, v >= r, contrast > 0.24 else { continue }
            let age = clipped((locations[i]-0.16)/0.48)
            let body = (v*v+0.64*(l*l+r*r))*contrast
            tonal += body
            stable += body*age
            if Double(i)*hz > 1450 { high += body*age }
            harmonics[i] = sqrt(v)*contrast*age
        }
        for i in lo..<count {
            previous[i] = Double(bins[i])
            life[i] = locations[i]
            if harmonics[i] > 0 {
                let l = Double(bins[i-1]), v = previous[i], r = Double(bins[i+1])
                let offset = 0.5*(r-l)/max(0.0000001,2*v-l-r)
                locations[i] = Double(i)+min(0.5,max(-0.5,offset))
            } else { locations[i] = 0 }
        }
        // Choose a fundamental by harmonic support. A continuity bonus
        // keeps a loud overtone from moving the whole scene up an octave.
        var best = 0.0, winning = 0.0, richness = 0.0
        let reference = max(0.000001,sqrt(peak))
        for i in lo...hi where harmonics[i] > reference*0.042 {
            let base = locations[i]
            var evidence = 0.0, weighted = base*harmonics[i], weight = harmonics[i]
            var partials = 0
            for n in 2...8 {
                let target = base*Double(n)
                let j = Int(target.rounded())
                if j >= count { break }
                let tolerance = min(2.45,0.86+target*0.012)
                var local = 0.0, position = 0.0
                for k in max(lo,j-2)...min(count-1,j+2) where harmonics[k] > 0 {
                    let difference = abs(locations[k]-target)
                    if difference > tolerance { continue }
                    let score = harmonics[k]*(1-0.55*difference/tolerance)
                    if score > local { local = score; position = locations[k] }
                }
                guard local > max(0.053*reference,0.08*harmonics[i]) else { continue }
                partials += 1
                evidence += local / (0.76+0.12*Double(n))
                weighted += position/Double(n)*local
                weight += local
            }
            guard partials >= 1 else { continue }
            let f = weighted*hz/weight
            let continuity = pitch > 0 && confidence > 0.12 ? max(0,1-abs(log2(f/pitch))*2.4):0
            let fit = (harmonics[i]+evidence)*(1+0.4*continuity)*min(1,0.62+0.19*Double(partials))
            if fit > best {
                best = fit
                winning = f
                richness = clipped((evidence/reference)*0.98)*min(1,Double(partials)*0.46)
            }
        }

        let fraction = stable/max(1e-12,power)
        let sustained = stable/max(1e-12,tonal)
        let partialSupport = clipped((best/reference-0.17)*1.18)
        let density = clipped((fraction-0.065)*2.1)*clipped((sustained-0.14)*1.55)
        let clean = 1-0.84*clipped((novelty-0.35)*1.8)
        let quality = density*partialSupport*(0.42+0.58*richness)*clean
        let amplitude = sqrt(stable)
        let audible = amplitude > 0.00023 && winning > 0 && quality > 0.048
        let energy = audible ? amplitude : 0
        runningPeak = max(0.00085,energy,runningPeak*(1-step*0.24))
        // Use both local dynamics and a soft absolute curve. Otherwise an
        // opening pianissimo and a crescendo both ride on the running max.
        let loudness = 0.42+0.58*sqrt(energy/(energy+0.032))
        let pressure = sqrt(energy/runningPeak)*sqrt(quality)*loudness
        let gain = (energy-recentEnergy)/max(0.001,energy)
        let rise = max(0,pressure-level,gain*quality*0.58)
        recentEnergy += (energy-recentEnergy)*min(1,step*6)
        level += (pressure-level)*min(1,step*(pressure > level ? 24:9))
        confidence += ((audible ? quality:0)-confidence)*min(1,step*14)
        motion.swell = max(motion.swell*(1-step*7.4),clipped(rise*1.75))
        motion.pressure = clipped(level)
        motion.grain += (clipped(sqrt(high/max(1e-12,stable))*1.95 + richness*0.25)-motion.grain)*min(1,step*12)
        if audible {
            if pitch <= 0 || quiet > 0.23 {
                pitch = winning
                drift = log2(pitch/330)
                direction = 0
            }
            quiet = 0
            let interval = log2(winning/pitch)
            // Keep the sign of a slide and preserve small pitch oscillations.
            let ratio = min(1,step*(abs(interval) > 0.5 ? 8.0:19.0))
            pitch *= exp2(max(-0.70,min(0.70,interval))*ratio)
            let p = log2(pitch/330)
            drift += (p-drift)*min(1,step*3.9)
            direction += (signedUnit((p-drift)*3.35)-direction)*min(1,step*16.0)
            motion.register += (signedUnit(p*0.66)-motion.register)*min(1,step*11.5)
            motion.bend = direction
            let fine = abs(interval) < 0.11 ? signedUnit(interval*15.0) : 0
            motion.shimmer += (fine-motion.shimmer)*min(1,step*31)
        } else {
            quiet += step
            motion.shimmer *= max(0,1-step*17)
            motion.bend *= max(0,1-step*8)
            direction = motion.bend
        }
        if quiet > 0.38 {
            motion = BowFrame(travel:motion.travel)
            level = 0
        } else if level > 0.009 {
            let velocity = 1.55 + 3.7*level + 2.2*abs(motion.bend) + 2.6*motion.swell
            motion.travel += step*velocity*min(1,level*2.25)
        }
    }
}

// A short circular window is the only sample history. Nothing is recorded
// on disk or sent elsewhere. vDSP works in place, without an extra thread.
final class StringMeter {
    private let n, hop, bins: Int
    private let exponent: vDSP_Length
    private let setup: FFTSetup?
    private let ring, taper, re, im, magnitudes: UnsafeMutablePointer<Float>
    private let tracker: BowTracker
    private var cursor = 0, countdown = 0, empty = true
    var motion: BowFrame { tracker.motion }

    init(rate: Double) {
        let bits = max(9,min(14,Int(log2(rate*0.045).rounded())))
        exponent = vDSP_Length(bits)
        n = 1 << bits
        hop = max(1,Int((rate*0.015).rounded()))
        bins = min(n/2, Int(4500*Double(n)/rate)+5)
        setup = vDSP_create_fftsetup(exponent,FFTRadix(kFFTRadix2))
        ring = .allocate(capacity:2*n)
        taper = .allocate(capacity:n)
        re = .allocate(capacity:n/2)
        im = .allocate(capacity:n/2)
        magnitudes = .allocate(capacity:bins)
        tracker = BowTracker(binHz:rate/Double(n),hop:Double(hop)/rate,bins:bins)
        ring.initialize(repeating:0,count:2*n)
        vDSP_hann_window(taper,vDSP_Length(n),Int32(vDSP_HANN_DENORM))
        countdown = n
    }
    deinit {
        if let setup = setup { vDSP_destroy_fftsetup(setup) }
        ring.deallocate(); taper.deallocate()
        re.deallocate(); im.deallocate(); magnitudes.deallocate()
    }

    func push(_ input: UnsafeBufferPointer<Float>, audible: Bool) {
        guard let setup = setup else { return }
        guard audible else {
            if !empty {
                tracker.reset()
                ring.update(repeating:0,count:2*n)
                cursor = 0; countdown = n; empty = true
            }
            return
        }
        empty = false
        for value in input {
            let s = value.isFinite ? value : 0
            ring[cursor] = s
            ring[cursor+n] = s
            cursor = (cursor+1) & (n-1)
            countdown -= 1
            if countdown > 0 { continue }
            countdown = hop
            let start = ring+cursor
            vDSP_vmul(start,2,taper,2,re,1,vDSP_Length(n/2))
            vDSP_vmul(start+1,2,taper+1,2,im,1,vDSP_Length(n/2))
            var split = DSPSplitComplex(realp:re,imagp:im)
            vDSP_fft_zrip(setup,&split,1,exponent,FFTDirection(kFFTDirection_Forward))
            im[0] = 0
            vDSP_zvabs(&split,1,magnitudes,1,vDSP_Length(bins))
            var scale = Float(2)/Float(n)
            vDSP_vsmul(magnitudes,1,&scale,magnitudes,1,vDSP_Length(bins))
            tracker.read(UnsafeBufferPointer(start:magnitudes,count:bins))
        }
    }
}
