/* Qualification-only NTFS health inspection. No path operands, mounts, or writes.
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

static const char *inspect_root_txf_data(ntfs_volume *volume)
{
    const char *result = "unknown";
    ntfs_inode *root = ntfs_inode_open(volume, FILE_root);
    if (!root)
        return result;
    errno = 0;
    ntfs_attr *attribute = ntfs_attr_open(root, AT_LOGGED_UTILITY_STREAM, TXF_DATA, 9);
    if (attribute) {
        result = NAttrNonResident(attribute) ? "nonresident" : "resident";
        ntfs_attr_close(attribute);
    } else if (errno == ENOENT) {
        result = "absent";
    }
    if (ntfs_inode_close(root))
        result = "unknown";
    return result;
}

int main(int argc, char **argv)
{
    (void)argv;
    struct input in = {.fd = -1};
    const char *status = "invalid-descriptor", *reason = "descriptor-or-credentials";
    const char *access = "rejected", *hibernation = "not-checked";
    const char *logfile = "not-checked", *encryption = "not-checked";
    const char *txf_data = "not-checked";
    int flags = -1, major = -1, minor = -1, upstream_hibernation = -2;
    int exit_code = 2;
    struct ntfs_device *device = NULL;
    ntfs_volume *volume = NULL;
    unsigned char boot[512];
    ntfs_log_set_handler(ntfs_log_handler_stderr);

    if (argc != 1 || getuid() == 0 || geteuid() != getuid() || getegid() != getgid())
        goto done;
    int descriptor_flags = fcntl(3, F_GETFL);
    if (descriptor_flags < 0 || (descriptor_flags & O_ACCMODE) != O_RDONLY ||
        fstat(3, &in.identity) || !valid_identity(&in.identity, &in.identity))
        goto done;
    access = "read-only";
    status = "unknown";
    reason = "boot-read-or-format";
    exit_code = 0;
    if (pread(3, boot, sizeof(boot), 0) != sizeof(boot))
        goto done;
    if (!memcmp(boot + 3, "-FVE-FS-", 8)) {
        encryption = "bitlocker-signature";
        status = "refused-encrypted";
        reason = "bitlocker-signature";
        goto done;
    }
    /* Not detecting a marker is not proof of absence of encryption/EFS. */
    encryption = "not-detected";
    if (memcmp(boot + 3, "NTFS    ", 8))
        goto done;
    device = ntfs_device_alloc("inherited-readonly-fd3", 0, &operations, &in);
    if (!device) {
        reason = "allocation";
        goto done;
    }
    volume = ntfs_device_mount(device, NTFS_MNT_RDONLY | NTFS_MNT_FORENSIC);
    if (!volume) {
        reason = "metadata-open";
        ntfs_device_free(device);
        goto done;
    }
    if (!NVolReadOnly(volume) || !NDevReadOnly(volume->dev)) {
        reason = "readonly-invariant";
        goto release;
    }
    flags = le16_to_cpu(volume->flags);
    major = volume->major_ver;
    minor = volume->minor_ver;
    if (major != 3 || minor != 1 || ntfs_version_is_supported(volume)) {
        status = "refused-unsupported";
        reason = "ntfs-version";
        goto release;
    }
    if (flags & 1) {
        status = "refused-dirty";
        reason = "volume-dirty-bit";
        goto release;
    }
    if (flags != 0) {
        status = "refused-unsupported";
        reason = "volume-flags";
        goto release;
    }
    /* norecover does not suppress upstream fix_txf_data() during writable
     * opening. Inspect its exact root attribute without invoking that path. */
    txf_data = inspect_root_txf_data(volume);
    if (!strcmp(txf_data, "nonresident")) {
        status = "refused-unsupported";
        reason = "root-txf-data-nonresident";
        goto release;
    }
    if (strcmp(txf_data, "absent") && strcmp(txf_data, "resident")) {
        reason = "root-txf-data-unknown";
        goto release;
    }
    NVolClearCaseSensitive(volume);
    errno = 0;
    upstream_hibernation = ntfs_volume_check_hiberfile(volume, 0);
    hibernation = inspect_hibernation(volume);
    if (!strcmp(hibernation, "signature") || !strcmp(hibernation, "short")) {
        status = "refused-hibernated";
        reason = "hibernation-header";
        goto release;
    }
    if (upstream_hibernation || (strcmp(hibernation, "absent") &&
                                strcmp(hibernation, "zero-header"))) {
        reason = "hibernation-unknown";
        goto release;
    }
    logfile = inspect_logfile(volume);
    if (strcmp(logfile, "empty") && strcmp(logfile, "clean")) {
        status = "refused-logfile";
        reason = "logfile-not-clean";
        goto release;
    }
    status = "clean-synthetic-subset";
    reason = "inspected-subset-only";
release:
    if (ntfs_umount(volume, FALSE)) {
        status = "unknown";
        reason = "metadata-close";
    }
done:
    if (in.fd >= 0)
        close(in.fd);
    if (in.write_attempts) {
        status = "unknown";
        reason = "blocked-write-attempt";
    }
    char flags_json[16] = "null", major_json[16] = "null", minor_json[16] = "null";
    if (flags >= 0) snprintf(flags_json, sizeof(flags_json), "%d", flags);
    if (major >= 0) snprintf(major_json, sizeof(major_json), "%d", major);
    if (minor >= 0) snprintf(minor_json, sizeof(minor_json), "%d", minor);
    printf("{\"schemaVersion\":2,\"engineVersion\":\"%s\","
           "\"probeKind\":\"readonly-owned-file-v2\",\"descriptorAccess\":\"%s\","
           "\"status\":\"%s\",\"reason\":\"%s\",\"volumeFlags\":%s,"
           "\"ntfsMajor\":%s,\"ntfsMinor\":%s,\"hibernation\":\"%s\","
           "\"upstreamHibernationResult\":%d,\"logfile\":\"%s\","
           "\"encryption\":\"%s\",\"txfData\":\"%s\",\"writeAttempts\":%u,"
           "\"productionWriteEligible\":false}\n",
           VERSION, access, status, reason, flags_json, major_json, minor_json,
           hibernation, upstream_hibernation, logfile, encryption, txf_data, in.write_attempts);
    return exit_code;
}
