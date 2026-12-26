/* Compile against the patched candidate's header and exact macFUSE library. */
#define FUSE_USE_VERSION 26
#include "ntfs-macfuse-volicon.h"
#include <assert.h>
#include <stdio.h>

static int unrelated;
static int count_unrelated(void *data, const char *arg, int key,
                           struct fuse_args *outargs)
{
    (void)data; (void)arg; (void)key; (void)outargs;
    unrelated++;
    return 0;
}

static void check(const char *input, const char *expected, int valid)
{
    struct fuse_args arguments = FUSE_ARGS_INIT(0, NULL);
    struct ntfs_macos_icon_option result = { NULL };
    const struct fuse_opt options[] = {
        { "volicon=%s", offsetof(struct ntfs_macos_icon_option, path), 0 },
        FUSE_OPT_END
    };
    assert(fuse_opt_add_arg(&arguments, "fixture") == 0);
    int status = ntfs_macos_add_volume_icon(&arguments, input);
    assert((status == 0) == valid);
    if (valid && expected) {
        assert(arguments.argc == 3);
        assert(!strcmp(arguments.argv[1], "-o"));
        unrelated = 0;
        assert(fuse_opt_parse(&arguments, &result, options, count_unrelated) == 0);
        assert(result.path && !strcmp(result.path, expected));
        assert(unrelated == 0);
    } else {
        assert(arguments.argc == 1);
    }
    free(result.path);
    fuse_opt_free_args(&arguments);
}

int main(void)
{
    check("rw,native_xattr,streams_interface=openxattr,volname=NTFS", NULL, 1);
    check("rw,volicon=/Library/Application Support/TernDrive/NTFS.icns,nosuid,allow_other,modules=iconv",
          "/Library/Application Support/TernDrive/NTFS.icns", 1);
    check("volicon=/tmp/NTFS 媒体.icns", "/tmp/NTFS 媒体.icns", 1);
    check("volicon=/tmp/icon\\,debug.icns,allow_other", "/tmp/icon,debug.icns", 1);
    check("volicon=/tmp/icon\\\\name.icns", "/tmp/icon\\name.icns", 1);
    check("volname=volicon=/tmp/icon.icns,xvolicon=/tmp/icon.icns,iconpath=/tmp/icon.icns", NULL, 1);
    check("volicon=/tmp/first.icns,volicon=/tmp/last.icns", NULL, 0);
    check("volicon", NULL, 0);
    check("volicon=", NULL, 0);
    char input[sizeof("volicon=") + PATH_MAX];
    memcpy(input, "volicon=", sizeof("volicon=") - 1);
    memset(input + sizeof("volicon=") - 1, 'a', PATH_MAX);
    input[sizeof(input) - 1] = '\0';
    check(input, NULL, 0);
    input[sizeof(input) - 2] = '\0';
    check(input, input + sizeof("volicon=") - 1, 1);
    puts("11 volume-icon forwarding cases passed");
    return 0;
}
