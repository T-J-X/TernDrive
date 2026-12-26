/* SPDX-License-Identifier: MIT */
#ifndef TD_HEALTH_BOUND_DEVICE_H
#define TD_HEALTH_BOUND_DEVICE_H
#include <IOKit/IOKitLib.h>
#include "health-command-policy.h"

/* Returns a retained, active IOMedia matching both the helper ID and FD3. */
io_service_t td_health_media(void);
bool td_health_bound(void);
int td_health_smartctl_main(int argc, char **argv);
#endif
