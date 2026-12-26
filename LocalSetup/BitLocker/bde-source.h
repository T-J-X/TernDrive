/* SPDX-License-Identifier: MIT */
#ifndef TERNDRIVE_BDE_SOURCE_H
#define TERNDRIVE_BDE_SOURCE_H
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
struct td_bde_source;
/* Takes only inherited encrypted fd3 and the one-use secret pipe fd4. */
int td_bde_open(struct td_bde_source **source);
ssize_t td_bde_pread(struct td_bde_source *source, void *buffer, size_t count, int64_t offset);
uint64_t td_bde_size(const struct td_bde_source *source);
void td_bde_close(struct td_bde_source **source);
/* Fixed secret-free startup classification; zero means no credential rejection. */
enum { TD_BDE_EXIT_INCORRECT_CREDENTIAL = 81 };
int td_bde_failure_exit_code(void);
#endif
