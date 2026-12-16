/* keyt6: 严格判定 install_process_keyring 是否真的把 keyring 装进 cred */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <stdarg.h>
#include <dlfcn.h>
#include <sys/syscall.h>

static int (*p_logprint)(int, const char *, const char *, ...) = 0;
static void lg(const char *fmt, ...) {
  char b[300]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  if (p_logprint) p_logprint(4, "keyt6", "%s", b);
}
static long kc(long cmd,long a2,long a3){ return syscall(__NR_keyctl,cmd,a2,a3,0,0); }

__attribute__((constructor))
static void main_(void) {
  void *h = dlopen("liblog.so", RTLD_NOW);
  if (h) p_logprint = (int (*)(int, const char *, const char *, ...))dlsym(h, "__android_log_print");
  long r;
  errno=0; r=kc(0,-2,0); lg("PROC nocreate-before ret=%ld errno=%d (126=ENOKEY 未装)",r,errno);
  errno=0; r=kc(0,-2,1); lg("PROC create ret=%ld errno=%d",r,errno);
  errno=0; r=kc(0,-2,0); lg("PROC nocreate-after ret=%ld errno=%d (13=已装但被拒)",r,errno);
  errno=0; r=kc(0,-2,0); lg("PROC nocreate-after2 ret=%ld errno=%d",r,errno);
  errno=0; r=kc(0,-1,1); lg("THREAD create ret=%ld errno=%d",r,errno);
  errno=0; r=kc(0,-1,0); lg("THREAD nocreate-after ret=%ld errno=%d",r,errno);
  lg("done");
}
