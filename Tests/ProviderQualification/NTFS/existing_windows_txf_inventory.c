/* Qualification-only bounded metadata inventory. No writable admission. */
#include "ntfs-existing-admission.h"
#include <CommonCrypto/CommonDigest.h>

static void hex(const unsigned char *p, size_t count)
{ for(size_t i=0;i<count;i++) printf("%02x",p[i]); }
/* Exact original fixture metadata records, established by the complete name
 * and directory inventory. This is data capture, never admission by record ID. */
static int capture_metadata_stream(ntfs_volume *v, uint64_t record, const unsigned char *a)
{
    ntfs_inode *inode=ntfs_inode_open(v,record); if(!inode) return -1;
    ntfs_attr *attribute=ntfs_attr_open(inode,AT_DATA,
        a[9]?(ntfschar*)(a+tg_u16(a+10)):AT_UNNAMED,a[9]);
    int result=-1; unsigned char *data=NULL;
    if(!attribute || attribute->data_size<0 || attribute->data_size>4*1024*1024) goto done;
    size_t size=(size_t)attribute->data_size;
    data=malloc(size?size:1); if(!data) goto done;
    if(size && ntfs_attr_pread(attribute,0,size,data)!=(s64)size) goto done;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(data,(CC_LONG)size,digest);
    printf(",\"streamSHA256\":\"");hex(digest,sizeof(digest));
    printf("\",\"prefixBytes\":%zu,\"prefixHex\":\"",size<4096?size:4096);
    hex(data,size<4096?size:4096);printf("\""); result=0;
done:
    free(data);if(attribute) ntfs_attr_close(attribute);
    if(ntfs_inode_close(inode)) result=-1;
    return result;
}
struct listing { struct tg_scan budget; uint64_t directory; unsigned entries; int first; };
static int entry(void *opaque, const ntfschar *name, int length, int name_type,
    s64 position, MFT_REF reference, unsigned type)
{
    (void)position;
    struct listing *s=opaque;
    if(length<1 || length>255 || ++s->entries>4096 || tg_budget(&s->budget)) return -1;
    printf("%s{\"parentRecord\":%llu,\"reference\":%llu,\"nameType\":%d,\"type\":%u,\"nameUTF16Hex\":\"",
        s->first?"":",",(unsigned long long)s->directory,(unsigned long long)reference,name_type,type);
    hex((const unsigned char*)name,(size_t)length*2); printf("\"}"); s->first=0; return 0;
}
int main(int argc, char **argv)
{
    (void)argv; (void)terndrive_existing_admission;
    struct input in={.fd=-1,.source_fd=3,.source_access=O_RDONLY};
    if(argc!=1 || !getuid() || getuid()!=geteuid() || fstat(3,&in.identity) ||
       !S_ISREG(in.identity.st_mode) || !valid_identity(&in.identity,&in.identity) ||
       (fcntl(3,F_GETFL)&O_ACCMODE)!=O_RDONLY) return 2;
    in.size=in.identity.st_size;
    struct ntfs_device *dev=ntfs_device_alloc("owned-txf-metadata-inventory",0,&operations,&in);
    if(!dev) return 3;
    ntfs_volume *v=ntfs_device_mount(dev,NTFS_MNT_RDONLY|NTFS_MNT_FORENSIC);
    if(!v) { ntfs_device_free(dev); return 3; }
    int result=4; unsigned char *bits=NULL; uint64_t directories[256]; unsigned dir_count=0;
    struct listing listing={.budget={.volume=v},.first=1}; clock_gettime(CLOCK_MONOTONIC,&listing.budget.started);
    if(v->mft_record_size!=1024 || !v->mft_na || !v->mftbmp_na ||
       v->mft_na->data_size<=0 || v->mft_na->data_size!=v->mft_na->initialized_size ||
       v->mft_na->data_size%1024 || v->mft_na->data_size/1024>4096 ||
       v->mftbmp_na->data_size<=0 || v->mftbmp_na->data_size>TG_MAX_RECORDS/8) goto done;
    uint64_t slots=v->mft_na->data_size/1024; s64 bitmap=v->mftbmp_na->data_size;
    if((uint64_t)bitmap<(slots+7)/8 || !(bits=malloc(bitmap)) || ntfs_attr_pread(v->mftbmp_na,0,bitmap,bits)!=bitmap) goto done;
    printf("{\"recordSlots\":%llu,\"records\":[",(unsigned long long)slots);
    int first=1; unsigned attributes=0;
    for(uint64_t i=0;i<slots;i++) {
        if(tg_budget(&listing.budget)) goto done;
        if(!tg_bit(bits,i)) continue;
        unsigned char r[1024]; if(ntfs_mft_record_read(v,i,(MFT_RECORD*)r)) goto done;
        size_t used=tg_u32(r+24),cursor=tg_u16(r+20);
        if(memcmp(r,"FILE",4) || used<52 || used>1024 || cursor<48 || cursor%8 || cursor>used-4) goto done;
        printf("%s{\"number\":%llu,\"sequence\":%u,\"flags\":%u,\"baseReference\":%llu,\"attributes\":[",
            first?"":",",(unsigned long long)i,tg_u16(r+16),tg_u16(r+22),(unsigned long long)tg_u64(r+32)); first=0;
        int attr_first=1;
        while(cursor<=used-4 && tg_u32(r+cursor)!=0xffffffffU) {
            const unsigned char *a=r+cursor; uint32_t type=tg_u32(a);
            if(used-cursor<24 || a[8]>1 || ++attributes>16384) goto done;
            size_t length=tg_u32(a+4),minimum=a[8]?64:24,name=tg_u16(a+10),size=0;
            if(length<minimum || length%8 || length>used-cursor ||
               (a[9] && (name<minimum || name>length || (size_t)a[9]*2>length-name))) goto done;
            const unsigned char *value=NULL;
            if(!a[8]) {
                size=tg_u32(a+16); size_t offset=tg_u16(a+20);
                if(offset<minimum || offset>length || size>length-offset) goto done;
                value=a+offset;
            }
            printf("%s{\"type\":%u,\"resident\":%s,\"flags\":%u,\"nameUTF16Hex\":\"",attr_first?"":",",type,a[8]?"false":"true",tg_u16(a+12)); attr_first=0;
            if(a[9]) hex(a+name,(size_t)a[9]*2);
            printf("\",\"size\":%llu",(unsigned long long)(value?size:tg_u64(a+48)));
            if(type==0x30 && value && size>=66 && 66U+2U*value[64]<=size) {
                printf(",\"parentReference\":%llu,\"filenameUTF16Hex\":\"",(unsigned long long)tg_u64(value));
                hex(value+66,(size_t)value[64]*2); printf("\"");
            }
            if(type==0x100 && value) { printf(",\"residentValueHex\":\"");hex(value,size);printf("\""); }
            if(type==0x80 && i>=32 && i<=35 && capture_metadata_stream(v,i,a)) goto done;
            printf("}"); cursor+=length;
        }
        if(cursor>used-4 || tg_u32(r+cursor)!=0xffffffffU) goto done;
        printf("]}");
        if((tg_u16(r+22)&2) && !tg_u64(r+32)) { if(dir_count>=256) goto done;directories[dir_count++]=i; }
    }
    printf("],\"directoryEntries\":[");
    for(unsigned i=0;i<dir_count;i++) {
        ntfs_inode *dir=ntfs_inode_open(v,directories[i]); if(!dir) goto done;
        listing.directory=directories[i]; s64 position=0;
        int listed=ntfs_readdir(dir,&position,&listing,entry),closed=ntfs_inode_close(dir);
        if(listed || closed) goto done;
    }
    printf("],\"writeAttempts\":%u,\"writableAdmission\":false}\n",in.write_attempts); result=0;
done:
    free(bits); if(ntfs_umount(v,FALSE) || in.write_attempts) result=4;
    return result;
}
