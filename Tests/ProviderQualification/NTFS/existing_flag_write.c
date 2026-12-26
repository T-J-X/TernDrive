/* Only a harness-created ordinary regular image; exercises the real libntfs
 * flag writer after the same immutable admission as the worker. No FUSE mount. */
#include "ntfs-existing-admission.h"
int main(int argc,char **argv)
{
    (void)argv;
    struct stat held;
    if(argc!=1 || !getuid() || getuid()!=geteuid() || fstat(3,&held) ||
        !S_ISREG(held.st_mode) || held.st_uid!=getuid() || held.st_nlink!=1 ||
        held.st_size!=64*1024*1024 || (fcntl(3,F_GETFL)&O_ACCMODE)!=O_RDWR) return 2;
    const char *reason=NULL; unsigned writes=0;
    if(!terndrive_existing_admission(&reason,&writes) || writes) return 3;
    ntfs_volume *v=ntfs_mount("/dev/fd/3",0);
    if(!v || NVolReadOnly(v)) return 4;
    le16 policy=v->flags & VOLUME_SHORT_NAMES_DISABLED;
    int ok=!ntfs_volume_write_flags(v,VOLUME_IS_DIRTY) &&
        v->flags==(policy|VOLUME_IS_DIRTY) &&
        !ntfs_volume_write_flags(v,const_cpu_to_le16(0)) && v->flags==policy;
    int closed=ntfs_umount(v,FALSE);
    printf("{\"admittedWithoutWrites\":true,\"policyFlag\":%u,\"preservedWhenCallerOmitsPolicy\":%s,\"normalClose\":%s}\n",
        le16_to_cpu(policy),ok?"true":"false",closed?"false":"true");
    return ok && !closed ? 0:5;
}
