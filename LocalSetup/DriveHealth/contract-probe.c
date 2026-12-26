#include "health-command-policy.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    unsigned admitted = 0;
    for (unsigned command = 0; command < 256; command++)
        for (unsigned feature = 0; feature < 256; feature++)
            for (unsigned direction = 0; direction < 3; direction++) {
                int allowed = td_health_ata_allowed(command, feature, direction, direction ? 512 : 0);
                assert(!allowed || direction != 2);
                assert(!allowed || command == 0xec || (command == 0xb0 &&
                       (feature == 0xd0 || feature == 0xd1 || feature == 0xda)));
                admitted += allowed;
            }
    assert(admitted == 259); /* IDENTIFY ignores feature, plus three SMART reads. */
    assert(!td_health_ata_allowed(0xb0, 0xd0, 1, 1024));
    for (unsigned opcode = 0; opcode < 256; opcode++)
        for (unsigned page = 0; page < 256; page++) {
            int allowed = td_health_nvme_allowed(opcode, page, 512);
            assert(allowed == (opcode == 2 && page == 2));
        }
    assert(td_health_nvme_allowed(6, 0, 4096));
    assert(td_health_nvme_allowed(6, 1, 4096));
    assert(!td_health_nvme_allowed(6, 2, 4096));
    uint64_t id;
    assert(td_health_registry_id("1", &id) && id == 1);
    assert(td_health_registry_id("18446744073709551615", &id) && id == UINT64_MAX);
    const char *bad[] = {"", "0", "01", "-1", "+1", " 1", "1\n", "18446744073709551616", "/dev/disk1", "1 --smart=on"};
    for (unsigned i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) assert(!td_health_registry_id(bad[i], &id));
    puts("health policy: 196608 ATA combinations, 65536 NVMe combinations and registry bounds passed");
    return 0;
}
