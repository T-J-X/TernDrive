/* SPDX-License-Identifier: MIT */
#ifndef TERNDRIVE_BTRFS_VOLUME_ICON_H
#define TERNDRIVE_BTRFS_VOLUME_ICON_H
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdint.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#define TD_BASE_OPTIONS "ro,nosuid,nodev,noexec,fsname=/dev/fd/3,volname=TernDrive Btrfs"
#define TD_ICON_OPTIONS_CAPACITY (PATH_MAX * 2 + 192)
/* Fixed sibling resource; neither argv nor the environment supplies an icon. */
static int td_icon_options(char options[TD_ICON_OPTIONS_CAPACITY]) {
    char executable[PATH_MAX], resolved[PATH_MAX], resource[PATH_MAX], canonical[PATH_MAX];
    uint32_t size = sizeof(executable);
    if (_NSGetExecutablePath(executable, &size) || !realpath(executable, resolved)) return -1;
    char *slash = strrchr(resolved, '/');
    if (!slash || strcmp(slash + 1, "terndrive-btrfs-ro")) return -1;
    *slash = 0;
    slash = strrchr(resolved, '/');
    if (!slash || strcmp(slash + 1, "bin")) return -1;
    *slash = 0;
    int count = snprintf(resource, sizeof(resource), "%s/resources/BTRFS.icns", resolved);
    if (count < 0 || (size_t)count >= sizeof(resource) || !realpath(resource, canonical) ||
        strcmp(resource, canonical)) return -1;
    int fd = open(resource, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    unsigned char header[8];
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 8 || st.st_size > 2 * 1024 * 1024 ||
        pread(fd, header, sizeof(header), 0) != sizeof(header) || memcmp(header, "icns", 4)) {
        close(fd); return -1;
    }
    uint32_t bytes = (uint32_t)header[4] << 24 | (uint32_t)header[5] << 16 |
                     (uint32_t)header[6] << 8 | header[7];
    if (bytes != (uint64_t)st.st_size) { close(fd); return -1; }
    count = snprintf(options, TD_ICON_OPTIONS_CAPACITY, TD_BASE_OPTIONS ",modules=volicon,iconpath=");
    if (count < 0 || count >= TD_ICON_OPTIONS_CAPACITY) { close(fd); return -1; }
    size_t cursor = count;
    for (const char *p = resource; *p; p++) {
        if (cursor + 3 >= TD_ICON_OPTIONS_CAPACITY) { close(fd); return -1; }
        if (*p == ',' || *p == '\\') options[cursor++] = '\\';
        options[cursor++] = *p;
    }
    options[cursor] = 0;
    return fd; /* retain through fuse_main; libfuse's built-in shim opens this same path */
}
#endif
