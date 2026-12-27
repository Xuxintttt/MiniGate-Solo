import AppKit
import WebKit
import Network
import Foundation

let app=NSApplication.shared
app.setActivationPolicy(.prohibited)

// Run in WebKit's isolated client world. Collect only coarse classes, including
// the raw ICE line and SDP path in case a browser omits the address property.
let iceScript = #"""
if(typeof RTCPeerConnection!=='function') return {rtc:'unavailable'}
const pc=new RTCPeerConnection({iceServers:[{urls:server}]})
let result='none'
function inspect(line, candidate) {
    if (result!=='none' && result!=='mdns') return
    const fields=String(line).trim().split(/\s+/)
    if (!/^(?:a=)?candidate:\S+$/.test(fields[0]) || fields.length<8 || fields[6]!=='typ') {
        result='unexpected'; return
    }
    if (fields[7]!=='host' || (candidate?.type && candidate.type!=='host')) {
        result='nonhost'; return
    }
    const addresses=[fields[4]]
    if (candidate?.address) addresses.push(candidate.address)
    if (candidate?.relatedAddress) addresses.push(candidate.relatedAddress)
    for (let n=8; n<fields.length; n+=2) {
        if (fields[n]==='raddr') addresses.push(fields[n+1])
    }
    for(const a of addresses) {
        if(typeof a!=='string' || !/^[a-z0-9][a-z0-9-]{0,62}\.local\.?$/i.test(a)){
            result=typeof a==='string' && (a.includes(':') || /^\d+(\.\d+){3}$/.test(a))?'literal':'unexpected'
            return
        }
    }
    result='mdns'
}
try {
    pc.onicecandidate=e=>{
        if(!e.candidate || e.candidate.candidate==='') return
        try {inspect(e.candidate.candidate,e.candidate)} catch {result='unexpected'}
    }
    pc.createDataChannel('isolated-test')
    await pc.setLocalDescription(await pc.createOffer())
    await new Promise(done=>{
        const timer=setTimeout(done,3200)
        pc.onicegatheringstatechange=()=>{
            if(pc.iceGatheringState==='complete'){clearTimeout(timer);done()}
        }
        pc.onicegatheringstatechange()
    })
    const sdp=pc.localDescription?.sdp
    if(typeof sdp!=='string' || !sdp.length) return {rtc:'error'}
    for(const line of sdp.split(/\r?\n/)) if(line.startsWith('a=candidate:')) inspect(line,null)
    const state=pc.iceGatheringState
    return {rtc:result,iceState:state==='complete'?'complete':state==='gathering'?'window':'unknown'}
} finally {pc.close()}
"""#

// Local, on demand, in an empty document. No fingerprint hashes, device names,
// microphone/camera access, graphics identifiers or network requests.
let deviceScript = #"""
(()=>{
  const d={canvas:'unavailable',webgl:'unavailable',webgpu:!!navigator.gpu,
           audio:typeof AudioContext==='function',rtcAPI:typeof RTCPeerConnection==='function',
           screen:screen.width>0 && screen.height>0 && screen.colorDepth>0 && devicePixelRatio>0,
           hints:typeof navigator.userAgentData!=='undefined'}
  try {
    const c=document.createElement('canvas');c.width=4;c.height=4
    const x=c.getContext('2d',{willReadFrequently:true})
    if(x){
      x.fillStyle='#224466';x.fillRect(0,0,4,4)
      const p=x.getImageData(1,1,1,1).data
      d.canvas=p[0]===34 && p[1]===68 && p[2]===102 && p[3]===255?'ok':'different'
    }
  } catch {d.canvas='blocked'}
  try {
    const c=document.createElement('canvas');c.width=4;c.height=4
    const gl=c.getContext('webgl2') || c.getContext('webgl')
    if(gl){
      const p=new Uint8Array(4)
      gl.clearColor(0,1,0,1);gl.clear(gl.COLOR_BUFFER_BIT)
      gl.readPixels(0,0,1,1,gl.RGBA,gl.UNSIGNED_BYTE,p)
      d.webgl=gl.getError()===gl.NO_ERROR && p.join(',')==='0,255,0,255'?'ok':'different'
      gl.getExtension('WEBGL_lose_context')?.loseContext()
    }
  } catch {d.webgl='blocked'}
  return d
})()
"""#

final class Probe:NSObject,WKNavigationDelegate {
 var page:WKWebView!
 var finished=false
 let args=CommandLine.arguments
 let fault=CommandLine.arguments.contains("--fault")
 let device=CommandLine.arguments.contains("--device")
 let sample=CommandLine.arguments.contains("--locale")
 let rtc=CommandLine.arguments.contains("--rtc")
 let native=CommandLine.arguments.contains("--native")
 var result:[String:Any]=[:]
 func argument(_ key:String)->String? {
    guard let i=args.firstIndex(of:key),i+1<args.count else{return nil}
    return args[i+1]
 }
 var rtcTarget:String? {
    guard let h=argument("--test-source"),h.hasPrefix("192.0.2."),
          let n=Int(h.dropFirst(8)),(1...254).contains(n),h=="192.0.2.\(n)",
          let p=argument("--test-port"),let port=Int(p),(49152...65535).contains(port),
          p==String(port) else{return nil}
    return "stun:\(h):\(port)"
 }
 func done(_ mark:String) {
    if finished{return};finished=true
    result["result"]=mark
    let data=try! JSONSerialization.data(withJSONObject:result,options:[.sortedKeys])
    FileHandle.standardOutput.write(data)
    exit(0)
 }
 func start(){
    if args.contains("--direct") || (rtc && rtcTarget==nil) || (native && !rtc) {done("invalid");return}
    if native {
        let now=Int(Date().timeIntervalSince1970)
        guard FileManager.default.fileExists(atPath:"/Library/MiniGateSolo/enabled"),
              !FileManager.default.fileExists(atPath:"/Library/MiniGateSolo/stop"),
              let data=try? Data(contentsOf:URL(fileURLWithPath:"/private/var/run/minigate-solo.status")),
              let s=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              s["open"] as? Bool==true,let t=s["time"] as? Int,abs(t-now)<7,
              let until=s["until"] as? Int,until>now else {done("locked");return}
    }
    let store=WKWebsiteDataStore.nonPersistent()
    if !native && !device && !sample {
        let proxy=ProxyConfiguration(httpCONNECTProxy:.hostPort(host:"198.19.77.1",port:8080))
        store.proxyConfigurations=[proxy]
    }
    let config=WKWebViewConfiguration();config.websiteDataStore=store
    page=WKWebView(frame:NSRect(x:0,y:0,width:720,height:510),configuration:config)
    page.navigationDelegate=self
    if sample || device {
        page.loadHTMLString("<!doctype html><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\"><body></body>",baseURL:nil)
    } else {
        page.load(URLRequest(url:URL(string:"https://api64.ipify.org/")!,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:11))
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+16){self.done("timeout")}
 }
 func webView(_ w:WKWebView,didFailProvisionalNavigation n:WKNavigation!,withError e:Error){result["code"]=(e as NSError).code;done("denied")}
 func webView(_ w:WKWebView,didFail n:WKNavigation!,withError e:Error){result["code"]=(e as NSError).code;done("denied")}
 func webView(_ w:WKWebView,didFinish n:WKNavigation!) {
    if fault{done("unexpected");return}
    if !device && !sample && w.url?.absoluteString != "https://api64.ipify.org/" {done("redirect");return}
    let readback = #"""
    ({ip:document.body.innerText.trim().slice(0,64),tz:Intl.DateTimeFormat().resolvedOptions().timeZone,
      lang:navigator.language,firstLanguage:navigator.languages?.[0] || '',platform:navigator.platform,
      agent:navigator.userAgent.includes('Macintosh') && navigator.userAgent.includes('AppleWebKit/')?'webkit-mac':'other',
      offset:new Date().getTimezoneOffset()})
    """#
    w.evaluateJavaScript(readback,in:nil,in:.defaultClient){ reply in
        guard case .success(let data)=reply,let d=data as? [String:Any] else{self.done("script");return}
        self.result=d
        if self.device {
            w.evaluateJavaScript(deviceScript,in:nil,in:.defaultClient){ response in
                guard case .success(let v)=response,let dict=v as? [String:Any] else{self.done("script");return}
                self.result["device"]=dict
                self.done("ok")
            }
            return
        }
        guard self.rtc,let target=self.rtcTarget else{self.done("ok");return}
        w.callAsyncJavaScript(iceScript,arguments:["server":target],in:nil,in:.defaultClient){ res in
          if case .success(let v)=res,let fields=v as? [String:Any] {
            self.result["rtc"]=fields["rtc"] as? String ?? "error"
            self.result["iceState"]=fields["iceState"] as? String ?? "unknown"
          } else {self.result["rtc"]="error"}
          self.done("ok")
        }
    }
 }
}
let checker=Probe()
checker.start()
app.run()
