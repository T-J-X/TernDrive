/* SPDX-License-Identifier: MIT */
#ifndef TERNDRIVE_BTRFS_DARWIN_H
#define TERNDRIVE_BTRFS_DARWIN_H
#include <stdint.h>
#include <stddef.h>
#include <limits.h>
#include <unistd.h>
#include <libkern/OSByteOrder.h>
typedef uint8_t __u8;
typedef uint16_t __u16;
typedef uint32_t __u32;
typedef unsigned long long __u64;
typedef int32_t __s32;
typedef long long __s64;
typedef __u16 __le16;
typedef __u32 __le32;
typedef __u64 __le64;
#define bswap_16 OSSwapInt16
#define bswap_32 OSSwapInt32
#define bswap_64 OSSwapInt64
#define __BYTE_ORDER __BYTE_ORDER__
#define __BIG_ENDIAN __ORDER_BIG_ENDIAN__
#define EUCLEAN EIO
#define __attribute_const__ __attribute__((const))
#define st_atim st_atimespec
#define st_ctim st_ctimespec
#define st_mtim st_mtimespec
#define BTRFS_UUID_UNPARSED_SIZE 37
/* A corrupt offset terminates this unprivileged reader before any memory access. */
static inline void td_bounds(size_t total, size_t start, size_t count) {
    if (start > total || count > total - start) _exit(74);
}
int td_source_dup(void);
unsigned long long td_source_size(void);
#endif
