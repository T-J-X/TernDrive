/* GPL-2.0: immutable descriptor adapter for pinned e2fsprogs fuse2fs.
 * Included in its translation unit in place of upstream main. */
#include <dirent.h>
#include <limits.h>
#include <arpa/inet.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <mach-o/dyld.h>

static unsigned long long td_read_bytes, td_write_attempts;
static struct struct_io_manager td_manager;
struct td_source { int fd; uint64_t length; };

static errcode_t td_source_length(int fd, uint64_t *length)
{
    struct stat st;
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || (flags & O_ACCMODE) != O_RDONLY || fstat(fd, &st)) return EACCES;
    if (S_ISREG(st.st_mode)) {
        if (st.st_uid != getuid() || st.st_nlink != 1 || st.st_size < 1048576)
            return EACCES;
        *length = (uint64_t)st.st_size;
    } else if (S_ISBLK(st.st_mode)) {
        uint32_t blocksize = 0; uint64_t blocks = 0;
        if (ioctl(fd, DKIOCGETBLOCKSIZE, &blocksize) ||
            ioctl(fd, DKIOCGETBLOCKCOUNT, &blocks) ||
            blocksize < 512 || blocksize > 65536 || (blocksize & (blocksize - 1)) ||
            !blocks || blocks > UINT64_MAX / blocksize) return EINVAL;
        *length = blocks * blocksize;
    } else return EACCES; /* Never reopen a character/raw/device path. */
    if (*length < 1048576 || *length > UINT64_C(8796093022208)) return EFBIG;
    return 0;
}

static errcode_t td_io_open(const char *name, int flags, io_channel *out)
{
    uint64_t length = 0;
    if (strcmp(name, "inherited-fd3") || flags || td_source_length(3, &length))
        return EACCES;
    io_channel ch = calloc(1, sizeof(*ch));
    struct td_source *src = calloc(1, sizeof(*src));
    if (!ch || !src) { free(ch); free(src); return ENOMEM; }
    src->fd = fcntl(3, F_DUPFD_CLOEXEC, 4);
    if (src->fd < 0) { free(ch); free(src); return errno; }
    src->length = length;
    ch->name = strdup(name);
    if (!ch->name) { close(src->fd); free(ch); free(src); return ENOMEM; }
    ch->magic = EXT2_ET_MAGIC_IO_CHANNEL;
    ch->manager = &td_manager;
    ch->block_size = 1024;
    ch->refcount = 1;
    ch->flags = CHANNEL_FLAGS_NODISCARD | CHANNEL_FLAGS_NOZEROOUT;
    ch->private_data = src;
    *out = ch;
    return 0;
}
static errcode_t td_io_close(io_channel ch)
{
    if (--ch->refcount) return 0;
    struct td_source *src = ch->private_data;
    close(src->fd); free(src); free(ch->name); free(ch);
    return 0;
}
static errcode_t td_io_blocksize(io_channel ch, int size)
{
    if (size < 512 || size > 65536 || (size & (size - 1))) return EINVAL;
    ch->block_size = size; return 0;
}
static errcode_t td_io_read64(io_channel ch, unsigned long long block,
                              int count, void *buffer)
{
    struct td_source *src = ch->private_data;
    uint64_t length = count < 0 ? (uint64_t)(-(int64_t)count) :
                      (uint64_t)count * (unsigned)ch->block_size;
    if (block > src->length / (unsigned)ch->block_size) return EIO;
    uint64_t offset = block * (unsigned)ch->block_size;
    if (length > src->length - offset) return EIO;
    unsigned char *bytes = buffer;
    while (length) {
        size_t wanted = (size_t)(length > 1048576 ? 1048576 : length);
        ssize_t got = pread(src->fd, bytes, wanted, (off_t)offset);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return got ? errno : EIO;
        bytes += got; offset += (uint64_t)got; length -= (uint64_t)got;
        td_read_bytes += (uint64_t)got;
    }
    return 0;
}
static errcode_t td_io_read(io_channel c, unsigned long b, int n, void *p)
{ return td_io_read64(c, b, n, p); }
static errcode_t td_io_write64(io_channel c, unsigned long long b, int n, const void *p)
{ (void)c; (void)b; (void)n; (void)p; td_write_attempts++; return EROFS; }
static errcode_t td_io_write(io_channel c, unsigned long b, int n, const void *p)
{ return td_io_write64(c, b, n, p); }
static errcode_t td_io_range(io_channel c, unsigned long long b, unsigned long long n)
{ (void)c; (void)b; (void)n; td_write_attempts++; return EROFS; }
static errcode_t td_io_flush(io_channel c) { (void)c; return 0; }
static struct struct_io_manager td_manager = {
    .magic = EXT2_ET_MAGIC_IO_MANAGER, .name = "terndrive-pread-only-fd3",
    .open = td_io_open, .close = td_io_close, .set_blksize = td_io_blocksize,
    .read_blk = td_io_read, .write_blk = td_io_write, .flush = td_io_flush,
    .write_byte = td_io_write, .read_blk64 = td_io_read64,
    .write_blk64 = td_io_write64, .discard = td_io_range, .zeroout = td_io_range
};

static const char *td_admit(struct ext2_super_block *sb, uint64_t length)
{
    const uint32_t compat = EXT3_FEATURE_COMPAT_HAS_JOURNAL |
        EXT2_FEATURE_COMPAT_EXT_ATTR | EXT2_FEATURE_COMPAT_RESIZE_INODE |
        EXT2_FEATURE_COMPAT_DIR_INDEX | EXT4_FEATURE_COMPAT_ORPHAN_FILE;
    const uint32_t incompat = EXT2_FEATURE_INCOMPAT_FILETYPE |
        EXT3_FEATURE_INCOMPAT_EXTENTS | EXT4_FEATURE_INCOMPAT_64BIT |
        EXT4_FEATURE_INCOMPAT_FLEX_BG | EXT4_FEATURE_INCOMPAT_CSUM_SEED;
    const uint32_t ro = EXT2_FEATURE_RO_COMPAT_SPARSE_SUPER |
        EXT2_FEATURE_RO_COMPAT_LARGE_FILE | EXT4_FEATURE_RO_COMPAT_HUGE_FILE |
        EXT4_FEATURE_RO_COMPAT_DIR_NLINK | EXT4_FEATURE_RO_COMPAT_EXTRA_ISIZE |
        EXT4_FEATURE_RO_COMPAT_METADATA_CSUM;
    if (sb->s_magic != EXT2_SUPER_MAGIC) return "not-ext";
    if (!(sb->s_state & EXT2_VALID_FS) || (sb->s_state & EXT2_ERROR_FS) ||
        sb->s_error_count || sb->s_last_orphan ||
        ext2fs_has_feature_journal_needs_recovery(sb) ||
        ext2fs_has_feature_orphan_present(sb)) return "unclean-recovery-or-orphan-state";
    if (sb->s_journal_dev || memcmp(sb->s_journal_uuid, (unsigned char[16]){0}, 16))
        return "external-journal";
    if ((sb->s_feature_compat & ~compat) || (sb->s_feature_incompat & ~incompat) ||
        (sb->s_feature_ro_compat & ~ro)) return "unsupported-feature";
    if (sb->s_log_block_size > 6 || !sb->s_blocks_per_group || !sb->s_inodes_per_group)
        return "invalid-geometry";
    uint64_t blocksize = UINT64_C(1024) << sb->s_log_block_size;
    uint64_t blocks = ext2fs_blocks_count((struct ext2_super_block *)sb);
    if (!blocks || blocks > length / blocksize ||
        sb->s_blocks_per_group > blocksize * 8 ||
        sb->s_inodes_per_group > blocksize * 8 ||
        (blocks + sb->s_blocks_per_group - 1) / sb->s_blocks_per_group > 65536)
        return "filesystem-exceeds-bounded-source";
    return NULL;
}

/* Read an internal journal superblock without recovery, external device
 * resolution, journal error clearing, or any library journal-check helper. */
static errcode_t td_check_journal(ext2_filsys fs)
{
    if (!ext2fs_has_feature_journal(fs->super)) return 0;
    if (fs->super->s_journal_inum != EXT2_JOURNAL_INO) return EINVAL;
    ext2_file_t file = NULL;
    unsigned char data[1024]; unsigned int got = 0;
    __u64 journal_size = 0;
    errcode_t err = ext2fs_file_open(fs, fs->super->s_journal_inum, 0, &file);
    if (!err) err = ext2fs_file_get_lsize(file, &journal_size);
    if (!err) err = ext2fs_file_read(file, data, sizeof(data), &got);
    if (file) ext2fs_file_close(file);
    if (err) return err;
    if (got != sizeof(data)) return EIO;
    uint32_t fields[12]; memcpy(fields, data, sizeof(fields));
    for (size_t i = 0; i < 12; i++) fields[i] = ntohl(fields[i]);
    if (fields[0] != UINT32_C(0xc03b3998) ||
        (fields[1] != 3 && fields[1] != 4) || fields[3] != fs->blocksize ||
        fields[4] < 1024 || fields[4] != journal_size / fs->blocksize ||
        journal_size % fs->blocksize || !fields[5] || fields[5] >= fields[4] ||
        memcmp(data + 48, fs->super->s_uuid, 16) ||
        fields[7] || fields[8] || fields[9] || fields[10] || fields[11])
        return EUCLEAN;
    return 0;
}

/* Every mutating FUSE callback is replaced, independent of upstream flags. */
#define TD_DENY(name, args) static int name args { return -EROFS; }
TD_DENY(td_mknod, (const char *p, mode_t m, dev_t d))
TD_DENY(td_mkdir, (const char *p, mode_t m))
TD_DENY(td_one, (const char *p))
TD_DENY(td_two, (const char *p, const char *q))
TD_DENY(td_chmod, (const char *p, mode_t m))
TD_DENY(td_chown, (const char *p, uid_t u, gid_t g))
TD_DENY(td_truncate, (const char *p, off_t o))
TD_DENY(td_ftruncate, (const char *p, off_t o, struct fuse_file_info *f))
TD_DENY(td_write, (const char *p, const char *b, size_t n, off_t o, struct fuse_file_info *f))
TD_DENY(td_setxattr, (const char *p, const char *n, const char *v, size_t s, int f, uint32_t position))
TD_DENY(td_create, (const char *p, mode_t m, struct fuse_file_info *f))
TD_DENY(td_utimens, (const char *p, const struct timespec t[2]))
TD_DENY(td_ioctl, (const char *p, int c, void *a, struct fuse_file_info *f, unsigned u, void *d))
static int td_open(const char *path, struct fuse_file_info *fi)
{
    if ((fi->flags & O_ACCMODE) != O_RDONLY || (fi->flags & (O_CREAT | O_TRUNC | O_APPEND)))
        return -EROFS;
    return op_open(path, fi);
}
static int td_fsync(const char *p, int d, struct fuse_file_info *f)
{ (void)p; (void)d; (void)f; return 0; }
static void td_destroy(void *p) { (void)p; }
static void *td_init(struct fuse_conn_info *connection)
{ (void)connection; return fuse_get_context()->private_data; }
static int td_getxattr(const char *p, const char *n, char *v, size_t s, uint32_t position)
{ return position ? -EOPNOTSUPP : op_getxattr(p, n, v, s); }

static int td_mount_directory(const char *path)
{
    char canonical[PATH_MAX]; struct stat st;
    if (path[0] != '/' || !realpath(path, canonical) || strcmp(path, canonical)) return -1;
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    if (fstat(fd, &st) || st.st_uid != getuid() || (st.st_mode & 0022)) { close(fd); return -1; }
    DIR *dir = fdopendir(dup(fd));
    if (!dir) { close(fd); return -1; }
    struct dirent *entry; int empty = 1;
    while ((entry = readdir(dir)))
        if (strcmp(entry->d_name, ".") && strcmp(entry->d_name, "..")) empty = 0;
    closedir(dir);
    if (!empty) { close(fd); return -1; }
    return fd;
}

/* A fixed resource beside the actual executable; never an argv/environment path. */
static int td_volume_icon(struct ext2_super_block *sb, char path[PATH_MAX])
{
    char executable[PATH_MAX], canonical[PATH_MAX], resolved[PATH_MAX];
    uint32_t capacity = sizeof(executable);
    if (_NSGetExecutablePath(executable, &capacity) || !realpath(executable, canonical)) return -1;
    char *name = strrchr(canonical, '/');
    if (!name || strcmp(name + 1, "terndrive-ext-ro")) return -1;
    *name = 0;
    name = strrchr(canonical, '/');
    if (!name || strcmp(name + 1, "bin")) return -1;
    *name = 0;
    const char *leaf = "EXT2.icns";
    if (ext2fs_has_feature_extents(sb) || ext2fs_has_feature_64bit(sb) ||
        ext2fs_has_feature_flex_bg(sb) || ext2fs_has_feature_metadata_csum(sb)) leaf = "EXT4.icns";
    else if (ext2fs_has_feature_journal(sb)) leaf = "EXT3.icns";
    int count = snprintf(path, PATH_MAX, "%s/resources/%s", canonical, leaf);
    if (count < 0 || count >= PATH_MAX || strchr(path, ',') || strchr(path, '\n') ||
        !realpath(path, resolved) || strcmp(path, resolved)) return -1;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st; unsigned char header[8]; uint32_t declared;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 8 || st.st_size > 2097152 ||
        pread(fd, header, sizeof(header), 0) != sizeof(header) || memcmp(header, "icns", 4)) {
        close(fd); return -1;
    }
    memcpy(&declared, header + 4, sizeof(declared));
    if (ntohl(declared) != st.st_size) { close(fd); return -1; }
    return fd;
}

int main(int argc, char **argv)
{
    int inspect = argc == 2 && !strcmp(argv[1], "--inspect-fd");
    if (getuid() == 0 || getuid() != geteuid() ||
        (!inspect && (argc != 3 || strcmp(argv[1], "--mount")))) {
        fprintf(stderr, "ordinary user; --inspect-fd or --mount absolute-directory; inherited readonly fd3 only\n");
        return 2;
    }
    uint64_t source_length = 0; struct ext2_super_block raw;
    const char *reason = NULL; errcode_t err = 0; int dirfd = -1, iconfd = -1, ret = 2;
    struct fuse2fs fctx; memset(&fctx, 0, sizeof(fctx));
    fctx.magic = FUSE2FS_MAGIC; fctx.ro = 1; fctx.norecovery = 1; fctx.logfd = -1;
    fctx.kernel = 1; /* Permissions checked by macFUSE default_permissions. */
    fctx.device = "inherited-fd3"; fctx.shortdev = fctx.device;
    if (td_source_length(3, &source_length)) {
        reason = "readonly-owned-file-or-block-descriptor-required"; goto out;
    }
    if (pread(3, &raw, sizeof(raw), 1024) != sizeof(raw)) { reason = "superblock-read"; goto out; }
    /* This local candidate is arm64 Darwin (little endian). */
    reason = td_admit(&raw, source_length);
    if (reason) goto out;
    err = ext2fs_open("inherited-fd3", EXT2_FLAG_64BITS, 0, 0, &td_manager, &global_fs);
    if (err) { reason = "library-open"; goto out; }
    fctx.fs = global_fs; global_fs->priv_data = &fctx;
    fctx.blocklog = u_log2(global_fs->blocksize); fctx.blockmask = global_fs->blocksize - 1;
    if (global_fs->flags & EXT2_FLAG_RW) { reason = "unexpected-write-flag"; goto out; }
    reason = td_admit(global_fs->super, source_length);
    if (reason) goto out;
    err = td_check_journal(global_fs);
    if (err) { reason = "journal-not-clean-or-supported"; goto out; }
    err = fuse2fs_check_support(&fctx);
    if (err) { reason = "upstream-feature-check"; goto out; }
    if (inspect) { ret = 0; goto out; }
    char icon[PATH_MAX], options[PATH_MAX + 256];
    iconfd = td_volume_icon(global_fs->super, icon);
    if (iconfd < 0) { reason = "fixed-filesystem-icon-unavailable"; goto out; }
    int option_count = snprintf(options, sizeof(options),
        "ro,nosuid,nodev,noexec,default_permissions,kernel_cache,attr_timeout=0,use_ino,fsname=/dev/fd/3,volname=TernDrive Linux,volicon=%s", icon);
    if (option_count < 0 || option_count >= sizeof(options)) { reason = "fixed-options-too-long"; goto out; }
    dirfd = td_mount_directory(argv[2]);
    if (dirfd < 0) { reason = "owned-empty-canonical-mountpoint-required"; goto out; }
    fs_ops.init = td_init; fs_ops.destroy = td_destroy;
    fs_ops.mknod = td_mknod; fs_ops.mkdir = td_mkdir;
    fs_ops.unlink = td_one; fs_ops.rmdir = td_one;
    fs_ops.symlink = td_two; fs_ops.rename = td_two; fs_ops.link = td_two;
    fs_ops.chmod = td_chmod; fs_ops.chown = td_chown;
    fs_ops.truncate = td_truncate; fs_ops.ftruncate = td_ftruncate;
    fs_ops.open = td_open; fs_ops.opendir = td_open; fs_ops.write = td_write;
    fs_ops.fsync = td_fsync; fs_ops.fsyncdir = td_fsync;
    fs_ops.setxattr = td_setxattr; fs_ops.removexattr = td_two;
    fs_ops.getxattr = td_getxattr;
    fs_ops.create = td_create; fs_ops.utimens = td_utimens; fs_ops.ioctl = td_ioctl;
    fs_ops.bmap = NULL;
    char *fixed[] = { argv[0], "-f", "-s", "-o", options, argv[2] };
    pthread_mutex_init(&fctx.bfl, NULL);
    ret = fuse_main(6, fixed, &fs_ops, &fctx);
    pthread_mutex_destroy(&fctx.bfl);
out:
    if (dirfd >= 0) close(dirfd);
    if (iconfd >= 0) close(iconfd);
    if (global_fs) { ext2fs_free(global_fs); global_fs = NULL; }
    fprintf(stderr, "{\"accepted\":%s,\"reason\":\"%s\",\"libraryError\":%ld,\"sourceWriteAttempts\":%llu,\"sourceBytesRead\":%llu,\"exitStatus\":%d}\n",
        ret == 0 ? "true" : "false", reason ? reason : "", (long)err,
        td_write_attempts, td_read_bytes, ret);
    return ret;
}
