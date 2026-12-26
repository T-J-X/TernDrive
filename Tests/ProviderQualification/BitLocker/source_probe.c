#include "bde-source.h"
#include <stdio.h>
#include <string.h>

int main(int argc,char **argv) {
    (void)argv;
    if(argc!=1)return 64;
    struct td_bde_source *source=NULL;
    if(td_bde_open(&source))return td_bde_failure_exit_code() ? td_bde_failure_exit_code() : 65;
    unsigned char boot[512];
    int valid=td_bde_pread(source,boot,sizeof(boot),0)==sizeof(boot) && !memcmp(boot+3,"NTFS    ",8);
    td_bde_close(&source);
    if(!valid)return 66;
    puts("unlocked-readonly-ntfs");
    return 0;
}
