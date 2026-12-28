// discard SOCKET PROGRAM [ARG]... : (device-world.sh) a datagram socket at SOCKET whose messages the kernel drops as sent, held by PROGRAM, which this becomes. For the socket of a daemon
// that does not run here: libstatssocket tries a message of a system process again every 5 ms for as long as statsd's socket is missing.
#include <linux/filter.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

int main(int argc, char** argv) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (argc < 3 || strlen(argv[1]) >= sizeof a.sun_path) { fprintf(stderr, "usage: discard SOCKET PROGRAM [ARG]...\n"); return 2; }
    strcpy(a.sun_path, argv[1]);
    struct sock_filter none = BPF_STMT(BPF_RET | BPF_K, 0);   // keeps 0 bytes: dropped, the sender is told it was sent
    struct sock_fprog p = {.len = 1, .filter = &none};
    int32_t s = socket(AF_UNIX, SOCK_DGRAM, 0);
    // filtered before it has a name: nothing is ever queued
    if (s < 0 || setsockopt(s, SOL_SOCKET, SO_ATTACH_FILTER, &p, sizeof p) != 0 || (unlink(a.sun_path), bind(s, (struct sockaddr*)&a, sizeof a)) != 0 || chmod(a.sun_path, 0222) != 0)
        fprintf(stderr, "discard: %s: %m\n", a.sun_path);   // the program runs all the same
    execvp(argv[2], argv + 2);
    fprintf(stderr, "discard: %s: %m\n", argv[2]);
    return 127;
}
