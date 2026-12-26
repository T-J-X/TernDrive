/* TernDrive candidate: immutable preflight before upstream writable open.
 * No repair. Unknown state fails closed. See ntfs-existing-mount.md for scope.
 */
#ifndef TERNDRIVE_EXISTING_ADMISSION_H
#define TERNDRIVE_EXISTING_ADMISSION_H
#include "config.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <time.h>
#include "mft.h"
#include "attrib.h"
#include "device.h"
#include "dir.h"
#include "inode.h"
#include "logging.h"
#include "logfile.h"
#include "volume.h"
#include "unistr.h"

struct input {
    int fd;
    int source_fd;
    int source_access;
    s64 size;
    s64 position;
    struct stat identity;
    unsigned int write_attempts;
};

static int valid_identity(const struct stat *a, const struct stat *b)
{
    if (a->st_dev != b->st_dev || a->st_ino != b->st_ino ||
        (a->st_mode & S_IFMT) != (b->st_mode & S_IFMT)) return 0;
    if (S_ISBLK(a->st_mode)) return a->st_rdev == b->st_rdev;
    return S_ISREG(a->st_mode) && a->st_uid == getuid() && a->st_nlink == 1 &&
        a->st_size == b->st_size && a->st_size >= 1024 * 1024 &&
        a->st_size <= 1024LL * 1024 * 1024;
}

static int input_open(struct ntfs_device *dev, int flags)
{
    struct input *in = dev->d_private;
    struct stat observed;
    int access = fcntl(in->source_fd, F_GETFL);
    if (flags != O_RDONLY || NDevOpen(dev) || access < 0 ||
        (access & O_ACCMODE) != in->source_access || fstat(in->source_fd, &observed) ||
        !valid_identity(&observed, &in->identity)) {
        errno = EBADF;
        return -1;
    }
    in->fd = dup(in->source_fd);
    if (in->fd < 0)
        return -1;
    if (fstat(in->fd, &observed) || !valid_identity(&observed, &in->identity)) {
        close(in->fd);
        in->fd = -1;
        errno = EBADF;
        return -1;
    }
    NDevSetReadOnly(dev);
    NDevSetOpen(dev);
    return 0;
}

static int input_close(struct ntfs_device *dev)
{
    struct input *in = dev->d_private;
    int result = close(in->fd);
    in->fd = -1;
    NDevClearOpen(dev);
    return result;
}

static s64 input_seek(struct ntfs_device *dev, s64 offset, int whence)
{
    struct input *in = dev->d_private;
    s64 base;
    switch (whence) {
        case SEEK_SET: base = 0; break;
        case SEEK_CUR: base = in->position; break;
        case SEEK_END: base = in->size; break;
        default: errno = EINVAL; return -1;
    }
    if (offset < -base || offset > in->size - base) {
        errno = EINVAL;
        return -1;
    }
    in->position = base + offset;
    return in->position;
}

static s64 input_pread(struct ntfs_device *dev, void *buffer, s64 count, s64 offset)
{
    struct input *in = dev->d_private;
    if (count < 0 || count > SSIZE_MAX || offset < 0 ||
        offset > in->size || count > in->size - offset) {
        errno = EIO;
        return -1;
    }
    return pread(in->fd, buffer, (size_t)count, (off_t)offset);
}

static s64 input_read(struct ntfs_device *dev, void *buffer, s64 count)
{
    struct input *in = dev->d_private;
    s64 result = input_pread(dev, buffer, count, in->position);
    if (result > 0)
        in->position += result;
    return result;
}

static s64 refuse_write(struct ntfs_device *dev, const void *buffer, s64 count)
{
    (void)buffer;
    (void)count;
    struct input *in = dev->d_private;
    in->write_attempts++;
    errno = EROFS;
    return -1;
}

static s64 refuse_pwrite(struct ntfs_device *dev, const void *buffer,
                         s64 count, s64 offset)
{
    (void)offset;
    return refuse_write(dev, buffer, count);
}

static int input_sync(struct ntfs_device *dev)
{
    /* No fsync/ioctl: an inspector has no pending writes to flush. */
    if (NDevDirty(dev)) {
        errno = EROFS;
        return -1;
    }
    return 0;
}

static int input_stat(struct ntfs_device *dev, struct stat *value)
{
    struct input *in = dev->d_private;
    return fstat(in->fd, value);
}

static int input_ioctl(struct ntfs_device *dev, unsigned long request, void *value)
{
    struct input *in = dev->d_private;
    if (S_ISBLK(in->identity.st_mode) &&
        (request == DKIOCGETBLOCKSIZE || request == DKIOCGETBLOCKCOUNT ||
         request == DKIOCGETPHYSICALBLOCKSIZE))
        return ioctl(in->fd, request, value);
    errno = ENOTTY;
    return -1;
}

static struct ntfs_device_operations operations = {
    .open = input_open, .close = input_close, .seek = input_seek,
    .read = input_read, .write = refuse_write, .pread = input_pread,
    .pwrite = refuse_pwrite, .sync = input_sync, .stat = input_stat,
    .ioctl = input_ioctl
};

static const char *inspect_hibernation(ntfs_volume *volume)
{
    unsigned char header[4096];
    const char *result = "error";
    errno = 0;
    ntfs_inode *inode = ntfs_pathname_to_inode(volume, NULL, "/hiberfil.sys");
    if (!inode)
        return errno == ENOENT ? "absent" : "error";
    ntfs_attr *attribute = ntfs_attr_open(inode, AT_DATA, AT_UNNAMED, 0);
    if (attribute) {
        s64 count = ntfs_attr_pread(attribute, 0, sizeof(header), header);
        if (count >= 0 && count < (s64)sizeof(header)) {
            result = "short";
        } else if (count == (s64)sizeof(header)) {
            if (!memcmp(header, "hibr", 4) || !memcmp(header, "HIBR", 4)) {
                result = "signature";
            } else {
                size_t i = 0;
                while (i < sizeof(header) && header[i] == 0)
                    i++;
                result = i == sizeof(header) ? "zero-header" : "unknown";
            }
        }
        ntfs_attr_close(attribute);
    }
    if (ntfs_inode_close(inode))
        result = "error";
    return result;
}

static const char *inspect_logfile(ntfs_volume *volume)
{
    const char *result = "unknown";
    RESTART_PAGE_HEADER *restart = NULL;
    ntfs_inode *inode = ntfs_inode_open(volume, FILE_LogFile);
    if (!inode)
        return result;
    ntfs_attr *attribute = ntfs_attr_open(inode, AT_DATA, AT_UNNAMED, 0);
    if (attribute) {
        if (ntfs_check_logfile(attribute, &restart)) {
            if (restart && le16_to_cpu(restart->major_ver) == 2 &&
                le16_to_cpu(restart->minor_ver) == 0) {
                result = "cached-metadata";
            } else if (ntfs_is_logfile_clean(attribute, restart)) {
                result = NVolLogFileEmpty(volume) ? "empty" : "clean";
            } else {
                result = "dirty";
            }
        }
        free(restart);
        ntfs_attr_close(attribute);
    }
    if (ntfs_inode_close(inode))
        result = "unknown";
    return result;
}


#define TG_MAX_RECORDS 131072U
#define TG_MAX_CLUSTERS (128ULL * 1024 * 1024)
#define TG_MAX_ATTRIBUTE_LIST 65536U
#define TG_MAX_LIST_ENTRIES 256U
#define TG_MAX_EXTENSIONS 32U
/* Windows per-volume fsutil 8dot3name 1/0 experiments bind this policy bit.
 * It is not dirty state. The isolated engine preserves it in every flag write. */
#define TG_SHORT_NAMES_DISABLED 0x0080U
struct tg_record_info {
    uint64_t base_reference, attributes[2], covered[2];
    uint16_t sequence, flags, list_offset;
};
struct tg_scan {
    ntfs_volume *volume;
    unsigned char *allocation, *claimed, *mft_bits;
    struct tg_record_info *record_info;
    uint64_t slots, clusters, records, attributes, directory_entries;
    struct timespec started;
    const char *reason;
};
static uint16_t tg_u16(const unsigned char *p) { return p[0] | ((uint16_t)p[1] << 8); }
static uint32_t tg_u32(const unsigned char *p) { return tg_u16(p) | ((uint32_t)tg_u16(p+2) << 16); }
static uint64_t tg_u64(const unsigned char *p) { return tg_u32(p) | ((uint64_t)tg_u32(p+4) << 32); }
static int tg_bit(const unsigned char *p, uint64_t bit) { return !!(p[bit/8] & (1U << (bit%8))); }
static int tg_fail(struct tg_scan *s, const char *reason) { s->reason=reason; return -1; }
static int tg_budget(struct tg_scan *s) {
    struct timespec now;
    return !clock_gettime(CLOCK_MONOTONIC,&now) && now.tv_sec-s->started.tv_sec<=10
        ? 0 : tg_fail(s, "inspection-budget");
}
/* Parse bounded mapping pairs without trusting libntfs allocation accounting.
 * Every physical run must be unique and allocated in $Bitmap. Only the standard
 * all-hole $BadClus:$Bad stream may be sparse in this initial subset. */
static int tg_runs(struct tg_scan *s, const unsigned char *a, size_t length, uint64_t record)
{
    uint64_t lowest=tg_u64(a+16), highest=tg_u64(a+24), logical=0, physical=0;
    uint64_t allocated=tg_u64(a+40), data=tg_u64(a+48), initialized=tg_u64(a+56);
    size_t cursor=tg_u16(a+32);
    int bad = record == FILE_BadClus && tg_u32(a)==0x80 && a[9]==4 &&
        tg_u16(a+10) <= length-8 && !memcmp(a+tg_u16(a+10), "$\0B\0a\0d\0", 8);
    if (lowest || cursor < 64 || cursor >= length || initialized>data ||
        (tg_u16(a+12) && !(bad && tg_u16(a+12)==0x8000)) || tg_u16(a+34))
        return tg_fail(s,"unsupported-run-shape");
    int64_t lcn=0;
    while (cursor < length && a[cursor]) {
        unsigned n=a[cursor]&15, d=a[cursor]>>4;
        if (!n || n>8 || d>8 || 1U+n+d >= length-cursor)
            return tg_fail(s,"mapping-pair-bounds");
        uint64_t count=0, delta=0;
        for (unsigned i=0;i<n;i++) count|=(uint64_t)a[cursor+1+i]<<(i*8);
        if (!count || count>s->clusters || logical>s->clusters-count)
            return tg_fail(s,"mapping-pair-length");
        if (!d) {
            if (!bad) return tg_fail(s,"unsupported-sparse-stream");
        } else {
            for (unsigned i=0;i<d;i++) delta|=(uint64_t)a[cursor+1+n+i]<<(i*8);
            if (d<8 && (a[cursor+n+d]&0x80)) delta |= UINT64_MAX << (d*8);
            int64_t step=(int64_t)delta;
            if ((step>0 && lcn>INT64_MAX-step) || (step<0 && lcn<INT64_MIN-step))
                return tg_fail(s,"mapping-pair-overflow");
            lcn+=step;
            if (lcn<0 || (uint64_t)lcn>s->clusters-count || bad)
                return tg_fail(s,"mapping-pair-device-bounds");
            for (uint64_t k=(uint64_t)lcn; k<(uint64_t)lcn+count; k++) {
                if (!tg_bit(s->allocation,k) || tg_bit(s->claimed,k))
                    return tg_fail(s,"cluster-unallocated-or-crosslinked");
                s->claimed[k/8] |= 1U << (k%8);
            }
            physical+=count;
        }
        logical+=count; cursor+=1U+n+d;
        if (tg_budget(s)) return -1;
    }
    if (cursor>=length || a[cursor] ||
        (logical ? highest!=logical-1 : highest!=UINT64_MAX && highest!=0) ||
        (!bad && physical*4096!=allocated) || data>logical*4096 || (!bad && allocated<data) ||
        (bad && (physical || logical!=s->clusters || data!=logical*4096 ||
                 allocated!=data || initialized)))
        return tg_fail(s,"stream-size-inconsistent");
    return 0;
}
static int tg_record(struct tg_scan *s, unsigned char *r, uint64_t index)
{
    size_t used=tg_u32(r+24), cursor=tg_u16(r+20), usa_end=tg_u16(r+4)+(size_t)tg_u16(r+6)*2;
    if (memcmp(r,"FILE",4) || !(tg_u16(r+22)&1) || (tg_u16(r+22)&~(index<=26 ? 15U : 3U)) ||
        tg_u32(r+28)!=1024 || used>1024 || cursor<48 || cursor<usa_end ||
        cursor%8 || used<cursor+4 || !tg_u16(r+16))
        return tg_fail(s,"mft-record-structure-or-extension");
    struct tg_record_info *info=&s->record_info[index];
    info->base_reference=tg_u64(r+32); info->sequence=tg_u16(r+16); info->flags=tg_u16(r+22);
    if(info->base_reference && (index<16 || MREF(info->base_reference)==index))
        return tg_fail(s,"extension-owner");
    uint16_t instances[40]; unsigned instance_count=0;
    uint32_t previous=0;
    while(cursor<=used-4) {
        unsigned char *a=r+cursor; uint32_t type=tg_u32(a);
        if(type==0xffffffffU) return 0;
        if(used-cursor<24 || !type || type<previous) return tg_fail(s,"attribute-order");
        size_t length=tg_u32(a+4), minimum=a[8]?64:24, name=tg_u16(a+10);
        if(a[8]>1 || length<minimum || length%8 || length>used-cursor ||
            (a[9] && (name<minimum || name>length || 2U*a[9]>length-name)))
            return tg_fail(s,"attribute-bounds");
        if(instance_count>=40) return tg_fail(s,"attribute-count");
        for(unsigned j=0;j<instance_count;j++)
            if(instances[j]==tg_u16(a+14)) return tg_fail(s,"attribute-instance-duplicate");
        instances[instance_count++]=tg_u16(a+14);
        if (tg_u16(a+12) && !(index==FILE_BadClus && type==0x80 && tg_u16(a+12)==0x8000))
            return tg_fail(s,"encrypted-compressed-or-sparse-attribute");
        const unsigned char *value=NULL; size_t size=0;
        if(!a[8]) {
            size=tg_u32(a+16); size_t offset=tg_u16(a+20);
            if(offset<minimum || offset>length || size>length-offset ||
                (a[9] && offset<name+2U*a[9])) return tg_fail(s,"resident-bounds");
            value=a+offset;
        } else {
            if(a[9] && tg_u16(a+32)<name+2U*a[9]) return tg_fail(s,"run-name-overlap");
            if(tg_runs(s,a,length,index)) return -1;
        }
        switch(type) {
        case 0x10:
            if(!value || size<48 || tg_u32(value+32)&(0x4000U|0x800U|0x400U|0x200U))
                return tg_fail(s,"standard-information-unsupported");
            break;
        case 0x20:
            if(info->base_reference || (index<16 && index!=FILE_root) ||
                info->list_offset || a[9] ||
                (a[8] && tg_u64(a+48)!=tg_u64(a+56)) ||
                !(a[8]?tg_u64(a+48):size) ||
                (a[8]?tg_u64(a+48):size)>TG_MAX_ATTRIBUTE_LIST)
                return tg_fail(s,"attribute-list-bounds");
            info->list_offset=(uint16_t)cursor;
            break;
        case 0x30:
            if(!value || size<66 || !value[64] || value[65]>3 || 66U+2U*value[64]>size)
                return tg_fail(s,"filename-bounds");
            break;
        case 0x40: case 0x50: case 0x60: case 0x70: case 0x80:
        case 0x90: case 0xa0: case 0xb0: break;
        default: return tg_fail(s,"unsupported-attribute-type");
        }
        if(type!=0x20) info->attributes[cursor/512] |= 1ULL << ((cursor/8)%64);
        s->attributes++; previous=type; cursor+=length;
    }
    return tg_fail(s,"missing-attribute-end");
}
/* Validate list topology before opening any directory inode through libntfs.
 * Every listed attribute must match exactly one previously validated raw
 * attribute, including record sequence and extension ownership. Split streams
 * remain excluded: each supported nonresident attribute starts at VCN zero. */
static int tg_attribute_list(struct tg_scan *s, uint64_t base)
{
    struct tg_record_info *owner=&s->record_info[base];
    unsigned char record[1024], target[1024];
    if(ntfs_mft_record_read(s->volume,base,(MFT_RECORD*)record))
        return tg_fail(s,"attribute-list-record-read");
    unsigned char *attribute=record+owner->list_offset;
    uint64_t size=attribute[8]?tg_u64(attribute+48):tg_u32(attribute+16);
    unsigned char *list=malloc((size_t)size);
    if(!list) return tg_fail(s,"allocation");
    int status=-1;
    if(ntfs_get_attribute_value(s->volume,(ATTR_RECORD*)attribute,list)!=(s64)size) {
        tg_fail(s,"attribute-list-read"); goto done;
    }
    size_t cursor=0; unsigned count=0, extension_count=0;
    uint64_t extensions[TG_MAX_EXTENSIONS];
    unsigned char *previous=NULL;
    while(cursor<size) {
        if(tg_budget(s)) goto done;
        if(size-cursor<26 || ++count>TG_MAX_LIST_ENTRIES) {
            tg_fail(s,"attribute-list-entry-bounds"); goto done;
        }
        unsigned char *entry=list+cursor;
        uint32_t type=tg_u32(entry); size_t length=tg_u16(entry+4), name=entry[7];
        if(!type || type==0x20 || type==0xffffffffU || length<32 || length%8 ||
            length>size-cursor || name<26 || name%2 || name>length || 2U*entry[6]>length-name ||
            tg_u64(entry+8)) {
            tg_fail(s,"attribute-list-entry-bounds"); goto done;
        }
        for(size_t padding=26;padding<length;padding++)
            if((padding<name || padding>=name+2U*entry[6]) && entry[padding]) {
                tg_fail(s,"attribute-list-entry-padding"); goto done;
            }
        if(previous) {
            int order=type==tg_u32(previous)?ntfs_names_full_collate(
                (const ntfschar*)(previous+previous[7]),previous[6],
                (const ntfschar*)(entry+name),entry[6],CASE_SENSITIVE,
                s->volume->upcase,s->volume->upcase_len):0;
            if(type<tg_u32(previous) || (type==tg_u32(previous) &&
                (order>0 || (!order && (type!=0x30 || tg_u16(entry+24)<=tg_u16(previous+24)))))) {
                tg_fail(s,"attribute-list-order-or-duplicate"); goto done;
            }
        }
        uint64_t reference=tg_u64(entry+16), number=MREF(reference);
        if(number>=s->slots || !tg_bit(s->mft_bits,number) ||
            (reference>>48)!=s->record_info[number].sequence) {
            tg_fail(s,"attribute-list-stale-reference"); goto done;
        }
        struct tg_record_info *info=&s->record_info[number];
        if((number==base && info->base_reference) || (number!=base &&
            (info->base_reference!=(base|((uint64_t)owner->sequence<<48)) || info->list_offset))) {
            tg_fail(s,"extension-owner"); goto done;
        }
        if(number!=base) {
            unsigned j=0;
            while(j<extension_count && extensions[j]!=number) j++;
            if(j==extension_count) {
                if(extension_count==TG_MAX_EXTENSIONS) {
                    tg_fail(s,"extension-count"); goto done;
                }
                extensions[extension_count++]=number;
            }
        }
        if(ntfs_mft_record_read(s->volume,number,(MFT_RECORD*)target)) {
            tg_fail(s,"attribute-list-record-read"); goto done;
        }
        size_t offset=tg_u16(target+20), found=0;
        while(offset<=tg_u32(target+24)-4 && tg_u32(target+offset)!=0xffffffffU) {
            unsigned char *a=target+offset;
            if(tg_u16(a+14)==tg_u16(entry+24)) {
                if(tg_u32(a)!=type || a[9]!=entry[6] ||
                    (a[9] && memcmp(a+tg_u16(a+10),entry+name,2U*a[9])) ||
                    (a[8] && tg_u64(a+16))) {
                    tg_fail(s,"attribute-list-target-mismatch"); goto done;
                }
                found=offset; break;
            }
            offset+=tg_u32(a+4);
        }
        if(!found || (info->covered[found/512] & (1ULL<<((found/8)%64)))) {
            tg_fail(s,"attribute-list-coverage"); goto done;
        }
        info->covered[found/512] |= 1ULL<<((found/8)%64);
        previous=entry; cursor+=length;
    }
    status=0;
done:
    free(list); return status;
}
static int tg_directory_entry(void *opaque, const ntfschar *name, const int length,
    const int name_type, const s64 position, const MFT_REF reference, const unsigned type)
{
    (void)position; (void)type;
    struct tg_scan *s=opaque;
    if (length<1 || length>255 || name_type<0 || name_type>3 ||
        ++s->directory_entries>TG_MAX_RECORDS*8ULL || tg_budget(s))
        return tg_fail(s,"directory-entry-bounds");
    if ((length==1 && name[0]==cpu_to_le16('.')) ||
        (length==2 && name[0]==cpu_to_le16('.') && name[1]==cpu_to_le16('.'))) return 0;
    uint64_t number=MREF(reference);
    if(number>=s->slots || !tg_bit(s->mft_bits,number) || s->record_info[number].base_reference)
        return tg_fail(s,"directory-dangling-reference");
    ntfs_inode *inode=ntfs_inode_open(s->volume,reference);
    if(!inode) return tg_fail(s,"directory-reference-sequence");
    if(ntfs_inode_close(inode)) return tg_fail(s,"directory-reference-close");
    return 0;
}
static int tg_inventory(struct tg_scan *s)
{
    ntfs_volume *v=s->volume;
    if (!v->mft_na || !v->mftbmp_na || !v->lcnbmp_na || v->mft_na->data_size<=0 ||
        v->mft_na->data_size != v->mft_na->initialized_size || v->mft_na->data_size%1024 ||
        v->nr_clusters<=0 || (uint64_t)v->nr_clusters>TG_MAX_CLUSTERS)
        return tg_fail(s,"inventory-bounds");
    s->slots=v->mft_na->data_size/1024; s->clusters=v->nr_clusters;
    s64 msize=v->mftbmp_na->data_size, size=(s->clusters+7)/8;
    if(s->slots>TG_MAX_RECORDS || msize<=0 || msize>TG_MAX_RECORDS/8 ||
        (uint64_t)msize<(s->slots+7)/8 || v->lcnbmp_na->data_size<size ||
        v->lcnbmp_na->data_size>size+7) return tg_fail(s,"bitmap-bounds");
    s->allocation=malloc(size); s->claimed=calloc(1,size); s->mft_bits=malloc(msize);
    s->record_info=calloc(s->slots,sizeof(*s->record_info));
    if(!s->allocation || !s->claimed || !s->mft_bits || !s->record_info) return tg_fail(s,"allocation");
    if(ntfs_attr_pread(v->lcnbmp_na,0,size,s->allocation)!=size ||
        ntfs_attr_pread(v->mftbmp_na,0,msize,s->mft_bits)!=msize) return tg_fail(s,"bitmap-read");
    for(uint64_t i=s->slots;i<(uint64_t)msize*8;i++)
        if(tg_bit(s->mft_bits,i)) return tg_fail(s,"mft-bitmap-outside-records");
    unsigned char record[1024];
    for(uint64_t i=0;i<s->slots;i++) {
        if(tg_budget(s)) return -1;
        if(!tg_bit(s->mft_bits,i)) {
            if(ntfs_attr_pread(v->mft_na,i*1024,1024,record)!=1024)
                return tg_fail(s,"unallocated-record-read");
            if(!memcmp(record,"FILE",4) && (tg_u16(record+22)&1))
                return tg_fail(s,"inuse-record-bitmap-mismatch");
            continue;
        }
        if(ntfs_mft_record_read(v,i,(MFT_RECORD*)record)) return tg_fail(s,"mft-record-read");
        if(tg_record(s,record,i)) return -1;
        s->records++;
    }
    for(uint64_t i=0;i<s->slots;i++) {
        if(tg_budget(s)) return -1;
        if(s->record_info[i].list_offset && tg_attribute_list(s,i)) return -1;
    }
    for(uint64_t i=0;i<s->slots;i++) {
        if(tg_budget(s)) return -1;
        if(!tg_bit(s->mft_bits,i)) continue;
        struct tg_record_info *info=&s->record_info[i];
        if(info->base_reference || info->list_offset) {
            if((!info->attributes[0] && !info->attributes[1]) ||
                info->attributes[0]!=info->covered[0] || info->attributes[1]!=info->covered[1])
                return tg_fail(s,"attribute-list-coverage");
        }
    }
    for(uint64_t i=0;i<s->slots;i++) {
        if(tg_budget(s)) return -1;
        if(!tg_bit(s->mft_bits,i)) continue;
        struct tg_record_info *info=&s->record_info[i];
        if(!info->base_reference && (info->flags&2)) {
            ntfs_inode *dir=ntfs_inode_open(v,i); s64 position=0;
            if(!dir) return tg_fail(s,"directory-open");
            int status=ntfs_readdir(dir,&position,s,tg_directory_entry);
            int closed=ntfs_inode_close(dir);
            if(status || closed) return tg_fail(s,"directory-index");
        }
    }
    /* The backup sector is outside nr_clusters for this exact-extent subset. */
    for(uint64_t i=0;i<s->clusters;i++)
        if(tg_bit(s->allocation,i) != tg_bit(s->claimed,i))
            return tg_fail(s,"unaccounted-cluster-allocation");
    return 0;
}

/* All writable worker invocations use this admission, before ntfs_mount opens
 * fd3 writable. fd4, when present, must be an independent O_RDONLY capability to the same media.
 * When absent the same retained exclusive fd3 is used through read-only callbacks;
 * it is never reopened and every attempted preflight write fails with EROFS.
 * The helper owns attachment/exclusion and preserves both across credential drop.
 */
static int terndrive_existing_admission(const char **reason, unsigned *writes)
{
    struct input in={.fd=-1,.source_fd=4,.source_access=O_RDONLY};
    struct stat writable; ntfs_volume *v=NULL; struct ntfs_device *dev=NULL;
    struct tg_scan scan={.reason="descriptor-contract"};
    int accepted=0;
    int ro_flags=fcntl(4,F_GETFL);
    if(ro_flags<0 && errno==EBADF) { in.source_fd=3; in.source_access=O_RDWR; }
    if(clock_gettime(CLOCK_MONOTONIC,&scan.started) || !getuid() || getuid()!=geteuid() || getgid()!=getegid() ||
        (fcntl(3,F_GETFL)&O_ACCMODE)!=O_RDWR ||
        (fcntl(in.source_fd,F_GETFL)&O_ACCMODE)!=in.source_access ||
        fstat(3,&writable) || fstat(in.source_fd,&in.identity) || !valid_identity(&in.identity,&writable)) goto done;
    if(S_ISREG(in.identity.st_mode)) in.size=in.identity.st_size;
    else {
        uint32_t block=0; uint64_t count=0;
        if(ioctl(in.source_fd,DKIOCGETBLOCKSIZE,&block) || ioctl(in.source_fd,DKIOCGETBLOCKCOUNT,&count) ||
            block!=512 || !count || count>INT64_MAX/block) goto done;
        in.size=(s64)count*block;
    }
    unsigned char boot[512], backup[512];
    scan.reason="boot-signature-or-read";
    if(in.size<1024*1024 || (uint64_t)in.size>TG_MAX_CLUSTERS*4096 ||
        in.size%512 || pread(in.source_fd,boot,512,0)!=512 ||
        memcmp(boot+3,"NTFS    ",8)) goto done;
    scan.reason="boot-geometry-or-backup";
    /* Bound geometry before libntfs parses allocation-bearing metadata. The
     * initial subset requires an exact volume extent and matching backup boot. */
    if(tg_u16(boot+11)!=512 || boot[13]!=8 || boot[64]!=0xf6 ||
        (boot[68]!=1 && boot[68]!=0xf4) || tg_u16(boot+510)!=0xaa55 ||
        tg_u64(boot+40)!=(uint64_t)in.size/512-1 ||
        tg_u64(boot+48)>=(uint64_t)in.size/4096 ||
        tg_u64(boot+56)>=(uint64_t)in.size/4096 ||
        pread(in.source_fd,backup,512,in.size-512)!=512 || memcmp(boot,backup,512)) goto done;
    dev=ntfs_device_alloc("terndrive-readonly-admission-fd4",0,&operations,&in);
    scan.reason="readonly-metadata-open";
    if(!dev) goto done;
    v=ntfs_device_mount(dev,NTFS_MNT_RDONLY|NTFS_MNT_FORENSIC);
    if(!v) { ntfs_device_free(dev); goto done; }
    scan.volume=v;
    scan.reason="unsupported-version-geometry";
    if(!NVolReadOnly(v) || !NDevReadOnly(v->dev) || v->major_ver!=3 || v->minor_ver!=1 ||
        v->sector_size!=512 || v->cluster_size!=4096 || v->mft_record_size!=1024 ||
        (uint64_t)v->nr_clusters*4096>(uint64_t)in.size) goto done;
    scan.reason="volume-dirty-or-unsupported-flags";
    if(le16_to_cpu(v->flags)&~TG_SHORT_NAMES_DISABLED) goto done;
    NVolClearCaseSensitive(v);
    const char *hiber=inspect_hibernation(v);
    scan.reason="hibernation-unsafe-or-unknown";
    if(ntfs_volume_check_hiberfile(v,0) || (strcmp(hiber,"absent") && strcmp(hiber,"zero-header"))) goto done;
    const char *log=inspect_logfile(v);
    scan.reason="logfile-unsafe-or-unknown";
    if(strcmp(log,"empty") && strcmp(log,"clean")) goto done;
    if(tg_inventory(&scan)) goto done;
    scan.reason="clean-supported-subset";
    accepted=1;
done:
    if(v && ntfs_umount(v,FALSE)) { accepted=0; scan.reason="readonly-metadata-close"; }
    if(in.fd>=0) close(in.fd);
    struct stat final3,final4;
    if(accepted && (fstat(3,&final3) || fstat(in.source_fd,&final4) ||
        !valid_identity(&writable,&final3) || !valid_identity(&in.identity,&final4))) {
        accepted=0; scan.reason="descriptor-changed";
    }
    if(in.write_attempts) { accepted=0; scan.reason="blocked-preflight-write"; }
    free(scan.allocation); free(scan.claimed); free(scan.mft_bits); free(scan.record_info);
    *reason=scan.reason; *writes=in.write_attempts;
    return accepted;
}
#endif
