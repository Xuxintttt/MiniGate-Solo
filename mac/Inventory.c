// Read-only macOS process inventory. Only PID lineage, start time and a class
// number leave the helper. Never output command arguments, environment or paths.
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <sys/proc.h>
#include <unistd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

enum { OTHER=0, DESKTOP=1, HELPER=2, COMMAND=3, UNCERTAIN=4, SYSTEM=5 };
static const char *leaf(const char *s){ const char *dot=strrchr(s,'/');return dot ? dot+1:s; }
static int script(int pid){
    int key[]={CTL_KERN,KERN_PROCARGS2,pid};
    size_t len=0;
    if(sysctl(key,3,NULL,&len,NULL,0) || len<sizeof(int)+2 || len>2*1024*1024)return 0;
    char *raw=calloc(len+1,1);
    if(!raw)return -1;
    size_t cap=len;
    int rc=0;
    if(!sysctl(key,3,raw,&len,NULL,0) && len>sizeof(int)){
        int n=0;memcpy(&n,raw,sizeof(int));
        const char *arg=raw+sizeof(int), *end=raw+len;
        arg+=strnlen(arg,(size_t)(end-arg));
        while(arg<end && !*arg)arg++;
        // Look only at the executable and script, never at command payloads.
        for(int index=0;arg<end && index<n && index<8;index++){
            size_t size=strnlen(arg,(size_t)(end-arg));
            if(!size || arg+size>=end)break;
            if(!strcmp(arg,"-e") || !strcmp(arg,"--eval") || !strcmp(arg,"-p"))break;
            if(strstr(arg,"/@anthropic-ai/claude-code/") &&
                (!strcmp(leaf(arg),"cli.js") || !strcmp(leaf(arg),"claude"))){rc=1;break;}
            if(index && *arg!='-')break;
            arg+=size+1;
        }
    }
    memset_s(raw,cap,0,cap);
    free(raw);return rc;
}
static int classify(int pid,const char *path,const char *name){
    const char *base=leaf(path);
    if(pid<2 || strstr(path,"/Safari.app/Contents/") || strstr(path,"/Google Chrome.app/Contents/") ||
       strstr(path,"/Firefox.app/Contents/") || strstr(path,"/Microsoft Edge.app/Contents/") ||
       strstr(path,"/Arc.app/Contents/") || strstr(path,"/Brave Browser.app/Contents/") ||
       strstr(path,"/Chromium.app/Contents/") || strstr(path,"/Vivaldi.app/Contents/") ||
       !strcmp(name,"cloudd") || !strcmp(name,"bird") ||
       !strncasecmp(name,"icloud",6) || !strcmp(name,"Finder") ||
       !strcmp(name,"WindowServer") || !strcmp(name,"loginwindow") ||
       !strcmp(name,"Dock") || !strcmp(name,"launchd") ||
       !strcmp(name,"accountsd") || !strcmp(name,"MiniGate Solo"))return SYSTEM;
    if(strstr(path,"/Claude.app/Contents/")){
        if(!strcmp(base,"Claude") && strstr(path,"/Contents/MacOS/Claude"))return DESKTOP;
        return HELPER;
    }
    if(strstr(path,"/.local/share/claude/versions/") ||
       strstr(path,"/Library/Application Support/Claude/claude-code-vm/") ||
       strstr(path,"/Library/Application Support/Claude/claude-code/") ||
       (strstr(path,"/@anthropic-ai/claude-code/") && !strcmp(base,"claude")) ||
       !strcmp(base,"claude"))return COMMAND;
    if(!strcmp(base,"node") || !strcmp(base,"bun") || !strcmp(base,"nodejs")){
        int cli=script(pid); if(cli<0)return UNCERTAIN;if(cli)return COMMAND;
    }
    // A helper outside the expected bundle may be unrelated. Refuse a switch
    // until it is gone, without blindly signalling an unrelated application.
    if(!strcmp(base,"Claude") || !strcmp(name,"Claude") || !strcmp(name,"claude") ||
       !strncmp(name,"Claude Helper",13) || !strncmp(base,"Claude Helper",13))return UNCERTAIN;
    return OTHER;
}
int main(void){
    int n=proc_listallpids(NULL,0);
    if(n<1 || n>250000)return 70;
    int count=n*2+512;
    pid_t *pids=calloc((size_t)count,sizeof(pid_t));
    if(!pids)return 71;
    n=proc_listallpids(pids,count*(int)sizeof(pid_t));
    if(n<1 || n>=count)return 72;
    for(int i=0;i<n;i++){
        const int pid=pids[i];if(pid<=0)continue;
        struct proc_bsdinfo b={0};
        if(proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&b,sizeof(b))!=(int)sizeof(b)){
            // A zombie can still answer kill(pid, 0). Let the independent
            // psutil census distinguish it from a missed, live process.
            continue;
        }
        if(b.pbi_status==SZOMB)continue;
        char path[PROC_PIDPATHINFO_MAXSIZE]={0};
        int found=proc_pidpath(pid,path,sizeof(path));
        const char *name=(*b.pbi_name?b.pbi_name:b.pbi_comm);
        int category=classify(pid,path,name);
        if(!found && !category && b.pbi_uid>=501 &&
           (!strcmp(name,"node") || !strcmp(name,"bun")))category=UNCERTAIN;
        printf("%d %u %u %llu %d\n",pid,b.pbi_ppid,b.pbi_uid,
            (unsigned long long)b.pbi_start_tvsec*1000000ULL+(unsigned long long)b.pbi_start_tvusec,category);
    }
    free(pids);
    return ferror(stdout)?74:0;
}
