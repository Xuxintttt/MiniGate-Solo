// System keychain item. Only this installed root-only tool reads the secret.
// Reads and writes travel on anonymous pipes, never via argv or the environment.
#include <Security/Security.h>
#include <unistd.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <libproc.h>
#include <sys/resource.h>
static const char service[]="local.minigate.solo.v1.transport";
static const char account[]="configured-ssh";
int main(int argc,char **argv) {
  struct rlimit limit={0,0};setrlimit(RLIMIT_CORE,&limit);
  if(getuid()!=0||geteuid()!=0||argc!=2)return 77;
  SecKeychainSetUserInteractionAllowed(false);
  SecKeychainRef kc=NULL; SecKeychainItemRef ref=NULL;
  OSStatus rc=SecKeychainOpen("/Library/Keychains/System.keychain",&kc);
  if(rc!=errSecSuccess)return 76;
  void *bytes=NULL; UInt32 count=0;
  rc=SecKeychainFindGenericPassword(kc,sizeof(service)-1,service,sizeof(account)-1,account,&count,&bytes,&ref);
  if(!strcmp(argv[1],"init") && rc==errSecItemNotFound){
    unsigned char buffer[16384]={0};
    size_t n=fread(buffer,1,sizeof(buffer),stdin);
    if(isatty(0)||n==sizeof(buffer)||n<16||ferror(stdin)||buffer[0]!='{'||buffer[n-1]!='}')return 65;
    rc=SecKeychainAddGenericPassword(kc,sizeof(service)-1,service,sizeof(account)-1,account,(UInt32)n,buffer,NULL);
    for(size_t i=0;i<sizeof(buffer);i++) ((volatile unsigned char *)buffer)[i]=0;
  }else if(!strcmp(argv[1],"init")){ if(rc==0)rc=errSecDuplicateItem; }
  else if(!strcmp(argv[1],"fetch")){
    char parent[PROC_PIDPATHINFO_MAXSIZE]={0};
    if(proc_pidpath(getppid(),parent,sizeof(parent))<=0||strcmp(parent,"/Library/MiniGateSolo/Relay"))return 77;
    struct stat st;
    if(fstat(1,&st)!=0||!S_ISFIFO(st.st_mode))return 77;
    if(rc==0 && count>0 && fwrite(bytes,1,count,stdout)!=count)return 74;
  }else if(strcmp(argv[1],"check")) return 64;
  if(bytes)SecKeychainItemFreeContent(NULL,bytes);
  if(ref)CFRelease(ref);
  CFRelease(kc);
  if(rc){fprintf(stderr,"System keychain OSStatus %d\n",(int)rc);return 1;}
  return 0;
}
