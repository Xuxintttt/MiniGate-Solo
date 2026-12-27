// JavaScript for Automation. No page contents, tab titles or URLs are
// returned, saved, or used outside this process. Never quit the browser.
function relevantURL(value) {
    if (typeof value !== "string") return false;
    const host = value.match(/^https?:\/\/(?:[^\/\\?#@]*@)?([a-z0-9.-]+)\.?(?::[0-9]+)?(?:[\/?#]|$)/i);
    if (!host) return false;
    const h = host[1].toLowerCase().replace(/\.$/,"");
    return ["claude.ai","claude.com","claudeusercontent.com","claude.site","console.anthropic.com","platform.anthropic.com"].some(
        function(d){return h===d || h.endsWith("."+d);}
    );
}
// A candidate never becomes scriptable just because it handles HTTP.
// Only explicitly supported browser IDs can receive automation events.
const known={
    "com.apple.Safari":"Safari","com.apple.SafariTechnologyPreview":"Safari Technology Preview",
    "com.google.Chrome":"Chrome","com.google.Chrome.beta":"Chrome Beta","com.google.Chrome.canary":"Chrome Canary",
    "org.chromium.Chromium":"Chromium","com.brave.Browser":"Brave","com.microsoft.edgemac":"Edge","com.vivaldi.Vivaldi":"Vivaldi"
};
const manual={
    "org.mozilla.firefox":"Firefox","org.mozilla.firefoxdeveloperedition":"Firefox Developer",
    "org.mozilla.nightly":"Firefox Nightly","company.thebrowser.Browser":"Arc","com.operasoftware.Opera":"Opera",
    "com.kagi.kagimacOS":"Orion","app.zen-browser.zen":"Zen","com.openai.atlas":"Atlas",
    "com.duckduckgo.macos.browser":"DuckDuckGo","com.browseros.BrowserOS":"BrowserOS",
    "com.adspower.adspower":"AdsPower","com.adspower.browser":"AdsPower"
};
function has(table,key){return Object.prototype.hasOwnProperty.call(table,key)}
function discover() {
    ObjC.import("AppKit");
    const w=$.NSWorkspace.sharedWorkspace;
    const handlers=Object.create(null);
    for(const scheme of ["http","https"]){
        const urls=w.URLsForApplicationsToOpenURL($.NSURL.URLWithString(scheme+"://example.com/"));
        if(!urls || !Number.isInteger(Number(urls.count)) || urls.count<1)throw Error("cannot enumerate handlers");
        for(let i=0;i<urls.count;++i){
            const url=urls.objectAtIndex(i);
            const id=ObjC.unwrap($.NSBundle.bundleWithURL(url).bundleIdentifier);
            if(id)handlers[id]=true;
        }
    }
    const current=w.runningApplications;
    if(!Number.isInteger(Number(current.count))||current.count<1)throw Error("cannot enumerate applications");
    const items=[];
    for(let i=0;i<current.count;i++){
        const obj=current.objectAtIndex(i);
        const id=ObjC.unwrap(obj.bundleIdentifier)||"";
        const name=ObjC.unwrap(obj.localizedName)||"";
        // Embedded webviews and helpers aren't standalone browsers. Do not report
        // arbitrary app names or bundle IDs, including on an exception.
        const extra=id.indexOf("com.apple.Safari.WebApp.")===0 || Number(obj.activationPolicy)===0 && /(?:browser|浏览器|adspower|sunbrowser|bitbrowser|morelogin)/i.test(name);
        if(!has(known,id) && !has(manual,id) && !handlers[id] && !extra)continue;
        items.push({id:id,pid:Number(obj.processIdentifier),label:has(known,id)?known[id]:has(manual,id)?manual[id]:"其他浏览器",supported:has(known,id)});
    }
    return items;
}
function examine(items,mode,obtain){
    const detail=mode==="scope" || mode==="review";
    const result={browsers:0,held:0,unsupported:0,closed:0,remaining:0};
    const counts=Object.create(null);
    const rows=[];
    for(const o of items)counts[o.id]=(counts[o.id]||0)+1;
    for(const obj of items){
        const row={name:obj.label,state:"pending",matches:0}; rows.push(row);
        if(!obj.supported){result.unsupported++;row.state="manual";continue;}
        result.browsers++;
        if(!obj.id || counts[obj.id]!==1){result.held++;row.state="duplicate";continue;}
        if(mode==="scope" || mode==="list")continue;
        try {
            const app=obtain(obj);
            if(!app.running())throw Error("not running");
            const windows=app.windows();
            if(!Array.isArray(windows))throw Error("no window list");
            for(let w=0;w<windows.length;w++){
                const win=windows[w], tabs=win.tabs();
                // Safari may expose an auxiliary window with no tab collection.
                // Never skip a window on null alone or on an AppleEvent error.
                if(tabs===null && (obj.id==="com.apple.Safari" || obj.id==="com.apple.SafariTechnologyPreview")
                    && win.tabs.length===0 && win.currentTab()===null && win.document()===null)continue;
                if(!Array.isArray(tabs))throw Error("no tab list");
                for(let n=tabs.length-1;n>=0;n--){
                    const tab=tabs[n];
                    const first=tab.url();
                    if(typeof first!=="string" || first.length===0)throw Error("no address");
                    if(!relevantURL(first))continue;
                    row.matches++;
                    if(mode!=="close"){result.remaining++; continue;}
                    if(!app.running() || tab.url()!==first || !relevantURL(tab.url()))throw Error("tab changed");
                    tab.close();result.closed++;
                }
            }
            row.state="checked";
        }catch(e){result.held++;row.state="held";}
    }
    if(detail)result.rows=rows;
    return result;
}
function liveBrowser(o){
    // Bind to the running instance. Refuse a replacement between enumeration and use.
    const live=$.NSRunningApplication.runningApplicationWithProcessIdentifier(o.pid);
    if(!live || ObjC.unwrap(live.bundleIdentifier)!==o.id || live.terminated)throw Error("browser changed");
    return Application(o.id);
}
function perform(mode,snapshot,obtain){
    const items=snapshot();
    if(mode==="close"){
        // A denied automation request in another browser must be discovered before
        // the first close, even when several supported browsers are running.
        const ready=examine(items,"inspect",obtain);
        if(ready.unsupported || ready.held)return ready;
        const fingerprint=a=>a.map(o=>o.id+"#"+o.pid).sort().join("|");
        if(fingerprint(items)!==fingerprint(snapshot())){ready.held++;return ready;}
    }
    return examine(items,mode,obtain);
}
function run(args) {
    if(args.length!==1 || ["inspect","close","selftest","list","scope","review"].indexOf(args[0])<0) throw Error("mode");
    if(args[0]==="selftest"){
        if(!["https://claude.ai/new","https://chat.claude.ai/","https://console.anthropic.com","HTTPS://claude.com:443/a","https://x.claudeusercontent.com/"].every(relevantURL) ||
            ["https://notclaude.ai/","https://claude.ai.other.test/","https://example.org/claude.ai","https://claude.ai@other.test/","https://icloud.com/","file:///tmp/claude.ai"].some(relevantURL))throw Error("domain rules");
        return "ok";
    }
    return JSON.stringify(perform(args[0],discover,liveBrowser));
}
