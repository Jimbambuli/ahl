// AHL's fingerprint HAL (AHL 8.3 §8 Hardware: fprintd): AOSP's fingerprint HAL interface (android.hardware.biometrics.fingerprint
// V4, IFingerprint/default), whose sensor is the desktop's reader. FingerprintService (frameworks/base fingerprints-enrolled-by-the-host: the HAL's
// enrollments are the user's) talks to it as on a device; fprintd's answers come from the fingerprint helper (native/fprint.c:
// net.reactivated.Fprint on the system bus), which starts this HAL with a socket at AHL_FPRINT_FD (ahl_fprint.h).
//
// The fingers are enrolled at the desktop (owner's decision F1 of 18.12.2026): enumerateEnrollments lists fprintd's fingers
// of the user (a finger's number in fprintd's list is its enrollment id), enroll refuses with the product's vendor message
// (the framework's overlay: fingerprint_error_vendor), removeEnrollments is answered without removing anything at fprintd.
// authenticate verifies any enrolled finger with the device claimed (decision F3) until a match, a cancel or the lockout;
// the lockout is the HAL's, as AOSP's interface asks (5 failures: 30 s, 20: until resetLockout). The authentication token
// has no valid MAC (no shared secret with the world's KeyMint): keys bound to the user's authentication do not take it, so
// BiometricPrompt with a CryptoObject is a named limit (decision F2). The sensor is WEAK (class 2, the coordinator's decision
// of 18.12.2026): the match is the host's (fprintd), not that of a trusted environment, so no app gets BIOMETRIC_STRONG of
// it (BiometricManager: HW_NOT_PRESENT for it, as on a device whose sensor is weak). Android user 0 is the desktop's user;
// others have no fingers. Without the helper, fprintd or a device the HAL serves on and reports the sensor unavailable: it
// never ends by itself (no restart loop, R12d).

#define LOG_TAG "ahl_fingerprint"

#include <aidl/android/hardware/biometrics/common/BnCancellationSignal.h>
#include <aidl/android/hardware/biometrics/fingerprint/BnFingerprint.h>
#include <aidl/android/hardware/biometrics/fingerprint/BnSession.h>
#include <android-base/logging.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <time.h>

#include <condition_variable>
#include <deque>
#include <functional>
#include <mutex>
#include <thread>

#include "ahl_fprint.h"

namespace {

using namespace aidl::android::hardware::biometrics::fingerprint;
using aidl::android::hardware::biometrics::common::BnCancellationSignal;
using aidl::android::hardware::biometrics::common::ComponentInfo;
using aidl::android::hardware::biometrics::common::ICancellationSignal;
using aidl::android::hardware::biometrics::common::OperationContext;
using aidl::android::hardware::biometrics::common::SensorStrength;
using aidl::android::hardware::keymaster::HardwareAuthenticatorType;
using aidl::android::hardware::keymaster::HardwareAuthToken;
using ndk::ScopedAStatus;

constexpr int32_t kSensorId = 1;
constexpr int64_t kLockoutMs = 30000;        // CDD 7.3.10: at least 30 s after 5 failures
constexpr int32_t kTimedThreshold = 5;
constexpr int32_t kPermanentThreshold = 20;

int64_t nowMs() {
    timespec t;
    clock_gettime(CLOCK_BOOTTIME, &t);
    return int64_t(t.tv_sec) * 1000 + t.tv_nsec / 1000000;
}

// The callbacks to the framework run one after another on a thread of their own, never inside a call of the framework (as
// AOSP's example HAL answers on its worker thread)
class Worker {
  public:
    Worker() : mThread([this] { run(); }) { mThread.detach(); }
    void post(std::function<void()> f) {
        std::lock_guard<std::mutex> lock(mMutex);
        mQueue.push_back(std::move(f));
        mCond.notify_one();
    }

  private:
    void run() {
        for (;;) {
            std::function<void()> f;
            {
                std::unique_lock<std::mutex> lock(mMutex);
                mCond.wait(lock, [this] { return !mQueue.empty(); });
                f = std::move(mQueue.front());
                mQueue.pop_front();
            }
            f();
        }
    }
    std::mutex mMutex;
    std::condition_variable mCond;
    std::deque<std::function<void()>> mQueue;
    std::thread mThread;
};

class Session;

// What the HAL knows, for all sessions (the framework has one at a time): the helper's socket, the fingers, the lockout and
// the verification in progress
struct State {
    std::mutex mutex;
    int32_t fd = -1;                  // the helper's socket, -1: none (no helper, or it ended)
    uint32_t fingers = 0;             // fprintd's enrolled fingers, bit N-1 for finger N, as last listed
    uint32_t generation = 0;          // of the authenticator id (invalidateAuthenticatorId)
    int32_t pendingLists = 0;         // enumerations waiting for the helper's list
    std::shared_ptr<Session> session; // the framework's session
    uint32_t op = 0;                  // the last verification's number
    bool verifying = false;           // it runs
    int64_t operationId = 0;          // its challenge (the token's)
    int32_t failed = 0, failedTimed = 0;
    bool permanent = false;
    int64_t lockoutStart = 0;         // of a timed lockout, 0: none
    Worker worker;

    void send(uint32_t type, uint32_t o) {   // with mutex
        if (fd < 0) return;
        const ahl_fprint_msg m = {.type = type, .op = o};
        if (::send(fd, &m, sizeof m, MSG_NOSIGNAL) != ssize_t(sizeof m)) PLOG(ERROR) << "send";
    }
    std::vector<int32_t> ids() const {   // with mutex
        std::vector<int32_t> r;
        for (int32_t f = 1; f <= AHL_FPRINT_NFINGERS; f++) if (fingers & (1u << (f - 1))) r.push_back(f);
        return r;
    }
    // a key bound to the user's authentication is invalidated when the enrolled fingers change (keystore compares it)
    int64_t authenticatorId() const {   // with mutex
        return fingers == 0 ? 0 : int64_t(0x41484c0000000000LL | (int64_t(generation & 0xffff) << 16) | fingers);
    }
    int64_t lockoutLeft() {   // with mutex: a timed lockout's ms left, 0: none (one that has passed ends)
        if (lockoutStart == 0) return 0;
        const int64_t left = lockoutStart + kLockoutMs - nowMs();
        if (left > 0) return left;
        lockoutStart = 0; failedTimed = 0;
        return 0;
    }
};
State state;

class CancellationSignal : public BnCancellationSignal {
  public:
    explicit CancellationSignal(std::function<void()> cancel) : mCancel(std::move(cancel)) {}
    ScopedAStatus cancel() override { mCancel(); return ScopedAStatus::ok(); }

  private:
    std::function<void()> mCancel;
};

std::shared_ptr<ICancellationSignal> noCancel() { return ndk::SharedRefBase::make<CancellationSignal>([] {}); }

class Session : public BnSession {
  public:
    Session(int32_t userId, std::shared_ptr<ISessionCallback> cb) : mUserId(userId), mCb(std::move(cb)) {}
    std::shared_ptr<ISessionCallback> cb() const { return mCb; }

    ScopedAStatus generateChallenge() override {
        uint64_t c;
        arc4random_buf(&c, sizeof c);
        post([c](ISessionCallback* cb) { cb->onChallengeGenerated(int64_t(c)); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus revokeChallenge(int64_t challenge) override {
        post([challenge](ISessionCallback* cb) { cb->onChallengeRevoked(challenge); });
        return ScopedAStatus::ok();
    }
    // Enrolled at the desktop (decision F1): the product's vendor message 0 says so (fingerprint_error_vendor)
    ScopedAStatus enroll(const HardwareAuthToken&, std::shared_ptr<ICancellationSignal>* out) override {
        LOG(INFO) << "enroll: the fingers are enrolled at the desktop";
        post([](ISessionCallback* cb) { cb->onError(Error::VENDOR, 0); });
        *out = noCancel();
        return ScopedAStatus::ok();
    }
    ScopedAStatus enrollWithContext(const HardwareAuthToken& hat, const OperationContext&, std::shared_ptr<ICancellationSignal>* out) override {
        return enroll(hat, out);
    }
    ScopedAStatus authenticate(int64_t operationId, std::shared_ptr<ICancellationSignal>* out) override;
    ScopedAStatus authenticateWithContext(int64_t operationId, const OperationContext&, std::shared_ptr<ICancellationSignal>* out) override {
        return authenticate(operationId, out);
    }
    // No detection of a finger without its verification (SensorProps: supportsDetectInteraction false)
    ScopedAStatus detectInteraction(std::shared_ptr<ICancellationSignal>* out) override {
        post([](ISessionCallback* cb) { cb->onError(Error::UNABLE_TO_PROCESS, 0); });
        *out = noCancel();
        return ScopedAStatus::ok();
    }
    ScopedAStatus detectInteractionWithContext(const OperationContext&, std::shared_ptr<ICancellationSignal>* out) override {
        return detectInteraction(out);
    }
    ScopedAStatus enumerateEnrollments() override;
    // Removal at the desktop only (decision F1): Android's request is answered, fprintd keeps the prints; the next enumeration
    // lists the finger again
    ScopedAStatus removeEnrollments(const std::vector<int32_t>& ids) override {
        LOG(INFO) << "removal of " << ids.size() << " enrollment(s) not done: the desktop's (fprintd keeps them)";
        post([ids](ISessionCallback* cb) { cb->onEnrollmentsRemoved(ids); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus getAuthenticatorId() override {
        int64_t id;
        {
            std::lock_guard<std::mutex> lock(state.mutex);
            id = mUserId == 0 ? state.authenticatorId() : 0;
        }
        post([id](ISessionCallback* cb) { cb->onAuthenticatorIdRetrieved(id); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus invalidateAuthenticatorId() override {
        int64_t id;
        {
            std::lock_guard<std::mutex> lock(state.mutex);
            state.generation++;
            id = mUserId == 0 ? state.authenticatorId() : 0;
        }
        post([id](ISessionCallback* cb) { cb->onAuthenticatorIdInvalidated(id); });
        return ScopedAStatus::ok();
    }
    // The framework resets the lockout after the user's credential (its token's MAC is not checked: no shared secret)
    ScopedAStatus resetLockout(const HardwareAuthToken&) override {
        {
            std::lock_guard<std::mutex> lock(state.mutex);
            state.failed = state.failedTimed = 0; state.permanent = false; state.lockoutStart = 0;
        }
        LOG(INFO) << "lockout reset";
        post([](ISessionCallback* cb) { cb->onLockoutCleared(); });
        return ScopedAStatus::ok();
    }
    ScopedAStatus close() override {
        {
            std::lock_guard<std::mutex> lock(state.mutex);
            if (state.verifying && state.session.get() == this) { state.verifying = false; state.send(AHL_FPRINT_STOP, state.op); }
        }
        post([](ISessionCallback* cb) { cb->onSessionClosed(); });
        return ScopedAStatus::ok();
    }
    // A reader of the desktop: no touch display, no pointer, no illumination
    ScopedAStatus onPointerDown(int32_t, int32_t, int32_t, float, float) override { return ScopedAStatus::ok(); }
    ScopedAStatus onPointerUp(int32_t) override { return ScopedAStatus::ok(); }
    ScopedAStatus onUiReady() override { return ScopedAStatus::ok(); }
    ScopedAStatus onPointerDownWithContext(const PointerContext&) override { return ScopedAStatus::ok(); }
    ScopedAStatus onPointerUpWithContext(const PointerContext&) override { return ScopedAStatus::ok(); }
    ScopedAStatus onContextChanged(const OperationContext&) override { return ScopedAStatus::ok(); }
    ScopedAStatus onPointerCancelWithContext(const PointerContext&) override { return ScopedAStatus::ok(); }
    ScopedAStatus setIgnoreDisplayTouches(bool) override { return ScopedAStatus::ok(); }

    void post(std::function<void(ISessionCallback*)> f) {
        std::shared_ptr<ISessionCallback> c = mCb;
        state.worker.post([c, f] { f(c.get()); });
    }
    const int32_t mUserId;

  private:
    std::shared_ptr<ISessionCallback> mCb;
};

ScopedAStatus Session::enumerateEnrollments() {
    std::lock_guard<std::mutex> lock(state.mutex);
    if (mUserId != 0 || state.fd < 0) {   // another user has no fingers; without the helper the last list (none at first)
        std::vector<int32_t> ids = mUserId == 0 ? state.ids() : std::vector<int32_t>();
        post([ids](ISessionCallback* cb) { cb->onEnrollmentsEnumerated(ids); });
        return ScopedAStatus::ok();
    }
    state.pendingLists++;
    state.send(AHL_FPRINT_LIST, 0);
    return ScopedAStatus::ok();
}

ScopedAStatus Session::authenticate(int64_t operationId, std::shared_ptr<ICancellationSignal>* out) {
    std::lock_guard<std::mutex> lock(state.mutex);
    *out = noCancel();
    if (state.permanent) {
        LOG(INFO) << "authenticate: locked out";
        post([](ISessionCallback* cb) { cb->onLockoutPermanent(); });
        return ScopedAStatus::ok();
    }
    if (const int64_t left = state.lockoutLeft(); left > 0) {
        LOG(INFO) << "authenticate: locked out for " << left << " ms";
        post([left](ISessionCallback* cb) { cb->onLockoutTimed(left); });
        return ScopedAStatus::ok();
    }
    if (mUserId != 0 || state.fd < 0) {
        LOG(INFO) << "authenticate: " << (mUserId != 0 ? "user without fingers" : "no fingerprint helper");
        post([](ISessionCallback* cb) { cb->onError(Error::HW_UNAVAILABLE, 0); });
        return ScopedAStatus::ok();
    }
    if (state.verifying) state.send(AHL_FPRINT_STOP, state.op);
    const uint32_t op = ++state.op;
    state.verifying = true;
    state.operationId = operationId;
    state.send(AHL_FPRINT_VERIFY, op);
    LOG(INFO) << "authenticate (op " << op << ")";
    *out = ndk::SharedRefBase::make<CancellationSignal>([op] {
        std::lock_guard<std::mutex> lock(state.mutex);
        if (!state.verifying || state.op != op) return;
        state.verifying = false;
        state.send(AHL_FPRINT_STOP, op);
        LOG(INFO) << "authenticate cancelled (op " << op << ")";
        if (state.session) state.session->post([](ISessionCallback* cb) { cb->onError(Error::CANCELED, 0); });
    });
    return ScopedAStatus::ok();
}

class Fingerprint : public BnFingerprint {
  public:
    ScopedAStatus getSensorProps(std::vector<SensorProps>* out) override {
        SensorProps p;
        p.commonProps.sensorId = kSensorId;
        p.commonProps.sensorStrength = SensorStrength::WEAK;   // the match is the host's: class 2 (see the head)
        p.commonProps.maxEnrollmentsPerUser = AHL_FPRINT_NFINGERS;
        p.commonProps.componentInfo = {ComponentInfo{.componentId = "fprintd", .softwareVersion = "AHL: the desktop's fprintd"}};
        p.sensorType = FingerprintSensorType::REAR;   // a reader of its own, neither in the display nor in a button
        p.sensorLocations = {SensorLocation{}};
        p.supportsNavigationGestures = false;
        p.supportsDetectInteraction = false;
        p.halHandlesDisplayTouches = false;
        p.halControlsIllumination = false;
        *out = {p};
        return ScopedAStatus::ok();
    }
    ScopedAStatus createSession(int32_t sensorId, int32_t userId, const std::shared_ptr<ISessionCallback>& cb,
                                std::shared_ptr<ISession>* out) override {
        if (cb == nullptr) return ScopedAStatus::fromExceptionCode(EX_NULL_POINTER);
        auto s = ndk::SharedRefBase::make<Session>(userId, cb);
        {
            std::lock_guard<std::mutex> lock(state.mutex);
            if (state.verifying) { state.verifying = false; state.send(AHL_FPRINT_STOP, state.op); }
            state.session = s;
        }
        LOG(INFO) << "session of sensor " << sensorId << " for user " << userId;
        *out = s;
        return ScopedAStatus::ok();
    }
};

// A timed lockout ends by itself: the framework hears it (its lockout cache keeps it until then)
void lockoutTimer(int64_t start) {
    std::thread([start] {
        std::this_thread::sleep_for(std::chrono::milliseconds(kLockoutMs));
        std::lock_guard<std::mutex> lock(state.mutex);
        if (state.lockoutStart != start || state.permanent) return;
        state.lockoutStart = 0; state.failedTimed = 0;
        LOG(INFO) << "lockout over";
        if (state.session) state.session->post([](ISessionCallback* cb) { cb->onLockoutCleared(); });
    }).detach();
}

Error errorOf(uint32_t status) {
    switch (status) {
        case AHL_FPRINT_NO_DEVICE: case AHL_FPRINT_BUSY: case AHL_FPRINT_DENIED: return Error::HW_UNAVAILABLE;
        default: return Error::UNABLE_TO_PROCESS;
    }
}

// A result of the helper for the verification op (with mutex)
void result(const ahl_fprint_msg& m) {
    if (!state.verifying || m.op != state.op || !state.session) return;   // one on its way when it was stopped
    const std::shared_ptr<Session> s = state.session;
    switch (m.value) {
        case AHL_FPRINT_R_MATCH: {
            state.verifying = false;
            state.failed = state.failedTimed = 0;
            // the finger fprintd verified; with "any" fprintd does not say which: the first enrolled
            int32_t id = m.finger;
            if (id == 0) { std::vector<int32_t> ids = state.ids(); id = ids.empty() ? 1 : ids[0]; }
            HardwareAuthToken hat;
            hat.challenge = state.operationId;
            hat.userId = 0;   // no secure user id of the world's gatekeeper: no key takes the token (decision F2)
            hat.authenticatorId = state.authenticatorId();
            hat.authenticatorType = HardwareAuthenticatorType::FINGERPRINT;
            hat.timestamp.milliSeconds = nowMs();
            hat.mac.assign(32, 0);   // no shared secret with the world's KeyMint: no valid MAC
            LOG(INFO) << "match (op " << m.op << ")";
            s->post([id, hat](ISessionCallback* cb) { cb->onAuthenticationSucceeded(id, hat); });
            return;
        }
        case AHL_FPRINT_R_NO_MATCH: {
            state.failed++; state.failedTimed++;
            LOG(INFO) << "no match (op " << m.op << "), " << state.failed << " in a row";
            s->post([](ISessionCallback* cb) { cb->onAuthenticationFailed(); });
            if (state.failed >= kPermanentThreshold) {
                state.permanent = true; state.verifying = false; state.send(AHL_FPRINT_STOP, m.op);
                LOG(INFO) << "locked out until reset";
                s->post([](ISessionCallback* cb) { cb->onLockoutPermanent(); });
            } else if (state.failedTimed >= kTimedThreshold) {
                state.lockoutStart = nowMs(); state.verifying = false; state.send(AHL_FPRINT_STOP, m.op);
                LOG(INFO) << "locked out for " << kLockoutMs << " ms";
                s->post([](ISessionCallback* cb) { cb->onLockoutTimed(kLockoutMs); });
                lockoutTimer(state.lockoutStart);
            }
            return;
        }
        case AHL_FPRINT_R_RETRY_SCAN: case AHL_FPRINT_R_REMOVE_AND_RETRY:
            s->post([](ISessionCallback* cb) { cb->onAcquired(AcquiredInfo::INSUFFICIENT, 0); });
            return;
        case AHL_FPRINT_R_SWIPE_TOO_SHORT:
            s->post([](ISessionCallback* cb) { cb->onAcquired(AcquiredInfo::TOO_FAST, 0); });
            return;
        case AHL_FPRINT_R_NOT_CENTERED:
            s->post([](ISessionCallback* cb) { cb->onAcquired(AcquiredInfo::PARTIAL, 0); });
            return;
        default: {   // the verification ended without a result: the device gone, fprintd gone, busy, refused
            state.verifying = false;
            const Error e = m.value == AHL_FPRINT_R_DISCONNECTED ? Error::HW_UNAVAILABLE
                            : m.value == AHL_FPRINT_R_ERROR      ? errorOf(m.status)
                                                                 : Error::UNABLE_TO_PROCESS;
            LOG(INFO) << "verification ended: result " << m.value << " status " << m.status << " (op " << m.op << ")";
            s->post([e](ISessionCallback* cb) { cb->onError(e, 0); });
        }
    }
}

// The helper's messages, until it ends; then the HAL serves on without it (the sensor unavailable)
void readHelper() {
    ahl_fprint_msg m;
    while (recv(state.fd, &m, sizeof m, 0) == ssize_t(sizeof m)) {
        std::lock_guard<std::mutex> lock(state.mutex);
        if (m.type == AHL_FPRINT_FINGERS) {
            if (m.status == AHL_FPRINT_OK) state.fingers = m.value & ((1u << AHL_FPRINT_NFINGERS) - 1);
            else LOG(INFO) << "no list of the fingers (status " << m.status << "): the last one";
            LOG(INFO) << "fingers " << state.ids().size();
            const std::vector<int32_t> ids = state.ids();
            for (; state.pendingLists > 0; state.pendingLists--)
                if (state.session) state.session->post([ids](ISessionCallback* cb) { cb->onEnrollmentsEnumerated(ids); });
        } else if (m.type == AHL_FPRINT_RESULT) {
            result(m);
        }
    }
    std::lock_guard<std::mutex> lock(state.mutex);
    LOG(ERROR) << "the fingerprint helper ended: the sensor is unavailable";
    state.fd = -1;
    const std::vector<int32_t> ids = state.ids();
    for (; state.pendingLists > 0; state.pendingLists--)
        if (state.session) state.session->post([ids](ISessionCallback* cb) { cb->onEnrollmentsEnumerated(ids); });
    if (state.verifying && state.session) {
        state.verifying = false;
        state.session->post([](ISessionCallback* cb) { cb->onError(Error::HW_UNAVAILABLE, 0); });
    }
}

}  // namespace

int main() {
    ABinderProcess_setThreadPoolMaxThreadCount(1);
    ABinderProcess_startThreadPool();
    // the helper's socket, if the helper started the HAL (box.sh hal; without it, AHL built without GIO, none)
    int32_t type = 0;
    socklen_t len = sizeof type;
    if (getsockopt(AHL_FPRINT_FD, SOL_SOCKET, SO_TYPE, &type, &len) == 0 && type == SOCK_SEQPACKET) state.fd = AHL_FPRINT_FD;
    else LOG(ERROR) << "no fingerprint helper: the sensor is unavailable";
    auto fp = ndk::SharedRefBase::make<Fingerprint>();
    const std::string instance = std::string(Fingerprint::descriptor) + "/default";
    if (AServiceManager_addService(fp->asBinder().get(), instance.c_str()) != STATUS_OK) {
        LOG(ERROR) << "cannot add " << instance;   // no abort: a declared instance that is refused is the world's error
        return 1;
    }
    LOG(INFO) << "ahl_fingerprint: serving";
    if (state.fd >= 0) std::thread(readHelper).detach();
    ABinderProcess_joinThreadPool();
    return 1;
}
