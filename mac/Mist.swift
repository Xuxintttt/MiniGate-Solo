import AppKit
import QuartzCore

// Two slices of an unbounded watercolour field travel past the boat. The
// horizontal coordinate is absolute, including on either side of a handoff.
// Textures are soft at 1 px/pt. Fine paper grain stays on the static drawing.
struct MistField {
    static let span = 32.0, margin = 6.0
    static let window: CGFloat = 1024
    static let size = CGSize(width:1344, height:192)
    // Right-align to the moon when resizing. A panoramic window still
    // needs only two modest sheets, even across multiple Retina displays.
    static func fit(_ width:CGFloat) -> CGAffineTransform {
        CGAffineTransform(a:max(1,width/window),b:0,c:0,d:1,tx:min(0,width-window),ty:0)
    }
    let seed: UInt32
    let near: Bool
    var advance: Int { near ? 208 : 96 }

    // Independent values at a lattice point, without a tile or a frame RNG.
    private func grain(_ x:Int, _ y:Int) -> Double {
        var a = UInt32(truncatingIfNeeded:x) &* 0x9e3779b1
        a = (a &+ seed) ^ (UInt32(truncatingIfNeeded:y) &* 0x85ebca77)
        a = (a ^ (a >> 16)) &* 0x7feb352d
        a = (a ^ (a >> 15)) &* 0x846ca68b
        return Double(a ^ (a >> 16)) / 4294967296.0
    }
    private func smooth(_ v:Double) -> Double { v*v*(3-2*v) }
    private func noise(_ x:Double,_ y:Double) -> Double {
        let ix=Int(floor(x)), iy=Int(floor(y))
        let u=smooth(x-Double(ix)), v=smooth(y-Double(iy))
        let top=grain(ix,iy)*(1-u)+grain(ix+1,iy)*u
        let bottom=grain(ix,iy+1)*(1-u)+grain(ix+1,iy+1)*u
        return top+(bottom-top)*v
    }

    func sheet(_ index:Int, sliding previous:CGImage? = nil) -> CGImage {
        let w=Int(Self.size.width),h=Int(Self.size.height)
        let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,
            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let pixels=context.data!.assumingMemoryBound(to:UInt8.self)
        var first=0
        // Preserve the overlap byte-for-byte. Only expose and paint the new
        // 96 or 208 columns, once per 32 seconds of active display time.
        if let old=previous,let data=old.dataProvider?.data,let bytes=CFDataGetBytePtr(data),
           old.width==w && old.height==h && old.bitsPerPixel==32 {
            first=w-advance
            for row in 0..<h {
                memcpy(pixels+row*w*4,bytes+row*old.bytesPerRow+advance*4,first*4)
            }
        }
        // Broad periwinkle pools under thinner, blue-white torn edges. The
        // folded coordinates give the washes trailing filaments at every scale.
        for i in first..<w {
            let x=Double(i+advance*index)
            let lift=30*(noise(x/99,15)-0.5)+12*(noise(x/39,17)-0.5)
            for j in 0..<h {
                let y=Double(j)+lift
                let r=noise(x/27,y/16+86)
                let v=y+12*(r-0.5)+5*(noise(x/10,y/7+61)-0.5)
                let body=noise(x/(near ? 68:91),v/(near ? 18:37)+25)
                let tendril=noise(x/31,v/(near ? 7:13)+52)
                let fibre=noise(x/12,v/3.8+33)
                let t=0.54*body+0.25*tendril+0.13*r+0.08*fibre
                let veil=smooth(max(0,min(1,(t-(near ? 0.39:0.26))*(near ? 2.25:1.93))))
                let a=veil*(near ? 0.34:0.37)
                let k=(j*w+i)*4
                pixels[k]=UInt8(a*(near ? 182+27*fibre:132+46*tendril))
                pixels[k+1]=UInt8(a*(near ? 209+23*r:149+39*tendril))
                pixels[k+2]=UInt8(a*(near ? 244:235))
                pixels[k+3]=UInt8(a*255)
            }
        }
        return context.makeImage()!
    }

    // Smooth random gusts only perturb a prevailing wind. Adjacent segments
    // use the same time coordinates, preserving position and velocity.
    func pose(_ seconds:Double, index:Int) -> CGAffineTransform {
        let travel=(seconds/Self.span-Double(index))*Double(advance)
        let gust=noise(seconds/6.8,301)-0.5
        let rise=noise(seconds/5.1,308)-0.5
        let stretch=1+0.126*(noise(seconds/8.6,312)-0.5)
        let shear=0.12*(noise(seconds/7.3,327)-0.5)
        let x = -32-travel-gust*(near ? 12:7)-shear*Self.size.height/2
        let y = (1-stretch)*Self.size.height/2+rise*(near ? 11:7)
        return CGAffineTransform(a:1,b:0,c:shear,d:stretch,tx:x,ty:y)
    }
}

// The UI and the standalone sampler share the same two sheets and the same
// trajectories. No video decode, blur pass, display link or animation timer.
struct MistBank {
    let field: MistField
    private(set) var page = 0
    private(set) var image: CGImage
    init(_ seed: UInt32, near: Bool) {
        field=MistField(seed:seed,near:near)
        image=field.sheet(0)
    }
    mutating func advance(to seconds:Double) {
        let index=Int(seconds/MistField.span)
        if index != page {
            image=field.sheet(index,sliding:index==page+1 ? image:nil)
            page=index
        }
    }
    func draw(_ seconds:Double,in bounds:CGRect) {
        let c=NSGraphicsContext.current!.cgContext
        c.saveGState()
        c.clip(to:bounds)
        c.translateBy(x:bounds.minX,y:bounds.midY-MistField.size.height/2)
        c.concatenate(MistField.fit(bounds.width))
        c.concatenate(field.pose(seconds,index:page))
        c.translateBy(x:0,y:MistField.size.height)
        c.scaleBy(x:1,y:-1)
        c.draw(image,in:CGRect(origin:.zero,size:MistField.size))
        c.restoreGState()
    }
}

final class MistWindow:NSView {
    override var isFlipped: Bool {true}
    private let carrier=CALayer()
    private let planes=[CALayer(),CALayer()]
    private var banks=[MistBank(.random(in:0 ... .max),near:false),MistBank(.random(in:0 ... .max),near:true)]
    private var origin: CFTimeInterval?
    private var coveredAt: CFTimeInterval?
    private var frozen = 0.0
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        layer?.masksToBounds=true
        layer?.cornerRadius=15
        carrier.anchorPoint = .zero
        carrier.bounds=CGRect(origin:.zero,size:MistField.size)
        layer?.addSublayer(carrier)
        for i in planes.indices {
            let plane=planes[i]
            plane.bounds=CGRect(origin:.zero,size:MistField.size)
            plane.anchorPoint = .zero
            plane.contents=banks[i].image
            plane.setAffineTransform(banks[i].field.pose(0,index:0))
            carrier.addSublayer(plane)
        }
    }
    required init?(coder:NSCoder){fatalError()}
    override func hitTest(_ point:NSPoint) -> NSView? {nil}
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        carrier.setAffineTransform(MistField.fit(bounds.width))
        for p in planes {p.position=CGPoint(x:0,y:bounds.midY-MistField.size.height/2)}
        CATransaction.commit()
    }
    // Reuse the panel's existing status tick. The compositor has six extra
    // seconds of matching imagery in case a tick arrives late during resize.
    func flow(at now:CFTimeInterval) {
        let start=origin ?? ((coveredAt ?? now)-frozen)
        coveredAt=nil
        let seconds=now-start
        if origin != nil && seconds < Double(banks[0].page+1)*MistField.span {return}
        origin=start
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in planes.indices {
            banks[i].advance(to:seconds)
            let plane=planes[i], bank=banks[i]
            plane.contents=bank.image
            let track=CAKeyframeAnimation(keyPath:"transform")
            let begin=Double(bank.page)*MistField.span
            let count=Int((MistField.span+MistField.margin)*2)
            let keys=(0...count).map { k -> NSValue in
                let affine=bank.field.pose(begin+Double(k)/2,index:bank.page)
                return NSValue(caTransform3D:CATransform3DMakeAffineTransform(affine))
            }
            track.values=keys
            track.calculationMode = .linear
            track.beginTime=plane.convertTime(start+begin,from:nil)
            track.duration=MistField.span+MistField.margin
            track.preferredFrameRateRange=CAFrameRateRange(minimum:15,maximum:30,preferred:30)
            track.timingFunction=CAMediaTimingFunction(name:.linear)
            plane.transform=keys.last!.caTransform3DValue
            plane.add(track,forKey:"mist")
        }
        CATransaction.commit()
    }
    func pause(at now:CFTimeInterval,continuing:Bool=false) {
        if !continuing {coveredAt=nil}
        guard let start=origin else{return}
        if continuing {coveredAt=now}
        frozen=min(now-start,Double(banks[0].page+1)*MistField.span+MistField.margin)
        origin=nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in planes.indices {
            let p=planes[i]
            p.setAffineTransform(banks[i].field.pose(frozen,index:banks[i].page))
            p.removeAnimation(forKey:"mist")
        }
        CATransaction.commit()
    }
    #if PANEL_TESTS
    var tracks:[CAKeyframeAnimation] {planes.compactMap{$0.animation(forKey:"mist") as? CAKeyframeAnimation}}
    var sheetNumber:Int {banks[1].page}
    var offset:CGFloat? {planes.last?.presentation()?.transform.m41}
    var stripAdvance:CGFloat {CGFloat(banks[1].field.advance)}
    var attached:Bool {carrier.superlayer === layer && planes.allSatisfy{$0.superlayer === carrier && $0.contents != nil}}
    var elapsed:Double {origin.map{CACurrentMediaTime()-$0} ?? frozen}
    // cacheDisplay traverses NSViews only. Include the two raw sublayers in
    // exported test stills without rasterizing them on the live display.
    override func draw(_ rect:NSRect) {
        if NSGraphicsContext.current?.isDrawingToScreen == false {
            let clip=NSBezierPath(roundedRect:bounds,xRadius:15,yRadius:15)
            clip.addClip()
            for bank in banks {bank.draw(elapsed,in:bounds)}
        }
    }
    #endif
}
