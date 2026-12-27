#import <Foundation/Foundation.h>
#include <assert.h>
#include <sys/stat.h>
#define ROOT "test"
#define SOLO_PRIVACY_FIXTURES 1
static BOOL valid=YES;
static BOOL trusted(const char *p,mode_t mode){return valid;}
#include "../mac/LocationGuard.h"
static void reset(int policy,MGSetting main,MGSetting other,int fault) {
    flag=policy; prefs[0]=main;prefs[1]=other;problem=fault;
    daemonID=101;wakeups=0;writes=0;reloads=0;valid=YES;
}
int main(void) {
    @autoreleasepool {
        for(int i=0;i<256;i++){
            if(i=='L'||i=='H'||i=='U'||i=='V')continue;
            reset(0,MGOn,MGOn,0);
            assert(privacyAction((char)i)=='D' && !writes && !reloads && !flag);
        }
        for(int err=1;err<=7;err++){
            reset(0,MGOn,MGOn,err);
            assert(privacyAction('L')=='N' && !flag && privacyAction('V')!='P');
        }
        reset(0,MGOn,MGOn,0);
        valid=NO;
        assert(privacyAction('L')=='N' && writes==0);
        reset(0,MGOn,MGOff,0);daemonID=0;
        assert(privacyAction('L')=='N' && privacyAction('V')=='N' && writes==0);
        reset(0,MGOn,MGOn,0);
        assert(privacyAction('H')=='N' && !writes);
        assert(privacyAction('L')=='Y' && reloads==1 && writes==2 && privacyAction('V')=='P');
        for(int i=0;i<100000;i++)assert(privacyAction('L')=='Y' && privacyAction('V')=='P');
        assert(reloads==1 && writes==2);
        prefs[1]=MGOn;
        assert(privacyAction('V')=='W' && privacyAction('H')=='Y' && reloads==2 && writes==3);
        assert(privacyAction('U')=='Y' && privacyAction('V')=='O' && !flag && writes==3);
        assert(privacyAction('H')=='N' && reloads==2 && writes==3);
        int runs=0;
        for(int i=-1;i<=1;i++)for(int first=-1;first<=2;first++)
        for(int second=-1;second<=2;second++)for(int err=0;err<8;err++){
            reset(i,(MGSetting)first,(MGSetting)second,err);
            char status=privacyAction('V');
            assert((status=='P')==(i==1 && first==MGOff && (second==MGOff || second==MGAbsent)));
            assert(writes==0 && !reloads);
            char locked=privacyAction('L');
            if(i<0 || first==MGUnknown || second==MGUnknown)assert(locked=='N' && !writes);
            if(locked=='Y')assert(privacyAction('V')=='P' && flag==1 && storedOff() && daemonID>1);
            assert(writes<=2 && reloads<=1);
            int count=writes, signalled=reloads;
            (void)privacyAction('U');
            assert(writes==count && signalled==reloads);
            runs++;
        }
        printf("Privacy guard: %d policy/fault combinations, 252 unrelated opcodes, 100000 idempotent locks\n",runs);
    }
}
