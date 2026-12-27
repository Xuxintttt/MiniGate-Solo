// Isolate the physical service without touching the Automatic location.
#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#define OK(x) if(!(x)){fprintf(stderr,"SC configuration refused at line %d: %s\n",__LINE__,SCErrorString(SCError()));return 1;}
static void one(CFMutableDictionaryRef d,CFStringRef k,CFStringRef v) {
    CFArrayRef a=CFArrayCreate(NULL,(const void **)&v,1,&kCFTypeArrayCallBacks);
    CFDictionarySetValue(d,k,a); CFRelease(a);
}
int main(int argc,char**argv) {
    OK(geteuid()==0 && (argc==2 || argc==5))
    int trial=!strcmp(argv[1],"dryrebind") || !strcmp(argv[1],"dryprepare");
    int setup=trial || !strcmp(argv[1],"prepare") || !strcmp(argv[1],"rebind");
    if(setup){
      struct in_addr ip,mask;
      OK(argc==5 && argv[2][0]=='e' && argv[2][1]=='n' && strlen(argv[2])>2 && strlen(argv[2])<=5)
      OK(strspn(argv[2]+2,"0123456789")==strlen(argv[2]+2) && inet_pton(AF_INET,argv[3],&ip)==1 && inet_pton(AF_INET,argv[4],&mask)==1)
    }
    CFStringRef dev=setup?CFStringCreateWithCString(NULL,argv[2],kCFStringEncodingUTF8):NULL;
    CFStringRef addr=setup?CFStringCreateWithCString(NULL,argv[3],kCFStringEncodingUTF8):NULL;
    CFStringRef masktext=setup?CFStringCreateWithCString(NULL,argv[4],kCFStringEncodingUTF8):NULL;
    SCPreferencesRef p=SCPreferencesCreate(NULL,CFSTR("MiniGateSolo controlled LAN"),NULL);
    OK(p && SCPreferencesLock(p,TRUE))
    SCNetworkSetRef orig=SCNetworkSetCopyCurrent(p),target=NULL;
    CFArrayRef sets=SCNetworkSetCopyAll(p);
    for(CFIndex i=0;i<CFArrayGetCount(sets);i++){
        SCNetworkSetRef s=(SCNetworkSetRef)CFArrayGetValueAtIndex(sets,i);
        if(SCNetworkSetGetName(s) && CFEqual(SCNetworkSetGetName(s),CFSTR("MiniGateSolo"))) target=s;
    }
    if(setup){
        int change=!strcmp(argv[1],"rebind") || !strcmp(argv[1],"dryrebind");
        OK(orig && (change ? target!=NULL : (trial || target==NULL)))
        CFArrayRef list=SCNetworkSetCopyServices(orig);
        SCNetworkInterfaceRef wifi=NULL;
        for(CFIndex i=0;i<CFArrayGetCount(list);i++){
            SCNetworkInterfaceRef it=SCNetworkServiceGetInterface((SCNetworkServiceRef)CFArrayGetValueAtIndex(list,i));
            CFStringRef b=SCNetworkInterfaceGetBSDName(it);
            if(b && CFEqual(b,dev) && CFEqual(SCNetworkInterfaceGetInterfaceType(it),kSCNetworkInterfaceTypeIEEE80211))wifi=it;
        }
        OK(wifi)
        SCNetworkServiceRef svc=NULL;
        if(change){
            CFArrayRef old=SCNetworkSetCopyServices(target);
            OK(old && CFArrayGetCount(old)==1)
            svc=(SCNetworkServiceRef)CFArrayGetValueAtIndex(old,0);
            OK(svc && SCNetworkServiceGetName(svc) && CFEqual(SCNetworkServiceGetName(svc),CFSTR("MiniGateSolo Wi-Fi")))
            SCNetworkInterfaceRef intf=SCNetworkServiceGetInterface(svc);
            OK(intf && SCNetworkInterfaceGetBSDName(intf) && CFEqual(SCNetworkInterfaceGetBSDName(intf),dev))
        }else{
            target=SCNetworkSetCreate(p);
            OK(target && SCNetworkSetSetName(target,trial?CFSTR("MiniGateSolo Preflight"):CFSTR("MiniGateSolo")))
            svc=SCNetworkServiceCreate(p,wifi);
            OK(svc && SCNetworkServiceEstablishDefaultConfiguration(svc))
            OK(SCNetworkSetAddService(target,svc))
            OK(SCNetworkServiceSetName(svc,trial?CFSTR("MiniGateSolo Preflight Wi-Fi"):CFSTR("MiniGateSolo Wi-Fi")))
        }
        SCNetworkProtocolRef v4=SCNetworkServiceCopyProtocol(svc,kSCNetworkProtocolTypeIPv4);
        SCNetworkProtocolRef v6=SCNetworkServiceCopyProtocol(svc,kSCNetworkProtocolTypeIPv6);
        SCNetworkProtocolRef dns=SCNetworkServiceCopyProtocol(svc,kSCNetworkProtocolTypeDNS);
        OK(v4 && v6 && dns)
        CFMutableDictionaryRef dict=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(dict,kSCPropNetIPv4ConfigMethod,kSCValNetIPv4ConfigMethodManual);
        one(dict,kSCPropNetIPv4Addresses,addr);
        one(dict,kSCPropNetIPv4SubnetMasks,masktext);
        // No router. The only privileged route is created with the SSH-linked utun.
        OK(SCNetworkProtocolSetConfiguration(v4,dict))
        CFDictionaryRemoveAllValues(dict);
        CFDictionarySetValue(dict,kSCPropNetIPv6ConfigMethod,kSCValNetIPv6ConfigMethodAutomatic);
        OK(SCNetworkProtocolSetConfiguration(v6,dict))
        OK(SCNetworkProtocolSetEnabled(v6,false))
        CFDictionaryRemoveAllValues(dict);
        one(dict,kSCPropNetDNSServerAddresses,CFSTR("198.19.77.1"));
        OK(SCNetworkProtocolSetConfiguration(dns,dict))
        OK(SCNetworkProtocolSetEnabled(dns,true))
        OK(SCNetworkServiceSetEnabled(svc,true))
        if(trial){SCPreferencesUnlock(p);CFRelease(p);puts("validation only, no changes committed");return 0;}
        OK(SCPreferencesCommitChanges(p))
        if(change){OK(SCPreferencesApplyChanges(p))}
        puts("MiniGateSolo network prepared.");
    } else if(!strcmp(argv[1],"activate")){
        OK(target && SCNetworkSetSetCurrent(target))
        OK(SCPreferencesCommitChanges(p) && SCPreferencesApplyChanges(p))
        puts("MiniGateSolo active");
    } else if(!strcmp(argv[1],"remove")){
        OK(target && !CFEqual(SCNetworkSetGetSetID(orig),SCNetworkSetGetSetID(target)))
        OK(SCNetworkSetRemove(target) && SCPreferencesCommitChanges(p))
    } else return 2;
    SCPreferencesUnlock(p);return 0;
}
