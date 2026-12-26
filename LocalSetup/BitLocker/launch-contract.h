/* SPDX-License-Identifier: MIT */
#ifndef TERNDRIVE_BDE_LAUNCH_CONTRACT_H
#define TERNDRIVE_BDE_LAUNCH_CONTRACT_H
#include <sys/stat.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#define TD_BDE_TARGET_FD 3
#define TD_BDE_SECRET_FD 4
#define TD_BDE_TOKEN_LENGTH 32
#define TD_BDE_NAMESPACE "/Volumes/TernDrive"
#define TD_BDE_WORKER "/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/bin/terndrive-bitlocker-ro"
struct td_bde_request { uid_t owner;gid_t group;const char *token; };
static inline bool td_bde_id(const char *text,uint32_t *out) {
    if(!text || !*text || strlen(text)>10)return false;
    uint64_t value=0;
    for(const unsigned char *p=(const unsigned char *)text;*p;p++) {
        if(*p<'0' || *p>'9')return false;
        value=value*10+*p-'0';
    }
    if(value>=UINT32_MAX)return false;
    *out=(uint32_t)value;return true;
}
static inline bool td_bde_request_parse(int argc,char *const argv[],struct td_bde_request *out) {
    if(argc!=5 || !argv || !out)return false;
    for(int i=1;i<argc;i++)if(!argv[i])return false;
    uint32_t user,group;
    if(strcmp(argv[1],"mount-readonly") || !td_bde_id(argv[2],&user) || !user ||
       !td_bde_id(argv[3],&group) || strlen(argv[4])!=32)return false;
    for(size_t i=0;i<32;i++) {
        char c=argv[4][i];
        if(!((c>='0' && c<='9') || (c>='a' && c<='f')))return false;
    }
    *out=(struct td_bde_request){user,group,argv[4]};return true;
}
static inline bool td_bde_descriptor_allowed(mode_t mode,int flags) {
    return flags>=0 && (flags&O_ACCMODE)==O_RDONLY && S_ISBLK(mode);
}
#endif
