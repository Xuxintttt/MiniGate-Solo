// No password in argv, environment, files, console output or the Keychain.
import Foundation
import AppKit
import OpenDirectory
import Darwin

func validUser(_ uid:uid_t) -> Bool {
    var value=stat()
    return uid >= 501 && stat("/dev/console",&value)==0 && value.st_uid==uid
}
func verify(_ uid:uid_t) -> Bool {
    guard getuid()==0, geteuid()==0, validUser(uid), isatty(STDIN_FILENO)==0,
          let pw=getpwuid(uid), let user=String(validatingUTF8:pw.pointee.pw_name) else {return false}
    var data=Data()
    defer { data.resetBytes(in:0..<data.count) }
    while data.count<=1024 {
        var part=FileHandle.standardInput.readData(ofLength:1025-data.count)
        if part.isEmpty {break}
        data.append(part)
        part.resetBytes(in:0..<part.count)
    }
    guard !data.isEmpty, data.count<=1024, !data.contains(0), !data.contains(10), !data.contains(13),
          let secret=String(data:data,encoding:.utf8), !secret.isEmpty else {return false}
    do {
        let node=try ODNode(session:ODSession.default(),type:ODNodeType(kODNodeTypeLocalNodes))
        let record=try node.record(withRecordType:kODRecordTypeUsers, name:user, attributes:[kODAttributeTypeUniqueID])
        let ids=try record.values(forAttribute:kODAttributeTypeUniqueID)
        guard let id=ids.first as? String, uid_t(id)==uid else{return false}
        try record.verifyPassword(secret)
        return validUser(uid)
    }catch{return false}
}
var lim=rlimit(rlim_cur:0,rlim_max:0)
_ = setrlimit(RLIMIT_CORE,&lim)
let args=CommandLine.arguments
if args.count==3 && args[1]=="verify" {
    guard let uid=uid_t(args[2]),verify(uid) else{exit(77)}
    exit(0)
}
if args.count==3 && args[1]=="quit" && getuid()==geteuid() && validUser(getuid()) {
    guard let pid=pid_t(args[2]),pid>1,
        let target=NSRunningApplication(processIdentifier:pid),
        target.bundleIdentifier=="com.anthropic.claudefordesktop" else{exit(65)}
    exit(target.terminate() ? 0:1)
}
exit(64)
