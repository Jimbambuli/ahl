// AHL's NFC HAL (AHL 8.3 §8 Hardware: NFC/pcscd): AOSP's NFC HAL interface (android.hardware.nfc V2, INfc/default), whose controller is
// the desktop's contactless smart card reader. AOSP's NFC app with its NCI stack runs on it unchanged; this is the controller's side of
// NCI 2.0 as far as a reader needs it: reset and init, polling (type A, B and ISO 15693), one tag at a time with its activation, data
// and deactivation. No listening, no NFCEE, no routing: the world has no card emulation.
//
// The tag itself is the NFC helper's (native/nfc.c: PC/SC), which starts this HAL with a socket at AHL_NFC_FD (ahl_nfc.h): it names the
// tag on the reader and carries the frames. It is asked for a tag only while the stack polls and an app's window is to be seen
// (ahl.nfc.poll of the broker, ahl.HostNfc): otherwise the reader is the desktop's alone.

#define LOG_TAG "ahl_nfc"

#include <aidl/android/hardware/nfc/BnNfc.h>
#include <android-base/logging.h>
#include <android-base/properties.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <sys/system_properties.h>
#include <time.h>
#include <unistd.h>

#include <atomic>
#include <deque>
#include <functional>
#include <mutex>
#include <optional>
#include <thread>
#include <vector>

#include "ahl_nfc.h"

namespace {

using namespace aidl::android::hardware::nfc;
using ndk::ScopedAStatus;
using Bytes = std::vector<uint8_t>;

constexpr char kGate[] = "ahl.nfc.poll";

// NCI 2.0 (libnfc-nci's nci_defs.h)
constexpr uint8_t kRsp = 0x40, kNtf = 0x60, kPbf = 0x10;
constexpr uint8_t kCore = 0, kRf = 1, kNfcee = 2, kAndroid = 0x0F;
constexpr uint8_t kOk = 0x00, kRejected = 0x01, kSemanticError = 0x06, kUnknownOid = 0x08;
constexpr uint8_t kActivationFailed = 0xA1, kRfTimeout = 0xB2;
constexpr uint8_t kFrame = 0x01, kIsoDep = 0x02;
// MIFARE Classic has no number in NCI: NXP's for the protocol and its interface, told to the stack by getConfig
constexpr uint8_t kMifare = 0x80;
constexpr uint8_t kProtoT2t = 0x02, kProtoIsoDep = 0x04, kProtoT5t = 0x06;
constexpr uint8_t kPollA = 0x00, kPollB = 0x01, kPollV = 0x06;
constexpr uint8_t kIdle = 0, kSleep = 1, kSleepAf = 2, kDiscovery = 3;   // deactivation types
constexpr uint8_t kAck4Bits = 0x14;      // the status of a type 2 tag's 4-bit answer
constexpr size_t kMaxPayload = 255;
constexpr int64_t kAgainMs = 200;        // the same tag after a deactivation: as a controller's next polling round
constexpr int64_t kReleaseMs = 1000;     // the stack stops polling for a moment at each change of its parameters

int64_t nowMs() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return int64_t(t.tv_sec) * 1000 + t.tv_nsec / 1000000;
}

class Controller {
  public:
    explicit Controller(int32_t helper) : mHelper(helper), mWake(eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK)) {
        std::thread([this] { run(); }).detach();
    }
    // the stack's calls are done one after another on the controller's thread, which alone calls back
    void post(std::function<void()> f) {
        {
            std::lock_guard<std::mutex> lock(mMutex);
            mQueue.push_back(std::move(f));
        }
        const uint64_t one = 1;
        (void)!write(mWake, &one, sizeof one);
    }

    void open(std::shared_ptr<INfcClientCallback> cb) {
        reset();
        mCallback = std::move(cb);
        event(NfcEvent::OPEN_CPLT);
    }
    void close() {
        reset();
        event(NfcEvent::CLOSE_CPLT);
        mCallback = nullptr;
        want();
    }
    // the client died: its callback is of no use
    void drop() {
        reset();
        mCallback = nullptr;
        want();
    }
    void event(NfcEvent e) {
        if (mCallback) mCallback->sendEvent(e, NfcStatus::OK);
    }
    void gate(bool open) {
        mGate = open;
        if (!open) forget();
        want();
    }
    void packet(const Bytes& p) {
        if (p.size() < 3 || p.size() != 3u + p[2]) {
            LOG(ERROR) << "a packet of " << p.size() << " bytes";
            return;
        }
        if ((p[0] >> 5) == 0) data(p);
        else if ((p[0] >> 5) == 1) command(p[0] & 0x0F, p[1] & 0x3F, Bytes(p.begin() + 3, p.end()));
        want();
    }

  private:
    enum class State { IDLE, DISCOVERY, ACTIVE, SLEEP };

    void send(uint8_t type, uint8_t oid, const Bytes& body) {
        Bytes p{type, oid, uint8_t(body.size())};
        p.insert(p.end(), body.begin(), body.end());
        if (mCallback) mCallback->sendData(p);
    }

    void command(uint8_t gid, uint8_t oid, const Bytes& c) {
        const auto rsp = [&](const Bytes& b) { send(kRsp | gid, oid, b); };
        if (gid == kCore) switch (oid) {
            case 0x00:   // CORE_RESET
                reset();
                rsp({kOk});
                send(kNtf | kCore, oid, {0x02, 0x01, 0x20, 0x00, 0x00});   // by command, configuration reset, NCI 2.0
                return;
            case 0x01:   // CORE_INIT: no features (routing, HCI network), no logical connections; one buffer; frame, ISO-DEP and MIFARE interface
                rsp({kOk, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0, 0x00, 0x01, 3, kFrame, 0, kIsoDep, 0, kMifare, 0});
                return;
            case 0x02: rsp({kOk, 0}); return;   // CORE_SET_CONFIG: nothing a reader takes
            case 0x03: {                        // CORE_GET_CONFIG
                Bytes b{kOk, uint8_t(c.empty() ? 0 : c.size() - 1)};
                for (size_t i = 1; i < c.size(); i++) b.insert(b.end(), {c[i], 1, 0});
                rsp(b);
                return;
            }
            case 0x04: rsp({kRejected, 0, 0, 0}); return;   // CORE_CONN_CREATE
            case 0x09: rsp({kOk}); return;                  // CORE_SET_POWER_SUB_STATE
        }
        if (gid == kRf) switch (oid) {
            case 0x00: case 0x01: rsp({kOk}); return;   // RF_DISCOVER_MAP (the default mapping), RF_SET_LISTEN_MODE_ROUTING
            case 0x03: discover(c, rsp); return;
            case 0x04: select(c, rsp); return;
            case 0x06: deactivate(c.empty() ? kIdle : c[0], rsp); return;
            case 0x0B: rsp({kOk, 0}); return;           // RF_PARAMETER_UPDATE
            case 0x10:                                  // RF_ISO_DEP_NAK_PRESENCE
                if (mState != State::ACTIVE) { rsp({kSemanticError}); return; }
                rsp({kOk});
                send(kNtf | kRf, oid, {mThere ? kOk : kRfTimeout});
                return;
        }
        if (gid == kNfcee && oid == 0x00) { rsp({kOk, 0}); return; }   // NFCEE_DISCOVER: none
        if (gid == kAndroid && oid == 0x0C && !c.empty()) { rsp({c[0], kUnknownOid}); return; }   // Android's own commands: none of them
        rsp({kUnknownOid});
    }

    template <typename R> void discover(const Bytes& c, const R& rsp) {
        if (mState != State::IDLE) { rsp({kSemanticError}); return; }
        mPollA = mPollB = mPollV = false;
        for (size_t i = 1; i + 1 < c.size(); i += 2) {
            mPollA |= c[i] == kPollA;
            mPollB |= c[i] == kPollB;
            mPollV |= c[i] == kPollV;
        }
        mState = State::DISCOVERY;
        rsp({kOk});
        again();
    }

    template <typename R> void select(const Bytes& c, const R& rsp) {
        if (mState != State::SLEEP || c.size() < 3) { rsp({kSemanticError}); return; }
        rsp({kOk});
        if (!mThere) { send(kNtf | kCore, 0x07, {kActivationFailed}); return; }
        activate(c[2]);
    }

    template <typename R> void deactivate(uint8_t type, const R& rsp) {
        if (type == kSleepAf) type = kSleep;
        const bool active = mState == State::ACTIVE;
        if (!active && type == kSleep) { rsp({kSemanticError}); return; }
        rsp({kOk});
        if (active) send(kNtf | kRf, 0x06, {type, 0x00});   // on the host's request
        mSeq++;                                             // an answer that comes later is nobody's
        mFragments.clear();
        mState = type == kIdle ? State::IDLE : type == kSleep ? State::SLEEP : State::DISCOVERY;
        if (mState == State::DISCOVERY) again();
    }

    void again() { mActivateAt = nowMs() + (mActivated ? kAgainMs : 0); }

    bool wanted() const {
        if (!mTag) return false;
        switch (mTag->kind) {
            case AHL_NFC_ISO_DEP_B: return mPollB;
            case AHL_NFC_T5T: return mPollV;
            default: return mPollA;
        }
    }

    uint8_t protocol() const {
        switch (mTag->kind) {
            case AHL_NFC_T2T: return kProtoT2t;
            case AHL_NFC_MIFARE: return kMifare;
            case AHL_NFC_T5T: return kProtoT5t;
            default: return kProtoIsoDep;
        }
    }

    // RF_INTF_ACTIVATED_NTF of the tag there
    void activate(uint8_t interface) {
        const ahl_nfc_tag& t = *mTag;
        Bytes rf, act;
        uint8_t mode = kPollA;
        const Bytes uid(t.uid, t.uid + std::min<size_t>(t.uid_len, sizeof t.uid));
        if (t.kind == AHL_NFC_ISO_DEP_B) {
            mode = kPollB;
            rf.push_back(sizeof t.sensb);
            rf.insert(rf.end(), t.sensb, t.sensb + sizeof t.sensb);
            if (interface == kIsoDep) act = {1, t.attrib};
        } else if (t.kind == AHL_NFC_T5T) {
            mode = kPollV;
            rf = {0x00, 0x00};   // flags, DSFID
            rf.insert(rf.end(), uid.begin(), uid.end());
        } else {
            rf = {t.sens_res[0], t.sens_res[1], uint8_t(uid.size())};
            rf.insert(rf.end(), uid.begin(), uid.end());
            rf.insert(rf.end(), {1, t.sel_res});
            if (interface == kIsoDep) {   // the answer to select a PC/SC reader has used: only its historical bytes are the card's
                const uint8_t n = std::min<uint8_t>(t.hist_len, sizeof t.hist);
                act = {uint8_t(4 + n), 0x78, 0x80, 0xA0, 0x02};   // from T0 on
                act.insert(act.end(), t.hist, t.hist + n);
            }
        }
        Bytes b{1, interface, protocol(), mode, kMaxPayload, 1, uint8_t(rf.size())};
        b.insert(b.end(), rf.begin(), rf.end());
        b.insert(b.end(), {mode, 0, 0, uint8_t(act.size())});
        b.insert(b.end(), act.begin(), act.end());
        mInterface = interface;
        mState = State::ACTIVE;
        mActivated = true;
        mSeq++;
        send(kNtf | kRf, 0x05, b);
    }

    // a data packet of the stack
    void data(const Bytes& p) {
        send(kNtf | kCore, 0x06, {1, 0, 1});   // CORE_CONN_CREDITS: the buffer is free again
        if (mState != State::ACTIVE) return;
        mFragments.insert(mFragments.end(), p.begin() + 3, p.end());
        if (p[0] & kPbf) {
            if (mFragments.size() > AHL_NFC_MAX_DATA) mFragments.resize(AHL_NFC_MAX_DATA + 1);
            return;
        }
        const Bytes frame = std::move(mFragments);
        mFragments.clear();
        mSeq++;
        // an ISO-DEP card's frames below its protocol (the frame interface, an app's NfcA or NfcB) no PC/SC reader sends
        const bool below = protocolIsoDep() && mInterface != kIsoDep;
        if (below && isHalt(frame)) return;
        if (below && frame.size() == 5 && frame[0] == 0x50) { send(0, 0, {0x00}); return; }   // HLTB, which a card answers and the stack waits for
        if (!mThere || below || frame.size() > AHL_NFC_MAX_DATA) { noAnswer(); return; }
        toHelper(AHL_NFC_EXCHANGE, mSeq, 0, frame);
    }
    bool protocolIsoDep() const { return mTag && protocol() == kProtoIsoDep; }
    static bool isHalt(const Bytes& f) { return (f.size() == 2 && f[0] == 0x50) || (f.size() == 1 && f[0] == 0xC2); }
    void noAnswer() { send(kNtf | kCore, 0x08, {kRfTimeout, 0}); }   // CORE_INTERFACE_ERROR

    void reply(const ahl_nfc_msg& m, size_t n) {
        if (mState != State::ACTIVE || m.seq != mSeq) return;
        if (m.value == AHL_NFC_R_SILENT) return;
        if (m.value != AHL_NFC_R_OK && m.value != AHL_NFC_R_ACK) { noAnswer(); return; }
        Bytes b(m.data, m.data + n);
        if (mTag->kind == AHL_NFC_T2T || mTag->kind == AHL_NFC_T5T) b.push_back(m.value == AHL_NFC_R_ACK ? kAck4Bits : kOk);
        for (size_t at = 0;;) {
            const size_t k = std::min(b.size() - at, kMaxPayload);
            const bool more = at + k < b.size();
            send(more ? kPbf : 0, 0, Bytes(b.begin() + at, b.begin() + at + k));
            at += k;
            if (!more) return;
        }
    }

    // the tag is not there any more: what the stack still asks of it has no answer, so that its presence check ends the tag
    void forget() {
        mThere = false;
        mNext.reset();
        mActivated = false;
    }

    void reset() {
        mState = State::IDLE;
        mPollA = mPollB = mPollV = false;
        mFragments.clear();
        mSeq++;
        mActivated = false;
    }

    // whether the helper is to look for tags
    void want() {
        const bool polls = mCallback && mState != State::IDLE && (mPollA || mPollB || mPollV);
        if (polls) mReleaseAt = 0;
        else if (mPolling && mReleaseAt == 0) mReleaseAt = nowMs() + kReleaseMs;
        const bool on = mGate && (polls || (mPolling && mCallback && nowMs() < mReleaseAt));
        if (on == mPolling) return;
        mPolling = on;
        mReleaseAt = 0;
        if (!on) forget();
        LOG(INFO) << (on ? "looks for tags" : "leaves the reader alone");
        toHelper(AHL_NFC_POLL, 0, on, {});
    }

    void toHelper(uint32_t type, uint32_t seq, uint32_t value, const Bytes& d) {
        ahl_nfc_msg m{.type = type, .seq = seq, .value = value, .data = {}};
        memcpy(m.data, d.data(), d.size());
        const size_t n = AHL_NFC_HDR + d.size();
        if (mHelper < 0 || ::send(mHelper, &m, n, MSG_NOSIGNAL) != ssize_t(n)) {
            if (type == AHL_NFC_EXCHANGE) noAnswer();
        }
    }

    void fromHelper() {
        ahl_nfc_msg m;
        const ssize_t n = recv(mHelper, &m, sizeof m, MSG_DONTWAIT);
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
        if (n < AHL_NFC_HDR) {
            LOG(ERROR) << "the NFC helper ended: no reader";
            mHelper = -1;
            forget();
            return;
        }
        const size_t len = n - AHL_NFC_HDR;
        if (m.type == AHL_NFC_TAG && len == sizeof(ahl_nfc_tag) && mPolling) {
            ahl_nfc_tag t;
            memcpy(&t, m.data, sizeof t);
            // one that comes while the stack is still busy with the last waits until that one is done with
            if (mState == State::ACTIVE || mState == State::SLEEP) mThere = false;
            mNext = t;
            mActivated = false;
            mActivateAt = 0;
        } else if (m.type == AHL_NFC_GONE) {
            forget();
        } else if (m.type == AHL_NFC_REPLY) {
            reply(m, len);
        }
    }

    // a tag there while the stack polls is activated
    void step() {
        if (mReleaseAt != 0 && nowMs() >= mReleaseAt) want();
        if (mState != State::DISCOVERY) return;
        if (mNext) {
            mTag = mNext;
            mNext.reset();
            mThere = true;
        }
        if (!mThere || !wanted() || nowMs() < mActivateAt) return;
        const uint8_t p = protocol();
        activate(p == kProtoIsoDep ? kIsoDep : p == kMifare ? kMifare : kFrame);
    }

    int32_t timeout() const {
        int64_t at = mReleaseAt;
        if (mState == State::DISCOVERY && mThere && wanted() && (at == 0 || mActivateAt < at)) at = mActivateAt;
        if (at == 0) return -1;
        return int32_t(std::max<int64_t>(0, at - nowMs()));
    }

    void run() {
        for (;;) {
            pollfd p[2] = {{mWake, POLLIN, 0}, {mHelper, POLLIN, 0}};
            poll(p, mHelper < 0 ? 1 : 2, timeout());
            uint64_t k;
            (void)!read(mWake, &k, sizeof k);
            for (;;) {
                std::function<void()> f;
                {
                    std::lock_guard<std::mutex> lock(mMutex);
                    if (mQueue.empty()) break;
                    f = std::move(mQueue.front());
                    mQueue.pop_front();
                }
                f();
            }
            if (mHelper >= 0 && p[1].revents != 0) fromHelper();
            step();
        }
    }

    std::mutex mMutex;
    std::deque<std::function<void()>> mQueue;   // with mMutex; all below is the thread's
    int32_t mHelper;
    const int32_t mWake;
    std::shared_ptr<INfcClientCallback> mCallback;
    State mState = State::IDLE;
    bool mPollA = false, mPollB = false, mPollV = false;
    bool mGate = false;                  // an app's window is to be seen
    bool mPolling = false;               // what the helper was told last
    int64_t mReleaseAt = 0;              // when polling that stopped is over for the helper too
    std::optional<ahl_nfc_tag> mTag;     // the tag of the current or last activation
    std::optional<ahl_nfc_tag> mNext;    // one that came since
    bool mThere = false;                 // mTag is in the field
    bool mActivated = false;             // mTag was activated before
    int64_t mActivateAt = 0;
    uint8_t mInterface = kFrame;
    uint32_t mSeq = 0;
    Bytes mFragments;
};

class Nfc : public BnNfc {
  public:
    explicit Nfc(Controller& c) : mController(c), mDeath(AIBinder_DeathRecipient_new([](void* cookie) {
        Controller* k = static_cast<Controller*>(cookie);
        k->post([k] { k->drop(); });
    })) {}

    ScopedAStatus open(const std::shared_ptr<INfcClientCallback>& cb) override {
        if (!cb) return ScopedAStatus::fromServiceSpecificError(int32_t(NfcStatus::FAILED));
        AIBinder_linkToDeath(cb->asBinder().get(), mDeath.get(), &mController);
        std::lock_guard<std::mutex> lock(mMutex);
        mOpen = true;
        mController.post([this, cb] { mController.open(cb); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus close(NfcCloseType) override {
        std::lock_guard<std::mutex> lock(mMutex);
        if (!mOpen) return ScopedAStatus::fromServiceSpecificError(int32_t(NfcStatus::FAILED));
        mOpen = false;
        mController.post([this] { mController.close(); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus coreInitialized() override { return answer(NfcEvent::POST_INIT_CPLT); }
    ScopedAStatus factoryReset() override { return ScopedAStatus::ok(); }
    ScopedAStatus getConfig(NfcConfig* c) override {
        c->presenceCheckAlgorithm = PresenceCheckAlgorithm::ISO_DEP_NAK;
        // the numbers NXP's controllers use, of which only MIFARE's comes from here
        c->nfaProprietaryCfg = {.protocol18092Active = 0x05, .protocolBPrime = -1, .protocolDual = -1, .protocol15693 = 0x06,
                                .protocolKovio = int8_t(0x81), .protocolMifare = int8_t(kMifare), .discoveryPollKovio = 0x70,
                                .discoveryPollBPrime = -1, .discoveryListenBPrime = -1, .protocolChineseId = -1};
        c->maxIsoDepTransceiveLength = 261;   // short APDUs, which every reader carries
        return ScopedAStatus::ok();
    }
    ScopedAStatus powerCycle() override { return answer(NfcEvent::OPEN_CPLT); }
    ScopedAStatus preDiscover() override { return answer(NfcEvent::PRE_DISCOVER_CPLT); }
    ScopedAStatus write(const std::vector<uint8_t>& data, int32_t* n) override {
        std::lock_guard<std::mutex> lock(mMutex);
        *n = mOpen ? int32_t(data.size()) : 0;
        if (mOpen) mController.post([this, data] { mController.packet(data); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus setEnableVerboseLogging(bool enable) override {
        mVerbose = enable;
        return ScopedAStatus::ok();
    }
    ScopedAStatus isVerboseLoggingEnabled(bool* enabled) override {
        *enabled = mVerbose;
        return ScopedAStatus::ok();
    }
    ScopedAStatus controlGranted(NfcStatus* s) override {
        *s = NfcStatus::OK;
        return ScopedAStatus::ok();
    }

  private:
    ScopedAStatus answer(NfcEvent e) {
        std::lock_guard<std::mutex> lock(mMutex);
        if (!mOpen) return ScopedAStatus::fromServiceSpecificError(int32_t(NfcStatus::FAILED));
        mController.post([this, e] { mController.event(e); });
        return ScopedAStatus::ok();
    }

    Controller& mController;
    ndk::ScopedAIBinder_DeathRecipient mDeath;
    std::mutex mMutex;
    bool mOpen = false;
    std::atomic<bool> mVerbose = false;
};

// the broker's word whether an app's window is to be seen, followed for as long as the HAL runs
void followGate(Controller& c) {
    const prop_info* pi;
    while ((pi = __system_property_find(kGate)) == nullptr) sleep(1);
    for (uint32_t serial = 0;;) {
        struct Value { uint32_t serial; bool on; } v{};
        __system_property_read_callback(pi, [](void* cookie, const char*, const char* value, uint32_t s) {
            *static_cast<Value*>(cookie) = {s, strcmp(value, "1") == 0};
        }, &v);
        c.post([&c, on = v.on] { c.gate(on); });
        serial = v.serial;
        while (!__system_property_wait(pi, serial, &serial, nullptr)) {}
    }
}

}  // namespace

int main() {
    ABinderProcess_setThreadPoolMaxThreadCount(1);
    ABinderProcess_startThreadPool();
    // the helper's socket, if the helper started the HAL (box.sh hal)
    int32_t type = 0;
    socklen_t len = sizeof type;
    const bool helper = getsockopt(AHL_NFC_FD, SOL_SOCKET, SO_TYPE, &type, &len) == 0 && type == SOCK_SEQPACKET;
    if (!helper) LOG(ERROR) << "no NFC helper: no reader";
    static Controller controller(helper ? AHL_NFC_FD : -1);
    auto nfc = ndk::SharedRefBase::make<Nfc>(controller);
    const std::string instance = std::string(Nfc::descriptor) + "/default";
    if (AServiceManager_addService(nfc->asBinder().get(), instance.c_str()) != STATUS_OK) {
        LOG(ERROR) << "cannot add " << instance;   // no abort: a declared instance that is refused is the world's error
        return 1;
    }
    LOG(INFO) << "serving";
    std::thread(followGate, std::ref(controller)).detach();
    ABinderProcess_joinThreadPool();
    return 1;
}
