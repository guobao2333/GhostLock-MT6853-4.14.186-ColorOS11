// SPDX-License-Identifier: GPL-2.0
#include <linux/init.h>
#include <linux/module.h>

static int __init c05_hello_init(void)
{
	pr_info("c05_hello: loaded\n");
	return 0;
}

static void __exit c05_hello_exit(void)
{
	pr_info("c05_hello: unloaded\n");
}

module_init(c05_hello_init);
module_exit(c05_hello_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("C.05 trusted-keyring load probe");
MODULE_AUTHOR("GhostLock research");
