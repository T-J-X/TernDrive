/* SPDX-License-Identifier: MIT
 * Capability-backed libbde adapter. No source paths, source writes or secret logging.
 */
#include "bde-source.h"
#include "bdetools_libbde.h"
#include "bdetools_libbfio.h"
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/mman.h>
#include <poll.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>

#if defined(HAVE_DEBUG_OUTPUT) || defined(HAVE_VERBOSE_OUTPUT)
#error Secret-bearing library builds must disable debug and verbose output
#endif
#if !defined(LIBBDE_HAVE_BFIO)
extern int libbde_volume_open_file_io_handle(libbde_volume_t *, libbfio_handle_t *, int, libbde_error_t **);
#endif

struct td_bde_source {
    int fd;
    int open;
    uint64_t bytes;
    uint64_t position;
    uint64_t plaintext_bytes;
    libbfio_handle_t *io;
    libbde_volume_t *volume;
};

static int failure_exit_code;
int td_bde_failure_exit_code(void) { return failure_exit_code; }

static void wipe(void *value,size_t count) {
    volatile unsigned char *p=value;
    while(count--) *p++=0;
}

static int bde_io_open(intptr_t *value, int flags, libcerror_error_t **error) {
    (void)error;
    struct td_bde_source *source=(void *)value;
    if(flags!=LIBBFIO_OPEN_READ || source->fd<0 || source->open) return -1;
    source->open=1;
    return 1;
}
static int bde_io_close(intptr_t *value, libcerror_error_t **error) {
    (void)error;
    ((struct td_bde_source *)value)->open=0;
    return 0;
}
static ssize_t bde_io_read(intptr_t *value, uint8_t *buffer, size_t count, libcerror_error_t **error) {
    (void)error;
    struct td_bde_source *source=(void *)value;
    if(!source->open || count>16*1024*1024 || source->position>source->bytes ||
       count>source->bytes-source->position) { errno=EIO; return -1; }
    size_t done=0;
    while(done<count) {
        ssize_t n=pread(source->fd,buffer+done,count-done,(off_t)(source->position+done));
        if(n<0 && errno==EINTR) continue;
        if(n<=0) { errno=EIO; return -1; }
        done+=(size_t)n;
    }
    source->position+=done;
    return (ssize_t)done;
}
static ssize_t bde_io_write(intptr_t *value, const uint8_t *buffer, size_t count, libcerror_error_t **error) {
    (void)value; (void)buffer; (void)count; (void)error;
    errno=EROFS;
    return -1;
}
static off64_t bde_io_seek(intptr_t *value, off64_t offset, int whence, libcerror_error_t **error) {
    (void)error;
    struct td_bde_source *source=(void *)value;
    uint64_t base;
    switch(whence) {
        case SEEK_SET:base=0;break;
        case SEEK_CUR:base=source->position;break;
        case SEEK_END:base=source->bytes;break;
        default:errno=EINVAL;return -1;
    }
    if(base>source->bytes || offset<-(int64_t)base || offset>(int64_t)(source->bytes-base)) {
        errno=EINVAL;return -1;
    }
    source->position=(uint64_t)((int64_t)base+offset);
    return (off64_t)source->position;
}
static int bde_io_exists(intptr_t *value, libcerror_error_t **error) {
    (void)error; return ((struct td_bde_source *)value)->fd>=0;
}
static int bde_io_is_open(intptr_t *value, libcerror_error_t **error) {
    (void)error; return ((struct td_bde_source *)value)->open;
}
static int bde_io_size(intptr_t *value, size64_t *size, libcerror_error_t **error) {
    (void)error; *size=((struct td_bde_source *)value)->bytes; return 1;
}

/* One absolute deadline, including EOF framing. Never time out a mounted worker. */
static ssize_t secret_read(void *buffer,size_t count,uint64_t deadline) {
    size_t done=0;
    while(done<count) {
        uint64_t now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if(now>=deadline) { errno=ETIMEDOUT; return -1; }
        int remaining=(int)((deadline-now+999999)/1000000);
        struct pollfd descriptor={.fd=4,.events=POLLIN};
        int ready=poll(&descriptor,1,remaining);
        if(ready<0 && errno==EINTR) continue;
        if(ready<=0 || (descriptor.revents&(POLLERR|POLLNVAL))) return -1;
        ssize_t n=read(4,(uint8_t *)buffer+done,count-done);
        if(n<0 && errno==EINTR) continue;
        if(n<0) return -1;
        if(!n) break;
        done+=(size_t)n;
    }
    return (ssize_t)done;
}

static int set_secret(libbde_volume_t *volume) {
    struct stat info;
    int flags=fcntl(4,F_GETFL);
    if(flags<0 || (flags&O_ACCMODE)!=O_RDONLY || fstat(4,&info) || !S_ISFIFO(info.st_mode) ||
       (info.st_uid!=getuid() && info.st_uid!=0))
        return -1;
    uint8_t data[1032]={0};
    if(mlock(data,sizeof(data))) return -1;
    uint64_t deadline=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)+UINT64_C(30000000000);
    int result=-1;
    int kind=0;
    libbde_error_t *error=NULL;
    if(secret_read(data,8,deadline)!=8 || memcmp(data,"BDE1",4) ||
       (data[4]!=1 && data[4]!=2) || data[5]) goto done;
    size_t count=(size_t)data[6]*256+data[7];
    if(!count || count>1024 || (data[4]==2 && count!=55)) goto done;
    if(secret_read(data+8,count,deadline)!=(ssize_t)count || memchr(data+8,0,count)) goto done;
    uint8_t extra;
    if(secret_read(&extra,1,deadline)!=0) goto done;
    kind=data[4];
    if(data[4]==1) result=libbde_volume_set_utf8_password(volume,data+8,count,&error);
    else result=libbde_volume_set_utf8_recovery_password(volume,data+8,count,&error);
done:
    close(4);
    libbde_error_free(&error); /* Never print an error backtrace containing input. */
    wipe(data,sizeof(data));
    munlock(data,sizeof(data));
    return result==1 ? kind : -1;
}

/* A locked volume can also have only unsupported protectors. Call a credential
 * incorrect only when its corresponding supported protector was parsed. */
static int has_matching_protector(libbde_volume_t *volume,int kind) {
    libbde_error_t *error=NULL;
    int count=0,matched=0;
    if(libbde_volume_get_number_of_key_protectors(volume,&count,&error)!=1 || count<1 || count>128) goto done;
    for(int i=0;i<count;i++) {
        libbde_key_protector_t *protector=NULL;
        uint16_t type=0;
        if(libbde_volume_get_key_protector_by_index(volume,i,&protector,&error)!=1 ||
           libbde_key_protector_get_type(protector,&type,&error)!=1) {
            libbde_key_protector_free(&protector,NULL);
            matched=0;goto done;
        }
        libbde_key_protector_free(&protector,NULL);
        if((kind==1 && type==LIBBDE_KEY_PROTECTION_TYPE_PASSWORD) ||
           (kind==2 && type==LIBBDE_KEY_PROTECTION_TYPE_RECOVERY_PASSWORD)) matched=1;
    }
done:
    libbde_error_free(&error);
    return matched;
}

int td_bde_open(struct td_bde_source **output) {
    failure_exit_code=0;
    if(!output || *output || !getuid() || getuid()!=geteuid()) { errno=EPERM; return -1; }
    struct rlimit core={0,0};
    if(setrlimit(RLIMIT_CORE,&core)) return -1;
    struct stat info;
    int access=fcntl(3,F_GETFL);
    if(access<0 || (access&O_ACCMODE)!=O_RDONLY || fstat(3,&info)) return -1;
    uint64_t bytes=0;
    if(S_ISREG(info.st_mode)) {
        if(info.st_uid!=getuid() || info.st_nlink!=1 || info.st_size<0) return -1;
        bytes=(uint64_t)info.st_size;
    } else if(S_ISBLK(info.st_mode)) {
        uint32_t block=0; uint64_t count=0;
        if(ioctl(3,DKIOCGETBLOCKSIZE,&block) || ioctl(3,DKIOCGETBLOCKCOUNT,&count) ||
           block<512 || block>65536 || (block&(block-1)) || count>UINT64_MAX/block) return -1;
        bytes=count*block;
    } else return -1;
    if(bytes<16*1024*1024 || bytes>(UINT64_C(1)<<50)) return -1;
    struct td_bde_source *source=calloc(1,sizeof(*source));
    if(!source) return -1;
    source->fd=fcntl(3,F_DUPFD_CLOEXEC,5);
    source->bytes=bytes;
    libbde_error_t *error=NULL;
    if(source->fd<0 || libbfio_handle_initialize(&source->io,(intptr_t *)source,NULL,NULL,
       bde_io_open,bde_io_close,bde_io_read,bde_io_write,bde_io_seek,bde_io_exists,
       bde_io_is_open,bde_io_size,LIBBFIO_FLAG_IO_HANDLE_NON_MANAGED,&error)!=1) goto failed;
    if(libbde_volume_initialize(&source->volume,&error)!=1) goto failed;
    int kind=set_secret(source->volume);
    if(kind<0 || libbde_volume_open_file_io_handle(source->volume,source->io,LIBBDE_OPEN_READ,&error)!=1) goto failed;
    int locked=libbde_volume_is_locked(source->volume,&error);
    if(locked!=0) {
        if(locked==1 && has_matching_protector(source->volume,kind)) failure_exit_code=TD_BDE_EXIT_INCORRECT_CREDENTIAL;
        goto failed;
    }
    size64_t plaintext=0;
    uint16_t method=0;
    if(libbde_volume_get_size(source->volume,&plaintext,&error)!=1 || plaintext<16*1024*1024 ||
       plaintext>bytes || libbde_volume_get_encryption_method(source->volume,&method,&error)!=1 ||
       method<0x8000 || method>0x8005) goto failed;
    source->plaintext_bytes=plaintext;
    libbde_error_free(&error);
    *output=source;
    return 0;
failed:
    libbde_error_free(&error);
    td_bde_close(&source);
    errno=EACCES;
    return -1;
}

ssize_t td_bde_pread(struct td_bde_source *source,void *buffer,size_t count,int64_t offset) {
    if(!source || (!buffer && count) || count>16*1024*1024 || offset<0 ||
       (uint64_t)offset>source->plaintext_bytes || count>source->plaintext_bytes-(uint64_t)offset) {
        errno=EIO;return -1;
    }
    libbde_error_t *error=NULL;
    ssize_t result=libbde_volume_read_buffer_at_offset(source->volume,buffer,count,offset,&error);
    libbde_error_free(&error);
    if(result!=(ssize_t)count) { errno=EIO;return -1; }
    return result;
}
uint64_t td_bde_size(const struct td_bde_source *source) { return source ? source->plaintext_bytes : 0; }
void td_bde_close(struct td_bde_source **value) {
    if(!value || !*value) return;
    struct td_bde_source *source=*value;
    if(source->volume) libbde_volume_free(&source->volume,NULL);
    if(source->io) libbfio_handle_free(&source->io,NULL);
    if(source->fd>=0) close(source->fd);
    wipe(source,sizeof(*source));
    free(source);
    *value=NULL;
}
