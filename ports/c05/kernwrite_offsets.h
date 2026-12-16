/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GHOSTLOCK_C05_KERNWRITE_OFFSETS_H
#define GHOSTLOCK_C05_KERNWRITE_OFFSETS_H

/* All image-relative offsets use the C.05 link base 0xffffff8008080000. */
#define C05_OFF_BUILTIN_TRUSTED_KEYS 0x022576a0ULL

#define C05_OFF_ASHMEM_MISC         0x02095098ULL
#define C05_OFF_ASHMEM_MISC_FOPS    0x020950a8ULL
#define C05_OFF_ASHMEM_FOPS         0x014af9f8ULL
#define C05_OFF_CONFIGFS_READ_BIN   0x002b9430ULL
#define C05_OFF_CONFIGFS_WRITE_BIN  0x002b95b8ULL
#define C05_OFF_ASHMEM_LLSEEK       0x00d5fee4ULL
#define C05_OFF_ASHMEM_IOCTL        0x00d60048ULL
#define C05_OFF_COMPAT_ASHMEM_IOCTL 0x00d6092cULL
#define C05_OFF_ASHMEM_MMAP         0x00d60980ULL
#define C05_OFF_ASHMEM_OPEN         0x00d60af0ULL
#define C05_OFF_ASHMEM_RELEASE      0x00d60b78ULL

/* configfs_buffer fields, matched to C.05 fs/configfs/file.c. */
#define C05_CFG_MUTEX_OFF           0x20
#define C05_CFG_NEEDS_READ_FILL_OFF 0x48
#define C05_CFG_READ_IN_PROGRESS    0x4c
#define C05_CFG_WRITE_IN_PROGRESS   0x4d
#define C05_CFG_BIN_BUFFER_OFF      0x50
#define C05_CFG_BIN_BUFFER_SIZE_OFF 0x58
#define C05_CFG_CB_MAX_SIZE_OFF     0x5c

/* ashmem_area fields, matched to C.05 drivers/staging/android/ashmem.h. */
#define C05_ASHMEM_NAME_SIZE        267
#define C05_ASHMEM_LIST_OFF         0x110
#define C05_ASHMEM_FILE_OFF         0x120
#define C05_ASHMEM_SIZE_OFF         0x128
#define C05_ASHMEM_PROT_MASK_OFF    0x130
#define C05_ASHMEM_SET_NAME         0x41007701UL

#endif
