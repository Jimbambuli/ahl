// The service ahl.bluetooth (Android.bp, aidl/ahl/bluetooth/IBluetoothHelper.aidl): one client's messages to the
// Bluetooth helper at AHL_BLUETOOTH_FD and the helper's to it; the adapter's state also to those who watch it.

#define LOG_TAG "ahl_bluetooth"

#include <aidl/ahl/bluetooth/BnBluetoothHelper.h>
#include <android-base/logging.h>
#include <android-base/macros.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <private/android_filesystem_config.h>
#include <sys/socket.h>

#include <cstring>
#include <mutex>
#include <vector>

#include "ahl_bluetooth.h"

namespace {

using aidl::ahl::bluetooth::BnBluetoothHelper;
using aidl::ahl::bluetooth::IBluetoothHelperCallback;
using ndk::ScopedAStatus;

std::vector<uint8_t> message(uint32_t type, uint32_t seq) {
    const ahl_bt_header h = {.type = type, .seq = seq, .status = 0, .length = 0};
    std::vector<uint8_t> m(sizeof(h));
    memcpy(m.data(), &h, sizeof(h));
    return m;
}

class Helper : public BnBluetoothHelper {
  public:
    Helper() : mDeath(AIBinder_DeathRecipient_new(died)) {}

    ScopedAStatus open(const std::shared_ptr<IBluetoothHelperCallback>& callback) override {
        if (!allowed()) return refused();
        if (callback == nullptr) return ScopedAStatus::fromExceptionCode(EX_NULL_POINTER);
        std::lock_guard<std::mutex> lock(mMutex);
        endSession();
        mClient = callback;
        AIBinder_linkToDeath(callback->asBinder().get(), mDeath, this);
        LOG(INFO) << "client pid " << AIBinder_getCallingPid();
        return ScopedAStatus::ok();
    }

    ScopedAStatus send(const std::vector<uint8_t>& in) override {
        if (!allowed()) return refused();
        ahl_bt_header h;
        if (in.size() < sizeof(h) || in.size() > AHL_BT_MAX) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        memcpy(&h, in.data(), sizeof(h));
        if (h.seq == 0 || h.seq == AHL_BT_SEQ_SERVICE || h.type == AHL_BT_BYE) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        std::lock_guard<std::mutex> lock(mMutex);
        if (mClient == nullptr) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_STATE);
        write(in);
        return ScopedAStatus::ok();
    }

    ScopedAStatus close() override {
        if (!allowed()) return refused();
        std::lock_guard<std::mutex> lock(mMutex);
        endSession();
        return ScopedAStatus::ok();
    }

    ScopedAStatus watch(const std::shared_ptr<IBluetoothHelperCallback>& callback) override {
        if (!allowed()) return refused();
        if (callback == nullptr) return ScopedAStatus::fromExceptionCode(EX_NULL_POINTER);
        std::lock_guard<std::mutex> lock(mMutex);
        mWatchers.push_back(callback);
        AIBinder_linkToDeath(callback->asBinder().get(), mDeath, this);
        if (!mAdapter.empty()) callback->onMessage(mAdapter);
        return ScopedAStatus::ok();
    }

    // The helper's messages, until it ends
    void read() {
        write(message(AHL_BT_ADAPTER, AHL_BT_SEQ_SERVICE));   // the adapter of now, for those who watch
        std::vector<uint8_t> packet(AHL_BT_MAX);
        for (;;) {
            char control[CMSG_SPACE(sizeof(int))];
            iovec iov = {.iov_base = packet.data(), .iov_len = packet.size()};
            msghdr msg = {.msg_iov = &iov, .msg_iovlen = 1, .msg_control = control, .msg_controllen = sizeof(control)};
            const ssize_t n = TEMP_FAILURE_RETRY(recvmsg(AHL_BLUETOOTH_FD, &msg, MSG_CMSG_CLOEXEC));
            ndk::ScopedFileDescriptor descriptor;   // the one that came with the message; closed here if nobody takes it
            for (cmsghdr* c = CMSG_FIRSTHDR(&msg); c != nullptr; c = CMSG_NXTHDR(&msg, c)) {
                if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
                int fd;
                memcpy(&fd, CMSG_DATA(c), sizeof(fd));
                descriptor.set(fd);
            }
            ahl_bt_header h;
            if (n < static_cast<ssize_t>(sizeof(h))) return;
            memcpy(&h, packet.data(), sizeof(h));
            std::vector<uint8_t> m(packet.begin(), packet.begin() + n);
            std::lock_guard<std::mutex> lock(mMutex);
            if (h.type == AHL_BT_ADAPTER && (h.seq == 0 || h.seq == AHL_BT_SEQ_SERVICE)) {
                h.seq = 0;
                memcpy(m.data(), &h, sizeof(h));
                mAdapter = m;
                for (const auto& w : mWatchers) w->onMessage(m);
            } else if (h.seq == AHL_BT_SEQ_SERVICE) {
                continue;
            }
            if (mClient == nullptr) continue;
            if (descriptor.get() >= 0) mClient->onConnection(m, descriptor);
            else mClient->onMessage(m);
        }
    }

  private:
    static bool allowed() { return AIBinder_getCallingUid() == AID_BLUETOOTH; }
    static ScopedAStatus refused() {
        LOG(WARNING) << "refused: uid " << AIBinder_getCallingUid() << " pid " << AIBinder_getCallingPid();
        return ScopedAStatus::fromExceptionCodeWithMessage(EX_SECURITY, "ahl.bluetooth is the Bluetooth stack's alone");
    }

    void write(const std::vector<uint8_t>& m) {
        if (TEMP_FAILURE_RETRY(::send(AHL_BLUETOOTH_FD, m.data(), m.size(), MSG_NOSIGNAL)) != static_cast<ssize_t>(m.size())) PLOG(ERROR) << "send";
    }

    // with mMutex
    void endSession() {
        if (mClient == nullptr) return;
        AIBinder_unlinkToDeath(mClient->asBinder().get(), mDeath, this);
        mClient = nullptr;
        write(message(AHL_BT_BYE, AHL_BT_SEQ_SERVICE));
    }

    // A process that gave a callback ended: what is dead of them goes
    static void died(void* cookie) {
        Helper* self = static_cast<Helper*>(cookie);
        std::lock_guard<std::mutex> lock(self->mMutex);
        if (self->mClient != nullptr && !AIBinder_isAlive(self->mClient->asBinder().get())) {
            LOG(INFO) << "the client ended";
            self->mClient = nullptr;
            self->write(message(AHL_BT_BYE, AHL_BT_SEQ_SERVICE));
        }
        std::erase_if(self->mWatchers, [](const auto& w) { return !AIBinder_isAlive(w->asBinder().get()); });
    }

    std::mutex mMutex;
    AIBinder_DeathRecipient* const mDeath;
    std::shared_ptr<IBluetoothHelperCallback> mClient;
    std::vector<std::shared_ptr<IBluetoothHelperCallback>> mWatchers;
    std::vector<uint8_t> mAdapter;   // the last AHL_BT_ADAPTER, as an event; empty: none yet
};

}  // namespace

int main() {
    int type = 0;
    socklen_t len = sizeof(type);
    if (getsockopt(AHL_BLUETOOTH_FD, SOL_SOCKET, SO_TYPE, &type, &len) != 0 || type != SOCK_SEQPACKET) {
        LOG(ERROR) << "no Bluetooth helper at descriptor " << AHL_BLUETOOTH_FD;
        return 1;
    }
    ABinderProcess_setThreadPoolMaxThreadCount(2);
    ABinderProcess_startThreadPool();
    const std::shared_ptr<Helper> helper = ndk::SharedRefBase::make<Helper>();
    CHECK_EQ(AServiceManager_addService(helper->asBinder().get(), "ahl.bluetooth"), STATUS_OK);
    LOG(INFO) << "ahl.bluetooth up";
    helper->read();
    LOG(ERROR) << "the Bluetooth helper ended";
    return 1;
}
