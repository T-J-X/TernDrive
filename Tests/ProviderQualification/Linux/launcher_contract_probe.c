/* Pure contract/descriptor probe; no mount or privileged launcher entrypoint. */
#include <stdio.h>
#include <unistd.h>
#include "../../../LocalSetup/Linux/Launcher/linux-launch-contract.h"

int main(int argc, char *argv[])
{
    if (getuid() == 0 || geteuid() == 0) return 70;
    if (argc == 3 && !strcmp(argv[1], "--inspect-fd")) {
        uint32_t value;
        if (!td_linux_id(argv[2], &value) || value > INT32_MAX) return 3;
        int descriptor = (int)value;
        struct stat status;
        int flags = fcntl(descriptor, F_GETFL);
        if (flags < 0 || fstat(descriptor, &status)) return 3;
        return td_linux_descriptor_allowed(status.st_mode, flags) ? 0 : 2;
    }
    if (argc == 2 && !strcmp(argv[1], "--synthetic-descriptors")) {
        const mode_t types[] = {S_IFREG, S_IFDIR, S_IFLNK, S_IFIFO, S_IFSOCK, S_IFCHR, S_IFBLK, 0};
        const int modes[] = {O_RDONLY, O_WRONLY, O_RDWR, O_ACCMODE, -1};
        unsigned count = 0;
        for (size_t i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
            for (size_t j = 0; j < sizeof(modes) / sizeof(modes[0]); j++) {
                bool expected = i == 6 && j == 0;
                if (td_linux_descriptor_allowed(types[i] | 0600, modes[j]) != expected) return 1;
                count++;
            }
        }
        printf("%u\n", count);
        return 0;
    }
    struct td_linux_request request;
    if (!td_linux_request_parse(argc, argv, &request)) return 2;
    printf("%s %u %u %s\n", request.kind == TD_LINUX_EXT ? "ext" : "btrfs",
        (unsigned)request.owner, (unsigned)request.group, request.token);
    return 0;
}
