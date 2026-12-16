// SPDX-License-Identifier: GPL-2.0
/*
 * glprobe: C.05 只读探针模块（数据符号读取）
 *
 * 背景：C.05 的 CONFIG_KALLSYMS_ALL=n，/proc/kallsyms 只有函数符号，数据符号
 * （selinux_state / builtin_trusted_keys / init_cred ...）拿不到；而写死 static 地址
 * 又受 KASLR slide 影响。本模块用“导入符号的运行时地址”反推 slide：
 *      slide = (unsigned long)&printk - PRINTK_STATIC
 * 于是不需要任何额外导入（printk 的 CRC 已从设备镜像提取），签名也不用在加载前改字节。
 *
 * 全程只读：只对已知映射段（.kernel/.kernel2/.bss）内的地址做一次 8 字节读取，
 * 不写内核内存、不注册 hook、不改任何全局状态。
 */
#include <linux/init.h>
#include <linux/module.h>

#define GLP_N 8

/* 设备镜像里的静态地址（/tmp/vmlinux-c05.elf，运行时 + slide） */
#define PRINTK_STATIC   0xffffff800813fed4UL   /* printk 函数 */
#define A_BTK           0xffffff800a2d76a0UL   /* builtin_trusted_keys（.bss） */
#define A_SS            0xffffff800a3c7fe0UL   /* selinux_state->ss = state+0x4cb0（.bss） */
#define A_MODDIS        0xffffff800a2d2648UL   /* modules_disabled（.bss） */
#define A_INITCRED      0xffffff8009f6a820UL   /* init_cred（.data） */
#define A_INITTASK_CRED 0xffffff8009f5d7d0UL   /* init_task.real_cred（+0x7d0） */
#define A_PERFPAR       0xffffff8009f4f17cUL   /* sysctl_perf_event_paranoid */
#define A_PIDMAX        0xffffff8009f6a600UL   /* pid_max */
#define A_SELSTATE      0xffffff800a3c3330UL   /* selinux_state 基址 */

static const unsigned long glp_targets[GLP_N] = {
	A_BTK, A_SS, A_MODDIS, A_INITCRED,
	A_INITTASK_CRED, A_PERFPAR, A_PIDMAX, A_SELSTATE,
};

static int __init glprobe_init(void)
{
	unsigned long slide = (unsigned long)(void *)&printk - PRINTK_STATIC;
	int i;

	printk("glprobe: printk=%016lx slide=%016lx\n",
	       (unsigned long)(void *)&printk, slide);

	for (i = 0; i < GLP_N; i++) {
		unsigned long a = glp_targets[i] + slide;
		unsigned long v = *(volatile unsigned long *)a;

		printk("glprobe: [%d] %016lx = %016lx\n", i, a, v);
	}

	return 0;
}

static void __exit glprobe_exit(void)
{
}

module_init(glprobe_init);
module_exit(glprobe_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("C.05 read-only data-symbol probe");
MODULE_AUTHOR("GhostLock research");
