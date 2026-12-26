/* SPDX-License-Identifier: MIT */
#include <sys/stat.h>
#include <dirent.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <stdio.h>
#include "bde-source.h"
#include "volume-icon.h"

extern int terndrive_upstream_ntfs_main(int,char **);

int main(int argc,char **argv) {
    if(argc!=4 || !getuid() || getuid()!=geteuid() || strcmp(argv[1],"--source-fd=3") ||
       strcmp(argv[2],"--secret-fd=4")) return 64;
    char mount[PATH_MAX];
    struct stat info;
    if(argv[3][0]!='/' || !realpath(argv[3],mount) || strcmp(mount,argv[3]) ||
       lstat(mount,&info) || !S_ISDIR(info.st_mode) || info.st_uid!=getuid() || (info.st_mode&077)) return 77;
    DIR *directory=opendir(mount);
    if(!directory)return 77;
    int empty=1;
    struct dirent *entry;
    while((entry=readdir(directory)))if(strcmp(entry->d_name,".") && strcmp(entry->d_name,".."))empty=0;
    closedir(directory);
    if(!empty)return 77;
    char icon[TD_ICON_OPTIONS_CAPACITY];
    int icon_fd=td_icon_path(icon);
    if(icon_fd<0)return 78;
    char options[TD_ICON_OPTIONS_CAPACITY+384];
    int count=snprintf(options,sizeof(options),
        "ro,no_detach,norecover,nosuid,nodev,noexec,windows_names,native_xattr,streams_interface=openxattr,"
        "uid=%u,gid=%u,umask=077,volname=TernDrive BitLocker,volicon=%s",getuid(),getgid(),icon);
    if(count<0 || (size_t)count>=sizeof(options)) { close(icon_fd); return 70; }
    char *arguments[]={argv[0],"/dev/fd/3",mount,"-o",options,NULL};
    int result=terndrive_upstream_ntfs_main(5,arguments);
    close(icon_fd);
    return result && td_bde_failure_exit_code() ? td_bde_failure_exit_code() : result;
}
