// Local validation only. No device is opened and no audio samples are read.
#include <CoreAudio/CoreAudio.h>
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>
#include <stdlib.h>
#include <time.h>
#include "../mac/DirectoryGate.h"

static int field(AudioObjectID object, UInt32 key, void *value, UInt32 n) {
    AudioObjectPropertyAddress p={key,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size=n;
    return AudioObjectGetPropertyData(object,&p,0,NULL,&size,value)==noErr && size==n;
}
typedef pid_t (*owner_fn)(pid_t);
int main(int argc,char **argv) {
    if(argc<4 || argc>5)return 2;
    int seconds=atoi(argv[1]);
    pid_t ids[]={atoi(argv[2]),atoi(argv[3])};
    int seen[2]={0,0},last[2]={-1,-1};
    if(seconds<0 || seconds>1800 || ids[0]<=1 || ids[1]<=1 || ids[0]==ids[1])return 2;
    owner_fn owner=dlsym(RTLD_DEFAULT,"responsibility_get_pid_responsible_for_pid");
    if(!owner)return 3;
    for(int a=0;a<2;a++) {
        printf("%s pid=%d tag0=%d tag1=%d owner=%d\n",a?"Claude":"ChatGPT",ids[a],
               mg_member(ids[a],0),mg_member(ids[a],1),owner(ids[a]));
        if(!mg_own_responsibility(ids[a]) || mg_member(ids[a],a)!=1 ||
           mg_member(ids[a],1-a)!=0)return 4;
    }
    if(!seconds)return 0;
    for(int t=0;t<seconds*10;t++){
        AudioObjectPropertyAddress list={kAudioHardwarePropertyProcessObjectList,
                                         kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        AudioObjectID objects[1024];UInt32 bytes=sizeof(objects);
        if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&list,0,NULL,&bytes,objects)!=noErr)return 5;
        int active[2]={0,0};
        for(int i=0;i<bytes/sizeof(*objects);i++){
            pid_t pid=0;UInt32 recording=0;
            if(!field(objects[i],kAudioProcessPropertyIsRunningInput,&recording,sizeof(recording)) ||
               !recording || !field(objects[i],kAudioProcessPropertyPID,&pid,sizeof(pid)))continue;
            pid_t root=owner(pid);
            for(int a=0;a<2;a++)if(root==ids[a] || pid==ids[a])active[a]=pid;
        }
        for(int a=0;a<2;a++){
            if(active[a]!=last[a]){
                printf("%ld %s inputPID=%d\n",(long)time(NULL),a?"Claude":"ChatGPT",active[a]);
                fflush(stdout);
            }
            if(active[a])seen[a]++;
            last[a]=active[a];
        }
        if(seen[0]>=3 && seen[1]>=3 && !active[0] && !active[1])break;
        usleep(100000);
    }
    printf("Observed active samples (100 ms interval): ChatGPT=%d Claude=%d\n",seen[0],seen[1]);
    return seen[0]>=3 && seen[1]>=3 ? 0:6;
}
