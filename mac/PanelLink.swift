import Foundation
import Darwin

enum PanelLink {
    enum Op: UInt8 {case journal = 74,status = 63,connect = 67,recheck = 82,chat = 71,claude = 65,locationCheck = 86,locationLock = 76,locationUnlock = 85,locationRepair = 72}
    enum Result {case accepted, unavailable, rejected, failed, secure, disabled, enabled, changed, initial}
    static let path="/Library/MiniGatePanelActions/action.sock"
    static func send(_ action:Op)->Result { request(action,nil) }
    static func securityHistory() -> Data? {
        var rows:Data?
        guard request(.journal,{rows=$0}) == .accepted else{return nil}
        return rows
    }
    private static func request(_ action:Op,_ snapshot:((Data)->Void)?)->Result {
        var s=stat()
        guard lstat(path,&s)==0, s.st_uid==0, (s.st_mode & S_IFMT)==S_IFSOCK else{return .unavailable}
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else{return .unavailable}
        defer {close(fd)}
        var value:Int32=1
        let timeout = (action == .locationCheck || action == .status || action == .journal) ? 6 :
                      (action == .locationLock || action == .locationUnlock || action == .locationRepair) ? 15:120
        var limit=timeval(tv_sec:timeout,tv_usec:0)
        guard setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&value,socklen_t(MemoryLayout.size(ofValue:value)))==0,
              setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&limit,socklen_t(MemoryLayout.size(ofValue:limit)))==0,
              setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&limit,socklen_t(MemoryLayout.size(ofValue:limit)))==0 else {return .failed}
        var a=sockaddr_un()
        a.sun_family=sa_family_t(AF_UNIX)
        let length=MemoryLayout<sockaddr_un>.size
        a.sun_len=UInt8(length)
        let bytes=path.utf8CString
        guard bytes.count<=MemoryLayout.size(ofValue:a.sun_path) else {return .failed}
        withUnsafeMutableBytes(of:&a.sun_path){$0.copyBytes(from:bytes.map{UInt8(bitPattern:$0)})}
        let ok=withUnsafePointer(to:&a){$0.withMemoryRebound(to:sockaddr.self,capacity:1){connect(fd,$0,socklen_t(length))==0}}
        guard ok else{return .unavailable}
        var uid:uid_t=1, gid:gid_t=1
        guard getpeereid(fd,&uid,&gid)==0,uid==0 else{return .rejected}
        var op=action.rawValue
        guard write(fd,&op,1)==1,shutdown(fd,SHUT_WR)==0 else{return .failed}
        var reply:UInt8=0
        guard read(fd,&reply,1)==1 else{return .failed}
        if action == .journal {
            guard reply==89,let snapshot else{return .rejected}
            var data=Data(),buffer=[UInt8](repeating:0,count:4096)
            while true {
                let n=buffer.withUnsafeMutableBytes{read(fd,$0.baseAddress,$0.count)}
                guard n>=0 && data.count+n<=96*1024 else{return .failed}
                if n==0{break}
                data.append(contentsOf:buffer.prefix(n))
            }
            guard data.count>=2 else{return .failed}
            snapshot(data)
            return .accepted
        }
        if action == .locationCheck {
            switch reply {
            case 66:return .initial
            case 80:return .secure
            case 79:return .disabled
            case 69:return .enabled
            case 87:return .changed
            case 68:return .rejected
            default:return .failed
            }
        }
        if reply==89{return .accepted}
        return reply==68 ? .rejected:.failed
    }
}
