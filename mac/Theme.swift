import AppKit
import QuartzCore

// All UI measurements are points. Keep ink contours on fractional coordinates
// so AppKit can rasterize them at the backing scale of each display.
func pigment(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}
let ink = pigment(0x222442), gray = pigment(0x56586E), sea = pigment(0x245399)
let violet = pigment(0x453C96), amber = pigment(0x995010)
let gold = pigment(0xF8C44F), redClay = pigment(0xC03641), violetBlue = pigment(0x4456A6)
let sheet = pigment(0xFFFCF3), paper = pigment(0xF8F4E8), thread = pigment(0xD8D0BE)

// Captions and vehicles alternate vertically inside the same 154 pt print.
enum RouteLayout {
    static let enlargement: CGFloat = 1.4
    static func sky(_ height: CGFloat) -> CGFloat {
        min(208,154 + (height-300)*0.56).rounded()
    }
    static func split(_ height: CGFloat) -> CGFloat { sky(height) }
    static func actorScale(_ sky: CGFloat) -> CGFloat {
        sky * 1.45/154
    }
    static func centers(_ w: CGFloat) -> [CGFloat] { [w*0.12,w*0.5,w*0.88] }
    static func altitude(_ i: Int, _ h: CGFloat) -> CGFloat {
        h * [0.605,0.406,0.582][i]
    }
    static func label(_ i: Int, width w: CGFloat, height h: CGFloat) -> CGPoint {
        let side = min(w*0.242,w*0.12+98)
        return CGPoint(x:[side,w*0.5,w-side][i].rounded(),y:i == 1 ? h-29:32)
    }
}

enum GateMode {
    case direct, verified, waiting, locked, restoring, conflict
    var accent: NSColor {
        switch self {
        case .direct: return sea
        case .verified: return violet
        case .locked, .conflict: return redClay
        case .waiting, .restoring: return amber
        }
    }
    var wash: NSColor {
        switch self {
        case .direct: return pigment(0xDFEEF7)
        case .verified: return pigment(0xE7DFFC)
        case .locked, .conflict: return pigment(0xFCE2D9)
        case .waiting, .restoring: return pigment(0xFFF0BF)
        }
    }
}

// Stable, small tile. No per-frame RNG or photo textures.
private let fiber: NSColor = {
    let n = 192
    let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied,
        bytesPerRow: n*4, bitsPerPixel: 32)!
    let bytes = b.bitmapData!
    var seed: UInt32 = 7119
    for y in 0..<n {
        for x in 0..<n {
            seed = seed &* 1664525 &+ 1013904223
            let i = 4*(y*n+x), value = Int(seed >> 24)
            let white = value > 125
            bytes[i] = white ? 255 : 47
            bytes[i+1] = white ? 252 : 39
            bytes[i+2] = white ? 238 : 67
            bytes[i+3] = UInt8(abs(value-125)/2 + ((x + 2*y) % 7 == 1 ? 30 : 0))
        }
    }
    let im = NSImage(size: NSSize(width: n, height: n))
    im.addRepresentation(b)
    return NSColor(patternImage: im)
}()
func paperGrain(_ rect: NSRect, _ opacity: CGFloat) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.saveGState()
    c.setAlpha(opacity)
    fiber.setFill()
    rect.fill()
    c.restoreGState()
}

@discardableResult
func trace(_ color: NSColor, _ width: CGFloat, _ x: CGFloat, _ y: CGFloat, _ steps: [CGFloat]...) -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: NSPoint(x:x,y:y))
    for s in steps {
        if s.count == 2 { p.line(to: NSPoint(x:s[0],y:s[1])) }
        else { p.curve(to: NSPoint(x:s[4],y:s[5]), controlPoint1: NSPoint(x:s[0],y:s[1]), controlPoint2: NSPoint(x:s[2],y:s[3])) }
    }
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    if width > 0 { p.lineWidth = width; color.setStroke(); p.stroke() }
    else { p.close(); color.setFill(); p.fill() }
    return p
}
func dot(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ ry: CGFloat? = nil) {
    color.setFill()
    NSBezierPath(ovalIn: NSRect(x:x-r, y:y-(ry ?? r), width:2*r, height:2*(ry ?? r))).fill()
}
func spark(_ color:NSColor, _ x:CGFloat, _ y:CGFloat, _ r:CGFloat) {
    trace(color,0,x-r,y,[x-r*0.2,y-r*0.25],[x+0.35,y-r*1.22],[x+r*0.25,y-r*0.24],
          [x+r*0.96,y+0.3],[x+r*0.18,y+r*0.2],[x,y+r*1.12],[x-r*0.28,y+r*0.21])
}
func rounded(_ rect:NSRect, _ radius:CGFloat, _ color:NSColor, _ border:NSColor? = nil, _ width:CGFloat = 1) {
    let p=NSBezierPath(roundedRect:rect,xRadius:radius,yRadius:radius)
    color.setFill(); p.fill()
    if let border=border { border.setStroke(); p.lineWidth=width; p.stroke() }
}
func onCanvas(_ x:CGFloat,_ y:CGFloat,_ scale:CGFloat = 1,_ block:()->Void) {
    NSGraphicsContext.saveGraphicsState()
    let cg = NSGraphicsContext.current!.cgContext
    cg.translateBy(x:x,y:y);cg.scaleBy(x:scale,y:scale)
    block()
    NSGraphicsContext.restoreGraphicsState()
}

// Hand lettering for display copy. The bearings are fixed for a word, so
// updating the numbers elsewhere never reshuffles letters or their baseline.
struct StoryWord {
    static func font(_ size:CGFloat) -> NSFont {
        NSFont(name:"HannotateSC-W7",size:size) ?? NSFont(name:"STYuanti-SC-Bold",size:size)
            ?? NSFont.systemFont(ofSize:size,weight:.semibold)
    }
    private let letters:[NSAttributedString]
    private let size, tracking:CGFloat
    let width:CGFloat
    init(_ title:String, size:CGFloat, color:NSColor, accent:NSColor?=nil, emphasis:Range<Int> = 0..<2) {
        self.size=size
        let font=Self.font(size)
        let words=title.enumerated().map { i,c in
            NSAttributedString(string:String(c),attributes:[
                .font:font,.foregroundColor:emphasis.contains(i) ? accent ?? color:color])
        }
        letters=words
        tracking=size*0.025
        width=words.reduce(CGFloat.zero){$0+$1.size().width}+tracking*CGFloat(max(0,words.count-1))
    }
    func draw(x:CGFloat,y:CGFloat,offset:Int=0) {
        let tilt:[CGFloat]=[-0.082,0.058,-0.031,0.075,-0.057,0.016,-0.059,0.042]
        let lift:[CGFloat]=[0.022,-0.056,0.009,-0.022,0.045,-0.036,0.028,-0.05]
        var left=x
        for (i,glyph) in letters.enumerated() {
            let index=(i+offset)%tilt.count
            let s=glyph.size()
            let amount:CGFloat=s.width<size*0.85 ? 0.64:1
            onCanvas(left+s.width/2,y+size*lift[index]*amount) {
                NSGraphicsContext.current?.cgContext.rotate(by:tilt[index]*amount)
                glyph.draw(at:NSPoint(x:-s.width/2,y:-s.height/2))
            }
            left += s.width+tracking
        }
    }
}

// Keep a real text field for VoiceOver, the menu bar and layout. Only the
// ink is custom. Limit the hand-lettered treatment to the primary status.
final class StoryHeadline:NSTextField {
    private var word=StoryWord("",size:29,color:sheet)
    override var stringValue:String {
        get {super.stringValue}
        set {
            guard super.stringValue != newValue else{return}
            super.stringValue=newValue
            let count=(newValue.hasSuffix("已连接") || newValue.hasSuffix("未放行")) ? 3:2
            word=StoryWord(newValue,size:29,color:sheet,accent:pigment(0xFFE78A),
                           emphasis:max(0,newValue.count-count)..<newValue.count)
            invalidateIntrinsicContentSize()
            needsDisplay=true
        }
    }
    override var intrinsicContentSize:NSSize {NSSize(width:ceil(word.width)+30,height:36)}
    override func draw(_ rect:NSRect) {
        guard word.width>0 else {super.draw(rect);return}
        let scale=min(1,(bounds.width-3)/word.width)
        guard scale>0 else{return}
        onCanvas(1,bounds.midY,scale) {
            word.draw(x:0,y:0)
            if bounds.width>=word.width+24 {
                spark(pigment(0xFFE575),word.width+12,-6,4.6)
                spark(pigment(0xF799A1),word.width+19,2.6,2.7)
            }
        }
    }
}

final class PaperView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ rect:NSRect) {
        paper.setFill(); rect.fill()
        paperGrain(rect,0.115)
    }
}

// Slightly varied line endings and offsets are intentional. Shared by the
// status well, menu bar and tool strip. All glyphs use a 20-point square.
enum Mark: Int {
    case globe, meter, dns, secure, radio, download, folder, launch, retry, help, waves, list, lock, star, wifi, caution, clock, info, unlocked
    func draw(_ c:NSColor, _ accent:NSColor) {
        func ring(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat) {
            let p=NSBezierPath(ovalIn:NSRect(x:x-r,y:y-r,width:r*2,height:r*2))
            c.setStroke();p.lineWidth=1.65;p.stroke()
        }
        switch self {
        case .globe:
            ring(10,10,8)
            trace(c,1.4,2.5,10,[7,9.2,13,10.6,17.8,10])
            trace(c,1.4,10,2,[5,6,5.8,15,10,18],[14.7,14,14.4,5.3,10,2])
        case .meter:
            trace(c,1.8,2,15,[0,1,20,0,18,15],[15,15])
            trace(accent,2,9.8,12.3,[14,7.2]); dot(c,9.8,12.3,2)
            trace(c,1.5,2.4,15,[5.3,15])
        case .dns:
            for y:CGFloat in [3,11] {
                rounded(NSRect(x:2,y:y,width:16,height:6),2,.clear,c,1.6)
                dot(accent,5.4,y+3,1.2)
                trace(c,1.2,11.5,y+3,[15.3,y+3])
            }
        case .unlocked:
            rounded(NSRect(x:2.4,y:8.5,width:12.8,height:9),2.2,.clear,c,1.8)
            trace(c,1.9,7,8.5,[6,0,16,0,16,6])
            trace(accent,2,8.8,12,[8.8,14.4])
        case .lock, .secure:
            rounded(NSRect(x:3.6,y:8,width:12.8,height:9.5),2.2,.clear,c,1.8)
            trace(c,1.9,6,8,[5.3,0,14.6,0,14,8])
            trace(accent,2,10,12,[10,14.4])
        case .radio:
            dot(accent,10,10,2)
            trace(c,1.65,6.4,6.4,[4.2,8.6,4.4,11.6,6.5,13.6])
            trace(c,1.65,13.6,6.4,[15.8,8.5,15.6,11.6,13.5,13.6])
            trace(c,1.65,4.1,3.6,[0.4,7.3,0.3,12.2,4.2,16.4])
            trace(c,1.65,15.9,3.6,[19.6,7.3,19.7,12.2,15.8,16.4])
        case .download:
            trace(c,1.8,2.4,12.8,[2.5,17],[17.6,17],[17.5,12.9])
            trace(accent,2,10,2.6,[10.2,12.5])
            trace(accent,1.9,6,9,[10,13.3],[14,8.9])
        case .folder:
            trace(c,1.7,2,7,[2,4],[7,3.7],[9,6],[17.9,6],[17.8,16],[2,16.3],[2,7])
            trace(accent,1.4,2,8.8,[17.7,8.6])
        case .launch:
            trace(c,1.75,9,4,[3.1,4.2],[3.2,17],[16.1,16.8],[16,11])
            trace(accent,2,8.7,11.2,[17,2.9],[11.5,3]);trace(accent,2,17,2.9,[17,8.2])
        case .retry:
            trace(c,1.85,16.75,7,[12,-1.4,2,2.9,2.5,10.4],[2.9,18.8,14.7,20.2,17.4,12.6])
            trace(accent,1.9,12.7,7.4,[17.2,7.5],[17.3,2.9])
        case .help:
            ring(10,10,8.1);trace(c,1.74,7.6,7.3,[8.2,4.1,13,4.4,12.6,7.7],[12.4,9.3,10,9.4,10,11.5]);dot(accent,10,14.45,1)
        case .waves:
            for y:CGFloat in [5,10,15] {
                trace(y == 10 ? accent:c,1.8,1.8,y,[8,y-4.5,11.4,y+4.1,18.25,y])
            }
        case .list:
            for y:CGFloat in [4.5,10,15.5] {
                dot(accent,3,y,1.35);trace(c,1.7,7,y,[12,y-0.26,15,y+0.2,17.5,y])
            }
        case .star:
            let p=trace(accent,0,10,1.8,[12.8,7],[18.7,7.7],[14.3,12.1],[15.6,17.9],[10,15.1],[4.5,18],[5.6,12],[1.5,7.9],[7.3,7])
            c.setStroke();p.lineWidth=1.48;p.stroke()
        case .wifi:
            trace(c,2,1.6,7,[6.4,2.4,13.2,2.6,18.3,6.9])
            trace(c,2,4.8,10.2,[7.6,7.3,12.7,7.2,15.3,10.2])
            trace(c,2,7.6,13.2,[9,12.2,11.1,12.1,12.5,13.25]);dot(accent,10,16.4,1.4)
        case .caution:
            trace(c,1.8,10,2,[18.4,16.4],[1.6,16.6],[10,2]);trace(c,1.9,10,7.5,[10,10.6]);dot(accent,10,13.4,1.1)
        case .clock:
            ring(10,10,8);trace(c,1.75,10,5.5,[10,10.3],[13.5,12.5])
        case .info:
            ring(10,10,8);trace(c,1.9,10,9,[10.1,14]);dot(accent,10,6,1.2)
        }
    }
    func image(_ size:CGFloat, _ color:NSColor = ink, _ accent:NSColor = redClay, template:Bool = false) -> NSImage {
        let im = NSImage(size:NSSize(width:size,height:size),flipped:true) { _ in
            onCanvas(0,0,size/20) { self.draw(color,template ? color:accent) }
            return true
        }
        im.isTemplate=template
        return im
    }
}

final class InkButton: NSButton {
    enum Style { case primary, tab, tool, launch, help }
    var style:Style = .tool
    var mark:Mark? { didSet { needsDisplay=true } }
    var fillColor=sea { didSet { if oldValue != fillColor {needsDisplay=true} } }
    var chosen=false { didSet { if oldValue != chosen {needsDisplay=true} } }
    private var hovered=false { didSet {needsDisplay=true} }
    private var tracking:NSTrackingArea?
    override var isEnabled:Bool { didSet {if oldValue != isEnabled {needsDisplay=true}} }
    override var isFlipped:Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old=tracking {removeTrackingArea(old)}
        let t=NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil)
        tracking=t;addTrackingArea(t)
    }
    override func mouseEntered(with event:NSEvent) {hovered=true}
    override func mouseExited(with event:NSEvent) {hovered=false}
    override func drawFocusRingMask() {rounded(bounds.insetBy(dx:2,dy:3),9,.black)}
    override var focusRingMaskBounds:NSRect {bounds}
    override func draw(_ rect:NSRect) {
        let big = style == .primary
        let tab = style == .tab
        let down = isEnabled && isHighlighted
        let hot = isEnabled && hovered
        var r=bounds.insetBy(dx:1.75,dy:big ? 3:2.25)
        r.origin.y += down ? 1.2 : -0.6
        let strong = big || style == .launch || (tab && chosen)
        let sunny = big && isEnabled
        let dark = isEnabled && strong && !sunny
        let color:NSColor = !isEnabled ? pigment(0x807E83) : (dark ? sheet:ink)
        var base = strong ? (big ? fillColor:ink) : sheet
        if !isEnabled {base=pigment(0xEEEBE2)}
        else if down || hot {base = dark ? (base.blended(withFraction:down ? 0.2:0.1,of:down ? .black:.white) ?? base):pigment(0xFFEDBA)}
        let border = !isEnabled ? thread:(strong || hot ? ink:pigment(0xABA698))
        let radius:CGFloat = style == .help ? 18:(big ? 13:8)
        if !down && isEnabled && (strong || hot) {
            rounded(r.offsetBy(dx:0.25,dy:big ? 2.2:1.5),radius,tab ? redClay:ink)
        }
        rounded(r,radius,base,border,big ? 1.85:1)
        if big {
            let clip=NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius)
            NSGraphicsContext.saveGraphicsState()
            clip.addClip();paperGrain(r,0.32)
            trace(sheet.withAlphaComponent(0.34),0.86, r.minX+10,r.minY+3.6,[r.midX,r.minY+2.7,r.maxX-20,r.minY+3.2,r.maxX-14,r.minY+3.1])
            NSGraphicsContext.restoreGraphicsState()
        }
        let font=tab || big ? StoryWord.font(big ? 17:16.5) :
            NSFont.systemFont(ofSize:12.25,weight:strong ? .semibold:.medium)
        let word=NSAttributedString(string:title,attributes:[.font:font,.foregroundColor:color])
        let sz=word.size(), side:CGFloat = style == .help ? 20:(big ? 18:(tab ? 16:14))
        let offset:CGFloat = mark == nil ? 0:side + (title.isEmpty ? 0:(big ? 7:4))
        let x=(bounds.width-sz.width-offset)*0.5
        if let mark=mark {
            onCanvas(x,r.midY-side/2,side/20){mark.draw(color,isEnabled ? (dark ? gold:violetBlue):color)}
        }
        word.draw(at:NSPoint(x:(x+offset).rounded(),y:(r.midY-sz.height*0.5).rounded()))
    }
}

func actionButton(_ title:String,_ target:AnyObject,_ action:Selector,_ mark:Mark,
                  _ width:CGFloat,_ style:InkButton.Style = .tool) -> InkButton {
    let b=InkButton(title:title,target:target,action:action)
    b.isBordered=false;b.style=style;b.mark=mark
    b.setButtonType(.momentaryChange)
    b.focusRingType = .exterior
    b.setAccessibilityLabel(title.isEmpty ? "使用说明":title)
    b.translatesAutoresizingMaskIntoConstraints=false
    b.widthAnchor.constraint(equalToConstant:width).isActive=true
    b.heightAnchor.constraint(equalToConstant:style == .primary ? 48:(style == .tab ? 35:32)).isActive=true
    return b
}

// Supersampled transparent backing for small native illustrations.
func plate(_ rect: CGRect, scale: CGFloat = 2, draw: () -> Void) -> CGImage {
    let w = Int(ceil(rect.width*scale)), h = Int(ceil(rect.height*scale))
    let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:4*w,
                            space:CGColorSpace(name:CGColorSpace.sRGB)!,
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext:context,flipped:true)
    context.translateBy(x:0,y:CGFloat(h))
    context.scaleBy(x:CGFloat(w)/rect.width,y:-CGFloat(h)/rect.height)
    context.translateBy(x:-rect.minX,y:-rect.minY)
    draw()
    return context.makeImage()!
}

