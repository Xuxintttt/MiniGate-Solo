import AppKit
import Darwin

// A player can be running with no window, or leave a helper after its main
// process exits. Snapshot only executables in that player's own app bundle.
struct PlayerApp: Equatable {
    let player: PanelPlayer
    let url: URL
    let directory: String
    let executable: String

    // Foundation can turn /private/var back into /var. Use the filesystem's
    // canonical spelling here, the same as proc_pidpath returns for a PID.
    private static func canonical(_ location: URL) -> String? {
        guard let raw = realpath(location.path,nil) else { return nil }
        defer { free(raw) }
        return String(validatingUTF8:raw)
    }

    init?(_ location: URL) {
        let root = location.resolvingSymlinksInPath().standardizedFileURL
        guard let directory = Self.canonical(root), root.pathExtension.lowercased() == "app",
              !root.pathComponents.contains(".Trash"),
              let bundle = Bundle(url:root),
              let player = PanelPlayer.main(bundle.bundleIdentifier),
              let path = bundle.executableURL, let exe = Self.canonical(path),
              exe.hasPrefix(directory + "/Contents/MacOS/"),
              FileManager.default.isExecutableFile(atPath:exe) else { return nil }
        self.player = player
        self.directory = directory
        url = root
        executable = exe
    }

    static func installed() -> [PlayerApp] {
        let workspace = NSWorkspace.shared
        var urls = workspace.runningApplications.compactMap {
            PanelPlayer.main($0.bundleIdentifier) == nil ? nil : $0.bundleURL
        }
        for player in PanelPlayer.allCases {
            for id in player.identifiers {
                if let url = workspace.urlForApplication(withBundleIdentifier:id) {
                    urls.append(url)
                }
            }
        }
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }.compactMap(PlayerApp.init)
    }
}

struct PlayerProcess: Hashable {
    let pid: pid_t
    let seconds, micros: UInt64
    let path: String

    private static func identity(_ pid: pid_t, path: String) -> PlayerProcess? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, pid != getpid(),
              proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_uid == getuid(),
              info.pbi_ruid == getuid() else { return nil }
        return PlayerProcess(pid:pid,seconds:info.pbi_start_tvsec,micros:info.pbi_start_tvusec,path:path)
    }

    // Recheck path, account and birth time immediately before each request.
    // Never signal a process group or a PID selected by a partial name.
    var stillRunning: Bool {
        var bytes = [CChar](repeating:0,count:4096)
        return proc_pidpath(pid,&bytes,UInt32(bytes.count)) > 0 &&
               String(cString:bytes) == path && Self.identity(pid,path:path) == self
    }

    static func scan(_ apps: [PlayerApp]) -> [PanelPlayer:Set<PlayerProcess>]? {
        guard !apps.isEmpty else { return [:] }
        let roots = apps.map { ($0.directory + "/Contents/", $0.player) }
        let type = UInt32(PROC_UID_ONLY)
        let estimate = proc_listpids(type,getuid(),nil,0)
        guard estimate > 0 else { return nil }
        let stride = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating:0,count:Int(estimate)/stride + 128)
        let capacity = Int32(pids.count * stride)
        let bytes = proc_listpids(type,getuid(),&pids,capacity)
        guard bytes > 0, bytes < capacity else { return nil }
        var path = [CChar](repeating:0,count:4096)
        var result = [PanelPlayer:Set<PlayerProcess>]()
        for pid in pids.prefix(Int(bytes)/stride) where pid > 1 {
            guard proc_pidpath(pid,&path,UInt32(path.count)) > 0 else { continue }
            let file = String(cString:path)
            guard let (_,player) = roots.first(where:{ file.hasPrefix($0.0) }),
                  let task = identity(pid,path:file) else { continue }
            result[player,default:[]].insert(task)
        }
        return result
    }

    // Called on a worker queue. Give the app time to save its state before
    // ending stragglers. The original set is frozen across all escalations.
    static func quit(_ player: PanelPlayer, apps: [PlayerApp],
                     shown: Set<PlayerProcess>) -> Bool {
        let copies = apps.filter { $0.player == player }
        guard !copies.isEmpty, let snapshot = scan(copies) else { return false }
        let targets = snapshot[player] ?? []
        if targets.isEmpty { return true }
        let mains = targets.filter { task in copies.contains { $0.executable == task.path } }
        // A relaunch between rendering the button and clicking it is a new
        // session. Refresh the ticket instead of closing the replacement.
        guard !targets.isDisjoint(with:shown), mains.isSubset(of:shown) else { return false }
        for task in mains {
            if let app = NSRunningApplication(processIdentifier:task.pid),
               PanelPlayer.main(app.bundleIdentifier) == player, task.stillRunning {
                _ = app.terminate()
            }
        }
        func waitForExit(_ duration: Double) -> Bool {
            let deadline = ProcessInfo.processInfo.systemUptime + duration
            repeat {
                if !targets.contains(where:{ $0.stillRunning }) { return true }
                Thread.sleep(forTimeInterval:0.08)
            } while ProcessInfo.processInfo.systemUptime < deadline
            return false
        }
        if !waitForExit(mains.isEmpty ? 0 : 2.5) {
            for task in targets where task.stillRunning { kill(task.pid,SIGTERM) }
            if !waitForExit(1) {
                for task in targets where task.stillRunning { kill(task.pid,SIGKILL) }
                _ = waitForExit(1)
            }
        }
        Thread.sleep(forTimeInterval:0.25)
        guard let remaining = scan(copies) else { return false }
        return remaining[player] == nil
    }
}

final class PlayerShelf: NSObject {
    let buttons = PanelPlayer.allCases.map(PlayerTicket.init)
    private var apps = [PlayerApp]()
    private var tasks = [PanelPlayer:Set<PlayerProcess>]()
    private var pending = [PanelPlayer:PlayerTicket.State]()
    private var following: PanelPlayer?
    private var scanning = false, revision = 0
    private let discover: () -> [PlayerApp]
    private let worker = DispatchQueue(label:"local.minigate.player.state",qos:.utility)

    init(discover: @escaping () -> [PlayerApp] = PlayerApp.installed) {
        self.discover = discover
        super.init()
        for b in buttons {
            b.target = self
            b.action = #selector(performAction(_:))
        }
    }

    private func render() {
        for button in buttons {
            let player = button.player
            let installed = apps.contains { $0.player == player }
            let idle: PlayerTicket.State = installed ? .ready : .missing
            let state = pending[player] ?? (tasks[player] == nil ? idle : .running)
            button.display(state,following:following == player)
        }
    }

    func refresh(following: PanelPlayer?) {
        self.following = following
        guard !scanning else { return }
        scanning = true
        let token = revision
        let copies = discover()
        worker.async { [weak self] in
            let snapshot = PlayerProcess.scan(copies)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scanning = false
                guard token == self.revision else { self.refresh(following:self.following); return }
                guard let snapshot else {
                    for b in self.buttons where self.pending[b.player] == nil {
                        b.display(.checking,following:false)
                    }
                    return
                }
                self.apps = copies
                self.tasks = snapshot
                self.render()
            }
        }
    }

    @objc private func performAction(_ button: PlayerTicket) {
        let player = button.player
        let copies = apps.filter { $0.player == player }
        guard pending[player] == nil, let copy = copies.first else { return }
        if let shown = tasks[player] {
            pending[player] = .quitting
            render()
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                let ok = PlayerProcess.quit(player,apps:copies,shown:shown)
                DispatchQueue.main.async { [weak self] in self?.finish(player,success:ok) }
            }
        } else {
            guard PlayerApp(copy.url) == copy else { refresh(following:following); return }
            pending[player] = .opening
            render()
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at:copy.url,configuration:config) { [weak self] app,error in
                let ok = error == nil && PanelPlayer.main(app?.bundleIdentifier) == player
                DispatchQueue.main.async { [weak self] in self?.finish(player,success:ok) }
            }
        }
    }

    private func finish(_ player: PanelPlayer, success: Bool) {
        let closing = pending.removeValue(forKey:player) == .quitting
        revision += 1
        refresh(following:following)
        guard !success, let window = buttons.first?.window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = player.title + (closing ? " 未能完全退出" : " 未能打开")
        alert.informativeText = closing ? "播放器可能已重新启动，或仍有后台进程。请查看播放器状态后重试。" :
            "请确认已安装 Mac 版，且能在「访达」中正常打开。"
        alert.beginSheetModal(for:window)
    }
}
