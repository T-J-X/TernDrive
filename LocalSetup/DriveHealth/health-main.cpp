/* SPDX-License-Identifier: MIT */
#include "health-bound-device.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOBSD.h>
#include <IOKit/storage/IOMedia.h>
#include <sys/stat.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <fcntl.h>
#include <unistd.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <climits>

static uint64_t expected_registry_id;
static io_service_t retained_media;

static bool number(io_service_t media, CFStringRef key, uint64_t *value) {
    CFTypeRef property = IORegistryEntryCreateCFProperty(media, key, kCFAllocatorDefault, 0);
    int64_t result = -1;
    bool valid = property && CFGetTypeID(property) == CFNumberGetTypeID() &&
        CFNumberGetValue((CFNumberRef)property, kCFNumberSInt64Type, &result) && result >= 0;
    if (property) CFRelease(property);
    if (valid) *value = (uint64_t)result;
    return valid;
}

io_service_t td_health_media(void) {
    if (!expected_registry_id) return IO_OBJECT_NULL;
    struct stat descriptor;
    int flags = fcntl(3, F_GETFL);
    uint64_t blocks = 0, size = 0, major_number = 0, minor_number = 0, registry = 0;
    uint32_t sector = 0;
    if (flags < 0 || (flags & O_ACCMODE) != O_RDONLY || fstat(3, &descriptor) ||
        !S_ISBLK(descriptor.st_mode) || ioctl(3, DKIOCGETBLOCKSIZE, &sector) ||
        sector < 512 || sector > 65536 || (sector & (sector - 1)) ||
        ioctl(3, DKIOCGETBLOCKCOUNT, &blocks) || !blocks || blocks > INT64_MAX / sector)
        return IO_OBJECT_NULL;
    /* Public matching API matches only a registered, active service, not a reused BSD name. */
    CFMutableDictionaryRef matching = IORegistryEntryIDMatching(expected_registry_id);
    if (!matching) return IO_OBJECT_NULL;
    io_service_t media = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (!media) return IO_OBJECT_NULL;
    CFTypeRef whole = IORegistryEntryCreateCFProperty(media, CFSTR(kIOMediaWholeKey), kCFAllocatorDefault, 0);
    bool valid = IOObjectConformsTo(media, kIOMediaClass) && whole == kCFBooleanTrue &&
        IORegistryEntryGetRegistryEntryID(media, &registry) == KERN_SUCCESS && registry == expected_registry_id &&
        number(media, CFSTR(kIOBSDMajorKey), &major_number) &&
        number(media, CFSTR(kIOBSDMinorKey), &minor_number) &&
        number(media, CFSTR(kIOMediaSizeKey), &size) && size == blocks * sector &&
        major_number == (unsigned)major(descriptor.st_rdev) &&
        minor_number == (unsigned)minor(descriptor.st_rdev) &&
        (!retained_media || IOObjectIsEqualTo(media, retained_media));
    if (whole) CFRelease(whole);
    if (!valid) { IOObjectRelease(media); return IO_OBJECT_NULL; }
    return media;
}

bool td_health_bound(void) {
    io_service_t current = td_health_media();
    if (!current) return false;
    IOObjectRelease(current);
    return true;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--self-check")) {
        puts("TERNDRIVE_HEALTH_V1 smartmontools=7.5 readonly=1 fd=3 whole=1 registry-bound=1");
        return 0;
    }
    if (argc != 3 || strcmp(argv[1], "inspect") || !td_health_registry_id(argv[2], &expected_registry_id))
        return 64;
    if (getuid() != 0 || geteuid() != 0 || getgid() != getegid()) return 77;
    struct rlimit core = {0, 0};
    if (setrlimit(RLIMIT_CORE, &core) || chdir("/")) return 77;
    umask(077);
    int limit = getdtablesize();
    for (int fd = 4; fd < limit; fd++) close(fd);
    unsetenv("POSIXLY_CORRECT");
    unsetenv("SMARTCTL_DEBUG");
    retained_media = td_health_media();
    if (!retained_media) { fputs("TERNDRIVE_HEALTH_BOUNDARY_REFUSED_V1\n", stderr); return 77; }
    /* No caller-controlled path, option, command, database, or device type reaches upstream. */
    char program[] = "terndrive-health-readonly", json[] = "--json=c", info[] = "--info";
    char health[] = "--health", attributes[] = "--attributes", device[] = "terndrive-bound-media";
    char *fixed[] = {program, json, info, health, attributes, device, nullptr};
    int result = td_health_smartctl_main(6, fixed);
    bool still_bound = td_health_bound();
    IOObjectRelease(retained_media);
    retained_media = IO_OBJECT_NULL;
    if (!still_bound) { fputs("TERNDRIVE_HEALTH_IDENTITY_CHANGED_V1\n", stderr); return 77; }
    return result;
}
