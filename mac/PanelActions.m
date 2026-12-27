// On-demand launchd service. No path, command, argument, environment variable
// or credential is accepted from a client. The location actions cannot
// grant access, change per-app permissions or release the network filter.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <launch.h>
#include <poll.h>
#include <signal.h>
#include <fcntl.h>
#include <unistd.h>
#include <spawn.h>
#include <errno.h>
#include <grp.h>
#include <pwd.h>
#include "DirectoryGate.h"
#define ROOT "/Library/MiniGatePanelActions"
#define TOOL "/Library/MiniGateSolo/solo.py"
#define APP "/Applications/MiniGate Solo.app"
static BOOL trusted(const char *p, mode_t kind) {
    struct stat s;
    return lstat(p,&s)==0 && s.st_uid==0 && (s.st_mode&S_IFMT)==kind && !(s.st_mode&0022);
}
#include "LocationGuard.h"
// Ignore the historical APPROVED_UID build flag. Only a root-owned local
// enrollment can choose the account, never the build host or socket client.
#define MACHINE "/Library/MiniGateSolo/machine.json"
static uid_t ownerUID(void) {
    if(!trusted(ROOT,S_IFDIR) || !trusted("/Library/MiniGateSolo",S_IFDIR) ||
       !trusted(TOOL,S_IFREG) || !trusted("/Library/MiniGateSolo/policy.py",S_IFREG))return 0;
    int fd=open(MACHINE,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    if(fd<0)return 0;
    struct stat s;
    unsigned char buffer[65536];
    BOOL ok=fstat(fd,&s)==0 && S_ISREG(s.st_mode) && s.st_uid==0 && !(s.st_mode&0022) &&
        s.st_nlink==1 && s.st_size>0 && s.st_size<=sizeof(buffer) &&
        read(fd,buffer,sizeof(buffer))==s.st_size;
    close(fd);
    if(!ok)return 0;
    NSData *data=[NSData dataWithBytes:buffer length:(NSUInteger)s.st_size];
    id config=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if(![config isKindOfClass:NSDictionary.class] || ![config[@"UID"] isKindOfClass:NSNumber.class] ||
       ![config[@"User"] isKindOfClass:NSString.class] || ![config[@"Version"] isEqual:@"2.1.0"])return 0;
    NSNumber *number=config[@"UID"];
    uid_t uid=number.unsignedIntValue;
    if(uid<501 || uid>1000000 || ![number isEqualToNumber:@(uid)])return 0;
    struct passwd *pw=getpwuid(uid);
    if(!pw || !pw->pw_name || ![config[@"User"] isEqualToString:[NSString stringWithUTF8String:pw->pw_name]])return 0;
    return uid;
}
static BOOL consoleOK(uid_t uid) {
    struct stat info;
    return uid >= 501 && uid==ownerUID() && stat("/dev/console",&info)==0 && info.st_uid==uid;
}
// New installations record Owner.uid before the network is enrolled. Only
// the location controls may use it, only while machine.json does not exist.
static BOOL privacyConsole(uid_t uid) {
    if(consoleOK(uid))return YES;
    struct stat st;
    if(uid<501 || uid>1000000 || stat("/dev/console",&st) || st.st_uid!=uid ||
       !trusted(ROOT,S_IFDIR) || !trusted("/Library/MiniGateSolo",S_IFDIR) ||
       !lstat(MACHINE,&st) || errno!=ENOENT || !trusted(ROOT "/Owner.uid",S_IFREG))return NO;
    int fd=open(ROOT "/Owner.uid",O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    if(fd<0)return NO;
    char value[32], expected[32];
    int bytes=snprintf(expected,sizeof(expected),"%u\n",(unsigned)uid);
    ssize_t count=read(fd,value,sizeof(value));
    close(fd);
    return bytes>0 && bytes<sizeof(value) && count==bytes && !memcmp(expected,value,bytes);
}
static BOOL authentic(int fd) {
    uid_t uid; gid_t gid;
    if(getpeereid(fd,&uid,&gid) || !privacyConsole(uid)) return NO;
    audit_token_t audit={0};
    socklen_t size=sizeof(audit);
    if(getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&audit,&size) || size!=sizeof(audit))return NO;
    NSDictionary *attrs=@{(__bridge NSString *)kSecGuestAttributeAudit:[NSData dataWithBytes:&audit length:sizeof(audit)]};
    SecCodeRef guest=NULL;
    if(SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,kSecCSDefaultFlags,&guest)!=errSecSuccess || !guest)return NO;
    SecStaticCodeRef code=NULL;
    SecRequirementRef required=NULL;
    CFURLRef url=NULL;
    BOOL ok=NO;
    NSString *rule=@"identifier \"local.minigate.solo.panel\" and cdhash H\"" APPROVED_CDHASH "\"";
    if(SecRequirementCreateWithString((__bridge CFStringRef)rule,0,&required)==errSecSuccess &&
       SecCodeCheckValidity(guest,0,required)==errSecSuccess &&
       SecCodeCopyStaticCode(guest,0,&code)==errSecSuccess &&
       SecCodeCopyPath(code,0,&url)==errSecSuccess) {
        NSString *path=[(__bridge NSURL *)url path];
        ok=([path isEqualToString:@APP] || [path isEqualToString:@APP "/Contents/MacOS/MiniGate Solo"]) &&
           trusted(APP,S_IFDIR) && trusted(APP "/Contents/MacOS/MiniGate Solo",S_IFREG);
    }
    if(url)CFRelease(url);
    if(code)CFRelease(code);
    if(required)CFRelease(required);
    CFRelease(guest);
    return ok;
}
static const char *modeFor(char op) {
    if(op=='C')return "connect";
    if(op=='R')return "recheck";
    return NULL;
}
static BOOL requestAction(char op,uid_t peer) {
    const char *mode=modeFor(op);
    if(!mode || !consoleOK(peer) || access("/Library/MiniGateSolo/stop",F_OK)==0)return NO;
    BOOL active=trusted("/Library/MiniGateSolo/enabled",S_IFREG);
    if((op=='R')!=active)return NO;
    // No disconnected, failed, or concurrent request can select a less restrictive mode.
    char *const argv[]={"/usr/bin/python3","-I",TOOL,(char *)mode,NULL};
    char *const env[]={"PATH=/usr/bin:/bin:/usr/sbin:/sbin","HOME=/var/root","LC_ALL=C","USER=root",NULL};
    pid_t pid=0;
    posix_spawnattr_t attr;
    if(posix_spawnattr_init(&attr))return NO;
    if(posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT)){posix_spawnattr_destroy(&attr);return NO;}
    posix_spawn_file_actions_t io;
    if(posix_spawn_file_actions_init(&io)){posix_spawnattr_destroy(&attr);return NO;}
    int err=posix_spawn_file_actions_addopen(&io,0,"/dev/null",O_RDONLY,0);
    for(int i=1;!err && i<=2;i++)err=posix_spawn_file_actions_addopen(&io,i,"/dev/null",O_WRONLY,0);
    if(!err)err=posix_spawn(&pid,argv[0],&io,&attr,argv,env);
    posix_spawn_file_actions_destroy(&io);posix_spawnattr_destroy(&attr);
    if(err)return NO;
    int result=0;pid_t r;
    do {r=waitpid(pid,&result,0);}while(r<0 && errno==EINTR);
    return r==pid && WIFEXITED(result) && WEXITSTATUS(result)==0;
}
// Dedicated file-control labels. Only two built-in applications can request a label.
// They are launched under the console user's UID, after all privileged IDs have
// been dropped, in that user's own login session. Never add an existing group.
static int enterUserSession(int which) {
    uid_t owner=ownerUID();
    if(geteuid()!=0 || getuid()!=0 || !consoleOK(owner) || which<0 || which>1 ||
       owner>1000000 || !trusted(APP "/Contents/MacOS/MiniGate Solo",S_IFREG))return 77;
    gid_t marker=mg_tag(owner,which);
    errno=0;
    if(getgrgid(marker) || errno)return 78;
    struct passwd *pw=getpwuid(owner);
    if(!pw || !pw->pw_dir || !pw->pw_name || pw->pw_gid==0)return 79;
    gid_t group=pw->pw_gid;
    char *home=strdup(pw->pw_dir), *user=strdup(pw->pw_name);
    if(!home || !user || initgroups(user,group)!=0)return 80;
    gid_t groups[NGROUPS];
    int count=getgroups(NGROUPS,groups);
    if(count<1 || count>NGROUPS || setgid(group))return 81;
    for(int i=0;i<count;i++)if(groups[i]==marker)return 82;
    if(count==NGROUPS)count--;
    groups[count++]=marker;
    if(setgroups(count,groups) || setuid(owner) ||
       getuid()!=owner || geteuid()!=owner || getgid()!=group || getegid()!=group)return 83;
    if(setuid(0)==0 || getuid()!=owner || geteuid()!=owner)return 84;
    if(chdir(home))return 85;
    char *h=NULL,*u=NULL,*login=NULL;
    if(asprintf(&h,"HOME=%s",home)<0 || asprintf(&u,"USER=%s",user)<0 || asprintf(&login,"LOGNAME=%s",user)<0)return 86;
    char *const env[]={h,u,login,"PATH=/usr/bin:/bin:/usr/sbin:/sbin",NULL};
    char *const argv[]={APP "/Contents/MacOS/MiniGate Solo",which==0?"--session-chat":"--session-claude",NULL};
    execve(argv[0],argv,env);
    return 87;
}
static BOOL startSession(char op,uid_t peer) {
    if((op!='G' && op!='A') || !consoleOK(peer) ||
       !trusted("/Library/MiniGateSolo/enabled",S_IFREG) || access("/Library/MiniGateSolo/stop",F_OK)==0)return NO;
    char uid[20]={0};
    snprintf(uid,sizeof(uid),"%u",(unsigned)peer);
    char *const args[]={"/bin/launchctl","asuser",uid,ROOT "/PanelActions",op=='G'?"--tag-chat":"--tag-claude",NULL};
    char *const env[]={"PATH=/usr/bin:/bin:/usr/sbin:/sbin","HOME=/var/root","LC_ALL=C",NULL};
    posix_spawnattr_t attr;
    if(posix_spawnattr_init(&attr))return NO;
    if(posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT)){posix_spawnattr_destroy(&attr);return NO;}
    pid_t pid=0;
    int error=posix_spawn(&pid,args[0],NULL,&attr,args,env);
    posix_spawnattr_destroy(&attr);
    if(error)return NO;
    int result=0;pid_t r;
    do{r=waitpid(pid,&result,0);}while(r<0 && errno==EINTR);
    return r==pid && WIFEXITED(result) && WEXITSTATUS(result)==0;
}
// The authenticated, console-bound application can only read this fixed, root-only,
// bounded file. No input from the caller selects a path or a command.
static void securityHistory(int fd,uid_t peer) {
    const char *base="/Library/MiniGateSolo/Private";
    if(!consoleOK(peer)||!trusted(base,S_IFDIR))return;
    int f=open("/Library/MiniGateSolo/Private/security-v1.json",O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if(f<0){
        if(errno==ENOENT)(void)write(fd,"Y[]",3);
        return;
    }
    struct stat st;
    if(fstat(f,&st) || !S_ISREG(st.st_mode) || st.st_uid!=0 || st.st_nlink!=1 ||
       (st.st_mode&0077) || st.st_size<2 || st.st_size>96*1024){close(f);return;}
    NSMutableData *data=[NSMutableData dataWithLength:(NSUInteger)st.st_size+1];
    uint8_t *buf=data.mutableBytes;
    buf[0]='Y';
    ssize_t n=read(f,buf+1,(size_t)st.st_size);
    close(f);
    if(n!=st.st_size || !consoleOK(peer))return;
    size_t sent=0;
    while(sent<data.length){
        ssize_t w=write(fd,buf+sent,data.length-sent);
        if(w<=0)return;
        sent+=(size_t)w;
    }
}
static void serve(int fd) {
    struct timeval time={2,0};
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&time,sizeof(time));
    setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&time,sizeof(time));
    char reply='D';
    uid_t peer; gid_t group;
    if(!getpeereid(fd,&peer,&group) && authentic(fd) && privacyConsole(peer)) {
        char b[2]={0};
        ssize_t n=recv(fd,b,2,MSG_WAITALL); // require one byte, then write-side EOF
        if(n==1 && b[0]=='J' && consoleOK(peer)){securityHistory(fd,peer);return;}
        if(n==1 && (b[0]=='L' || b[0]=='H' || b[0]=='V' || b[0]=='U') && privacyConsole(peer))reply=privacyAction(b[0]);
        else if(n==1 && b[0]=='?' && consoleOK(peer))reply='Y';
        else if(n==1 && (b[0]=='G' || b[0]=='A'))reply=startSession(b[0],peer)?'Y':'N';
        else if(n==1 && modeFor(b[0])!=NULL)reply=requestAction(b[0],peer)?'Y':'N';
    }
    (void)write(fd,&reply,1);
}
int main(int argc,const char **argv) {
    @autoreleasepool {
        if(argc==2 && !strcmp(argv[1],"--test-map")) {
            for(int i=0;i<256;i++){
                const char *mode=modeFor((char)i);
                if(i=='C'){if(!mode||strcmp(mode,"connect"))return 10;}
                else if(i=='R'){if(!mode||strcmp(mode,"recheck"))return 11;}
                else if(mode)return 12;
            }
            puts("256 network opcodes checked; only connect and recheck invoke the protected daemon");
            return 0;
        }
        if(argc==2 && !strcmp(argv[1],"--tag-chat"))return enterUserSession(0);
        if(argc==2 && !strcmp(argv[1],"--tag-claude"))return enterUserSession(1);
        if(argc!=1 || getuid()!=0 || geteuid()!=0 || getppid()!=1)return 78;
        umask(0077);
        signal(SIGPIPE,SIG_IGN);
        int *fds=NULL;size_t count=0;
        if(launch_activate_socket("Actions",&fds,&count) || count!=1 || !fds)return 78;
        int listenfd=fds[0];free(fds);
        struct pollfd interested={.fd=listenfd,.events=POLLIN};
        while(poll(&interested,1,18000)>0) {
            @autoreleasepool{
                int fd=accept(listenfd,NULL,NULL);
                if(fd<0){if(errno==EINTR)continue;break;}
                serve(fd);close(fd);
            }
        }
        close(listenfd);
    }
    return 0;
}
