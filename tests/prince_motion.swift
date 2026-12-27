// swiftc -parse-as-library -O mac/{Theme,Prince,PrinceInk}.swift tests/prince_motion.swift -o rig
import AppKit

private func distance(_ a:CGPoint,_ b:CGPoint)->Double {hypot(a.x-b.x,a.y-b.y)}

@main struct PrinceTest {
    static func stage(_ w:Double,_ h:Double,_ gap:Double,free:Double=115) -> PrinceStage {
        let a=CGRect(x:22,y:gap+8,width:w,height:h)
        let b=CGRect(x:22,y:a.maxY+gap,width:w,height:h==148 ? 208:154)
        return PrinceStage(sky:a,sea:b,floorSpace:free)
    }

    static func sheet(_ stages:[PrinceStage],_ times:[Double],columns:Int,name:String) throws {
        let scale=3, width=136, height=110
        let w=columns*width, h=(times.count+columns-1)/columns*height
        let c=CGContext(data:nil,width:w*scale,height:h*scale,bitsPerComponent:8,bytesPerRow:w*scale*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x:0,y:CGFloat(h*scale));c.scaleBy(x:CGFloat(scale),y:-CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:c,flipped:true)
        for (i,t) in times.enumerated() {
            let scene=stages[i%stages.count]
            let p=PrinceJourney.sample(t,scene)
            let cell=CGRect(x:i%columns*width,y:i/columns*height,width:width,height:height)
            c.saveGState()
            c.clip(to:cell.insetBy(dx:0.4,dy:0.4))
            paper.setFill();cell.fill()
            onCanvas(cell.midX-p.hip.x,cell.midY+9-p.hip.y) {
                rounded(scene.sky,13,pigment(0x354779),ink,1.6)
                rounded(scene.sea,7,pigment(0xB6CDF2),pigment(0x7182B4),0.95)
                PrinceInk.draw(p)
            }
            let a:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedDigitSystemFont(ofSize:7.5,weight:.semibold),
                                                .foregroundColor:NSColor.white,.backgroundColor:ink]
            String(format:" %.2f ",t).draw(at:CGPoint(x:cell.minX+2,y:cell.maxY-13),withAttributes:a)
            c.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        let rep=NSBitmapImageRep(cgImage:c.makeImage()!)
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name+".png"))
    }

    static func sample(_ stage:PrinceStage, _ hz:Double, audit:Bool) {
        var last=PrinceJourney.sample(0,stage)
        var worst=[String:Double](), location=[String:Double]()
        var maxError=0.0, signedGap=Double.infinity
        for n in 1...Int(PrinceJourney.duration*hz) {
            let t=Double(n)/hz
            let q=PrinceJourney.sample(t,stage)
            func check(_ label:String,_ a:CGPoint,_ b:CGPoint) {
                let dx=distance(a,b)
                precondition(dx.isFinite)
                if dx>worst[label,default:0] { worst[label]=dx; location[label]=t }
            }
            check("hip",last.hip,q.hip)
            check("head",last.project(last.head),q.project(q.head))
            check("glass",last.project(last.glass),q.project(q.glass))
            if q.reflect==1 {precondition(distance(q.arm(1).tip,q.chin)<1)}
            if q.handle==1 {maxError=max(maxError,distance(q.arm(-1).tip,q.latch))}
            if q.cast==1 && q.hold==1 {
                precondition(distance(q.arm(q.hand).tip,q.grip)<0.00001)
            }
            for side:Double in [-1,1] {
                let u=last.arm(side), v=q.arm(side)
                let a=last.leg(side), b=q.leg(side)
                precondition(abs(v.proximal-PrinceSize.arm)<0.000001 && abs(v.distal-PrinceSize.arm)<0.000001)
                precondition(abs(b.proximal-PrinceSize.thigh)<0.000001 && abs(b.distal-PrinceSize.shin)<0.000001)
                check("elbow",last.project(u.joint),q.project(v.joint))
                check("wrist",last.project(u.tip),q.project(v.tip))
                check("boot",last.project(a.tip),q.project(b.tip))
                signedGap=min(signedGap,q.project(q.head).y-18*q.scale)
            }
            last=q
        }
        print("width",stage.sky.width,"Hz",hz,"max step in pt",worst.keys.sorted().map {
            String(format:"%@ %.3f@%.3f",$0,worst[$0]!,location[$0]!)
        }.joined(separator:" "),"latch",maxError,"top clearance",signedGap)
        if audit {
            precondition(maxError<0.001 && signedGap>0)
            precondition((worst.values.max() ?? 0)*hz<650)
        }
    }

    static func hour() {
        var histogram=[Int:Int](), count=0, motion=0.0, stops=0.0
        var low=[Double](repeating:2000,count:6), high=[Double](repeating:0,count:6)
        var least = 100, most=0, start=Set<Int>(), moving=0.0, total=0.0
        let hours=1200
        var localTime=0.0, smallestShare=1.0
        var within=[Double](repeating:0,count:6), gliding=within
        for seed in 0..<hours {
            var t=PrinceTour(seed:UInt64(seed))
            var cursor=0.0, here=0.0
            var changes=0, last = -1
            start.insert(t.from)
            for _ in 0..<3600 {
                if last != t.from {
                    if last != -1 {changes+=1}
                    last=t.from
                    let d=t.visitDuration
                    low[last]=min(low[last],d)
                    high[last]=max(high[last],d)
                    count+=1
                    stops+=d; motion+=t.travelDuration
                    // Only count the part of the last visit inside this hour.
                    here+=max(0,min(d,3600-cursor))
                    cursor+=d+t.travelDuration
                }
                if t.atRest {
                    total+=1
                    within[t.from]+=1
                    if abs(t.glide.velocity)>0.001 {moving+=1;gliding[t.from]+=1}
                }
                t.advance(1)
            }
            if last != t.from {changes+=1}
            precondition(here>0 && here<=3600)
            localTime+=here
            smallestShare=min(smallestShare,here/3600)
            least=min(least,changes);most=max(most,changes)
            histogram[changes,default:0]+=1
        }
        print("Panel 1200 hours",histogram,"mean stay",stops/Double(count),"mean passage",motion/Double(count),
              "share of local activity",stops/(stops+motion),"travelling within a landscape",moving/total)
        print("Panel min/max seconds",low,high)
        print("First hour, mean seconds in place",localTime/Double(hours),
              "minimum share",smallestShare,"horizontal pauses by place",
              within.indices.map {1-gliding[$0]/within[$0]})
        precondition(smallestShare>0.98 && within.allSatisfy{$0>0})
        precondition(start.count==6 && least>=2 && most<=4)
        precondition(low.min()!>=720 && high.max()!<=1200 && stops/(stops+motion)>0.98)
        precondition(moving/total>0.14 && moving/total<0.73)
    }
    static func pacing() {
        var count=0, travel=0.0, linger=0.0
        var low=[Double](repeating:100,count:6), high=[Double](repeating:0,count:6)
        var times=[Double](repeating:0,count:6)
        var moving=0.0, waiting=0.0
        for seed in 0..<160 {
            var tour=PrinceTour(seed:UInt64(seed),timing:.preview)
            var last = -1
            for _ in 0..<(300*12) {
                if last != tour.from {
                    let i=tour.from, d=tour.visitDuration
                    travel+=tour.travelDuration
                    linger+=d; count+=1
                    low[i]=min(low[i],d); high[i]=max(high[i],d)
                    times[i]+=d; last=i
                }
                if tour.atRest {
                    waiting+=1
                    if abs(tour.glide.velocity)>0.01 {moving+=1}
                }
                tour.advance(1.0/12)
            }
        }
        print("Preview visits",count,"mean local seconds",linger/Double(count),"travel",travel/Double(count),
              "local share",linger/(linger+travel),"moving while lingering",moving/waiting)
        print("Preview range",low,high)
        precondition(low.min()!>=5.5 && high.max()!<12.0 && times.min()!>1700)
        precondition(linger/(linger+travel)>0.37 && moving/waiting>0.58)
        var trailer=PrinceTour(seed:13513,timing:.preview)
        var previous = -1
        for i in 0...7200 {
            if previous != trailer.from {
                print("Screen take",Double(i)/60,trailer.from,trailer.to)
                previous=trailer.from
            }
            trailer.advance(1.0/60)
        }
    }

    // One uninterrupted hour at native speed per scene, with a changing
    // tide. The short rehearsal covers the edges much more frequently but
    // cannot exercise the quieter business between arrivals.
    static func watch(strict:Bool) {
        var peak=0.0, label="", error=0.0, gripError=0.0, steps=0
        var quiet=0, support=0, standing=0, sealed=0, lifts=0
        var lowest=1000.0, whereLow="", separation=100.0
        var minX=[Double](repeating:1,count:6), maxX=[Double](repeating:0,count:6)
        for area in 0..<6 {
            let seed=UInt64((0..<120).first{PrinceTour(seed:UInt64($0)).from==area}!)
            var tour=PrinceTour(seed:seed)
            let s=stage(area%2==0 ? 766:898,128,49,free:[25.0,40,54,70,84,146][area])
            var tide=PrinceTide(), was=tour.pose(s,PrinceTide())
            let hz=120.0
            var tail=was.project(PrinceScarf(was).points.last!)
            func measure(_ key:String,_ a:CGPoint,_ b:CGPoint,_ t:Double) {
                let e=distance(a,b)
                if e>peak {peak=e;label="\(key) seed \(seed) at \(t) scene \(tour.from)→\(tour.to)"}
            }
            func room(_ key:String,_ v:CGPoint,_ t:Double) {
                let clearance=s.sea.maxY+s.floorSpace-1-v.y
                if clearance<lowest {lowest=clearance;whereLow="\(key) seed \(seed) at \(t) scene \(tour.from)→\(tour.to)"}
            }
            for i in 1...Int(3600*hz) {
                let t=Double(i)/hz
                tour.advance(1/hz)
                tide.follow(PrinceTide(lift:0.137*s.sea.height*sin(t*3.62),slope:0.26*cos(2.12*t),
                   beat:pow(max(0,sin(t*12.85)),3),spray:0.94),dt:1/hz)
                let p=tour.pose(s,tide)
                let tip=p.project(PrinceScarf(p).points.last!)
                measure("chest",p.hip,was.hip,t)
                measure("face",p.project(p.head),was.project(was.head),t)
                measure("chin",p.project(p.chin),was.project(was.chin),t)
                measure("scarf",tip,tail,t)
                room("scarf",tip,t)
                if tour.atRest {
                    let f=tour.from
                    let x=(p.hip.x-s.sky.minX)/s.sky.width
                    minX[f]=min(minX[f],x);maxX[f]=max(maxX[f],x)
                    if p.quiet>0.9 {quiet+=1}
                    if p.stand>0.99 {standing+=1}
                    if p.remove>0.99 {lifts+=1}
                    if p.helmet==1 && p.remove==0 {sealed+=1}
                }
                if p.handle==1 {gripError=max(gripError,distance(p.arm(-1).tip,p.latch))}
                if p.cast==1 && p.hold==1 {
                    gripError=max(gripError,distance(p.arm(p.hand).tip,p.grip))
                    separation=min(separation,distance(p.leg(-1).tip,p.leg(1).tip))
                }
                if p.reflect==1 {
                    support+=1
                    precondition(distance(p.arm(1).tip,p.chin)<1)
                }
                for sign:Double in [-1,1] {
                    let a=p.arm(sign),b=p.leg(sign),old=was.arm(sign),leg=was.leg(sign)
                    error=max(error,abs(a.proximal-PrinceSize.arm),abs(a.distal-PrinceSize.arm))
                    error=max(error,abs(b.proximal-PrinceSize.thigh),abs(b.distal-PrinceSize.shin))
                    measure("elbow",p.project(a.joint),was.project(old.joint),t)
                    measure("hand",p.project(a.tip),was.project(old.tip),t)
                    measure("boot",p.project(b.tip),was.project(leg.tip),t)
                    measure("knee",p.project(b.joint),was.project(leg.joint),t)
                    room("boot",p.project(b.tip),t)
                    room("hand",p.project(a.tip),t)
                }
                was=p; tail=tip; steps+=1
            }
        }
        print("Panel steps",steps,"maximum step",peak,label,"bone error",error,"latch error",gripError)
        print("Panel quiet",quiet,"chin supported",support,"standing",standing,"helmet lifted",lifts,"helmet on",sealed)
        print("Panel lower clearance",lowest,whereLow,"hanging separation",separation)
        print("Panel horizontal range",minX,maxX)
        if strict {
            precondition(peak<4.5 && error<1e-6 && gripError<1e-5 && separation>2.5)
            precondition(support>50000 && quiet>steps/2 && standing>500 && min(lifts,sealed)>12000)
            precondition(minX.max()!<0.16 && maxX.min()!>0.83 && lowest>1.1)
        }
    }

    // Evaluate intermediate heights, notably the transition from sideways
    // hanging to a vertical pose below the lower picture.
    static func rail(strict:Bool) {
        var minY=Double.infinity, state="", count=0
        for margin in stride(from:25.0,through:121,by:2) {
            let s=stage(766,128,49,free:margin)
            var local=1000.0, which=0, phase=0.0, moment=0.0
            for i in 0..<640 {
                let t=27.0+Double(i)/40
                for j in 0..<18 {
                    let e=Double(j)*1.786+t
                    let g=PrinceGlide.demo(e)
                    let p=PrinceJourney.sample(t,s,PrinceTide(lift:21.098,slope:0.26*sin(e),beat:j%3==0 ? 0:0.88,spray:1),motion:e,glide:g)
                    var points=[p.project(p.head).y+12*p.scale,p.project(p.chin).y+1]
                    for k:Double in [-1,1] {
                        let foot=p.leg(k)
                        let wrist=p.arm(k)
                        points.append(p.project(foot.tip).y+5*p.scale)
                        points.append(p.project(wrist.tip).y+3*p.scale)
                        points.append(p.project(wrist.joint).y+2.8*p.scale)
                    }
                    let scarf=PrinceScarf(p).points
                    for k in 0..<scarf.count {
                        points.append(p.project(scarf[k]).y+(k==scarf.count-1 ? 4.9:3.16)*p.scale)
                    }
                    let index=points.enumerated().max{$0.element<$1.element}!
                    let clearance=s.sea.maxY+s.floorSpace-1-index.element
                    if clearance<local {local=clearance;which=index.offset;phase=t;moment=e}
                    if clearance<minY {minY=clearance;state="margin \(margin) phase \(t) motion \(e) part \(index.offset)"}
                    count+=1
                }
            }
            if local<0 {print("Rail risk",margin,local,which,phase,moment)}
        }
        print("Rail sample count",count,"minimum conservative margin",minY,state)
        if strict {precondition(minY>0)}
    }
    // Compare real residences and their hand-offs on three callback
    // schedules. Every sixth 120 Hz sample has a counterpart on the other
    // two timelines. Include a full hour rather than extrapolating from
    // the short rehearsal.
    static func horizon() {
        var checked=0, worst60=0.0, worstJitter=0.0, largestDelay=0.0
        let s=stage(898,128,49,free:146)
        for seed:UInt64 in [0,9,1,39,2,8] {
            var a=PrinceTour(seed:seed), b=a, irregular=a
            var last = -1, heading=true
            for i in 0..<(3600*20) {
                if seed==39 && (a.from != last || a.atRest != heading) {
                    let seconds=i/20
                    print("Sample hour",String(format:"%02d:%02d",seconds/60,seconds%60),
                          a.atRest ? "staying":"leaving",a.from,"towards",a.to)
                    heading=a.atRest; last=a.from
                }
                for _ in 0..<6 {a.advance(1.0/120)}
                for _ in 0..<3 {b.advance(1.0/60)}
                for step in [1.0,3.0,2.0] {irregular.advance(step/120)}
                precondition(a.from==b.from && a.from==irregular.from && a.to==irregular.to && a.to==b.to)
                let q=a.pose(s,PrinceTide()), r=b.pose(s,PrinceTide()), k=irregular.pose(s,PrinceTide())
                let thread=q.project(PrinceScarf(q).points.last!)
                func displacement(_ p:PrincePose)->Double {
                    let outer=distance(thread,p.project(PrinceScarf(p).points.last!))
                    return max(outer,distance(q.hip,p.hip),distance(q.project(q.head),p.project(p.head)),
                               distance(q.project(q.arm(1).tip),p.project(p.arm(1).tip)),
                               distance(q.project(q.arm(-1).tip),p.project(p.arm(-1).tip)))
                }
                worst60=max(worst60,displacement(r))
                worstJitter=max(worstJitter,displacement(k))
                largestDelay=max(largestDelay,abs(a.clock-b.clock),abs(a.clock-irregular.clock))
                checked+=1
            }
        }
        print("Native hours",checked,"60 vs 120 point error",worst60,"irregular error",worstJitter,
              "clock drift seconds",largestDelay)
        precondition(worst60<0.25 && worstJitter<0.3 && largestDelay<0.00001)
    }
    static func main() throws {
        let stages=[stage(898,128,49,free:146),stage(766,128,49,free:25),stage(1056,148,57),stage(766,148,57)]
        let inspect=CommandLine.arguments.contains("--sheet")
        if CommandLine.arguments.contains("--rail") {rail(strict:!inspect)}
        if CommandLine.arguments.contains("--watch") {watch(strict:!inspect)}
        if CommandLine.arguments.contains("--compare-hour") {horizon()}
        if CommandLine.arguments.contains("--only") {return}
        hour()
        pacing()
        journeys(stages,strict:!inspect)
        roaming(stages,strict:!inspect)
        framerate(stages[2],strict:!inspect)
        cloth(stages,strict:!inspect)
        if CommandLine.arguments.contains("--residence") {
            _ = NSApplication.shared
            for area in 0..<6 {
                let seed=UInt64((0..<120).first{PrinceTour(seed:UInt64($0)).from==area}!)
                let s=stage(area%2==0 ? 766:898,128,49,free:[25.0,40,54,70,84,146][area])
                self.inspect(s,seed:seed,strict:!inspect,realtime:true)
            }
        }
        if CommandLine.arguments.contains("--ink") {
            _ = NSApplication.shared
            let rounds=CommandLine.arguments.contains("--extended") ? 5:1
            for j in 0..<rounds {
                for (i,s) in stages.enumerated() {self.inspect(s,seed:UInt64(i+4*j),strict:!inspect)}
            }
        }
        if inspect {
            _ = NSApplication.shared
            try sheet([stages[0]],[23.83,24.29,24.74,24.98,25.16,25.47,25.78,26.02,26.17,26.31,26.56,26.79],columns:4,name:"wind")
            try sheet([stages[0]],[1.4,2.72,4.16,6.92,9.55,12.63,15.24,17.28,20.33,23.5,27.4,29.5,31.44,34.95,36.2,38.45,41.0,42.87,45.33,47.23],columns:4,name:"rig")
            try sheet([stages[0]],[2.08,2.33,2.63,2.74,2.85,3.1,3.25,3.65,14.9,15.16,15.55,16.23,26.55,27.0,27.22,27.56,35.4,36.15,36.61,37.1],columns:4,name:"joins")
        }
        for scene in stages {
            for hz:Double in [60,120,480] {sample(scene,hz,audit:!inspect)}
        }
    }
}

extension PrinceTest {
    // Inspect the actual ink of the character in the small layer.
    private static func inspect(_ stage:PrinceStage,seed:UInt64,strict:Bool,realtime:Bool=false) {
        let a=stage.sky,b=stage.sea
        let r=CGRect(x:0,y:0,width:176,height:160)
        let ctx=CGContext(data:nil,width:176,height:160,bitsPerComponent:8,bytesPerRow:176*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x:0,y:160);ctx.scaleBy(x:1,y:-1)
        let data=ctx.data!.assumingMemoryBound(to:UInt8.self)
        // Passing in front of text is intentional. The bounds to enforce
        // are the actual content area, scroll clip and the small drawing tile.
        let viewBottom=b.maxY+stage.floorSpace-1
        let obstacles=[
            "outside left":CGRect(x:-500,y:-500,width:500,height:1200),
            "outside right":CGRect(x:a.maxX+22,y:-500,width:500,height:1200),
            "outside bottom":CGRect(x:0,y:viewBottom,width:a.maxX+22,height:350),
            "outside top":CGRect(x:0,y:-130,width:1500,height:130)
        ]
        var counts=[String:Int](), peaks=[String:Int](), times=[String:Double]()
        // Flood from the belt, using edge-adjacent pixels only. Detached
        // embers, glints and droplets are fine. The head, the centre of each
        // glove and boot, and the hook while taut must be reachable through
        // painted material. This supplements (and cannot be replaced by)
        // checking the mathematical lengths of the two-link chains.
        let width=ctx.width,height=ctx.height
        var reached=[Int](repeating:-1,count:width*height)
        var queue=[Int](repeating:0,count:width*height)
        var breaks=[String:Int]()
        func connected(_ p:PrincePose,at off:CGPoint,frame:Int) {
            func index(_ world:CGPoint) -> Int {
                let x=Int(floor(world.x-off.x)), y=Int(floor(world.y-off.y))
                precondition(x>0 && x<width-1 && y>0 && y<height-1)
                return x+y*width
            }
            var finish=0
            func add(_ i:Int) {
                if reached[i] != frame && data[4*i+3]>76 {
                    reached[i]=frame
                    queue[finish]=i
                    finish+=1
                }
            }
            add(index(p.hip))
            var start=0
            while start<finish {
                let i=queue[start]
                start+=1
                if i%width>0 {add(i-1)}
                if i%width<width-1 {add(i+1)}
                if i>=width {add(i-width)}
                if i<width*(height-1) {add(i+width)}
            }
            func expect(_ name:String, _ world:CGPoint) {
                if reached[index(world)] != frame {
                    breaks[name,default:0]+=1
                    if breaks[name]==1 {print("Disconnected",name,"phase",p.phase,"frame",frame,"seed",seed)}
                }
            }
            expect("head",p.project(p.head))
            for s:Double in [-1,1] {
                expect("elbow",p.project(p.arm(s).joint))
                expect("knee",p.project(p.leg(s).joint))
            }
            expect("left glove",p.project(p.arm(-1).tip))
            expect("right glove",p.project(p.arm(1).tip))
            expect("left shoe",p.project(p.leg(-1).tip))
            expect("right shoe",p.project(p.leg(1).tip))
            if p.reflect==1 {
                expect("palm under chin",p.project(p.chin))
                precondition(distance(p.arm(1).tip,p.chin)<1)
            }
            let fabric=PrinceScarf(p).points
            expect("scarf root",p.project(fabric[0]))
            expect("scarf middle",p.project(fabric[fabric.count/2]))
            expect("scarf end",p.project(fabric[fabric.count-2]))
            if p.cast==1 {expect("hook",p.pin)}
            if p.remove==1 {expect("visor",p.project(p.latch))}
        }
        var tour=PrinceTour(seed:seed,timing:realtime ? .panel:.preview)
        var tide=PrinceTide()
        let hz=realtime ? 2.0:30.0, seconds=realtime ? 3600.0:145.0
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:true)
        for i in 0..<Int(hz*seconds) {
            let elapsed=Double(i)/hz
            tour.advance(1/hz)
            tide.follow(PrinceTide(lift:0.137*b.height*sin(elapsed*3.2),slope:0.26*cos(elapsed*2.7),
                beat:pow(max(0,sin(elapsed*12.57)),3),spray:0.98),dt:1/hz)
            let pose=tour.pose(stage,tide)
            let off=CGPoint(x:floor(pose.hip.x)-88,y:floor(pose.hip.y)-80)
            autoreleasepool {
                ctx.clear(r)
                onCanvas(-off.x,-off.y) {PrinceInk.draw(pose)}
            }
            connected(pose,at:off,frame:i)
            let frame=PrinceSize.tile.offsetBy(dx:floor(pose.hip.x),dy:floor(pose.hip.y))
            let boundary=CGRect(origin:off,size:r.size)
            var boxes=obstacles
            boxes["left clip"]=CGRect(x:off.x,y:off.y,width:frame.minX-off.x,height:r.height)
            boxes["right clip"]=CGRect(x:frame.maxX,y:off.y,width:boundary.maxX-frame.maxX,height:r.height)
            boxes["top clip"]=CGRect(x:off.x,y:off.y,width:r.width,height:frame.minY-off.y)
            boxes["bottom clip"]=CGRect(x:off.x,y:frame.maxY,width:r.width,height:boundary.maxY-frame.maxY)
            for (name,box) in boxes {
                let check=r.intersection(box.offsetBy(dx:-off.x,dy:-off.y).integral)
                if check.isEmpty {continue}
                var n=0
                for y in Int(check.minY)..<Int(check.maxY) {
                    for x in Int(check.minX)..<Int(check.maxX) {
                        if data[4*(y*width+x)+3]>76 {n+=1}
                    }
                }
                if n>0 {
                    counts[name,default:0]+=1
                    if n>peaks[name,default:0] {peaks[name]=n;times[name]=pose.phase}
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        print("Ink width",a.width,"seed",seed,"clipped frames",counts,"peak px",peaks,"phase",times)
        print("Connectivity frames",Int(hz*seconds),"breaks",breaks)
        if strict {precondition(counts.isEmpty && breaks.isEmpty)}
    }
    // Only classify a frame while the character is actually performing that
    // action. Crossing a panel while changing layers earns no coverage.
    static func zone(_ p:PrincePose,_ stage:PrinceStage)->Int? {
        if p.sit>0.99 && abs(p.hip.y-stage.sky.minY)<9 {return 0}
        if p.orbit>0.75 {return 1}
        if p.hold==1 && p.cast==1 && p.hand>0 {return 2}
        if p.sit>0.99 && abs(p.hip.y-stage.sea.minY)<9 {return 3}
        if p.swim>0.98 {return 4}
        if p.hold==1 && p.cast==1 && p.hand<0 {return 5}
        return nil
    }
    private struct Reach {
        var low=Double.infinity,high = -Double.infinity
        var thirds=Set<Int>(), west=0, east=0
        mutating func add(_ x:Double,_ d:Double) {
            low=min(low,x)
            high=max(high,x)
            thirds.insert(Int(x*3))
            if d>0.55 { east+=1 }
            if d < -0.55 { west+=1 }
        }
        var spread:Double {max(0,high-low)}
    }
    static func roaming(_ stages:[PrinceStage],strict:Bool) {
        var ranges=[Reach](repeating:Reach(),count:6)
        var longest=[Double](repeating:0,count:6)
        var single=[Int](repeating:0,count:6),long=[Int](repeating:0,count:6)
        var maxSlide=0.0
        for seed in 0..<160 {
            let stage=stages[seed%stages.count]
            var tour=PrinceTour(seed:UInt64(seed),timing:.preview)
            var current:Int?,one=Reach()
            var previous=tour.glide
            func note() {
                if let zone=current {
                    longest[zone]=max(longest[zone],one.spread)
                    single[zone]+=1
                    if one.spread>=0.33 {long[zone]+=1}
                }
            }
            for _ in 0..<2400 {
                tour.advance(1/12)
                let g=tour.glide
                precondition(g.u >= -1e-8 && g.u<=1.00000001 && previous.distance<=g.distance+1e-8)
                maxSlide=max(maxSlide,abs(g.u-previous.u)*12)
                previous=g
                let p=tour.pose(stage,PrinceTide())
                if p.swim>0.98 {precondition(abs(p.hip.x-stage.x(g))<1e-6)}
                let z=zone(p,stage)
                if z != current {
                    note()
                    one=Reach()
                    current=z
                }
                if let i=z {
                    let frame=i<3 ? stage.sky:stage.sea
                    let x=(p.hip.x-frame.minX)/frame.width
                    ranges[i].add(x,p.drift)
                    one.add(x,p.drift)
                }
            }
            note()
        }
        for i in ranges.indices {
            let r=ranges[i]
            print(String(format:"Roam %d mid-body x %.2f to %.2f percent, best visit %.1f percent, crossed >= 1/3 %d of %d visits, west/east %d/%d",i,r.low*100,r.high*100,longest[i]*100,long[i],single[i],r.west,r.east))
            if strict {
                precondition(r.low<0.13 && r.high>0.87 && longest[i]>=0.56)
                precondition(r.west>1000 && r.east>1000 && r.thirds==Set(0..<3))
            }
        }
        print("Max horizontal fraction per second",maxSlide)
        if strict {precondition(maxSlide<0.33)}
    }
    // Run the same route at two refresh rates, including changes of
    // direction and the shortcut. Both displays must reach the same point.
    static func framerate(_ stage:PrinceStage,strict:Bool) {
        var extreme=0.0, gap=0.0, samples=0
        for seed in 0..<16 {
            var a=PrinceTour(seed:UInt64(seed),timing:.preview)
            var b=PrinceTour(seed:UInt64(seed),timing:.preview)
            for _ in 0..<7200 {
                a.advance(1.0/60)
                b.advance(1.0/120)
                b.advance(1.0/120)
                let h=a.pose(stage,PrinceTide()), k=b.pose(stage,PrinceTide())
                extreme=max(extreme,distance(h.hip,k.hip))
                gap=max(gap,distance(h.project(h.head),k.project(k.head)))
                samples+=1
            }
        }
        print("60 vs 120 Hz common instants",samples,"max hip error pt",extreme,"max head error pt",gap)
        if strict {precondition(extreme<0.1 && gap<0.15)}
    }
    // A cloth point anchored to the collar must keep its length and its
    // position at a particular time, even on a variable-rate display.
    static func cloth(_ stages:[PrinceStage], strict:Bool) {
        var maximum=0.0, segmentError=0.0, lowest=Double.infinity, place=""
        var at60=0.0, variable=0.0, turns=0, delay=0.0, restLift=0.0
        var checked=0, total=0, standing=0, footGap=0.0
        for seed in 0..<24 {
            let stage=stages[seed%stages.count]
            var a=PrinceTour(seed:UInt64(seed),timing:.preview), b=a, v=a
            var prior=a.pose(stage,PrinceTide())
            var previous=PrinceScarf(prior).points
            var water=PrinceTide()
            for i in 1...18000 {
                let t=Double(i)/120
                a.advance(1/120.0)
                water.follow(PrinceTide(lift:0.137*stage.sea.height*sin(t*4.4),slope:0.26*cos(t*3.2),
                    beat:pow(max(0,sin(12.4*t)),2),spray:1),dt:1/120)
                let p=a.pose(stage,water)
                if p.stand>0.99999 && p.phase<25.91 {
                    let shoe=max(p.project(p.leg(-1).tip).y,p.project(p.leg(1).tip).y)
                    footGap=max(footGap,abs(shoe+PrinceSize.sole*p.scale-0.71-stage.sea.minY))
                    standing+=1
                }
                let f=PrinceScarf(p).points
                precondition(distance(f[0],PrinceSize.collar)<1e-6)
                let tip=p.project(f.last!)
                for k in 1..<f.count {
                    let world=p.project(f[k])
                    let error=abs(distance(f[k-1],f[k])-PrinceScarf.length/Double(PrinceScarf.sections))
                    segmentError=max(segmentError,error)
                    let step=distance(world,prior.project(previous[k]))
                    precondition(step.isFinite && error.isFinite)
                    if step>maximum {
                        maximum=step
                        place="seed \(seed) phase \(p.phase) route \(a.from)→\(a.to) t=\(t)"
                    }
                    lowest=min(lowest,stage.sea.maxY+stage.floorSpace-world.y)
                }
                if i%2==0 {
                    b.advance(1/60.0)
                    let pb=b.pose(stage,water)
                    at60=max(at60,distance(tip,pb.project(PrinceScarf(pb).points.last!)))
                    checked+=1
                }
                if i%6==1 || i%6==4 || i%6==0 {
                    let n=i%6==1 ? 1:(i%6==4 ? 3:2)
                    v.advance(Double(n)/120)
                    let pv=v.pose(stage,water)
                    variable=max(variable,distance(tip,pv.project(PrinceScarf(pv).points.last!)))
                }
                if abs(p.drift)<0.08 && abs(p.breeze.tip)>0.29 {turns+=1}
                delay=max(delay,abs(p.drift-p.breeze.tip))
                if abs(p.drift)<0.001 && abs(p.breeze.tip)<0.02 && p.sit>0.99 {
                    restLift=max(restLift,abs(tip.x-p.project(f[0]).x))
                }
                total+=1
                prior=p
                previous=f
            }
        }
        print("Full stance",standing,"sampled contacts, max sole error",footGap)
        if strict {precondition(standing>500 && footGap<0.02)}
        print("Scarf",total,"frames, max step",maximum,place,"length error",segmentError,"bottom clearance",lowest)
        print("Scarf at",checked,"60/120 instants, worst tip delta",at60,"variable delta",variable,"trailing frames",turns,"max lag",delay,"rest span",restLift)
        if strict {
            precondition(segmentError<1e-6 && maximum<6.5 && lowest>2.4)
            precondition(at60<0.12 && variable<0.23 && turns>100 && restLift>26)
        }
    }
    static func journeys(_ stages:[PrinceStage],strict:Bool) {
        var paths=Set<String>(),seen=Set<Int>(),worst=0.0,worstGap=0,details=""
        for seed in 0..<1200 {
            var tour=PrinceTour(seed:UInt64(seed),timing:.preview)
            seen.insert(tour.from)
            var history=[Int](repeating:0,count:6)
            var last = -1, turns=0
            for _ in 0..<300 {
                let f=tour.from
                if f != last {
                    turns+=1
                    worstGap=max(worstGap,turns-history[f])
                    history[f]=turns
                    last=f
                    paths.insert("\(tour.from)→\(tour.to)")
                }
                tour.advance(1)
            }
            precondition(history.allSatisfy{$0>0})
        }
        print("Starts",seen.sorted(),"paths",paths.sorted(),"longest gap in stops",worstGap)
        precondition(paths.count==14 && seen.count==6 && worstGap<=12)
        for seed in 0..<24 {
            let scene=stages[seed%stages.count]
            var tour=PrinceTour(seed:UInt64(seed),timing:.preview)
            var last=tour.pose(scene,PrinceTide())
            var tide=PrinceTide()
            for n in 1...18000 {
                let d=Double(n)/120
                tour.advance(1/120.0)
                tide.follow(PrinceTide(lift:0.137*scene.sea.height*sin(d*4.4),slope:0.26*cos(d*3.2),beat:pow(max(0,sin(12.4*d)),2),spray:1),dt:1/120)
                let v=tour.pose(scene,tide)
                func step(_ label:String,_ a:CGPoint,_ b:CGPoint) {
                    let delta=distance(a,b)
                    precondition(delta.isFinite)
                    if delta>worst { worst=delta; details="\(label) seed \(seed) phase \(v.phase) route \(tour.from)→\(tour.to)" }
                }
                step("hip",last.hip,v.hip)
                step("head",last.project(last.head),v.project(v.head))
                step("latch",last.project(last.latch),v.project(v.latch))
                if v.handle==1 {precondition(distance(v.latch,v.arm(-1).tip)<0.00001)}
                for s:Double in [-1,1] {
                    let a=last.arm(s),b=v.arm(s)
                    let l=last.leg(s),r=v.leg(s)
                    step("hand",last.project(a.tip),v.project(b.tip))
                    step("elbow",last.project(a.joint),v.project(b.joint))
                    step("boot",last.project(l.tip),v.project(r.tip))
                }
                last=v
            }
        }
        print("432000 steps, 120 Hz, worst",worst,details)
        precondition(!strict || worst<4.5)
    }
}
