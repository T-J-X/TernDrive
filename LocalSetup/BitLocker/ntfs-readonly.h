/* SPDX-License-Identifier: MIT
 * One libbde source behind upstream NTFS-3G's existing device abstraction.
 */
#ifndef TERNDRIVE_BITLOCKER_NTFS_H
#define TERNDRIVE_BITLOCKER_NTFS_H
#include "bde-source.h"
#include <ntfs-3g/device.h>
#include <ntfs-3g/volume.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <errno.h>
#include <stdint.h>
#include <unistd.h>

static struct {
    struct td_bde_source *source;
    int64_t position;
} td_bde_ntfs;

static int td_ntfs_open(struct ntfs_device *device,int flags) {
    if(flags!=O_RDONLY || NDevOpen(device) || td_bde_ntfs.source) { errno=EROFS;return -1; }
    if(td_bde_open(&td_bde_ntfs.source)) return -1;
    td_bde_ntfs.position=0;
    NDevSetReadOnly(device);NDevSetOpen(device);
    return 0;
}
static int td_ntfs_close(struct ntfs_device *device) {
    td_bde_close(&td_bde_ntfs.source);
    td_bde_ntfs.position=0;
    NDevClearOpen(device);
    return 0;
}
static s64 td_ntfs_seek(struct ntfs_device *device,s64 offset,int whence) {
    (void)device;
    s64 bytes=(s64)td_bde_size(td_bde_ntfs.source),base;
    switch(whence) {
        case SEEK_SET:base=0;break;
        case SEEK_CUR:base=td_bde_ntfs.position;break;
        case SEEK_END:base=bytes;break;
        default:errno=EINVAL;return -1;
    }
    if(base<0 || base>bytes || offset<-base || offset>bytes-base) { errno=EINVAL;return -1; }
    td_bde_ntfs.position=base+offset;
    return td_bde_ntfs.position;
}
static s64 td_ntfs_pread(struct ntfs_device *device,void *buffer,s64 count,s64 offset) {
    (void)device;
    if(count<0 || count>16*1024*1024) { errno=EIO;return -1; }
    return td_bde_pread(td_bde_ntfs.source,buffer,(size_t)count,offset);
}
static s64 td_ntfs_read(struct ntfs_device *device,void *buffer,s64 count) {
    s64 result=td_ntfs_pread(device,buffer,count,td_bde_ntfs.position);
    if(result>0)td_bde_ntfs.position+=result;
    return result;
}
static s64 td_ntfs_write(struct ntfs_device *device,const void *buffer,s64 count) {
    (void)device;(void)buffer;(void)count;errno=EROFS;return -1;
}
static s64 td_ntfs_pwrite(struct ntfs_device *device,const void *buffer,s64 count,s64 offset) {
    (void)offset;return td_ntfs_write(device,buffer,count);
}
static int td_ntfs_sync(struct ntfs_device *device) {
    if(NDevDirty(device)) { errno=EROFS;return -1; }
    return 0;
}
static int td_ntfs_stat(struct ntfs_device *device,struct stat *info) {
    (void)device;
    if(fstat(3,info))return -1;
    info->st_mode=S_IFREG|0400;
    info->st_size=(off_t)td_bde_size(td_bde_ntfs.source);
    return 0;
}
static int td_ntfs_ioctl(struct ntfs_device *device,unsigned long request,void *value) {
    (void)device;(void)request;(void)value;errno=ENOTTY;return -1;
}
static struct ntfs_device_operations td_ntfs_operations={
    .open=td_ntfs_open,.close=td_ntfs_close,.seek=td_ntfs_seek,.read=td_ntfs_read,
    .write=td_ntfs_write,.pread=td_ntfs_pread,.pwrite=td_ntfs_pwrite,.sync=td_ntfs_sync,
    .stat=td_ntfs_stat,.ioctl=td_ntfs_ioctl
};
static ntfs_volume *td_bde_ntfs_mount(void) {
    struct ntfs_device *device=ntfs_device_alloc("/dev/fd/3",0,&td_ntfs_operations,NULL);
    if(!device)return NULL;
    ntfs_volume *volume=ntfs_device_mount(device,NTFS_MNT_RDONLY|NTFS_MNT_FORENSIC);
    if(!volume) {
        if(NDevOpen(device))td_ntfs_close(device);
        ntfs_device_free(device);
    }
    return volume;
}
#endif
