#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
int main(void){
  int s=socket(AF_INET,SOCK_STREAM,0), one=1; struct sockaddr_in a={0};
  if(s<0) return 1; setsockopt(s,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one));
  a.sin_family=AF_INET; a.sin_port=htons(18182); a.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
  if(bind(s,(struct sockaddr*)&a,sizeof(a))<0 || listen(s,4)<0) return 2;
  for(;;){ int c=accept(s,0,0); if(c<0) continue;
    static const char r[]="HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 34\r\n\r\nGHOSTLOCK_BACKEND uid=0 caps=full\n";
    write(c,r,sizeof(r)-1); close(c);
  }
}
