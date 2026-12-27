// Isolated process tests. Do not discover, launch, or quit installed players.
import AppKit
import CoreAudio
import Darwin

@main
struct PlayerAppTests {
    static func main() throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = URL(fileURLWithPath:CommandLine.arguments[1])
        var children = [Process]()
        try files.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {
            for child in children where child.isRunning {
                kill(child.processIdentifier,SIGKILL)
                child.waitUntilExit()
            }
            try? files.removeItem(at:folder)
        }
        func fake(_ name:String, _ id:String) throws -> URL {
            let root = folder.appendingPathComponent(name+".app")
            let bin = root.appendingPathComponent("Contents/MacOS")
            try files.createDirectory(at:bin,withIntermediateDirectories:true)
            let info = ["CFBundleIdentifier":id,"CFBundlePackageType":"APPL","CFBundleExecutable":"Fixture"]
            try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
                .write(to:root.appendingPathComponent("Contents/Info.plist"))
            try files.copyItem(at:fixture,to:bin.appendingPathComponent("Fixture"))
            return root
        }
        func spawn(_ app:URL, helper:Bool=false, output:Bool=false) throws -> Process {
            let process = Process()
            var url = app.appendingPathComponent("Contents/MacOS/Fixture")
            if helper {
                url = app.appendingPathComponent("Contents/Frameworks/Audio Service")
                try files.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                if !files.fileExists(atPath:url.path) { try files.copyItem(at:fixture,to:url) }
            }
            process.executableURL = url
            process.arguments = helper ? ["--linger"] : (output ? ["--silent-output"] : [])
            let signal = Pipe()
            process.standardOutput = signal
            try process.run()
            children.append(process)
            precondition(signal.fileHandleForReading.availableData == Data("ready\n".utf8))
            return process
        }
        let qq = try fake("Green","com.tencent.QQMusicMac")
        let red = try fake("Red","com.netease.163music")
        let chat = try fake("Green.app-copy","com.tencent.qq")
        let apps = [qq,red,chat].compactMap(PlayerApp.init)
        precondition(apps.count == 2)
        let marker = try spawn(chat)
        precondition(PlayerProcess.scan(apps)?.isEmpty == true)
        var available = apps.filter { $0.player == .netease }
        let shelf = PlayerShelf(discover:{available})
        let left = shelf.buttons[0], right = shelf.buttons[1]
        func expect(_ a:PlayerTicket.State,_ b:PlayerTicket.State,following:PanelPlayer?=nil) {
            let limit = Date(timeIntervalSinceNow:8)
            repeat {
                shelf.refresh(following:following)
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.05))
                if left.phase == a && right.phase == b &&
                    left.following == (following == .netease) && right.following == (following == .qq) {return}
            } while Date()<limit
            fatalError("Unexpected ticket titles \(left.title) \(right.title)")
        }
        expect(.ready,.missing)
        precondition(left.isEnabled && !right.isEnabled)
        available = apps
        expect(.ready,.ready)
        let silent = CommandLine.arguments.contains("--silent-output")
        let netease = try spawn(red)
        let music = try spawn(qq,output:silent)
        let service = try spawn(qq,helper:true)
        let shown = PlayerProcess.scan(apps)!
        precondition(shown[.qq]?.count == 2 && shown[.netease]?.count == 1)
        expect(.running,.running,following:.qq)
        precondition(left.isEnabled && right.isEnabled && right.title.hasSuffix("退出"))
        expect(.running,.running,following:.netease)
        expect(.running,.running)
        precondition(PlayerCatalog.audioTitle(bundle:"",selected:nil,process:{service.processIdentifier}) == "QQ 音乐")
        precondition(PlayerCatalog.audioTitle(bundle:"unknown",selected:nil,process:{netease.processIdentifier}) == "网易云音乐")
        precondition(PlayerCatalog.audioTitle(bundle:"",selected:nil,process:{marker.processIdentifier}) == nil)
        precondition(PlayerCatalog.audioTitle(bundle:"",selected:"com.netease.163music",process:{service.processIdentifier}) == nil)
        if silent, #available(macOS 14.2,*) {
            let deadline = Date(timeIntervalSinceNow:3)
            var found = false
            repeat {
                if let result = PlayerOutput.scan(selected:"com.tencent.QQMusicMac") {
                    for id in result.ids {
                        var pid:pid_t = 0
                        if PlayerOutput.get(id,kAudioProcessPropertyPID,&pid), pid == music.processIdentifier,
                           result.names == "QQ 音乐" { found = true }
                    }
                }
                if !found { Thread.sleep(forTimeInterval:0.12) }
            } while !found && Date()<deadline
            precondition(found,"Test process missing from Core Audio")
            print("Core Audio output attribution by actual fixture PID verified")
        }
        right.performClick(nil)
        precondition(right.phase == .quitting && !right.isEnabled && left.isEnabled)
        expect(.running,.ready)
        precondition(!music.isRunning && !service.isRunning)
        precondition(marker.isRunning && netease.isRunning)
        let new = try spawn(qq)
        precondition(!PlayerProcess.quit(.qq,apps:apps,shown:shown[.qq]!))
        precondition(new.isRunning)
        let onlyHelper = try spawn(red,helper:true)
        netease.terminate()
        netease.waitUntilExit()
        let current = PlayerProcess.scan(apps)!
        precondition(current[.netease]?.count == 1 && current[.netease]?.first?.pid == onlyHelper.processIdentifier)
        precondition(PlayerProcess.quit(.netease,apps:apps,shown:current[.netease]!))
        precondition(!onlyHelper.isRunning && new.isRunning && marker.isRunning)
        expect(.ready,.running)
        print("Player process boundaries, fallback IDs, relaunch and stubborn orphan passed")
    }
}
