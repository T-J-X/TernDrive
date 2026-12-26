/* Only compiled by qualify_owned_ntfs.py with its freshly created fixture paths. */
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/sysctl.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#if !defined(OWNED_MOUNT) || !defined(OWNED_IMAGE) || !defined(OWNED_IMAGE_BYTES)
#error Compile only through the owned-transfer harness.
#endif

static int refuse(const char *reason) {
    fprintf(stderr, "Owned mount control refused: %s (errno=%d)\n", reason, errno);
    return 1;
}

static int parse_id(const char *value, int32_t *output) {
    char *end = NULL;
    errno = 0;
    long parsed = strtol(value, &end, 10);
    if (errno || !*value || *end || parsed < INT32_MIN || parsed > INT32_MAX) return -1;
    *output = (int32_t)parsed;
    return 0;
}

int main(int argc, char **argv) {
    if (!getuid() || getuid() != geteuid() || getgid() != getegid())
        return refuse("ordinary user required");
    int snapshot = argc == 2 && !strcmp(argv[1], "--snapshot");
    int unmount_owned = argc == 4 && !strcmp(argv[1], "--unmount");
    if (!snapshot && !unmount_owned) return refuse("snapshot or previously captured filesystem ID required");
    struct stat image, named;
    int image_fd = 3;
#ifdef OWNED_BLOCK_RDEV
#if !defined(OWNED_BLOCK_DEV) || !defined(OWNED_BLOCK_INO)
#error All owned block identity components are required.
#endif
    _Static_assert(sizeof(dev_t) == sizeof(int32_t), "Darwin dev_t must be 32-bit");
    _Static_assert((dev_t)-1 < 0, "Darwin dev_t must be signed");
    _Static_assert(sizeof(ino_t) == sizeof(uint64_t), "Darwin ino_t must be 64-bit");
    _Static_assert((ino_t)-1 > 0, "Darwin ino_t must be unsigned");
    struct stat block;
    uint32_t sector = 0;
    uint64_t block_count = 0;
    if (OWNED_IMAGE_BYTES != 8589934592ULL || fstat(3, &block) || !S_ISBLK(block.st_mode) ||
        (uint32_t)block.st_dev != OWNED_BLOCK_DEV || (uint64_t)block.st_ino != OWNED_BLOCK_INO ||
        (uint32_t)block.st_rdev != OWNED_BLOCK_RDEV ||
        (fcntl(3, F_GETFL) & O_ACCMODE) != O_RDWR || (fcntl(5, F_GETFL) & O_ACCMODE) != O_RDONLY ||
        ioctl(3, DKIOCGETBLOCKSIZE, &sector) || ioctl(3, DKIOCGETBLOCKCOUNT, &block_count) ||
        sector != 512 || block_count != 8589934592ULL / 512)
        return refuse("owned exclusive block identity or geometry differs");
    image_fd = 5;
#endif
    if (fstat(image_fd, &image) || lstat(OWNED_IMAGE, &named) || !S_ISREG(image.st_mode) ||
        !S_ISREG(named.st_mode) || image.st_uid != getuid() || image.st_nlink != 1 ||
        image.st_size != OWNED_IMAGE_BYTES || image.st_dev != named.st_dev || image.st_ino != named.st_ino ||
        !strstr(OWNED_IMAGE, "/.build/provider-transfer-qualification/fixture-"))
        return refuse("fresh owned regular image required");
    char signature[8];
    if (pread(3, signature, sizeof(signature), 3) != sizeof(signature) || memcmp(signature, "NTFS    ", 8))
        return refuse("missing NTFS signature");
    int mounted = open(OWNED_MOUNT, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (mounted < 0) return refuse("cannot anchor owned mount");
    struct statfs observed;
    if (fstatfs(mounted, &observed) || strcmp(observed.f_mntonname, OWNED_MOUNT) ||
        strcmp(observed.f_mntfromname, "/dev/fd/3") || strcmp(observed.f_fstypename, "macfuse") ||
        observed.f_owner != getuid() || observed.f_flags & MNT_RDONLY) {
        close(mounted);
        return refuse("unexpected mount identity");
    }
    if (close(mounted)) return refuse("cannot release directory anchor");
    if (snapshot) {
        printf("{\"filesystemID\":[%d,%d],\"ownerUID\":%u}\n", observed.f_fsid.val[0], observed.f_fsid.val[1], observed.f_owner);
        return 0;
    }
    int32_t first, second;
    if (parse_id(argv[2], &first) || parse_id(argv[3], &second) ||
        observed.f_fsid.val[0] != first || observed.f_fsid.val[1] != second)
        return refuse("captured filesystem ID changed");
    int mib[CTL_MAXNAME] = {0};
    size_t count = CTL_MAXNAME - 1;
    if (sysctlnametomib("vfs.generic.ctlbyfsid", mib, &count) || count >= CTL_MAXNAME)
        return refuse("filesystem ID control unavailable");
    mib[count++] = VFS_CTL_UMOUNT;
    int flags = 0;
    struct vfsidctl request = {0};
    request.vc_vers = VFS_CTL_VERS1;
    request.vc_fsid = observed.f_fsid;
    request.vc_ptr = &flags;
    request.vc_len = sizeof(flags);
    if (sysctl(mib, (u_int)count, NULL, NULL, &request, sizeof(request)))
        return refuse("normal filesystem ID unmount failed");
    printf("{\"normalUnmount\":true,\"filesystemID\":[%d,%d],\"flags\":0}\n", first, second);
    return 0;
}
