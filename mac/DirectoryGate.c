#include "DirectoryGate.h"
#include <sys/sysctl.h>
#include <sys/acl.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <membership.h>
#include <unistd.h>
#include <uuid/uuid.h>
#include <grp.h>
#include <errno.h>
#include <string.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <libproc.h>
#include <spawn.h>
#include <signal.h>
#include <sys/wait.h>

int mg_member(pid_t pid,int app) {
    if(pid<=0 || (app!=0 && app!=1))return -1;
    int mib[4]={CTL_KERN,KERN_PROC,KERN_PROC_PID,pid};
    struct kinfo_proc info={0};size_t len=sizeof(info);
    if(sysctl(mib,4,&info,&len,NULL,0)!=0 || len!=sizeof(info) ||
       info.kp_proc.p_pid!=pid || info.kp_eproc.e_ucred.cr_uid!=getuid())return -1;
    int count=info.kp_eproc.e_ucred.cr_ngroups;
    if(count<1 || count>NGROUPS)return -1;
    for(int i=0;i<count;i++)if(info.kp_eproc.e_ucred.cr_groups[i]==mg_tag(getuid(),app))return 1;
    return 0;
}
// A managed app needs its own TCC identity. These Darwin functions are not
// public SDK API. A missing symbol must never trigger an unlabelled launch.
typedef int (*set_responsibility_t)(posix_spawnattr_t *, int);
typedef pid_t (*get_responsibility_t)(pid_t);
int mg_own_responsibility(pid_t pid) {
    get_responsibility_t owner=dlsym(RTLD_DEFAULT,"responsibility_get_pid_responsible_for_pid");
    return pid>1 && owner && owner(pid)==pid;
}
pid_t mg_launch_app(int app,const char *work,char *const argv[],char *const envp[]) {
    if((app!=0 && app!=1) || getuid()<501 || geteuid()!=getuid() ||
       mg_member(getpid(),app)!=1 || mg_member(getpid(),1-app)!=0 ||
       !work || work[0]!='/' || !argv || !argv[0] || argv[0][0]!='/' || !envp)return -1;
    set_responsibility_t setOwner=dlsym(RTLD_DEFAULT,"responsibility_spawnattrs_setdisclaim");
    if(!setOwner || !dlsym(RTLD_DEFAULT,"responsibility_get_pid_responsible_for_pid"))return -1;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_t io;
    if(posix_spawnattr_init(&attr))return -1;
    if(posix_spawn_file_actions_init(&io)){posix_spawnattr_destroy(&attr);return -1;}
    pid_t pid=-1;
    sigset_t mask,defaults;
    sigemptyset(&mask);sigemptyset(&defaults);sigaddset(&defaults,SIGPIPE);
    int err=posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT |
        POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_SETPGROUP |
        POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    if(!err)err=posix_spawnattr_setpgroup(&attr,0);
    if(!err)err=posix_spawnattr_setsigmask(&attr,&mask);
    if(!err)err=posix_spawnattr_setsigdefault(&attr,&defaults);
    if(!err)err=setOwner(&attr,1);
    if(!err){
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
        if(__builtin_available(macOS 26.0,*))err=posix_spawn_file_actions_addchdir(&io,work);
        else
#endif
        err=posix_spawn_file_actions_addchdir_np(&io,work);
    }
    for(int fd=0;fd<3 && !err;fd++)
        err=posix_spawn_file_actions_addopen(&io,fd,"/dev/null",fd ? O_WRONLY : O_RDONLY,0);
    if(!err)err=posix_spawn(&pid,argv[0],&io,&attr,argv,envp);
    posix_spawn_file_actions_destroy(&io);
    posix_spawnattr_destroy(&attr);
    if(err || pid<=1)return -1;
    // Only the just-created, still suspended child is eligible. No application
    // code runs until the executable, both groups, and responsibility agree.
    char path[PROC_PIDPATHINFO_MAXSIZE]={0};
    if(proc_pidpath(pid,path,sizeof(path))<=0 || strcmp(path,argv[0]) ||
       mg_member(pid,app)!=1 || mg_member(pid,1-app)!=0 ||
       !mg_own_responsibility(pid) || kill(pid,SIGCONT)){
        kill(pid,SIGKILL);
        while(waitpid(pid,NULL,0)<0 && errno==EINTR){}
        return -1;
    }
    return pid;
}
static int tag_uuid(int app,uuid_t key) {
    if(getuid()<501 || getuid()>1000000 || (app!=0 && app!=1))return -1;
    gid_t marker=mg_tag(getuid(),app);
    errno=0;
    if(getgrgid(marker)!=NULL || errno!=0)return -1;
    if(mbr_gid_to_uuid(marker,key))return -1;
    static const uint8_t synthetic[12]={0xaa,0xaa,0xbb,0xbb,0xcc,0xcc,0xdd,0xdd,0xee,0xee,0xff,0xff};
    return memcmp(key,synthetic,12)==0 ? 0:-1;
}
// Denying search on the directory prevents path traversal to descendants.
// Only the selected directory's ACL is touched, never the files inside it.
static const acl_permset_mask_t blocked =
    ACL_LIST_DIRECTORY | ACL_SEARCH | ACL_ADD_FILE | ACL_ADD_SUBDIRECTORY |
    ACL_DELETE_CHILD | ACL_DELETE | ACL_WRITE_ATTRIBUTES | ACL_WRITE_EXTATTRIBUTES;
static int belongs(acl_entry_t entry,int app){
    acl_tag_t type;acl_permset_mask_t mask=0;
    if(acl_get_tag_type(entry,&type) || type!=ACL_EXTENDED_DENY ||
       acl_get_permset_mask_np(entry,&mask) || mask!=blocked)return 0;
    uuid_t key;
    if(tag_uuid(app,key))return 0;
    void *v=acl_get_qualifier(entry);
    if(!v)return 0;
    int same=memcmp(key,v,16)==0;
    acl_free(v);
    if(!same)return 0;
    acl_flagset_t flags;
    if(acl_get_flagset_np(entry,&flags))return 0;
    return !acl_get_flag_np(flags,ACL_ENTRY_INHERITED) &&
           !acl_get_flag_np(flags,ACL_ENTRY_FILE_INHERIT) &&
           !acl_get_flag_np(flags,ACL_ENTRY_DIRECTORY_INHERIT) &&
           !acl_get_flag_np(flags,ACL_ENTRY_ONLY_INHERIT);
}
int mg_acl(const char *directory,int app,int change) {
    if(change < -1 || change>1 || !directory || directory[0]!='/')return -1;
    uuid_t key;
    if(tag_uuid(app,key) || mg_member(getpid(),app)!=0)return -2;
    int fd=open(directory,O_CLOEXEC|O_DIRECTORY|O_RDONLY|O_NOFOLLOW);
    if(fd<0)return -3;
    int result=-4;acl_t acl=NULL;
    char actual[MAXPATHLEN]={0};
    struct stat st;struct statfs volume;
    if(fstat(fd,&st) || !S_ISDIR(st.st_mode) || st.st_uid!=getuid() ||
       fstatfs(fd,&volume) || !(volume.f_flags&MNT_LOCAL) || strcmp(volume.f_fstypename,"apfs") ||
       fcntl(fd,F_GETPATH,actual)<0 || strcmp(directory,actual))goto end;
    errno=0;
    acl=acl_get_fd_np(fd,ACL_TYPE_EXTENDED);
    if(!acl && errno!=ENOENT && errno!=0)goto end;
    if(!acl)acl=acl_init(1);
    if(!acl)goto end;
    acl_entry_t entry=NULL;
    int next=ACL_FIRST_ENTRY,priority=1,found=0;
    while(acl_get_entry(acl,next,&entry)==0){
        next=ACL_NEXT_ENTRY;
        if(belongs(entry,app)){
            if(!priority && change>=0){result=-5;goto end;}
            found=1;break;
        }
        if(!belongs(entry,1-app))priority=0;
    }
    if(!change || found==(change==1)){result=found;goto end;}
    if(change>0){
        if(acl_create_entry_np(&acl,&entry,0) || acl_set_tag_type(entry,ACL_EXTENDED_DENY) ||
           acl_set_qualifier(entry,key) || acl_set_permset_mask_np(entry,blocked))goto end;
    }else if(acl_delete_entry(acl,entry))goto end;
    if(acl_set_fd_np(fd,acl,ACL_TYPE_EXTENDED))goto end;
    result=(change>0);
end:
    if(acl)acl_free(acl);
    close(fd);
    return result;
}
