/* SPDX-License-Identifier: MIT */
#include <sys/stat.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdint.h>
#include <errno.h>
#include "darwin.h"
/* fd 3 is the sole source capability, established before sandbox/drop by caller. */
unsigned long long td_source_size(void) {
    struct stat st;
    int flags = fcntl(3, F_GETFL);
    if (flags < 0 || (flags & O_ACCMODE) != O_RDONLY || fstat(3, &st) < 0)
        return 0;
    if (S_ISREG(st.st_mode)) return st.st_size > 0 ? (uint64_t)st.st_size : 0;
    if (S_ISBLK(st.st_mode)) {
        uint64_t blocks = 0;
        uint32_t blocksize = 0;
        if (ioctl(3, DKIOCGETBLOCKCOUNT, &blocks) < 0 ||
            ioctl(3, DKIOCGETBLOCKSIZE, &blocksize) < 0 ||
            blocksize < 512 || blocksize > 65536 || (blocksize & (blocksize - 1)) ||
            blocks > INT64_MAX / blocksize) return 0;
        return blocks * blocksize;
    }
    return 0;
}
int td_source_dup(void) {
    uint64_t size = td_source_size();
    if (size < 16 * 1024 * 1024 || size > (1ULL << 50)) {
        errno = EINVAL;
        return -1;
    }
    return fcntl(3, F_DUPFD_CLOEXEC, 4);
}
