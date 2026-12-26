#ifndef TERNDRIVE_RECOVERY_CONTRACT_H
#define TERNDRIVE_RECOVERY_CONTRACT_H
#include <stdio.h>
#include <stdint.h>
#include <signal.h>
#include <sys/types.h>
int td_before_read(void);
int td_image_pread(void *buffer, unsigned int count, uint64_t offset);
void td_record_read(int count);
void td_refused_source_write(void);
void td_scan_finished(int completed, unsigned int files);
FILE *td_output_fopen(const char *path, const char *mode);
int td_output_mkdir(const char *path, mode_t mode);
int td_output_unlink(const char *path);
int td_output_rename(const char *old_path, const char *new_path);
#ifndef TD_RECOVERY_IMPLEMENTATION
#define fopen td_output_fopen
#define mkdir td_output_mkdir
#define unlink td_output_unlink
#define rename td_output_rename
#endif
#endif
