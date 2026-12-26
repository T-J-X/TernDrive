/* Compiled only by descriptor_owned_image.py with its fresh private fixture paths.
 * No target arguments, root execution, device nodes, force flags, or mount retries. */
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if !defined(OWNED_MOUNT) || !defined(OWNED_IMAGE)
#error Compile only through the owned-image harness.
#endif

static int refuse(const char *reason) {
    fprintf(stderr, "Owned fsid probe refused: %s (errno=%d)\n", reason, errno);
    return 1;
}

int main(int argc, char **argv) {
    (void)argv;
    if (argc != 1 || !getuid() || getuid() != geteuid() || getgid() != getegid())
        return refuse("ordinary user and no target arguments required");
    struct stat image, named;
    if (fstat(3, &image) || lstat(OWNED_IMAGE, &named) || !S_ISREG(image.st_mode) ||
        !S_ISREG(named.st_mode) || image.st_uid != getuid() || image.st_nlink != 1 ||
        image.st_size != 64 * 1024 * 1024 || image.st_dev != named.st_dev ||
        image.st_ino != named.st_ino || !strstr(OWNED_IMAGE, "/.work/descriptor-image-"))
        return refuse("retained fresh regular image required");
    char signature[8];
    if (pread(3, signature, sizeof(signature), 3) != sizeof(signature) || memcmp(signature, "NTFS    ", 8))
        return refuse("image has no NTFS signature");
    int mounted = open(OWNED_MOUNT, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (mounted < 0) return refuse("cannot anchor fixture mount");
    struct statfs observed;
    if (fstatfs(mounted, &observed) || strcmp(observed.f_mntonname, OWNED_MOUNT) ||
        strcmp(observed.f_mntfromname, "/dev/fd/3") || strcmp(observed.f_fstypename, "macfuse") ||
        observed.f_owner != getuid() || observed.f_flags & MNT_RDONLY) {
        close(mounted);
        return refuse("unexpected mount identity");
    }
    if (close(mounted)) return refuse("cannot release directory before normal unmount");
    int mib[CTL_MAXNAME] = {0};
    size_t count = CTL_MAXNAME - 1;
    errno = 0;
    int resolved = sysctlnametomib("vfs.generic.ctlbyfsid", mib, &count);
    int resolve_error = resolved == 0 ? 0 : errno;
    if (resolved || count >= CTL_MAXNAME) {
        printf("{\"resolved\":false,\"resolveErrno\":%d}\n", resolve_error);
        return 0;
    }
    mib[count++] = VFS_CTL_UMOUNT;
    int flags = 0;
    struct vfsidctl request = {0};
    request.vc_vers = VFS_CTL_VERS1;
    request.vc_fsid = observed.f_fsid;
    request.vc_ptr = &flags;
    request.vc_len = sizeof(flags);
    errno = 0;
    int result = sysctl(mib, (u_int)count, NULL, NULL, &request, sizeof(request));
    int call_error = result == 0 ? 0 : errno;
    printf("{\"resolved\":true,\"userID\":%u,\"filesystemID\":\"%d:%d\","
           "\"requestBytes\":%zu,\"pointerOffset\":%zu,\"flags\":0,"
           "\"sysctlResult\":%d,\"sysctlErrno\":%d,\"mib\":[",
           getuid(), observed.f_fsid.val[0], observed.f_fsid.val[1],
           sizeof(request), offsetof(struct vfsidctl, vc_ptr), result, call_error);
    for (size_t index = 0; index < count; index++) printf("%s%d", index ? "," : "", mib[index]);
    puts("]}");
    return 0;
}
