// SPDX-License-Identifier: Apache-2.0
// A process without the kernel's binder: the session to its service manager on a Unix socket carries the calls in both
// directions, gives the context object and is the default session of new Parcels.
#define LOG_TAG "libbinder.RpcProcess"

#include "RpcExtension.h"

#include <log/log.h>

#include <fcntl.h>
#include <unistd.h>

#ifdef BINDER_WITH_KERNEL_IPC
#include <cutils/sockets.h>

#include "BackendUnifiedServiceManager.h"
#endif

namespace android {

using android::binder::unique_fd;

#ifdef BINDER_WITH_KERNEL_IPC
static constexpr uid_t kServiceManagerUid = 1000;
static constexpr const char* kServiceManagerSid = "u:r:system_server:s0";
static std::atomic<bool> gHasSession = false;
// Set once before gHasSession.
[[clang::no_destroy]] static sp<RpcSession> gSession;
[[clang::no_destroy]] static sp<IBinder> gRoot;

bool RpcExtension::hasServiceManagerSocket() {
    return access(ANDROID_SOCKET_DIR "/rpc_servicemanager", F_OK) == 0;
}

void RpcExtension::prepareServiceManagerSession(RpcSession& session) {
    session.setMaxIncomingThreads(ahl::kConnections);
    session.setMaxOutgoingConnections(ahl::kConnections);
}

sp<IBinder> RpcExtension::useServiceManagerSession(const sp<RpcSession>& session) {
    // The service manager forwards other processes' calls with their caller's identity.
    ahl::setCallerIdentity(session, 0, kServiceManagerUid, kServiceManagerSid);
    ahl::setTrustForwardedCaller(session, true);
    gSession = session;
    // Every remote binder of this process comes over this session.
    ahl::setDefaultRpcSession(session);
    gRoot = session->getRootObject();
    gHasSession = true;
    return gRoot;
}

sp<IBinder> RpcExtension::contextObject() {
    if (!hasOutOfProcessServiceManager()) return nullptr;
    getBackendUnifiedServiceManager();
    return gHasSession ? gRoot : nullptr;
}

void RpcExtension::waitForCalls() {
    while (gHasSession) pause();
}

void RpcExtension::shutdownServiceManagerSession() {
    if (gHasSession) (void)gSession->shutdownAndWait(false);
}
#endif // BINDER_WITH_KERNEL_IPC

unique_fd RpcExtension::apartFromProgram(unique_fd fd) {
    constexpr int kFirst = 256;
    const int apart = fd.get() < 0 || fd.get() >= kFirst ? -1 : fcntl(fd.get(), F_DUPFD_CLOEXEC, kFirst);
    return apart < 0 ? std::move(fd) : unique_fd(apart); // it stays where that fails (the limit of open files)
}

} // namespace android
