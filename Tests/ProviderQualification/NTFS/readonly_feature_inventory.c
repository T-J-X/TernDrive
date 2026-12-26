/* Qualification-only bounded allocated-MFT feature inventory. No mounts or writes.
 * The only input is an ordinary-user-owned regular file inherited O_RDONLY as
 * fd 3. This is deliberately not a production device/privileged interface.
 */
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
#include "attrib.h"
#include "device.h"
#include "dir.h"
#include "inode.h"
#include "logging.h"
#include "logfile.h"
#include "volume.h"
#include "mft.h"

struct input {
    int fd;
    s64 position;
    struct stat identity;
    unsigned int write_attempts;
};

static int valid_identity(const struct stat *a, const struct stat *b)
{
    return S_ISREG(a->st_mode) && a->st_uid == getuid() && a->st_nlink == 1 &&
        a->st_size >= 1024 * 1024 && a->st_size <= 1024LL * 1024 * 1024 &&
        a->st_dev == b->st_dev && a->st_ino == b->st_ino &&
        a->st_size == b->st_size;
}

static int input_open(struct ntfs_device *dev, int flags)
{
    struct input *in = dev->d_private;
    struct stat observed;
    int access = fcntl(3, F_GETFL);
    if (flags != O_RDONLY || NDevOpen(dev) || access < 0 ||
        (access & O_ACCMODE) != O_RDONLY || fstat(3, &observed) ||
        !valid_identity(&observed, &in->identity)) {
        errno = EBADF;
        return -1;
    }
    in->fd = dup(3);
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
        case SEEK_END: base = in->identity.st_size; break;
        default: errno = EINVAL; return -1;
    }
    if (offset < -base || offset > in->identity.st_size - base) {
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
        offset > in->identity.st_size || count > in->identity.st_size - offset) {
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

static int refuse_ioctl(struct ntfs_device *dev, unsigned long request, void *value)
{
    (void)dev;
    (void)request;
    (void)value;
    errno = ENOTTY;
    return -1;
}

static struct ntfs_device_operations operations = {
    .open = input_open, .close = input_close, .seek = input_seek,
    .read = input_read, .write = refuse_write, .pread = input_pread,
    .pwrite = refuse_pwrite, .sync = input_sync, .stat = input_stat,
    .ioctl = refuse_ioctl
};


/* This adapter intentionally mirrors the separately qualified health inspector.
 * It never shares write-capable opens or the worker's Darwin device adapter.
 * Physical attribute records are inventoried, not consistency-certified.
 */
#define MAX_RECORDS 131072U
#define MAX_BITMAP_BYTES (MAX_RECORDS / 8U)

struct inventory {
    uint64_t slots, allocated, scanned, attributes;
    uint64_t encrypted_files, encrypted_attributes, compressed_attributes;
    uint64_t reparse_flags, reparse_attributes, wof_tags, unknown_reparse_tags;
    uint64_t logged_utility, attribute_lists, extension_records, unknown_types;
};

static uint16_t read16(const unsigned char *p)
{
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}
static uint32_t read32(const unsigned char *p)
{
    return (uint32_t)read16(p) | ((uint32_t)read16(p + 2) << 16);
}

static int inspect_record(const unsigned char *record, size_t record_size,
                          struct inventory *result)
{
    if (record_size < 48 || memcmp(record, "FILE", 4) ||
        !(read16(record + 22) & 1) || read32(record + 28) != record_size)
        return -1;
    size_t used = read32(record + 24), cursor = read16(record + 20);
    size_t usa_end = read16(record + 4) + (size_t)read16(record + 6) * 2;
    if (cursor < 48 || cursor < usa_end || cursor % 8 ||
        used > record_size || used < cursor + 4)
        return -1;
    if (read32(record + 32) || read32(record + 36))
        result->extension_records++;
    uint32_t previous_type = 0;
    while (cursor <= used - 4) {
        const unsigned char *attribute = record + cursor;
        uint32_t type = read32(attribute);
        if (type == 0xffffffffU)
            return 0;
        if (used - cursor < 24 || !type || type < previous_type)
            return -1;
        size_t length = read32(attribute + 4);
        unsigned residency = attribute[8], name_length = attribute[9];
        size_t minimum = residency ? 64 : 24;
        size_t name_offset = read16(attribute + 10);
        if (residency > 1 || length < minimum || length % 8 || length > used - cursor ||
            (name_length && (name_offset < minimum || name_offset > length ||
                            2U * name_length > length - name_offset)))
            return -1;
        const unsigned char *value = NULL;
        size_t value_size = 0;
        if (!residency) {
            value_size = read32(attribute + 16);
            size_t value_offset = read16(attribute + 20);
            if (value_offset < minimum || value_offset > length ||
                value_size > length - value_offset ||
                (name_length && value_offset < name_offset + 2U * name_length))
                return -1;
            value = attribute + value_offset;
        } else {
            size_t run_offset = read16(attribute + 32);
            if (run_offset < minimum || run_offset >= length ||
                (name_length && run_offset < name_offset + 2U * name_length))
                return -1;
            /* Mapping pairs and allocation consistency are deliberately not
             * certified by this feature-header inventory. */
        }
        result->attributes++;
        uint16_t flags = read16(attribute + 12);
        if (flags & 0x4000) result->encrypted_attributes++;
        if (flags & 0x00ff) result->compressed_attributes++;
        switch (type) {
        case 0x10:
            if (!value || value_size < 36) return -1;
            if (read32(value + 32) & 0x4000) result->encrypted_files++;
            if (read32(value + 32) & 0x400) result->reparse_flags++;
            break;
        case 0x20: result->attribute_lists++; break;
        case 0xc0:
            result->reparse_attributes++;
            if (!value || value_size < 8 || read16(value + 4) > value_size - 8) {
                result->unknown_reparse_tags++;
            } else if (read32(value) == 0x80000017U) {
                result->wof_tags++;
            } else {
                /* No tag is treated as qualified here, even familiar ones. */
                result->unknown_reparse_tags++;
            }
            break;
        case 0x100: result->logged_utility++; break;
        case 0x30: case 0x40: case 0x50: case 0x60: case 0x70:
        case 0x80: case 0x90: case 0xa0: case 0xb0: case 0xd0: case 0xe0:
            break;
        default: result->unknown_types++; break;
        }
        previous_type = type;
        cursor += length;
    }
    return -1;
}

static int inspect_mft(ntfs_volume *volume, struct inventory *result, const char **reason)
{
    *reason = "mft-bounds";
    if (!volume->mft_na || !volume->mftbmp_na || volume->mft_record_size < 512 ||
        volume->mft_record_size > 65536 || volume->mft_record_size % 512 ||
        volume->mft_na->initialized_size <= 0 ||
        volume->mft_na->initialized_size != volume->mft_na->data_size ||
        volume->mft_na->data_size % volume->mft_record_size)
        return -1;
    uint64_t slots = (uint64_t)volume->mft_na->data_size / volume->mft_record_size;
    s64 bitmap_size = volume->mftbmp_na->data_size;
    if (slots > MAX_RECORDS || bitmap_size <= 0 || bitmap_size > MAX_BITMAP_BYTES ||
        (uint64_t)bitmap_size < (slots + 7) / 8)
        return -1;
    result->slots = slots;
    unsigned char bitmap[MAX_BITMAP_BYTES];
    *reason = "mft-bitmap-read";
    if (ntfs_attr_pread(volume->mftbmp_na, 0, bitmap_size, bitmap) != bitmap_size)
        return -1;
    for (uint64_t index = 0; index < (uint64_t)bitmap_size * 8; index++) {
        if (!(bitmap[index / 8] & (1U << (index % 8)))) continue;
        if (index >= slots) {
            *reason = "allocated-record-outside-mft";
            return -1;
        }
        result->allocated++;
    }
    unsigned char *record = malloc(volume->mft_record_size);
    if (!record) { *reason = "allocation"; return -1; }
    int status = 0;
    for (uint64_t index = 0; index < slots; index++) {
        if (!(bitmap[index / 8] & (1U << (index % 8)))) continue;
        *reason = "mft-record-read-or-bounds";
        if (ntfs_mft_record_read(volume, index, (MFT_RECORD *)record) ||
            inspect_record(record, volume->mft_record_size, result)) {
            status = -1;
            break;
        }
        result->scanned++;
    }
    free(record);
    return status;
}

int main(int argc, char **argv)
{
    (void)argv;
    struct input in = {.fd = -1};
    struct inventory result = {0};
    const char *status = "invalid-descriptor", *reason = "descriptor-or-credentials";
    int exit_code = 2, complete = 0;
    struct ntfs_device *device = NULL;
    ntfs_volume *volume = NULL;
    ntfs_log_set_handler(ntfs_log_handler_stderr);
    if (argc != 1 || getuid() == 0 || geteuid() != getuid() || getegid() != getgid())
        goto done;
    int access = fcntl(3, F_GETFL);
    if (access < 0 || (access & O_ACCMODE) != O_RDONLY ||
        fstat(3, &in.identity) || !valid_identity(&in.identity, &in.identity))
        goto done;
    exit_code = 0;
    status = "unknown";
    reason = "metadata-open";
    device = ntfs_device_alloc("inherited-readonly-fd3", 0, &operations, &in);
    if (!device) goto done;
    volume = ntfs_device_mount(device, NTFS_MNT_RDONLY | NTFS_MNT_FORENSIC);
    if (!volume) { ntfs_device_free(device); goto done; }
    if (!NVolReadOnly(volume) || !NDevReadOnly(volume->dev)) {
        reason = "readonly-invariant";
        goto release;
    }
    if (volume->major_ver != 3 || volume->minor_ver != 1) {
        reason = "ntfs-version";
        goto release;
    }
    if (inspect_mft(volume, &result, &reason)) goto release;
    complete = 1;
    status = "inspected-synthetic-subset";
    reason = "no-observed-feature-markers";
    if (result.encrypted_files || result.encrypted_attributes || result.compressed_attributes ||
        result.reparse_flags || result.reparse_attributes || result.logged_utility ||
        result.attribute_lists || result.extension_records || result.unknown_types) {
        status = "features-observed";
        reason = "unsupported-or-unqualified-features";
    }
release:
    if (ntfs_umount(volume, FALSE)) {
        status = "unknown"; reason = "metadata-close"; complete = 0;
    }
done:
    if (in.fd >= 0) close(in.fd);
    if (in.write_attempts) {
        status = "unknown"; reason = "blocked-write-attempt"; complete = 0;
    }
    printf("{\"schemaVersion\":1,\"probeKind\":\"readonly-owned-mft-inventory-v1\","
           "\"engineVersion\":\"%s\",\"status\":\"%s\",\"reason\":\"%s\","
           "\"allocatedRecordTraversalComplete\":%s,\"recordSlots\":%llu,"
           "\"allocatedRecords\":%llu,\"scannedRecords\":%llu,\"attributeRecords\":%llu,"
           "\"encryptedFileMarkers\":%llu,\"encryptedAttributeMarkers\":%llu,"
           "\"compressedAttributeMarkers\":%llu,\"reparseFileMarkers\":%llu,"
           "\"reparseAttributes\":%llu,\"wofTagMarkers\":%llu,\"unqualifiedReparseTags\":%llu,"
           "\"loggedUtilityStreams\":%llu,\"attributeLists\":%llu,\"extensionRecords\":%llu,"
           "\"unknownAttributeTypes\":%llu,\"writeAttempts\":%u,"
           "\"conservativeWritableHealth\":\"unknown\",\"productionWriteEligible\":false}\n",
           VERSION, status, reason, complete ? "true" : "false",
           (unsigned long long)result.slots, (unsigned long long)result.allocated,
           (unsigned long long)result.scanned, (unsigned long long)result.attributes,
           (unsigned long long)result.encrypted_files, (unsigned long long)result.encrypted_attributes,
           (unsigned long long)result.compressed_attributes, (unsigned long long)result.reparse_flags,
           (unsigned long long)result.reparse_attributes, (unsigned long long)result.wof_tags,
           (unsigned long long)result.unknown_reparse_tags, (unsigned long long)result.logged_utility,
           (unsigned long long)result.attribute_lists, (unsigned long long)result.extension_records,
           (unsigned long long)result.unknown_types, in.write_attempts);
    return exit_code;
}
