/* Closed, non-setuid launcher, entered by the authenticated root helper only.
 * The helper admits and pins a read-only device and validates the complete
 * protected provider payload. Filesystem parsers load after permanent UID drop.
 * No shell, source pathname, caller mountpoint, flags, or executable is accepted. */
#include <sys/acl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "launch-contract.h"

struct td_cleanup {
    int space;
    const char *token;
    dev_t device;
    ino_t inode;
    bool anchored;
};
static struct td_cleanup cleanup = {.space = -1};

static bool cleanup_new_empty_mountpoint(void)
{
    if (!cleanup.anchored) return true;
    if (geteuid() != 0 || cleanup.space < 0) return false;
    struct stat current;
    if (fstatat(cleanup.space, cleanup.token, &current, AT_SYMLINK_NOFOLLOW) ||
        !S_ISDIR(current.st_mode) || current.st_dev != cleanup.device ||
        current.st_ino != cleanup.inode) return false;
    /* rmdir semantics refuse files, symlinks, nonempty directories and mounts.
     * Parent ownership prevents the unprivileged owner replacing this entry. */
    return unlinkat(cleanup.space, cleanup.token, AT_REMOVEDIR) == 0;
}

static _Noreturn void fail(const char *message)
{
    int saved = errno;
    bool cleaned = cleanup_new_empty_mountpoint();
    fprintf(stderr, "TernDrive BitLocker launcher: %s (errno=%d)%s\n", message, saved,
        cleaned ? "" : "; helper mountpoint reconciliation required");
    exit(1);
}

static void protected_directory(int descriptor)
{
    struct stat status;
    filesec_t security = filesec_init();
    if (!security || fstatx_np(descriptor, &status, security))
        fail("cannot inspect namespace security");
    if (!S_ISDIR(status.st_mode) || status.st_uid != 0 ||
        (status.st_mode & (S_IWGRP | S_IWOTH)))
        fail("mount namespace is not root controlled");
    int has_acl = 0;
    if (filesec_query_property(security, FILESEC_ACL, &has_acl))
        fail("cannot query namespace ACL");
    if (!has_acl) { filesec_free(security); return; }
    acl_t acl = NULL;
    if (filesec_get_property(security, FILESEC_ACL, &acl) || !acl)
        fail("cannot inspect namespace ACL");
    filesec_free(security);
    acl_entry_t entry;
    unsigned count = 0;
    errno = 0;
    int result = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry);
    while (result == 0) {
        acl_tag_t tag;
        if (++count > 128 || acl_get_tag_type(entry, &tag) || tag != ACL_EXTENDED_DENY)
            fail("namespace ACL grants unqualified access");
        errno = 0;
        result = acl_get_entry(acl, ACL_NEXT_ENTRY, &entry);
    }
    /* The Darwin ACL API returns -1/EINVAL at the end, including an empty ACL. */
    if (result != -1 || errno != EINVAL) fail("namespace ACL enumeration failed");
    if (acl_free(acl)) fail("cannot release namespace ACL");
}

static int mount_parent(void)
{
    int descriptor = open("/Volumes", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (descriptor < 0) fail("cannot open mount parent");
    protected_directory(descriptor);
    return descriptor;
}

static void close_extra_descriptors(void)
{
    DIR *directory = opendir("/dev/fd");
    if (!directory) fail("cannot enumerate inherited descriptors");
    int enumeration = dirfd(directory);
    if (enumeration < 0) fail("cannot inspect descriptor enumeration");
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(directory);
        if (!entry) {
            if (errno) fail("inherited descriptor enumeration failed");
            break;
        }
        char *end = NULL;
        errno = 0;
        long value = strtol(entry->d_name, &end, 10);
        if (!errno && end != entry->d_name && !*end && value > TD_BDE_SECRET_FD &&
            value <= INT_MAX && value != enumeration && close((int)value))
            fail("cannot close inherited descriptor");
    }
    if (closedir(directory)) fail("cannot close descriptor enumeration");
    cleanup.space = -1;
}

int main(int argc, char *argv[])
{
    if (argc == 2 && !strcmp(argv[1], "--self-check")) {
        int volumes = mount_parent();
        int space = openat(volumes, "TernDrive", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (space < 0 && errno != ENOENT) fail("cannot inspect fixed namespace");
        if (space >= 0) {
            protected_directory(space);
            if (close(space)) fail("cannot close fixed namespace");
        }
        if (close(volumes)) fail("cannot close mount parent");
        puts("TernDrive BitLocker read-only launcher 1; namespace inspected; no mutation performed");
        return 0;
    }

    struct td_bde_request request;
    if (!td_bde_request_parse(argc, argv, &request))
        fail("requires mount-readonly UID GID TOKEN32lowerhex");
    if (getuid() != 0 || geteuid() != 0)
        fail("requires authenticated root-helper launch");

    struct stat target;
    int flags = fcntl(TD_BDE_TARGET_FD, F_GETFL);
    if (fstat(TD_BDE_TARGET_FD, &target) ||
        !td_bde_descriptor_allowed(target.st_mode, flags))
        fail("missing admitted read-only block descriptor 3");
    /* The helper proves attachment, protection, geometry and mount exclusion.
     * Never reopen /dev/fd/3: Darwin would recheck device-node permissions. */
    if (fcntl(TD_BDE_TARGET_FD, F_SETFD, 0)) fail("cannot preserve admitted descriptor");
    struct stat secret;
    int secret_flags = fcntl(TD_BDE_SECRET_FD, F_GETFL);
    if (fstat(TD_BDE_SECRET_FD, &secret) || !S_ISFIFO(secret.st_mode) ||
        secret_flags < 0 || (secret_flags & O_ACCMODE) != O_RDONLY ||
        fcntl(TD_BDE_SECRET_FD, F_SETFD, 0)) fail("missing transient secret pipe 4");
    const struct rlimit no_core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &no_core)) fail("cannot disable core dumps");
    if (chdir("/")) fail("cannot discard inherited working directory");
    umask(077);

    int volumes = mount_parent();
    bool created_space = mkdirat(volumes, "TernDrive", 0755) == 0;
    if (!created_space && errno != EEXIST) fail("cannot create fixed namespace");
    int space = openat(volumes, "TernDrive", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (space < 0) fail("cannot anchor fixed namespace");
    protected_directory(space);
    if (created_space && fchmod(space, 0755)) fail("cannot set fixed namespace traversal");
    /* A token is one-use, including when a previous launch failed. */
    if (mkdirat(space, request.token, 0700)) fail("mount token exists or creation failed");
    struct stat created;
    if (fstatat(space, request.token, &created, AT_SYMLINK_NOFOLLOW) || !S_ISDIR(created.st_mode))
        fail("cannot bind new mountpoint identity; helper reconciliation required");
    cleanup = (struct td_cleanup){space, request.token, created.st_dev, created.st_ino, true};
    int mountpoint = openat(space, request.token, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (mountpoint < 0) fail("cannot anchor new mountpoint");
    protected_directory(mountpoint);
    struct stat anchored;
    if (fstat(mountpoint, &anchored) || anchored.st_dev != created.st_dev ||
        anchored.st_ino != created.st_ino) fail("new mountpoint identity changed");
    if (fchown(mountpoint, request.owner, request.group) || fchmod(mountpoint, 0700))
        fail("cannot assign mount ownership");

    char path[sizeof(TD_BDE_NAMESPACE "/") + TD_BDE_TOKEN_LENGTH];
    int length = snprintf(path, sizeof(path), TD_BDE_NAMESPACE "/%s", request.token);
    if (length < 0 || (size_t)length >= sizeof(path)) fail("mount path overflow");
    /* Darwin represents even an empty group list with group 0. Retain exactly
     * the requested primary group and opt out of memberd supplementary groups. */
    if (setgroups(1, &request.group) || setgid(request.group) || setuid(request.owner) ||
        getuid() != request.owner || geteuid() != request.owner ||
        getgid() != request.group || getegid() != request.group)
        fail("cannot permanently drop execution privileges");
    gid_t groups[2];
    if (getgroups(2, groups) != 1 || groups[0] != request.group)
        fail("unexpected supplementary group membership");
    /* From here the helper owns empty-mountpoint cleanup, including exec failure.
     * Only standard I/O, admitted FD 3 and secret pipe FD 4 survive into the foreground worker. */
    close_extra_descriptors();
    char *const environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", "TMPDIR=/tmp", NULL};
    char *const args[] = {TD_BDE_WORKER, "--source-fd=3", "--secret-fd=4", path, NULL};
    execve(TD_BDE_WORKER, args, environment);
    fail("fixed read-only worker exec failed");
}
