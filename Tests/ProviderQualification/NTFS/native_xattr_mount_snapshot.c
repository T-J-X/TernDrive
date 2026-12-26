/* Compiled only with a new private regular-image fixture's literal paths. */
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if !defined(OWNED_MOUNT) || !defined(OWNED_IMAGE)
#error Compile through native_xattrs_finder.py only.
#endif

int main(int argc, char **argv)
{
    int read_only = argc == 2 && !strcmp(argv[1], "read-only");
    if (argc != 2 || (!read_only && strcmp(argv[1], "read-write")) ||
        !getuid() || getuid() != geteuid() || getgid() != getegid()) return 1;
    struct stat image, named, root;
    if (fstat(3, &image) || lstat(OWNED_IMAGE, &named) ||
        !S_ISREG(image.st_mode) || !S_ISREG(named.st_mode) ||
        image.st_uid != getuid() || image.st_nlink != 1 || image.st_size != 268435456 ||
        image.st_dev != named.st_dev || image.st_ino != named.st_ino ||
        !strstr(OWNED_IMAGE, "/.build/provider-native-xattrs/fixture-")) return 2;
    int fd = open(OWNED_MOUNT, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return 3;
    struct statfs mounted;
    struct attrlist request = {.bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_CAPABILITIES};
    struct { uint32_t length; vol_capabilities_attr_t value; } capabilities = {0};
    int failure = fstat(fd, &root) || fstatfs(fd, &mounted) ||
        strcmp(mounted.f_mntonname, OWNED_MOUNT) || strcmp(mounted.f_mntfromname, "/dev/fd/3") ||
        strcmp(mounted.f_fstypename, "macfuse") || mounted.f_owner != getuid() ||
        !!(mounted.f_flags & MNT_RDONLY) != read_only || root.st_dev == image.st_dev ||
        (mounted.f_flags & (MNT_NOSUID | MNT_NODEV | MNT_NOEXEC)) != (MNT_NOSUID | MNT_NODEV | MNT_NOEXEC) ||
        fgetattrlist(fd, &request, &capabilities, sizeof(capabilities), 0) ||
        capabilities.length != sizeof(capabilities);
    if (close(fd)) failure = 1;
    if (failure) return 4;
    unsigned int index = VOL_CAPABILITIES_INTERFACES;
    printf("{\"filesystemID\":[%d,%d],\"ownerUID\":%u,\"mountDevice\":%d,"
           "\"readOnly\":%s,\"nativeXattrCapabilityValid\":%s,\"nativeXattrCapability\":%s}\n",
           mounted.f_fsid.val[0], mounted.f_fsid.val[1], mounted.f_owner, root.st_dev,
           read_only ? "true" : "false",
           capabilities.value.valid[index] & VOL_CAP_INT_EXTENDED_ATTR ? "true" : "false",
           capabilities.value.capabilities[index] & VOL_CAP_INT_EXTENDED_ATTR ? "true" : "false");
    return 0;
}
