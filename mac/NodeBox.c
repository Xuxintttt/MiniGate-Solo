// Independent from the original paired KeyBox. One immutable item per profile.
#include <Security/Security.h>
#include <unistd.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <libproc.h>
#include <sys/resource.h>
static const char service[]="local.minigate.solo.v2.network";
int main(int argc,char **argv) {
    struct rlimit lim={0,0};
    setrlimit(RLIMIT_CORE,&lim);
    if(getuid()!=0 || geteuid()!=0 || argc!=3 || strlen(argv[2])!=32 ||
       strspn(argv[2],"0123456789abcdef")!=32) return 77;
    int init=!strcmp(argv[1],"init"), fetch=!strcmp(argv[1],"fetch");
    int removeItem=!strcmp(argv[1],"remove");
    if(!init && !fetch && !removeItem && strcmp(argv[1],"check")) return 64;
    if(fetch) {
        char parent[PROC_PIDPATHINFO_MAXSIZE]={0};
        struct stat st;
        if(proc_pidpath(getppid(),parent,sizeof(parent))<=0 ||
           strcmp(parent,"/Library/MiniGateSolo/Relay") || fstat(1,&st)!=0 ||
           !S_ISFIFO(st.st_mode)) return 77;
    }
    SecKeychainSetUserInteractionAllowed(false);
    SecKeychainRef kc=NULL;
    OSStatus rc=SecKeychainOpen("/Library/Keychains/System.keychain",&kc);
    if(rc!=errSecSuccess) return 76;
    if(init) {
        struct stat st;
        if(fstat(0,&st)!=0 || !S_ISFIFO(st.st_mode)) return 65;
        unsigned char buf[16384]={0};
        size_t n=fread(buf,1,sizeof buf,stdin);
        if(n>=sizeof buf || n<16 || ferror(stdin) || buf[0]!='{' || buf[n-1]!='}') return 65;
        rc=SecKeychainAddGenericPassword(kc,sizeof(service)-1,service,32,argv[2],(UInt32)n,buf,NULL);
        for(size_t i=0;i<sizeof buf;i++) ((volatile unsigned char*)buf)[i]=0;
    } else {
        void *bytes=NULL; UInt32 count=0;
        SecKeychainItemRef item=NULL;
        rc=SecKeychainFindGenericPassword(kc,sizeof(service)-1,service,32,argv[2],&count,&bytes,&item);
        if(!rc && removeItem) rc=SecKeychainItemDelete(item);
        if(!rc && fetch && (!count || count>=16384 || fwrite(bytes,1,count,stdout)!=count || fflush(stdout))) rc=errSecIO;
        if(bytes) SecKeychainItemFreeContent(NULL,bytes);
        if(item) CFRelease(item);
    }
    CFRelease(kc);
    return rc==errSecSuccess ? 0 : 1;
}
