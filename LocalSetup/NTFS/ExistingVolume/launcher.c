/* A fixed-function, non-setuid launcher entered only by the authenticated root
 * helper after admission, journaling and exclusive target-FD acquisition.
 * It drops privilege before loading NTFS/FUSE parser code. */
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/types.h>
#include <sys/acl.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <dirent.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../Launcher/ntfs-mount-label.h"

#define WORKER "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/bin/ntfs-3g"
#define TARGET_FD 3

static void fail(const char *message) {
    fprintf(stderr, "TernDrive NTFS launcher: %s (errno=%d)\n", message, errno);
    exit(1);
}

static uint32_t parse_id(const char *value) {
    if (!value || !*value || strlen(value) > 10) fail("invalid user/group identifier");
    for (const char *p = value; *p; p++) if (*p < '0' || *p > '9') fail("invalid identifier character");
    errno = 0;
    char *end = NULL;
    unsigned long result = strtoul(value, &end, 10);
    if (errno || !end || *end || result >= UINT32_MAX) fail("identifier out of range");
    return (uint32_t)result;
}

static void protected_directory(int descriptor) {
    struct stat status;
    filesec_t security = filesec_init();
    if (!security || fstatx_np(descriptor, &status, security)) fail("cannot inspect namespace security");
    if (!S_ISDIR(status.st_mode) || status.st_uid != 0 ||
        (status.st_mode & 0022)) fail("mount namespace is not root controlled");
    int has_acl = 0;
    if (filesec_query_property(security, FILESEC_ACL, &has_acl)) fail("cannot query namespace ACL");
    if (!has_acl) {
        filesec_free(security);
        return;
    }
    acl_t acl = NULL;
    if (filesec_get_property(security, FILESEC_ACL, &acl) || !acl) fail("cannot inspect namespace ACL");
    filesec_free(security);
    acl_entry_t entry;
    errno = 0;
    int result = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry);
    unsigned count = 0;
    while (result == 0) {
        acl_tag_t tag;
        if (++count > 128 || acl_get_tag_type(entry, &tag) || tag != ACL_EXTENDED_DENY)
            fail("namespace ACL grants unqualified access");
        errno = 0;
        result = acl_get_entry(acl, ACL_NEXT_ENTRY, &entry);
    }
    /* Darwin returns -1/EINVAL when no further ACL entry exists. */
    if (result != -1 || errno != EINVAL) fail("namespace ACL enumeration failed");
    if (acl_free(acl)) fail("cannot release namespace ACL");
}

int main(int argc, char *argv[]) {
    if (argc == 2 && !strcmp(argv[1], "--self-check")) {
        int volumes = open("/Volumes", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (volumes < 0) fail("cannot inspect mount parent");
        protected_directory(volumes);
        if (close(volumes)) fail("cannot close mount parent");
        puts("TernDrive NTFS existing-volume launcher 1; mount-parent security inspected, no mutation performed");
        return 0;
    }
    int readonly = argc == 6 && !strcmp(argv[1], "mount-existing-readonly");
    if (argc != 6 || (!readonly && strcmp(argv[1], "mount-existing-kernel")) ||
        geteuid() != 0 || getuid() != 0)
        fail("requires authenticated root-helper existing-volume launch");
    uid_t owner = (uid_t)parse_id(argv[2]);
    gid_t group = (gid_t)parse_id(argv[3]);
    if (!owner) fail("root is not a mount owner");
    const char *token = argv[4];
    if (strlen(token) != 32) fail("invalid mount token length");
    for (size_t index = 0; index < 32; index++)
        if (!((token[index] >= '0' && token[index] <= '9') || (token[index] >= 'a' && token[index] <= 'f')))
            fail("invalid mount token character");
    char options[512];
    if (!ntfs_mount_options(options, sizeof(options), owner, group, argv[5]))
        fail("invalid volume label or fixed mount options");
    if (strncmp(options, "rw,", 3)) fail("fixed options prefix differs");
    if (readonly) options[1] = 'o';

    struct stat target;
    int target_flags = fcntl(TARGET_FD, F_GETFL);
    if (fstat(TARGET_FD, &target) || !S_ISBLK(target.st_mode) ||
        target_flags < 0 || (target_flags & O_ACCMODE) != (readonly ? O_RDONLY : O_RDWR))
        fail("missing admitted writable raw descriptor 3");
    int inspection_flags = fcntl(4, F_GETFL);
    int has_inspection = inspection_flags >= 0;
    if (!has_inspection && errno != EBADF) fail("cannot inspect optional descriptor 4");
    if (readonly && has_inspection) fail("read-only mode must not inherit inspection descriptor");
    if (has_inspection) {
        struct stat inspection;
        if ((inspection_flags & O_ACCMODE) != O_RDONLY || fstat(4, &inspection) ||
            !S_ISBLK(inspection.st_mode) || inspection.st_rdev != target.st_rdev ||
            inspection.st_dev != target.st_dev || inspection.st_ino != target.st_ino)
            fail("read-only inspection descriptor differs from admitted block device");
        if (fcntl(4, F_SETFD, 0)) fail("cannot preserve inspection descriptor");
    }
    /* Absent fd4 selects the worker's fixed pread-only inspection on fd3.
     * Device attachment/geometry/exclusive-lock proofs belong to the helper.
     * Never open a device name, accept an executable path, or chmod a disk node. */
    if (fcntl(TARGET_FD, F_SETFD, 0)) fail("could not preserve admitted descriptor");

    int volumes = open("/Volumes", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (volumes < 0) fail("cannot open mount parent");
    protected_directory(volumes);
    if (mkdirat(volumes, "TernDrive", 0755) && errno != EEXIST) fail("cannot create fixed namespace");
    int space = openat(volumes, "TernDrive", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (space < 0) fail("cannot anchor fixed namespace");
    protected_directory(space);
    /* Never reuse or clean up a prior mountpoint, even for an identical token. */
    if (mkdirat(space, token, 0700)) fail("mount token already exists or creation failed");
    int mountpoint = openat(space, token, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (mountpoint < 0) fail("cannot anchor new mountpoint");
    protected_directory(mountpoint);
    if (fchown(mountpoint, owner, group) || fchmod(mountpoint, 0700)) fail("cannot assign mount ownership");

    char path[sizeof("/Volumes/TernDrive/") + 32];
    if (snprintf(path, sizeof(path), "/Volumes/TernDrive/%s", token) >= (int)sizeof(path))
        fail("mount path overflow");
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core)) fail("cannot disable core dumps");
    umask(077);
    if (setgroups(1, &group) || setgid(group) || setuid(owner) ||
        getuid() != owner || geteuid() != owner || getgid() != group || getegid() != group)
        fail("could not drop all execution privileges");
    DIR *descriptors = opendir("/dev/fd");
    if (!descriptors) fail("cannot enumerate inherited descriptors");
    int enumeration_fd = dirfd(descriptors);
    struct dirent *entry;
    for (;;) {
        errno = 0;
        entry = readdir(descriptors);
        if (!entry) {
            if (errno) fail("inherited descriptor enumeration failed");
            break;
        }
        char *end = NULL;
        errno = 0;
        long value = strtol(entry->d_name, &end, 10);
        if (!errno && end != entry->d_name && !*end && value > TARGET_FD &&
            value <= INT_MAX && value != enumeration_fd &&
            !(has_inspection && value == 4) && close((int)value))
            fail("cannot close inherited descriptor");
    }
    if (closedir(descriptors)) fail("cannot close descriptor enumeration");
    char *const args[] = {WORKER, "-o", options, "/dev/fd/3", path, NULL};
    char *const environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", "TMPDIR=/tmp", NULL};
    execve(WORKER, args, environment);
    fail("fixed NTFS worker exec failed");
}
