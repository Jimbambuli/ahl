// ahl_init_sockets NAME:TYPE:PERM... -- PROGRAM ARG...: init's part of a service's rc lines "socket NAME TYPE PERM ..." in the
// device world (box.sh hal, ahl.Hals), where the broker has init's role (system/core/init: service_utils.cpp
// SocketDescriptor::Create, util.cpp CreateSocket, Descriptor::Publish): each socket made at /dev/socket/NAME with the
// mode PERM (octal), its descriptor named in ANDROID_SOCKET_NAME, where the service asks for it
// (android_get_control_socket); then PROGRAM in this process. TYPE as init's: stream, dgram or seqpacket, with +passcred
// the sender's credentials on every message (SO_PASSCRED), with +listen a listening socket. The rc line's user and group
// have no counterpart: the world's processes are one user's, and who reaches a socket is a matter of the sandboxes.
#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static int32_t make(const char* spec) {
    char name[64], type[64];
    uint32_t perm;
    if (sscanf(spec, "%63[^:]:%63[^:]:%o", name, type, &perm) != 3) { fprintf(stderr, "ahl_init_sockets: %s: not NAME:TYPE:PERM\n", spec); return -1; }
    char* options = strchr(type, '+');
    if (options != NULL) *options++ = '\0';
    int32_t kind = strcmp(type, "stream") == 0 ? SOCK_STREAM : strcmp(type, "dgram") == 0 ? SOCK_DGRAM : strcmp(type, "seqpacket") == 0 ? SOCK_SEQPACKET : -1;
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (kind < 0 || snprintf(a.sun_path, sizeof(a.sun_path), "/dev/socket/%s", name) >= (int32_t)sizeof(a.sun_path)) {
        fprintf(stderr, "ahl_init_sockets: %s: no such type, or the name is too long\n", spec);
        return -1;
    }
    int32_t fd = socket(AF_UNIX, kind, 0);   // not close-on-exec: the service inherits it
    unlink(a.sun_path);                      // of the service's run before
    if (fd < 0 || bind(fd, (struct sockaddr*)&a, sizeof(a)) != 0 || chmod(a.sun_path, perm) != 0) { perror(a.sun_path); return -1; }
    for (char* o = options; o != NULL; ) {
        char* next = strchr(o, '+');
        if (next != NULL) *next++ = '\0';
        int32_t on = 1, rc = -1;
        if (strcmp(o, "passcred") == 0) rc = setsockopt(fd, SOL_SOCKET, SO_PASSCRED, &on, sizeof(on));
        else if (strcmp(o, "listen") == 0) rc = listen(fd, SOMAXCONN);
        if (rc != 0) { fprintf(stderr, "ahl_init_sockets: %s: option %s failed\n", name, o); return -1; }
        o = next;
    }
    char key[96], value[16];
    snprintf(key, sizeof(key), "ANDROID_SOCKET_%s", name);
    snprintf(value, sizeof(value), "%d", fd);
    return setenv(key, value, 1);
}

int main(int argc, char** argv) {
    int32_t i = 1;
    for (; i < argc && strcmp(argv[i], "--") != 0; i++) if (make(argv[i]) != 0) return 1;
    if (i + 1 >= argc) { fprintf(stderr, "usage: ahl_init_sockets NAME:TYPE:PERM... -- PROGRAM ARG...\n"); return 2; }
    execv(argv[i + 1], argv + i + 1);
    perror(argv[i + 1]);
    return 127;
}
