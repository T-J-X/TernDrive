/* Owned-file feasibility probe only; not an installed filesystem provider. */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <ext2fs/ext2fs.h>

static int refuse(const char *reason, errcode_t error)
{
    fprintf(stderr, "{\"accepted\":false,\"reason\":\"%s\",\"libraryError\":%ld}\n",
            reason, (long)error);
    return 2;
}

int main(int argc, char **argv)
{
    struct stat source;
    char *end = NULL;
    long descriptor;
    ext2_filsys fs = NULL;
    ext2_file_t file = NULL;
    ext2_ino_t inode;
    errcode_t error;
    unsigned char buffer[65536];
    unsigned int count;
    uint64_t total = 0;

    if (getuid() == 0 || geteuid() != getuid() || argc != 2)
        return refuse("ordinary-user-inherited-descriptor-required", 0);
    errno = 0;
    descriptor = strtol(argv[1], &end, 10);
    if (errno || !end || *end || descriptor < 3 || descriptor > 1024)
        return refuse("invalid-descriptor", 0);
    if (fstat((int)descriptor, &source) || !S_ISREG(source.st_mode) ||
        source.st_uid != getuid() || source.st_nlink != 1 ||
        (fcntl((int)descriptor, F_GETFL) & O_ACCMODE) != O_RDONLY)
        return refuse("owned-readonly-regular-file-required", 0);

    /* unixfd_io_manager consumes an existing FD; it does not reopen a path.
       No RW, FORCE, checksum-ignore, or journal-recovery flag is supplied. */
    error = ext2fs_open(argv[1], EXT2_FLAG_64BITS, 0, 0,
                       unixfd_io_manager, &fs);
    if (error)
        return refuse("library-open-refused", error);
    const int library_writable = (fs->flags & EXT2_FLAG_RW) != 0;
    if (library_writable) {
        ext2fs_free(fs);
        return refuse("library-unexpected-write-flag", 0);
    }
    struct ext2_super_block *sb = fs->super;
    const uint32_t compat = EXT3_FEATURE_COMPAT_HAS_JOURNAL |
        EXT2_FEATURE_COMPAT_EXT_ATTR | EXT2_FEATURE_COMPAT_RESIZE_INODE |
        EXT2_FEATURE_COMPAT_DIR_INDEX | EXT4_FEATURE_COMPAT_ORPHAN_FILE;
    const uint32_t incompat = EXT2_FEATURE_INCOMPAT_FILETYPE |
        EXT3_FEATURE_INCOMPAT_EXTENTS | EXT4_FEATURE_INCOMPAT_64BIT |
        EXT4_FEATURE_INCOMPAT_FLEX_BG | EXT4_FEATURE_INCOMPAT_CSUM_SEED;
    const uint32_t ro_compat = EXT2_FEATURE_RO_COMPAT_SPARSE_SUPER |
        EXT2_FEATURE_RO_COMPAT_LARGE_FILE | EXT4_FEATURE_RO_COMPAT_HUGE_FILE |
        EXT4_FEATURE_RO_COMPAT_DIR_NLINK | EXT4_FEATURE_RO_COMPAT_EXTRA_ISIZE |
        EXT4_FEATURE_RO_COMPAT_METADATA_CSUM;
    const char *reason = NULL;
    if (!(sb->s_state & EXT2_VALID_FS) || (sb->s_state & EXT2_ERROR_FS) ||
        sb->s_error_count || sb->s_last_orphan ||
        ext2fs_has_feature_journal_needs_recovery(sb) ||
        ext2fs_has_feature_orphan_present(sb))
        reason = "unclean-recovery-or-orphan-state";
    else if (sb->s_journal_dev ||
             memcmp(sb->s_journal_uuid, (unsigned char[16]){0}, 16))
        reason = "external-journal";
    else if ((sb->s_feature_compat & ~compat) ||
             (sb->s_feature_incompat & ~incompat) ||
             (sb->s_feature_ro_compat & ~ro_compat))
        reason = "feature-outside-fixture-allowlist";
    else if (ext2fs_blocks_count(sb) > (uint64_t)source.st_size / fs->blocksize)
        reason = "filesystem-exceeds-owned-file";
    if (reason) {
        ext2fs_free(fs); /* No flush, journal inspection, replay, or repair. */
        return refuse(reason, 0);
    }

    error = ext2fs_namei(fs, EXT2_ROOT_INO, EXT2_ROOT_INO, "payload.bin", &inode);
    if (!error)
        error = ext2fs_file_open(fs, inode, 0, &file);
    while (!error && file) {
        error = ext2fs_file_read(file, buffer, sizeof(buffer), &count);
        if (error || !count)
            break;
        total += count;
        if (total > 8 * 1024 * 1024) {
            error = EFBIG;
            break;
        }
        if (fwrite(buffer, 1, count, stdout) != count) {
            error = EIO;
            break;
        }
    }
    if (file)
        ext2fs_file_close(file);
    if (!error)
        fprintf(stderr, "{\"accepted\":true,\"bytesRead\":%llu,"
                "\"compat\":%u,\"incompat\":%u,\"roCompat\":%u,"
                "\"blockSize\":%u,\"libraryWritable\":%s}\n",
                (unsigned long long)total, sb->s_feature_compat,
                sb->s_feature_incompat, sb->s_feature_ro_compat, fs->blocksize,
                library_writable ? "true" : "false");
    ext2fs_free(fs);
    if (error)
        return refuse("fixture-file-read-refused", error);
    return 0;
}
