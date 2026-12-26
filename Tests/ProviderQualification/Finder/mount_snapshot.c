#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

/* Read-only observation; Python binds both arguments to its own attached image. */
int main(int argc, char **argv) {
    const char prefix[] = "/Volumes/TernDrive Finder ";
    if (argc != 3 || strncmp(argv[1], prefix, sizeof(prefix) - 1) != 0) return 2;
    int fd = open(argv[1], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return 3;
    struct statfs volume;
    struct stat metadata;
    int valid = fstatfs(fd, &volume) == 0 && fstat(fd, &metadata) == 0 &&
        S_ISDIR(metadata.st_mode) && strcmp(volume.f_mntonname, argv[1]) == 0 &&
        strcmp(volume.f_mntfromname, argv[2]) == 0 && strcmp(volume.f_fstypename, "hfs") == 0 &&
        (volume.f_flags & MNT_RDONLY) && (volume.f_flags & MNT_LOCAL);
    if (valid) {
        printf("{\"filesystemID\":\"%" PRId32 ":%" PRId32 "\",\"device\":%" PRIu32
               ",\"inode\":%" PRIu64 ",\"readOnly\":true,\"local\":true}\n",
               volume.f_fsid.val[0], volume.f_fsid.val[1], (uint32_t)metadata.st_dev, (uint64_t)metadata.st_ino);
    }
    close(fd);
    return valid ? 0 : 4;
}
