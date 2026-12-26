#include "ntfs-existing-admission.h"
int main(int argc, char **argv) {
    (void)argv;
    const char *reason="arguments"; unsigned writes=0;
    int accepted=argc==1 && terndrive_existing_admission(&reason,&writes);
    printf("{\"accepted\":%s,\"reason\":\"%s\",\"writeAttempts\":%u}\n",accepted?"true":"false",reason,writes);
    return accepted ? 0 : writes ? 79 : 78;
}
