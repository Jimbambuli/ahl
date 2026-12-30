// What native code reaches at an IPv4 address: udp by each of libc's ways to send, tcp. A line each: the code's architecture, the way, "reached" and how many answers, or the error
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <jni.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#ifdef __aarch64__
#define CODE "arm64"
#else
#define CODE "x86_64"
#endif

static ssize_t sent(int32_t way, int32_t s, struct sockaddr_in* to) {
    char x[] = "x", c[CMSG_SPACE(sizeof(int32_t))] = {0};
    struct iovec v = {x, 1};
    struct mmsghdr m[3] = {0};
    for (int32_t i = 0; i < 3; i++) m[i].msg_hdr = (struct msghdr){.msg_name = to, .msg_namelen = sizeof(*to), .msg_iov = &v, .msg_iovlen = 1};
    switch (way) {
        case 0: return connect(s, (struct sockaddr*)to, sizeof(*to)) == 0 ? send(s, x, 1, 0) : -1;
        case 1: return sendto(s, x, 1, 0, (struct sockaddr*)to, sizeof(*to));
        case 2: {   // with ECN, as QUIC sends
            const int32_t ecn = 1;
            m[0].msg_hdr.msg_control = c;
            m[0].msg_hdr.msg_controllen = sizeof(c);
            struct cmsghdr* h = CMSG_FIRSTHDR(&m[0].msg_hdr);
            h->cmsg_level = IPPROTO_IP;
            h->cmsg_type = IP_TOS;
            h->cmsg_len = CMSG_LEN(sizeof(ecn));
            memcpy(CMSG_DATA(h), &ecn, sizeof(ecn));
            return sendmsg(s, &m[0].msg_hdr, 0);
        }
        default: return sendmmsg(s, m, 3, 0);
    }
}

JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_nbnet_Main_reach(JNIEnv* env, jclass class, jstring address, jint port) {
    (void)class;
    static const char* const ways[] = {"connect", "sendto", "sendmsg", "sendmmsg", "tcp"};
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons((uint16_t)port)};
    const char* a = (*env)->GetStringUTFChars(env, address, NULL);
    inet_pton(AF_INET, a, &to.sin_addr);
    (*env)->ReleaseStringUTFChars(env, address, a);
    char out[512] = "", b[64];
    for (int32_t way = 0; way < 5; way++) {
        const int32_t s = socket(AF_INET, way == 4 ? SOCK_STREAM : SOCK_DGRAM, 0), want = way == 3 ? 3 : 1;
        const struct timeval limit = {2, 0};
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
        const ssize_t r = way == 4 ? connect(s, (struct sockaddr*)&to, sizeof(to)) : sent(way, s, &to);
        int32_t got = 0;
        while (r >= 0 && got < want && recv(s, b, sizeof(b), 0) > 0) got++;
        const size_t n = strlen(out);
        if (got > 0) snprintf(out + n, sizeof(out) - n, CODE " %s: reached %d\n", ways[way], got);
        else snprintf(out + n, sizeof(out) - n, CODE " %s: %s\n", ways[way], strerror(errno));
        close(s);
    }
    return (*env)->NewStringUTF(env, out);
}
