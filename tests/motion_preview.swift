// Offline samples only. No window, gateway connection or production resources.
// swiftc -O -D MUSIC_PREVIEW -parse-as-library mac/{Theme,Mist,Scene,Icon,Nebula,Dawn,NetworkView,Pulse,StringMeter,MusicMeter,PlayerAudio,MusicControl,RouteConcert,Prince,PrinceInk,PrincePlayer}.swift tests/motion_preview.swift -o motion
// ./motion --dawn  (reads a 2x actual.png and logical frames from arrivals.json)
import AppKit
import ImageIO
import AVFoundation
import QuartzCore

private func render(_ rect: CGRect, clear:Bool=false, _ paint: () -> Void) -> CGImage {
    let width = Int(rect.width * 2), height = Int(rect.height * 2)
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 2, y: -2)
    ctx.translateBy(x: -rect.minX, y: -rect.minY)
    if !clear {paper.setFill();rect.fill()}
    paint()
    return ctx.makeImage()!
}

// ImageIO encodes the palette and LZW stream. Only the review spinner repeats.
private struct Sample {
    let repeats:Bool
    init(repeats:Bool=false) {self.repeats=repeats}
    private var bytes = Array("GIF89a".utf8)
    private var count = 0

    private mutating func word(_ n: Int) {
        bytes += [UInt8(n & 255), UInt8(n >> 8)]
    }
    mutating func add(_ image: CGImage, at origin: CGPoint, delay: Int) {
        if count == 0 {
            precondition(origin == .zero)
            word(image.width)
            word(image.height)
            bytes += [0x70,0,0]
            if repeats {
                bytes += [0x21,0xff,11]
                bytes += Array("NETSCAPE2.0".utf8)
                bytes += [3,1,0,0,0]
            }
        }
        let data = CFDataCreateMutable(nil, 0)!
        let dst = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, image, nil)
        precondition(CGImageDestinationFinalize(dst))
        let src = [UInt8](data as Data)
        func paletteLength(_ flags: UInt8) -> Int {
            (flags & 0x80) == 0 ? 0 : (6 << Int(flags & 7))
        }
        var i = 13 + paletteLength(src[10])
        while src[i] == 0x21 {
            i += 2
            while src[i] != 0 { i += 1 + Int(src[i]) }
            i += 1
        }
        precondition(src[i] == 0x2c && src.last == 0x3b)
        let flags = src[i+9]
        let local = paletteLength(flags) > 0
        let table = local ? i+10 : 13
        let tableFlags = local ? flags : src[10]
        let length = paletteLength(tableFlags)
        precondition(length > 0)
        bytes += [0x21,0xf9,4,4] // Retain this opaque patch for the following frame.
        word(delay)
        bytes += [0,0,0x2c]
        word(Int(origin.x * 2))
        word(Int(origin.y * 2))
        word(image.width)
        word(image.height)
        bytes.append(0x80 | (flags & 0x40) | (tableFlags & 7))
        bytes += src[table..<(table+length)]
        let start = i + 10 + paletteLength(flags)
        bytes += src[start..<(src.count-1)]
        count += 1
    }

    mutating func save(_ name: String) throws {
        bytes.append(0x3b)
        let data = Data(bytes)
        let src = CGImageSourceCreateWithData(data as CFData, nil)!
        precondition(CGImageSourceGetCount(src) == count)
        for i in 0..<count {
            autoreleasepool {
                precondition(CGImageSourceCreateImageAtIndex(src, i, nil) != nil)
            }
        }
        try data.write(to: URL(fileURLWithPath: name), options: .atomic)
        print(name, count, "frames,", bytes.count, "bytes")
    }
}


// A real-time-rate, silent movie is for preview outside the application only.
@MainActor private func movie(_ bounds:CGRect, filename:String, seconds:CGFloat, fps:Int32=60, _ source:(CGFloat)->CGImage) async throws {
    let size=(Int(bounds.width*2),Int(bounds.height*2))
    let url=URL(fileURLWithPath:filename)
    let writer=try AVAssetWriter(outputURL:url,fileType:.mp4)
    let input=AVAssetWriterInput(mediaType:.video,outputSettings:[
        AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:size.0,AVVideoHeightKey:size.1,
        AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:size.0>1500 || size.1>=1200 ? 8500000:4400000,AVVideoExpectedSourceFrameRateKey:fps]])
    let bridge=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
        kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String:size.0,kCVPixelBufferHeightKey as String:size.1])
    writer.add(input)
    precondition(writer.startWriting())
    writer.startSession(atSourceTime:.zero)
    let frames=Int((seconds*CGFloat(fps)).rounded())
    for i in 0..<frames {
        while !input.isReadyForMoreMediaData {
            precondition(writer.status == .writing)
            try await Task.sleep(nanoseconds:3_000_000)
        }
        autoreleasepool {
            var raw:CVPixelBuffer?
            precondition(CVPixelBufferPoolCreatePixelBuffer(nil,bridge.pixelBufferPool!,&raw)==kCVReturnSuccess)
            let target=raw!
            CVPixelBufferLockBaseAddress(target,[])
            let c=CGContext(data:CVPixelBufferGetBaseAddress(target),width:size.0,height:size.1,
                bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(target),space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
            c.draw(source(CGFloat(i)/CGFloat(fps)),in:CGRect(x:0,y:0,width:size.0,height:size.1))
            CVPixelBufferUnlockBaseAddress(target,[])
            precondition(bridge.append(target,withPresentationTime:CMTime(value:Int64(i),timescale:fps)))
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    precondition(writer.status == .completed)
    let reader=try AVAssetReader(asset:AVURLAsset(url:url))
    let streams = try await reader.asset.load(.tracks)
    precondition(streams.count == 1 && streams[0].mediaType == .video)
    let output=AVAssetReaderTrackOutput(track:streams[0],outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
    reader.add(output)
    precondition(reader.startReading())
    var decoded=0
    while let sample=output.copyNextSampleBuffer() {
        let pts=CMSampleBufferGetPresentationTimeStamp(sample)
        precondition(CMTimeCompare(pts,CMTime(value:Int64(decoded),timescale:fps))==0)
        decoded+=1
    }
    precondition(reader.status == .completed)
    precondition(decoded==frames)
    print("H.264 decoded",decoded,"frames at",fps,"fps")
}

// render() supplies a top-left, y-down canvas. Reverse only the bitmap's
// local y axis, preserving the centre and the clockwise rotation of its plate.
private func stamp(_ image:CGImage, in rect:CGRect, on context:CGContext) {
    context.saveGState()
    context.translateBy(x:rect.minX,y:rect.maxY)
    context.scaleBy(x:1,y:-1)
    context.draw(image,in:CGRect(origin:.zero,size:rect.size))
    context.restoreGState()
}

private struct PreviewControl: Decodable {
    let kind,index:Int
    let x,y,w,h:CGFloat
}

// Reuse the panel's type and show every pixel of the night, including the
// quiet left edge. Start mid-sheet to include a live handoff in a short clip.
private final class Sailing {
    let bounds:CGRect
    let sky,ink:CGImage
    let cast:Part
    var fog=[MistBank(148916,near:false),MistBank(75127,near:true)]
    init(_ size:CGSize, lettering:CGImage?=nil) {
        let rect=CGRect(origin:.zero,size:size)
        bounds=rect
        cast=Voyage.cast(size.height)
        sky=render(rect,clear:true){Painting.nightfall(rect)}
        ink=render(rect,clear:true){
            Painting.foreground(rect)
            if let lettering=lettering {stamp(lettering,in:rect,on:NSGraphicsContext.current!.cgContext)}
        }
    }
    func draw(_ t:CGFloat, aim:CGPoint?=nil) {
        let c=NSGraphicsContext.current!.cgContext
        stamp(sky,in:bounds,on:c)
        let clip=bounds.insetBy(dx:1,dy:1)
        c.saveGState()
        NSBezierPath(roundedRect:clip,xRadius:15,yRadius:15).addClip()
        let time=Double(t)+24
        for i in fog.indices {
            fog[i].advance(to:time)
            fog[i].draw(time,in:clip)
        }
        c.restoreGState()
        stamp(ink,in:bounds,on:c)
        onCanvas(bounds.width-304,0){cast.sample(t/CGFloat(Voyage.idle),aim:aim,independent:true)}
    }
}
private func picture(_ name:String) throws -> CGImage {
    let url=URL(fileURLWithPath:name)
    guard let file=CGImageSourceCreateWithURL(url as CFURL,nil),
          let image=CGImageSourceCreateImageAtIndex(file,0,nil) else{throw CocoaError(.fileReadCorruptFile)}
    return image
}

// Three independent print cutouts approximate the single entrance hop for
// the offline movie. The application animates the real label views.
private struct LetterHop {
    let plates:[(CGRect,CGImage)]
    init(_ source:CGImage, _ route:PreviewControl) {
        let h=RouteLayout.sky(max(300,route.h))
        plates=(0...2).map { i in
            let p=RouteLayout.label(i,width:route.w,height:h)
            let rect=CGRect(x:route.x+p.x-100,y:route.y+p.y-24,width:200,height:48)
            return (rect,source.cropping(to:rect.applying(CGAffineTransform(scaleX:2,y:2)))!)
        }
    }
    func draw(_ t:CGFloat) {
        let c=NSGraphicsContext.current!.cgContext
        let stops:[CGFloat]=[0,0.12,0.39,0.68,0.85,1],heights:[CGFloat]=[0,0.7,-3.6,0.65,-0.6,0]
        for (i,plate) in plates.enumerated() {
            let progress=(t-CGFloat(i)*0.095)/0.47
            guard progress>0 && progress<1 else{continue}
            let k=stops.firstIndex{$0>=progress}!
            let u=(progress-stops[k-1])/(stops[k]-stops[k-1])
            let dy=heights[k-1]+(heights[k]-heights[k-1])*u*u*(3-2*u)
            sheet.setFill();plate.0.fill()
            stamp(plate.1,in:plate.0.offsetBy(dx:0,dy:dy),on:c)
        }
    }
}

@MainActor private func flow() async throws {
    let items=try JSONDecoder().decode([PreviewControl].self,from:Data(contentsOf:URL(fileURLWithPath:"arrivals.json")))
    let card=items.first{$0.kind==0}!,route=items.first{$0.kind==1}!
    let frame=CGRect(x:card.x,y:card.y,width:card.w,height:card.h)
    let screen=try picture("actual.png")
    let crop=CGRect(x:0,y:card.y-7,width:CGFloat(screen.width)/2,
        height:ceil(route.y+RouteLayout.split(route.h)+9-card.y))
    let backing=screen.cropping(to:crop.applying(CGAffineTransform(scaleX:2,y:2)))!
    let scene=Sailing(frame.size,lettering:try picture("type.png"))
    let titles=LetterHop(screen,route)
    func draw(_ t:CGFloat)->CGImage {
        render(crop) {
            let c=NSGraphicsContext.current!.cgContext
            stamp(backing,in:crop,on:c)
            onCanvas(card.x,card.y){scene.draw(t)}
            titles.draw(t-0.28)
        }
    }
    for i in [0,4,8,13,17] {
        let png=NSBitmapImageRep(cgImage:draw(CGFloat(i))).representation(using:.png,properties:[:])!
        try png.write(to:URL(fileURLWithPath:"cloud-\(i).png"))
    }
    if !CommandLine.arguments.contains("--stills") {
        try await movie(crop,filename:"sky.mp4",seconds:18,draw)
    }
}

@MainActor private func dawn() async throws {
    let input=URL(fileURLWithPath:"actual.png")
    let data=try Data(contentsOf:input)
    guard let source=CGImageSourceCreateWithData(data as CFData,nil),
          let screen=CGImageSourceCreateImageAtIndex(source,0,nil) else {
        throw CocoaError(.fileReadCorruptFile,userInfo:[NSFilePathErrorKey:input.path])
    }
    let bounds=CGRect(x:0,y:0,width:CGFloat(screen.width)/2,height:CGFloat(screen.height)/2)
    // render() uses exactly two pixels per point. Rounding the half-height
    // once gives even video dimensions without changing the score's geometry.
    let canvas=CGRect(x:0,y:0,width:640,height:max(1,(640*bounds.height/bounds.width).rounded()))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let manifest=URL(fileURLWithPath:"arrivals.json")
    let items=try JSONDecoder().decode([PreviewControl].self,from:Data(contentsOf:manifest))
    let card=items.first{$0.kind==0}!
    let scene=Sailing(CGSize(width:card.w,height:card.h),lettering:try picture("type.png"))
    let titles=LetterHop(screen,items.first{$0.kind==1}!)
    let pixels=CGRect(x:0,y:0,width:screen.width,height:screen.height)
    let controls=try items.map { item -> (arrival:DawnArrival, viewport:Bool, image:CGImage,
                                          area:CGRect, stampRect:CGRect, clip:CGPath) in
        let rect=CGRect(x:item.x,y:item.y,width:item.w,height:item.h)
        // CGImage's crop uses top-left bitmap coordinates. Cover fractional
        // pixel edges and preserve the offset when stamping the crop back.
        let crop=CGRect(x:2*item.x,y:2*item.y,width:2*item.w,height:2*item.h).integral.intersection(pixels)
        guard item.w>0, item.h>0, !crop.isEmpty, let image=screen.cropping(to:crop) else {
            throw CocoaError(.fileReadCorruptFile,userInfo:[NSFilePathErrorKey:manifest.path])
        }
        let area=CGRect(x:-item.w/2,y:-item.h/2,width:item.w,height:item.h)
        let stampRect=CGRect(x:crop.minX/2-rect.midX,y:crop.minY/2-rect.midY,
                             width:crop.width/2,height:crop.height/2)
        let radius:CGFloat=item.kind==0 ? 16 : (item.kind==1 ? 13 : 4)
        let clip=CGPath(roundedRect:area,cornerWidth:radius,cornerHeight:radius,transform:nil)
        let arrival=DawnArrival(kind:item.kind,index:item.index,rect:rect,bounds:bounds)
        return (arrival,item.kind==1,image,area,stampRect,clip)
    }
    let engine=try NebulaEngine()
    engine.bind(controls.map{$0.arrival},canvas:screen)
    // Preserve the source aspect ratio, including narrow and wide layouts.
    let textureSize=CGSize(width:1012,height:max(2,2*(506*canvas.height/canvas.width).rounded()))
    let sourceOffset=CGPoint(x:-0.34,y:0.18)
    let feather=CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB)!,
                           colors:[pigment(0xFFFFFF).cgColor,pigment(0xFFFFFF,0).cgColor] as CFArray,
                           locations:nil)!
    let page=render(canvas) {
        let c=NSGraphicsContext.current!.cgContext
        c.scaleBy(x:canvas.width/bounds.width,y:canvas.height/bounds.height)
        paperGrain(bounds,0.115)
    }
    let background=render(canvas) {
        let c=NSGraphicsContext.current!.cgContext
        c.interpolationQuality = .high
        stamp(screen,in:canvas,on:c)
    }
    func frame(_ time:CGFloat)->CGImage {
        // The engine and sailing scene advance in real seconds. Layout,
        // washes and labels use the remapped 4.2.0 score.
        let phase=DawnScore.phase(time)
        return render(canvas) {
            let c=NSGraphicsContext.current!.cgContext
            c.clip(to:canvas)
            let done=time>=DawnScore.duration
            if phase<1.91 {
                c.setFillColor(pigment(0x18213D).cgColor)
                c.fill(canvas)
                if phase>1.62 {
                    let u=(phase-1.62)/(1.91-1.62)
                    c.saveGState()
                    c.setAlpha(u*u*u*(u*(6*u-15)+10))
                    stamp(page,in:canvas,on:c)
                    c.restoreGState()
                }
            } else {
                stamp(done ? background:page,in:canvas,on:c)
            }
            if !done && time<DawnScore.duration-0.02 {
                if time>=2.77 {stamp(background,in:canvas,on:c)}
                let image=try! engine.snapshot(size:textureSize,time:Double(time),offset:sourceOffset,iconRatio:64/bounds.width)
                stamp(image,in:canvas,on:c)
                return
            }
            c.scaleBy(x:canvas.width/bounds.width,y:canvas.height/bounds.height)
            c.interpolationQuality = .high
            onCanvas(card.x,card.y){scene.draw(time)}
        }
    }
    // Integrate in order for a contact sheet, just as for a 60 Hz movie.
    let times:[CGFloat]=[0,0.48,1.13,1.9,2.51,3.48,4.46,4.93,5.47,6.2]
    var nextStep=0
    let cell=CGSize(width:235,height:(470*bounds.height/bounds.width).rounded()/2)
    let contact=render(CGRect(x:0,y:0,width:2*cell.width,height:5*cell.height)) {
        let c=NSGraphicsContext.current!.cgContext
        c.interpolationQuality = .high
        for (i,time) in times.enumerated() {
            autoreleasepool {
                let origin=CGPoint(x:CGFloat(i%2)*cell.width,y:CGFloat(i/2)*cell.height)
                while CGFloat(nextStep)/60<min(DawnScore.duration-0.02,time) {
                    autoreleasepool {
                        _ = try! engine.snapshot(size:textureSize,time:Double(nextStep)/60,offset:sourceOffset,iconRatio:64/bounds.width)
                    }
                    nextStep+=1
                }
                stamp(frame(time),in:CGRect(origin:origin,size:cell),on:c)
            }
        }
    }
    let png=NSBitmapImageRep(cgImage:contact).representation(using:.png,properties:[:])!
    try png.write(to:URL(fileURLWithPath:"dawn-frames.png"),options:.atomic)
    try await movie(canvas,filename:"dawn.mp4",seconds:DawnScore.duration+0.6,frame)
}

@MainActor private func entry() async throws {
    let bounds = CGRect(x: 0, y: 0, width: 372, height: 148)
    let scene=Sailing(CGSize(width:720,height:bounds.height))
    func draw(_ t:CGFloat)->CGImage {
        render(bounds) {
            let time=(t-0.05)*2 * .pi
            let p=CGPoint(x:-146*cos(time),y:47*sin(2*time))
            let gaze=CGPoint(x:-146*cos(time-0.10),y:47*sin(2*time-0.19))
            let frame=NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:16,yRadius:16)
            NSGraphicsContext.saveGraphicsState()
            frame.addClip()
            onCanvas(-230,0){scene.draw(t*Voyage.duration,aim:gaze)}
            NSGraphicsContext.restoreGraphicsState()
            ink.setStroke();frame.lineWidth=1.5;frame.stroke()
            onCanvas(186+p.x,bounds.midY+p.y) {
                let arrow=trace(sheet,0,0,0,[0.4,13.6],[3.9,10.2],[6.3,16.6],[9.35,15.3],[6.5,9.2],[11.3,9.2])
                arrow.lineWidth=1.12;ink.setStroke();arrow.stroke()
            }
        }
    }
    if CommandLine.arguments.contains("--movie") {
        let seconds=CGFloat(Voyage.duration)
        try await movie(bounds,filename:"voyage.mp4",seconds:seconds) { draw($0/seconds) }
    }
    let frames=Int(Voyage.duration*25)
    var sample=Sample()
    for n in 0..<frames {
        autoreleasepool {
            let image=draw(CGFloat(n)/CGFloat(frames))
            if [0,17,53,76,93].contains(n) {
                let file=URL(fileURLWithPath:"pose-\(n).png")
                try! NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!.write(to:file)
            }
            let small=CGContext(data:nil,width:372,height:148,bitsPerComponent:8,bytesPerRow:372*4,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            small.interpolationQuality = .high
            small.draw(image,in:bounds)
            sample.add(small.makeImage()!,at:.zero,delay:4)
        }
    }
    try sample.save("entry.gif")
}

private func review() throws {
    let bounds = CGRect(x: 0, y: 0, width: 70, height: 70)
    var sample = Sample(repeats:true)
    // 45 x 3 centiseconds = one 1.35 s revolution of OrbitIndicator.
    for n in 0..<45 {
        autoreleasepool {
            let image = render(bounds) {
                onCanvas(bounds.midX, bounds.midY, 2.3) {
                    onCanvas(-12, -12) { Painting.wheel(CGFloat(n) * 2 * .pi / 45) }
                }
            }
            sample.add(image, at: .zero, delay: 3)
        }
    }
    try sample.save("review.gif")
}

#if MUSIC_PREVIEW
// The two-pixel-per-point route sample is a layout fixture, independent of
// the live gate. Output contains exactly one video stream, with no soundtrack.
@MainActor private func musicProof() async throws {
    let area=CGRect(x:0,y:0,width:898,height:RouteLayout.split(300)+3)
    let view=NetworkView(frame:CGRect(x:0,y:0,width:898,height:300))
    view.update(status:[:],mode:.verified,enabled:false)
    view.layoutSubtreeIfNeeded()
    let labels=render(area,clear:true) {view.drawLettering()}
    let w=area.width
    let host=CALayer()
    host.frame=area
    host.isGeometryFlipped=true
    let scene=RouteConcert(CGSize(width:w,height:RouteLayout.sky(300)),centers:RouteLayout.centers(w),links:[true,true])
    host.addSublayer(scene.root)
    func draw(_ t:CGFloat)->CGImage {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {CATransaction.commit()}
        var frame=MusicPreview.frame(at:t.truncatingRemainder(dividingBy:12))
        if t>=12 {
            frame.beat=Int(t*2)
            frame.time=t
            frame.beatTime=Double(frame.beat)*0.5
            frame.accentTime=floor(t)
            frame.presence=1
            frame.regularity=0.93
        }
        scene.update(frame,style:.natural,pointer:nil)
        return render(area) {
            let c=NSGraphicsContext.current!.cgContext
            sheet.setFill();area.fill()
            scene.root.render(in:c)
            stamp(labels,in:area,on:c)
        }
    }
    for t:CGFloat in [2.0,27.035,54.035,81.035] {
        let rep=NSBitmapImageRep(cgImage:draw(t))
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"print-\(Int(t)).png"))
    }
    for n in 0...234 {
        let image = autoreleasepool { draw(Double(n)/30) }
        if [132,153,176,204,231].contains(n) {
            let rep=NSBitmapImageRep(cgImage:image)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"stroke-\(n).png"))
        }
    }
    try await movie(area,filename:"music.mp4",seconds:MusicPreview.duration,fps:60,draw)
    withExtendedLifetime(host) {}
}

// The same unmodified vector rig, on an enlarged paper ledge. Hold the
// standing phase to see both a gust and its decay. No sampled audio or
// player access. This close view is an export, never an in-app mode.
@MainActor private func breezeProof() async throws {
    let rect=CGRect(x:0,y:0,width:480,height:300)
    let stage=PrinceStage(sky:CGRect(x:22,y:57,width:898,height:128),
                          sea:CGRect(x:22,y:234,width:898,height:154),floorSpace:146)
    let horizon=214.0, zoom=2.84
    let sky=render(rect) {
        let colors=[pigment(0xC6DAED),pigment(0xFCE5CF),pigment(0xFFF2D3)]
        NSGradient(colors:colors)!.draw(from:CGPoint(x:72,y:0),to:CGPoint(x:110,y:horizon),options:[.drawsBeforeStartingLocation,.drawsAfterEndingLocation])
        dot(pigment(0xFFFBEE,0.49),94,78,38)
        dot(pigment(0xFEE1A6),94,78,32.6)
        dot(pigment(0xFFF8D4),96.3,75.8,31.7)
        trace(pigment(0xFFF9EC,0.73),0,-4,151,[79,137,114,111,179,154],
              [278,199,376,53,484,89],[490,240],[-9,217])
        trace(pigment(0xE3C8D3,0.58),0,-8,173,[73,113,136,191,213,177],
              [308,161,409,126,485,132],[490,233],[-8,235])
        trace(pigment(0xBEBCD5,0.72),0,-16,162,[88,135,151,229,264,190],
              [412,127,444,170,493,154],[498,250],[-12,241])
        trace(pigment(0x8C9BCA,0.59),0,-19,184,[95,151,183,221,331,191],
              [388,183,421,165,495,184],[490,256],[-12,254])
        trace(pigment(0xE4E8FF,0.86),0,-8,205,[99,197,155,186,269,209],
              [377,232,416,177,498,185],[492,251],[-9,253])
        for i in 0..<26 {
            let r=Double(i)
            let x=13+(51.32+71.07*r).truncatingRemainder(dividingBy:460)
            let y=14+(32.79+43.19*r).truncatingRemainder(dividingBy:123)
            if x>159 && x<320 {continue}
            let bright=0.6+0.4*abs(sin(r*0.04))
            if i%4==0 {spark(pigment(0xF9F5DD),x,y,3.7*bright)}
            else {dot(pigment(0xFFFAEF),x,y,1.4*bright)}
        }
        let lower=CGRect(x:0,y:horizon,width:rect.width,height:rect.height-horizon)
        NSGradient(colors:[pigment(0x92C7DE),pigment(0x695F9F)])!.draw(in:lower,angle:90)
        trace(pigment(0xFDFBF3),3.08,-2,horizon,[482,horizon])
        trace(pigment(0x62659C),1.62,-2,horizon+2.5,[482,horizon+2.5])
        paperGrain(rect,0.24)
    }
    var breeze=PrinceBreeze(), previous=0.0, drive=0.0, travelled=0.0
    func draw(_ t:CGFloat) -> CGImage {
        func ease(_ f:Double)->Double {let v=min(1,max(0,f));return v*v*(3-2*v)}
        let rise=ease((t-0.47)/1.48), sit=ease((t-6.12)/1.52)
        let phase=23.48+1.69*(rise-sit)
        let dt=t-previous
        let v = -0.094*(1-ease((t-0.27)/1.61))+0.107*ease((t-6.21)/1.66)
        let next=sin(.pi*0.5*v/0.137)
        if t==0 {breeze=PrinceBreeze(near:next,middle:next,tip:next)}
        else {breeze.advance(dt,from:drive,to:next)}
        travelled+=dt*abs(v)
        previous=t;drive=next
        let g=PrinceGlide(u:0.5,velocity:v,distance:travelled,breeze:breeze)
        let pose=PrinceJourney.sample(phase,stage,motion:t+9.86,glide:g)
        let result=render(rect) {
            let c=NSGraphicsContext.current!.cgContext
            stamp(sky,in:rect,on:c)
            for i in 0..<6 {
                let band=CGMutablePath(), k=Double(i)
                for j in 0...120 {
                    let x=Double(j)*4.06-2.2
                    let y=horizon+10+13.7*k+3.4*sin(x*0.036+1.72*t+k*0.61)+2.28*cos(x*0.024-1.3*t-k*0.72)
                    let q=CGPoint(x:x,y:y)
                    if j==0 {band.move(to:q)}else{band.addLine(to:q)}
                }
                c.addPath(band);c.setLineWidth(i%2==0 ? 2.2:1.06)
                c.setStrokeColor((i%2==0 ? pigment(0xFAF2E1,0.51):pigment(0xADE3E7,0.87)).cgColor)
                c.strokePath()
            }
            for i in 0..<6 {
                let k=Double(i)
                let x=22+(293.34+k*73+12.5*t).truncatingRemainder(dividingBy:442)
                let y=29+17.4*k+6.01*cos(1.26*t+4.09*k)
                let a=pow(sin(1.11*t-1.1*k),2)
                spark(pigment(0xFFFCF2),x,y,4.78*a)
            }
            onCanvas(rect.midX-pose.hip.x*zoom-22*(1-rise-sit),horizon-stage.sea.minY*zoom,zoom) {
                PrinceInk.draw(pose)
            }
        }
        let index=Int((t*60).rounded())
        if [30,98,168,226,313,411].contains(index) {
            try! NSBitmapImageRep(cgImage:result).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"gust-\(index).png"))
        }
        return result
    }
    try await movie(rect,filename:"breeze.mp4",seconds:8,fps:60,draw)
}

// A still from a real cord ride. Find the longest naturally trailing
// scarf while the left hand is overhead, and keep the whole figure in shot.
@MainActor private func threadStudy() throws {
    let stage=PrinceStage(sky:CGRect(x:22,y:57,width:898,height:128),
                          sea:CGRect(x:22,y:234,width:898,height:154),floorSpace:146)
    var tour=PrinceTour(seed:8), best = -Double.infinity
    var chosen=tour.pose(stage,PrinceTide()), when=0.0
    for index in 1...Int(tour.visitDuration*20)-120 {
        tour.advance(0.05)
        let p=tour.pose(stage,PrinceTide())
        if p.blink>0.01 || p.turn > -0.64 {continue}
        let end=p.project(PrinceScarf(p).points.last!)
        let score=end.x-p.hip.x-0.75*abs((end.y-p.hip.y)-16.0)-24*abs(p.roll+0.18)
        if score>best {chosen=p;best=score;when=0.05*Double(index)}
    }
    let p=chosen
    precondition(p.hand<0 && p.hold==1 && p.cast==1)
    let bounds=CGRect(x:0,y:0,width:420,height:360)
    let zoom=3.16
    let picture=render(bounds) {
        NSGradient(colors:[pigment(0x0D142D),pigment(0x212D54),pigment(0x404974),pigment(0x69678A)])!
            .draw(from:CGPoint(x:145,y:6),to:CGPoint(x:274,y:402),
                  options:[.drawsBeforeStartingLocation,.drawsAfterEndingLocation])
        for k in 0..<152 {
            let n=Double(k)
            let x=9+(41.873*n+0.415*n*n).truncatingRemainder(dividingBy:398)
            let y=32+(39.212*n+3.927*n*n).truncatingRemainder(dividingBy:310)
            let f=0.23+0.59*pow(cos(n*79.2),2)
            dot(pigment(k%3==0 ? 0xFFE5A3:0xE2E8FF,f),x,y,0.35+0.54*pow(sin(0.76*n),2))
        }
        for (x,y,r) in [(54.0,144.2,3.1),(84.3,72.4,1.97),(253.7,86.6,4.3),(373.5,160.5,1.81),(302.2,285.7,2.8)] {
            dot(pigment(0xFFCE6B,0.08),x,y,2.13*r)
            spark(pigment(0xFFEDB4),x,y,r)
        }
        trace(pigment(0x485485),0,-2,295,[83,309,155,369,423,283],[426,361],[-1,361])
        trace(pigment(0x333D6C),0,-4,334,[142,284,219,375,433,324],[431,361],[-5,361])
        trace(pigment(0x1C274B),0,-4,329,[132,341,332,346,427,311],[427,361],[-3,361])
        trace(pigment(0x8386AA),1,-5,331,[168,331,282,350,429,310])
        let strip=CGRect(x:0,y:0,width:420,height:31)
        NSGradient(colors:[pigment(0x343962),pigment(0x8378A0)])!.draw(in:strip,angle:90)
        trace(pigment(0xFFF1BC),1.87,-1,31,[421,31])
        trace(pigment(0xF0B653),0.77,-1,34,[421,34])
        paperGrain(bounds,0.26)
        onCanvas(163-p.hip.x*zoom,33-p.pin.y*zoom,zoom) {PrinceInk.draw(p)}
    }
    try NSBitmapImageRep(cgImage:picture).representation(using:.png,properties:[:])!
        .write(to:URL(fileURLWithPath:"thread.png"))
    print("Cord",when,"score",best)
}

// A continuous 40 second observation at the shipping speed. The camera is
// enlarged for review only. Nothing within the pose is retimed or hand set.
@MainActor private func reverieProof() async throws {
    let rect=CGRect(x:0,y:0,width:480,height:300)
    let stage=PrinceStage(sky:CGRect(x:22,y:57,width:898,height:128),
                         sea:CGRect(x:22,y:234,width:898,height:154),floorSpace:146)
    let horizon=184.0, zoom=3.9
    var tour=PrinceTour(seed:39)
    for _ in 0..<(1014*60) {tour.advance(1.0/60)}
    let first=tour.pose(stage,PrinceTide())
    precondition(tour.from==3 && tour.atRest && first.reflect>0.99)
    let sky=render(rect) {
        let top=pigment(0x111A36),deep=pigment(0x232E56)
        NSGradient(colors:[top,deep,pigment(0x415282),pigment(0x8585AE),pigment(0xF0BA96)])!
             .draw(from:CGPoint(x:222,y:-9),to:CGPoint(x:256,y:horizon+14),
                   options:[.drawsBeforeStartingLocation,.drawsAfterEndingLocation])
        for i in 0..<166 {
            let k=Double(i)
            let x=11+(91.746*k+17.351*k*k).truncatingRemainder(dividingBy:461)
            let y=7+(19.42*k+3.79*k*k).truncatingRemainder(dividingBy:125)
            let r=0.22+0.43*pow(sin(2.773*k),2)
            let a=0.16+0.61*pow(cos(1.862*k),2)
            dot(pigment(i%3==1 ? 0xFCDA93:0xFFF9DE,a),x,y,r)
        }
        let moonX=93.0, moonY=69.0
        for i in (0...48).reversed() {
            let f=Double(i)/48
            dot(pigment(0xFFDC8B,0.006*(1-f)),moonX,moonY,28+64*f)
        }
        dot(pigment(0xFFE1A2,0.24),moonX,moonY,31.71)
        dot(pigment(0xF6B260),moonX,moonY,28.66)
        dot(pigment(0xFFF5C3),moonX-0.48,moonY-0.79,28.14)
        dot(pigment(0xFFFEE6),moonX-0.58,moonY-1.3,27.51)
        trace(pigment(0xF6D9B2,0.27),0,-1,110,[50,107,58,98,84,101],[159,107,215,106,245,112],
               [166,111,54,115,-1,124])
        trace(pigment(0xD3C6D0,0.55),0,-2,138,[235,134,256,93,316,107],[402,118,406,85,482,102],
               [484,195],[-2,195])
        trace(pigment(0xA694B0),0,-8,143,[59,119,144,145,194,141],[305,113,357,148,487,130],
              [490,188],[-10,191])
        trace(pigment(0x766E99),0,-7,125,[46,121,96,161,187,151],[248,141,301,185,488,157],
              [489,190],[-7,192])
        trace(pigment(0x505D8F),0,-4,144,[110,183,202,180,277,154],
              [337,137,391,154,494,124],[494,190],[-7,194])
        trace(pigment(0x293762),0,-6,156,[79,147,115,182,183,176],
               [272,163,310,155,396,166],[456,174,486,148,487,150],[489,191],[-7,194])
        NSGradient(colors:[pigment(0x676FA0),pigment(0x3E5081),pigment(0x202D55)])!
            .draw(from:CGPoint(x:150,y:horizon),to:CGPoint(x:150,y:303),options:[.drawsAfterEndingLocation])
        trace(pigment(0xFFF1BB),2.3,-1,horizon,[482,horizon])
        trace(pigment(0x343862),1.43,-1,horizon+2.1,[482,horizon+2.1])
        for i in 0..<92 {
            let k=Double(i)
            let w=1.71+6.7*abs(cos(1.493*k))
            let y=horizon+7+95*Double(i)/92
            let x=moonX+sin(4.17*k)*(21+0.16*k)*abs(sin(1.378*k))
            let a=0.23*(1-k/95)+0.08
            trace(pigment(0xFFE1A7,a),0.62,x-w,y,[x+w,y])
        }
        paperGrain(rect,0.26)
    }
    var previous=0.0
    let frames=[72,228,604,715,795,973,1250,1498,1890,2221]
    func frame(_ t:Double)->CGImage {
        while t-previous>1.001/60 {
            tour.advance(1.0/60)
            previous+=1.0/60
        }
        tour.advance(max(0,t-previous));previous=t
        let pose=tour.pose(stage,PrinceTide())
        precondition(tour.atRest && tour.from==3 && abs(pose.hip.x-first.hip.x)<0.1)
        let canvas=render(rect) {
            let ctx=NSGraphicsContext.current!.cgContext
            stamp(sky,in:rect,on:ctx)
            for (i,star) in [(36.5,44.8),(162.7,85.3),(204.4,34.6),(238.5,53.8),(387.4,39.3),
                             (428.7,73.1),(143.9,24.1),(50.1,95.2)].enumerated() {
                let f=Double(i)
                let intensity=0.64+0.35*cos(1.68*t+0.53*sin(0.96*t)+0.92*f)
                let radius=1.45+1.02*intensity+0.87*sin(1.43*f)
                dot(pigment(0xFDCA88,intensity*0.095),star.0,star.1,1.43*radius)
                spark(pigment(0xFEF4BD,intensity),star.0,star.1,radius)
            }
            for j in 0..<6 {
                let k=Double(j)
                let path=CGMutablePath()
                for i in 0...120 {
                    let x=4.02*Double(i)
                    let y=horizon+13+17.8*k+3.6*sin(0.044*x+1.3*t+1.51*k)+2.3*cos(0.03*x-0.69*t+1.85*k)
                    if i==0 {path.move(to:CGPoint(x:x,y:y))} else {path.addLine(to:CGPoint(x:x,y:y))}
                }
                ctx.setStrokeColor(pigment(j%2==0 ? 0xFFEBC1:0xBCEAF3,0.46-0.033*k).cgColor)
                ctx.setLineWidth(j%2==0 ? 0.82:1.12)
                ctx.addPath(path);ctx.strokePath()
            }
            onCanvas(300-first.hip.x*zoom,horizon-stage.sea.minY*zoom,zoom) {PrinceInk.draw(pose)}
        }
        let index=Int((t*60).rounded())
        if frames.contains(index) {
            print("Observation",index,"chin",pose.reflect,"eyes",pose.lookY)
            try! NSBitmapImageRep(cgImage:canvas).representation(using:.png,properties:[:])!
                .write(to:URL(fileURLWithPath:"night-\(index).png"))
        }
        return canvas
    }
    if CommandLine.arguments.contains("--stills") {
        for index in frames {_ = autoreleasepool {frame(Double(index)/60)}}
        return
    }
    try await movie(rect,filename:"reverie.mp4",seconds:40,fps:60){frame(Double($0))}
}

// The tour rehearsal shortens the waits. Only this offline proof uses a fixed seed,
// chosen for a walk past every location. The app never reads a preview file.
@MainActor private func princeProof() async throws {
    let pieces=try JSONDecoder().decode([PreviewControl].self,from:Data(contentsOf:URL(fileURLWithPath:"arrivals.json")))
    let card=pieces.first{$0.kind==0}!, viewport=pieces.first{$0.kind==1}!
    let a=CGRect(x:card.x,y:card.y,width:card.w,height:card.h)
    let b=CGRect(x:viewport.x,y:viewport.y,width:viewport.w,height:RouteLayout.sky(max(300,viewport.h)))
    let stage=PrinceStage(sky:a,sea:b,floorSpace:viewport.h-b.height)
    let screen=try picture("actual.png")
    let crop=CGRect(x:0,y:0,width:CGFloat(screen.width)/2,height:ceil(b.maxY+103))
    let base=screen.cropping(to:crop.applying(CGAffineTransform(scaleX:2,y:2)))!
    let sky=Sailing(a.size,lettering:try picture("type.png"))
    let network=NetworkView(frame:CGRect(x:0,y:0,width:b.width,height:max(300,viewport.h)))
    // These offline captures use the direct, inactive fixture. Keep the
    // route captions consistent with the nebula and its inactive control.
    network.update(status:[:],mode:.direct,enabled:false)
    network.layoutSubtreeIfNeeded()
    let labels=render(CGRect(origin:.zero,size:b.size),clear:true) {network.drawLettering()}
    let host=CALayer()
    host.frame=b
    host.isGeometryFlipped=true
    let concert=RouteConcert(b.size,centers:RouteLayout.centers(b.width),links:[true,false])
    host.addSublayer(concert.root)
    var tour=PrinceTour(seed:13513,timing:.preview)
    var tide=PrinceTide(), elapsed=0.0, seen=Set<Int>()
    var previous = -1
    func backdrop(_ t:CGFloat) {
        let c=NSGraphicsContext.current!.cgContext
        stamp(base,in:crop,on:c)
        onCanvas(a.minX,a.minY) {sky.draw(t)}
        onCanvas(b.minX,b.minY) {
            concert.root.render(in:c)
            stamp(labels,in:CGRect(origin:.zero,size:b.size),on:c)
        }
    }
    func animate(_ t:Double) {
        var m=MusicPreview.frame(at:t.truncatingRemainder(dividingBy:12))
        m.time=t
        m.beat=Int(2*(t+BeatClock.preparation))
        m.beatTime=Double(m.beat)/2
        m.bow=MusicPreview.sweep(t)
        m.accentTime=floor(t)-0.026
        m.regularity=0.94; m.presence=1
        if (t>3.9 && t<7.6) || (t>36 && t<39.6) {
            m.beatTime=t-1.0; m.regularity=0
        }
        concert.update(m,style:.natural,pointer:nil)
    }
    func frame(_ t:CGFloat) -> CGImage {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {CATransaction.commit()}
        let dt=t-elapsed
        elapsed=t
        tour.advance(dt)
        if tour.from != previous {
            print("journey",String(format:"%.2fs",t),tour.from,"to",tour.to)
            previous=tour.from
            seen.insert(previous)
        }
        animate(t)
        let x=stage.x(tour.glide)-b.minX
        tide.follow(concert.tide(at:x),dt:dt)
        let p=tour.pose(stage,tide)
        let picture=render(crop) {
            backdrop(t)
            PrinceInk.draw(p)
        }
        if [120,690,882,1320,1840,2480,3060,3635,3935,4250,4630,5460,5820,6080,6500,6900].contains(Int((t*60).rounded())) {
            let rep=NSBitmapImageRep(cgImage:picture)
            try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"take-\(Int((t*60).rounded())).png"))
        }
        return picture
    }
    let details=CommandLine.arguments.contains("--details")
    if !details && !CommandLine.arguments.contains("--stills") {
        try await movie(crop,filename:"journey.mp4",seconds:120,fps:60,frame)
        precondition(seen.count==6)
    }
    // A fixed camera on each band shows how far the character travels.
    // This sheet exists only in the offline proof. Each band retains its
    // pose for ten seconds and follows a different real horizontal course.
    if details || CommandLine.arguments.contains("--stills") {
        let art=CGRect(x:0,y:0,width:940,height:758)
        let zoom=792.0/a.width
        let centers=[a.minY-12,a.midY,a.maxY+29,b.minY-22,b.midY,b.maxY+39]
        let heights:[Double]=[80,115,77,101,132,99]
        let names=["星云上沿","星云之中","星云下沿","律动上沿","波纹之中","律动下沿"]
        let labels=["追星换座","喷气漫游","挂钩滑行","晃脚听拍","仰泳回转","放绳摆荡"]
        let start:[Double]=[0.05,8.15,15.6,21.12,28.42,36.79]
        let end:[Double]=[6.04,13.02,19.54,25.77,34.01,39.82]
        var samples:[PrinceTour]=[23,122,149,13,25,40].map{PrinceTour(seed:$0,timing:.preview)}
        var response=PrinceTide()
        var prev=0.0
        let poster=render(art) {
            paperGrain(art,0.16)
            StoryWord("自由航行",size:29,color:ink,accent:sea).draw(x:22,y:35)
            spark(gold,161,30,7)
            spark(violetBlue,172,40,3)
            let caption:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:13,weight:.medium),
                                                        .foregroundColor:gray]
            let credit="六处动作分镜    /    停留时间已缩短      ·      MiniGate Solo 3.6.0"
            credit.draw(at:CGPoint(x:art.width-21-credit.size(withAttributes:caption).width,y:28),withAttributes:caption)
            var y=72.0
            for i in 0..<6 {
                let first=StoryWord(names[i],size:19,color:ink,accent:i<3 ? sea:violet)
                let second=StoryWord(labels[i],size:13.5,color:gray,accent:gray)
                let center=y+heights[i]*0.5
                first.draw(x:67-first.width*0.5,y:center-9)
                second.draw(x:67-second.width*0.5,y:center+14)
                y+=heights[i]+12
            }
        }
        func tracks(_ t:CGFloat) -> CGImage {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer {CATransaction.commit()}
            animate(t)
            let dt=t-prev
            prev=t
            for i in 0..<6 {samples[i].advance(dt)}
            response.follow(concert.tide(at:stage.x(samples[4].glide)-b.minX),dt:dt)
            let background=render(crop){backdrop(t)}
            let result=render(art) {
                let c=NSGraphicsContext.current!.cgContext
                stamp(poster,in:art,on:c)
                var y=72.0
                for i in 0..<6 {
                    let tile=CGRect(x:127,y:y,width:792,height:heights[i])
                    let line=NSBezierPath(roundedRect:tile,xRadius:11,yRadius:11)
                    c.saveGState()
                    line.addClip()
                    let phase=start[i]+(end[i]-start[i])*t/10
                    let pose=PrinceJourney.sample(phase,stage,response,motion:t+start[i],glide:samples[i].glide)
                    onCanvas(tile.minX,tile.midY,zoom) {
                        c.translateBy(x:-a.minX,y:-centers[i])
                        if i==3 || i==5 {
                            // Keep partially visible titles out of the two
                            // crops where the lettering would be clipped.
                            if i==5 {
                                c.saveGState()
                                c.clip(to:CGRect(x:b.minX,y:b.maxY,width:b.width,height:128))
                                stamp(background,in:crop,on:c)
                                c.restoreGState()
                            }
                            onCanvas(b.minX,b.minY) {concert.root.render(in:c)}
                        } else {
                            stamp(background,in:crop,on:c)
                        }
                        PrinceInk.draw(pose)
                    }
                    c.restoreGState()
                    line.lineWidth=0.75
                    ink.withAlphaComponent(0.26).setStroke();line.stroke()
                    y+=heights[i]+12
                }
            }
            let index=Int((t*60).rounded())
            if [78,225,414,526].contains(index) {
                try! NSBitmapImageRep(cgImage:result).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"roam-\(index).png"))
            }
            return result
        }
        if details {
            try await movie(art,filename:"details.mp4",seconds:10,fps:60,tracks)
        } else {
            for i in 0...550 where i%5==0 || [78,414,526].contains(i) {
                _ = autoreleasepool { tracks(Double(i)/60) }
            }
        }
    }
    withExtendedLifetime(host){}
}
#endif

@main struct MotionPreview {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        #if MUSIC_PREVIEW
        if CommandLine.arguments.contains("--reverie") {
            try threadStudy()
            try await reverieProof()
            return
        }
        if CommandLine.arguments.contains("--breeze") {
            try await breezeProof()
            return
        }
        if CommandLine.arguments.contains("--prince") {
            try await princeProof()
            return
        }
        if CommandLine.arguments.contains("--music") {
            try await musicProof()
            return
        }
        #endif
        if CommandLine.arguments.contains("--flow") {
            try await flow()
            return
        }
        if CommandLine.arguments.contains("--dawn") {
            try await dawn()
            return
        }
        try await entry()
        try review()
    }
}
