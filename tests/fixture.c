// Local, short-lived test only. No calls to a server or access to user data.
#include <signal.h>
#include <unistd.h>
#include <stdio.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <sys/wait.h>
#include <stdlib.h>
int main(void){
    alarm(40);
    int fd=socket(AF_INET,SOCK_STREAM,0);
    struct sockaddr_in address={.sin_family=AF_INET,.sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    if(fd<0 || bind(fd,(struct sockaddr *)&address,sizeof(address)) || listen(fd,1))return 71;
    pid_t child=fork();
    if(child<0)return 72;
    if(child==0){
        signal(SIGTERM,SIG_IGN);
        close(1);close(fd);
        execl("/bin/sleep","sleep","30",(char*)NULL);_exit(73);
    }
    printf("%d %d\n",getpid(),child);
    fflush(stdout);
    waitpid(child,NULL,0);
    return 0;
}
