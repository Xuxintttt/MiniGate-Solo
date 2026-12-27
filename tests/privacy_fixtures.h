// Test target only. No system preference access and no system processes.
static MGSetting prefs[2];
static int flag, writes, wakeups, reloads, problem;
static pid_t daemonID;
static MGSetting locationPref(int i){return prefs[i];}
static BOOL writeOff(int i){
    writes++;
    if(problem==i+1)return NO;
    if(problem!=3)prefs[i]=MGOff;
    return YES;
}
static pid_t servicePID(void){return daemonID;}
static BOOL reloadLocation(pid_t pid) {
    assert(pid>1 && pid==daemonID);
    reloads++;
    if(problem==4)return NO;
    if(problem==5)daemonID=0;
    else if(problem!=6)daemonID++;
    return YES;
}
static void interval(void){assert(++wakeups<112);}
static int armed(void){return flag;}
static BOOL setArmed(BOOL value){if(problem==7)return NO;flag=value;return YES;}
