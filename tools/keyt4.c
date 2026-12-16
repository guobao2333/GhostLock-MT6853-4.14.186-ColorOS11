/* keyt4: 逐个测试 keyring 创建/链接，打印 errno */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <stdarg.h>
#include <dlfcn.h>
#include <sys/syscall.h>

#define KEYCTL_GET_KEYRING_ID 0
#define KEYCTL_JOIN_SESSION_KEYRING 1
#define KEYCTL_LINK 8
#define KEY_SPEC_THREAD_KEYRING (-1)
#define KEY_SPEC_PROCESS_KEYRING (-2)
#define KEY_SPEC_SESSION_KEYRING (-3)
#define KEY_SPEC_USER_KEYRING (-4)
#define KEY_SPEC_USER_SESSION_KEYRING (-5)

static int (*p_logprint)(int, const char *, const char *, ...) = 0;
static void lg(const char *fmt, ...) {
  char b[300]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  if (p_logprint) p_logprint(4, "keyt4", "%s", b);
}

static long kc(long cmd, long a2, long a3, long a4, long a5) {
  return syscall(__NR_keyctl, cmd, a2, a3, a4, a5);
}

__attribute__((constructor))
static void main_(void) {
  void *h = dlopen("liblog.so", RTLD_NOW);
  if (h) p_logprint = (int (*)(int, const char *, const char *, ...))dlsym(h, "__android_log_print");
  long r;
  errno = 0; r = kc(KEYCTL_JOIN_SESSION_KEYRING, (long)"leaktest", 0, 0, 0);
  lg("JOIN session ret=%ld errno=%d", r, errno);
  int session_id = (int)r;

  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_SESSION_KEYRING, 1, 0, 0);
  lg("GET session create ret=%ld errno=%d", r, errno);
  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_SESSION_KEYRING, 0, 0, 0);
  lg("GET session nocreate ret=%ld errno=%d", r, errno);

  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_PROCESS_KEYRING, 1, 0, 0);
  lg("GET process create ret=%ld errno=%d", r, errno);
  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_PROCESS_KEYRING, 1, 0, 0);
  lg("GET process create2 ret=%ld errno=%d", r, errno);

  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_PROCESS_KEYRING, 0, 0, 0);
  lg("GET process nocreate-after ret=%ld errno=%d (13=存在但被拒, 126 ENOKEY=未创建)", r, errno);
  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_THREAD_KEYRING, 1, 0, 0);
  lg("GET thread create ret=%ld errno=%d", r, errno);
  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_THREAD_KEYRING, 0, 0, 0);
  lg("GET thread nocreate-after ret=%ld errno=%d", r, errno);
  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_USER_KEYRING, 1, 0, 0);
  lg("GET user create ret=%ld errno=%d", r, errno);
  errno = 0; r = kc(KEYCTL_GET_KEYRING_ID, KEY_SPEC_USER_SESSION_KEYRING, 1, 0, 0);
  lg("GET user_session create ret=%ld errno=%d", r, errno);

  errno = 0; r = syscall(__NR_add_key, "user", "k1", "v1", 2, KEY_SPEC_SESSION_KEYRING);
  lg("add_key->session ret=%ld errno=%d", r, errno);
  errno = 0; r = syscall(__NR_add_key, "user", "k2", "v2", 2, KEY_SPEC_PROCESS_KEYRING);
  lg("add_key->process ret=%ld errno=%d", r, errno);
  errno = 0; r = syscall(__NR_add_key, "user", "k3", "v3", 2, KEY_SPEC_THREAD_KEYRING);
  lg("add_key->thread ret=%ld errno=%d", r, errno);

  if (session_id > 0) {
    errno = 0; r = kc(KEYCTL_LINK, KEY_SPEC_PROCESS_KEYRING, session_id, 0, 0);
    lg("link process->session ret=%ld errno=%d", r, errno);
  }
  lg("done");
}
