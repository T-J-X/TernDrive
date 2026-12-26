#include "NativeDeviceIO.h"
#include <errno.h>
#include <sys/disk.h>
#include <sys/ioctl.h>

int MacNTFSReadDeviceGeometry(int descriptor, uint32_t *logical_sector,
                            uint32_t *physical_sector, uint64_t *block_count) {
    if (ioctl(descriptor, DKIOCGETBLOCKSIZE, logical_sector) != 0) return errno;
    if (ioctl(descriptor, DKIOCGETPHYSICALBLOCKSIZE, physical_sector) != 0) return errno;
    if (ioctl(descriptor, DKIOCGETBLOCKCOUNT, block_count) != 0) return errno;
    return 0;
}

int MacNTFSEjectDevice(int descriptor) {
    if (ioctl(descriptor, DKIOCEJECT, 0) != 0) return errno;
    return 0;
}

int MacNTFSSynchronizeDevice(int descriptor) {
    if (ioctl(descriptor, DKIOCSYNCHRONIZECACHE, 0) != 0) return errno;
    return 0;
}
