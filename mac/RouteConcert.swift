import AppKit
import QuartzCore

// The same layer tree drives the window and the silent, offscreen proof.
// The only per-frame inputs are the most recent envelopes and the pointer.
@discardableResult
private func place(_ parent: CALayer, _ rect: CGRect, _ image: CGImage? = nil) -> CALayer {
    let layer = CALayer()
    layer.frame = rect
    layer.contents = image
    parent.addSublayer(layer)
    return layer
}

@discardableResult
private func stamp(_ parent: CALayer, _ width: CGFloat, _ height: CGFloat, _ draw: () -> Void) -> CALayer {
    let box = CGRect(x:-width/2,y:-height/2,width:width,height:height)
    return place(parent,box,plate(box,scale:4,draw:draw))
}

private func unit(_ value: Double) -> Double { min(1,max(0,value)) }
private func bell(_ age: Double, _ duration: Double) -> Double {
    guard age >= 0 && age < duration else { return 0 }
    let t = age/duration
    return sin(.pi*pow(t,0.78)) * (1 - 0.38*t)
}

// Land on the sound, then let the drawing spring back. An attack is already
// readable on the first submitted frame, even on a slower display.
func impact(_ age: Double) -> Double {
    if age < 0 {
        // A predicted beat has a pickup. Settle into the launch and meet
        // the attack curve at exactly the same height as a reactive beat.
        let u = 1 + age/(BeatClock.preparation-0.033)
        if u <= 0 { return 0 }
        if u < 0.44 { return -0.13*(1-cos(.pi*u/0.44))*0.5 }
        let x = (u-0.44)/0.56
        return -0.13 + 0.87*x*x*(3-2*x)
    }
    guard age < 0.38 else { return 0 }
    if age <= 0.026 { return 0.74+0.26*sin(age/0.026 * .pi/2) }
    let t = age-0.026
    return cos(t*16.4)*exp(-t*6.9)*(1-unit((t-0.26)/0.094))
}

// Curves meet with zero velocity at the bottom of the pickup, the apex
// and the landing. Each vessel reaches its apex at t = 0 even at fast tempi.
// Recoil fits inside the remaining period rather than snapping off on the
// next pickup. Muscles, wrists and hair use slightly delayed observations.
struct Flight {
    let age: Double
    let period: Double
    let drive: Double
    private let fall: Double, finish: Double, load: Double
    init(_ m:MusicFrame, _ amount:Double) {
        age = m.time-m.beatTime
        period = min(0.96,max(0.30,m.period))
        drive = min(1.155,max(0,m.strength*amount))
        let room = period-BeatClock.preparation
        finish = min(0.425,room-0.004)
        fall = min(0.228,finish*0.606)
        load = min(0.055,period*0.136)
    }
    private func ease(_ t:Double) -> Double {
        let u = min(1,max(0,t))
        return u*u*(3-2*u)
    }
    func height(_ lag:Double=0, weight:Double=1) -> Double {
        let t=age-lag*(1-ease((age-fall*0.25)/(finish-fall*0.25)))
        let start = -BeatClock.preparation
        let bottom = start+load*weight
        let down = fall*weight
        let end = max(down+0.026,finish)
        if t<=start || t>=end {return 0}
        if t<bottom {return -0.118*ease((t-start)/(bottom-start))*drive}
        if t<down {
            // The apex is locally symmetric in seconds. Otherwise a faster
            // ascent and slower fall bias the sampled maximum a frame late.
            let edge=min(0.026,0.225*min(-bottom,down))
            let drop=0.026
            let distance=abs(t)
            if distance<=edge { return (1-drop*pow(distance/edge,2))*drive }
            let length=(t<0 ? -bottom:down)-edge
            let u=(distance-edge)/length
            let height=(t<0 ? 1.118:1.14)-drop
            let tangent=(2*drop/edge)*length*u*(1-u)*(1-u)
            return (1-drop-height*ease(u)-tangent)*drive
        }
        let phase=(t-down)/(end-down)
        if phase<0.46 {return (-0.14+0.214*ease(phase/0.46))*drive}
        return 0.074*(1-ease((phase-0.46)/0.54))*drive
    }
    func recoil(_ lag:Double=0) -> Double {
        let t=age-lag*(1-ease((age-fall*0.25)/(finish-fall*0.25)))
        return (bell(t-fall*0.38,finish-fall*0.38)-0.34*bell(t+0.143,0.143))*drive
    }
    var compression: Double {
        (bell(age+0.160,0.097)+0.93*bell(age-fall*0.68,fall*0.32+(finish-fall)*0.45))*drive
    }
    var sweep: Double {
        let u=unit((age+0.11)/(finish+0.11))
        return sin(.pi*2*u)*pow(sin(.pi*u),2)*drive
    }
}

// Three existing crayon strokes share one short, time-stamped trail of
// control values. The front reacts immediately. Older curves carry the
// shape of the phrase across the paper, with no independent scroll clock.
fileprivate struct BowTrail {
    private var samples = [BowFrame](repeating:BowFrame(),count:32)
    private var times = [Double](repeating:-2,count:32)
    private var end = 0
    private var started = -2.0
    mutating func append(_ motion: BowFrame, at t: Double) {
        if t < times[end] || t-times[end] > 0.75 {
            for i in times.indices { times[i] = -2 }
            started = -2
        }
        if t-started > 0.017 { end = (end+1)&31; started = t }
        samples[end] = motion
        times[end] = t
    }
    func sample(_ delay: Double) -> BowFrame {
        let t = times[end]-delay
        var last = end
        for remaining in 1..<32 {
            let older = (end-remaining)&31
            if times[older] < 0 { break }
            if times[older] <= t {
                let b = samples[last], a = samples[older]
                let f = unit((t-times[older])/max(0.001,times[last]-times[older]))
                return BowFrame(pressure:a.pressure+f*(b.pressure-a.pressure),
                    register:a.register+f*(b.register-a.register),bend:a.bend+f*(b.bend-a.bend),
                    grain:a.grain+f*(b.grain-a.grain),shimmer:a.shimmer+f*(b.shimmer-a.shimmer),
                    swell:a.swell+f*(b.swell-a.swell),travel:b.travel)
            }
            last = older
        }
        return samples[last]
    }
}

private final class BowStroke {
    let root = CALayer()
    private let wash = CAShapeLayer(), spine = CAShapeLayer(), hairs = CAShapeLayer()
    private let index: Int, width: Double, height: Double
    private let spans: Int
    private var wave=[Double]()
    // Evaluate the very same quadratic span as the ink at this horizontal
    // position, including the layer's translation and vertical expansion.
    func surface(_ x:Double) -> (Double,Double) {
        guard wave.count==spans+1 else {return (height*0.712,0)}
        let m=root.affineTransform()
        let dx=(width+72)/Double(spans)
        let u=(x-m.tx+36)/dx
        let j=max(1,min(spans-1,Int(u.rounded())))
        let f=unit(u-Double(j)+0.5)
        let a=(wave[j-1]+wave[j])/2, b=wave[j], d=(wave[j]+wave[j+1])/2
        let value=(1-f)*(1-f)*a+2*f*(1-f)*b+f*f*d
        let slope=(2*(1-f)*(b-a)+2*f*(d-b))/dx
        return ((value-height/2)*m.d+height/2+m.ty,slope*m.d)
    }
    private var resting = false
    #if PANEL_TESTS
    private(set) var lift = 0.0, spread = 0.0
    #endif

    init(_ index: Int, rect: CGRect, parent: CALayer) {
        self.index = index
        width = rect.width
        height = rect.height
        root.frame = rect
        spans = min(76,max(42,Int(rect.width/17)))
        if index==2 {wave=Array(repeating:height*0.712,count:spans+1)}
        parent.addSublayer(root)
        let color = [0xFFF8CD,0x495FAE,0xFFFAFF][index]
        for (j,shape) in [wash,spine,hairs].enumerated() {
            shape.frame = rect
            shape.fillColor = nil
            shape.strokeColor = pigment(color,[0.20,0.66,0.62][j]).cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.contentsScale = 2
            root.addSublayer(shape)
        }
    }
    func draw(_ now: BowFrame, trail: BowTrail, amount: Double,
              pulse: Double, wake: Double, rhythm: Double, travel: Double) {
        let pressure = min(1.22,now.pressure*amount)
        let hit = max(0,pulse)
        let idle = pressure < 0.009 && rhythm < 0.009 && hit < 0.01 && abs(wake)<0.01
        if idle && resting { return }
        resting = idle
        let slot = Double(index)
        let depth = [0.27,0.515,0.712][index]
        let roll = index == 1 ? -1.0:1.0
        let angle = [1.0,-0.83,0.69][index]
        let phase = now.travel*angle + slot*1.82 + travel*roll + pulse*0.21
        let pitch = now.register
        let gain = height/154
        let broad = 0.6+0.4*now.grain
        let reach = min(1,pressure*2.5)
        let body = CGMutablePath(), fine = CGMutablePath()
        var previous = SIMD4<Double>.zero
        var totals = 0.0
        // Separate subpaths let the two pencil hairs pass on either side
        // of the broad wash. Quadratic joins smooth the delayed contours.
        let far = CGMutablePath(), inner = CGMutablePath()
        let dx = (width+72)/Double(spans)
        for j in 0...spans {
            let u = Double(j)/Double(spans)
            let elapsed = index == 1 ? u:1-u
            let earlier = trail.sample((0.06*slot+0.36*elapsed)*reach)
            let local = (0.68*pressure+0.32*earlier.pressure*amount)*reach
            let slope = 0.61*now.bend+0.39*earlier.bend
            let tone = 0.55*pitch+0.45*earlier.register
            let swell = 0.42*now.swell+0.58*earlier.swell
            let ripple = 0.45*now.shimmer+0.55*earlier.shimmer
            let turn = (u-0.5)*(13.2+2.2*slot+2.8*tone*reach+2.4*rhythm) - phase
            let wave = sin(2*turn+slot)
            let arch = 0.73*sin(turn)+(0.13+0.14*hit)*wave+0.075*cos(3*turn-0.7*slot)
            // In a free phrase a thin stroke traces the sustained sound.
            // With a meter, each crest unfurls three separated strands and
            // sends a second, smaller bend across the back of the page.
            let amplitude = 0.042 + 0.052*rhythm + local*(0.117+0.04*swell) + 0.119*hit
            let bow = local*(0.186*tone+0.143*slope+0.022*ripple)
            let edge = 0.5+0.5*cos(1.86*turn-2.1*slope)
            let width = gain*(2.65+1.6*edge+local*(6.5+5*edge+3.1*swell)+hit*(5.4+6.8*edge))
            let flutter = gain*local*broad*(2.2+2.5*ripple)*sin(4.1*turn+3.3*ripple)
            let recoil = wake*0.089*sin(1.65*turn+elapsed*4.1)
            let y = height*(depth + roll*amplitude*arch - bow + recoil)
            if index==2 {self.wave[j]=y}
            totals += height*bow
            let values = SIMD4(y, y-width+flutter, y+width*0.89+flutter, y+width*(edge-0.6)-0.48*flutter)
            let x = -36 + Double(j)*dx
            let mid = (values+previous)*0.5
            func add(_ line: CGMutablePath,_ n: Int) {
                if j == 0 { line.move(to:CGPoint(x:x,y:values[n])) }
                else {
                    line.addQuadCurve(to:CGPoint(x:x-dx*0.5,y:mid[n]),
                                      control:CGPoint(x:x-dx,y:previous[n]))
                    if j == spans { line.addLine(to:CGPoint(x:x,y:values[n])) }
                }
            }
            add(body,0); add(fine,1); add(far,2); add(inner,3)
            previous = values
        }
        fine.addPath(far)
        fine.addPath(inner)
        wash.path = body; spine.path = body; hairs.path = fine
        wash.lineWidth = gain*(4.5+pressure*(6+3.5*now.swell)+8.9*hit+2*rhythm)
        spine.lineWidth = gain*(0.84+pressure*1.48+1.27*hit)
        hairs.lineWidth = gain*(0.58+pressure*broad*0.58+0.45*hit)
        #if PANEL_TESTS
        lift = totals/Double(spans+1)
        spread = wash.lineWidth
        #endif
    }
}

// The small amount of history that cannot be recovered from absolute time.
// Keep this in the music session, independent of the size/lifetime of the
// artwork. A covered window advances this state without touching any layer.
final class ConcertMotion {
    fileprivate var trail = BowTrail()
    private(set) var rhythm = 0.0, travel = 0.0, previous = -1.0
    private var spinStart = -5.0, spinBeat = -1
    private(set) var spin = 0.0, arc = 0.0

    func advance(_ m: MusicFrame, style: MusicStyle) {
        let t = m.time
        trail.append(m.bow,at:t)
        let dt = min(0.09,max(0,t-previous))
        previous = t
        let amount = m.presence*style.amount
        let intent = min(1,m.regularity*1.34)*amount
        rhythm += (intent-rhythm)*(1-exp(-dt*(intent>rhythm ? 14:5.4)))
        travel += dt*rhythm*(1.6+0.85/Flight(m,amount).period)
        if style != .gentle, m.beat > 0, m.beat%16 == 0, m.beat != spinBeat, t-m.beatTime < 0.10 {
            spinBeat=m.beat
            spinStart=m.beatTime-0.045
        }
        let phase=unit((t-spinStart)/0.69)
        arc = phase < 1 ? sin(.pi*phase):0
        spin = phase < 1 ? 2*Double.pi*phase*phase*(3-2*phase) : 0
    }
}

// Tissue and ink. The ragged outer silhouette never moves. Only the
// translucent brushwork inside it recoils from bass transients.
private final class Wash {
    private let field = CALayer()
    private let gradient = CAGradientLayer()
    private var ink = [CALayer](), flecks = [CALayer](), currents = [BowStroke]()
    private var dust = [CALayer]()
    private let height: Double
    private var nextColor = -1.0
    private let palettes = [
        [0x87C5FC,0xB6B2FA,0xFFCFBC,0xACDBFF,0xBEA6F8],
        [0xB6A2FF,0xFFB7D0,0xFFDB90,0xF6BCE7,0x9FD5FF],
        [0xFFC890,0x9EE4D4,0x82C7FC,0xBDA4FB,0xF9BDD5],
        [0x9FE7D7,0x92C2FA,0xD2B1F5,0xFFCE93,0x9CDCEC]
    ]

    init(in root: CALayer, bounds r: CGRect, art: NetworkArt) {
        let w = r.width, h = r.height
        height = h
        field.frame = r
        field.backgroundColor = pigment(0xD4DFFA).cgColor
        root.addSublayer(field)
        let edge = CAShapeLayer()
        edge.frame = r
        // Build the original torn edge in a small scratch context.
        _ = plate(CGRect(x:0,y:0,width:1,height:1)) {
            edge.path = art.skyOutline(width:w,height:h,paint:.clear).cgPath
        }
        field.mask = edge
        gradient.frame = r
        gradient.startPoint = CGPoint(x:0,y:0.42)
        gradient.endPoint = CGPoint(x:1,y:0.58)
        field.addSublayer(gradient)
        for i in 0..<3 {
            ink.append(place(field,r,plate(r,scale:1.25) { art.sky(width:w,height:h,plate:i) }))
        }
        for i in 0..<3 { currents.append(BowStroke(i,rect:r,parent:field)) }
        for i in 0..<3 {
            flecks.append(place(field,r,plate(r) { art.sky(width:w,height:h,plate:i+3) }))
        }
        // Denser, finer, uneven flakes between the original large stickers.
        // Each group is one cached sheet, not hundreds of running emitters.
        for group in 0..<3 {
            let img = plate(r) {
                let palette = [art.cream,art.gold,pigment(0xED8268),art.plum,pigment(0x5675BD),.white]
                var seed = UInt32(481+group*55)
                func rand() -> CGFloat {
                    seed = seed &* 1664525 &+ 1013904223
                    return CGFloat(seed>>8)/16777216
                }
                let count = Int(w*h/265)
                for i in 0..<count {
                    let x = 12+(w-24)*rand(), y = 4+(h-8)*rand()
                    let color = palette[i % palette.count]
                    let size = 0.32+rand()*0.73
                    if i%23 == 0 {
                        spark(color,x,y,1.6+rand()*2.4)
                    } else if i%5 == 0 {
                        trace(color,size,x,y,[x+1.5*size,y-size])
                    } else { dot(color,x,y,size,size*0.78) }
                }
            }
            dust.append(place(field,r,img))
        }
        place(field,r,plate(r) { paperGrain(r,0.39) })
    }

    func lowerWave(_ x:Double) -> (Double,Double,Double) {
        let stroke=currents[2]
        let (y,slope)=stroke.surface(x)
        return (y,slope,Double(stroke.root.opacity))
    }

    private func colors(_ t: Double) {
        guard t >= nextColor || t < nextColor-0.35 else { return }
        nextColor = t + 0.12
        let phase = t/27
        let i = Int(phase) % palettes.count
        let a = palettes[i], b = palettes[(i+1) % palettes.count]
        let ratio = (1-cos(.pi*(phase-floor(phase))))*0.5
        gradient.colors = a.indices.map { index -> CGColor in
            func channel(_ bits: Int) -> CGFloat {
                let start = Double((a[index] >> bits) & 255)
                let end = Double((b[index] >> bits) & 255)
                return (start + (end-start)*ratio)/255
            }
            return NSColor(srgbRed:channel(16),green:channel(8),blue:channel(0),alpha:1).cgColor
        }
        gradient.locations = [0, 0.245 + 0.076*sin(t*0.47), 0.5 + 0.09*sin(t*0.36+1.3),
                              0.75 + 0.086*cos(t*0.45), 1].map { NSNumber(value:$0) }
    }

    func flow(_ m: MusicFrame, _ amount: Double, motion: ConcertMotion) {
        let t = m.time
        colors(t)
        let bow = m.bow
        let flight = Flight(m,amount)
        let rhythm = motion.rhythm
        gradient.opacity = Float(min(0.96,m.presence*0.48+amount*0.38))
        for i in 0..<3 {
            let k = Double(i)
            let sign: Double = i == 1 ? -1 : 1
            let age = t-m.accentTime-k*0.009
            let push = (impact(age)+0.36*bell(age-0.11-k*0.021,0.25))*m.accent*amount
            let stroke = flight.height(k*0.009)
            let wake = flight.recoil(k*0.012)
            let echo = bell(age-0.075,0.32)*m.accent*amount
            let gain = RouteLayout.enlargement
            let scale = min(1.3*gain,height/82)
            let power = bow.pressure*amount
            let drag = power*(4.8*sin(bow.travel+k*2.1)-5.4*bow.bend)
            let y = sign*(scale*(6.7*push+6.6*stroke-3.7*wake-2.4*echo) + gain*drag)
            let shear = sign*(push*0.011+stroke*0.006)*min(1,900/field.bounds.width)
            ink[i].setAffineTransform(CGAffineTransform(a:1+0.046*amount,b:shear,c:0,d:1+0.17*push,
                tx:gain*(power*9*sin(bow.travel*0.72+k)+sign*6*push),ty:y))
            let x = sign*(12*push-8*echo+14*stroke-6*wake)
            let swell = 1+0.12*push+0.085*stroke
            let current = currents[i]
            current.draw(bow,trail:motion.trail,amount:amount,pulse:stroke,wake:wake,rhythm:rhythm,travel:motion.travel)
            current.root.setAffineTransform(CGAffineTransform(translationX:x,y:-y*0.57+sign*3.2*stroke)
                .scaledBy(x:1,y:swell))
            current.root.opacity = Float(min(1,0.23*amount+0.65*power+0.32*rhythm+0.58*abs(stroke)+0.22*abs(push)))
            let high = m.shimmer*amount
            let tilt = sin(t*3.6+2.6*k)
            let drift = cos(t*2.4+2*k)
            let kick = 0.45*amount+high*1.85
            flecks[i].setAffineTransform(CGAffineTransform(translationX:(4*amount+high*1.5)*drift,y:tilt*kick))
            flecks[i].opacity = Float(min(1,1-0.24*m.presence+0.44*high))
            dust[i].setAffineTransform(CGAffineTransform(translationX:amount*9*tilt+sign*high*3,y:drift*(1+high*4)))
            dust[i].opacity = Float(min(0.98,amount*0.084 + high*(0.68+0.24*tilt)))
        }
    }
}

#if PANEL_TESTS
private extension Wash {
    var strokes: [(Double,Double)] { currents.map { ($0.lift,$0.spread) } }
}
#endif

// Five heads share the hand-drawn shapes. The pupil and mouth move inside
// the head's own coordinate system, including the two tilted cockpits.
private final class Singer {
    let head: CALayer
    private let eyes: CALayer, lips: CALayer
    private var arms = [(CALayer,CALayer)]()
    private var tails = [CALayer]()
    private var torso: CALayer?
    private let base: CGPoint
    private let size, angle: Double
    private let index: Int
    private var lastTime = -1.0
    private var gaze = CGPoint.zero
    private var shape = -1
    private static let mouths: [CGImage] = (0..<4).map { n in
        plate(CGRect(x:-3,y:-2.5,width:6,height:5),scale:5) {
            if n == 0 { onCanvas(0,-3.12) { NetworkArt().smile() }; return }
            let width: CGFloat = [0,1.10,1.64,1.96][n]
            let height: CGFloat = [0,1.04,1.32,1.61][n]
            let lip = pigment(0xA33247)
            if n == 1 { dot(lip,0,0,width,height) }
            else {
                BrushLine(-width,-0.4).c(-width,-height,width,-height,width,-0.4)
                    .c(width-0.15,height+0.85,-width+0.18,height+0.85,-width,-0.4)
                    .draw(lip,0.6,fill:pigment(0x712238))
                dot(pigment(0xFF7C74),0,0.83,width*0.58,height*0.39)
            }
        }
    }

    init(_ index: Int, _ parent: CALayer, _ x: Double, _ y: Double, _ s: Double,
         _ a: Double, _ braids: Bool, art: NetworkArt) {
        self.index = index
        size = s
        angle = a
        base = CGPoint(x:x*cos(a)-y*sin(a),y:x*sin(a)+y*cos(a))
        let cabin = (1...3).contains(index)
        let pivot = cabin ? place(parent,.zero):parent
        if cabin {
            pivot.position=CGPoint(x:x,y:y+18.5*s)
            torso=pivot
            for sign:CGFloat in [-1,1] {
                let arm=place(pivot,.zero)
                arm.position=CGPoint(x:sign*4.05,y:-8.85)
                stamp(arm,18,14) {
                    let sleeve=BrushLine(0,0).c(1.8,-0.4,3.55,-1.75,4.54,-3.08)
                    sleeve.draw(art.pencil,4.05); sleeve.draw(art.cream,2.2)
                }
                let forearm=place(arm,.zero)
                forearm.position=CGPoint(x:4.54,y:-3.08)
                stamp(forearm,17,23) {
                    let hand=BrushLine(0,0).c(1.32,-1.2,2.25,-3.2,2.75,-4.65)
                    hand.draw(art.pencil,3.85);hand.draw(art.cream,2.08)
                    dot(art.pencil,2.82,-4.77,2.13,2.30)
                    dot(art.cream,2.82,-4.77,1.2,1.54)
                    trace(art.cream,1.16,2,-5.2,[1.52,-7.58])
                    trace(art.cream,1.22,3.35,-5.3,[4.38,-7.45])
                }
                arms.append((arm,forearm))
            }
            let shirt=[art.blue,art.pink,art.apricot][index-1]
            stamp(pivot,24,42) { art.sailor(0,-18.5,1,shirt:shirt,braids:false,crew:false) }
        }
        head = place(pivot,.zero)
        if braids {
            for left in [true,false] {
                let tie = CGPoint(x:left ? -6.5:6.1,y:left ? -1:-1.6)
                let tail = place(head,.zero)
                tail.position = tie
                stamp(tail,15,22) {onCanvas(-tie.x,-tie.y){art.braid(left:left)}}
                tails.append(tail)
            }
        }
        stamp(head,17,16) { art.head(braids:false,face:false) }
        eyes = stamp(head,9,3.5) { onCanvas(0,-0.65) { art.eyes() } }
        lips = place(head,CGRect(x:-3,y:-2.5,width:6,height:5))
    }

    func pose(_ m:MusicFrame, amount:Double, flight:Flight, lead:Int, stabilize:Double) {
        let t = m.time, k = Double(index)
        let singing = index == lead || lead == -1
        let turn = sin(t*2.65+k*1.9)
        let side = index%2 == 0 ? 1.0:-1.0
        let delay = [0.010,0.022,0.004,0.031,0.014][index]
        let lift = flight.height(delay)
        let echo = flight.recoil(delay+0.012)
        let tilt = amount*turn*(singing ? 0.125:0.074) + side*(0.115*lift-0.136*echo)
        let nod = (singing ? 1.12:0.84)*flight.height(delay+0.015) + 0.29*amount*turn
        if let torso=torso {
            // Hips stay inside the boat. Shoulders and elbows carry through
            // the crest while the hull has already started to descend.
            let lean = side*(0.079*lift-0.072*echo) + 0.038*amount*turn
            let reach = 1 + 0.068*lift - 0.061*flight.compression
            torso.setAffineTransform(CGAffineTransform(rotationAngle:lean).scaledBy(x:size*(1-0.02*lift),y:size*reach))
            head.position = CGPoint(x:0.33*amount*turn,y:-18.5-nod*0.60)
            head.setAffineTransform(CGAffineTransform(rotationAngle:tilt-lean*0.56).scaledBy(x:1,y:1/reach))
        } else {
            head.position=CGPoint(x:base.x+turn*amount*0.35,y:base.y-nod*0.87)
            head.setAffineTransform(CGAffineTransform(rotationAngle:angle+tilt-stabilize).scaledBy(x:size,y:size))
        }
        for (j,pair) in arms.enumerated() {
            let sign:Double = j==0 ? -1:1
            let wave = sin(t*4.39+k*1.8+sign*1.55)
            let reach = flight.height(delay+0.032+sign*0.011)
            let arc = 0.18*amount*wave - 0.41*reach + 0.22*echo
            pair.0.setAffineTransform(CGAffineTransform(rotationAngle:arc*sign).scaledBy(x:sign,y:1))
            let wrist = 0.25*wave*amount - 0.41*flight.height(delay+0.073) + 0.39*flight.recoil(delay+0.049)
            pair.1.setAffineTransform(CGAffineTransform(rotationAngle:wrist))
        }
        for (j,tail) in tails.enumerated() {
            let flex = 0.33*flight.height(delay+0.069)-0.29*flight.recoil(delay+0.065)
            tail.setAffineTransform(CGAffineTransform(rotationAngle:(j==0 ? flex:-flex) - tilt*0.55))
        }
    }

    func sing(_ m: MusicFrame, amount: Double, root: CALayer, target: CGPoint, lead: Int) {
        let t = m.time, k = Double(index)
        let singing = index == lead || lead == -1
        // Convert all the way from the page to the moving face, rather than
        // applying a global X offset that points up on one tilted vehicle.
        let vector = head.convert(target,from:root)
        // Cap travel with an ellipse but use one scalar for BOTH axes, so
        // even a distant pointer on the horizon is not refracted by the tilt.
        let norm = max(16,hypot(vector.x/1.12,vector.y/0.78))
        let response = lastTime < 0 ? 1 : 1-exp(-min(0.2,max(0,t-lastTime))*13)
        lastTime = t
        gaze.x += (vector.x/norm*m.presence-gaze.x)*response
        gaze.y += (vector.y/norm*m.presence-gaze.y)*response
        let blinkAge = (t + k*1.23).truncatingRemainder(dividingBy:3.26+0.26*k)
        let blink = bell(blinkAge-0.26,0.155)
        let relish = singing && m.voice > 0.74 && m.beat%4 == 0 ? bell(t-m.beatTime,0.27) : 0
        let aperture = max(0.18,1-max(blink,relish)*1.16*m.presence)
        eyes.position = CGPoint(x:gaze.x,y:0.65+gaze.y)
        eyes.setAffineTransform(CGAffineTransform(scaleX:1.0,y:aperture))

        let echo = 0.48 + 0.25*sin(t*4.8+1.7*k)
        let power = m.voice*m.presence*(singing ? 1.13:echo)
        var vowel = power < 0.17 ? 0 : (power < 0.4 ? 1 : (power < 0.74 ? 2 : 3))
        // Hysteresis around the thresholds avoids rapid mouth flicker.
        if shape >= 0 && abs(shape-vowel) == 1 {
            let boundary = [0.17,0.4,0.74][min(shape,vowel)]
            if abs(power-boundary) < 0.048 { vowel = shape }
        }
        if shape != vowel { shape = vowel; lips.contents = Singer.mouths[vowel] }
        lips.position = CGPoint(x:gaze.x*0.52,y:3.12+gaze.y*0.32)
        let stretch = shape == 0 ? 1 : 0.76+0.35*min(1,power*amount)
        lips.setAffineTransform(CGAffineTransform(scaleX:1+0.09*amount*sin(t*8+k),y:stretch))
    }
}

// The orange road is one continuous ribbon. Its two endpoints ride with
// the craft. A travelling crest bends the line and carries a cream highlight.
// Inactive paths never instantiate a ribbon and keep the original dashes.
private final class InkRibbon {
    let root = CALayer()
    private let halo = CAShapeLayer(), paint = CAShapeLayer(), line = CAShapeLayer()
    private let glint = CAShapeLayer(), arrow: CALayer, flare: CALayer
    private let chip: CALayer, pink: CALayer
    private let slot: Int
    private let scale: CGFloat
    init(in parent: CALayer, slot: Int, scale: CGFloat, art: NetworkArt) {
        self.slot = slot
        self.scale = scale
        root.frame = parent.bounds
        parent.addSublayer(root)
        let carrier = root
        func stroke(_ color: NSColor, layer: CAShapeLayer, width: CGFloat) {
            layer.strokeColor = color.cgColor
            layer.fillColor = nil
            layer.lineWidth = width
            layer.lineCap = .round
            layer.lineJoin = .round
            carrier.addSublayer(layer)
        }
        stroke(pigment(0xFFA443),layer:halo,width:22)
        stroke(art.apricot,layer:paint,width:14)
        stroke(art.cream,layer:line,width:1.8)
        stroke(pigment(0xFFF4A2),layer:glint,width:5.4)
        arrow = stamp(root,24,18) { BrushLine(-8,-6).l(0,0).l(-9,6).draw(art.pencil,2.2) }
        flare = stamp(root,12,13) { spark(art.cream,0,0,4.5) }
        chip = stamp(root,12,14) { spark(art.gold,0,0,4.8) }
        pink = stamp(root,8,8) { dot(art.pink,0,0,2.5,2.1) }
    }

    func flow(_ m: MusicFrame, _ amount: Double, from: CGPoint, to: CGPoint) {
        let sign: Double = slot == 0 ? 1 : -1
        let start = from.x+scale*21
        let end = to.x-scale*(slot == 0 ? 21:13)
        let span = end-start
        guard span > 12 else { root.isHidden=true; return }
        root.isHidden=false
        let age = m.time-m.beatTime
        let bass = m.time-m.accentTime
        let flight = Flight(m,amount)
        let punch = flight.height()
        let echo = impact(bass)*amount*m.accent
        let time = m.time
        let ride = min(0.31,(flight.period-BeatClock.preparation)*0.80)
        let speed = unit((age-ride*0.15*Double(slot))/ride)
        let volume = min(1.3,abs(punch)*0.58+abs(echo)*0.96)
        let roll = m.beat%2 == 0 ? 1.0 : -1.0
        func point(_ u: Double) -> CGPoint {
            let e = sin(u*Double.pi)
            let base = 3*sign*23*scale*u*(1-u)*(1-2*u)
            let sweep = sin(6.283*u-3.3*time+sign)*4.8*amount
            let response = roll*sin(6.283*u+sign*1.15)*punch*7.8
            let ripple = cos(13.7*u-16*bass)*echo*6
            let phase = u-speed
            let wake = exp(-phase*phase*38)*sin(phase*16)*bell(age,ride*1.18)*amount*12
            let y = from.y+3+(to.y-from.y)*u+base+e*sign*(sweep+response+ripple+wake)
            return CGPoint(x:start+span*u,y:y)
        }
        // Catmull–Rom tangents keep the line continuous between samples.
        let path = CGMutablePath()
        var p = point(0), prior = p, next = point(1.0/16)
        path.move(to:p)
        for i in 1...16 {
            let following = point(Double(min(16,i+1))/16)
            let a = CGPoint(x:p.x+(next.x-prior.x)/6,y:p.y+(next.y-prior.y)/6)
            let b = CGPoint(x:next.x-(following.x-p.x)/6,y:next.y-(following.y-p.y)/6)
            path.addCurve(to:next,control1:a,control2:b)
            prior = p; p = next; next = following
        }
        for shape in [halo,paint,line,glint] { shape.path = path }
        halo.lineWidth = 20 + 10*volume
        halo.opacity = Float(0.16+0.20*volume)
        paint.lineWidth = 13.2+2.3*volume
        line.lineWidth = 1.6+0.95*volume
        glint.strokeStart = max(0,speed-0.21)
        glint.strokeEnd = min(1,speed+0.09)
        glint.opacity = Float(min(1,sin(speed*Double.pi)*amount*1.12))
        let at = min(0.91,max(0.55,1-(scale*16+6)/span))
        let tip = point(at)
        let before = point(at-0.025)
        arrow.position = tip
        arrow.setAffineTransform(CGAffineTransform(rotationAngle:atan2(tip.y-before.y,tip.x-before.x)))
        flare.position = point(0.55)
        // Leave the two small stickers at their original amplitude.
        chip.position = CGPoint(x:start+span*0.36,y:from.y+(to.y-from.y)*0.36-12)
        pink.position = CGPoint(x:start+span*0.73,y:from.y+(to.y-from.y)*0.73+17)
    }
}

final class RouteConcert {
    let root = CALayer()
    let bounds: CGRect
    private let wash: Wash
    private var swell=0.0, foam=0.0
    func tide(at x:Double) -> PrinceTide {
        let (y,gradient,weight)=wash.lowerWave(x)
        // Sample directly below the moving swimmer. Limit the steepest
        // crests before the body's damped response is applied.
        let lift=0.137*bounds.height*tanh((y-0.712*bounds.height)/(0.188*bounds.height))*weight
        return PrinceTide(lift:lift,slope:0.26*tanh(gradient)*weight,beat:swell,spray:foam)
    }
    private let road: CALayer
    private let ribbonPlane: CALayer
    private var ribbons = [Int:InkRibbon]()
    private let centers: [CGFloat]
    private let scale: CGFloat
    private var seats = [CALayer]()
    private var kids = [Singer]()
    let motion: ConcertMotion
    private var links: [Bool] = []
    private let art = NetworkArt()
    init(_ size: CGSize, centers: [CGFloat], links: [Bool], motion: ConcertMotion = ConcertMotion()) {
        let r = CGRect(origin:.zero,size:size)
        self.motion = motion
        bounds = r
        self.centers = centers
        scale = RouteLayout.actorScale(r.height)
        root.frame = r
        root.backgroundColor = sheet.cgColor
        root.masksToBounds = true
        wash = Wash(in:root,bounds:r,art:art)
        road = place(root,r)
        ribbonPlane = place(root,r)
        setLinks(links)
        for i in 0..<3 {
            let group = place(root,.zero)
            seats.append(group)
            stamp(group,82,66) {
                switch i {
                case 0: art.saucer(crew:false)
                case 1: break
                default: art.starship(crew:false)
                }
            }
        }
        kids = [Singer(0,seats[0],1,-9,1.26,-0.22,true,art:art),
                Singer(1,seats[1],-18,-11,0.78,0,false,art:art),
                Singer(2,seats[1],0,-17,1.18,0,true,art:art),
                Singer(3,seats[1],18,-10,0.81,0,false,art:art),
                Singer(4,seats[2],0,0.5,0.93,0.20,false,art:art)]
        stamp(seats[1],82,66) { art.hull() }
        // Keep the original paper tooth above the pencil, even on the faces.
        for group in seats {
            let grain = CGRect(x:-38,y:-29,width:76,height:58)
            place(group,grain,plate(grain) { paperGrain(grain,0.24) })
        }
    }

    func setLinks(_ flags: [Bool]) {
        guard flags != links else { return }
        links = flags
        road.contents = plate(bounds) {
            art.roads(centers,height:bounds.height,active:flags,flowing:true)
        }
        for i in flags.indices {
            if flags[i] && ribbons[i] == nil {
                ribbons[i] = InkRibbon(in:ribbonPlane,slot:i,scale:scale,art:art)
            } else if !flags[i] { ribbons.removeValue(forKey:i)?.root.removeFromSuperlayer() }
        }
    }

    func update(_ m: MusicFrame, style: MusicStyle, pointer: CGPoint?) {
        let amount = m.presence*style.amount
        motion.advance(m,style:style)
        wash.flow(m,amount,motion:motion)
        let lead = [2,0,2,4,-1,1,3,-1][(m.beat/8)%8]
        let t = m.time
        let flight = Flight(m,amount)
        let accent = flight.recoil()
        swell=flight.height(0.018)
        foam=unit(m.shimmer*amount+0.41*m.bow.pressure*amount)
        let sign = m.beat % 2 == 0 ? 1.0 : -1.0
        let spin=motion.spin
        let factor=bounds.height/154
        for i in seats.indices {
            let group=seats[i]
            let heave=flight.height(0,weight:[0.92,1.04,0.98][i])
            let recovery=flight.recoil([0.006,0.021,0.034][i])
            let drift=amount*sin(t*2.15+Double(i)*2.18)
            let float=drift*(1-unit(abs(heave)*1.45+flight.compression*1.38))
            let rock, dx, y, squash: Double
            switch i {
            case 0:
                dx = -15.8*heave+11.7*recovery+8.4*drift+4.4*flight.sweep
                y = 92.5-23.8*heave+4.3*float
                rock = sign*0.17*heave+0.138*recovery+0.085*drift+0.073*flight.sweep
                squash = 0.038*heave-0.069*flight.compression
            case 1:
                // The centre reaches its maximum on the beat. Pitch and
                // lateral drift have their own timing so there is no flat
                // clamped hold at the top of the available space.
                dx = sign*(9.4*heave-7.6*accent)+8.4*drift+3.1*flight.sweep
                y = 60.76-13.83*heave+0.67*float
                rock = sign*(0.105*heave-0.118*recovery)+0.043*drift+0.058*flight.sweep
                squash = 0.026*heave-0.045*flight.compression
            default:
                let arc=motion.arc
                dx = 15.4*heave-10*recovery+8.5*drift+14.7*arc
                y = 89.5-20.6*heave-3.7*float-3.0*arc
                rock = spin-sign*(0.24*heave-0.16*recovery)+0.114*drift-0.105*flight.sweep
                squash = 0.036*heave-0.062*flight.compression
            }
            let room=(i==0 ? 50.0:52.5)*factor+8
            let x=max(room,min(bounds.width-room,centers[i]+factor*dx))
            group.position=CGPoint(x:x,y:factor*y)
            group.setAffineTransform(CGAffineTransform(rotationAngle:rock)
                .scaledBy(x:scale*(1-squash*0.66),y:scale*(1+squash)))
        }
        for (i,ribbon) in ribbons {
            ribbon.flow(m,amount,from:seats[i].position,to:seats[i+1].position)
        }
        for i in kids.indices {
            kids[i].pose(m,amount:amount,flight:flight,lead:lead,stabilize:i == 4 ? spin:0)
        }
        for i in kids.indices {
            // The lead turns to a partner, the others follow the lead. During
            // a chorus, the end seats look inward and the middle looks back.
            let partner = (m.beat/4)%2 == 0 ? 0 : 4
            let focus = lead >= 0 && lead != i ? lead : (i == 2 ? partner : 2)
            let target = pointer ?? root.convert(.zero,from:kids[focus].head)
            kids[i].sing(m,amount:amount,root:root,target:target,lead:lead)
        }
    }
    var moonY: Double { seats[1].position.y }
    var presentedMoonY: Double? { seats[1].presentation().map { Double($0.position.y) } }
    #if PANEL_TESTS
    var bowStrokes: [(Double,Double)] { wash.strokes }
    var vessels: [CGPoint] { seats.map { $0.position } }
    var gaze: [CGPoint] { kids.map { $0.direction(in:root) } }
    var pathImage: Any? { road.contents }
    var liveRoads: Int { ribbons.count }
    #endif
}

#if PANEL_TESTS
private extension Singer {
    func direction(in root: CALayer) -> CGPoint {
        let origin = root.convert(CGPoint.zero,from:head)
        let end = root.convert(gaze,from:head)
        return CGPoint(x:end.x-origin.x,y:end.y-origin.y)
    }
}
#endif

