// The Codec2 HAL's side of the VA-API helper (hal/codec2/Vaapi.cpp) with a helper that stops answering: this program is both ends.
#include "Vaapi.h"

#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <thread>

using ahl::codec2::VaapiControl;
using ahl::codec2::VaapiSession;

static int32_t gBad = 0;
static void check(const char* what, bool ok) { printf("%s %s\n", ok ? "ok  " : "FAIL", what), gBad += !ok; }

static ahl_vaapi_msg take(int32_t s) {
    ahl_vaapi_msg m{};
    if (recv(s, &m, sizeof m, 0) != static_cast<ssize_t>(sizeof m)) m.type = 0;
    return m;
}
// DONE to a request; with fd, if there is one
static void done(int32_t s, uint64_t tag, int32_t status, int32_t fd = -1) {
    ahl_vaapi_msg m{};
    m.type = AHL_VAAPI_DONE, m.tag = tag, m.status = status;
    iovec io{&m, sizeof m};
    alignas(cmsghdr) char c[CMSG_SPACE(sizeof fd)] = {};
    msghdr h{};
    h.msg_iov = &io, h.msg_iovlen = 1;
    if (fd >= 0) {
        h.msg_control = c, h.msg_controllen = sizeof c;
        cmsghdr* cm = CMSG_FIRSTHDR(&h);
        cm->cmsg_level = SOL_SOCKET, cm->cmsg_type = SCM_RIGHTS, cm->cmsg_len = CMSG_LEN(sizeof fd);
        memcpy(CMSG_DATA(cm), &fd, sizeof fd);
    }
    if (sendmsg(s, &h, MSG_NOSIGNAL) < 0) perror("sendmsg");
}
static double seconds(const auto& f) {
    const auto from = std::chrono::steady_clock::now();
    f();
    return std::chrono::duration<double>(std::chrono::steady_clock::now() - from).count();
}

int main() {
    alarm(50);   // what waits for ever ends here
    int32_t control[2], one[2], two[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET, 0, control) != 0 || socketpair(AF_UNIX, SOCK_SEQPACKET, 0, one) != 0 ||
        socketpair(AF_UNIX, SOCK_SEQPACKET, 0, two) != 0 || dup2(control[0], AHL_VAAPI_FD) != AHL_VAAPI_FD) return 2;
    uint64_t late = 0;
    std::thread helper([&] {
        done(control[1], take(control[1]).tag, 1);                  // PROBE
        done(control[1], take(control[1]).tag, 0, one[0]);          // OPEN: the first session, which answers nothing
        late = take(control[1]).tag;                                // OPEN: no answer
        const ahl_vaapi_msg next = take(control[1]);
        done(control[1], late, 0, one[0]);                          // too late: passed over
        done(control[1], next.tag, 0, two[0]);
        while (true) {
            const ahl_vaapi_msg m = take(two[1]);
            if (m.type == 0) return;
            if (m.type == AHL_VAAPI_FLUSH) done(two[1], 0, 0);
        }
    });
    VaapiSession first(AHL_VAAPI_AVC, false);
    check("a session opens", first.ok());
    int32_t flushed = 0;
    double took = 0;
    std::thread hangs([&] { took = seconds([&] { flushed = first.flush(); }); });
    int32_t opened = 0;
    const double open = seconds([&] { opened = VaapiControl::get().open(AHL_VAAPI_AVC, false); });
    hangs.join();
    printf("     a flush without an answer: %s after %.1f s; an open: %s after %.1f s\n", strerror(-flushed), took, strerror(-opened), open);
    check("a session that does not answer: an error in time", flushed == -ETIMEDOUT && took < 15);
    check("... and it is of no use any more", first.flush() == -EPIPE);
    check("a codec process that does not answer an open: an error in time", opened == -ETIMEDOUT && open < 25);
    VaapiSession second(AHL_VAAPI_AVC, false);
    check("... an answer that comes too late is not the next one's: that has its own session, which answers", second.ok() && second.flush() == 0);
    fflush(stdout);
    shutdown(two[1], SHUT_RDWR);
    helper.join();
    _exit(gBad == 0 ? 0 : 1);
}
