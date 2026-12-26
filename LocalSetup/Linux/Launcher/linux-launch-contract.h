#ifndef TERNDRIVE_LINUX_LAUNCH_CONTRACT_H
#define TERNDRIVE_LINUX_LAUNCH_CONTRACT_H

#include <sys/stat.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define TD_LINUX_TARGET_FD 3
#define TD_LINUX_TOKEN_LENGTH 32
#define TD_LINUX_NAMESPACE "/Volumes/TernDrive"
#define TD_LINUX_EXT_WORKER "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/bin/terndrive-ext-ro"
#define TD_LINUX_BTRFS_WORKER "/Library/Application Support/TernDrive/Providers/linux-ro-local1/btrfs/bin/terndrive-btrfs-ro"

enum td_linux_kind { TD_LINUX_EXT, TD_LINUX_BTRFS };

struct td_linux_request {
    enum td_linux_kind kind;
    uid_t owner;
    gid_t group;
    const char *token;
};

static inline bool td_linux_id(const char *text, uint32_t *result)
{
    if (!text || !*text || strlen(text) > 10) return false;
    uint64_t value = 0;
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (*p < '0' || *p > '9') return false;
        value = value * 10 + (uint64_t)(*p - '0');
    }
    /* (uid_t)-1 and (gid_t)-1 have special meaning to credential APIs. */
    if (value >= UINT32_MAX) return false;
    *result = (uint32_t)value;
    return true;
}

static inline bool td_linux_request_parse(int argc, char *const argv[],
                                           struct td_linux_request *request)
{
    if (!request || !argv || argc != 6) return false;
    for (int i = 1; i < argc; i++) if (!argv[i]) return false;
    if (strcmp(argv[1], "mount-readonly")) return false;
    enum td_linux_kind kind;
    if (!strcmp(argv[2], "ext")) kind = TD_LINUX_EXT;
    else if (!strcmp(argv[2], "btrfs")) kind = TD_LINUX_BTRFS;
    else return false;
    uint32_t owner, group;
    if (!td_linux_id(argv[3], &owner) || !owner ||
        !td_linux_id(argv[4], &group)) return false;
    if (strlen(argv[5]) != TD_LINUX_TOKEN_LENGTH) return false;
    for (size_t i = 0; i < TD_LINUX_TOKEN_LENGTH; i++) {
        char c = argv[5][i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
    }
    *request = (struct td_linux_request){kind, (uid_t)owner, (gid_t)group, argv[5]};
    return true;
}

static inline bool td_linux_descriptor_allowed(mode_t mode, int flags)
{
    /* Production has no raw-character, regular-file or runtime test escape hatch.
     * S_IFBLK alone is not disk identity: that proof belongs to the helper. */
    return flags >= 0 && (flags & O_ACCMODE) == O_RDONLY &&
        S_ISBLK(mode);
}

#endif
