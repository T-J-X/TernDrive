/* SPDX-License-Identifier: MIT */
#ifndef TD_HEALTH_COMMAND_POLICY_H
#define TD_HEALTH_COMMAND_POLICY_H
#include <stdint.h>
#include <stddef.h>

/* The only controller commands used by fixed --info --health --attributes. */
static inline int td_health_ata_allowed(unsigned command, unsigned feature,
                                        unsigned direction, unsigned size) {
    if (command == 0xec) return direction == 1 && size == 512; /* IDENTIFY */
    if (command != 0xb0) return 0;
    if (feature == 0xda) return direction == 0 && size == 0; /* SMART STATUS */
    return (feature == 0xd0 || feature == 0xd1) && direction == 1 && size == 512;
}

static inline int td_health_nvme_allowed(unsigned opcode, uint32_t cdw10,
                                         unsigned size) {
    if (opcode == 0x06) return size == 4096 && (cdw10 == 0 || cdw10 == 1);
    /* SMART / Health Information only; no error-log clearing or controller writes. */
    return opcode == 0x02 && (cdw10 & 0xff) == 2 && size == 512;
}

static inline int td_health_registry_id(const char *text, uint64_t *value) {
    uint64_t result = 0;
    if (!text || !*text || *text == '0') return 0;
    for (size_t index = 0; text[index]; index++) {
        unsigned digit = (unsigned char)text[index] - '0';
        if (index >= 20 || digit > 9 || result > (UINT64_MAX - digit) / 10) return 0;
        result = result * 10 + digit;
    }
    if (!result) return 0;
    *value = result;
    return 1;
}
#endif
