#ifndef TERNDRIVE_NTFS_MOUNT_LABEL_H
#define TERNDRIVE_NTFS_MOUNT_LABEL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define TERNDRIVE_NTFS_VOLUME_ICON_PATH "/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns"

/* Keep synchronized with NTFSMountLabel. Strict UTF-8, at most 32 UTF-16 units,
 * no NTFS-reserved characters, FUSE option separators, or C0/C1 controls.
 * Never escape, normalize, trim, or silently truncate the reviewed label. */
static bool ntfs_mount_label_valid(const char *label) {
    if (!label) return false;
    size_t length = strnlen(label, 129);
    if (!length || length > 128) return false;
    const unsigned char *bytes = (const unsigned char *)label;
    size_t units = 0;
    for (size_t index = 0; index < length;) {
        uint32_t scalar = bytes[index++];
        unsigned remaining = 0;
        uint32_t minimum = 0;
        if (scalar <= 0x7f) { /* ASCII */ }
        else if (scalar >= 0xc2 && scalar <= 0xdf) {
            scalar &= 0x1f; remaining = 1; minimum = 0x80;
        } else if (scalar >= 0xe0 && scalar <= 0xef) {
            scalar &= 0x0f; remaining = 2; minimum = 0x800;
        } else if (scalar >= 0xf0 && scalar <= 0xf4) {
            scalar &= 0x07; remaining = 3; minimum = 0x10000;
        } else return false;
        if ((size_t)remaining > length - index) return false;
        for (unsigned part = 0; part < remaining; part++) {
            uint32_t next = bytes[index++];
            if ((next & 0xc0) != 0x80) return false;
            scalar = (scalar << 6) | (next & 0x3f);
        }
        if (scalar < minimum || scalar > 0x10ffff ||
            (scalar >= 0xd800 && scalar <= 0xdfff)) return false;
        if (scalar < 32 || (scalar >= 127 && scalar <= 159) ||
            (scalar < 128 && strchr("\\/:*?\"<>|,", (int)scalar))) return false;
        units += scalar > 0xffff ? 2 : 1;
        if (units > 32) return false;
    }
    return true;
}

/* A validated label contributes only the final volname value. The protected
 * mountpoint is derived independently from the helper-issued random token. */
static bool ntfs_mount_options(char *buffer, size_t capacity, uint32_t owner,
                               uint32_t group, const char *label) {
    if (!owner || owner == UINT32_MAX || group == UINT32_MAX ||
        !ntfs_mount_label_valid(label)) return false;
    int length = snprintf(buffer, capacity,
        "rw,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid=%u,gid=%u,"
        "fmask=0177,dmask=0077,usermapping=/dev/null,local,native_xattr,streams_interface=openxattr,"
        "volicon=" TERNDRIVE_NTFS_VOLUME_ICON_PATH ",volname=%s",
        owner, group, label);
    return length >= 0 && (size_t)length < capacity;
}
#endif
