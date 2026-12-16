/* gtool：放在 /data/local/tmp 里（标签 shell_data_file ⇒ exec 后不换域，留在 init）。
   用法：gtool id | ls <dir> | cat <file> | wc <file> | enforce | ctx | write <file> <text> */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <sys/stat.h>
static long readfile(const char*p,char**out){
  int f=open(p,O_RDONLY); if(f<0) return -1;
  size_t cap=1<<16,len=0; char*b=malloc(cap); long n;
  while((n=read(f,b+len,cap-len))>0){ len+=(size_t)n; if(len==cap){ cap<<=1; b=realloc(b,cap);} }
  close(f); *out=b; return (long)len;
}
int main(int c,char**v){
  if(c<2){ fprintf(stderr,"usage: gtool id|ls|cat|wc|enforce|ctx|write\n"); return 2; }
  if(!strcmp(v[1],"id")){ printf("uid=%d euid=%d gid=%d egid=%d\n",getuid(),geteuid(),getgid(),getegid()); return 0; }
  if(!strcmp(v[1],"ctx")){ char*b; long n=readfile("/proc/self/attr/current",&b); if(n<0){perror("ctx");return 1;} fwrite(b,1,(size_t)n,stdout); return 0; }
  if(!strcmp(v[1],"enforce")){ char*b; long n=readfile("/sys/fs/selinux/enforce",&b); if(n<0){perror("enforce");return 1;} printf("%.*s\n",(int)n,b); return 0; }
  if(!strcmp(v[1],"wc")){ char*b; if(c<3)return 2; long n=readfile(v[2],&b); if(n<0){perror(v[2]);return 1;} printf("%ld %s\n",n,v[2]); return 0; }
  if(!strcmp(v[1],"cat")){ char*b; if(c<3)return 2; long n=readfile(v[2],&b); if(n<0){perror(v[2]);return 1;} fwrite(b,1,(size_t)n,stdout); return 0; }
  if(!strcmp(v[1],"ls")){ const char*d=c>2?v[2]:"."; DIR*dir=opendir(d); if(!dir){perror(d);return 1;} struct dirent*e; int cnt=0;
    while((e=readdir(dir))){ printf("%s\n",e->d_name); if(++cnt>=200) break; } closedir(dir); return 0; }
  if(!strcmp(v[1],"write")){ if(c<4)return 2; int f=open(v[2],O_WRONLY|O_CREAT|O_TRUNC,0666); if(f<0){perror(v[2]);return 1;}
    write(f,v[3],strlen(v[3])); write(f,"\n",1); close(f); return 0; }
  fprintf(stderr,"unknown cmd\n"); return 2;
}
