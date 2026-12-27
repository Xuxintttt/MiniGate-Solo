import AppKit

// Original drawing for MiniGate Solo. The 1024-unit sheet is drawn from the
// upper left. No application state or photographic resources are needed.
private func color(_ rgb: Int, _ opacity: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(rgb >> 16) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: opacity)
}

private func p(_ x: CGFloat, _ y: CGFloat, _ segments: [CGFloat]...) -> CGPath {
    let shape = CGMutablePath()
    shape.move(to: CGPoint(x: x, y: y))
    for s in segments {
        if s.count == 2 {
            shape.addLine(to: CGPoint(x: s[0], y: s[1]))
        } else {
            precondition(s.count == 6)
            shape.addCurve(to: CGPoint(x: s[4], y: s[5]),
                           control1: CGPoint(x: s[0], y: s[1]),
                           control2: CGPoint(x: s[2], y: s[3]))
        }
    }
    return shape
}

final class Pigment {
    let c: CGContext
    let size: Int
    var fine: Bool { size >= 128 }
    var miniature: Bool { size <= 32 }
    private var seed: UInt32 = 3707

    init(_ size: Int) {
        self.size = size
        c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                      bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                          CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = CGFloat(size) / 1024
        c.translateBy(x: 0, y: CGFloat(size))
        c.scaleBy(x: scale, y: -scale)
        c.setLineCap(.round)
        c.setLineJoin(.round)
    }
    private func random() -> CGFloat {
        seed = seed &* 1664525 &+ 1013904223
        return CGFloat(seed >> 8) / 16777216
    }
    private func fill(_ path: CGPath, _ rgb: Int, _ opacity: CGFloat = 1) {
        c.setFillColor(color(rgb, opacity))
        c.addPath(path)
        c.fillPath()
    }
    private func line(_ path: CGPath, _ rgb: Int, _ width: CGFloat, _ opacity: CGFloat = 1) {
        c.setStrokeColor(color(rgb, opacity))
        c.setLineWidth(width)
        c.addPath(path)
        c.strokePath()
    }
    private func wash(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                      _ rgb: Int, _ opacity: CGFloat) {
        let colors = [color(rgb, opacity),color(rgb, 0)] as CFArray
        let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: colors, locations: nil)!
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.scaleBy(x: w, y: h)
        c.drawRadialGradient(fade, startCenter: .zero, startRadius: 0,
                             endCenter: .zero, endRadius: 1, options: [])
        c.restoreGState()
    }
    // Each wash has a defined silhouette and a diffused, slightly displaced
    // edge. The static icon and the five transparent launch planes share ink.
    private func veil(_ path:CGPath, _ stops:[Int], _ a:CGPoint, _ b:CGPoint,
                      _ opacity:CGFloat, _ bloom:CGFloat) {
        c.saveGState()
        defer { c.restoreGState() }
        if !miniature && bloom > 0 {
            c.saveGState()
            c.setShadow(offset:.zero,blur:bloom * CGFloat(size) / 1024,
                        color:color(stops[0],0.74))
            fill(path,stops[0],0.46)
            c.restoreGState()
        }
        c.addPath(path)
        c.clip()
        let ramp=CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB)!,
                            colors:stops.map{color($0,opacity)} as CFArray,locations:nil)!
        c.drawLinearGradient(ramp,start:a,end:b,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        if fine {
            for i in 0..<136 {
                let x=160+random()*708,y=166+random()*690
                wash(x,y,44+random()*121,40+random()*102,i%2==0 ? 0xFFFCED : stops.last!,random()*0.14)
            }
        }
    }
    private func paint() {
        let frame=CGPath(roundedRect:CGRect(x:64,y:64,width:896,height:896),
                         cornerWidth:206,cornerHeight:206,transform:nil)
        c.addPath(frame)
        c.clip()
        fill(frame,0x17193D)
        wash(303,232,736,630,0x464B97,0.93)
        wash(802,794,659,698,0x25266B,0.92)
        wash(546,558,416,455,0xAF75E8,0.70)
        if fine {
            for i in 0..<170 {
                wash(random()*960,random()*960,34+random()*194,36+random()*145,
                     i%2==0 ? 0x6D72CC:0x0D1647,0.04+random()*0.14)
            }
        }
        // Keep the exchanged colours of the opening's last compact pose.
        for i in 0..<5 { layer(i,swapped:i<4) }
        if fine { line(frame,0xC4D4FF,5,0.34) }
    }
    private func layer(_ i:Int, swapped:Bool=false) {
        switch i {
        case 0:
            let lilac=p(206,562,[156,424,242,300,380,306],
                        [502,314,487,180,656,199],[780,213,832,349,785,447],
                        [750,522,828,572,791,665],[733,815,606,746,517,791],
                        [366,870,280,770,287,701],[292,643,234,644,206,562])
            veil(lilac,swapped ? [0xFFAD72,0xFF7D9E,0xFFA49A,0xD56392]:[0x8985FD,0xB19AFF,0xEA9AC6,0x9256DB],
                 CGPoint(x:466,y:213),CGPoint(x:524,y:811),0.94,65)
        case 1:
            let azure=p(312,689,[296,610,365,556,458,543],[598,524,500,411,643,351],
                        [803,283,929,520,802,618],[729,675,775,690,694,771],
                        [593,870,517,782,426,790],[357,797,324,751,312,689])
            veil(azure,swapped ? [0xFFEF9B,0xFFBD64,0xFD736D,0xF06797]:[0x91E4FF,0x76BCFF,0x7762F0,0x6B62DD],
                 CGPoint(x:702,y:362),CGPoint(x:528,y:798),0.91,47)
        case 2:
            let coral=p(167,537,[159,446,229,400,284,376],[365,342,325,212,451,212],
                        [559,212,602,313,588,379],[566,477,715,473,703,587],
                        [693,696,570,668,515,731],[416,845,300,794,272,694],
                        [256,630,174,625,167,537])
            veil(coral,swapped ? [0x9CEEFF,0x78CFFF,0x88ABFF,0xA48AFA]:[0xFFA570,0xFF7881,0xEE639D,0xAE73ED],
                 CGPoint(x:327,y:290),CGPoint(x:539,y:776),0.83,46)
        case 3:
            let core=p(242,516,[235,436,314,403,381,408],[454,415,455,301,559,302],
                       [651,303,695,377,683,447],[674,512,759,555,724,622],
                       [679,708,587,644,520,684],[441,731,357,708,344,634],
                       [335,586,249,606,242,516])
            veil(core,swapped ? [0xA198FF,0xDAB2FF,0xE596D9,0xFFAB90]:[0xFFE0A6,0xFFDA72,0xFF9573,0xFF829C],
                 CGPoint(x:471,y:350),CGPoint(x:616,y:677),0.94,55)
        case 4:
            let milk=p(341,526,[337,456,405,478,449,440],
                       [493,402,526,383,572,385],[645,386,674,478,588,511],
                       [512,540,561,628,449,621],[379,617,343,574,341,526])
            if fine {
                // Feather only the inside edge like a brush meeting wet paper.
                for i in 0..<20 {
                    let a = CGFloat(i) * 2.4
                    c.saveGState()
                    c.translateBy(x:sin(a)*CGFloat(i)*1.83, y:cos(a)*CGFloat(i)*1.93)
                    fill(milk,0xFFF7C2,0.075)
                    c.restoreGState()
                }
            }
            veil(milk,[0xFFFBE7,0xFFFAD6,0xFFE27F],CGPoint(x:601,y:419),
                 CGPoint(x:404,y:607),fine ? 0.34 : 0.88,0)
            wash(522,474,193,184,0xFFFDF5,0.86)
            wash(421,534,232,183,0xFFFBDA,0.56)
            wash(691,588,196,198,0xFD9D9D,0.33)
        default: preconditionFailure("unknown wash")
        }
    }
    func launchPlate(_ i:Int, swapped:Bool=false) -> CGImage {
        layer(i,swapped:swapped)
        grain()
        return c.makeImage()!
    }
    // The paper tooth, scattered pigment and light holes are deterministic.
    // Leave half-transparent pixels at the outside edge untouched.
    private func grain() {
        c.flush()
        let rgba = c.data!.assumingMemoryBound(to: UInt8.self)
        var fiber: UInt32 = 731
        for i in stride(from: 0, to: size * size * 4, by: 4) where rgba[i+3] == 255 {
            fiber = fiber &* 1664525 &+ 1013904223
            let value = Int(fiber >> 24)
            let delta = value > 252 ? 30 : value/10 - 12
            for j in i..<(i+3) {
                rgba[j] = UInt8(clamping: Int(rgba[j]) + delta)
            }
        }
    }
    func render() -> NSBitmapImageRep {
        paint()
        if fine { grain() }
        return NSBitmapImageRep(cgImage: c.makeImage()!)
    }
}

#if BUILD_ICON
@main struct IconBuilder {
    static func main() throws {
        let directory = URL(fileURLWithPath: "Badge.iconset")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for density in [1, 2] {
                let suffix = density == 1 ? "" : "@2x"
                let name = "icon_\(points)x\(points)\(suffix).png"
                let image = Pigment(points * density).render()
                try image.representation(using: .png, properties: [:])!
                    .write(to: directory.appendingPathComponent(name))
            }
        }
    }
}
#endif
