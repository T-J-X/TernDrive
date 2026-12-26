/* Qualification-only read-only diagnostics. Never returns writable admission. */
#include "ntfs-existing-admission.h"
static const char *root_txf(ntfs_volume *v) {
    ntfs_inode *root=ntfs_inode_open(v,FILE_root);
    if(!root) return "unknown";
    errno=0;
    ntfs_attr *a=ntfs_attr_open(root,AT_LOGGED_UTILITY_STREAM,TXF_DATA,9);
    const char *state=a?(NAttrNonResident(a)?"nonresident":"resident"):(errno==ENOENT?"absent":"unknown");
    if(a) ntfs_attr_close(a);
    if(ntfs_inode_close(root)) return "unknown";
    return state;
}
static s64 log_size(ntfs_volume *v) {
    ntfs_inode *inode=ntfs_inode_open(v,FILE_LogFile);
    if(!inode) return -1;
    ntfs_attr *a=ntfs_attr_open(inode,AT_DATA,AT_UNNAMED,0);
    s64 size=a?a->data_size:-1;
    if(a) ntfs_attr_close(a);
    if(ntfs_inode_close(inode)) return -1;
    return size;
}
int main(int argc,char **argv) {
    (void)argv;
    (void)terndrive_existing_admission; /* Diagnostics never invoke RW admission. */
    struct input in={.fd=-1,.source_fd=3,.source_access=O_RDONLY};
    if(argc!=1 || !getuid() || getuid()!=geteuid() || fstat(3,&in.identity) ||
       !S_ISREG(in.identity.st_mode) || !valid_identity(&in.identity,&in.identity) ||
       (fcntl(3,F_GETFL)&O_ACCMODE)!=O_RDONLY) return 2;
    in.size=in.identity.st_size;
    struct ntfs_device *dev=ntfs_device_alloc("owned-readonly-diagnostics",0,&operations,&in);
    if(!dev) return 3;
    ntfs_volume *v=ntfs_device_mount(dev,NTFS_MNT_RDONLY|NTFS_MNT_FORENSIC);
    if(!v) { ntfs_device_free(dev); return 3; }
    NVolClearCaseSensitive(v);
    const char *hiber=inspect_hibernation(v),*log=inspect_logfile(v),*txf=root_txf(v);
    struct tg_scan scan={.volume=v,.reason="not-scanned"};
    clock_gettime(CLOCK_MONOTONIC,&scan.started);
    int inventory=tg_inventory(&scan);
    printf("{\"volumeFlags\":%u,\"hibernation\":\"%s\",\"logfile\":\"%s\",\"logfileBytes\":%lld,\"rootTXF\":\"%s\",\"inventoryResult\":%d,\"inventoryReason\":\"%s\",\"records\":%llu,\"attributes\":%llu,\"writeAttempts\":%u,\"writableAdmission\":false}\n",le16_to_cpu(v->flags),hiber,log,(long long)log_size(v),txf,inventory,scan.reason,(unsigned long long)scan.records,(unsigned long long)scan.attributes,in.write_attempts);
    free(scan.allocation);free(scan.claimed);free(scan.mft_bits);free(scan.record_info);
    int closed=ntfs_umount(v,FALSE);
    return closed || in.write_attempts ? 4:0;
}
