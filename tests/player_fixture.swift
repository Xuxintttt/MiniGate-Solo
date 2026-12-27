// Standalone test process, run directly from a disposable app directory.
// No UI, Launch Services registration, microphone, files or music.
import AVFAudio
import Darwin

alarm(30)
if CommandLine.arguments.contains("--linger") { signal(SIGTERM,SIG_IGN) }
let engine = AVAudioEngine()
if CommandLine.arguments.contains("--silent-output") {
    let source = AVAudioSourceNode { silent,_,_,list in
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            if let data = buffer.mData { memset(data,0,Int(buffer.mDataByteSize)) }
        }
        silent.pointee = true
        return noErr
    }
    engine.attach(source)
    engine.connect(source,to:engine.mainMixerNode,format:nil)
    try engine.start()
}
print("ready")
fflush(stdout)
RunLoop.current.run(until:Date(timeIntervalSinceNow:28))
