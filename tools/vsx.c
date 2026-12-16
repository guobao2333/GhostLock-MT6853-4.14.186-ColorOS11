/* vsx: 测 vmsplice 在 count=巨大值时的返回值/errno */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <sys/types.h>
#include <stdint.h>
#include <stdarg.h>
#include <dlfcn.h>

static int (*p_logprint)(int, const char *, const char *, ...) = 0;
static void lg(const char *fmt, ...) {
  char b[300]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  if (p_logprint) p_logprint(4, "vsx", "%s", b);
}

__attribute__((constructor))
static void main_(void) {
  void *h = dlopen("liblog.so", RTLD_NOW);
  if (h) p_logprint = (int (*)(int, const char *, const char *, ...))dlsym(h, "__android_log_print");
  int pfd[2]; pipe(pfd);
  struct iovec iov[8]; memset(iov, 0, sizeof iov);
  uint64_t A = 0xffffff8c7a1d3d50ULL; /* 假值，只为长度计算 */
  uint64_t FL = A + 0x50;
  /* 情形 1：Σlen = T（T 为负 ssize_t），iov[7] 单独一个巨大 len */
  uint64_t T = 0xffffff8c7a493340ULL;
  iov[0].iov_base = (void*)1; iov[0].iov_len = 0;
  iov[1].iov_base = 0; iov[1].iov_len = FL;
  iov[2].iov_base = (void*)0x5a; iov[2].iov_len = 0;
  iov[4].iov_base = (void*)200; iov[4].iov_len = 0;
  iov[6].iov_base = (void*)0x1234; iov[6].iov_len = 0;
  iov[7].iov_base = 0; iov[7].iov_len = T - FL;
  lg("case1 len7=%016llx", (unsigned long long)iov[7].iov_len);
  errno = 0;
  long r = syscall(SYS_vmsplice, pfd[1], iov, 8, 0);
  lg("case1 vmsplice ret=%ld errno=%d", r, errno);

  /* 情形 2：Σlen = 小的正数 T（对照） */
  memset(iov, 0, sizeof iov);
  iov[7].iov_base = 0; iov[7].iov_len = 0x1000;
  errno = 0;
  r = syscall(SYS_vmsplice, pfd[1], iov, 8, 0);
  lg("case2 vmsplice ret=%ld errno=%d", r, errno);
  lg("done");
}
