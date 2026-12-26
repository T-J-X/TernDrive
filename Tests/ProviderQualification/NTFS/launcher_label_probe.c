/* Pure argument validation probe: no launch, mount, descriptor, or disk access. */
#include "../../../LocalSetup/NTFS/Launcher/ntfs-mount-label.h"

int main(int argc, char *argv[]) {
    char options[512];
    if (argc != 2 || !ntfs_mount_options(options, sizeof(options), 501, 20, argv[1])) return 2;
    if (!ntfs_mount_label_valid(argv[1])) return 3;
    char short_buffer[8];
    if (ntfs_mount_options(short_buffer, sizeof(short_buffer), 501, 20, argv[1])) return 4;
    if (ntfs_mount_options(options, sizeof(options), 0, 20, argv[1])) return 5;
    if (ntfs_mount_options(options, sizeof(options), 501, UINT32_MAX, argv[1])) return 6;
    char largest_label[97], largest_options[512];
    for (size_t index = 0; index < 32; index++)
        memcpy(largest_label + index * 3, "\xe7\x95\x8c", 3);
    largest_label[96] = '\0';
    if (!ntfs_mount_options(largest_options, sizeof(largest_options), UINT32_MAX - 1,
                            UINT32_MAX - 1, largest_label)) return 7;
    if (!strstr(largest_options, "volicon=" TERNDRIVE_NTFS_VOLUME_ICON_PATH ",volname=")) return 8;
    puts(options);
    return 0;
}
