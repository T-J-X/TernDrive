/* Read-only mount snapshot, compiled with the harness-owned mountpoint. */
#include <sys/mount.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#ifndef OWNED_MOUNT
#error harness-owned mount required
#endif
int main(void)
{
    struct statfs s;
    if (!getuid() || statfs(OWNED_MOUNT, &s) ||
        strcmp(s.f_mntonname, OWNED_MOUNT) || strcmp(s.f_fstypename, "macfuse") ||
        strcmp(s.f_mntfromname, "/dev/fd/3") || s.f_owner != getuid() ||
        (s.f_flags & (MNT_RDONLY | MNT_NOSUID | MNT_NODEV | MNT_NOEXEC)) !=
            (MNT_RDONLY | MNT_NOSUID | MNT_NODEV | MNT_NOEXEC)) return 2;
    printf("{\"filesystemID\":[%d,%d],\"ownerUID\":%u,\"flags\":%u}\n",
        s.f_fsid.val[0], s.f_fsid.val[1], s.f_owner, s.f_flags);
    return 0;
}
