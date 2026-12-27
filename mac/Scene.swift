import AppKit
import QuartzCore

private let night = pigment(0x202440), milk = pigment(0xFFF9E8), lemon = pigment(0xFFE131)
private let rose = pigment(0xE97590), blue = pigment(0x8EC8EA), soft = pigment(0xF9B881)
private let orchid = pigment(0x9269AC)
private func edge(_ p:NSBezierPath, _ width:CGFloat=1.26, _ color:NSColor=night) {
    p.lineWidth=width
    color.setStroke()
    p.stroke()
}
private struct Seed {
    var value:UInt32=5101
    mutating func next()->CGFloat {
        value = value &* 1664525 &+ 1013904223
        return CGFloat(value >> 16) / 65535
    }
}

// Fixed pigment pools for the night sky. Generated once at launch, independent
// of the backing scale, with a second fine-grain pass at display resolution.
private let sky:NSImage = {
    let w=1536,h=296
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,
        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
        colorSpaceName:.deviceRGB,bytesPerRow:w*4,bitsPerPixel:32)!
    var r=Seed()
    let map=(0..<65536).map{ _ in Double(r.next()) }
    func sample(_ x:Double,_ y:Double)->Double {
        let a=Int(x),b=Int(y),u=x-Double(a),v=y-Double(b)
        let k=(b*251+a)%65200
        let f=u*u*(3-2*u),g=v*v*(3-2*v)
        return (map[k]*(1-f)+map[k+1]*f)*(1-g)+(map[k+251]*(1-f)+map[k+252]*f)*g
    }
    let bytes=bitmap.bitmapData!
    for j in 0..<h {
        for i in 0..<w {
            let x=Double(i),y=Double(j)+9*sin(x/63)+4*sin(x/24)
            let a=sample(x/94+4,y/61+3), b=sample(x/41+3,y/28+35)
            let d=sample(x/19+56,y/14+72),e=sample(x/7+144,y/6+8)
            let f=sample(x/20+61,y/2.8+112)
            let m=0.47*a+0.30*b+0.14*d+0.09*e
            let u=max(0,min(1,(m-0.20)*1.35))
            let water=u*u*(3-2*u)
            let light=water*123+18*(f-0.5)+Double(r.next())*15-6
            let k=(j*w+i)*4
            bytes[k]=UInt8(clamping:Int(22+light))
            bytes[k+1]=UInt8(clamping:Int(34+light+10*b))
            bytes[k+2]=UInt8(clamping:Int(77+light*0.89+14*d))
            bytes[k+3]=255
        }
    }
    let im=NSImage(size:NSSize(width:w,height:h))
    im.addRepresentation(bitmap)
    return im
}()

enum Painting {
    static func fleck(_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:NSColor) {
        onCanvas(x,y,size) {
            dot(milk.withAlphaComponent(0.24),0.4,0.06,1.3,1.06)
            trace(color,0,-1,0.15,[-0.53,-0.88],[0.18,-1.09],[0.95,-0.19],[0.68,0.86],[-0.64,0.74])
            trace(milk.withAlphaComponent(0.42),0.24,-0.18,-0.67,[0.42,-0.29])
        }
    }
    static func star(_ color:NSColor) {
        edge(trace(color,0,-17,-9,[-8,-8],[0,-17],[5,-7],[18,-6],[10,3],[11,15],
                   [0,10],[-12,15],[-11,3],[-17,-9]),1.15)
        trace(milk.withAlphaComponent(0.55),1.3,-14,-7,[-7,-6],[-2,-13])
    }
    static func nightfall(_ bounds:NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect:bounds.insetBy(dx:0.9,dy:0.9),xRadius:15,yRadius:15).addClip()
        sky.draw(in:bounds)
        pigment(0x141F47,0.66).setFill();bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    // The roads, stars and paper stay pinned above the passing mist.
    static func foreground(_ bounds:NSRect) {
        let w=bounds.width,h=bounds.height
        let centre = w-304
        let shape=NSBezierPath(roundedRect:bounds.insetBy(dx:0.9,dy:0.9),xRadius:15,yRadius:15)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let hold=NSRect(x:0,y:0,width:centre-197,height:h)
        let shade=pigment(0x0E183E,0.55)
        shade.setFill();hold.fill()
        NSGradient(starting:shade,ending:shade.withAlphaComponent(0))!.draw(in:NSRect(x:hold.maxX,y:0,width:105,height:h),angle:0)
        onCanvas(centre,0) {
            NSGraphicsContext.current!.cgContext.scaleBy(x:1,y:h/148)
            for (j,pts) in [[-66,88,-200,-5,-140,-5,-28,86],[44,86,180,-4,235,-4,79,92],
                            [-45,93,-166,152,-103,152,-16,96],[39,92,110,153,166,153,75,92],
                            [-23,90,-39,152,35,152,42,92]].enumerated() {
                let p=pts.map{CGFloat($0)}
                let road=trace(j==4 ? pigment(0xE58338):pigment(0xF0AD65,0.89),0,p[0],p[1],[p[2],p[3]],[p[4],p[5]],[p[6],p[7]])
                edge(road,1.5)
                NSGraphicsContext.saveGraphicsState()
                road.addClip()
                var rnd=Seed(value:UInt32(9035+j*5))
                for _ in 0..<31 {
                    let depth=rnd.next(),u=rnd.next()
                    let x=(p[0]+u*(p[6]-p[0]))*(1-depth)+(p[2]+u*(p[4]-p[2]))*depth
                    let y=p[1]+(p[3]-p[1])*depth
                    let vx=(p[2]-p[0])/5,vy=(p[3]-p[1])/5
                    trace(milk.withAlphaComponent(rnd.next()*0.20),rnd.next()*5+1,x,y,[x+vx,y+vy])
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            var rnd=Seed(value:1227)
            let colors=[lemon,rose,blue,milk,soft,orchid,milk]
            for i in 0..<98 {
                let x=rnd.next()*481-169, y=rnd.next()*146
                if (abs(x)<86 && y>38 && y<127) || (x>119 && x<290 && y>42 && y<104) {continue}
                fleck(x,y,rnd.next()*1.68+0.68,colors[i%7])
            }
            trace(pigment(0xFFDA8B,0.73),1.2,-26,142,[28,142])
            trace(pigment(0xFFDA8B,0.69),1.1,-35,146,[13,146])
        }
        // Keep the left text block quiet at all window sizes.
        var seed=Seed(value:281)
        for i in 0..<28 {
            let x=seed.next()*(centre-163)
            let y=i%2==0 ? 4+seed.next()*11:h-4-seed.next()*12
            fleck(x,y,0.55+seed.next()*1.08,(i%4==0 ? lemon:milk).withAlphaComponent(0.76))
        }
        paperGrain(bounds,0.37)
        NSGraphicsContext.restoreGraphicsState()
        edge(shape,1.7,night)
    }
    static func head(_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ braids:Bool,eyes:Bool=true) {
        onCanvas(x,y,size) {
            if braids {
                for u:CGFloat in [-1,1] {
                    trace(night,3.1,u*7,-2,[u*14,-6,u*14,2,u*11,7])
                    dot(rose,u*11,7,2.1)
                    trace(night,2,u*12,8,[u*13,10])
                }
            }
            edge(trace(milk,0,-8,-1,[-9,-10,8,-12,9,-2],[10,5,5,9,0,9],[-6,9,-9,6,-8,-1]),1.45)
            trace(night,0,-9,0,[-10,-13,10,-13,9,0],[4,-2],[4.1,-0.5],[-1,-3],[-2.2,-1.4],[-4,-3])
            trace(pigment(0x575377),1,-6,-4,[-3,-7],[0,-7])
            if eyes {dot(night,-3,1.4,1.05,1.35);dot(night,3.7,1.4,1.02,1.3)}
            trace(redClay,1.45,-1.6,4.8,[0,6.2,1.6,5.8,2.3,4.3])
            dot(rose.withAlphaComponent(0.62),-6.3,3.3,1.45,0.9)
            dot(rose.withAlphaComponent(0.62),6.3,3.3,1.32,0.96)
        }
    }
    static func saucer(_ color:NSColor) {
        edge(trace(color,0,-14,-1,[-26,0,-24,12,-13,12],[11,12],[23,13,25,1,17,-1]),1.6)
        trace(milk.withAlphaComponent(0.65),1.8,-15,2.3,[-8,2])
        trace(night.withAlphaComponent(0.3),1.3,5,9,[13,9,16,10,19,6])
    }

    // A 196 x 100 pt detail from the drawing. Keep the dark uneven fringe,
    // mismatched clothes, dots of blush and the asymmetric tips of the moon.
    static func boat() {
        onCanvas(98,0) {
            let crescent=trace(lemon,0,-92,24,[-40,55,31,72,91,35],
                [75,88,46,99,1,96],[-49,94,-88,65,-92,24])
            NSGraphicsContext.saveGraphicsState()
            crescent.addClip()
            NSGradient(starting:pigment(0xFFCF1C),ending:pigment(0xFFFF9F))!.draw(in:crescent,angle:80)
            var r=Seed(value:77)
            for _ in 0..<110 {
                let x=r.next()*170-100,y=r.next()*70+24
                let n=r.next()*40+10
                trace((r.next()>0.5 ? milk:gold).withAlphaComponent(r.next()*0.23),r.next()*4+0.68,x,y,[x+7,y+4,x+n-2,y+5,x+n,y+3])
            }
            trace(milk.withAlphaComponent(0.69),2.2,-72,57,[-57,82,-21,92,11,92])
            trace(pigment(0xE88529,0.68),1.5,-88,31,[-45,56,31,72,83,42])
            paperGrain(crescent.bounds,0.27)
            NSGraphicsContext.restoreGraphicsState()
            edge(crescent,1.82)
            trace(night.withAlphaComponent(0.64),0.9,-91,26,[-82,74,-40,98,6,95])
        }
    }
    static func wheel(_ phase:CGFloat=0) {
        onCanvas(12,12) {
            NSGraphicsContext.current!.cgContext.rotate(by:0.21*sin(phase))
            onCanvas(-12,-12) {
                moon()
            }
        }
        onCanvas(12,12) {
            NSGraphicsContext.current!.cgContext.rotate(by:phase)
            onCanvas(-12,-12){comet()}
        }
    }
    static func moon(){
        edge(trace(lemon,0,4,6,[1,15,12,22,21,13],[18,25,2,24,2,12],[2,9,3,7,4,6]),1.15)
    }
    static func comet() {
        onCanvas(17,5.9,0.26) {star(pigment(0xEB6545))}
        dot(sea,9,4.1,1.15)
        dot(sea,6,7.6,0.8)
        dot(orchid,21.2,11.1,1.04)
    }
    static func stillStar(_ solid:Bool,_ color:NSColor) {
        let p=trace(solid ? color:sheet,0,10,1.5,[12.9,7],[18.7,7.6],[14.5,12],[15.7,17.8],[10,15.1],[4.4,18],[5.5,11.9],[1.5,7.8],[7.5,7])
        edge(p,1.6,solid ? ink:color)
    }
}


// A part's origin is its joint in its parent's local coordinate system.
// Only position, rotation and scale go to the compositor. Outlines are painted
// into small backing stores once and the same poses drive the sample renderer.
struct Pose {
    var x:CGFloat=0, y:CGFloat=0, angle:CGFloat=0, sx:CGFloat=1, sy:CGFloat=1
    func matrix(_ x0:CGFloat,_ y0:CGFloat) -> CATransform3D {
        var t=CATransform3DMakeTranslation(x0+x, y0+y, 0)
        t=CATransform3DRotate(t, angle,0,0,1)
        t=CATransform3DScale(t,sx,sy,1)
        return CATransform3DTranslate(t,-x0,-y0,0)
    }
}
private func wave(_ t:CGFloat,_ n:CGFloat=1)->CGFloat {sin(2 * .pi * n * t)}
private func cue(_ t:CGFloat,_ from:CGFloat,_ to:CGFloat)->CGFloat {
    if t<=from || t>=to {return 0}
    let s=sin(.pi*(t-from)/(to-from))
    return s*s
}


// Cursor coordinates are local to the banner. Each actor has its own origin.
// Shoulders, head and pupils ease in succession. The corresponding layers
// never own a loop, so targeting them cannot cancel a wave or a blink.
enum Attention {
    case shoulders,face,eyes
    var lag:Double {
        switch self {case .shoulders:return 0.23;case .face:return 0.155;case .eyes:return 0.084}
    }
    func pose(_ target:CGPoint?,_ origin:CGPoint,_ size:CGFloat) -> Pose {
        guard let p=target else{return Pose()}
        let x=p.x-origin.x,y=p.y-origin.y
        let u=x/sqrt(x*x+0.15*y*y+780)
        let v=y/sqrt(y*y+0.012*x*x+550)
        switch self {
        case .shoulders:return Pose(x:0.35*u*size,y:0.55*v*size,angle:0.07*u)
        case .face:return Pose(x:1.75*u*size,y:1.46*v*size,angle:0.225*u,sx:1-0.06*abs(u),sy:1-0.04*abs(v))
        case .eyes:return Pose(x:1.8*u*size,y:1.21*v*size)
        }
    }
}
struct Look {
    let joint:Attention
    let origin:CGPoint
    let size:CGFloat
}

final class Part {
    let x,y,rw,rh:CGFloat
    let draw:()->Void
    let move:((CGFloat)->Pose)?

    init(_ x:CGFloat,_ y:CGFloat,_ rw:CGFloat,_ rh:CGFloat,_ move:((CGFloat)->Pose)?=nil,
         _ draw:@escaping ()->Void={}) {
        self.x=x;self.y=y;self.rw=rw;self.rh=rh;self.draw=draw;self.move=move
    }
    @discardableResult func add(_ part:Part)->Part {children.append(part);return part}
    var look:Look?
    var greet:Int?
    var pace:Double=1
    var children=[Part]()
    @discardableResult func watch(_ joint:Attention,_ pivot:CGPoint,_ size:CGFloat)->Part {
        look=Look(joint:joint,origin:pivot,size:size)
        return self
    }
    @discardableResult func tempo(_ scale:Double)->Part {pace=scale;return self}
    func sample(_ t:CGFloat,aim:CGPoint?=nil,independent:Bool=false) {
        onCanvas(x,y) {
            let phase=independent ? (t/CGFloat(pace)).truncatingRemainder(dividingBy:1):t
            let m=look.map{$0.joint.pose(aim,$0.origin,$0.size)} ?? (move?(phase) ?? Pose())
            let c=NSGraphicsContext.current!.cgContext
            c.translateBy(x:m.x,y:m.y);c.rotate(by:m.angle);c.scaleBy(x:m.sx,y:m.sy)
            draw()
            for child in children {child.sample(t,aim:aim,independent:independent)}
        }
    }
}

enum Voyage {
    static let idle=6.45
    static let duration=5.4
    static func cast(_ height:CGFloat) -> Part {
        let sky=Part(0,height/2,190,height/2)
        // Shuttles drift along the painted roads on different beats.
        for i in 0...1 {
            let side:CGFloat = i==0 ? -1:1
            let hx=side*(i==0 ? 121:146),hy = -height*0.32
            let seat=CGPoint(x:hx,y:hy)
            let shuttle=sky.add(Part(hx,hy,24,20,{t in
                let a=cue(t,i==0 ? 0:0.26,i==0 ? 0.64:0.98)
                return Pose(x:-side*22*a,y:13*a+2.7*wave(t,2),angle:0.18*wave(t,2)*a)
            })).tempo(i==0 ? 1.2:1.38)
            let tilt=shuttle.add(Part(0,0,24,20,{_ in Pose(angle:-side*0.51)}))
            tilt.add(Part(0,0,12,12,nil) {
                edge(trace(milk,0,-9,0,[-10,-14,9,-14,9,1]),1.3)
            })
            let pilot=tilt.add(Part(0,-4,8,8,nil) {
                Painting.head(0,0,0.50,false,eyes:false)
            }.watch(.face,seat,0.50))
            pilot.add(Part(0,0.65,5,3,nil) {
                dot(ink,-1.5,0,0.71);dot(ink,1.6,0,0.71)
            }.watch(.eyes,seat,0.48))
            tilt.add(Part(0,0,20,13,nil) {
                onCanvas(0,0,0.73) {Painting.saucer(i==0 ? pigment(0xD89CB7):lemon)}
            })
            sky.add(Part(side*109,height*0.28,21,21,{t in
                let a=cue(t,i==0 ? 0.32:0.05,i==0 ? 0.89:0.62)
                return Pose(x:side*19*a,y:10*a,angle:side*(-0.48*a+0.18*wave(t,2)))
            }) {
                onCanvas(0,0,0.84) {
                    NSGraphicsContext.current!.cgContext.rotate(by:side*0.45)
                    Painting.star(i==0 ? milk:blue)
                    edge(trace(i==0 ? blue:milk,0,-9,4,[0,-9],[9,4]),1.1)
                    dot(ink,0,0,2.9);dot(soft,0,1.1,2.1,1.7)
                }
            })
        }
        let perch=sky.add(Part(17,-height*0.36,29,21,{t in
            Pose(x:11*wave(t),y:2.6*wave(t,2),angle:0.14*wave(t))
        }) {
            onCanvas(0,1,0.71) {Painting.star(pigment(0x794A9E))}
            edge(trace(milk,0,-3,-6,[-2,-1],[6,1],[6,4],[-5,3],[-6,-6]),1.1)
        })
        let lookout=perch.add(Part(-4,-3,17,16,{t in
            Pose(angle:-0.59*cue(t,0.08,0.41)-0.38*cue(t,0.55,0.92))
        }) {
            edge(trace(rose,0,-2,2,[-1,-3],[-6,-7],[-5,-10],[2,-12,5,-6,5,0]),1.1)
            trace(ink,2.4,-3,-4,[-8,4]);trace(milk,1,-3,-4,[-8,4])
        })
        let seat=CGPoint(x:5,y:-height*0.36-9)
        let head=lookout.add(Part(-8,-6,9,9,nil) {
            Painting.head(0,0,0.58,false,eyes:false)
        }.watch(.face,seat,0.58))
        head.add(Part(0,0.8,5,3,nil) {
            dot(ink,-1.7,0,0.82);dot(ink,1.9,0,0.82)
        }.watch(.eyes,seat,0.58))
        // Twinkles are sparse and separated in time. Seven pinpoints share a
        // bounded region and all return to their exact resting shapes.
        for (i,p) in [(-161,-7),(-98,-23),(-70,-52),(-45,-42),(62,-43),(96,-26),(87,51)].enumerated() {
            let start=CGFloat((i*3)%7)*0.097
            sky.add(Part(CGFloat(p.0),CGFloat(p.1)*height/148,6,6,{t in
                let a=cue(t,start,start+0.32)
                return Pose(angle:0.41*a,sx:1+1.36*a,sy:1+1.36*a)
            }) {spark(i%2==0 ? lemon:milk,0,0,1.98)})
        }
        let boat=sky.add(Part(0,4,106,58,{ t in
            Pose(x:2.6*wave(t),y:-3.6*wave(t,2),angle:0.032*wave(t)+0.015*wave(t,3))
        }))
        // Each torso pivots at the waist. Heads, eyes and elbows inherit its
        // motion, so a greeting never pulls an arm off the shirt.
        let kids:[(CGFloat,CGFloat,CGFloat,NSColor,Bool)] = [
            (-73,-36,0.83,milk,false),(-45,-28,0.96,blue,true),
            (-1,-27,1.20,rose,true),(35,-26,0.94,pigment(0xFFEB94),false),(67,-29,0.84,blue,false)]
        for (i,k) in kids.enumerated() {
            let (x,y,s,shirt,braids)=k
            let start:CGFloat = [0.44,0.22,0.01,0.38,0.54][i]
            let side:CGFloat = i<2 ? 1:-1
            let blink:CGFloat = [0.71,0.47,0.145,0.81,0.31][i]
            let origin=CGPoint(x:x,y:y+4)
            let lean=boat.add(Part(x,y+24*s,35,47).watch(.shoulders,origin,s))
            let child=lean.add(Part(0,0,32,42,{t in
                let lift=cue(t,start,start+0.32)
                let inhale = wave(t,CGFloat(2+i%2))
                return Pose(y:-lift*(i==2 ? 3.7:2.6)-inhale*0.54,
                            angle:side*(0.12*lift+0.044*inhale))
            })).tempo(1+Double(i)*0.109)
            child.greet=i
            let leader=i==2
            for sign:CGFloat in [-1,1] {
                let up = leader || i==1 || (i==4 && sign>0)
                let active = (i==1 && sign<0) || (leader && sign>0) || (i==4 && sign>0)
                let limb=child.add(Part(sign*6.4*s,-12*s,14,15,{t in
                    let turn=cue(t,start,start+0.39)
                    let roll = active ? 0.14*turn:((up ? -0.14:0.24)*turn)
                    return Pose(angle:sign*(roll+0.048*wave(t,2)))
                }) {
                    onCanvas(0,0,s) {
                        let end:CGFloat=up ? -5:7.5
                        trace(ink,5.6,0,0,[sign*6,end])
                        trace(milk,2.9,0,0,[sign*6,end])
                    }
                })
                if up {
                    limb.add(Part(sign*6*s,-5*s,16,17,{t in
                        let turn=cue(t,start,start+0.40)
                        let r=active ? (0.69*wave(t-start,8)-0.09)*turn:0.21*turn
                        return Pose(angle:sign*r)
                    }) {
                        onCanvas(0,0,s) {
                            NSGraphicsContext.current!.cgContext.scaleBy(x:sign,y:1)
                            trace(ink,5.6,0,0,[3,-6])
                            trace(milk,2.9,0,0,[3,-6])
                            edge(trace(milk,0,1.2,-5,[0,-9],[1.1,-9.4],[2.2,-8.3],[3,-11.2],
                                       [4.3,-10.9],[4.5,-8.7],[6.6,-9.7],[7,-8.2],[5.3,-5.2],[4,-4]),1)
                            trace(milk,1.9,2,-3.1,[3,-6])
                        }
                    })
                }
            }
            child.add(Part(0,0,19,24,nil) {
                onCanvas(0,0,s) {
                    edge(trace(shirt,0,-6,-16,[-9,-13],[-10,17],[10,17],[7,-13],[4,-16]),1.5)
                    trace(milk.withAlphaComponent(0.44),2.9,-3,-10,[-5,3])
                    if i==3 {
                        edge(trace(milk,0,-8,-10,[7,-11],[7,-5],[-8,-4]),1)
                        for u:CGFloat in [-4,0,4] {trace(night,1,u,-10,[u,-5])}
                    }
                }
            })
            let gaze=child.add(Part(0,-16*s,24,28).watch(.face,origin,s))
            let face=gaze.add(Part(0,0,23,26,{t in
                let interest=cue(t,max(0,start-0.11),start+0.27)
                let look=cue(t,0.62,0.97)
                return Pose(angle:side*(0.15*interest-0.10*look)+0.035*wave(t,2))
            }) {Painting.head(0,-7.5*s,s,braids,eyes:false)}).tempo(0.93+Double(i)*0.078)
            face.add(Part(0,-6*s,9,5).watch(.eyes,origin,s))
                .add(Part(0,0,8,4,{t in
                    let shut=cue(t,blink-0.016,blink+0.016)
                    let second=leader ? cue(t,0.61,0.645):0
                    return Pose(x:side*0.37*cue(t,start,start+0.31),sy:1-0.90*(shut+second))
                }) {
                    for u:CGFloat in [-3.15,3.5] {
                        dot(night,u*s,0,s*1.27,s*1.55)
                        dot(.white,(u+0.34)*s,-0.5*s,0.4*s)
                    }
                }).tempo(0.82+Double(i)*0.085)
        }
        boat.add(Part(0,0,96,54,nil) {onCanvas(-98,-50){Painting.boat()}})
        return sky
    }
}

private final class Player:NSView {
    let part:Part
    var players=[Player]()
    override var isFlipped:Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    init(_ part:Part) {
        self.part=part
        super.init(frame:NSRect(x:0,y:0,width:2*part.rw,height:2*part.rh))
        wantsLayer=true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for child in part.children {
            let sub=Player(child)
            sub.setFrameOrigin(NSPoint(x:part.rw+child.x-child.rw,y:part.rh+child.y-child.rh))
            addSubview(sub)
            players.append(sub)
        }
    }
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ rect:NSRect) {onCanvas(part.rw,part.rh){part.draw()}}
    func play(_ start:CFTimeInterval,_ period:Double,_ loop:Bool) {
        if let f=part.move,let l=layer {
            let ax=part.rw-l.bounds.width*l.anchorPoint.x,ay=part.rh-l.bounds.height*l.anchorPoint.y
            let anim=CAKeyframeAnimation(keyPath:"transform")
            // The animator interpolates between these poses at display refresh.
            // Blinks and waves receive more keys than the slow rocking motions.
            let n=part.rh<=5 ? 162:72
            anim.values=(0...n).map {NSValue(caTransform3D:f(CGFloat($0)/CGFloat(n)).matrix(ax,ay))}
            anim.calculationMode = .linear
            anim.beginTime=l.convertTime(start,from:nil)
            anim.duration=period * part.pace
            anim.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:60,preferred:60)
            anim.repeatCount=loop ? .infinity:1
            l.add(anim,forKey:"voyage")
        }
        for v in players {v.play(start,period,loop)}
    }
    func rest(_ ease:Bool) {
        layer?.removeAnimation(forKey:"look")
        layer?.removeAnimation(forKey:"answer")
        last=Pose()
        if let l=layer, l.animation(forKey:"voyage") != nil {
            if ease,let t=l.presentation()?.transform {
                let a=CABasicAnimation(keyPath:"transform")
                a.fromValue=NSValue(caTransform3D:t)
                a.toValue=NSValue(caTransform3D:l.transform)
                a.duration=0.26
                a.timingFunction=CAMediaTimingFunction(name:.easeOut)
                l.add(a,forKey:"landing")
            }
            l.removeAnimation(forKey:"voyage")
        }
        if !ease {layer?.removeAnimation(forKey:"landing")}
        for v in players {v.rest(ease)}
    }

    // Mouse events update only the small, independent joints. The model
    // geometry belongs to NSView. Hold the visual pose in an explicit animation.
    func aim(_ point:CGPoint?) {
        guard let look=part.look,let l=layer else{return}
        let p=look.joint.pose(point,look.origin,look.size)
        if abs(p.x-last.x)<0.014 && abs(p.y-last.y)<0.014 && abs(p.angle-last.angle)<0.003 && point != nil {return}
        last=p
        let to=p.matrix(part.rw-l.bounds.width*l.anchorPoint.x,part.rh-l.bounds.height*l.anchorPoint.y)
        let a=CABasicAnimation(keyPath:"transform")
        a.fromValue=NSValue(caTransform3D:l.presentation()?.transform ?? l.transform)
        a.toValue=NSValue(caTransform3D:to)
        a.duration=point == nil ? 0.36:look.joint.lag
        a.timingFunction=CAMediaTimingFunction(name:.easeOut)
        a.isRemovedOnCompletion=point == nil
        a.fillMode = .forwards
        l.add(a,forKey:"look")
    }
    var last=Pose()
    func hello(_ now:CFTimeInterval) {
        guard let i=part.greet,let l=layer,l.animation(forKey:"answer")==nil else{return}
        let a=CAKeyframeAnimation(keyPath:"transform.translation.y")
        a.isAdditive=true
        a.values=[0.0,0.9,i==2 ? -5.1:-3.5,0.0,-1.05,0.0]
        a.keyTimes=[0,0.12,0.37,0.65,0.84,1]
        a.beginTime=l.convertTime(now+Double(abs(2-i))*0.092,from:nil)
        a.duration=0.74
        a.calculationMode = .cubic
        l.add(a,forKey:"answer")
    }
    func visit(_ body:(Player)->Void) {
        body(self)
        for child in players {child.visit(body)}
    }

    var playing:Bool {layer?.animation(forKey:"voyage") != nil || players.contains{$0.playing}}
}

private final class SkyInk:NSView {
    override var isFlipped:Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ rect:NSRect){Painting.foreground(bounds)}
}

final class Landscape:NSView {
    let mist=MistWindow(frame:.zero)
    private let overlay=SkyInk(frame:.zero)
    private var player:Player?
    private var followers=[Player]()
    private var actors=[Player]()
    private var area:NSTrackingArea?
    private var pending=false
    private var desired:NSPoint?
    private(set) var clockOrigin:CFTimeInterval=0
    private(set) var running=false
    private var reviewing=false
    private var lastHello:CFTimeInterval=0
    var onPlay:(()->Void)?
    var mode:GateMode = .waiting
    private var picture:NSRect {NSRect(x:bounds.width-415,y:1,width:220,height:bounds.height-2)}
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        overlay.wantsLayer=true
        addSubview(mist)
        addSubview(overlay)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(picture,cursor:.pointingHand)
    }
    override func mouseDown(with event:NSEvent) {
        if picture.contains(convert(event.locationInWindow,from:nil)){onPlay?()}
        else {super.mouseDown(with:event)}
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents=true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a=area {removeTrackingArea(a)}
        let a=NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited,.mouseMoved,.enabledDuringMouseDrag],owner:self,userInfo:nil)
        addTrackingArea(a);area=a
    }
    override func mouseEntered(with event:NSEvent){track(event)}
    override func mouseMoved(with event:NSEvent){track(event)}
    override func mouseExited(with event:NSEvent){aim(nil)}
    private func track(_ event:NSEvent) {
        guard running else{return}
        aim(convert(event.locationInWindow,from:nil))
    }
    // Coalesce high-rate pointing devices, with no frame callback at rest.
    // Motion remains in Core Animation even when AppKit is busy handling input.
    func aim(_ point:NSPoint?) {
        guard running else{return}
        desired=point.flatMap {bounds.contains($0) ? $0:nil}
        guard !pending else{return}
        pending=true
        DispatchQueue.main.asyncAfter(deadline:.now()+1.0/60.0,qos:.userInteractive) { [weak self] in
            guard let self=self else{return}
            self.pending=false
            if self.running {self.applyAttention()}
        }
    }
    func applyAttention() {
        let target=desired.map {CGPoint(x:$0.x-(bounds.width-304),y:$0.y-bounds.midY)}
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for v in followers {v.aim(target)}
        CATransaction.commit()
    }
    private func initialGaze() {
        if let window=window {
            let p=convert(window.mouseLocationOutsideOfEventStream,from:nil)
            if bounds.contains(p) {aim(p)}
            else if desired != nil {aim(nil)}
        }
    }
    override func layout() {
        super.layout()
        guard bounds.height>2 else{return}
        mist.frame=bounds.insetBy(dx:1,dy:1)
        overlay.frame=bounds
        if player?.bounds.height != bounds.height {
            player?.removeFromSuperview()
            let p=Player(Voyage.cast(bounds.height))
            player=p
            followers.removeAll();actors.removeAll()
            p.visit{v in
                if v.part.look != nil {followers.append(v)}
                if v.part.greet != nil {actors.append(v)}
            }
            addSubview(p,positioned:.above,relativeTo:overlay)
            if running {p.play(clockOrigin,Voyage.idle,true)}
        }
        let x=bounds.width-494
        if player?.frame.minX != x {
            player?.setFrameOrigin(NSPoint(x:x,y:0))
            if running {initialGaze()}
        }
    }
    override func draw(_ rect:NSRect){Painting.nightfall(bounds)}
    func animate(entry:Bool,review:Bool) {
        mist.flow(at:CACurrentMediaTime())
        if !running {
            running=true
            if clockOrigin==0 {clockOrigin=CACurrentMediaTime()}
            player?.play(clockOrigin,Voyage.idle,true)
            initialGaze()
        }
        if entry || (review && !reviewing) {greet()}
        reviewing=review
    }
    func greet() {
        let now=CACurrentMediaTime()
        guard running,now-lastHello>1.08 else{return}
        lastHello=now
        for a in actors {a.hello(now)}
    }
    func settle(continuing:Bool=false) {
        mist.pause(at:CACurrentMediaTime(),continuing:continuing)
        if running {player?.rest(false)}
        desired=nil
        running=false;reviewing=false
    }
    var moving:Bool {player?.playing ?? false}
    #if PANEL_TESTS
    var targets:[Pose] {followers.map{$0.last}}
    #endif
}
final class OrbitIndicator:NSView {
    override var isFlipped:Bool {true}
    private let disc:Player = {
        let root=Part(0,0,12,12)
        root.add(Part(0,0,12,12,{t in Pose(angle:0.21*wave(t))}) {
            onCanvas(-12,-12){Painting.moon()}
        })
        root.add(Part(0,0,12,12,{t in Pose(angle:t * 2 * .pi)}) {
            onCanvas(-12,-12){Painting.comet()}
        })
        return Player(root)
    }()
    private var checking=false
    private var tone=gray
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        addSubview(disc);disc.isHidden=true
        translatesAutoresizingMaskIntoConstraints=false
        widthAnchor.constraint(equalToConstant:24).isActive=true
        heightAnchor.constraint(equalToConstant:24).isActive=true
    }
    required init?(coder:NSCoder) {fatalError()}
    override func draw(_ rect:NSRect){
        if !checking {
            onCanvas(3,3,0.9) {Painting.stillStar(true,tone)}
        }
    }
    var turning:Bool {disc.playing}
    func show(check:Bool,color:NSColor,animate:Bool) {
        if check != checking || tone != color {
            checking=check;tone=color;needsDisplay=true;disc.isHidden = !check
        }
        if !animate || !check {
            if turning {disc.rest(false)}
        } else if !turning {
            disc.play(CACurrentMediaTime(),1.35,true)
        }
    }
}
