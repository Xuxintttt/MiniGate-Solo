// Fixed operations used only after authenticating the signed console panel.
// No coordinates, client-supplied arguments, direct database edits or enable operation.
#pragma once
#include <libproc.h>
#define GUARD_FILE ROOT "/Location.lock"
typedef enum { MGUnknown = -1, MGOff = 0, MGOn = 1, MGAbsent = 2 } MGSetting;
static BOOL preferencesOff(MGSetting primary, MGSetting secondary) {
    return primary==MGOff && (secondary==MGOff || secondary==MGAbsent);
}
#ifdef SOLO_PRIVACY_FIXTURES
#include "../tests/privacy_fixtures.h"
#else
static const char *const domains[]={"com.apple.locationd","com.apple.locationd.notbackedup"};

static MGSetting locationPref(int index) {
    CFStringRef name = index ? CFSTR("com.apple.locationd.notbackedup") : CFSTR("com.apple.locationd");
    if(!CFPreferencesSynchronize(name,CFSTR("_locationd"),kCFPreferencesCurrentHost)) return MGUnknown;
    CFTypeRef val=CFPreferencesCopyValue(CFSTR("LocationServicesEnabled"),name,CFSTR("_locationd"),kCFPreferencesCurrentHost);
    if(!val)return MGAbsent;
    MGSetting result = val==kCFBooleanFalse ? MGOff : val==kCFBooleanTrue ? MGOn : MGUnknown;
    CFRelease(val);
    return result;
}
// Locate a unique system daemon using its service account and full executable path.
static pid_t servicePID(void) {
    struct passwd *account=getpwnam("_locationd");
    if(!account || !account->pw_uid)return 0;
    pid_t ids[256],found=0;
    int bytes=proc_listpids(PROC_UID_ONLY,account->pw_uid,ids,sizeof(ids));
    if(bytes<=0 || bytes>=sizeof(ids) || bytes%sizeof(pid_t))return 0;
    for(int i=0;i<bytes/(int)sizeof(pid_t);i++){
        char path[PROC_PIDPATHINFO_MAXSIZE];
        if(ids[i]>1 && proc_pidpath(ids[i],path,sizeof(path))>0 && !strcmp(path,"/usr/libexec/locationd")){
            if(found)return 0;
            found=ids[i];
        }
    }
    return found;
}
// Use the service account's preferences session so cfprefsd retains ownership.
// Wait for a bounded interval. No shell or input from the panel.
static BOOL writeOff(int index) {
    char *const argv[]={"/usr/bin/sudo","-n","-H","-u","_locationd","--","/usr/bin/defaults",
        "-currentHost","write",(char *)domains[index],"LocationServicesEnabled","-bool","false",NULL};
    char *const env[]={"PATH=/usr/bin:/bin:/usr/sbin:/sbin","HOME=/var/root","LC_ALL=C","USER=root",NULL};
    posix_spawnattr_t attr;
    if(posix_spawnattr_init(&attr))return NO;
    pid_t child=0;
    int err=posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT);
    if(!err)err=posix_spawn(&child,argv[0],NULL,&attr,argv,env);
    posix_spawnattr_destroy(&attr);
    if(err || child<=1)return NO;
    for(int i=0;i<100;i++){
        int status=0;
        pid_t result=waitpid(child,&status,WNOHANG);
        if(result==child)return WIFEXITED(status) && WEXITSTATUS(status)==0;
        if(result<0 && errno!=EINTR)return NO;
        usleep(25000);
    }
    kill(child,SIGTERM);
    // A wedged helper must not block unrelated file or network requests.
    for(int i=0;i<20;i++){
        if(waitpid(child,NULL,WNOHANG)==child)return NO;
        usleep(10000);
    }
    if(waitpid(child,NULL,WNOHANG)==0)kill(child,SIGKILL);
    (void)waitpid(child,NULL,WNOHANG);
    return NO;
}
// Marker contains no identity, coordinates, or previous per-app permissions.
static int armed(void) {
    struct stat s;
    if(lstat(GUARD_FILE,&s))return errno==ENOENT ? 0:-1;
    return S_ISREG(s.st_mode) && s.st_nlink==1 && s.st_uid==0 && !(s.st_mode&0077) && s.st_size==0 ? 1:-1;
}
static BOOL setArmed(BOOL active) {
    int old=armed();
    if(old<0)return NO;
    if(old==(int)active)return YES;
    if(!active)return unlink(GUARD_FILE)==0 && armed()==0;
    int fd=open(GUARD_FILE,O_EXCL|O_CREAT|O_CLOEXEC|O_WRONLY|O_NOFOLLOW,0600);
    if(fd<0)return NO;
    return close(fd)==0 && armed()==1;
}
static BOOL reloadLocation(pid_t pid) {
    return pid>1 && (kill(pid,SIGTERM)==0 || errno==ESRCH);
}
static void interval(void) { usleep(50000); }
#endif
static BOOL storedOff(void) {
    return preferencesOff(locationPref(0),locationPref(1));
}
static BOOL lockServices(BOOL repair) {
    int policy=armed();
    if(policy<0 || (repair && policy!=1))return NO;
    MGSetting first=locationPref(0), extra=locationPref(1);
    if(first==MGUnknown || extra==MGUnknown)return NO;
    BOOL change=!preferencesOff(first,extra);
    if(change || repair){
        pid_t pid=servicePID();
        if(!pid)return NO;
        if(first!=MGOff && !writeOff(0))return NO;
        if(extra==MGOn && !writeOff(1))return NO;
        if(!storedOff())return NO;
        // Re-read the identity immediately before a graceful reload. launchd
        // owns the service. Never unload, force-kill or weaken SIP.
        if(servicePID()==pid && !reloadLocation(pid))return NO;
        for(int i=0;i<60 && servicePID()==pid;i++)interval();
        if(servicePID()==pid)return NO;
    }
    for(int i=0;i<50 && !servicePID();i++)interval();
    return servicePID()>1 && storedOff() && setArmed(YES);
}
static char privacyAction(char op) {
    if(!trusted(ROOT,S_IFDIR))return 'N';
    if(op=='L' || op=='H')return lockServices(op=='H')?'Y':'N';
    if(op=='U')return setArmed(NO)?'Y':'N';
    if(op!='V')return 'D';
    int state=armed();
    if(state<0 || !servicePID())return 'N';
    MGSetting first=locationPref(0),extra=locationPref(1);
    if(first==MGUnknown || extra==MGUnknown)return 'N';
    if(preferencesOff(first,extra))return state?'P':'O';
    if(first==MGOn || extra==MGOn)return state?'W':'E';
    return state?'W':'B';
}
