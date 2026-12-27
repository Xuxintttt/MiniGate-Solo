import Foundation
import CoreGraphics

// A single clock and one hip in window coordinates. All other anchors are in
// figure coordinates (positive Y down). The route is independent of frame rate.
private func ease(_ u:Double) -> Double {
    let f = min(1,max(0,u))
    return f*f*(3-2*f)
}
private func mix(_ a:Double,_ b:Double,_ f:Double) -> Double { a+(b-a)*f }
func princeMix(_ a:CGPoint,_ b:CGPoint,_ f:Double) -> CGPoint {
    CGPoint(x:mix(a.x,b.x,f),y:mix(a.y,b.y,f))
}
func pivot(_ a:CGPoint,_ angle:Double,_ length:Double) -> CGPoint {
    CGPoint(x:a.x+sin(angle)*length,y:a.y+cos(angle)*length)
}
private func polar(_ p:CGPoint,_ a:Double) -> CGPoint {
    CGPoint(x:p.x*cos(a)-p.y*sin(a),y:p.y*cos(a)+p.x*sin(a))
}

struct PrinceStage {
    let sky, sea: CGRect
    let floorSpace: Double
    // The same point goes through every layer. Reserve the radius of the
    // outstretched helmet, never the width or location of a caption.
    private var left:Double { max(sky.minX,sea.minX)+53 }
    var span:Double { max(0,min(sky.maxX,sea.maxX)-53-left) }
    func x(_ g:PrinceGlide)->Double { left+g.u*span }
}

// The cloth senses the motion at the collar first. Each successive part
// follows it through a damped response with a longer memory. The exact
// solution of three cascaded low-pass filters for a linear change of input
// is independent of the number of display callbacks during the change.
struct PrinceBreeze {
    var near=0.0, middle=0.0, tip=0.0
    mutating func advance(_ dt:Double, from a:Double, to b:Double) {
        guard dt>1e-7 && dt.isFinite else{return}
        let h=dt*7.9, s=(b-a)/h, e=exp(-h)
        let y0=near-a+s, y1=middle-a+2*s, y2=tip-a+3*s
        near=b-s+e*y0
        middle=b-2*s+e*(y1+h*y0)
        tip=b-3*s+e*(y2+h*(y1+0.5*h*y0))
    }
    func sample(_ drive:Double, _ u:Double) -> Double {
        let v=1-u
        return drive*v*v*v+3*near*u*v*v+3*middle*u*u*v+tip*u*u*u
    }
}

// A second clock carries the whole rig laterally. The signed speed leads the
// gaze, pitch, thrust and wake, all of which turn continuously through zero.
// Distance keeps increasing on the way back, so feet and wheels never rewind.
struct PrinceGlide {
    let u, velocity, distance:Double
    var breeze=PrinceBreeze()
    var effort:Double?=nil
    var drive:Double {sin(.pi*0.5*min(1,max(-1,(effort ?? velocity)/0.137)))}
    static func demo(_ t:Double) -> PrinceGlide {
        let a=Double.pi*2/14
        func past(_ delay:Double) -> Double {
            sin(.pi*0.5*min(1,max(-1,0.488*a*sin((t-delay)*a)/0.137)))
        }
        return PrinceGlide(u:0.5-0.488*cos(t*a),velocity:0.488*a*sin(t*a),distance:t*0.145,
                           breeze:PrinceBreeze(near:past(0.127),middle:past(0.253),tip:past(0.38)))
    }
}

private struct PrinceRoam {
    private var state:UInt64
    private var origin=0.0, target=0.0, travelled=0.0
    private var elapsed=0.0, delay=0.0, length=0.0, ramp=0.0, accent=0.0
    private var east=false
    private var midStop=false
    private var lastHeading=0.0
    private let longForm:Bool
    init(seed:UInt64,longForm:Bool,area:Int) {
        self.longForm=longForm
        state=seed ^ 0xa4ba353ca847d5d9
        origin=random()
        if origin<0.30 {east=true}
        else if origin<0.70 {east=random()<0.5}
        choose(first:true,area:area)
        lastHeading=east ? 1:-1
    }
    // During a rest the swimmer can continue to lie on his back. Turn
    // smoothly through vertical just before the next outgoing glide.
    var heading:Double {
        let f=min(0.82,delay)
        return mix(lastHeading,east ? 1:-1,ease((elapsed-delay+f)/max(1e-6,f)))
    }
    private mutating func random() -> Double {
        state=state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state>>11)/9007199254740992
    }
    private mutating func choose(first:Bool=false,area:Int) {
        if !first {
            lastHeading=east ? 1:-1
            if !midStop || random()<0.38 {east.toggle()}
            travelled+=abs(target-origin)
            origin=target
        }
        // Occasionally brake to inspect somewhere in the middle, then
        // continue on or drift back. Endpoints are sampled anew each time.
        midStop = !first && !midStop && random()<0.30
        let reach=midStop ? 0.31+0.38*random():1-0.14*pow(random(),1.7)
        target=east ? reach:1-reach
        delay=first ? 0.12+random()*0.44:0.15+1.28*pow(random(),2)
        if longForm {
            // Seconds here are on the excursion clock (tenth speed).
            // At a seat he can watch for minutes before changing seats.
            let bounds:ClosedRange<Double>
            switch area {
            case 0,3: bounds=5.8...14.1
            case 1,4: bounds=0.92...3.8
            default: bounds=3.8...9.1
            }
            delay=mix(bounds.lowerBound,bounds.upperBound,random())
            if first {delay*=0.61}
        }
        let distance=abs(target-origin)
        let speed=0.146+0.056*random()
        ramp=min(0.92+0.52*random(),distance/speed*0.78)
        length=distance/speed+ramp
        accent=0.29*(random()-0.5)
    }
    mutating func advance(_ dt:Double, area:Int) {
        elapsed+=dt
        while elapsed>=length+delay {
            elapsed-=length+delay
            choose(area:area)
        }
    }
    var sample:PrinceGlide {
        let t=min(length,max(0,elapsed-delay))
        let edge=min(t,length-t)
        let f=min(1,edge/ramp)
        let s=(edge-0.5*ramp*f-0.5*ramp*sin(.pi*f)/Double.pi)/(length-ramp)
        let u=t<length/2 ? s:1-s
        let a=2*Double.pi*u
        let progress=u+accent*sin(a)/(2*Double.pi)
        let v=(1-cos(.pi*f))*0.5*(1+accent*cos(a))/(length-ramp)
        return PrinceGlide(u:mix(origin,target,progress),velocity:(target-origin)*v,
                           distance:travelled+abs(target-origin)*progress)
    }
}
// The third drawn bow stroke supplies its actual Y and tangent at the swimmer.
// Keep buoyancy continuous across dropped beats and silence. Reset only the
// audio response after a pause. The prince's journey itself never seeks.
struct PrinceTide {
    var lift=0.0, slope=0.0, beat=0.0, spray=0.0
    mutating func follow(_ next:PrinceTide, dt:Double) {
        let step=max(0,min(0.06,dt))
        lift=mix(lift,next.lift,1-exp(-step*10))
        slope=mix(slope,next.slope,1-exp(-step*8))
        beat=mix(beat,next.beat,1-exp(-step*32))
        spray=mix(spray,next.spray,1-exp(-step*14))
    }
}

// Measurements in the unscaled model. The shoulder is free to lift, but
// the upper arm, forearm, thigh and shin do not stretch when reaching.
enum PrinceSize {
    static let arm=10.3, thigh=12.4, shin=12.45
    static let collar=CGPoint(x:-0.45,y:-13.12)
    static let sole=3.48
    static let tile=CGRect(x:-78,y:-74,width:156,height:144)
}
struct PrinceLimb {
    let root, joint, tip: CGPoint
    // Signed differences in z complete the two projected lengths. A
    // resting elbow comes around the rib cage. A seated thigh points
    // towards the viewer instead of spreading across the ledge.
    var depthA=0.0, depthB=0.0
    var proximal:Double {hypot(hypot(root.x-joint.x,root.y-joint.y),depthA)}
    var distal:Double {hypot(hypot(tip.x-joint.x,tip.y-joint.y),depthB)}
    // Two exact-length segments. Clamp at the shoulder's reach, and derive
    // accessories from the solved endpoint, never from the requested point.
    static func reach(_ root:CGPoint, _ target:CGPoint, side:Double, extensionPhase:Double, fold:Double) -> PrinceLimb {
        let x=target.x-root.x, y=target.y-root.y
        let r=hypot(x,y), length=PrinceSize.arm, reach=min(2*length-0.02,max(2.0,r))
        // To change elbow side the arm must pass through full extension.
        let h=sqrt(max(0,length*length-reach*reach/4))*cos(.pi*extensionPhase)
        let d=2*sqrt(max(0,length*length-h*h))
        let dx=r>0.0001 ? x/r:side, dy=r>0.0001 ? y/r:0
        let arc=h*cos(fold), depth=h*sin(fold)
        return PrinceLimb(root:root,
            joint:CGPoint(x:root.x+dx*d/2+side*dy*arc,y:root.y+dy*d/2-side*dx*arc),
            tip:CGPoint(x:root.x+dx*d,y:root.y+dy*d),depthA:depth,depthB:-depth)
    }
}

// A fixed-length cloth strip solved in screen space. The first stitch is
// always in the collar. Taking the roll out of the tangent keeps gravity
// pointing down while the actor swings, spins or turns onto their back.
struct PrinceScarf {
    static let sections=18, length=44.5
    let points:[CGPoint]
    init(_ p:PrincePose) {
        var q=polar(PrinceSize.collar,p.roll)
        var knots=[q]
        knots.reserveCapacity(Self.sections+1)
        // Anticipate the lower rail by the phase of the descent. Deriving
        // this from a moving crest makes the tip snap on a short viewport.
        let tucked=p.railWind
        let speed=1.12*p.space+0.44*p.jet
        let length=Self.length/Double(Self.sections)
        let breath=p.t*1.94+0.21*sin(0.73*p.t)
        let sway=0.28*sin(breath)+0.13*cos(1.13*p.t)
        for i in 0..<Self.sections {
            let u=(Double(i)+0.5)/Double(Self.sections)
            let motion=p.breeze.sample(p.drift,u)
            // An ambient breeze remains when the rider pauses. It varies
            // slowly enough for the tail to settle before the next gesture.
            let gust=0.88+0.22*sin(breath-2.8*u)+0.095*cos(p.t*0.91-1.6*u)
            let wind=tanh(2.82*motion+gust)
            let ripple=sin(4.45*p.t-6.71*u+sway-0.89*p.jet)
            let curl=sin(7.24*p.t-10.1*u+0.38*cos(breath))
            let wave=((0.18+0.24*u)*ripple+0.135*u*curl)*(1-0.38*p.quiet)
            var angle=wind*(1.58+speed*0.11-0.13*u)+wave
            angle+=0.16*wind*sin(4.65*u+breath-0.79*p.hold)
            angle+=0.12*p.sit*wind+0.23*p.jet*wind
            // The fabric drops under its own weight when the other hand
            // takes the cords. Air still runs along the free end.
            angle *= 1-0.43*p.hold*(1-0.43*abs(motion))
            let current=wind*(1.51+0.08*p.beat)+0.27*ripple-0.78*p.slope
            angle=mix(angle,current,p.swim)
            // The short lower margin behaves like a rising air current:
            // curve the hem back into the print without shortening the strip.
            let edge=1.77+0.21*ripple+0.12*curl+0.12*p.slope
            angle=mix(angle,edge,tucked)
            q=CGPoint(x:q.x-sin(angle)*length,y:q.y+cos(angle)*length)
            knots.append(q)
        }
        points=knots.map{polar($0,-p.roll)}
    }
}

struct PrincePose {
    var t:Double
    var phase=0.0
    var hip:CGPoint
    var scale=1.0, roll=0.0, neck=0.0, reflect=0.0
    var quiet=0.0
    var lookX=0.0, lookY=0.0, blink=0.0, wonder=0.0
    var sit=0.0, swim=0.0, space=0.0, jet=0.0, wind=0.0, orbit=0.0
    var helmet=0.0, remove=0.0, handle=0.0
    var cast=0.0, hold=0.0, hand=1.0
    var pin=CGPoint.zero
    var star=0.0, beat=0.0, foam=0.0, slope=0.0
    var paddle=0.0, kick=0.0, sway=0.0, peek=0.0
    var drift=0.0, run=0.0
    var breeze=PrinceBreeze(), railWind=0.0, stand=0.0, crouch=0.0
    // Small transfers of weight give the edge glide a push and a landing.
    mutating func coast() {
        let step=run*Double.pi*13
        let moving=drift*drift*sit
        hip.y -= moving*(1.23-1.15*cos(step))
        roll += drift*sit*(0.085+0.048*sin(step))
        neck -= 0.045*drift*sit
        kick += moving*0.42*sin(step-0.85)
    }
    // The chin describes an arc about the top of the collar. In a deep bow
    // the temple comes forward and the back of the neck stays in the scarf.
    var turn:Double { tanh(0.93*lookX) }
    var head:CGPoint {
        CGPoint(x:8.35*sin(neck)+0.45*turn,y:-14.58-8.35*cos(neck)+0.48*lookY)
    }
    var chin:CGPoint {
        let v=polar(CGPoint(x:2.14*turn,y:8.48),neck)
        return CGPoint(x:head.x+v.x,y:head.y+v.y)
    }
    var grip:CGPoint { CGPoint(x:hand*13.2,y:-33.6) }
    func project(_ p:CGPoint) -> CGPoint {
        let v=polar(p,roll)
        return CGPoint(x:hip.x+scale*v.x,y:hip.y+scale*v.y)
    }
    // The glove follows the rim, outside the face. On the return trip the
    // same path is traversed backwards. The neck pivots independently inside the dome.
    var glass:CGPoint {
        let free=CGPoint(x:-26.5,y:-11.4+0.7*sway)
        let c=princeMix(CGPoint(x:head.x,y:head.y-1.35),free,remove)
        return CGPoint(x:c.x,y:c.y-7.6*sin(.pi*remove))
    }
    var latch:CGPoint {
        let angle=mix(-0.83,1.27,remove)
        return pivot(glass,angle,14.4)
    }
    func arm(_ s:Double) -> PrinceLimb {
        let pulling=s==hand ? hold:0
        let shoulder=CGPoint(x:s*(4.44+0.96*pulling),y:-12.12-2.62*pulling)
        var target=CGPoint(x:s*(7.9+1.18*sway),y:6.32+0.86*s*sway)
        let tapping=(s>0 ? beat:0)+0.44*drift*drift*(0.5+0.5*s*sin(run*Double.pi*13))
        target=princeMix(target,CGPoint(x:s*(11.01+0.61*peek),y:0.96-2.75*tapping),sit)
        // On the music ledge he steadies the wrappings against the wind.
        let balance=s>0 ? CGPoint(x:8.95+0.86*sway,y:6.33+0.47*sway) :
                          CGPoint(x:-0.42+0.44*sway,y:-9.05+0.62*beat)
        target=princeMix(target,balance,stand)
        if s>0 {
            let palm=CGPoint(x:chin.x-0.27,y:chin.y+0.86)
            target=princeMix(target,palm,reflect)
            target.y+=sin(Double.pi*reflect)*2.84
        }
        let turn=t*Double.pi/2+s*1.2
        target=princeMix(target,CGPoint(x:s*(20.72+2.1*cos(turn)),y:-9+7*sin(turn)),space)
        let relaxation=CGPoint(x:s*(14.31+1.43*cos(t*0.67+s)),y:0.83+1.8*sin(t*0.61+s))
        target=princeMix(target,relaxation,quiet*space)
        let stroke=paddle+(s>0 ? 0:Double.pi)
        let scale=1-0.79*quiet
        let swimTarget=CGPoint(x:s*(15.51+3.75*sin(stroke)*scale),y:-11.8+14.1*cos(stroke)*scale)
        target=princeMix(target,swimTarget,swim)
        if s<0 {target=princeMix(target,latch,handle)}
        if s==hand {
            target=princeMix(target,grip,hold)
            target.x+=s*7.2*sin(.pi*hold)
        } else {
            // The free hand gathers the collar. Elbow stays below the palm.
            let chest=CGPoint(x:s*(0.66+0.52*sway),y:-9.6+0.57*sin(t*2.35))
            target=princeMix(target,chest,hold)
            target.y+=sin(.pi*hold)*2.41
        }
        let gather=s>0 ? reflect:max(handle,stand)
        let rear=1.19*sit*(1-gather)+0.54*stand*(s>0 ? 1:0)+0.49*space+0.36*quiet
        return .reach(shoulder,target,side:s,extensionPhase:swim+pulling,fold:min(1.33,rear))
    }
    func leg(_ s:Double) -> PrinceLimb {
        let base=CGPoint(x:s*2.63,y:-0.8)
        let swing=sin(kick+(s<0 ? .pi:0))*(1-0.81*quiet)
        let seated=s*(0.27+0.098*swing+0.072*beat)+0.32+0.19*drift
        let stride=mix(s*(0.21+0.14*swing),seated,sit)
        let reach=mix(stride,s*(0.24+0.17*swing),swim)
        let trailing=0.073*s+0.023*swing+0.083*hand-0.19*drift+0.055*sin(kick*0.5)
        let quiet=mix(reach,trailing,hold)
        let thigh=mix(quiet,s*(0.13+0.032*s+0.43*crouch),stand)
        let depth=0.99*sit+hold*(0.38+0.17*s*hand)
        let knee=pivot(base,thigh,PrinceSize.thigh*cos(depth))
        let free=0.13-0.19*sit+0.22*swing+0.19*beat+space*(0.16+0.20*sway)
        let wave=mix(s*free-(0.18+0.18*drift)*sit,s*(0.09+0.32*swing),swim)
        let loose=mix(wave,0.15*hand-0.31*drift+0.036*swing-0.069*s,hold)
        let shin=mix(loose,s*(-0.096-0.032*s-0.45*crouch),stand)
        return PrinceLimb(root:base,joint:knee,tip:pivot(knee,shin,PrinceSize.shin),depthA:PrinceSize.thigh*sin(depth))
    }
}

// The two perches, two pendulums and two interior scenes overlap. Each
// channel has a separate lead-in: the eye leads the neck, the hand reaches
// before the line tightens, the jet lights before the centre of mass moves.
enum PrinceJourney {
    static let duration=48.0
    static let highlights:[Double]=[1.4,3.95,9.55,17.3,23.2,25.2,31.0,38.2]
    static func time(_ at:Double) -> Double {
        let t=at.truncatingRemainder(dividingBy:duration)
        return t<0 ? t+duration:t
    }
    static func sample(_ at:Double,_ stage:PrinceStage,_ tide:PrinceTide = PrinceTide(),
                       motion:Double?=nil, glide:PrinceGlide?=nil, eyeTime:Double?=nil) -> PrincePose {
        let t=time(at), tau=Double.pi*2, m=motion ?? at
        let slide=glide ?? PrinceGlide.demo(at), dx=slide.drive
        let x=stage.x(slide)
        func ramp(_ a:Double,_ b:Double) -> Double { ease((t-a)/(b-a)) }
        func span(_ a:Double,_ b:Double,_ c:Double,_ d:Double) -> Double {
            ramp(a,b)*(1-ramp(c,d))
        }
        func pulse(_ a:Double,_ duration:Double) -> Double {
            let f=(t-a)/duration
            return f>0 && f<1 ? pow(sin(.pi*f),2):0
        }
        let a=stage.sky, b=stage.sea
        let air=span(6.15,7.85,13.65,15.35)
        let comeback=span(39.9,41.5,46.45,47.93)
        let flying=air+comeback
        let floating=span(27.12,28.34,34.06,34.93)
        let first=span(14.8,15.8,19.51,20.92)
        let second=span(35.55,36.78,39.85,40.94)
        let sitA=1-ramp(6.05,6.85)+ramp(47.4,47.98)
        let sitB=span(20.13,21.05,25.78,26.54)
        let inspect=span(2.89,3.54,4.78,5.43)
        let bare=span(2.26,3.32,4.98,5.98)
        let listen=span(21.75,22.65,24.83,25.55)
        let beat=tide.beat*span(19.56,20.9,39.9,41.2)
        let bob=sin(m*tau/3), sway=sin(m*tau/2.4)
        let top=CGPoint(x:x,y:a.minY-2.4)
        var p=PrincePose(t:m,phase:t,hip:top)
        p.drift=dx
        p.breeze=slide.breeze
        p.run=slide.distance
        // The seat and the short moment on both feet share the same
        // horizontal trajectory. Play it backwards when coming out of the sea.
        p.stand=span(23.93,24.91,26.01,26.91)
        p.crouch=pulse(25.35,0.68)
        p.sit=(sitA+sitB)*(1-p.stand)
        p.beat=beat
        p.swim=floating
        p.space=flying
        p.peek=inspect
        p.reflect=span(3.2,3.87,4.67,5.29)+span(21.42,22.54,23.35,24.02)
        p.sway=sway
        p.paddle=m*tau/2.4+0.23*beat
        p.kick=m*tau/1.6+0.13*bob+0.17*beat
        p.foam=tide.spray
        p.slope=tide.slope*floating
        p.star=span(0.05,0.58,1.91,2.66)
        p.handle=span(1.83,2.22,6.02,6.4)
        p.remove=bare
        p.helmet=1-ramp(13.6,14.95)+ramp(40.18,41.62)
        p.jet=pulse(6.47,0.84)+pulse(9.10,1.02)+pulse(12.14,0.9)
             + pulse(40.6,0.95)+pulse(42.48,1.13)+pulse(44.82,1.11)+pulse(46.4,0.8)
        p.wind=0.5*bob+0.23*sin(m*tau/1.2)+0.86*flying+0.68*p.jet+0.52*abs(dx)
        p.hand=t<28 ? 1:-1
        p.hold=span(14.14,15.23,19.54,20.84)+span(35.12,36.04,40.07,41.08)
        p.cast=span(14.56,15.14,19.81,20.48)+span(35.58,36.17,40.12,40.72)
        p.pin=t<28 ? CGPoint(x:x+12,y:a.maxY-1):CGPoint(x:x-13,y:b.maxY-4)
        p.blink=0
        for at in [1.92,3.05,4.56,6.39,8.65,11.85,12.25,14.12,16.43,19.32,21.21,
                   24.44,26.48,27.24,30.12,33.36,35.74,38.52,40.5,42.46,45.04,47.65] {
            let dt=time(eyeTime ?? m)-at
            if abs(dt)<0.14 { p.blink=ease((dt+0.081)/0.071)*(1-ease((dt-0.024)/0.096)); break }
        }
        let up=1-ramp(1.91,2.53)+ramp(47.23,47.93)
        p.lookX=0.24*sin(m*tau/6)+0.76*dx+0.32*up-0.44*bare-0.43*dx*floating
        p.lookY = -0.88*up+0.98*inspect+0.35*air*sway-0.80*(first+second)
                  + 0.82*listen-0.14*floating-0.83*comeback
        p.lookX=mix(p.lookX,-1.93+0.12*sway,inspect)
        p.lookX=mix(p.lookX,-0.64+0.22*sway,listen)
        p.lookX=mix(p.lookX,1.32*p.hand+0.13*sway,first+second)
        p.wonder=inspect+0.69*air+0.55*second
        p.neck=0.037*sway-0.14*up-0.45*inspect-0.18*listen-0.31*dx*floating+0.08*beat
        // Lean slightly away from the reaching hand. The wrist and
        // knotted strings remain visible beside the swept fringe.
        p.neck-=0.16*p.hand*p.hold
        let seated = -0.081 + 0.048*bob
        p.roll = seated-0.12*inspect-0.04*listen
        p.scale=min(1.16,(a.minY-5)/41)
        p.hip.y += 1.45*pulse(5.92,0.46)-4.2*pulse(6.25,0.81)
        let lip=CGPoint(x:x,y:b.minY+2.7)
        let small=min(1,(b.minY-a.maxY-2)/44)

        // Fly in broad arcs across the actual nebula. Neither descent nor
        // landing changes the lateral course. On the rope the glove trails
        // the moving hook, with a second, independent pendulum motion.
        if t>6.3 && t<21.25 {
            let leave=ramp(6.3,8.14)
            let orbit=span(7.45,8.89,12.29,13.47)
            p.orbit=orbit
            let curve=0.58*sin(7.4*slide.u+0.91*m)+0.32*sin(1.69*m-1.44)
                      + 0.10*cos(12*slide.u-1.75*m)
            let height=a.midY+7+orbit*(a.height*0.23*curve-5.7*p.jet)
            p.hip.y=mix(p.hip.y,height,leave)
            p.roll=mix(p.roll,0.51*dx+0.31*sin(m*1.57)+0.10*sway,leave)
            p.scale=mix(p.scale,min(1.16,1.0+(a.width-766)/535),leave)
            p.hip.y=mix(p.hip.y,a.maxY+14,ramp(13.14,14.36))
            p.roll=mix(p.roll,0.05,ramp(12.8,13.65))
            p.scale=mix(p.scale,0.77*small,ramp(12.74,13.67))
            let angle=0.20*dx+0.33*sin((m-15.85)*3.22)*exp(-0.11*max(0,t-15.8))
            let length=15.2*small+1.5*sin(m*3.2)
            p.roll=mix(p.roll,angle,first)
            let rope=pivot(p.pin,-angle,length)
            let offset=polar(p.grip,angle)
            let bound=CGPoint(x:rope.x-offset.x*p.scale,y:rope.y-offset.y*p.scale)
            p.hip=princeMix(p.hip,bound,first)
            let perch=ramp(19.53,21.04)
            p.hip=princeMix(p.hip,lip,perch)
            p.roll=mix(p.roll,seated,perch)
            p.scale=mix(p.scale,1.04*small,perch)
        }

        // Roll to either side for a backstroke. At a reversal he sits up
        // in the water before pushing off with his head leading again.
        if t>=21.25 && t<43.95 {
            p.hip=lip
            p.scale=1.04*small
            let enter=ramp(26.03,27.59), dive=ramp(27.03,28.32)
            let y=b.minY+b.height*0.675
            let tideY=y+5.2*sin(m*2.23)+tide.lift-2.8*beat+4.7*sin(11*slide.u+0.84*m)
            p.hip.y=mix(lip.y,b.minY+0.641*b.height,enter)
            p.hip.y=mix(p.hip.y,tideY,dive)
            p.hip.y -= 4.8*pulse(25.79,0.73)
            p.hip.y += 5.5*pulse(27.46,0.84)
            p.roll=mix(p.roll,0.09,ramp(26.13,26.69))
            p.roll=mix(p.roll,1.18*dx+0.065*bob+p.slope-0.041*dx*beat,dive)
            p.scale=mix(p.scale,0.78,ramp(26.1,26.97))
            p.scale=mix(p.scale,1.14,dive)
            p.hip.y=mix(p.hip.y,b.maxY-22,ramp(33.94,35.18))
            p.roll=mix(p.roll,0.05,ramp(35.0,36.37))
            p.scale=mix(p.scale,0.89,ramp(34.1,35.64))

            // The other hand takes the lower rope. In a short viewport
            // the knees curl toward the print while the hook keeps moving.
            let room=ease((stage.floorSpace-42)/58)
            let angle=mix(-1.62,0.18*dx,room)
                       - (0.078+0.188*room+0.042*beat)*sin((m-36.8)*2.72)
            let length=mix(7,26,room)+2.3*bob-1.4*beat
            p.pin.x-=24*(1-room)
            let palm=pivot(p.pin,-angle*room,length)
            let rope=CGPoint(x:palm.x+12*(1-room),y:palm.y+6*(1-room))
            p.roll=mix(p.roll,angle,second)
            p.scale=mix(p.scale,mix(0.68,0.94,room),second)
            let offset=polar(p.grip,angle)
            let hang=CGPoint(x:rope.x-offset.x*p.scale,y:rope.y-offset.y*p.scale)
            p.hip=princeMix(p.hip,hang,second)
            let home=ramp(40.25,43.95)
            p.hip.y=mix(p.hip.y,b.minY+0.69*b.height,ramp(41.1,43.14))
            p.hip.y=mix(p.hip.y,lip.y,ramp(42.90,43.95))
            p.roll=mix(p.roll,0.78*dx,span(40.41,41.52,42.5,43.48))
            p.roll=mix(p.roll,0,ramp(43.17,43.95))
            p.scale=mix(p.scale,0.89*small,home)-0.14*span(42.56,43.07,43.55,43.93)
        }
        if t>=43.95 {
            p.hip=lip
            p.roll=0
            p.scale=0.89*small
            p.hip.y=mix(lip.y,a.maxY+15,ramp(43.95,44.95))
            p.hip.y=mix(p.hip.y,a.minY+a.height*0.45,ramp(45.12,46.58))
            let home=ramp(46.35,47.81)
            p.hip=princeMix(p.hip,top,home)
            p.hip.y -= 2.9*pulse(47.21,0.6)
            p.roll=mix(0.36*dx*span(45,45.56,46.0,46.67),seated,home)
            p.scale=mix(p.scale,min(1.16,(a.minY-5)/41),home)
        }
        p.hip.y -= sitB*(4.54+1.6*beat+0.78*pulse(22.73,0.46))
        p.roll += sitB*0.057*beat
        p.wind += floating*0.35
        p.coast()
        if p.stand>0 {
            let rise=span(23.93,24.91,25.91,26.8)
            p.roll=mix(p.roll,0.013+0.021*sway+0.007*beat,p.stand)
            p.neck=mix(p.neck,-0.16+0.11*bob+0.05*beat,p.stand)
            p.lookY=mix(p.lookY,-0.63+0.18*bob,p.stand)
            p.lookX=mix(p.lookX,0.25+0.72*dx+0.25*sway,p.stand)
            let foot=max(p.project(p.leg(1).tip).y,p.project(p.leg(-1).tip).y)
            let clearance=foot-p.hip.y+PrinceSize.sole*p.scale
            let spring = -4.18*pulse(25.93,0.73)
            p.hip.y=mix(p.hip.y,b.minY-clearance+0.71,rise)+spring
        }
        // At minimum height the leading edge of the sea is already close
        // to the viewport. Catch the updraft on the way into the water,
        // before a full scarf reversal could reach below the paper.
        let rail=span(31.8,34.4,41.17,43.83)
        let shallows=span(26.2,27.57,41.17,43.83)
        p.railWind=mix(shallows,rail,ease((stage.floorSpace-32)/11))*(1-ease((stage.floorSpace-93)/24))
        return p
    }
}
// A walk on six connected locations. Routes can be taken either way, and the
// two seats have an extra direct glide. Only the travel coordinate changes
// direction. Blinks, hair, splashes, cloth, buoyancy and kicks keep advancing.
struct PrinceTour {
    private var roam:PrinceRoam
    private var breeze=PrinceBreeze()
    private static let marks=[0.0,10.64,17.31,23.28,31.26,38.35]
    private static let paths=[[1,3,5],[0,2],[1,3],[0,2,4],[3,5],[4,0]]
    private var state:UInt64
    private var visited=[Int](repeating:0,count:6)
    private var turns=0, prior = -1
    private var elapsed=0.0, travel=0.0, rest=0.0
    private var start=0.0, end=0.0, shortcut=false
    private(set) var from=0, to=0
    private(set) var clock=0.0
    // Travel, local activity and the natural blink / music clocks are
    // independent. Staying with one landscape never stops the performer.
    enum Timing {case panel, preview}
    private let timing:Timing
    private static let visits=[960.0...1200,870...1140,720...900,960...1200,840...1140,720...920]
    private static let brief=[6.1...9.5,7.2...11.4,5.6...8.9,6.8...10.2,7.4...11.8,5.7...8.9]
    var atRest:Bool {elapsed<rest}
    var visitDuration:Double {rest}
    var travelDuration:Double {travel}
    private var bodyTime:Double {clock*0.81}
    private var lingering:Double {atRest ? pow(sin(.pi*elapsed/rest),2):0}


    init(seed:UInt64 = UInt64.random(in:0...UInt64.max),timing:Timing = .panel) {
        self.timing=timing
        state=seed &* 6364136223846793005 &+ 1442695040888963407
        let startIndex=Int((Double(state>>11)/9007199254740992)*6)
        from=startIndex
        roam=PrinceRoam(seed:seed,longForm:timing == .panel,area:startIndex)
        clock=random()*48
        depart()
    }
    // The seed is per visible companion, never saved as a preference.
    // A fixed seed also lets the motion tests replay any particular journey.
    private mutating func random() -> Double {
        state=state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state>>11)/9007199254740992
    }
    private func distance(_ a:Int,_ b:Int) -> Int {
        let d=abs(a-b)
        if a==b {return 0}
        if Self.paths[a].contains(b) {return 1}
        return min(d,6-d)
    }
    private mutating func depart() {
        turns+=1
        visited[from]=turns
        let oldest=visited.min()!
        var pool=Self.paths[from]
        if turns-oldest>=7 {
            // Prevent a run of coin tosses from starving a picture. Each
            // step now reduces the distance to the least recently seen stop.
            let stale=visited.firstIndex(of:oldest)!
            pool=pool.filter{distance($0,stale)<distance(from,stale)}
        } else {
            let fresh=pool.filter{visited[$0]==0}
            if !fresh.isEmpty {pool=fresh}
            else if pool.count>1 && random()<0.80 {pool.removeAll{$0==prior}}
        }
        to=pool[Int(random()*Double(pool.count))]
        shortcut=abs(from-to)==3
        start=Self.marks[from]
        end=Self.marks[to]
        if from==0 && to==5 {start=PrinceJourney.duration}
        if from==5 && to==0 {end=PrinceJourney.duration}
        let length=shortcut ? 4.84:abs(end-start)
        travel=length*(1.09+0.27*random())+0.59
        let pause=(timing == .panel ? Self.visits:Self.brief)[from]
        rest=mix(pause.lowerBound,pause.upperBound,random())
    }

    mutating func advance(_ dt:Double) {
        guard dt>0 && dt.isFinite else{return}
        let before=pace, oldDrive=glide.drive
        clock+=dt
        elapsed+=dt
        while elapsed>=travel+rest {
            elapsed-=travel+rest
            prior=from
            from=to
            depart()
        }
        // Integrating both ends keeps the horizontal itinerary in sync
        // across displays with different refresh rates.
        roam.advance(dt*(before+pace)*0.5,area:from)
        let nextDrive=glide.drive
        breeze.advance(dt,from:oldDrive,to:nextDrive)
    }
    // Integrate a trapezoidal velocity with cosine ramps. Both ends have
    // zero velocity and acceleration, including an immediate about-turn.
    private var progress:Double {
        let r=0.74
        let x=max(0,min(travel,elapsed-rest))
        func start(_ u:Double)->Double {
            (u-r/Double.pi*sin(Double.pi*u/r))*0.5/(travel-r)
        }
        if x<r {return start(x)}
        if x>travel-r {return 1-start(travel-x)}
        return (x-r/2)/(travel-r)
    }
    var phase:Double { shortcut ? 0:PrinceJourney.time(mix(start,end,progress)) }
    private var pace:Double {
        if timing == .panel {return 0.094*actionSpeed}
        // Slower lateral drift on arrival, with both ends at zero derivative.
        return (0.66-0.16*lingering)*actionSpeed
    }
    private var actionSpeed:Double {
        if shortcut {
            let u=from==0 ? progress:1-progress
            return 1+0.06*pow(sin(.pi*u),2)-0.4*ease((u-0.74)/0.26)
        }
        let t=phase
        func weight(_ a:Double,_ b:Double,_ c:Double,_ d:Double)->Double {
            ease((t-a)/(b-a))*(1-ease((t-c)/(d-c)))
        }
        // Slow to look over the edge. Catch the breeze on the two ropes.
        return 1-0.68*weight(2.18,3.25,4.67,5.86)-0.40*weight(21.43,22.6,23.5,24.86)
            + 0.10*weight(14.7,16.0,19.5,21.0)+0.08*weight(35.7,36.7,39.6,40.8)
            - 0.84*weight(24.18,24.82,25.63,26.42)
    }
    var glide:PrinceGlide {
        let g=roam.sample
        return PrinceGlide(u:g.u,velocity:g.velocity*pace,distance:g.distance,breeze:breeze,
                           effort:timing == .panel ? g.velocity*actionSpeed*0.46:nil)
    }
    // Make a small performance within one location. The long and short
    // previews share the rig, but only the real residence uses this clock.
    // Gentle envelopes make arrival and departure exact matches to the
    // original six routes (position and first derivative).
    private func stay(_ stage:PrinceStage,_ tide:PrinceTide,_ g:PrinceGlide) -> PrincePose {
        let e=elapsed, t=clock, a=stage.sky, b=stage.sea
        let q=ease(e/5.8)*ease((rest-e)/5.8)
        // Unrelated periods keep attention, gusts and weight shifts
        // independent across a 12 to 20 minute watch.
        let slow=sin(t*0.193)+0.44*sin(t*0.081+1.94)
        let breath=sin(1.22*t+0.31*sin(t*0.29))
        let glance=sin(t*0.113+1.13)+0.29*sin(t*0.42)
        let season=2*Double.pi*(rest.truncatingRemainder(dividingBy:23)/23)
        func event(_ cycle:Double,_ offset:Double,_ rise:Double,_ span:Double,_ fall:Double)->Double {
            let u=(t+offset+cycle).truncatingRemainder(dividingBy:cycle)
            return ease(u/rise)*(1-ease((u-rise-span)/fall))
        }
        let look=event(67.1+1.8*season,8.2,3.6,20,3.7)
        let think=event(108.6+2.4*season,43.6,3.1,36,2.8)
        let awake=event(39.8+0.72*season,1.9,2.3,4.3,3.3)
        var local=Self.marks[from]
        // A rare stand on the ledge. He lowers his hand before putting
        // weight on the soles, and lets his knees soften on the return.
        let stand=q*event(164.4+season*2.3,92.6,3.9,9.6,4.3)
        if from==3 {
            let lean=1.98*(1-think)*q
            let prepare=23.28-lean
            local=mix(prepare,25.18,stand)
        }
        var p=PrinceJourney.sample(local,stage,tide,motion:bodyTime,glide:g,eyeTime:clock)
        let quiet=q*(1-0.81*awake)
        p.quiet=quiet
        // Leave the oscillator running. Vary amplitude, never jump the
        // clock of a limb or change the beat arriving from the waveform.
        p.wind=mix(p.wind,0.28+0.17*slow+0.18*breath+0.27*awake,quiet)
        p.sway=mix(p.sway,0.28*breath+0.17*slow,quiet)
        let nod=0.03*breath+0.018*slow
        switch from {
        case 0:
            // Periodically take off the dome. The clasp engages before the
            // visor leaves the head, and remains fastened until it returns.
            let d=event(145+1.7*season,24.6,5.4,68.4,5.7)*q
            let bare=ease((d-0.21)/0.51)
            let bow=bare*ease((d-0.77)/0.23)*think
            p.handle=ease(d/0.19)
            p.remove=bare
            p.reflect=bow
            p.peek=bow*(1-think)*0.45
            let star=(t+18.1).truncatingRemainder(dividingBy:51+1.7*season)
            p.star=ease(star/1.34)*(1-ease((star-4.18)/1.61))*q*(1-bow)
            p.phase=2.54*min(1,star/5.79)
            let left=0.51*glance+0.38*g.drive
            p.lookX=mix(p.lookX,mix(left,-1.93+0.13*breath,bow),q)
            p.lookY=mix(p.lookY,-0.79+0.57*look+0.11*slow,q)
            p.lookY=mix(p.lookY,0.94,bow)
            p.neck=mix(p.neck,-0.11+0.071*glance+nod,q)
            p.neck=mix(p.neck,-0.46+nod,bow)
            p.roll=mix(p.roll,-0.054+0.029*breath+0.04*g.drive,q)-0.12*bow
            p.wonder=0.37*bow
        case 1:
            let jet=event(48.6+season,6.4,0.52,0.24,1.18)+0.63*event(83.4+season,27.7,0.41,0.08,0.95)
            p.jet=q*min(1,jet)
            let height=a.midY+7+0.125*a.height*sin(0.216*t+5.17*g.u)+3.7*slow
            p.hip.y=mix(p.hip.y,height-5.6*p.jet,q)
            p.roll=mix(p.roll,0.29*g.drive+0.095*slow+0.032*breath,q)
            p.lookX=mix(p.lookX,0.65*g.drive+0.35*glance,q)
            p.lookY=mix(p.lookY,-0.89+0.89*look+0.08*slow,q)
            p.neck=mix(p.neck,0.08*glance+nod,q)
        case 2,5:
            // Keep the upper end on the rail and the other in the same
            // hand, even in the shallowest scroll viewport.
            let room=from==2 ? 1:ease((stage.floorSpace-42)/58)
            let base=from==2 ? 0.11*g.drive:mix(-1.62,0.12*g.drive,room)
            let swing=0.081*sin(0.81*t)+0.043*sin(0.49*t)+0.048*awake*breath
            let angle=base+(0.51+0.49*room)*swing
            let small=min(1,(b.minY-a.maxY-2)/44)
            let length=(from==2 ? 13.9*small:mix(7,25,room))+0.76*breath
            var grip=pivot(p.pin,-angle*room,length)
            if from==5 {
                grip.x+=12*(1-room)
                grip.y+=6*(1-room)
            }
            let offset=polar(p.grip,angle)
            p.hip=princeMix(p.hip,CGPoint(x:grip.x-offset.x*p.scale,y:grip.y-offset.y*p.scale),q)
            p.roll=mix(p.roll,angle,q)
            p.lookX=mix(p.lookX,p.hand*(1.17-1.67*look)+0.23*glance,q)
            p.lookY=mix(p.lookY,-0.87+1.54*look+0.075*slow,q)
            p.neck=mix(p.neck,p.hand*(-0.13+0.14*look)+nod,q)
        case 3:
            let musing=think*(1-stand)
            p.lookX=mix(p.lookX,mix(0.66*glance+0.44*g.drive,-1.78+0.14*breath,musing),q)
            p.lookY=mix(p.lookY,mix(-0.92+0.84*look+0.09*slow,0.94,musing),q)
            p.neck=mix(p.neck,0.089*glance-0.064+nod-0.32*musing+0.05*p.beat,q)
            // Adjusting the torso while both soles are planted would
            // slide their world-space contact. Move just the neck there.
            p.roll=mix(p.roll,-0.061+0.027*breath-0.092*musing+0.044*p.beat,q*(1-p.stand))
        case 4:
            let h=roam.heading
            let crest=b.minY+b.height*0.675+tide.lift-2.8*tide.beat
            p.hip.y=mix(p.hip.y,crest+1.5*slow+0.62*breath,q)
            p.roll=mix(p.roll,1.29*h+tide.slope+0.047*breath,q)
            p.neck=mix(p.neck,-0.19*h+nod,q)
            p.lookX=mix(p.lookX,0.31*glance+0.42*h,q)
            p.lookY=mix(p.lookY,-0.68+0.57*look+0.09*breath,q)
        default:break
        }
        return p
    }
    func pose(_ stage:PrinceStage,_ tide:PrinceTide) -> PrincePose {
        let g=glide
        if atRest && timing == .panel {return stay(stage,tide,g)}
        if atRest {
            let u=elapsed/rest, breathe=lingering
            var local=Self.marks[from]
            // Relax the palm on the music ledge, then raise it to the chin
            // again. Both endpoints match every possible onward route.
            if from==3 {local-=2.03*breathe}
            var p=PrinceJourney.sample(local,stage,tide,motion:bodyTime,glide:g,eyeTime:clock)
            let watch=sin(2*Double.pi*u)
            switch from {
            case 0:
                p.star=breathe
                p.phase=2.54*u
                p.neck+=0.17*breathe*watch
                p.lookX+=0.74*breathe*watch
                p.lookY+=0.35*breathe
            case 1:
                func puff(_ offset:Double)->Double {
                    let x=(elapsed-offset)/1.31
                    return x>0 && x<1 ? pow(sin(.pi*x),2):0
                }
                p.jet=0.64*puff(rest*0.18)+0.78*puff(rest*0.66)
                p.hip.y-=4.2*p.jet
                p.wind+=0.58*p.jet
                p.lookY-=0.37*breathe
            case 2,5:
                p.lookX-=1.48*p.hand*breathe
                p.lookY+=1.04*breathe
                p.neck-=0.18*p.hand*breathe
            case 4:
                p.lookY-=0.33*breathe
            default:break
            }
            return p
        }
        if !shortcut {return PrinceJourney.sample(phase,stage,tide,motion:bodyTime,glide:g,eyeTime:clock)}
        let u=from==0 ? progress:1-progress
        let a=stage.sky
        var p=PrinceJourney.sample(0,stage,tide,motion:bodyTime,glide:g,eyeTime:clock)
        let target=PrinceJourney.sample(Self.marks[3],stage,tide,motion:bodyTime,glide:g,eyeTime:clock)
        let leave=ease(u/0.31), land=ease((u-0.76)/0.24)
        let gliding=leave*(1-land)
        p.hip.y=mix(p.hip.y,a.maxY+15,ease(u/0.61))
        p.hip.y=mix(p.hip.y,target.hip.y,ease((u-0.67)/0.33))
        p.roll=mix(mix(p.roll,0.14*p.sway+0.33*p.drift,leave),target.roll,land)
        p.scale=mix(mix(p.scale,0.76,ease((u-0.24)/0.23)),target.scale,land)
        p.neck=mix(p.neck,target.neck,u)
        p.helmet=1-ease((u-0.48)/0.32)
        p.lookX=mix(p.lookX,target.lookX,u)
        p.lookY=mix(p.lookY,target.lookY,u)
        p.kick=mix(p.kick,target.kick,u)
        p.beat=target.beat*land
        p.wind=mix(p.wind,target.wind,land)
        p.reflect=target.reflect*land
        p.space=gliding
        p.sit=1-gliding
        p.jet=pow(sin(.pi*min(1,max(0,(u-0.12)/0.18))),2)
        p.wind+=0.82*gliding
        return p
    }
}
