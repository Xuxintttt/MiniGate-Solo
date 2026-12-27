import AppKit

@MainActor
func verifyPrivacyLayout(window:NSWindow,entry:InkButton,privacy:LocationPrivacy) {
    func png(_ v:NSView,_ name:String) {
        let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
        v.cacheDisplay(in:v.bounds,to:rep)
        let ctx=NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=ctx
        sheet.setFill()
        NSRect(x:0,y:0,width:rep.pixelsWide,height:rep.pixelsHigh).fill(using:.destinationOver)
        NSGraphicsContext.restoreGraphicsState()
        try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name+".png"))
    }
    precondition(entry.target === privacy && entry.action == #selector(LocationPrivacy.toggleLock))
    for width:CGFloat in [810,942,1120] {
        window.setContentSize(NSSize(width:width,height:620))
        for state in LocationSnapshot.allCases {
            let v=privacy.testLayout(state)
            window.contentView!.layoutSubtreeIfNeeded()
            precondition(entry.title==state.title && entry.isEnabled != state.busy)
            precondition(entry.bounds.width==124 && !entry.isHidden)
            precondition(window.contentView!.bounds.contains(entry.convert(entry.bounds,to:window.contentView)))
            for a in v.subviews where !a.isHidden {
                precondition(v.bounds.contains(a.frame))
                if let field=a as? NSTextField,let cell=field.cell {
                    let measure=cell.cellSize(forBounds:NSRect(x:0,y:0,width:a.bounds.width,height:500))
                    precondition(measure.height<=a.bounds.height+1,"privacy text clipped \(state) \(measure) \(a.bounds)")
                }
            }
            if width==810 {png(v,"privacy-"+state.rawValue)}
            entry.performClick(nil)
            precondition(privacy.state==state)
        }
    }
    let checks:[PanelLink.Result]=[.accepted,.rejected,.failed,.unavailable,.changed,.enabled,.disabled,.secure,.initial]
    var samples=0
    for _ in 0..<10000 {
        for check in checks {
            for on in [false,true] {
                let state=LocationSnapshot.match(check,enabled:on)
                precondition((state == .locked) == (check == .secure && !on))
                precondition((state.operation == .locationUnlock) == (state == .locked))
                if check == .failed || check == .rejected || check == .unavailable {precondition(state.alert)}
                samples += 1
            }
        }
    }
    for n in 0..<1000 {
        let state=LocationSnapshot.allCases[n % LocationSnapshot.allCases.count]
        _=privacy.testLayout(state)
        precondition(entry.title==state.title)
    }
    print("Privacy UI: 3 widths x \(LocationSnapshot.allCases.count) states, 1000 redraws, \(samples) consistency assertions")
}
