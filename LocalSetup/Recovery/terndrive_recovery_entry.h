/* Included only after upstream phmain.c. This fixed entry point replaces all user argv. */
#undef fopen
#undef mkdir
#undef unlink
#undef rename
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <errno.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <limits.h>
#include <inttypes.h>

struct td_created { char *path; dev_t device; ino_t inode; int directory; };
static struct td_created *td_created;
static size_t td_created_count;
static struct stat td_source, td_output;
static struct statfs td_filesystem;
static uint64_t td_bytes_read, td_next_progress = 16777216;
static unsigned td_write_attempts, td_candidates;
static int td_complete, td_read_failed, td_output_failed;

static int td_same_file(const struct stat *left, const struct stat *right) {
  return left->st_dev == right->st_dev && left->st_ino == right->st_ino;
}
static int td_source_unchanged(void) {
  struct stat current;
  return fstat(3, &current) == 0 && td_same_file(&current, &td_source)
    && current.st_size == td_source.st_size
    && current.st_mtimespec.tv_sec == td_source.st_mtimespec.tv_sec
    && current.st_mtimespec.tv_nsec == td_source.st_mtimespec.tv_nsec
    && current.st_ctimespec.tv_sec == td_source.st_ctimespec.tv_sec
    && current.st_ctimespec.tv_nsec == td_source.st_ctimespec.tv_nsec;
}
static int td_output_current(void) {
  struct stat metadata; struct statfs current;
  if(fstat(4, &metadata) != 0 || !td_same_file(&metadata, &td_output) || fstatfs(4, &current) != 0
      || memcmp(&current.f_fsid, &td_filesystem.f_fsid, sizeof(fsid_t)) != 0 || (current.f_flags & MNT_RDONLY)) return 0;
  int count = getfsstat(NULL, 0, MNT_NOWAIT);
  if(count <= 0 || count > 4096) return 0;
  struct statfs *table = calloc((size_t)count + 16, sizeof(*table));
  if(table == NULL) return 0;
  int observed = getfsstat(table, (int)(((size_t)count + 16) * sizeof(*table)), MNT_NOWAIT), found = 0;
  if(observed >= 0 && observed <= count + 16) for(int i = 0; i < observed; i++) {
    if(memcmp(&table[i].f_fsid, &td_filesystem.f_fsid, sizeof(fsid_t)) == 0
        && strcmp(table[i].f_mntonname, td_filesystem.f_mntonname) == 0
        && strcmp(table[i].f_mntfromname, td_filesystem.f_mntfromname) == 0
        && !(table[i].f_flags & MNT_RDONLY)) found = 1;
  }
  free(table); return found;
}
static struct td_created *td_known(const char *path) {
  for(size_t i = 0; i < td_created_count; i++) if(strcmp(td_created[i].path, path) == 0) return &td_created[i];
  return NULL;
}
static int td_remember(const char *path, int fd, int directory) {
  struct stat metadata;
  if(td_created_count >= 101024 || fstat(fd, &metadata) != 0 || td_known(path) != NULL) { errno = EOVERFLOW; return -1; }
  struct td_created *next = realloc(td_created, (td_created_count + 1) * sizeof(*next));
  if(next == NULL) return -1;
  td_created = next;
  char *name = strdup(path); if(name == NULL) return -1;
  td_created[td_created_count++] = (struct td_created){name, metadata.st_dev, metadata.st_ino, directory};
  return 0;
}
static int td_matches(const struct td_created *known, const struct stat *metadata) {
  return known != NULL && known->device == metadata->st_dev && known->inode == metadata->st_ino
    && metadata->st_uid == getuid() && (known->directory ? S_ISDIR(metadata->st_mode) : S_ISREG(metadata->st_mode))
    && (known->directory || metadata->st_nlink == 1);
}
/* Only previously created descendants of retained fd4 can be traversed. */
static int td_parent(const char *path, char leaf[256]) {
  if(path == NULL || path[0] == '/' || strlen(path) == 0 || strlen(path) > 1023 || !td_output_current()) { errno = EINVAL; return -1; }
  char buffer[1024], prefix[1024] = ""; strcpy(buffer, path);
  int parent = dup(4); if(parent < 0) return -1;
  char *cursor = buffer, *component;
  while((component = strsep(&cursor, "/")) != NULL) {
    if(component[0] == '\0' || strcmp(component, ".") == 0 || strcmp(component, "..") == 0 || strlen(component) > 255) break;
    if(cursor == NULL) { strcpy(leaf, component); return parent; }
    if(prefix[0]) strcat(prefix, "/"); strcat(prefix, component);
    const struct td_created *known = td_known(prefix);
    int child = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat metadata;
    if(child < 0 || fstat(child, &metadata) != 0 || !td_matches(known, &metadata) || !known->directory) {
      if(child >= 0) close(child); break;
    }
    close(parent); parent = child;
  }
  close(parent); errno = EPERM; return -1;
}

FILE *td_output_fopen(const char *path, const char *mode) {
  const int writing = strchr(mode, 'w') || strchr(mode, 'a') || strchr(mode, '+');
  const int creating = strchr(mode, 'w') || strchr(mode, 'a');
  const struct td_created *known = td_known(path);
  char leaf[256]; int parent = td_parent(path, leaf);
  if(parent < 0) { if(writing) td_output_failed = 1; return NULL; }
  int flags = (writing ? O_RDWR : O_RDONLY) | O_NOFOLLOW | O_CLOEXEC;
  if(known == NULL) {
    if(!creating) { close(parent); errno = ENOENT; return NULL; }
    flags |= O_CREAT | O_EXCL;
  }
  int fd = openat(parent, leaf, flags, 0600); close(parent);
  if(fd < 0) { if(writing) td_output_failed = 1; return NULL; }
  struct stat metadata;
  if(fstat(fd, &metadata) != 0 || (known != NULL && !td_matches(known, &metadata)) || S_ISDIR(metadata.st_mode)) {
    close(fd); td_output_failed = 1; errno = EPERM; return NULL;
  }
  if(known == NULL && td_remember(path, fd, 0) != 0) { close(fd); td_output_failed = 1; return NULL; }
  if(strchr(mode, 'w') && ftruncate(fd, 0) != 0) { close(fd); td_output_failed = 1; return NULL; }
  if(strchr(mode, 'a') && lseek(fd, 0, SEEK_END) < 0) { close(fd); td_output_failed = 1; return NULL; }
  FILE *result = fdopen(fd, mode); if(result == NULL) close(fd); return result;
}
int td_output_mkdir(const char *path, mode_t ignored) {
  (void)ignored; char leaf[256]; int parent = td_parent(path, leaf);
  if(parent < 0) { td_output_failed = 1; return -1; }
  if(mkdirat(parent, leaf, 0700) != 0) { close(parent); td_output_failed = 1; return -1; }
  int fd = openat(parent, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); close(parent);
  if(fd < 0) { td_output_failed = 1; return -1; }
  int result = td_remember(path, fd, 1); close(fd); return result;
}
/* Carving never deletes or renames output paths. An unlink/rename pathname check
 * cannot atomically exclude a same-user replacement. Preserve candidates, including
 * incomplete files, and retain the generated names instead. */
int td_output_unlink(const char *path) { (void)path; errno = EPERM; return -1; }
int td_output_rename(const char *old_path, const char *new_path) {
  (void)old_path; (void)new_path; errno = EPERM; return -1;
}
int td_before_read(void) {
  if(!td_source_unchanged() || !td_output_current()) { td_read_failed = 1; need_to_stop = 1; errno = EIO; return -1; }
  return 0;
}
int td_image_pread(void *buffer, unsigned int count, uint64_t offset) {
  if(td_before_read() != 0) return -1;
  if(offset >= (uint64_t)td_source.st_size) return 0;
  uint64_t available = (uint64_t)td_source.st_size - offset;
  if(count > available) count = (unsigned int)available;
  ssize_t result;
  do { result = pread(3, buffer, count, (off_t)offset); } while(result < 0 && errno == EINTR);
  td_record_read((int)result);
  return (int)result;
}
void td_record_read(int count) {
  if(count < 0) { td_read_failed = 1; return; }
  td_bytes_read += (unsigned)count;
  if(td_bytes_read >= td_next_progress) {
    printf("TERNDRIVE_RECOVERY_PROGRESS_V1 reads=%" PRIu64 "\n", td_bytes_read); fflush(stdout);
    td_next_progress = td_bytes_read + 16777216;
  }
}
void td_refused_source_write(void) { td_write_attempts++; td_read_failed = 1; need_to_stop = 1; }
void td_scan_finished(int completed, unsigned int files) { td_complete = completed; td_candidates = files; }

int main(int argc, char **argv) {
  struct statfs source_fs;
  if(argc != 2 || strcmp(argv[1], "--recover-image") != 0 || getuid() == 0 || geteuid() != getuid()
      || fcntl(3, F_GETFL) < 0 || (fcntl(3, F_GETFL) & O_ACCMODE) != O_RDONLY
      || fstat(3, &td_source) != 0 || !S_ISREG(td_source.st_mode) || td_source.st_size < 512
      || td_source.st_size > INT64_C(1099511627776) || fstatfs(3, &source_fs) != 0
      || fstat(4, &td_output) != 0 || !S_ISDIR(td_output.st_mode) || td_output.st_uid != getuid()
      || (td_output.st_mode & 0077) != 0 || fstatfs(4, &td_filesystem) != 0
      || memcmp(&source_fs.f_fsid, &td_filesystem.f_fsid, sizeof(fsid_t)) == 0
      || (td_filesystem.f_flags & MNT_RDONLY) || fchdir(4) != 0 || !td_output_current()) return 78;
  if(strcmp(td_filesystem.f_fstypename, "apfs") != 0 && strcmp(td_filesystem.f_fstypename, "hfs") != 0
      && strcmp(td_filesystem.f_fstypename, "exfat") != 0) return 78;
  umask(0077);
  struct rlimit file_limit = {UINT64_C(4294967295), UINT64_C(4294967295)};
  if(setrlimit(RLIMIT_FSIZE, &file_limit) != 0) return 78;
  char *fixed[] = {"terndrive-photorec", "/nolog", "/d", "recovered", "/cmd", "/dev/fd/3", "partition_none,search", NULL};
  printf("TERNDRIVE_RECOVERY_START_V1 bytes=%lld\n", (long long)td_source.st_size); fflush(stdout);
  int result = td_photorec_main(7, fixed);
  const int complete = result == 0 && td_complete && !need_to_stop && !td_read_failed && !td_output_failed && !td_write_attempts && td_source_unchanged();
  fprintf(stderr, "TERNDRIVE_RECOVERY_DIAGNOSTIC_V1 engine_completed=%d read_failed=%d output_failed=%d stopped=%d\n", td_complete, td_read_failed, td_output_failed, need_to_stop);
  printf("TERNDRIVE_RECOVERY_RESULT_V1 completed=%d candidates=%u source_write_attempts=%u reads=%" PRIu64 "\n", complete, td_candidates, td_write_attempts, td_bytes_read);
  fflush(stdout);
  for(size_t i = 0; i < td_created_count; i++) free(td_created[i].path);
  free(td_created);
  return complete ? 0 : (need_to_stop ? 130 : 74);
}
