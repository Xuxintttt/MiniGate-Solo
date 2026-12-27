import Foundation
import CoreAudio
import os

// Only these two players have launch/quit controls. Never use helper IDs,
// app display names or a custom audio selection to choose an app to close.
enum PanelPlayer: CaseIterable {
    case netease, qq

    var title: String { self == .netease ? "网易云音乐" : "QQ 音乐" }
    var identifiers: [String] {
        switch self {
        case .netease: return ["com.netease.163music", "com.netease.cloudmusic"]
        case .qq: return ["com.tencent.QQMusicMac", "com.tencent.qqmusic"]
        }
    }
    static func main(_ id: String?) -> PanelPlayer? {
        guard let id, !id.isEmpty else { return nil }
        return allCases.first { $0.identifiers.contains { $0.caseInsensitiveCompare(id) == .orderedSame } }
    }
}

enum PlayerCatalog {
    private static let players = PanelPlayer.allCases.flatMap { player in
        player.identifiers.map { ($0.lowercased(),player.title) }
    } + [
        ("com.apple.music","音乐"), ("com.spotify.client","Spotify"),
        ("com.kugou.kugoumac","酷狗音乐"), ("com.kugou.mac","酷狗音乐"),
        ("com.tidal.desktop","TIDAL"), ("com.apple.quicktimeplayerx","QuickTime Player"),
        ("com.colliderli.iina","IINA"), ("org.videolan.vlc","VLC"),
        ("com.foobar2000.mac","foobar2000"), ("com.vox.player","VOX")
    ]
    static func title(for bundle: String, selected: String?) -> String? {
        let id = bundle.lowercased()
        func matches(_ base: String) -> Bool {
            id == base || id == base + ".helper" || id.hasPrefix(base + ".helper.") || id == base + ".renderer"
        }
        if let selected = selected {
            guard !selected.isEmpty, matches(selected.lowercased()) else { return nil }
            return players.first { $0.0 == selected.lowercased() }?.1 ?? "指定播放器"
        }
        return players.first { matches($0.0) }?.1
    }

    // A helper can publish a different (or empty) Core Audio bundle ID.
    // Fall back only to a local executable inside one of the two app bundles.
    // Never adopt a browser, system decoder, or generic audio daemon by name.
    static func owner(of executable: URL) -> String? {
        let path = executable.path
        guard let range = path.range(of:".app/Contents/") else { return nil }
        let tail = path[range.upperBound...]
        guard ["MacOS/","Frameworks/","Helpers/","XPCServices/"].contains(where:{tail.hasPrefix($0)}) else { return nil }
        let root = URL(fileURLWithPath:String(path[..<range.lowerBound])+".app")
        guard let id = Bundle(url:root)?.bundleIdentifier, PanelPlayer.main(id) != nil else { return nil }
        return id
    }

    static func audioTitle(bundle: String, selected: String?, process: () -> pid_t?) -> String? {
        if let name = title(for:bundle,selected:selected) { return name }
        guard selected == nil || PanelPlayer.main(selected) != nil,
              let pid = process(), pid > 0 else { return nil }
        var path = [CChar](repeating:0,count:4096)
        guard proc_pidpath(pid,&path,UInt32(path.count)) > 0,
              let id = owner(of:URL(fileURLWithPath:String(cString:path))) else { return nil }
        return title(for:id,selected:selected)
    }
}

@available(macOS 14.2, *)
struct PlayerOutput: Equatable {
    let ids: [AudioObjectID]
    let names: String
    let device: AudioObjectID
    let rate: Double
    static func address(_ key: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:key,mScope:scope,mElement:kAudioObjectPropertyElementMain)
    }
    static func get<T>(_ object: AudioObjectID, _ key: AudioObjectPropertySelector, _ value: inout T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var p = address(key,scope:scope), size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to:&value) {
            AudioObjectGetPropertyData(object,&p,0,nil,&size,$0) == noErr && size == MemoryLayout<T>.size
        }
    }
    static func scan(selected: String?) -> PlayerOutput? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var p = address(kAudioHardwarePropertyProcessObjectList), n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system,&p,0,nil,&n) == noErr, n >= 4 else { return nil }
        var list = [AudioObjectID](repeating:0,count:Int(n)/4)
        guard AudioObjectGetPropertyData(system,&p,0,nil,&n,&list) == noErr else { return nil }
        var matches = [AudioObjectID](), labels = Set<String>()
        for id in list.prefix(Int(n)/4) {
            var playing: UInt32 = 0, bundle: CFString?
            guard get(id,kAudioProcessPropertyIsRunningOutput,&playing), playing != 0 else { continue }
            _ = get(id,kAudioProcessPropertyBundleID,&bundle)
            let label = PlayerCatalog.audioTitle(bundle:bundle as String? ?? "", selected:selected) {
                var pid: pid_t = 0
                return get(id,kAudioProcessPropertyPID,&pid) ? pid : nil
            }
            guard let label else { continue }
            matches.append(id)
            labels.insert(label)
        }
        guard !matches.isEmpty else { return nil }
        var device: AudioObjectID = 0, rate = 0.0
        _ = get(system,kAudioHardwarePropertyDefaultOutputDevice,&device)
        if device != 0 { _ = get(device,kAudioDevicePropertyNominalSampleRate,&rate) }
        return PlayerOutput(ids:matches.sorted(), names:labels.sorted().joined(separator:"、"),device:device,rate:rate)
    }
    // Hardware and stream latency are distinct. Read them once on attachment,
    // leaving the device buffer size, output route and player untouched.
    func latency() -> Double {
        guard device != 0, rate > 0 else { return 0 }
        let output = kAudioObjectPropertyScopeOutput
        var hardware: UInt32 = 0, stream: UInt32 = 0, n: UInt32 = 0
        _ = Self.get(device,kAudioDevicePropertyLatency,&hardware,scope:output)
        var p = Self.address(kAudioDevicePropertyStreams,scope:output)
        if AudioObjectGetPropertyDataSize(device,&p,0,nil,&n) == noErr, n >= 4 {
            var ids = [AudioObjectID](repeating:0,count:Int(n)/4)
            if AudioObjectGetPropertyData(device,&p,0,nil,&n,&ids) == noErr, n >= 4 {
                _ = Self.get(ids[0],kAudioStreamPropertyLatency,&stream)
            }
        }
        return min(0.35,(Double(hardware)+Double(stream))/rate)
    }
}

// Timestamp the exact end of the last complete analysis hop. Scheduled
// Bluetooth output can be in the future. For local output, skip any
// apparent delay already spent in Core Audio, AppKit and display handoff.
enum MusicClock {
    static func seconds(_ ticks: UInt64) -> Double {
        Double(AudioConvertHostTimeToNanos(ticks))*1.0e-9
    }
    static func now() -> Double { seconds(AudioGetCurrentHostTime()) }
    static func target(_ f: MusicFrame, latency: Double) -> Double {
        f.inputTime + latency - 0.011
    }
    // Pass a presentation anchor to the display link. The 11 ms here
    // only wakes the UI ahead of buffered output. It never sets the pose.
    static func stamp(_ f: MusicFrame, latency: Double) -> MusicFrame {
        var frame = f
        frame.presentation = f.inputTime + latency
        return frame
    }
}

// Audio IO never waits for AppKit. Only the latest set of numbers is shared.
// The dispatch source coalesces UI work if the window server is busy and
// completely stops notifying once the player is feeding silence.
final class MusicBridge {
    private let latest = OSAllocatedUnfairLock(initialState:MusicFrame())
    private let signal = DispatchSource.makeUserDataAddSource(queue:.main)
    private var meter: MusicMeter
    private var next = 0.0, delivered = false
    private var sentBeat = 0, sentAccent = -10.0
    private let rate: Double
    init(rate: Double, latency: Double = 0, display: @escaping (MusicFrame)->Void) {
        self.rate = rate
        meter = MusicMeter(rate:rate)
        signal.setEventHandler { [weak self] in
            guard let self = self, !self.signal.isCancelled else { return }
            let frame = self.latest.withLock { $0 }
            let target = MusicClock.target(frame,latency:latency)
            let now = MusicClock.now()
            if target-now > 0.002 {
                DispatchQueue.main.asyncAfter(deadline:.now()+min(0.35,target-now)) { [weak self] in
                    guard let self = self, !self.signal.isCancelled else { return }
                    display(MusicClock.stamp(frame,latency:latency))
                }
            } else { display(MusicClock.stamp(frame,latency:latency)) }
        }
        signal.activate()
    }
    func cancel() { signal.cancel() }
    func read(_ samples: UnsafeBufferPointer<Float>, host: UInt64 = 0) {
        meter.push(samples)
        var value = meter.frame
        let audible = value.presence > 0
        // Never hold a newly detected onset for the next ordinary frame.
        let strike = value.beat != sentBeat || value.accentTime != sentAccent
        guard audible ? (strike || value.time >= next) : delivered else { return }
        let now = MusicClock.now()
        let end = MusicClock.seconds(host)+Double(samples.count-meter.partial)/rate
        value.inputTime = host != 0 && abs(now-end) < 0.25 ? end : now
        value.submitted = now
        let packet = value
        guard latest.withLockIfAvailable({ $0 = packet; return true }) == true else { return }
        sentBeat = value.beat
        sentAccent = value.accentTime
        next = audible ? max((strike ? value.time:next)+1.0/30,value.time+0.015) : 0
        delivered = audible
        signal.add(data:1)
    }
}

@available(macOS 14.2, *)
final class PlayerTap {
    private var tap: AudioObjectID = 0, device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var bridge: MusicBridge?
    private(set) var format = AudioStreamBasicDescription()
    let output: PlayerOutput
    init(_ output: PlayerOutput) { self.output = output }

    // A private device with just the selected tap. Deliberately omit physical
    // subdevices, which could expose a headset microphone as another stream.
    func prepare() throws {
        guard !output.ids.isEmpty, tap == 0 else { throw CaptureError.invalid }
        let desc = CATapDescription(monoMixdownOfProcesses:output.ids)
        desc.name = "MiniGate Solo · 音乐律动"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(desc,&tap))
        var uid: CFString?
        guard tap != 0, PlayerOutput.get(tap,kAudioTapPropertyUID,&uid), let uid = uid else {
            throw CaptureError.invalid
        }
        let properties: [String:Any] = [
            kAudioAggregateDeviceNameKey:desc.name,
            kAudioAggregateDeviceUIDKey:UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey:true,
            kAudioAggregateDeviceTapAutoStartKey:true,
            kAudioAggregateDeviceTapListKey:[[kAudioSubTapUIDKey:uid,kAudioSubTapDriftCompensationKey:true] as [String:Any]]
        ]
        try check(AudioHardwareCreateAggregateDevice(properties as CFDictionary,&device))
        guard device != 0, PlayerOutput.get(device,kAudioDevicePropertyStreamFormat,&format,
                                            scope:kAudioObjectPropertyScopeInput),
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mChannelsPerFrame == 1, format.mBytesPerFrame == 4,
              (8000...384000).contains(format.mSampleRate) else { throw CaptureError.invalid }
    }

    func start(display: @escaping (MusicFrame)->Void) throws {
        try prepare()
        let b = MusicBridge(rate:format.mSampleRate,latency:output.latency(),display:display)
        bridge = b
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc,device,nil) { _,input,time,_,_ in
            let buffer = input.pointee.mBuffers
            guard input.pointee.mNumberBuffers == 1, buffer.mNumberChannels == 1,
                  let raw = buffer.mData, buffer.mDataByteSize >= 4 else { return }
            b.read(UnsafeBufferPointer(start:raw.assumingMemoryBound(to:Float.self),
                                       count:Int(buffer.mDataByteSize)/4),
                   host:time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : 0)
        })
        guard let proc = proc else { throw CaptureError.invalid }
        try check(AudioDeviceStart(device,proc))
    }

    func stop() {
        bridge?.cancel()
        if let proc = proc {
            AudioDeviceStop(device,proc)
            AudioDeviceDestroyIOProcID(device,proc)
            self.proc = nil
        }
        bridge = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }
    private enum CaptureError: Error { case invalid, hal(OSStatus) }
    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw CaptureError.hal(status) }
    }
}

// Lifecycle, including the OS permission request, stays off the main thread.
// The panel's existing one-second refresh drives discovery. Only a single
// outstanding scan is permitted, even if a permission prompt is left open.
@available(macOS 14.2, *)
final class PlayerListener {
    private let queue = DispatchQueue(label:"local.minigate.player",qos:.utility)
    private var session: PlayerTap?   // confined to queue
    private var blocked: PlayerOutput?
    private var pending = false, active = false
    private var epoch = 0, next = 0.0
    private var selected: String?
    var onFrame: ((MusicFrame)->Void)?
    var onStatus: ((String)->Void)?

    func update(_ enabled: Bool, selected: String?) {
        if active != enabled || selected != self.selected {
            self.selected = selected
            active = enabled
            epoch += 1
            next = 0
            queue.async { [self] in
                session?.stop()
                session = nil
                blocked = nil
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard active, !pending, now >= next else { return }
        next = now + 0.75
        pending = true
        let token = epoch
        queue.async { [self] in
            let wanted = PlayerOutput.scan(selected:selected)
            if session?.output != wanted {
                session?.stop()
                session = nil
                // Forget the previous player's beat before accepting new frames.
                DispatchQueue.main.async { [weak self] in
                    guard let self, token == self.epoch else { return }
                    self.onFrame?(MusicFrame())
                }
            }
            var status = "等待播放器出声"
            if let output = wanted {
                if session == nil && blocked != output {
                    let tap = PlayerTap(output)
                    do {
                        try tap.start { [weak self] value in
                            guard let self = self, token == self.epoch else { return }
                            self.onFrame?(value)
                        }
                        session = tap
                    } catch {
                        tap.stop()
                        blocked = output
                    }
                }
                status = session == nil ? "无法读取声音，请检查系统音频权限" : output.names
            } else { blocked = nil }
            let message = status
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.pending = false
                guard token == self.epoch else { return }
                if wanted == nil { self.onFrame?(MusicFrame()) }
                self.onStatus?(message)
            }
        }
    }
}

// Audio arrives in blocks. The screen has its own clock. Relate both to
// host time, then evaluate motion for the *next* scanout, never for the
// callback's arrival time. All smoothing here is on continuous controls.
// Percussion onsets and planned beat times are always absolute timestamps.
struct PlaybackTimeline {
    private var reference = 0.0, ready = false
    private var last = MusicFrame(), previous = MusicFrame()
    private var bowRate = 0.0
    private(set) var position = 0.0
    mutating func record(_ f:MusicFrame, now:Double) {
        let offset = (f.presentation > 0 ? f.presentation:now)-f.time
        if !ready || f.time+0.05<last.time || abs(offset-reference)>0.10 {
            reference = offset
            ready = true
            position = max(0,f.time-0.018)
            previous = f
            bowRate = 0
        } else {
            // Timestamp jitter must not become a sideways twitch. A slow
            // correction accommodates a non-integer audio device clock.
            reference += min(0.00048,max(-0.00048,(offset-reference)*0.19))
            if f.time > last.time {
                let velocity = (f.bow.travel-last.bow.travel)/(f.time-last.time)
                bowRate += 0.45*(min(11,max(0,velocity))-bowRate)
            }
        }
        last = f
    }
    func time(at host:Double) -> Double { host-reference }

    mutating func sample(at host:Double) -> MusicFrame {
        var result=last
        guard ready && last.presence>0 else {return result}
        let target=max(position,min(last.time+0.088,time(at:host)))
        let dt=min(0.08,max(0,target-position))
        position=target
        let f=1-exp(-dt*30)
        let quick=1-exp(-dt*54)
        let a=previous.bow, b=last.bow
        if b.pressure>0 || a.pressure>0.002 {
            let travel = b.travel+min(0.044,max(0,target-last.time))*bowRate
            result.bow = BowFrame(pressure:a.pressure+(b.pressure-a.pressure)*quick,
                register:a.register+(b.register-a.register)*f,
                bend:a.bend+(b.bend-a.bend)*f,
                grain:a.grain+(b.grain-a.grain)*f,
                shimmer:a.shimmer+(b.shimmer-a.shimmer)*quick,
                swell:a.swell+(b.swell-a.swell)*quick,travel:max(a.travel,travel))
        }
        result.voice=previous.voice+(result.voice-previous.voice)*quick
        result.presence=previous.presence+(result.presence-previous.presence)*quick
        result.time=target
        previous=result
        return result
    }
}
