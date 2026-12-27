import Foundation
import Darwin
@main enum TestRules {
 static func main() throws {
    let fm = FileManager.default
    let base = fm.homeDirectoryForCurrentUser.appendingPathComponent(".MiniGate-Test-"+UUID().uuidString)
    guard mkdir(base.path,0o700)==0 else {exit(9)}
    defer{try? fm.removeItem(at:base)}
    let store=AccessStore(base:base)
    var book=try store.load()
    let closed=base.appendingPathComponent("中国 测试\"(a)+ #")
    let ro=base.appendingPathComponent("readonly")
    let ok=base.appendingPathComponent("plain")
    let anchor=base.appendingPathComponent("parent")
    let nested=anchor.appendingPathComponent("note")
    for url in [closed,ro,ok,anchor,nested,store.vault] {
        if url != store.vault {precondition(mkdir(url.path,0o700)==0)}
        try Data("ok".utf8).write(to:url.appendingPathComponent("probe"))
    }
    let sym=ok.appendingPathComponent("link")
    try fm.createSymbolicLink(at:sym, withDestinationURL: closed.appendingPathComponent("probe"))
    let id=RuleBook.claudeID
    book.rules[id]=[.init(path:closed.path,mode:.hidden),.init(path:ro.path,mode:.readOnly),.init(path:nested.path,mode:.hidden)]
    try store.save(book)
    let reloaded=try store.load()
    precondition(reloaded==book)
    let plan=try store.plan(id,reloaded)
    try plan.verify(store)
    var passed=0
    func test(_ name:String,_ expected:Bool,_ exe:String,_ args:[String],plan p:AccessPlan?=nil) throws {
        let child=(p ?? plan).process(exe,args)
        try child.run()
        child.waitUntilExit()
        guard (child.terminationStatus==0)==expected && child.terminationReason == .exit else {print("FAILED",name,child.terminationStatus);throw GuardNote("Test failed")}
        print("PASS",name)
        passed += 1
    }
    try test("allowed read",true,"/bin/cat",[ok.path+"/probe"])
    try test("allowed write",true,"/usr/bin/touch",[ok.path+"/new"])
    try test("private directory",false,"/bin/ls",["-A",store.vault.path])
    try test("private file",false,"/bin/cat",[store.vault.path+"/probe"])
    try test("rule book",false,"/bin/cat",[store.policy.path])
    try test("no policy overwrite",false,"/usr/bin/touch",[store.policy.path])
    try test("user denial",false,"/bin/cat",[closed.path+"/probe"])
    try test("no creation",false,"/usr/bin/touch",[closed.path+"/new"])
    try test("no enumeration",false,"/bin/ls",["-A",closed.path])
    try test("no read via link",false,"/bin/cat",[sym.path])
    try test("child inheritance",false,"/bin/sh",["-c",#"/bin/cat "$1" ; exit $?"#,"test",closed.path+"/probe"])
    try test("readonly read",true,"/bin/cat",[ro.path+"/probe"])
    try test("readonly overwrite",false,"/bin/sh",["-c",#"printf x > "$1""#,"test",ro.path+"/probe"])
    try test("readonly delete",false,"/bin/rm",[ro.path+"/probe"])
    try test("readonly rename",false,"/bin/mv",[ro.path+"/probe",ro.path+"/renamed"])
    try test("parent immovable",false,"/bin/mv",[anchor.path,base.path+"/changed"])
    try test("second app independent",true,"/bin/cat",[closed.path+"/probe"],plan:try store.plan(RuleBook.chatID,book))
    func reject(_ name:String,_ f:() throws -> Void) throws {
        do {try f()}catch{print("PASS",name); passed += 1;return}
        throw GuardNote("Expected rejection: "+name)
    }
    try reject("invalid folder"){_ = try store.checkedFolder(URL(fileURLWithPath:"/"))}
    try reject("symlink folder"){_ = try store.checkedFolder(sym)}
    try reject("oversize rule list"){_ = try AccessPlan(Array(repeating:.init(path:closed.path,mode:.hidden),count:30))}
    try reject("missing folder"){var b=book;b.rules[id]=[AccessRule(path:base.path+"/missing",mode:.hidden)]; _=try store.plan(id,b)}
    try Data("broken".utf8).write(to:store.policy)
    try reject("corrupt policy"){_=try store.load()}
    print("access checks passed:",passed)
 }
}
