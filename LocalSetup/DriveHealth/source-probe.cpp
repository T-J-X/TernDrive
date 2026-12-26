/* Compiles the production FD guard; never opens or discovers media. */
#define main td_health_entry_main
#include "health-main.cpp"
#undef main
#include <cassert>
#include <sys/socket.h>

int td_health_smartctl_main(int, char **) { abort(); }

static void refuses(int descriptor) {
    assert(descriptor >= 0);
    assert(dup2(descriptor, 3) == 3);
    assert(td_health_media() == IO_OBJECT_NULL);
    if (descriptor != 3) close(descriptor);
    close(3);
}

int main(void) {
    expected_registry_id = 1;
    char fixture[] = "/tmp/terndrive-health-readonly-XXXXXX";
    int file = mkstemp(fixture);
    assert(file >= 0);
    close(file);
    file = open(fixture, O_RDONLY | O_NOFOLLOW);
    assert(unlink(fixture) == 0);
    refuses(file);
    refuses(open("/dev/null", O_RDONLY));
    int descriptors[2];
    assert(pipe(descriptors) == 0);
    close(descriptors[1]);
    refuses(descriptors[0]);
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, descriptors) == 0);
    close(descriptors[1]);
    refuses(descriptors[0]);
    puts("production source guard: regular, character, pipe and socket refused before IOKit lookup");
    return 0;
}
