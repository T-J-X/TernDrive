#ifndef MACNTFS_NATIVE_DEVICE_IO_H
#define MACNTFS_NATIVE_DEVICE_IO_H
#include <stdint.h>
/// Uses public SDK disk ioctls on an already-open descriptor; returns errno or zero.
int MacNTFSReadDeviceGeometry(int descriptor, uint32_t *logical_sector,
                            uint32_t *physical_sector, uint64_t *block_count);
/// Terminal operation: the descriptor must be closed and never reused, including failure.
int MacNTFSEjectDevice(int descriptor);
int MacNTFSSynchronizeDevice(int descriptor);
#endif
