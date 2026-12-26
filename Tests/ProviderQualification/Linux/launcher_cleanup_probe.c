/* Exercises exact-inode, empty-only cleanup in a private ordinary-user folder.
 * Only the geteuid observation is substituted. The production entrypoint is
 * never called; real filesystem permissions and unlinkat semantics still apply. */
#include <unistd.h>
static uid_t fixture_effective_uid;
static uid_t fixture_geteuid(void) { return fixture_effective_uid; }
#define geteuid fixture_geteuid
#define main unused_launcher_entrypoint
#include "../../../LocalSetup/Linux/Launcher/linux-worker-launcher.c"
#undef main
#undef geteuid

static void check(bool condition, const char *message)
{
    if (!condition) { fprintf(stderr, "cleanup fixture failed: %s\n", message); exit(1); }
}

static void create_token(int parent)
{
    check(mkdirat(parent, "token", 0700) == 0, "mkdir token");
    struct stat status;
    check(fstatat(parent, "token", &status, AT_SYMLINK_NOFOLLOW) == 0, "stat token");
    cleanup = (struct td_cleanup){parent, "token", status.st_dev, status.st_ino, true};
}

int main(void)
{
    if (getuid() == 0 || geteuid() == 0) return 70;
    char path[] = "/tmp/terndrive-linux-launcher-cleanup.XXXXXXXX";
    check(mkdtemp(path) != NULL, "private fixture creation");
    int parent = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    check(parent >= 0, "open private fixture");
    fixture_effective_uid = 0;

    create_token(parent);
    check(cleanup_new_empty_mountpoint(), "own empty token removed");
    check(faccessat(parent, "token", F_OK, AT_EACCESS) == -1 && errno == ENOENT, "token absent");

    create_token(parent);
    int child = openat(parent, "token/kept", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    check(child >= 0 && close(child) == 0, "owned child creation");
    check(!cleanup_new_empty_mountpoint(), "nonempty token refused");
    check(unlinkat(parent, "token/kept", 0) == 0 && cleanup_new_empty_mountpoint(), "nonrecursive fixture cleanup");

    create_token(parent);
    check(renameat(parent, "token", parent, "original") == 0, "preserve original inode");
    check(mkdirat(parent, "token", 0700) == 0, "replacement creation");
    check(!cleanup_new_empty_mountpoint(), "replacement inode refused");
    check(unlinkat(parent, "token", AT_REMOVEDIR) == 0, "replacement cleanup");
    check(symlinkat("original", parent, "token") == 0, "symlink replacement creation");
    check(!cleanup_new_empty_mountpoint(), "symlink refused");
    check(unlinkat(parent, "token", 0) == 0, "symlink fixture cleanup");
    check(renameat(parent, "original", parent, "token") == 0, "restore owned token");
    fixture_effective_uid = getuid();
    check(!cleanup_new_empty_mountpoint(), "post-drop cleanup left to helper");
    fixture_effective_uid = 0;
    cleanup.device++;
    check(!cleanup_new_empty_mountpoint(), "replacement device refused");
    cleanup.device--;
    int saved_parent = cleanup.space;
    cleanup.space = -1;
    check(!cleanup_new_empty_mountpoint(), "lost parent anchor refused");
    cleanup.space = saved_parent;
    check(cleanup_new_empty_mountpoint(), "original empty token cleanup");
    cleanup.anchored = false;
    check(cleanup_new_empty_mountpoint(), "no created token is a no-op");

    check(close(parent) == 0 && rmdir(path) == 0, "private fixture removed");
    puts("9");
    return 0;
}
