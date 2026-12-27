// Offline fixtures for the exact script compiled into the WebKit probe.
// Run with node tests/webrtc.mjs. No real peer connections or DNS.
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const swift=readFileSync(new URL('../mac/Probe.swift',import.meta.url),'utf8')
const body=swift.split('let iceScript = #"""')[1].split('"""#')[0]
const AsyncFunction=Object.getPrototypeOf(async function(){}).constructor
const run=new AsyncFunction('RTCPeerConnection','server','setTimeout','clearTimeout',body)
const mdns='12345678-0102-0304-0506-abcdefabcdef.local'
const line=(a,t='host',suffix='')=>'candidate:123 1 udp 2122260223 '+a+' 34567 typ '+t+suffix
async function probe({event=null,sdp='',state='gathering',broken=false}={}){
    let closed=false
    class PC{
        constructor(){this.iceGatheringState=state}
        createDataChannel(){}
        async createOffer(){if(broken) throw Error('failed')}
        async setLocalDescription(){
            this.localDescription={sdp:'v=0\r\n'+(sdp?'a='+sdp+'\r\n':'')}
            if(event)this.onicecandidate({candidate:event})
            this.onicecandidate({candidate:null})
        }
        close(){closed=true}
    }
    let r
    try{r=await run(PC,'stun:192.0.2.1:49152',cb=>queueMicrotask(cb),()=>{})}
    finally{assert.equal(closed,true)}
    assert.ok(!JSON.stringify(r).includes(mdns))
    return r
}
assert.deepEqual(await run(undefined),{rtc:'unavailable'})
assert.deepEqual(await probe(),{rtc:'none',iceState:'window'})
assert.deepEqual(await probe({sdp:line(mdns),state:'complete'}),{rtc:'mdns',iceState:'complete'})
assert.deepEqual(await probe({event:{candidate:line(mdns),type:'host',address:mdns}}),{rtc:'mdns',iceState:'window'})
for(const addr of ['10.1.2.3','192.168.3.4','192.128.1.2','fe80::12','2001:db8::1','198.19.77.2','::ffff:10.0.1.1']){
    assert.equal((await probe({sdp:line(addr)})).rtc,'literal')
    assert.equal((await probe({event:{candidate:line(mdns),address:addr},sdp:line(mdns)})).rtc,'literal')
    assert.equal((await probe({event:{candidate:line(mdns),relatedAddress:addr}})).rtc,'literal')
    assert.equal((await probe({sdp:line(mdns,'host',' raddr '+addr+' rport 123')})).rtc,'literal')
}
for(const t of ['srflx','prflx','relay','unknown']){
    assert.equal((await probe({event:{candidate:line(mdns,t)}})).rtc,'nonhost')
    assert.equal((await probe({sdp:line(mdns,t)})).rtc,'nonhost')
}
assert.equal((await probe({event:{candidate:'invalid'}})).rtc,'unexpected')
assert.equal((await probe({sdp:line('a.local.example')})).rtc,'unexpected')
assert.equal((await probe({state:'new'})).iceState,'unknown')
await assert.rejects(probe({broken:true}))
console.log('PASS · WebKit candidate, raw line, SDP, address classes, timeout and cleanup')

