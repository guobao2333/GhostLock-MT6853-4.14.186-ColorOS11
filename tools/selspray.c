/* selspray: 验证 pselect6 fd 位图喷雾机制（用户态可观测部分）
 * 1) 把目标 fd 号都做成 socketpair 端（可读可写）
 * 2) 用位图选中的 fd 调 pselect6，回读 in/out 掩码是否等于预期
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <stdarg.h>
#include <dlfcn.h>
#include <sys/syscall.h>
#include <sys/resource.h>

static int (*p_logprint)(int, const char *, const char *, ...) = 0;
static void lg(const char *fmt, ...) {
  char b[400]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  if (p_logprint) p_logprint(4, "selspray", "%s", b);
}

#define NFDS 320
#define NB ((NFDS + 63) / 64) /* 5 qwords */

static int sockpair[2];

static int mkpair(int a, int b) {
  int sv[2];
  if (syscall(SYS_socketpair, 1 /*AF_UNIX*/, 1 /*SOCK_STREAM*/, 0, sv) < 0) return -1;
  /* 数据双向放一个字节：两端都"可读" */
  if (write(sv[1], "x", 1) != 1) return -1;
  if (write(sv[0], "x", 1) != 1) return -1;
  if (dup2(sv[0], a) < 0) return -1;
  if (dup2(sv[1], b) < 0) return -1;
  close(sv[0]); close(sv[1]);
  return 0;
}

__attribute__((constructor))
static void main_(void) {
  void *h = dlopen("liblog.so", RTLD_NOW);
  if (h) p_logprint = (int (*)(int, const char *, const char *, ...))dlsym(h, "__android_log_print");
  struct rlimit rl;
  if (getrlimit(RLIMIT_NOFILE, &rl) == 0) lg("rlim_nofile cur=%lu max=%lu", (unsigned long)rl.rlim_cur, (unsigned long)rl.rlim_max);

  /* 测试：把 fd 128..191 全部开成 socketpair 端（每个 fd 一个端，对端放在 400+） */
  int peers[64];
  for (int i = 0; i < 64; i++) {
    int sv[2];
    if (syscall(SYS_socketpair, 1, 1, 0, sv) < 0) { lg("socketpair fail i=%d errno=%d", i, errno); return; }
    write(sv[0], "y", 1); /* 让 sv[1] 可读 */
    write(sv[1], "y", 1); /* 让 sv[0] 可读 */
    if (dup2(sv[0], 128 + i) < 0) { lg("dup2 fail i=%d errno=%d", i, errno); return; }
    peers[i] = dup2(sv[1], 400 + i); /* 对端放到 400+ */
    close(sv[0]); close(sv[1]);
    if (peers[i] < 0) { lg("dup2 peer fail i=%d errno=%d", i, errno); return; }
  }
  lg("fds ready");

  /* 位图：只选 fd 128..191 中的一些（保持与内核一致：in 集按位选 fd） */
  static unsigned long in[NB], out[NB], ex[NB];
  memset(in, 0, sizeof in); memset(out, 0, sizeof out); memset(ex, 0, sizeof ex);
  uint64_t pat = 0x1122334455667788ULL;
  ((uint64_t *)in)[2] = pat; /* fds 128..191 */
  ((uint64_t *)out)[2] = 0;  /* 不选 out */
  /* pselect6(320, in, out, ex, NULL, NULL) */
  errno = 0;
  long r = syscall(SYS_pselect6, NFDS, in, out, ex, 0, 0);
  lg("pselect ret=%ld errno=%d", r, errno);
  lg("in[2] after=%016llx (want %016llx)", (unsigned long long)((uint64_t *)in)[2], (unsigned long long)(pat & 0xffffffffffffffffULL));
  lg("out[2] after=%016llx", (unsigned long long)((uint64_t *)out)[2]);
  lg("done");
}
