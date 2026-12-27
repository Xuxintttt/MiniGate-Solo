import Foundation
import Darwin

struct GuardNote: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

enum AccessMode: String, Codable, CaseIterable {
    case hidden, readOnly
    var title: String { self == .hidden ? "禁止读写" : "仅可读取" }
}

struct AccessRule: Identifiable, Equatable, Codable {
    let path: String
    let mode: AccessMode
    var id: String { path }
}

struct AllowedProgram: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var bundle: String
    var team: String
}

struct RuleBook: Codable, Equatable {
    var version = 1
    var custom = [AllowedProgram]()
    var rules = [String: [AccessRule]]()
    static let claudeID = "com.anthropic.claudefordesktop"
    static let chatID = "com.openai.codex"
    static func checkID(_ text: String) -> Bool {
        text.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9.-]{1,160}$"#,options:.regularExpression) != nil
    }
    func validate() throws {
        let ids = Set(custom.map(\.id) + [Self.claudeID,Self.chatID])
        guard version == 1, custom.count <= 12, ids.count == custom.count+2,
              custom.allSatisfy({ Self.checkID($0.id) && $0.team.range(of:#"^[A-Z0-9]{10}$"#,options:.regularExpression) != nil && $0.bundle.hasPrefix("/Applications/") && $0.bundle.hasSuffix(".app") && !$0.title.isEmpty && $0.title.count < 96 }),
              rules.keys.allSatisfy({ids.contains($0)}) else {throw GuardNote("规则格式不正确，已停止受管启动。")}
        for list in rules.values {
            guard list.count <= 24, Set(list.map(\.path)).count == list.count else {throw GuardNote("请为每个应用保留不重复的目录，最多 24 项。")}
            for rule in list {try AccessStore.validateText(rule.path)}
        }
    }
}

// All state belongs to the regular user. No passwords or file contents are stored.
struct AccessStore {
    let base: URL
    var storage: URL { base.appendingPathComponent("FileRules",isDirectory:true) }
    var vault: URL { base.appendingPathComponent("Protected",isDirectory:true) }
    var policy: URL { storage.appendingPathComponent("rules-v1.json") }
    static func validateText(_ path: String) throws {
        guard path.hasPrefix("/"), path != "/", path.utf8.count < 960,
              !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              (path as NSString).standardizingPath == path || URL(fileURLWithPath:path).standardizedFileURL.path == path
        else {throw GuardNote("目录名称或长度未通过检查，请重新选择。")}
    }
    func prepare() throws {
        for dir in [base, storage, vault] {
            var s=stat()
            if lstat(dir.path,&s) != 0, errno == ENOENT && dir != base {
                guard mkdir(dir.path,0o700)==0 || errno == EEXIST else {throw GuardNote("无法创建专用目录。")}
            }
            guard lstat(dir.path,&s)==0, (s.st_mode & S_IFMT) == S_IFDIR, s.st_uid==getuid(), s.st_mode & 0o077 == 0,
                  dir.resolvingSymlinksInPath().path == dir.path else {throw GuardNote("专用目录不是本账户的私有目录，请检查权限及链接。")}
        }
    }
    func load() throws -> RuleBook {
        try prepare()
        let fd = open(policy.path, O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        if fd < 0 && errno == ENOENT {return RuleBook()}
        guard fd >= 0 else {throw GuardNote("规则读取失败，未降级为普通启动。")}
        defer { close(fd) }
        var st=stat()
        guard fstat(fd,&st)==0, st.st_uid==getuid(), st.st_nlink==1, (st.st_mode & S_IFMT)==S_IFREG, st.st_mode & 0o077 == 0, (1...131072).contains(st.st_size)
        else {throw GuardNote("规则文件权限或大小异常，已停止启动。")}
        let input = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let data=try input.read(upToCount:131073), data.count==st.st_size else {throw GuardNote("规则读取不完整。")}
        let book=try JSONDecoder().decode(RuleBook.self,from:data)
        try book.validate()
        return book
    }
    func save(_ book:RuleBook) throws {
        try prepare()
        try book.validate()
        let raw=try JSONEncoder().encode(book)
        guard raw.count<=131072 else {throw GuardNote("规则过多，无法保存。")}
        let tmp=storage.appendingPathComponent(UUID().uuidString)
        let fd=open(tmp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else {throw GuardNote("无法写入规则。")}
        defer{close(fd);unlink(tmp.path)}
        try FileHandle(fileDescriptor:fd,closeOnDealloc:false).write(contentsOf:raw)
        guard fsync(fd)==0, rename(tmp.path,policy.path)==0 else {throw GuardNote("无法保存规则，原有规则保留。")}
        guard try load() == book else {throw GuardNote("规则回读不一致。")}
    }
    func checkedFolder(_ url: URL) throws -> String {
        let resolved=url.standardizedFileURL.resolvingSymlinksInPath()
        let path=resolved.path
        try Self.validateText(path)
        var st=stat()
        guard lstat(path,&st) == 0, (st.st_mode & S_IFMT)==S_IFDIR, path == url.standardizedFileURL.path,
              path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path+"/") || path.hasPrefix("/Volumes/") || path.hasPrefix("/Users/Shared/"),
              path != base.path, !base.path.hasPrefix(path+"/"), !path.hasPrefix(storage.path+"/"), !path.hasPrefix(vault.path+"/"),
              path != storage.path, path != vault.path, path != "/Users/Shared"
        else {throw GuardNote("请选本机个人文件夹或数据卷内的真实子目录，勿选链接、专用目录或系统根目录。")}
        return path
    }
    func plan(_ id:String, _ book:RuleBook) throws -> AccessPlan {
        try prepare()
        try book.validate()
        let extra=book.rules[id] ?? []
        for rule in extra {
            let canonical=try checkedFolder(URL(fileURLWithPath:rule.path))
            guard canonical == rule.path else {throw GuardNote("规则目录发生变化，请重新选择。")}
        }
        return try AccessPlan([AccessRule(path:vault.path,mode:.hidden),AccessRule(path:storage.path,mode:.hidden)] + extra)
    }
}

// Pass paths only as sandbox parameters, never as interpolated policy source.
struct AccessPlan {
    let arguments:[String]
    let rules:[AccessRule]
    init(_ paths:[AccessRule]) throws {
        guard (1...26).contains(paths.count) else {throw GuardNote("没有有效的保护范围。")}
        var profile = "(version 1)\n(allow default)\n"
        var args=[String]()
        var keys=[String:String]()
        func binding(_ path:String)->String {
            if let name=keys[path] {return name}
            let key="MGS\(keys.count)"
            keys[path]=key
            args += ["-D",key+"="+path]
            return key
        }
        var ancestors=Set<String>()
        for entry in paths {
            try AccessStore.validateText(entry.path)
            let path=entry.path
            let kind=entry.mode == .hidden ? "file-read* file-write*" : "file-write*"
            profile += "(deny \(kind) (subpath (param \"\(binding(path))\")))\n"
            var parent=(path as NSString).deletingLastPathComponent
            while parent != "/" && !parent.isEmpty {
                ancestors.insert(parent)
                parent=(parent as NSString).deletingLastPathComponent
            }
        }
        for path in ancestors.sorted() {
            profile += "(deny file-write-unlink file-write-create (literal (param \"\(binding(path))\")))\n"
        }
        guard keys.count<=170, args.reduce(profile.utf8.count,{$0+$1.utf8.count+1}) < 64000 else {throw GuardNote("规则嵌套过深，请选择更上层的目录。")}
        rules=paths
        arguments=args+["-p",profile]
    }
    static let program = URL(fileURLWithPath:"/usr/bin/sandbox-exec")
    func process(_ exe:String, _ args:[String]) -> Process {
        let p=Process()
        p.executableURL=Self.program
        p.arguments=arguments+[exe]+args
        p.standardError=FileHandle.nullDevice
        p.standardInput=FileHandle.nullDevice
        p.standardOutput=FileHandle.nullDevice
        return p
    }
    func verify(_ store:AccessStore) throws {
        var file=stat()
        guard lstat(Self.program.path,&file)==0, file.st_uid==0, (file.st_mode & S_IFMT)==S_IFREG, file.st_mode & 0o022 == 0 else {throw GuardNote("本机缺少可验证的文件限制组件，已取消启动。")}
        let p=process("/bin/sh",["-c",#"test -r /bin/sh && test -x "$1" && ! /bin/ls -A "$2" >/dev/null 2>&1 && ! /bin/ls -A "$3" >/dev/null 2>&1"#,"probe",store.base.path,store.vault.path,store.storage.path])
        p.environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        try p.run()
        p.waitUntilExit()
        guard p.terminationReason == .exit && p.terminationStatus==0 else {throw GuardNote("系统未通过目录拒读测试，已阻止普通启动。")}
    }
}
