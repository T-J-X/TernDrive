/* Pure callback tests: create only an unlinked owned temporary regular file. */
#include "bde-source.c"
#include "launch-contract.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(getuid() && getuid()==geteuid());
    char path[]="/tmp/terndrive-bde-bounds-XXXXXX";
    int fd=mkstemp(path);
    assert(fd>=0 && !unlink(path));
    unsigned char expected[512],actual[512];
    for(size_t i=0;i<sizeof(expected);i++)expected[i]=(unsigned char)(i*31);
    assert(write(fd,expected,sizeof(expected))==sizeof(expected));
    struct td_bde_source source={.fd=fd,.bytes=512,.plaintext_bytes=512};
    intptr_t *handle=(void *)&source;
    assert(bde_io_open(handle,LIBBFIO_OPEN_WRITE,NULL)==-1);
    assert(bde_io_open(handle,LIBBFIO_OPEN_READ,NULL)==1);
    assert(bde_io_open(handle,LIBBFIO_OPEN_READ,NULL)==-1);
    assert(bde_io_read(handle,actual,sizeof(actual),NULL)==sizeof(actual));
    assert(!memcmp(actual,expected,sizeof(actual)) && source.position==512);
    assert(bde_io_read(handle,actual,1,NULL)==-1);
    assert(bde_io_read(handle,actual,0,NULL)==0);
    assert(bde_io_seek(handle,INT64_MIN,SEEK_CUR,NULL)==-1);
    assert(bde_io_seek(handle,INT64_MAX,SEEK_CUR,NULL)==-1);
    assert(bde_io_seek(handle,-1,SEEK_SET,NULL)==-1);
    assert(bde_io_seek(handle,1,SEEK_END,NULL)==-1);
    assert(bde_io_seek(handle,0,12345,NULL)==-1);
    assert(bde_io_seek(handle,-512,SEEK_END,NULL)==0);
    assert(bde_io_write(handle,expected,512,NULL)==-1 && errno==EROFS);
    assert(td_bde_pread(&source,actual,1,-1)==-1);
    assert(td_bde_pread(&source,actual,2,511)==-1);
    assert(td_bde_pread(&source,NULL,1,0)==-1);
    assert(td_bde_pread(&source,actual,16*1024*1024+1,0)==-1);
    assert(!ftruncate(fd,256));
    assert(bde_io_read(handle,actual,512,NULL)==-1 && source.position==0);
    assert(bde_io_close(handle,NULL)==0 && !source.open);
    assert(bde_io_read(handle,actual,1,NULL)==-1);
    assert(!close(fd));

    struct td_bde_request request;
    char *good[]={"launcher","mount-readonly","501","20","0123456789abcdef0123456789abcdef"};
    assert(td_bde_request_parse(5,good,&request) && request.owner==501);
    good[1]="mount-writable";assert(!td_bde_request_parse(5,good,&request));good[1]="mount-readonly";
    good[2]="0";assert(!td_bde_request_parse(5,good,&request));good[2]="501";
    good[4]="../0123456789abcdef0123456789abcde";assert(!td_bde_request_parse(5,good,&request));
    assert(td_bde_descriptor_allowed(S_IFBLK,O_RDONLY));
    assert(!td_bde_descriptor_allowed(S_IFBLK,O_RDWR));
    assert(!td_bde_descriptor_allowed(S_IFREG,O_RDONLY));
    assert(!td_bde_descriptor_allowed(S_IFCHR,O_RDONLY));
    assert(!td_bde_descriptor_allowed(S_IFBLK,-1));
    puts("passed: callback bounds, short reads, write refusal, launcher contract");
    return 0;
}
