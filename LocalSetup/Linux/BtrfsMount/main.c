// SPDX-License-Identifier: MIT

#define FUSE_USE_VERSION 31
#define FUSE_DARWIN_ENABLE_EXTENSIONS 0

#include <fuse.h>
#include <fuse_common.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <dirent.h>
#include <unistd.h>
#include "accessors.h"
#include "ctree.h"
#include "messages.h"
#include "super.h"
#include "inode.h"
#include "data.h"
#include "volume-icon.h"

static struct btrfs_fs_info *global_info = NULL;

static int btrfs_fuse_statfs(const char *path, struct statvfs *stbuf)
{
	ASSERT(global_info);

	memset(stbuf, 0, sizeof(*stbuf));
	stbuf->f_flag = ST_RDONLY | ST_NOSUID;
	stbuf->f_bsize = global_info->sectorsize;
	stbuf->f_frsize = global_info->sectorsize;
	stbuf->f_blocks = btrfs_super_total_bytes(&global_info->super_copy) /
			  global_info->sectorsize;
	/*
	 * Btrfs avaiable space calculation is already complex due to dyanmic
	 * allocation.
	 * Since our implementation is read-only, no need to populate those
		* available values.
	 */
	stbuf->f_bavail = 0;
	stbuf->f_bfree = 0;
	stbuf->f_favail = 0;
	stbuf->f_files = 0;
	stbuf->f_namemax = BTRFS_NAME_LEN;
	return 0;
}

static int btrfs_fuse_getattr(const char *path, struct stat *stbuf,
			      struct fuse_file_info *fi)
{
	struct btrfs_fs_info *fs_info = global_info;
	struct btrfs_inode inode = {};
	int ret;

	ret = btrfs_resolve_path(fs_info, path, strlen(path), &inode);
	if (ret < 0)
		return ret;

	memset(stbuf, 0, sizeof(*stbuf));
	ret = btrfs_stat(fs_info, &inode, stbuf);
	stbuf->st_uid = getuid(); stbuf->st_gid = getgid();
	stbuf->st_mode &= ~(S_ISUID | S_ISGID | S_ISVTX);
	return ret;
}

static int btrfs_fuse_read_link(const char *path, char *output, size_t output_len)
{
	struct btrfs_fs_info *fs_info = global_info;
	struct btrfs_inode inode = {};
	int ret;

	ret = btrfs_resolve_path(fs_info, path, strlen(path), &inode);
	if (ret < 0)
		return ret;

	if (inode.file_type != BTRFS_FT_SYMLINK)
		return -EINVAL;
	if (output_len == 0) return -EINVAL;
	ret = btrfs_read_link(fs_info, &inode, output, output_len);
	if (ret < 0)
		return ret;
	return 0;
}

/* Just do basic path resolve and type check */
static int btrfs_fuse_open(const char *path, struct fuse_file_info *fi)
{
    struct btrfs_inode inode = {};
    if ((fi->flags & O_ACCMODE) != O_RDONLY || (fi->flags & (O_TRUNC | O_APPEND | O_CREAT))) return -EROFS;
    int ret = btrfs_resolve_path(global_info, path, strlen(path), &inode);
    if (ret < 0) return ret;
    if (inode.file_type != BTRFS_FT_REG_FILE) return inode.file_type == BTRFS_FT_DIR ? -EISDIR : -EOPNOTSUPP;
    return 0;
}

/* FUSE callers can request odd byte ranges; upstream reads complete sectors. */
static int btrfs_fuse_read(const char *path, char *output, size_t size,
                           off_t offset, struct fuse_file_info *fi)
{
    struct btrfs_inode inode = {};
    struct stat st = {};
    if (offset < 0 || size > 1024 * 1024) return -EINVAL;
    if (!size) return 0;
    int ret = btrfs_resolve_path(global_info, path, strlen(path), &inode);
    if (ret < 0) return ret;
    if (inode.file_type != BTRFS_FT_REG_FILE) return -EISDIR;
    ret = btrfs_stat(global_info, &inode, &st);
    if (ret < 0) return ret;
    if (st.st_size < 0) return -EIO;
    if (offset >= st.st_size) return 0;
    size_t wanted = MIN(size, (uint64_t)st.st_size - offset);
    u64 base = round_down((u64)offset, 4096);
    size_t prefix = offset - base;
    size_t aligned = round_up(prefix + wanted, 4096);
    char *buffer = calloc(1, aligned);
    if (!buffer) return -ENOMEM;
    ret = btrfs_read_file(global_info, &inode, base, buffer, aligned);
    if (ret >= 0) {
        if ((size_t)ret < prefix + wanted) ret = -EIO;
        else { memcpy(output, buffer + prefix, wanted); ret = (int)wanted; }
    }
    free(buffer);
    return ret;
}

static int btrfs_fuse_release(const char *path, struct fuse_file_info *fi)
{
	return 0;
}

static void *btrfs_fuse_init(struct fuse_conn_info *conn,
			     struct fuse_config *cfg)
{
	cfg->use_ino = 1;
	cfg->intr = 1;
	cfg->nullpath_ok = 0;
	return NULL;
}

static int btrfs_fuse_opendir(const char *path, struct fuse_file_info *fi)
{
	struct btrfs_fs_info *fs_info = global_info;
	struct btrfs_inode inode = {};
	int ret;

	ret = btrfs_resolve_path(fs_info, path, strlen(path), &inode);
	if (ret < 0)
		return ret;

	if (inode.file_type != BTRFS_FT_DIR)
		return -ENOTDIR;
	return 0;
}

static int btrfs_fuse_readdir(const char *path, void *buf,
			      fuse_fill_dir_t filler, off_t offset,
			      struct fuse_file_info *fi,
			      enum fuse_readdir_flags flags)
{
	struct btrfs_fs_info *fs_info = global_info;
	struct btrfs_iterate_dir_ctrl ctrl = {};
	struct btrfs_inode dir = {};
	int ret;

	ret = btrfs_resolve_path(fs_info, path, strlen(path), &dir);
	if (ret < 0)
		return ret;

	if (dir.file_type != BTRFS_FT_DIR)
		return -ENOTDIR;

	/*
	 * The @offset is the last returned found index. So we should start
	 * from the next one.
	 */
	if (offset < 0 || offset == INT64_MAX) return -EINVAL;
	ret = btrfs_iterate_dir_start(fs_info, &ctrl, &dir, offset + 1);
	if (ret != 0) {
		btrfs_iterate_dir_end(fs_info, &ctrl);
		return ret == -ENOENT || ret > 0 ? 0 : ret;
	}

	while (ret == 0) {
		u64 found_index;
		char name_buf[BTRFS_NAME_LEN + 1] = {};
		size_t name_len;
		struct btrfs_inode entry = {};
		struct stat st = {};

		ret = btrfs_iterate_dir_get_inode(fs_info, &ctrl, &entry,
				&found_index, name_buf, &name_len);
		if (ret < 0)
			break;

		if (found_index > INT64_MAX) { ret = -EIO; break; }
		st.st_ino = entry.ino;
		st.st_mode = btrfs_type_to_imode(entry.file_type);
		if (filler(buf, name_buf, &st, found_index, 0))
			break;
		ret = btrfs_iterate_dir_next(fs_info, &ctrl);
	}
	btrfs_iterate_dir_end(fs_info, &ctrl);
	if (ret > 0)
		ret = 0;
	return ret;
}

static void btrfs_fuse_destroy(void *private_data)
{
	struct btrfs_fs_info *fs_info = global_info;

	global_info = NULL;
	btrfs_unmount(fs_info);
	btrfs_exit();
}

static const struct fuse_operations btrfs_fuse_ops = {
	.statfs		= btrfs_fuse_statfs,
	.getattr	= btrfs_fuse_getattr,
	.readlink	= btrfs_fuse_read_link,
	.open		= btrfs_fuse_open,
	.read		= btrfs_fuse_read,
	.release	= btrfs_fuse_release,
	.opendir	= btrfs_fuse_opendir,
	.readdir	= btrfs_fuse_readdir,
	.init		= btrfs_fuse_init,
	.destroy	= btrfs_fuse_destroy,
};


static int check_mountpoint(const char *path) {
    struct stat st;
    if (!path || path[0] != '/' || strlen(path) >= PATH_MAX ||
        lstat(path, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() ||
        (st.st_mode & 077) != 0) return -1;
    DIR *dir = opendir(path);
    if (!dir) return -1;
    struct dirent *ent;
    int result = 0;
    while ((ent = readdir(dir))) {
        if (strcmp(ent->d_name, ".") && strcmp(ent->d_name, "..")) { result = -1; break; }
    }
    closedir(dir);
    return result;
}

int main(int argc, char **argv) {
    if (getuid() == 0 || geteuid() != getuid() || getegid() != getgid()) {
        fprintf(stderr, "ordinary-user execution required\n"); return 77;
    }
    bool inspect = argc == 2 && !strcmp(argv[1], "--check-fd=3");
    if (!inspect && (argc != 3 || strcmp(argv[1], "--source-fd=3") || check_mountpoint(argv[2]))) {
        fprintf(stderr, "usage: terndrive-btrfs-ro --source-fd=3 <private-empty-mountpoint>\n"); return 64;
    }
    int source = td_source_dup();
    if (source < 0) { perror("inherited read-only source fd 3"); return 77; }
    close(source);
    struct rlimit core = {0, 0};
    struct rlimit descriptors = {128, 128};
    if (setrlimit(RLIMIT_CORE, &core) || setrlimit(RLIMIT_NOFILE, &descriptors)) return 77;
    char mount_options[TD_ICON_OPTIONS_CAPACITY];
    int icon_fd = inspect ? -1 : td_icon_options(mount_options);
    if (!inspect && icon_fd < 0) { fprintf(stderr, "fixed Btrfs volume icon is unavailable\n"); return 77; }
    global_info = btrfs_mount("/dev/fd/3");
    if (IS_ERR(global_info)) { if (icon_fd >= 0) close(icon_fd); global_info = NULL; btrfs_exit(); return 65; }
    if (inspect) {
        struct stat st = {};
        int ret = btrfs_fuse_getattr("/", &st, NULL);
        btrfs_fuse_destroy(NULL);
        if (ret < 0) return 65;
        puts("Btrfs clean single-device read-only admission passed");
        return 0;
    }
    char *args[] = {argv[0], "-f", "-s", "-o",
        mount_options, argv[2]};
    int ret = fuse_main(6, args, &btrfs_fuse_ops, NULL);
    if (global_info) btrfs_fuse_destroy(NULL);
    close(icon_fd);
    return ret;
}
