import AppKit

// A companion to the children in Scene.swift. All of the drawing is local
// vector ink. No image sequence, detached sticker limbs or cross-faded actors.
enum PrinceInk {
    private static let pencil=pigment(0x242343), cream=pigment(0xFFF9E7)
    private static let saffron=pigment(0xFFDC48), light=pigment(0xFFF6AB), gold=pigment(0xEA913A)
    private static let lilac=pigment(0x6864A2), mist=pigment(0xB3DEFA), ice=pigment(0xDEF8F6)
    private static let lagoon=pigment(0x55C4C3), blue=pigment(0x417CB0), aqua=pigment(0x72E1DB)
    private static var c:CGContext { NSGraphicsContext.current!.cgContext }

    private static func stroke(_ path:NSBezierPath,_ width:Double=1.5,_ color:NSColor=pencil) {
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        color.setStroke()
        path.lineWidth=width
        path.stroke()
    }
    private static func fade(_ alpha:Double, _ body:()->Void) {
        guard alpha>0.001 else{return}
        if alpha>=0.999 { body();return }
        c.saveGState()
        c.setAlpha(alpha)
        c.beginTransparencyLayer(auxiliaryInfo:nil)
        body()
        c.endTransparencyLayer()
        c.restoreGState()
    }
    private static func line(_ from:CGPoint,_ to:CGPoint,_ width:Double,_ color:NSColor) {
        trace(color,width,from.x,from.y,[to.x,to.y])
    }
    // The portrait is drawn directly from the model. Hard planes, torn
    // edges and seams belong to the part, so the texture travels with it.
    private static let umber=pigment(0x533122), toast=pigment(0x95532A)
    private static let border=pigment(0x283827), lacquer=pigment(0x382724)
    private static let fern=pigment(0x639739), moss=pigment(0x3D742F)
    private static let fir=pigment(0x1C4D32), spruce=pigment(0x153F32)
    private static let leaf=pigment(0xB4CC50), lime=pigment(0xD1DC7B)
    private static let honey=pigment(0xF2A927), wheat=pigment(0xFFD557)
    private static let lemon=pigment(0xFFF5AA), bronze=pigment(0xAB611B)
    private static let sand=pigment(0xF1BB80), peach=pigment(0xFFD7A3)
    private static let skin=pigment(0xF1C091), skinEdge=pigment(0x9F593E)
    private static let shadow=pigment(0x4A3227,0.51)
    private static let outer=pigment(0x453328,0.93)
    private static let fold=pigment(0x183A26,0.52)
    private static let rim=pigment(0xFFF3B2,0.86)
    private static let underIce=pigment(0x436789)
    private static let veil=pigment(0x535172,0.35)

    private static func shade(_ path:NSBezierPath,_ a:Double,_ b:Double,_ x:Double,_ y:Double,
                              _ colors:[NSColor]) {
        c.saveGState()
        path.addClip()
        NSGradient(colors:colors)!.draw(from:CGPoint(x:a,y:b),to:CGPoint(x:x,y:y),
            options:[.drawsBeforeStartingLocation,.drawsAfterEndingLocation])
        c.restoreGState()
    }
    private static func soften(_ f:Double) -> Double {
        let t=min(1,max(0,f))
        return t*t*(3-2*t)
    }
    private static func segment(_ a:CGPoint,_ b:CGPoint,side:Double=1,_ draw:()->Void) {
        onCanvas(a.x,a.y) {
            c.rotate(by:atan2(a.x-b.x,b.y-a.y))
            c.scaleBy(x:side,y:1)
            draw()
        }
    }
    // A folded strip, with both edges, the lengthwise crease and the
    // unravelling end sharing every one of the scarf's eighteen links.
    private static func scarf(_ p:PrincePose) {
        let points=PrinceScarf(p).points
        let n=points.count-1, t=p.t
        var normals=[CGPoint](), kinks=[Double]()
        normals.reserveCapacity(n+1);kinks.reserveCapacity(n+1)
        for i in 0...n {
            let a=points[max(0,i-1)], b=points[min(n,i+1)]
            let u=Double(i)/Double(n)
            let twist=sin(4.45*t-6.71*u+0.49*sin(t*1.6))
            let turn=cos(3.68*t-9.4*u)
            let pinch=0.66*soften((u-0.69)/0.31)
            let loose=(2.10+0.60*sin(.pi*u)+0.37*u*twist)*(1-0.19*turn*turn)
            let w=(1-pinch)*loose
            let d=w/max(0.01,hypot(b.x-a.x,b.y-a.y))
            normals.append(CGPoint(x:(a.y-b.y)*d,y:(b.x-a.x)*d))
            kinks.append(twist*0.56+turn*0.18)
        }
        func edge(_ i:Int,_ w:Double) -> CGPoint {
            let q=points[i], r=normals[i]
            let weight=w+kinks[i]*(1-abs(w))
            return CGPoint(x:q.x+weight*r.x,y:q.y+weight*r.y)
        }
        func curve(_ path:CGMutablePath,_ a:Int,_ b:Int,_ w:Double) {
            let step=a<b ? 1:-1
            for i in stride(from:a+step,to:b,by:step) {
                let q=edge(i,w)
                path.addQuadCurve(to:princeMix(q,edge(i+step,w),0.5),control:q)
            }
            path.addLine(to:edge(b,w))
        }
        func strip(_ start:Int,_ end:Int,_ l:Double,_ r:Double) -> CGPath {
            let path=CGMutablePath()
            path.move(to:edge(start,l))
            curve(path,start,end,l)
            path.addLine(to:edge(end,r))
            curve(path,end,start,r)
            path.closeSubpath()
            return path
        }
        let canvas=c
        func fill(_ path:CGPath,_ color:NSColor) {
            canvas.setFillColor(color.cgColor)
            canvas.addPath(path);canvas.fillPath()
        }
        let h=points[n], back=points[n-1]
        onCanvas(h.x,h.y) {
            c.rotate(by:atan2(h.y-back.y,h.x-back.x))
            let tip=1.36*sin(4.45*t-6.87)
            for i in 0..<4 {
                let y=Double(i)-1.5
                let curl=tip+0.44*y+0.39*sin(5.37*t+1.68*y)
                let length=2.84+1.44*sin(3.1*y+0.43)
                let fiber=trace(bronze,0.53,-0.58,y*0.34,
                      [0.8,y*0.36,1.22,0.77*curl,length,curl])
                stroke(fiber,0.32,i%2==0 ? light:wheat)
            }
        }
        let silk=strip(0,n,-1,1)
        canvas.saveGState()
        canvas.setLineJoin(.round)
        canvas.setLineCap(.round)
        fill(silk,honey)
        canvas.addPath(silk)
        canvas.clip()
        fill(strip(0,n,0.07,1),pigment(0xF5AE22))
        fill(strip(0,n,-1,0.12),wheat)
        fill(strip(0,n,0.56,1),pigment(0xD5831F))
        fill(strip(0,n,0.84,1),bronze)
        fill(strip(0,n,-1,-0.72),lemon)
        fill(strip(0,n,-0.08,0.18),pigment(0xED901C,0.72))
        fill(strip(0,4,-1,1),pigment(0xAE5619,0.26))
        fill(strip(n-2,n,-1,1),pigment(0xFFE494,0.33))
        for i in 1..<n {
            let a=Double(i)
            let e=0.32*sin(5.2*a+0.37)
            line(edge(i-1,e-0.43),edge(i,e-0.37),0.16,lemon.withAlphaComponent(0.43))
            if i%3==1 {line(edge(i-1,0.62),edge(i,0.72),0.13,bronze)}
        }
        canvas.restoreGState()
        canvas.saveGState()
        canvas.setStrokeColor(pigment(0x8C491A,0.92).cgColor)
        canvas.setLineWidth(0.47);canvas.setLineJoin(.round)
        canvas.addPath(silk);canvas.strokePath()
        canvas.restoreGState()
    }

    private static func engine(_ p:PrincePose) {
        fade(p.space) {
            onCanvas(-6.3*p.drift,-7.8) {
                let angle=0.22*p.drift
                c.rotate(by:angle+p.orbit*(1.29*p.drift-p.roll-angle))
                rounded(CGRect(x:-3.3,y:-5.55,width:7.5,height:12.2),2.15,blue,pencil,1.37)
                rounded(CGRect(x:-2.2,y:-4.52,width:3.55,height:6.1),1.28,ice)
                dot(saffron,-1.1,3.38,0.96)
                fade(p.jet) {
                    let f=p.jet*(18.1+2.0*sin(p.t*Double.pi*20))
                    let flutter=p.jet*1.18*sin(p.t*Double.pi*12)
                    let length=9+f
                    trace(aqua.withAlphaComponent(0.28),0,-4,6,[-6.4,13,1+flutter,length+1,flutter,length+7],
                          [1.4,length-2.2,6.7,12.6,3.75,6])
                    trace(aqua,0,-2.6,6.2,[-4.8,11.3,0.9,length-4,flutter,length+1],
                          [0.8,length-3,4.9,12,2.05,6.2])
                    trace(light,0,-1.69,6.4,[-2.4,11,0.4,12.3,flutter,length*0.83],
                          [1.4,13,2.5,9,1.4,6.4])
                    dot(cream,0,9.7,1.04,3.09)
                    for i in 0..<7 {
                        let k=Double(i)
                        let u=(p.t*2.18+k/7).truncatingRemainder(dividingBy:1)
                        let x=(3.2+6*u)*sin(k*4.03+u*1.82)
                        let color=(i%2==0 ? light:aqua).withAlphaComponent(sin(.pi*u))
                        let y=8.2+u*(16.2+f)
                        trace(color,1.29-0.67*u,x,y,[x+0.2,y+0.8+3.4*(1-u)])
                    }
                }
                stroke(trace(lilac,0,-1.9,4.8,[1.64,4.8],[2.92,7.75],[-3.11,7.75]),1.09)
                trace(ice,0.98,-2.2,7.06,[1.92,7.06])
            }
        }
    }

    // Supersampled ink plates cache the rigid detail. Each attachment
    // still comes from the live shoulder, wrist, ankle or neck; cloth,
    // expression, foam, rope and exhaust are redrawn at every display time.
    // Small fibres stay attached to the cut-out. Bake only once per
    // rigid part: no random screen-space noise to crawl over the face.
    private static let grain:CGImage = plate(CGRect(x:0,y:0,width:48,height:48),scale:3) {
        paperGrain(CGRect(x:0,y:0,width:48,height:48),0.29)
    }
    private struct Detail {
        let bounds:CGRect
        let pixels, small:CGImage
        init(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ paint:()->Void) {
            bounds=CGRect(x:x,y:y,width:w,height:h)
            let region=bounds
            let original=plate(region,scale:9) {
                paint()
                PrinceInk.c.saveGState()
                PrinceInk.c.setBlendMode(.sourceAtop)
                PrinceInk.c.draw(PrinceInk.grain,in:CGRect(x:x,y:y,width:48,height:48))
                PrinceInk.c.restoreGState()
            }
            pixels=original
            // Reduce once with a high quality filter. At menu-bar scale
            // there is no need to resample the entire portrait master
            // thirty times per frame. Retain the master for close-ups.
            let cols=Int(w*3),rows=Int(h*3)
            let half=CGContext(data:nil,width:cols,height:rows,bitsPerComponent:8,bytesPerRow:4*cols,
                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            half.interpolationQuality = .high
            half.draw(original,in:CGRect(x:0,y:0,width:cols,height:rows))
            small=half.makeImage()!
        }
        func draw(_ alpha:Double=1) {
            let ctx=PrinceInk.c
            ctx.saveGState()
            if alpha<1 {ctx.setAlpha(alpha)}
            ctx.translateBy(x:bounds.minX,y:bounds.maxY)
            ctx.scaleBy(x:1,y:-1)
            let matrix=ctx.ctm
            let minified=max(hypot(matrix.a,matrix.b),hypot(matrix.c,matrix.d))<3.08
            ctx.interpolationQuality = minified ? .medium:.high
            ctx.draw(minified ? small:pixels,in:CGRect(origin:.zero,size:bounds.size))
            ctx.restoreGState()
        }
    }
    // Limbs use the solved pair of bones, with overlapping cuffs on the
    // same elbow / knee. Continuous shapes cover both sides of every joint.
    private static func trouser(_ sealed:Bool) {
        let part=trace(moss,0,-2.87,-0.58,[-1.66,-2.87,1.48,-2.75,2.71,-1.04],
            [3.41,1.02,2.53,4.37,3.26,6.36],[3.14,7.11],[3.51,8.12],
            [3.6,10.5,2.52,12.23,1.36,13.31],[0.23,14.31,-2.14,13.85,-2.51,12.75],
            [-3.21,11.13,-2.47,8.86,-2.87,7.11],[-2.74,5.07],[-3.23,2.6,-3.5,1.33,-2.87,-0.58])
        let colors=sealed ? [underIce,mist,cream,ice,blue] : [spruce,moss,fern,leaf,fir]
        shade(part,-3.31,6.38,3.63,5.42,colors)
        c.saveGState();part.addClip()
        let dark=sealed ? veil:fold
        trace(dark,0,-2.61,-0.6,[2.78,0.92],[0.91,0.87],[-1.52,3.12])
        trace(dark,0,0.23,0.64,[0.79,6.44],[2.81,11.5],[2.51,12.41],[0.13,8.89])
        trace(dark,0,-2.45,4.09,[-0.37,9.22],[-0.89,12.17],[-1.53,8.53])
        trace(rim,0.24,1.41,1.36,[1.94,5.86],[2.67,7.56])
        trace(lemon.withAlphaComponent(0.6),0.23,-0.99,1.23,[-0.65,5.39],[-0.19,7.3])
        trace(dark,0.48,3.14,7.65,[1.66,6.45])
        trace(dark,0,2.76,9.23,[1.32,10.22],[-0.31,9.04],[1.67,11.32],[2.93,11.06])
        c.restoreGState()
        stroke(part,0.52,sealed ? pencil:border)
    }
    private static func calf(_ sealed:Bool) {
        let shaft=trace(skin,0,-1.71,1.45,[-1.43,4.77,-1.09,7.47,-1.05,11.93],
            [0.02,13.22,1.01,12.74,1.11,11.63],[1.21,7.56,1.67,4.51,1.57,0.26])
        shade(shaft,-1.52,5.2,1.23,5.01,[skinEdge,skin,peach,pigment(0xDB9A69)])
        stroke(shaft,0.32,umber)
        let hem=trace(fir,0,-2.67,-1.41,[-2.03,-2.84,1.93,-3.3,2.69,-1.73],
            [3.41,-0.36,2.74,1.2,2.1,2.37],[2.19,3.24],[1.54,4.02],[1.59,4.78],
            [-0.13,5.13,-1.71,4.7,-1.98,4.34],[-1.87,3.45],
            [-3.06,1.87,-3.29,-0.4,-2.67,-1.41])
        shade(hem,-2.8,1.52,3.43,0.78,[fir,fern,moss,leaf,fir])
        trace(fold,0,-2.53,0.18,[-1.68,1.27],[-0.48,1.69],[0.52,4.5],[-1.18,3.95])
        trace(rim,0.2,2.03,-0.43,[1.07,0.89],[0.91,2.04])
        trace(fir,0.28,1.86,2.62,[-0.92,3.88])
        trace(spruce,0.46,-1.96,3.99,[-0.9,4.72,0.88,4.68,1.63,4.16])
        trace(lime,0.22,-1.31,3.98,[-0.01,4.49,0.57,4.46,1.17,4.09])
        trace(border,0.36,-2.67,-1.41,[-3.29,0.44,-2.87,2.49,-1.87,3.45],[-1.98,4.34],
             [-1.71,4.7,-0.13,5.13,1.59,4.78])
        trace(border,0.36,2.69,-1.73,[3.41,-0.36,2.74,1.2,2.1,2.37],[2.19,3.24],[1.54,4.02])
        if sealed {
            let panel=trace(ice,0,-2.51,-1.69,[0.08,-3.3,2.45,-2.57,2.8,-1.41],
                [2.68,4.45],[2.1,11.63],[-2.12,11.63],[-2.78,3.13])
            shade(panel,-2.7,6,2.9,6,[underIce,mist,cream,ice,blue])
            stroke(panel,0.51,pencil)
            for y:Double in [0.9,1.81,8.77] {trace(underIce,0.48,-2.31,y,[2.28,y+0.23])}
            trace(honey,0.91,-2.06,7.52,[2.08,7.52])
        }
    }
    private static func shoe(_ sealed:Bool) {
        let boot=trace(umber,0,-1.82,-3.71,[-1.02,-3.26,1.18,-3.09,1.98,-3.86],
            [2, -2.37],[1.72,-1.88],[1.83,-0.2],
            [2.15,0.66,3.72,0.08,4.4,0.46],[5.64,1.24,4.77,2.74,3.6,2.92],
            [2.05,3.22,-1.69,3.35,-1.92,2.61],[-2.11,0.95],[-1.71,-0.24],[-2.09,-2.87])
        let colors=sealed ? [pencil,blue,mist,ice,underIce] :
            [pigment(0x261E20),pigment(0x5C3423),pigment(0x895032),pigment(0xA46537),lacquer]
        shade(boot,-2.09,-0.46,2.62,0.88,colors)
        stroke(boot,0.49,sealed ? pencil:lacquer)
        trace(sealed ? blue:lacquer,0,-1.97,1.97,[0.43,2.56,3.8,2.16,4.81,1.46],
              [4.87,3.13,3.08,3.21,1.77,3.22],[-1.98,3.06])
        trace(sealed ? aqua:toast,0.25,-1.74,2.21,[0.62,2.84,3.49,2.44,4.45,1.94])
        trace(sealed ? honey:umber,0.73,-1.65,-2.7,[0.07,-1.91,1.37,-2.41,1.8,-2.83])
        trace(rim,0.23,0.56,-2.36,[1.36,-2.57])
        trace(sealed ? pencil:umber,0.45,-0.05,-0.69,[1.61,-1.44])
        trace(sealed ? aqua:sand,0.23,1.91,0.66,[3.32,0.64])
    }
    private static let hipCut=Detail(-5,-4,10,20){trouser(false)}
    private static let pressureHip=Detail(-5,-4,10,20){trouser(true)}
    private static let ankleCut=Detail(-5,-4,10,19){calf(false)}
    private static let pressureAnkle=Detail(-5,-4,10,19){calf(true)}
    private static let leather=Detail(-4,-5,11,10){shoe(false)}
    private static let overshoe=Detail(-4,-5,11,10){shoe(true)}
    private static func boot(_ p:PrincePose,_ side:Double) {
        let leg=p.leg(side), gear=p.space
        segment(leg.root,leg.joint,side:side) {
            c.scaleBy(x:1,y:hypot(leg.root.x-leg.joint.x,leg.root.y-leg.joint.y)/PrinceSize.thigh)
            if gear<1 {hipCut.draw()}
            if gear>0 {pressureHip.draw(gear)}
        }
        segment(leg.joint,leg.tip,side:side) {
            if gear<1 {ankleCut.draw()}
            if gear>0 {pressureAnkle.draw(gear)}
        }
        let a=atan2(leg.joint.x-leg.tip.x,leg.tip.y-leg.joint.y)
        onCanvas(leg.tip.x,leg.tip.y) {
            let foot=0.68*a+side*(0.17+0.16*p.hold+0.21*p.swim+0.11*sin(p.kick+side))
            c.rotate(by:foot*(1-p.stand))
            c.scaleBy(x:side,y:1)
            if gear<1 {leather.draw()}
            if gear>0 {overshoe.draw(gear)}
        }
    }

    private static func coat(_ sealed:Bool) {
        // The flare below the belt folds over both upper legs. The slight
        // left/right difference is the lapped opening of the green suit.
        let outline=trace(fir,0,-5.91,-10.47,[-6.03,-13.61,-3.37,-14.81,-0.65,-14.39],
            [3.19,-14.48,5.49,-13.52,5.87,-11.41],[5.86,-8.37],
            [4.41,-5.37,4.88,-4.21,4.72,-3.16],[5.57,-2.49],[5.19,-1.08],
            [5.98,1.75],[3.24,1.33],[1.92,2.26],[0.6,1.51],
            [-0.12,1.56],[-1.02,0.74],[-2.41,2.12],[-3.52,1.72],[-6,2.03],
            [-5.39,-1.08],[-5.8,-2.19],[-4.89,-2.68],[-5.29,-5.54],[-5.91,-10.47])
        let colors=sealed ? [blue,ice,cream,mist,underIce] :
            [pigment(0x457326),pigment(0x99BD46),pigment(0x659A32),moss,pigment(0x264F2B)]
        shade(outline,-5.82,-6.9,5.58,-4.68,colors)
        c.saveGState()
        outline.addClip()
        let crease=sealed ? veil:fold
        trace(crease,0,-5.32,-14.4,[4.74,-15.7],[4.02,-11.47],[0.4,-10.63],[-1.92,-10.45])
        trace(crease,0,4.94,-12.41,[3.61,-7.13],[1.26,-3.65],[4.54,-6.34],[4.69,-3.6],
              [3.71,-3.04],[6.29,-1.45],[6.8,-10.84])
        trace(crease,0,-4.82,-10.17,[-3.74,-6.88],[-1.71,-4.62],[-4.16,-5.97])
        trace(crease,0,-4.47,-3.04,[-2.89,-5.53],[-3.31,-3.53])
        trace(crease,0,-0.23,-3.13,[3.2,-4.85],[1.58,-3.06])
        trace(rim,0.31,-4.82,-11.19,[-4.43,-8.4],[-3.68,-6.89])
        trace(rim,0.17,-3.67,-8.78,[-2.81,-7.99],[-1.82,-7.83])
        trace(crease,0.28,-1.4,-11.03,[-1.1,-7.79,-1.39,-5.76,-0.76,-3.89],[-0.93,-2.35])
        trace(rim,0.16,-1.62,-10.71,[-1.36,-5.88])
        trace(crease,0,-5.87,2.1,[-4.61,-1.24],[-3.15,1.86],[-4.54,1.74])
        trace(crease,0,1.08,-0.79,[2.12,1.85],[3.98,1.72])
        trace(cream.withAlphaComponent(0.4),0.27,0.16,-1.01,[0.85,1.42])
        c.restoreGState()
        stroke(outline,0.51,sealed ? pencil:border)
        if sealed {
            rounded(CGRect(x:-3.29,y:-9.6,width:6.83,height:4.77),0.9,underIce,pencil,0.39)
            rounded(CGRect(x:-2.61,y:-8.96,width:5.6,height:1.82),0.55,lagoon)
            dot(cream,-1.94,-6.17,0.54)
            dot(honey,-0.34,-6.17,0.55)
            trace(ice,0.55,1.02,-6.17,[2.29,-6.17])
        } else {
            for point in [CGPoint(x:-0.78,y:-10.06),CGPoint(x:-0.59,y:-6.37)] {
                onCanvas(point.x,point.y) {
                    dot(fold,0.22,0.25,0.75,0.83)
                    dot(umber,0,0,0.68,0.73)
                    dot(pigment(0xB57738),-0.1,-0.08,0.47,0.51)
                    dot(sand,-0.21,-0.23,0.19)
                }
            }
        }
        let belt=trace(bronze,0,-5.31,-3.55,[-2.66,-4.29,2.51,-3.17,5.06,-3.98],
             [5.21,-2.4],[5.44,-1.69],[2.59,-0.67,-1.08,-1.47,-5.26,-1.09],[-5.46,-2.73])
        let beltColors=sealed ? [blue,mist,ice,blue,pencil]:
                     [pigment(0x87512A),pigment(0xEDCC7C),pigment(0xCA9452),pigment(0xB87D41),umber]
        shade(belt,-5.22,-1.84,5.37,-2.42,beltColors)
        stroke(belt,0.43,sealed ? pencil:umber)
        trace(rim,0.22,-4.71,-3.31,[-2.34,-3.52,0.91,-3.03,2.78,-3.34])
        trace(umber.withAlphaComponent(0.52),0.31,-1.45,-1.55,[1.44,-2.18,3.93,-1.76,4.77,-2.41])
        trace(shadow,0.35,3.48,-3.58,[3.53,-1.54])
        trace(rim,0.28,3.11,-3.39,[3.22,-1.64])
        trace(lacquer.withAlphaComponent(0.34),0.63,-4.69,-0.75,[0.01,-1.17,3.47,-0.12,4.82,-1.28])
    }
    private static let tunic=Detail(-8,-17,16,22){coat(false)}
    private static let suit=Detail(-8,-17,16,22){coat(true)}
    private static let collar=Detail(-8,-18,16,12) {
        let neck=trace(skin,0,-2.19,-17.16,[1.91,-17.2],[2.32,-13.13],[-2.61,-12.57])
        shade(neck,-1.92,-14.21,2.04,-13.08,[sand,skinEdge,umber])
        let wrap=trace(bronze,0,-4.56,-14.79,[-1.74,-16.68,1.9,-15.02,4.32,-15.71],
            [5.82,-14.7],[4.69,-13.54],[5.36,-12.72],[2.14,-10.89,-2.4,-11,-4.58,-12.26],
            [-4.28,-13.09],[-5.33,-13.91])
        shade(wrap,-4.71,-13.38,4.64,-11.69,[bronze,lemon,wheat,honey,bronze])
        stroke(wrap,0.43,umber)
        trace(bronze,0.45,-4.62,-13.81,[-1.93,-12.31,1.26,-12.57,4.77,-14.12])
        trace(lemon,0.27,-4.33,-13.29,[-1.6,-11.87,1.41,-12.07,3.34,-13.05])
        trace(bronze,0.26,-2.72,-11.91,[-0.13,-11.31,2.17,-11.56,4.13,-12.47])
        trace(shadow,0.63,-3.34,-14.63,[-1.08,-13.08,1.92,-13.97,3.84,-14.69])
        stroke(trace(honey,0,2.38,-12.22,[3.41,-13.86],[4.51,-13.92],[4.95,-12.36],
              [3.36,-11.62]),0.34,bronze)
        trace(lemon,0.35,3.17,-12.65,[3.76,-13.45])
    }
    private static func upperArm(_ sealed:Bool) {
        let tube=trace(moss,0,-1.81,-1.52,[-0.26,-3.27,2.05,-2.05,2.32,-0.18],
            [2.47,2.91],[2.26,4.57],[2.65,7.23],[2.16,8.09],[2.44,9.68],
            [2.1,13.48,-2.73,12.19,-2.38,9.44],[-2.06,6.37],[-2.26,4.6],[-2.16,1.65])
        let colors=sealed ? [underIce,ice,cream,mist,blue] : [fir,moss,fern,leaf,moss]
        shade(tube,-2.16,4.41,2.66,4.93,colors)
        stroke(tube,0.44,sealed ? pencil:border)
        trace(sealed ? veil:fold,0,-1.79,0.96,[-0.49,5.23],[-0.77,8.96],[-1.38,6.19])
        trace(rim,0.28,1.14,-0.7,[1.67,0.16,1.13,2.27,1.73,4.15])
        trace(rim,0.19,1.59,4.47,[1.96,6.86])
        trace(sealed ? veil:fold,0,2.32,7.19,[0.12,7.05],[1.68,7.7],[0.64,8.81],[2.32,8.43])
        if sealed {
            trace(pencil,1.9,-1.97,3.11,[1.82,3.24])
            trace(honey,1.07,-1.91,3.11,[1.94,3.24])
        }
    }
    private static func forearm(_ sealed:Bool) {
        let wrist=trace(skin,0,-1.12,6.58,[0.98,6.53],[1.05,10.84],[-1.07,10.75])
        shade(wrist,-1.16,9.4,1.04,9.66,[skinEdge,skin,peach])
        stroke(wrist,0.29,umber)
        let tube=trace(moss,0,-2.06,-1.01,[-1.13,-2.43,1.86,-2.16,2.26,-0.61],
            [2.02,0.56],[2.26,1.21],[2.13,2.35],[2.32,4.67],[1.97,6.93],[2.16,8.62],
            [-0.37,8.07],[-2.04,8.46],[-1.91,6.23],[-2.61,4.62],[-2.22,2.19],[-1.82,0.53])
        shade(tube,-2.13,4.2,2.52,4.62,sealed ? [underIce,ice,cream,mist,blue] : [fir,moss,fern,leaf,fir])
        stroke(tube,0.43,sealed ? pencil:border)
        trace(sealed ? veil:fold,0,-2.06,0.49,[0.61,1.71],[-0.97,1.55],[-0.08,4.72])
        trace(rim,0.24,1.17,1.68,[0.82,4.29],[1.48,6.38])
        trace(sealed ? underIce:fold,0.28,1.79,5.29,[0.48,4.72])
        trace(sealed ? underIce:fir,0.51,-1.82,7.56,[0.03,7.36],[1.86,7.93])
        trace(cream.withAlphaComponent(0.5),0.23,-1.42,7.81,[-0.49,7.65],[1.73,8.14])
        if sealed {rounded(CGRect(x:-2.25,y:7.1,width:4.5,height:2.12),0.54,blue,pencil,0.46)}
    }
    private static let sleeve=Detail(-4,-4,8,18){upperArm(false)}
    private static let padded=Detail(-4,-4,8,18){upperArm(true)}
    private static let cuff=Detail(-4,-4,8,17){forearm(false)}
    private static let seal=Detail(-4,-4,8,17){forearm(true)}
    private static func arm(_ a:PrinceLimb,_ s:Double,_ suit:Double,_ upper:Bool) {
        segment(upper ? a.root:a.joint,upper ? a.joint:a.tip,side:s) {
            let distance=upper ? hypot(a.root.x-a.joint.x,a.root.y-a.joint.y):hypot(a.joint.x-a.tip.x,a.joint.y-a.tip.y)
            c.scaleBy(x:1,y:distance/PrinceSize.arm)
            if suit<1 {(upper ? sleeve:cuff).draw()}
            if suit>0 {(upper ? padded:seal).draw(suit)}
        }
    }
    private static func palm(_ a:PrinceLimb,_ s:Double,_ p:PrincePose) {
        let grasp=max(s==p.hand ? p.hold:0,s<0 ? p.handle:0)
        let touch=max(s>0 ? p.reflect:p.stand,s==p.hand ? 0:p.hold)
        let bend=max(grasp,touch*0.38)
        onCanvas(a.tip.x,a.tip.y) {
            c.rotate(by:atan2(a.joint.x-a.tip.x,a.tip.y-a.joint.y))
            c.scaleBy(x:s,y:1)
            c.rotate(by:0.16*grasp-0.26*touch)
            // The fingers remain socketed in the same small palm, including
            // the short interval between reaching for a cord and closing it.
            let base=trace(skin,0,-1.02,-0.92,[-1.44,-0.41,-1.36,1.31,-0.79,1.63],
               [0.35,2.01,1.63,1.36,1.47,0.54],[1.39,-0.18],[0.86,-1.01])
            shade(base,-1.28,0.61,1.41,0.08,[skinEdge,sand,peach])
            stroke(base,0.27,toast)
            for i in 0..<4 {
                let k=Double(i), x=0.65*(k-1.5)
                let y=1.16+(1-bend)*(1.54-0.29*abs(k-1)-0.21*k)
                let direction=x*1.09-0.16*bend+0.26*touch+0.13*p.sit
                let finger=trace(toast,0.84,x,0.75,[x,1.15,direction,0.96*y,direction-0.13,y])
                stroke(finger,0.6,i==0 ? sand:(i==1 ? peach:skin))
            }
            let thumb=trace(toast,1.11,-0.78,-0.43,[-1.43,-0.04,-1.83+grasp,0.36,-1.78+1.66*bend,1.08])
            stroke(thumb,0.78,peach)
            if p.space>0 {
                fade(p.space) {
                    let mitt=trace(ice,0,-1.21,-1.43,[-2.01,-0.99,-2.31,1.48,-1.88,2.15],
                        [-0.73,4.82,2.12,3.61,2,1.46],[2.15,-0.29,1.64,-1.67,1.18,-1.63])
                    shade(mitt,-2,0,2,0,[blue,mist,cream,ice])
                    stroke(mitt,0.5,pencil)
                    trace(blue,0.4,-1.55,0.79,[0.22,1.14])
                }
            }
        }
    }

    // Each lock has a broad base under the preceding layer, a folded
    // lip, a fibre and a tapered tip. Rotate the free locks from their
    // buried roots. The silhouette stays connected on every change of wind.
    private static let saffronShade=pigment(0xBC6B21)
    private static let wheatEdge=pigment(0x854A1E)
    private static let strand=Detail(-2,-5,14,10) {
        let q=trace(honey,0,-0.97,-0.87,[0.42,-1.72,2.68,-2.23,4.79,-1.26],
               [6.26,-0.56,7.25,-0.44,8.42,-0.93],[9.63,-1.57,9.72,-2.94,10.15,-3.17],
               [10.81,-2.43,10.15,-0.36,9.52,0.05],[9.18,0.82,8.04,1.31,7.28,1.54],
               [6.49,1.72],[4.18,2.89,1.95,1.57,0.18,1.12],[-0.74,0.67])
        shade(q,4.33,-1.64,4.59,2.13,[pigment(0xFFF1A3),wheat,honey,saffronShade])
        stroke(q,0.34,wheatEdge)
        trace(bronze.withAlphaComponent(0.52),0,-0.56,-0.27,[2.34,-1.2,4.01,0.39,6.05,0.67],
               [8.58,0.68,9.72,-1.1,10.14,-2.85],[9.77,-0.55,7.37,1.99,4.23,1.68],[2.9,1.26])
        trace(rim,0.27,1.36,-1.27,[3.91,-2.21,5.87,0.41,8.53,-0.64])
        trace(pigment(0xFFFBC6,0.8),0.21,6.44,1.41,[8.8,1.1,9.67,-0.93,9.94,-1.83])
        trace(bronze,0.16,2.42,0.05,[4.02,0.17,5.18,1.05,6.78,0.87])
    }
    private static let curl=Detail(-2,-7,12,12) {
        let q=trace(honey,0,-1.03,0.72,[-0.14,-2.99,1.75,-3.51,3.54,-3.56],
            [4.02,-3.5,5.98,-2.98,6.32,-4.28],[6.42,-4.98,5.65,-5.08,5.44,-5.77],
            [8.65,-5.83,8.87,-2.9,6.42,-1.64],[5.09,-0.92,3.12,0.21,2.47,1.56],
            [2.11,2.24],[0.66,1.49])
        shade(q,2.31,-4.2,4.48,0.95,[lemon,wheat,honey,bronze])
        stroke(q,0.31,wheatEdge)
        trace(saffronShade.withAlphaComponent(0.72),0,3.72,-2.81,[7.61,-3.04,7.06,-4.28,6.04,-5.33],
            [8.32,-5.07,8.37,-2.76,5.79,-1.93])
        trace(lemon,0.24,0.18,-0.22,[1.08,-3.14,4.27,-3.27,5.82,-3.32])
        trace(saffronShade,0.18,1.41,0.13,[2.85,-2.51,5.93,-1.71,6.81,-3.09])
        trace(lemon,0.25,6.22,-4.98,[6.79,-4.22,6.38,-3.71,5.48,-3.53])
    }
    private static let hairCap=Detail(-11,-14,22,20) {
        let q=trace(amber,0,-7.44,1.82,[-8.53,0.53,-9.18,-3.28,-8.64,-5.1],
              [-8.82,-7.71,-5.78,-10.41,-4.51,-10.62],[-2.4,-12.42,2.91,-12.37,4.83,-10.33],
              [7.12,-10.01,9.68,-6.61,8.79,-4.75],[9.42,-1.72,8.01,0.68,7.59,2.14],
              [4.73,3.17],[-2.51,2.6])
        shade(q,-6,-10.1,7.59,-1.17,[lemon,honey,pigment(0xE68E29),bronze,toast])
        stroke(q,0.46,wheatEdge)
        trace(wheat,0.22,-8.31,-3.06,[-8.53,-6.64,-4.43,-10.05,-2.32,-10.56])
    }
    private static func lock(_ piece:Detail,_ x:Double,_ y:Double,_ side:Double,_ a:Double,
                             _ w:Double,_ h:Double) {
        onCanvas(x,y) {
            c.scaleBy(x:side,y:1)
            c.rotate(by:a)
            c.scaleBy(x:w,y:h)
            piece.draw()
        }
    }
    private static func tousle(_ p:PrincePose,_ behind:Bool) {
        let d=p.turn, t=p.t
        let open=1-p.helmet*(1-soften((p.remove-0.24)/0.54))
        let breath=1.79*t+0.13*sin(t*0.81)
        let wind=tanh(2.49*p.breeze.sample(p.drift,0.31)+0.78+0.21*sin(breath))
        let drift=open*wind, gust=sin(3.46*t-0.73)+0.42*sin(5.29*t)
        let tip=sin(3.46*t-1.64)+0.31*cos(5.29*t-1.29)
        if behind {
            hairCap.draw()
            for s:Double in [-1,1] {
                let far=open*pow(0.5-0.5*s*wind,2)
                // Locks on the lee side lift clear of the nape. Distant
                // locks follow the same gust a little later.
                lock(strand,s*5.24,-2.85,s,1.18-1.06*far+0.24*far*tip,
                     0.52+0.41*far,0.66+0.31*far)
                lock(strand,s*4.77,-4.32,s,0.78-1.03*far+0.21*far*gust,
                     0.56+0.67*far,0.8+0.22*far)
                lock(curl,s*3.63,-6.16,s,0.53-0.39*far+0.16*far*tip,0.62+0.51*far,0.62)
            }
            return
        }
        // The parting follows the yaw of the skull. The fringe casts a
        // short shadow high on the forehead, leaving the temples visible.
        let offset=0.93*d
        let fall=0.28*p.lookY
        let base=trace(bronze,0,-7.68,-0.46,[-8.47,-4.2,-8.31,-6.7,-6.04,-8.27],
              [-1.97,-12.3,5.74,-10.26,7.35,-7.15],[8.95,-5.5,8.72,-0.63,7.62,0.37],
              [6.74,-1.79,6.81,-3.67,5.12+offset,-4.28+fall],
              [3.67+offset,-5.27,2.05+offset,-4.67,0.46+offset,-4.87+fall],
              [-3.36+offset,-5.28,-5.72,-4.97,-6.61,-3.63],
              [-7.06,-2.36])
        shade(base,-2.35,-10.26,-1.5,-3.82,[lemon,wheat,honey,pigment(0xCE7F20)])
        stroke(base,0.38,wheatEdge)
        let sw=0.15*drift+0.065*open*gust
        lock(strand,-1.31+offset,-6.72+fall,-1,0.043+sw*0.54,0.77+0.036*d,0.85)
        lock(strand,1.59+offset,-8.18,-1,0.11+sw*0.49,0.94+0.09*open,0.79)
        lock(curl,-3.18+offset,-8.27,-1,0.1+sw,0.62+0.23*open,0.61)
        lock(strand,2.91+offset,-9.53,-1,-0.058+0.82*sw,0.87,0.58)
        lock(curl,0.14+offset,-9.33,-1,0.33+0.75*sw,0.62+0.16*open,0.62)
        lock(curl,0.81+offset,-9.32,1,0.31-0.93*sw,0.67+0.2*open,0.74)
        lock(strand,2.27+offset,-8.17,1,0.72-0.33*sw,0.67-0.057*d,0.67)
        lock(strand,4.49+offset,-6.51,1,1.2-0.32*sw,0.53,0.52)
        lock(strand,1.73+offset,-7.64,-1,0.43+0.24*sw,0.65,0.71)
        lock(curl,2.99+offset,-6.98,-1,1.25+0.13*open*tip,0.53,0.47)
        // Small crease lines hold their roots even as the outer tips lift.
        trace(rim,0.18,-6.56,-4.49,[-5.81,-5.57,-3.96,-5.32,-2.39,-5.54])
        trace(wheat,0.19,6.91,-3.55,[7.76,-1.48])
    }

    private static let portraitGrain=Detail(-9,-10,18,20) {
        paperGrain(CGRect(x:-9,y:-10,width:18,height:20),0.45)
    }
    private static func face(_ p:PrincePose) {
        onCanvas(p.head.x,p.head.y) {
            c.rotate(by:p.neck)
            let d=p.turn, pitch=p.lookY, theta=1.21*d
            let dx=sin(theta), depth=cos(theta)
            let chin=2.14*d
            tousle(p,true)
            let jaw=trace(skin,0,-7.77,-2.11,
                [-7.59,-6.74,-4.49,-8.75,0.01,-8.58],
                [5.78,-8.04,7.91,-5.17,7.76,-1.92],
                [7.67,2.61,chin+4.56,7.85,chin+0.87,8.66],
                [chin+0.12,8.89,chin-0.54,8.9,chin-1.23,8.62],
                [chin-5.79,6.36,-7.91,1.62,-7.77,-2.11])
            // A continuous warm key and a much cooler shadow plane, as on
            // a folded paper shell. The head is matte except for the eyes.
            shade(jaw,-6.58,-3.31,7.41,3.44,
                 [pigment(0xFFE4B9),pigment(0xFFDAA9),pigment(0xF3BE8C),pigment(0xDA986C),pigment(0xA96040)])
            c.saveGState()
            jaw.addClip()
            let plane=2.91+2.37*d
            trace(pigment(0x985238,0.12),0,plane,-6.04,[plane+1.16,0.72],[plane-0.18,4.23],
                 [chin-0.04,8.88],[8.49,6.35],[9.02,-4.45])
            trace(pigment(0x9D4C30,0.19),0,-8,-5.51,[-7.53,-0.73],[-5.57,-3.7],
                 [0.38,-3.53+0.4*pitch],[4.43,-3.66],[7.78,-1.54],[8.4,-7.06])
            trace(pigment(0xFFF3CA,0.51),0,-7.62,-3.36,[-6.65,0.34],[-5.51,3.41],
                 [chin-1.49,8.69],[-6.73,5.24])
            trace(pigment(0x773A31,0.15),0,chin-3.43,6.34,[chin,7.86],[chin+1.99,7.59],
                 [chin+4.2,6.18],[chin+1.1,9.41],[chin-2.2,8.71])
            portraitGrain.draw(0.53)
            c.restoreGState()
            stroke(jaw,0.45,outer)
            // In three-quarter view the far ear disappears and the near
            // ear moves inward. The nearer eye follows the same sphere.
            for s:Double in [-1,1] {
                let front=soften((-s*d+0.15)/1.1)
                let width=1-0.91*soften((s*d-0.04)/0.87)
                let x=s*(7.27-1.66*front)
                onCanvas(x,0.73+0.23*s*d-0.48*pitch) {
                    c.scaleBy(x:s*width,y:1)
                    let ear=trace(skinEdge,0,-0.51,-0.99,[0.29,-2.12,1.7,-1.61,1.55,-0.04],
                          [1.34,1.27,0.14,2.02,-0.41,1.36])
                    shade(ear,-0.21,-1.22,1.2,1.27,[skin,peach,skinEdge])
                    stroke(ear,0.32,toast)
                    trace(skinEdge,0.34,0.11,-0.34,[0.79,-1.18,1.09,0.01,0.56,0.64])
                }
            }
            tousle(p,false)
            for s:Double in [-1,1] {
                let visible=1-soften((s*d-0.53)/0.36)
                if visible<0.006 {continue}
                let ex=5.36*dx+s*3.59*depth, ey=0.98+1.32*pitch+0.28*s*d
                let w=0.83*(0.73+0.27*cos(theta+s*0.47))*visible
                let h=1.06*(1-p.blink)
                dot(pigment(0x8B4B31,0.38),ex-0.17*visible,ey-0.14,w*1.21,max(0.14,h*1.08))
                dot(pigment(0x1C1415),ex,ey,w,max(0.13,h))
                dot(pigment(0xFFF0C8,0.68),ex-0.36*w,ey-0.44*h,0.155*w,0.141*h)
                if p.blink>0.33 {
                    trace(umber.withAlphaComponent(p.blink),0.31,ex-w,ey,[ex-0.34*w,ey+0.35,ex+0.31*w,ey+0.35,ex+w,ey])
                }
            }
            let nx=(5.52+0.99*d*d)*dx, ny=2.31+1.37*pitch
            let tip=nx+1.44*dx
            let nose=trace(skin,0,nx-0.26,ny-1.36,[tip-0.67,ny+0.26],
               [tip-0.64,ny+0.81,tip+0.53,ny+0.75,tip+0.77,ny+0.21],[nx+0.21,ny-1.26])
            shade(nose,tip-0.57,ny-0.42,tip+0.57,ny+0.54,[pigment(0xFFE5B1),sand,skinEdge])
            trace(umber.withAlphaComponent(0.59),0.21,tip-0.5,ny+0.52,
                [tip+0.01,ny+0.88,tip+0.67,ny+0.54,tip+0.7,ny+0.27])
            trace(rim,0.23,nx-0.16,ny-0.72,[tip-0.29,ny+0.21])
            let mx=4.67*dx,my=5.31+0.93*pitch
            let w=(0.73-0.23*p.wonder)*(0.77+0.23*depth)
            let smile=0.19+0.17*p.swim+0.09*p.stand-0.21*p.reflect
            trace(umber.withAlphaComponent(0.92),0.255,mx-w,my,
                [mx-0.47*w,my+smile,mx+0.74*w,my+smile,mx+w,my-0.025])
            trace(peach.withAlphaComponent(0.88),0.18,mx-0.3*w,my+0.4,[mx+0.52*w,my+0.38])
        }
    }

    private static let dome=Detail(-19,-19,38,38) {
        let glass=NSBezierPath(ovalIn:CGRect(x:-15.28,y:-15.64,width:30.56,height:31.28))
        mist.withAlphaComponent(0.28).setFill(); glass.fill()
        stroke(glass,2.4)
        stroke(glass,1.19,ice)
        for s:Double in [-1,1] {
            rounded(CGRect(x:s*14.56-1.99,y:-0.7,width:4.24,height:6),1.55,blue,pencil,1.19)
            dot(aqua,s*14.49,1.33,0.93)
        }
    }
    private static func helmet(_ p:PrincePose,behind:Bool) {
        guard p.helmet>0 else{return}
        let q=p.glass, size=0.95+0.05*p.helmet
        onCanvas(q.x,q.y,size) {
            c.rotate(by:0.32*p.remove)
            fade(p.helmet) {
                if behind {
                    dome.draw()
                } else {
                    // As the rim tilts to the side, let its far edge pass
                    // behind the hair and the near glint travel over the glass.
                    fade(1-min(1,p.remove*5)) {
                        trace(mist.withAlphaComponent(0.38),1.45,-13.6,3.57,[-12.48,7.1,-9.35,9.6,-7.61,10.28])
                        trace(cream,1.35,10.31,-8.01,[11.75,-6.5,12.6,-5.29,12.62,-3.02])
                        dot(cream,12.86,-0.65,0.72)
                        trace(cream,1.54,-12.97,-4.97,[-12.2,-7.58,-10.67,-9.12,-8.91,-10.31])
                    }
                    fade(p.remove) {
                        trace(cream,1.62,-12.55,-5.08,[-10.92,-9.18,-8.12,-10.64,-4.8,-12.62])
                        trace(ice,2.04,-8.37,10.54,[0.76,16.04,8.18,10.89,10.61,8.18])
                        dot(cream,-12.92,-1.96,1.07)
                    }
                }
            }
        }
    }

    private static func rope(_ p:PrincePose) {
        guard p.cast>0 else{return}
        let grip=p.project(p.arm(p.hand).tip)
        let q=princeMix(grip,p.pin,p.cast)
        let tip=CGPoint(x:q.x+sin(.pi*p.cast)*6.4*p.hand,y:q.y-5.63*sin(.pi*p.cast))
        let belly=princeMix(grip,tip,0.5)
        let slack=sin(.pi*p.cast)*6.4
        // Three linen threads gather into the same fist. Both outer
        // threads attach to the brass crossbar of the hook, never to air.
        for s:Double in [-1,0,1] {
            let path=NSBezierPath()
            path.move(to:grip)
            let spread=5.21*p.cast*s
            let bend=0.39*sin(p.t*2.95+s)*p.cast
            let end=CGPoint(x:tip.x+spread,y:tip.y)
            path.curve(to:end,controlPoint1:CGPoint(x:belly.x+slack+0.19*spread+bend,y:belly.y+2*slack),
                           controlPoint2:CGPoint(x:belly.x+0.71*spread,y:belly.y))
            if s==0 {
                stroke(path,1.92,lacquer)
                stroke(path,0.93,wheat)
            } else {
                stroke(path,1.01,pencil.withAlphaComponent(0.75))
                stroke(path,0.52,cream)
            }
        }
        onCanvas(tip.x,tip.y,p.cast) {
            let bar=trace(umber,1.77,-5.4,0,[5.4,0])
            stroke(bar,0.83,honey)
            for side:Double in [-1,1] {
                dot(umber,5.21*side,0,1.22)
                dot(wheat,5.21*side,0,0.78)
            }
            let hook=trace(umber,3.04,0,0,[-1.84,-0.19,-3.85,-1.44,-2.8,-4.5],
                          [-1.96,-7.74,2.78,-7.15,2.77,-3.65])
            stroke(hook,1.72,honey)
            stroke(hook,0.55,light)
            dot(umber,0,0,1.71)
            dot(lemon,0,0,0.84)
            let a=p.run*Double.pi*52*p.hand
            dot(umber,0,-4.48,1.88)
            dot(honey,0,-4.48,1.36)
            dot(cream,0.79*cos(a),-4.48+0.79*sin(a),0.53)
        }
    }
    // Back wash, opaque actor, then a broken foreground crest. Foam starts
    // where each moving boot meets the water and dies away before the next kick.
    private static func water(_ p:PrincePose, front:Bool) {
        guard p.swim>0 else{return}
        fade(p.swim) {
            onCanvas(p.hip.x,p.hip.y,p.scale) {
                c.rotate(by:p.slope)
                let t=p.t, amp=1.48+1.24*p.beat+0.79*p.foam
                let flow=p.drift
                func y(_ x:Double,_ phase:Double) -> Double {
                    2.7+phase+amp*sin(0.155*x+t*2.6+p.run*5.4+phase*0.6)+0.72*cos(x*0.43+t*2.67)
                }
                func wave(_ from:Double,_ width:Double,_ phase:Double,_ color:NSColor,_ weight:Double) {
                    let path=NSBezierPath()
                    for i in 0...34 {
                        let x=from+width*Double(i)/34
                        let point=CGPoint(x:x,y:y(x,phase))
                        if i==0 {path.move(to:point)} else {path.line(to:point)}
                    }
                    stroke(path,weight,color)
                }
                if !front {
                    wave(-49,96,0,blue.withAlphaComponent(0.24),11.2)
                    wave(-46,92,-2.1,ice,2.3)
                    wave(-49+8*flow,98,4.1,mist.withAlphaComponent(0.81),3.1)
                    wave(-50,99,6.7,blue.withAlphaComponent(0.67),0.97)
                    return
                }
                wave(-37-7*flow,74,2.38,blue.withAlphaComponent(0.64),6.52)
                wave(-32-2*flow,64,1.43,aqua.withAlphaComponent(0.88),3.37)
                wave(-27-4*flow,20,0.88,cream,1.73)
                wave(-4-4*flow,22,1.1,cream,1.47)
                wave(20-5*flow,14,0.61,cream,1.45)
                wave(-8.5-37.5*flow,17,3.92,ice,1.17)
                wave(-13,32,7.1,ice,1.24)
                for i in 0..<13 {
                    let k=Double(i), heel=i%3 != 0
                    let u=(t*1.25+k*0.227).truncatingRemainder(dividingBy:1)
                    let size=sin(.pi*u)*(i%4 == 0 ? 1.57:1.04)*(1-0.77*p.quiet)
                    let leg=p.leg(i%2 == 0 ? 1:-1)
                    let foot=p.project(leg.tip), palm=p.project(p.arm(i%2 == 0 ? -1:1).tip)
                    let pivot=heel ? foot:palm
                    let px=(pivot.x-p.hip.x)*cos(p.slope)+(pivot.y-p.hip.y)*sin(p.slope)
                    let x=px/p.scale-flow*(11+4.2*cos(k*9.1))*u+4.5*sin(k*3.03)
                    let h=(5.5+8.6*abs(sin(k*1.7))+3.9*p.foam)*(heel ? 1.0:0.58)
                    let dy=1.62-4*u*(1-u)*h*(1-0.69*p.quiet)
                    if size>0.035 {
                        dot(blue.withAlphaComponent(0.7),x,dy,size+0.39,size*1.34+0.39)
                        dot(ice,x,dy,size,size*1.34)
                    }
                }
            }
        }
    }
    private static func glints(_ p:PrincePose) {
        if p.sit>0 {
            // Two glints under the edge read as a glide, then settle into
            // the ordinary contact shadow as the traveller sits still.
            let g=p.sit*p.drift*p.drift
            if g>0.01 {
                for i in 0..<4 {
                    let u=(p.run*12.0+Double(i)*0.25).truncatingRemainder(dividingBy:1)
                    let x=p.hip.x-p.drift*(11+25*u)
                    let y=p.hip.y+2.8+u*3.4*sin(p.t*5+Double(i))
                    let a=g*sin(.pi*u)
                    trace(gold.withAlphaComponent(a*0.82),1.32,x,y,[x-4.6*p.drift,y])
                    if i%2==0 {spark(light,x,y,a*2.2)}
                }
            }
        }
        if p.star>0 {
            onCanvas(p.hip.x+34-10*p.phase,p.hip.y-37.1-4.55*p.phase,p.star) {
                spark(gold,0,0,4.8)
                spark(light,0,0,2.96)
                spark(blue,7.82,4.36,1.53)
                dot(saffron,5.8,-1,0.84)
            }
        }
        if p.peek>0 {
            onCanvas(p.hip.x+24,p.hip.y-17,p.peek) {
                trace(gold,1.38,0,-1,[3.9,-3.4])
                trace(gold,1.31,1.5,2.3,[5.1,2.77])
            }
        }
    }
    static func draw(_ p:PrincePose) {
        if p.stand>0 {
            for s:Double in [-1,1] {
                let boot=p.project(p.leg(s).tip)
                dot(pencil.withAlphaComponent(0.18*p.stand),boot.x+0.74*s,boot.y+3.64*p.scale,5.7*p.scale,1.28*p.scale)
            }
        }
        if p.sit>0 {
            dot(pencil.withAlphaComponent(0.22*p.sit),p.hip.x,p.hip.y+2,13*p.scale,2.2)
        }
        water(p,front:false)
        rope(p)
        glints(p)
        // A soft cut edge separates the ink from dark letters as he passes.
        let body=PrinceSize.tile.offsetBy(dx:p.hip.x,dy:p.hip.y)
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:0.48),blur:2.3,color:cream.withAlphaComponent(0.88).cgColor)
        c.beginTransparencyLayer(in:body,auxiliaryInfo:nil)
        onCanvas(p.hip.x,p.hip.y,p.scale) {
            c.rotate(by:p.roll)
            scarf(p)
            engine(p)
            let left=p.arm(-1), right=p.arm(1)
            boot(p,-1)
            boot(p,1)
            arm(left,-1,p.space,true)
            arm(right,1,p.space,true)
            if p.space<1 {tunic.draw()}
            if p.space>0 {suit.draw(p.space)}
            collar.draw()
            arm(left,-1,p.space,false)
            arm(right,1,p.space,false)
            helmet(p,behind:true)
            face(p)
            helmet(p,behind:false)
            palm(left,-1,p)
            palm(right,1,p)
        }
        c.endTransparencyLayer()
        c.restoreGState()
        water(p,front:true)
    }
}
