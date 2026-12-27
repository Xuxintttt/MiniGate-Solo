import AppKit
import Darwin
import QuartzCore

// Local Bézier strokes, in points. The glyphs share one top-left coordinate
// system, so their outlines remain crisp at either Retina backing scale.
struct BrushLine {
    private let path = NSBezierPath()
    init(_ x: CGFloat, _ y: CGFloat) { path.move(to: NSPoint(x: x, y: y)) }
    func l(_ x: CGFloat, _ y: CGFloat) -> Self {
        path.line(to: NSPoint(x: x, y: y))
        return self
    }
    func c(_ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat, _ x: CGFloat, _ y: CGFloat) -> Self {
        path.curve(to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: ax, y: ay), controlPoint2: NSPoint(x: bx, y: by))
        return self
    }
    func draw(_ edge: NSColor, _ width: CGFloat, dash: [CGFloat] = [], fill: NSColor? = nil) {
        if let fill = fill {
            path.close()
            fill.setFill()
            path.fill()
        }
        if !dash.isEmpty { path.setLineDash(dash, count: dash.count, phase: 0) }
        path.lineWidth = width
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        edge.setStroke()
        path.stroke()
    }
}

struct NetworkArt {
    // Indigo pencil, a thin wash of colour and the cream of the paper.
    let pencil = pigment(0x262344), cream = pigment(0xFFF8DE)
    let pink = pigment(0xED91B1), apricot = pigment(0xFFBD82)
    let plum = pigment(0x8A447F), blue = pigment(0xABD6FB)
    let gold = pigment(0xFFDC4F), coral = pigment(0xCD4641)

    // An uneven strip painted behind the three small vessels. Seeded shapes
    // keep the flecks in the same places when the byte counters tick.
    func skyOutline(width w: CGFloat, height h: CGFloat, paint: NSColor) -> NSBezierPath {
        trace(paint, 0, 14, 9,
            [w*0.1, 1, w*0.19, 8, w*0.33, 5], [w*0.36, 6.3],
            [w*0.5, 0, w*0.6, 8, w*0.73, 4], [w*0.82, 7],
            [w*0.89, 5, w*0.96, 4, w-16, 9], [w-13, h*0.28],
            [w-16, h*0.4], [w-12, h*0.6], [w-16, h-6],
            [w*0.84, h+1, w*0.76, h-9, w*0.67, h-3], [w*0.61, h-4],
            [w*0.46, h+3, w*0.35, h-9, w*0.24, h-4],
            [w*0.11, h-2], [w*0.075, h-6, 35, h+1, 13, h-8],
            [16, h*0.64], [12, h*0.4], [15, h*0.27])
    }

    // The moving print uses the very same random sequence and separates
    // strokes and flecks into transparent plates. The idle print stays flat.
    func sky(width w: CGFloat, height h: CGFloat, plate: Int? = nil) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if plate == nil { skyOutline(width:w,height:h,paint:pigment(0xD4DFFA)).addClip() }
        var seed: UInt32 = 671
        func fleck() -> CGFloat {
            seed = seed &* 1664525 &+ 1013904223
            return CGFloat(seed >> 16) / 65535
        }
        let washes = [pigment(0xFFFFFF), pigment(0xF8F0FB), pigment(0x6686C4), pigment(0x8DA1D6)]
        for i in 0..<85 {
            let x = w * fleck() - 44, y = h * fleck()
            let reach = 35 + fleck() * 170
            let end = y + (fleck()-0.5) * 52
            let paint = washes[i % washes.count].withAlphaComponent(0.11 + fleck()*0.17)
            let thick = 6 + fleck()*31, thin = 1 + fleck()*2
            if let plate = plate, plate != i % 3 { continue }
            trace(paint, thick, x, y, [x+reach*0.4, y-4, x+reach*0.68, end-3, x+reach, end])
            trace(paint, thin, x+6, y-9, [x+reach*0.85, end-11])
        }
        let confetti = [cream, gold, pigment(0xE5805C), blue, pigment(0xA66E9E), pigment(0x788CC2)]
        for i in 0..<94 {
            let x = 21 + (w-42) * fleck(), y = 8 + (h-14)*fleck()
            let r = 0.76 + fleck()*1.9
            if let plate = plate, plate != 3 + i % 3 { continue }
            let tone = confetti[i % confetti.count]
            if i % 8 == 0 { spark(tone, x, y, r + 1.8) }
            else {
                dot(tone.withAlphaComponent(0.19), x-0.3, y+0.4, r+1.1)
                trace(tone, 0, x-r, y-r*0.4, [x+r*0.4, y-r], [x+r, y+r*0.4], [x-r*0.6, y+r])
            }
        }
        if plate == nil { paperGrain(NSRect(x: 0, y: 0, width: w, height: h), 0.39) }
    }

    func roads(_ xs: [CGFloat], height: CGFloat, active: [Bool], flowing: Bool = false) {
        let scale = RouteLayout.actorScale(height)
        for i in 0...1 {
            let a = xs[i] + 23 * scale
            // Tuck the paint under the different hull shapes but keep the
            // arrows outside their full swing, including the largest window.
            let b = xs[i+1] - (i == 0 ? 23 : 14) * scale
            if flowing && active[i] { continue }
            let y = RouteLayout.altitude(i,height)
            let dy = RouteLayout.altitude(i+1,height)-y
            onCanvas(a,y+3) {
                NSGraphicsContext.current?.cgContext.rotate(by:atan2(dy,b-a))
                road(from:0,to:hypot(b-a,dy),y:0,bend:(i == 0 ? 21 : -24)*scale,
                     inset:14*scale+5,active:active[i])
            }
        }
    }

    private func road(from a: CGFloat, to b: CGFloat, y: CGFloat, bend: CGFloat, inset: CGFloat, active: Bool) {
        let d = b - a
        let wash = BrushLine(a, y-6).c(a+d*0.33, y+bend-7, b-d*0.39, y-bend-5, b, y-3)
            .l(b+3, y+6).c(b-d*0.3, y-bend+11, a+d*0.31, y+bend+7, a, y+6)
        let tone = active ? apricot : pigment(0xA27458)
        wash.draw(tone.withAlphaComponent(active ? 0.58 : 0.09), 1.3,
                  fill: tone.withAlphaComponent(active ? 0.92 : 0.16))
        let stroke = BrushLine(a, y).c(a+d*0.3, y+bend, b-d*0.36, y-bend, b, y)
        stroke.draw(active ? cream : pigment(0x77698A), 1.6, dash: active ? [] : [2, 7])
        if active {
            let t = max(0.62,1-inset/max(1,d))
            let tip = a + d*t*(0.9+0.12*t-0.02*t*t)
            let base = y + 3*bend*t*(1-t)*(1-2*t)
            onCanvas(tip,base) {
                let tangent = atan2(3*bend*(1-6*t+6*t*t),d*(0.9+0.24*t-0.06*t*t))
                NSGraphicsContext.current?.cgContext.rotate(by:tangent)
                BrushLine(-8,-6).l(0,0).l(-9,6).draw(pencil,2.2)
            }
            spark(cream, a+d*0.55, y-2, 4)
        }
        spark(gold, a+d*0.36, y-15, 4.8)
        dot(pink, a+d*0.73, y+14, 2.5, 2.1)
    }

    // The faces are drawn at a six-point radius, including a fringe,
    // two pencil dots and a little crescent of vermilion.
    func braid(left:Bool) {
        if left {
            BrushLine(-5,-2).c(-9,-4,-11,6,-8,6).c(-6,6,-6,2,-5,-2).draw(pencil, 1, fill: pencil)
            dot(coral, -6.5,-1,1.4)
        } else {
            BrushLine(5,-1).c(10,-4,10,6,8,5).c(6,5,6,1,5,-1).draw(pencil, 1, fill: pencil)
            dot(coral, 6.1,-1.6,1.4)
        }
    }
    func head(braids: Bool, face: Bool = true) {
        if braids {braid(left:true);braid(left:false)}
        BrushLine(-5.9,-1).c(-5,-8,5,-8,6,-1).c(6.6,3,3.5,6,0.2,6)
            .c(-4,5,-6.5,3,-5.9,-1).draw(pencil, 1.1, fill: pigment(0xFFE4CA))
        BrushLine(-6,-0.3).c(-6,-9,5.4,-8,6,-1.4).l(2,-2.5).l(1.4,-1.2)
            .l(-1.4,-2.8).l(-2,-2).l(-3.8,-2.6).draw(pencil, 1, fill: pencil)
        trace(pigment(0x766381), 0.9, -3,-3.8, [-2,-4.8,0,-5.2,1,-5])
        if face { eyes() }
        dot(pink,-3.9,2.1,1,0.68)
        dot(pink,4,2,0.87,0.64)
        if face { smile() }
    }

    func eyes() {
        dot(pencil,-2,0.7,0.81,1.04)
        dot(pencil,2.4,0.6,0.82,1)
    }
    func smile() {
        BrushLine(-1.5,3).c(-0.4,4.1,1.4,3.6,2,2.9).draw(pigment(0xAB3B3F), 1)
    }
    func saucer(crew: Bool = true) {
        NSGraphicsContext.current?.cgContext.rotate(by: -0.22)
        BrushLine(-19,1).c(-18,-28,15,-30,20,1).draw(pencil, 1.8, fill: pigment(0xF5EFFB))
        BrushLine(-16,-7).c(-13,-16,0,-23,9,-15).draw(.white, 1.8)
        BrushLine(-10,6).l(-8,-2).c(-3,-5,4,-5,9,-2).l(11,5).draw(pencil, 1.1, fill: pink)
        if crew { onCanvas(1,-9,1.26) { head(braids: true) } }
        BrushLine(-30,11).c(-35,1,-23,-1,-11,0).c(3,0,31,-3,32,8)
            .c(33,17,15,19,-2,18).c(-16,18,-27,17,-30,11).draw(pencil, 1.9, fill: blue)
        trace(pigment(0x7795D9), 0, -27,12, [-13,16,17,14,30,9], [25,18,-12,21,-27,12])
        trace(cream, 1.6, -24,5, [-20,3,-9,3,-1,3])
        for x: CGFloat in [-17,-6,6,17] {
            dot(pigment(0x496097), x,9,2.5,2.4)
            dot(x == -6 ? apricot : cream, x+0.3,8.8,1.64)
        }
        trace(cream, 1.35, -18,21, [-23,23])
        trace(apricot, 1.6, -7,22, [-13,26])
    }

    func arm() {
        let arm = BrushLine(4,10).c(8,8,10,6,11,3)
        arm.draw(pencil, 4)
        arm.draw(cream, 2.1)
        dot(pencil,11.4,2.4,2.2,2.5)
        dot(cream,11.4,2.4,1.2,1.6)
        trace(cream, 1.2, 10.5,2, [10,-0.8])
        trace(cream, 1.3, 12,2, [13,-0.5])
    }
    func sailor(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, shirt: NSColor, braids: Bool, crew: Bool) {
        onCanvas(x,y,s) {
            if crew {
                for sign: CGFloat in [-1, 1] {
                    onCanvas(0,0) {
                        NSGraphicsContext.current?.cgContext.scaleBy(x:sign,y:1)
                        arm()
                    }
                }
            }
            BrushLine(-6,20).l(-5.6,8).c(-5,4,3,4,5.4,6).l(6.4,20)
                .draw(pencil, 1.2, fill: shirt)
            trace(cream.withAlphaComponent(0.45), 1.6, -3,10, [-2,14])
            if crew { head(braids: braids) }
        }
    }

    func moon(crew: Bool = true) {
        sailor(-18,-11,0.78,shirt: blue,braids: false,crew:crew)
        sailor(18,-10,0.81,shirt: apricot,braids: false,crew:crew)
        sailor(0,-17,1.18,shirt: pink,braids: true,crew:crew)
        hull()
    }
    func hull() {
        BrushLine(-37,-8).c(-22,2,10,14,37,-5).c(34,10,19,26,2,25)
            .c(-22,25,-34,11,-37,-8).draw(pencil, 1.7, fill: gold)
        trace(pigment(0xFFEB75), 0, -31,-0.5, [-9,9,16,12,32,1],
              [22,24,-11,34,-31,-0.5])
        trace(cream.withAlphaComponent(0.72), 3, -18,12, [-11,19,6,23,16,16])
        trace(cream.withAlphaComponent(0.79), 1.6, -22,12, [-13,20,1,24,8,21])
        trace(apricot, 1.9, 20,12, [26,6])
    }

    func starship(crew: Bool = true) {
        NSGraphicsContext.current?.cgContext.rotate(by: 0.2)
        BrushLine(-5,-23).c(0,-33,3,-29,7,-22).l(12,-11)
            .c(23,-10,36,-13,27,-3).l(16,8)
            .c(17,18,23,31,12,25).l(-1,18)
            .c(-11,23,-25,32,-21,19).l(-17,5)
            .c(-24,-3,-38,-14,-24,-13).l(-11,-12)
            .draw(pencil, 1.8, fill: pigment(0xD2AFE1))
        trace(pigment(0xB783BA), 0, -17,18, [-3,12], [17,17], [16,26], [-1,17], [-18,24])
        trace(pigment(0xF2DAF5), 2.1, -23,-10, [-8,-9], [-4,-17])
        trace(cream, 1.5, 12,-7, [23,-8])
        BrushLine(-16,10).l(-0.4,-18).l(16.5,11).draw(plum, 1.5, fill: gold)
        let glass = trace(cream, 0, -12.8,8, [-0.4,-13.2], [13.1,8.6])
        glass.addClip()
        trace(pink, 0, -7,10, [-4,2,4,3,7,10])
        if crew { onCanvas(0,0.5,0.93) { head(braids: false) } }
    }

    func stateStar(_ x: CGFloat, _ y: CGFloat, verified: Bool) {
        onCanvas(x,y) {
            let edge = pigment(0x354084)
            BrushLine(-0.2,-7.8).l(2.5,-2.6).l(8,-1.8).l(3.9,2)
                .l(4.7,7.5).l(0,4.8).l(-5.2,7).l(-4,1.5).l(-8.1,-2.2)
                .l(-2.6,-2.9).draw(edge, 1.45, fill: verified ? edge : paper)
        }
    }
}

// Keep the sampling window independent of the gateway. It is possible to
// receive local packets while the gateway blocks the Internet.
struct InterfaceTraffic {
    struct Counter {
        let received: UInt64
        let sent: UInt64
    }
    struct Sample {
        let start, end: TimeInterval
        let down, up: Double
    }

    private(set) var samples: [Sample] = []
    private(set) var counters: [String: Counter] = [:]
    private var lastUptime: TimeInterval?
    private var lastWall: TimeInterval = 0

    static func read() -> [String: Counter] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [:] }
        defer { freeifaddrs(first) }
        var numbered = Set<String>()
        var links: [String: Counter] = [:]
        var cursor = list
        while let item = cursor {
            let row = item.pointee
            cursor = row.ifa_next
            let flags = row.ifa_flags
            guard flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_RUNNING) != 0,
                  flags & UInt32(IFF_LOOPBACK) == 0, let address = row.ifa_addr else { continue }
            let name = String(cString: row.ifa_name)
            guard name.hasPrefix("en"), name.count > 2,
                  name.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }) else { continue }
            // Only look at the address family. Do not collect IP or MAC addresses.
            let family = Int32(address.pointee.sa_family)
            if family == AF_INET || family == AF_INET6 {
                numbered.insert(name)
            } else if family == AF_LINK, let raw = row.ifa_data {
                let data = raw.assumingMemoryBound(to: if_data.self).pointee
                links[name] = Counter(received: UInt64(data.ifi_ibytes), sent: UInt64(data.ifi_obytes))
            }
        }
        return links.filter { numbered.contains($0.key) }
    }

    mutating func record(_ next: [String: Counter], at uptime: TimeInterval, wall: TimeInterval) {
        let dt = uptime - (lastUptime ?? uptime)
        let sameLinks = counters.keys == next.keys
        let continuous = dt >= 0 && dt < 3 && abs(wall - lastWall - dt) < 0.5
        // A location callback can invoke tick() a second time within one frame.
        if lastUptime != nil && sameLinks && continuous && dt < 0.65 { return }
        defer {
            lastUptime = uptime
            lastWall = wall
            counters = next
        }
        guard let start = lastUptime, sameLinks, !next.isEmpty, continuous else {
            samples.removeAll(keepingCapacity: true)
            return
        }
        var down = 0.0, up = 0.0
        for (name, current) in next {
            // Treat wraps, counter resets and link changes as a new baseline.
            guard let old = counters[name], current.received >= old.received, current.sent >= old.sent else {
                samples.removeAll(keepingCapacity: true)
                return
            }
            down += Double(current.received - old.received)
            up += Double(current.sent - old.sent)
        }
        samples.append(Sample(start: start, end: uptime, down: down / dt, up: up / dt))
        samples.removeAll { uptime - $0.end >= 60 }
    }

    static func rate(_ value: Double?) -> (String, String) {
        guard let value = value else { return ("—", "") }
        var v = value
        var unit = 0
        while v >= 1000 && unit < 3 { v /= 1000; unit += 1 }
        let whole = v >= 100 || (unit == 0 && v == v.rounded())
        return (String(format: whole ? "%.0f" : (v >= 10 ? "%.1f" : "%.2f"), v),
                ["B/s", "kB/s", "MB/s", "GB/s"][unit])
    }
}

// The chart always covers the preceding minute. A sample belongs to the end
// of its measured interval. No padding with zeroes or forecasts at startup.
enum TrafficWave {
    typealias Sample = InterfaceTraffic.Sample
    static let span = 60.0
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double {
        if t <= 0 { return a }
        if t >= 1 { return b }
        return a + (b - a) * (0.5 - 0.5 * cos(.pi * t))
    }
    static func level(_ samples: [Sample], at time: Double, down: Bool) -> Double {
        guard let last = samples.last else { return 0 }
        var next = last
        for p in samples.reversed() {
            if p.end <= time {
                let a = down ? p.down : p.up
                if p.end == next.end { return a }
                return mix(a, down ? next.down : next.up, (time - p.end) / (next.end - p.end))
            }
            next = p
        }
        return down ? next.down : next.up
    }
    static func range(_ samples: [Sample], previous: Double) -> Double {
        let peak = samples.reduce(1.0) { max($0, $1.down, $1.up) }
        // Retain headroom across minor fluctuations. After a large sample
        // expires, step back down at most one half per update.
        if peak <= previous && peak >= previous * 0.35 { return previous }
        let target = peak * 1.08
        let unit = pow(10.0, floor(log10(target)))
        let step = [1.0, 1.5, 2, 3, 4, 5, 6, 8, 10].first { target <= unit * $0 } ?? 10
        return max(2, unit * step, previous * 0.5)
    }
}

// A small backing store for both curves. Only its transform changes between
// samples. Hermite pieces follow each half cosine with horizontal tangents at
// measured points; monotone handles keep the path inside the endpoint range.
private final class WaveStrip: NSView {
    override var isFlipped: Bool { true }
    var samples = [TrafficWave.Sample]()
    var ceiling = 2.0
    var pointScale: CGFloat = 1
    var dash: CGFloat = 0
    static let receive = pigment(0x374AA0), send = pigment(0xBF3E2C)
    // Keep the dashes attached to the sending curve when the oldest
    // segment drops out. Integrate only the arc leaving the window.
    func advanceDashes(to first: TrafficWave.Sample, height: CGFloat) {
        guard let old = samples.first else { dash = 0; return }
        guard first.end > old.end else { return }
        var distance = CGFloat((old.end-old.start)-(first.end-first.start))*pointScale
        var prev = old
        for p in samples.dropFirst() where p.end <= first.end {
            let dx = CGFloat(p.end-prev.end)*pointScale/24
            var y = prev.up
            for j in 1...24 {
                let next = TrafficWave.mix(prev.up,p.up,Double(j)/24)
                distance += hypot(dx,height*CGFloat((next-y)/ceiling))
                y = next
            }
            prev = p
        }
        dash = (dash+distance).truncatingRemainder(dividingBy:8.5)
    }
    static func segment(_ path: NSBezierPath, _ a: NSPoint, _ b: NSPoint) {
        let dx = (b.x-a.x) / 4, dy = b.y-a.y
        var p = a
        var slope: CGFloat = 0
        for j in 1...4 {
            let t = Double(j) / 4
            let y = TrafficWave.mix(Double(a.y), Double(b.y), t)
            let end = NSPoint(x: a.x + CGFloat(j)*dx, y: CGFloat(y))
            let next: CGFloat = j == 4 ? 0 : dy * CGFloat(.pi * sin(.pi*t) / 24)
            path.curve(to: end, controlPoint1: NSPoint(x: p.x+dx/3, y: p.y+slope),
                       controlPoint2: NSPoint(x: end.x-dx/3, y: end.y-next))
            p = end
            slope = next
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let newest = samples.last?.end, let first = samples.first else { return }
        let base = bounds.height-5, height = base-5
        for down in [true, false] {
            let line = NSBezierPath()
            let color = down ? Self.receive : Self.send
            let firstX = bounds.width - CGFloat(newest-first.start)*pointScale
            var prev = NSPoint.zero
            for (i, sample) in samples.enumerated() {
                let rate = down ? sample.down : sample.up
                let x = bounds.width - CGFloat(newest-sample.end)*pointScale
                let p = NSPoint(x: x, y: base-height*CGFloat(rate/ceiling))
                if i == 0 {
                    line.move(to: NSPoint(x:firstX, y:p.y))
                    line.line(to:p)
                } else { Self.segment(line,prev,p) }
                prev = p
            }
            let body = NSBezierPath()
            body.append(line)
            body.line(to: NSPoint(x:bounds.width, y:base))
            body.line(to: NSPoint(x:firstX, y:base))
            body.close()
            let tint = NSGradient(starting:color.withAlphaComponent(0.2), ending:color.withAlphaComponent(0.02))
            if body.bounds.height > 0 { tint?.draw(in:body, angle:90) }
            line.lineWidth = down ? 2.4 : 2
            line.lineJoinStyle = .round
            line.lineCapStyle = .round
            if !down { line.setLineDash([5,3.5], count:2, phase:dash) }
            color.setStroke()
            line.stroke()
        }
    }
}

private final class WaveDot: NSView {
    override var isFlipped: Bool { true }
    var color = NSColor.clear
    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn:bounds.insetBy(dx:1.4,dy:1.4))
        color.setFill()
        dot.fill()
        sheet.setStroke()
        dot.lineWidth = 1.2
        dot.stroke()
    }
}

private final class WaveClip: NSView {
    override var isFlipped: Bool { true }
}

private final class WavePane: NSView {
    override var isFlipped: Bool { true }
    private let clip = WaveClip(frame:.zero)
    private let strip = WaveStrip(frame:.zero)
    private let dots = [WaveDot(frame:.zero),WaveDot(frame:.zero)]
    private var lastEnd: Double?
    private var lastBox: NSRect = .zero
    private(set) var ceiling = 2.0
    private(set) var motion = false
    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.masksToBounds = true
        isHidden = true
        dots[0].color = WaveStrip.receive
        dots[1].color = WaveStrip.send
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        addSubview(clip)
        strip.wantsLayer = true
        strip.layerContentsRedrawPolicy = .onSetNeedsDisplay
        clip.addSubview(strip)
        for view in dots {
            view.wantsLayer = true
            view.layerContentsRedrawPolicy = .onSetNeedsDisplay
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func setMotion(_ enabled: Bool) {
        motion = enabled
        if !enabled { stop() }
    }
    private func stop() {
        strip.layer?.removeAnimation(forKey:"scroll")
        for dot in dots { dot.layer?.removeAnimation(forKey:"scroll") }
    }
    #if PANEL_TESTS
    var renderedEnd: Double? { strip.samples.last?.end }
    var glideDuration: Double? { strip.layer?.animation(forKey:"scroll")?.duration }
    #endif
    func refresh(_ samples: [TrafficWave.Sample], in box: NSRect, rejoin: Bool = false) {
        guard let newest = samples.last, box.width > 100, box.height > 30 else {
            if !isHidden { stop(); isHidden = true }
            lastEnd = nil
            strip.samples = []
            ceiling = 2
            return
        }
        var target = box.insetBy(dx:0,dy:-5)
        target.size.width += 5
        let resized = box != lastBox
        if !rejoin && !resized && lastEnd == newest.end { return }
        let px = box.width / CGFloat(TrafficWave.span)
        let oldEnd = lastEnd ?? newest.end
        // Re-enter the current second, never scroll a whole hidden minute
        // past the user in one second. Preserve the fractional dash offset.
        let joining = rejoin || newest.end - oldEnd > 2.4
        let remaining = max(0,1.04-max(0,ProcessInfo.processInfo.systemUptime-newest.end))
        let animate = motion && samples.count > 1 && (joining ? remaining > 0.01 : (!resized && oldEnd < newest.end))
        let old = strip.layer?.presentation()?.transform ?? CATransform3DIdentity
        let lag = animate ? (joining ? remaining/1.04 : newest.end-oldEnd + Double(max(0,old.m41)/px)) : 0
        let previousRange = ceiling / max(0.0001,Double(old.m22))
        // Retain the segment crossing the left edge until it has slid out.
        // Include that point in the range so a departing peak is never clipped.
        var visible = samples
        if let first = samples.first, let prior = strip.samples.last(where: { $0.end == first.start }) {
            visible.insert(prior,at:0)
        }
        if lastEnd != newest.end { ceiling = TrafficWave.range(visible,previous:lastEnd == nil || joining ? 0 : ceiling) }
        // Bound the layer transform when a quiet link receives its first
        // large burst. The data itself always uses the complete new range.
        let oldRange = joining ? ceiling : max(ceiling/2, previousRange)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stop()
        frame = target
        isHidden = false
        lastEnd = newest.end
        lastBox = box
        clip.frame = NSRect(x:0,y:0,width:box.width,height:bounds.height)
        strip.frame = NSRect(x:-4*px,y:0,width:box.width+4*px,height:bounds.height)
        if let first = visible.first { strip.advanceDashes(to:first,height:box.height) }
        strip.pointScale = px
        strip.ceiling = ceiling
        strip.samples = visible
        strip.needsDisplay = true
        let h = box.height
        let base = h+5
        let values = [newest.down,newest.up]
        for i in 0...1 {
            dots[i].frame = NSRect(x:box.width-5, y:h-h*CGFloat(values[i]/ceiling),width:10,height:10)
        }
        guard animate, let plane = strip.layer else { return }
        // Absolute poses make late/early timer callbacks continue from the
        // presentation layer. The display server interpolates the frames.
        let pivot = base - plane.anchorPoint.y*bounds.height
        var transforms = [NSValue]()
        var offsets = [[NSNumber](),[NSNumber]()]
        for frameIndex in 0...36 {
            let t = Double(frameIndex)/36
            let time = newest.end - lag*(1-t)
            let range = oldRange + (ceiling-oldRange)*min(1,t/0.4)
            let scale = CGFloat(ceiling/range)
            var matrix = CATransform3DMakeScale(1,scale,1)
            matrix.m41 = px*CGFloat(lag*(1-t))
            matrix.m42 = pivot*(1-scale)
            transforms.append(NSValue(caTransform3D:matrix))
            for i in 0...1 {
                let v = TrafficWave.level(samples,at:time,down:i==0)
                let delta = Double(h)*(values[i]/ceiling-v/range)
                offsets[i].append(NSNumber(value:delta))
            }
        }
        func glide(_ layer: CALayer?, _ key: String, _ values:[Any]) {
            let a = CAKeyframeAnimation(keyPath:key)
            a.values = values
            a.duration = joining ? remaining : 1.04
            a.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:60,preferred:60)
            a.calculationMode = .linear
            a.timingFunction = CAMediaTimingFunction(name:.linear)
            layer?.add(a,forKey:"scroll")
        }
        glide(plane,"transform",transforms)
        for i in 0...1 { glide(dots[i].layer,"transform.translation.y",offsets[i]) }
    }
}

private struct RouteCaption: Equatable {
    let title, detail: String
    init(_ title: String, _ detail: String) { self.title = title; self.detail = detail }
}

// One small backing store per station. The star stays attached to its title,
// while interface names, freshness and security details retain a level baseline.
private final class RouteName:NSView {
    override var isFlipped:Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    let station:Int
    private var word:StoryWord?
    private var detail=NSAttributedString(string:"")
    private var verified=false
    init(_ index:Int) {
        station=index
        super.init(frame:NSRect(x:0,y:0,width:210,height:52))
        wantsLayer=true
        layer?.zPosition=1
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder){fatalError()}
    func assign(_ entry:RouteCaption,verified:Bool) {
        let shade=[0x285991,0x894123,0x694486][station]
        word=StoryWord(entry.title,size:18.5,color:ink,accent:pigment(shade))
        detail=NSAttributedString(string:entry.detail,attributes:[
            .font:NSFont.systemFont(ofSize:11.5,weight:.medium),.foregroundColor:pigment(0x464660)])
        self.verified=verified
        needsDisplay=true
    }
    override func draw(_ rect:NSRect) {
        guard let word=word else{return}
        let tint=pigment([0x89C9F3,0xFFCE53,0xD4AAF0][station])
        let w=word.width
        let x=bounds.midX-w/2+(station == 0 ? 0:10)
        let y=bounds.midY-8.5
        let measure=detail.size()
        let span=min(98,max(w/2+19,station == 2 && verified ? 84 : measure.width/2+12))
        // Dry strokes of unprinted paper under the lettering. No card edge.
        onCanvas(bounds.midX,y) {
            trace(pigment(0xFFFFEF,0.90),0,-span+1,-8,
                  [-span*0.5,-15,span*0.35,-7,span-1,-11],[span-5,0],[span+1,9],
                  [span-9,12],[span-3,24],[0,27],[-span+6,25],[-span+10,14],[-span,9],[-span+5,2])
            trace(pigment(0xFFFFF5,0.84),2,-span+6,-10,[-span*0.3,-14,span*0.6,-7,span+2,-12])
            trace(pigment(0xFFFFF5,0.72),1.45,-span+3,27,[span*0.72,26])
            let squeeze=min(1,181/max(1,measure.width))
            onCanvas(0,19.1,squeeze) { detail.draw(at:NSPoint(x:-measure.width/2,y:-measure.height/2)) }
        }
        // A translucent, tapered crayon swipe follows each vessel's colour.
        onCanvas(x,y) {
            trace(tint.withAlphaComponent(0.62),0,-1,5.1,
                  [w*0.23,2.4,w*0.78,6.2,w+2,3.9],[w,7.9],
                  [w*0.76,10.2,w*0.30,6.8,-2,9.5],[0,7.3])
            trace(tint,0.95,w*0.58,9.1,[w*0.73,9.3,w*0.88,10.3,w-1,8.9])
            if station>0 {NetworkArt().stateStar(-14,0,verified:verified)}
            word.draw(x:0,y:-0.55,offset:station*3)
            if station == 0 {
                trace(pigment(0x4298C9),1.6,-10,-5,[-6,-3])
                trace(pigment(0xDB724A),1.6,-6,-10,[-4,-6.5])
            } else if station == 1 {
                spark(pigment(0xE98737),w+6,-5.5,3.4)
                dot(pigment(0xDC6E82),w+10,0.6,1.15)
            } else {
                trace(pigment(0x9161B0),1.6,w+4,-5.1,[w+6,-9])
                trace(pigment(0xDE7985),1.6,w+7,-2.6,[w+11,-4.2])
            }
        }
    }
    func hop(_ start:CFTimeInterval) {
        guard let layer=layer else{return}
        let arc=CAKeyframeAnimation(keyPath:"transform.translation.y")
        arc.values=[0,0.7,-3.6,0.65,-0.6,0]
        arc.keyTimes=[0,0.12,0.39,0.68,0.85,1]
        arc.calculationMode = .cubic
        arc.duration=0.47
        arc.beginTime=layer.convertTime(start+Double(station)*0.095,from:nil)
        layer.add(arc,forKey:"hop")
    }
}

final class NetworkView: NSView {
    var openingSample:Double? {traffic.samples.last?.end}
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    private var mode: GateMode = .waiting
    private var traffic = InterfaceTraffic()
    private var nodes: [RouteCaption] = []
    private let names=(0..<3).map {RouteName($0)}
    private let speedTitle=StoryWord("整机网卡速率",size:14,color:ink)
    private var centers:[CGFloat] {RouteLayout.centers(bounds.width)}
    private var hasLink: Bool { !traffic.counters.isEmpty }
    private let downColor = WaveStrip.receive
    private let upColor = WaveStrip.send
    private let waves = WavePane(frame:.zero)
    private var exposed = true
    private var parked: RouteConcert?
    private(set) var concert: RouteConcert?
    private var skyRect: CGRect { CGRect(x:0,y:0,width:bounds.width,height:skyHeight) }
    private var linkFlags: [Bool] { [hasLink && (mode == .verified || mode == .direct), hasLink && mode == .verified] }
    var canShowMusic: Bool {
        waves.motion && nodes.count == 3 && bounds.width > 100 && skyHeight > 35 &&
        visibleRect.intersects(skyRect) && !(window?.inLiveResize ?? false)
    }
    var musicMenu: NSMenu?
    override func menu(for event: NSEvent) -> NSMenu? {
        if skyRect.contains(convert(event.locationInWindow,from:nil)) { return musicMenu }
        return super.menu(for:event)
    }
    func parkMusic() {
        guard let current = concert else { return }
        current.root.removeFromSuperlayer()
        parked = current
        concert = nil
    }
    func silence() {
        parkMusic()
        parked = nil
    }
    func perform(_ data: MusicFrame, style: MusicStyle, motion: ConcertMotion? = nil) {
        guard canShowMusic, data.presence > 0, style != .off, let base = layer else { silence(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if concert == nil {
            let scene: RouteConcert
            if let saved=parked, saved.bounds.size == skyRect.size, saved.motion === motion {
                scene=saved
                scene.setLinks(linkFlags)
            } else {
                scene=RouteConcert(skyRect.size,centers:centers,links:linkFlags,motion:motion ?? ConcertMotion())
            }
            parked=nil
            base.insertSublayer(scene.root,at:0)
            concert = scene
        }
        let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream,from:nil) }
        concert?.update(data,style:style,pointer:pointer.flatMap { skyRect.contains($0) ? $0 : nil })
    }
    private var plot: NSRect {
        NSRect(x:87,y:split+17,width:bounds.width-118,height:bounds.height-split-73)
    }

    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(waves)
        for name in names {addSubview(name)}
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        for i in names.indices {
            let name=names[i]
            let p=RouteLayout.label(i,width:bounds.width,height:skyHeight)
            name.setFrameOrigin(NSPoint(x:p.x-name.bounds.midX,y:p.y-name.bounds.midY))
        }
        if exposed { waves.refresh(traffic.samples,in:plot) }
    }
    func greetNames(at start:CFTimeInterval) {
        for name in names {name.hop(start)}
    }
    func stillNames() {
        for name in names {name.layer?.removeAnimation(forKey:"hop")}
    }
    #if MUSIC_PREVIEW
    func drawLettering() {
        for name in names {
            onCanvas(name.frame.minX,name.frame.minY) { name.draw(name.bounds) }
        }
    }
    #endif
    func setMotion(_ enabled: Bool, visible: Bool = true) {
        let joining = !exposed && visible
        exposed=visible
        if !enabled {stillNames(); parkMusic()}
        guard joining || enabled != waves.motion else { return }
        waves.setMotion(enabled)
        if joining { waves.refresh(traffic.samples,in:plot,rejoin:true) }
        setNeedsDisplay(chartBand)
    }
    #if PANEL_TESTS
    var trafficLog: [InterfaceTraffic.Sample] { traffic.samples }
    var chartEnd: Double? { waves.renderedEnd }
    var chartGlide: Double? { waves.glideDuration }
    #endif

    // Keep the watercolour out of both the chart and the ticking exit age.
    // These bands are in view points, so they stay aligned on both 1x and 2x.
    private var split: CGFloat { RouteLayout.split(bounds.height) }
    private var skyHeight: CGFloat { split }
    private var chartBand: NSRect {
        NSRect(x: 0, y: split + 8, width: bounds.width, height: max(0, bounds.height - split - 8))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = frame.size != newSize
        super.setFrameSize(newSize)
        if resized { silence(); needsDisplay = true }
    }

    func update(status: [String: Any], mode: GateMode, enabled: Bool) {
        let previousMode = self.mode, previousLink = hasLink
        let previousSample = traffic.samples.last?.end
        self.mode = mode
        traffic.record(InterfaceTraffic.read(), at: ProcessInfo.processInfo.systemUptime,
                       wall: Date.timeIntervalSinceReferenceDate)
        if exposed { waves.refresh(traffic.samples,in:plot) }
        let interfaces = traffic.counters.keys.sorted()
        let links = interfaces.count > 3 ? "\(interfaces.count) 个活动接口" : interfaces.joined(separator: "  +  ")
        let local = RouteCaption("本机 Mac", hasLink ? links : "未读到活动网卡")
        let middle, end: RouteCaption
        switch mode {
        case .direct:
            middle = RouteCaption("本地路由", "系统设置  ·  未核验")
            end = RouteCaption("本地出口", "公网连通性未核验")
        case .verified:
            middle = RouteCaption("加密隧道", "SSH  ·  DoH  ·  已核验")
            let checked = (status["checked"] as? [String: Int])?["exit_consistency"]
            let now = Int(Date().timeIntervalSince1970)
            let age = checked.flatMap { $0 > 0 && $0 <= now ? now - $0 : nil }
            let freshness = age.map { $0 < 60 ? "\($0) 秒前核验" : "\($0 / 60) 分钟前核验" }
            let country = status["country"] as? String ?? ""
            let title = country.range(of:"^[A-Z]{2}$", options:.regularExpression) == nil ? "固定出口" : country + " 固定出口"
            end = RouteCaption(title, "IPv4  ·  " + (freshness ?? "已核验"))
        case .locked:
            let checks = status["checks"] as? [String: String]
            let count = checks?.values.filter { !$0.isEmpty }.count
            let detail = enabled ? count.map { "已检测  \($0) / 11" } : nil
            middle = RouteCaption("网关保护", detail.map { $0 + "  ·  待核验" } ?? "等待网关状态")
            end = RouteCaption("尚未放行", "等待核验通过")
        case .restoring:
            middle = RouteCaption("正在恢复", "切换网络位置")
            end = RouteCaption("本地出口", "等待恢复完成")
        case .conflict:
            middle = RouteCaption("其他网络位置", "请核对系统设置")
            end = RouteCaption("出口未核验", "无法确认路径")
        case .waiting:
            middle = RouteCaption("核对网络", "等待系统状态")
            end = RouteCaption("出口待确认", "等待路径更新")
        }
        let next = [local, middle, end]
        for i in next.indices where nodes.isEmpty || previousMode != mode || next[i] != nodes[i] {
            names[i].assign(next[i],verified:mode == .verified)
        }
        if nodes.isEmpty {
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("网络路径与整机网卡速率")
        }
        if nodes.isEmpty || previousMode != mode || previousLink != hasLink {
            if let scene = concert {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                scene.setLinks(linkFlags)
                CATransaction.commit()
            }
            needsDisplay = true
        } else {
            // Comparing timestamps also catches resets, where the last sample
            // becomes nil. Leave the existing pixels alone on duplicate ticks.
            if previousSample != traffic.samples.last?.end { setNeedsDisplay(chartBand) }
        }
        nodes = next
        let down = InterfaceTraffic.rate(traffic.samples.last?.down)
        let up = InterfaceTraffic.rate(traffic.samples.last?.up)
        let path = nodes.map { $0.title + "，" + $0.detail }.joined(separator: "。")
        setAccessibilityValue(path + "。接收 \(down.0) \(down.1)，发送 \(up.0) \(up.1)。包含局域网流量。")
    }

    override func draw(_ dirtyRect: NSRect) {
        let dirty = dirtyRect.intersection(bounds)
        guard !dirty.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: dirty).addClip()
        sheet.setFill()
        dirty.fill()
        guard nodes.count == 3, bounds.width > 0, bounds.height >= 220 else { return }
        let xs = centers
        if dirty.minY < skyHeight { route(xs) }
        if dirty.minY < split + 8 && dirty.maxY > split + 2 {
            let w = bounds.width
            BrushLine(20, split + 5).c(w * 0.37, split + 3, w * 0.68, split + 6, w - 20, split + 4)
                .draw(ink.withAlphaComponent(0.18), 1)
        }
        guard dirty.intersects(chartBand) else { return }
        if plot.width > 100, plot.height > 30 {
            chart(plot)
            readings(y: bounds.height - 17)
        }
    }

    @discardableResult
    private func text(_ value: String, at x: CGFloat, _ y: CGFloat, size: CGFloat,
                      weight: NSFont.Weight, color: NSColor, anchor: CGFloat = 0, digits: Bool = false) -> CGFloat {
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                          : NSFont.systemFont(ofSize: size, weight: weight)
        let word = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
        let width = word.size().width
        word.draw(at: NSPoint(x: x - anchor * width, y: y - word.size().height / 2))
        return width
    }

    private func route(_ xs: [CGFloat]) {
        let scale = RouteLayout.actorScale(skyHeight)
        let art = NetworkArt()
        art.sky(width: bounds.width, height: skyHeight)
        art.roads(xs,height:skyHeight,active:linkFlags)
        for i in nodes.indices {
            let center = RouteLayout.altitude(i,skyHeight)
            onCanvas(xs[i], center, scale) {
                if i == 0 { art.saucer() }
                else if i == 1 { art.moon() }
                else { art.starship() }
            }
            let size = NSSize(width: 76 * scale, height: 58 * scale)
            paperGrain(NSRect(x: xs[i]-size.width/2, y: center-size.height/2,
                              width: size.width, height: size.height), 0.24)
        }
    }

    // One quiet line below the time axis, with fixed column origins. The
    // arrows and line styles continue to identify the two series without hue.
    private func readings(y: CGFloat) {
        speedTitle.draw(x:25,y:y)
        let note = "含局域网流量" + (waves.motion ? "  ·  曲线约慢 1 秒" : "")
        text(note, at: 25+speedTitle.width+13, y, size: 11.5, weight: .regular, color: gray)
        let space = min(185, (bounds.width - 318) / 2)
        for down in [true, false] {
            let x = bounds.width - 12 - (down ? 2 : 1) * space
            let color = down ? downColor : upColor
            let direction: CGFloat = down ? 1 : -1
            let rate = InterfaceTraffic.rate(down ? traffic.samples.last?.down : traffic.samples.last?.up)
            BrushLine(x, y-5.5*direction).l(x, y+5*direction).draw(color, 1.7)
            BrushLine(x-3.6, y+1.3*direction).l(x, y+5*direction).l(x+3.6, y+1.3*direction).draw(color, 1.7)
            text(down ? "接收" : "发送", at: x+10, y-0.5, size: 12.5, weight: .semibold, color: color)
            BrushLine(x+10, y+8).l(x+34, y+8).draw(color, 1.6, dash: down ? [] : [4, 3])
            let number = text(rate.0, at: x+44, y, size: 15, weight: .semibold, color: ink, digits: true)
            text(rate.1, at: x+48+number, y+0.8, size: 11.5, weight: .medium, color: gray)
        }
    }

    private func chart(_ box: NSRect) {
        let samples = traffic.samples
        let ceiling = waves.ceiling
        let faint = ink.withAlphaComponent(0.15)
        for i in 0...2 {
            let y = box.maxY - CGFloat(i) * box.height / 2
            BrushLine(box.minX, y).l(box.maxX, y).draw(faint, 0.9, dash: i == 0 ? [] : [2, 4])
            if !samples.isEmpty {
                let value = InterfaceTraffic.rate(ceiling * Double(i) / 2)
                text(i == 0 ? "0" : value.0 + " " + value.1, at: box.minX - 10, y, size: 11,
                     weight: .regular, color: gray, anchor: 1)
            }
        }
        if samples.isEmpty {
            text(hasLink ? "正在采样，等待下一次读数" : "暂无活动网卡数据", at: box.midX, box.midY - 14,
                 size: 13, weight: .medium, color: gray, anchor: 0.5)
            return
        }
        for i in 0...4 {
            let x = box.minX + CGFloat(i) * box.width / 4
            BrushLine(x, box.minY).l(x, box.maxY).draw(faint, 0.7, dash: [1, 5])
            guard i == 0 || i == 4 || i == 2 else { continue }
            let age = Int(TrafficWave.span) * (4 - i) / 4
            text(i == 4 ? (waves.motion ? "约 1 秒前" : "最新") : "\(age) 秒前", at: x, box.maxY + 13, size: 11,
                 weight: .regular, color: gray, anchor: 0.5)
        }
    }
}
