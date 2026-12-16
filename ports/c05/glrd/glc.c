// C.05 glc：调用 prctl(0x676c7264, cmd, ptr, len) 触发 glrd 模块。
// 用法：glc probe | glc insmod <path> | glc rmmod <name>
// freestanding 静态二进制：只用 raw syscall，无 libc。

#define SYS_prctl 167
#define SYS_write 64
#define SYS_exit_group 94
#define GL_MAGIC 0x676c7264UL

static long sc4(long n, long a, long b, long c, long d)
{
    register long x8 asm("x8") = n;
    register long x0 asm("x0") = a;
    register long x1 asm("x1") = b;
    register long x2 asm("x2") = c;
    register long x3 asm("x3") = d;
    asm volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

static unsigned long slen(const char *s) { unsigned long n = 0; while (s[n]) n++; return n; }

static int seq(const char *a, const char *b)
{
    while (*a && *a == *b) { a++; b++; }
    return *a == *b;
}

static void putn(long v)
{
    char b[32]; int i = 0; long x = v;
    if (x < 0) { sc4(SYS_write, 1, (long)"-", 1, 0); x = -x; }
    if (x == 0) { b[i++] = '0'; }
    while (x > 0) { b[i++] = '0' + (x % 10); x /= 10; }
    while (i > 0) { char c = b[--i]; sc4(SYS_write, 1, (long)&c, 1, 0); }
}

__attribute__((used, noinline)) static void cmain(long *sp)
{
    long argc = sp[0];
    char **argv = (char **)&sp[1];
    long cmd = 0, ret = -1;
    char *arg = 0;

    if (argc >= 2) {
        if (seq(argv[1], "probe")) cmd = 3;
        else if (seq(argv[1], "insmod")) cmd = 1;
        else if (seq(argv[1], "rmmod")) cmd = 2;
    }
    if (cmd && argc >= 3) arg = argv[2];
    if (!cmd || (cmd != 3 && (!arg || !arg[0]))) {
        sc4(SYS_write, 1, (long)"usage: glc probe|insmod <path>|rmmod <name>\n", 45, 0);
        sc4(SYS_exit_group, 2, 0, 0, 0);
    }
    ret = sc4(SYS_prctl, GL_MAGIC, cmd, (long)arg, arg ? (long)(slen(arg) + 1) : 0);
    sc4(SYS_write, 1, (long)"ret=", 4, 0);
    putn(ret);
    sc4(SYS_write, 1, (long)"\n", 1, 0);
    sc4(SYS_exit_group, ret < 0 ? 1 : 0, 0, 0, 0);
    for (;;) { }
}

__attribute__((naked)) void _start(void)
{
    asm volatile("mov x29, #0\n"
                 "mov x0, sp\n"
                 "bl cmain\n");
}

