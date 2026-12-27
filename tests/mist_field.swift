// swiftc -parse-as-library -O mac/Mist.swift tests/mist_field.swift -o mist-test
import AppKit
import QuartzCore

@main struct MistTest {
    static func main() {
        var times=[Double]()
        for near in [false,true] {
            let field=MistField(seed:near ? 0x80000:303,near:near)
            var old=field.sheet(0)
            // Every pixel retained by the sliding implementation must agree
            // with freshly evaluating the absolute coordinates of this page.
            for index in 1...6 {
                let start=CACurrentMediaTime()
                let next=field.sheet(index,sliding:old)
                times.append(1000*(CACurrentMediaTime()-start))
                let expected=field.sheet(index)
                precondition(next.dataProvider!.data! as Data == expected.dataProvider!.data! as Data)
                precondition(next.dataProvider!.data! as Data != old.dataProvider!.data! as Data)
                old=next
            }
            let size=MistField.size
            // Exercise hours of wind including the six-second handoff
            // allowance. No reversing, uncovered corners or restart on wrap.
            for index in [0,1,4,37,333,1488,2700,12151] {
                let start=Double(index)*MistField.span
                var last:CGFloat?
                for k in 0...152 {
                    let t=start+Double(k)/4
                    let pose=field.pose(t,index:index)
                    if let last=last {precondition(last>pose.tx)}
                    last=pose.tx
                    if t-start >= MistField.span {
                        let b=field.pose(t,index:index+1)
                        precondition(abs(b.tx-pose.tx-CGFloat(field.advance))<1e-6)
                        precondition(b.ty==pose.ty && b.c==pose.c && b.d==pose.d)
                    }
                    for w:CGFloat in [764,896,1054,1920,5120] {
                        for h:CGFloat in [126,146] {
                            let fit=MistField.fit(w).inverted()
                            for x:CGFloat in [0,w] {
                                for y:CGFloat in [0,h] {
                                    let p=CGPoint(x:x,y:y-h/2+size.height/2).applying(fit).applying(pose.inverted())
                                    precondition(p.x>1 && p.x<size.width-1 && p.y>1 && p.y<size.height-1)
                                }
                            }
                        }
                    }
                }
            }
        }
        print("Continuous motion, texture overlap and 5 widths passed. Average incremental ms per layer",times.reduce(0,+)/Double(times.count))
    }
}
