/*
 * The buffer request thread of AOSP's external camera HAL (ExternalCameraDeviceSession::BufferRequestThread, with
 * patch hardware/interfaces external-camera-late-buffers) against a cameraservice of this program (ICameraDeviceCallback) that answers
 * the HAL's requestStreamBuffers late or, until the program lets it, not at all.
 *
 * late: the first call is answered after 600 ms, those after it at once. The request's wait gives up after the HAL's
 * kReqProcTimeoutMs (132 ms); the request after it starts at once and waits for the one before at most as long, then ends
 * as a request whose buffers did not come. The late buffer goes back to cameraservice (returnStreamBuffers) exactly once
 * and is never a buffer of a later request; a request after the late answer gets its own buffer.
 *
 * absent: the first call is not answered. The request after it ends the same way within kReqProcTimeoutMs. Then the
 * session closes (the thread's requestExitAndWait, as ExternalCameraDeviceSession::closeImpl): it ends once the call
 * returns (cameraservice answers when its own wait for a buffer ends, 1 to 3 s), and that late buffer goes back once too.
 *
 * A step that does not end in 2 s is reported as hanging; the program then ends without waiting for it. rc 0: all held.
 */
#include <ExternalCameraDeviceSession.h>
#include <aidl/android/hardware/camera/device/BnCameraDeviceCallback.h>

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <future>
#include <map>
#include <mutex>
#include <optional>
#include <thread>
#include <unistd.h>

using namespace ::aidl::android::hardware::camera::device;
using ::aidl::android::hardware::common::NativeHandle;
using ::android::hardware::camera::device::implementation::ExternalCameraDeviceSession;
using ::android::hardware::camera::device::implementation::HalRequest;
using ::android::hardware::camera::device::implementation::HalStreamBuffer;
using ::android::hardware::camera::device::implementation::OutputThreadInterface;
using CamStatus = ::aidl::android::hardware::camera::common::Status;
using Clock = std::chrono::steady_clock;

static int failed = 0;
static void check(bool ok, const char* what, const std::string& detail = "") {
    printf("%s %s%s%s\n", ok ? "ok  " : "FAIL", what, detail.empty() ? "" : ": ", detail.c_str());
    fflush(stdout);
    if (!ok) failed++;
}
static long ms(Clock::time_point a, Clock::time_point b) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(b - a).count();
}

// cameraservice: each requestStreamBuffers gives one buffer of a new id per stream, after the delay of its call (-1: not
// until release()); returnStreamBuffers counts the ids it gets back
class Service : public BnCameraDeviceCallback {
  public:
    explicit Service(std::vector<int> delays) : mDelays(std::move(delays)) {}
    ndk::ScopedAStatus notify(const std::vector<NotifyMsg>&) override { return ndk::ScopedAStatus::ok(); }
    ndk::ScopedAStatus processCaptureResult(const std::vector<CaptureResult>&) override {
        return ndk::ScopedAStatus::ok();
    }
    ndk::ScopedAStatus requestStreamBuffers(const std::vector<BufferRequest>& reqs,
                                            std::vector<StreamBufferRet>* rets,
                                            BufferRequestStatus* st) override {
        std::unique_lock<std::mutex> lk(mLock);
        size_t call = mCalls++;
        int delay = call < mDelays.size() ? mDelays[call] : 0;
        if (delay < 0) {
            mCond.wait(lk, [this] { return mReleased; });
        } else if (delay > 0) {
            lk.unlock();
            std::this_thread::sleep_for(std::chrono::milliseconds(delay));
            lk.lock();
        }
        for (const auto& r : reqs) {
            StreamBuffer b;
            b.streamId = r.streamId;
            b.bufferId = ++mNextId;
            b.status = BufferStatus::OK;
            mGivenByCall[b.bufferId] = call;
            StreamBufferRet ret;
            ret.streamId = r.streamId;
            std::vector<StreamBuffer> one;   // (a StreamBuffer is not copied: its handles are file descriptors)
            one.push_back(std::move(b));
            ret.val.set<StreamBuffersVal::Tag::buffers>(std::move(one));
            rets->push_back(std::move(ret));
        }
        *st = BufferRequestStatus::OK;
        return ndk::ScopedAStatus::ok();
    }
    ndk::ScopedAStatus returnStreamBuffers(const std::vector<StreamBuffer>& bufs) override {
        std::lock_guard<std::mutex> lk(mLock);
        for (const auto& b : bufs) mReturned[b.bufferId]++;
        mCond.notify_all();
        return ndk::ScopedAStatus::ok();
    }
    void release() {
        std::lock_guard<std::mutex> lk(mLock);
        mReleased = true;
        mCond.notify_all();
    }
    // the buffers of call CALL: how often each came back (0 if none came back); wait at most 2 s for one
    std::vector<int> returnedOfCall(size_t call) {
        std::unique_lock<std::mutex> lk(mLock);
        auto any = [&] {
            for (auto& [id, c] : mGivenByCall)
                if (c == call && mReturned.count(id)) return true;
            return false;
        };
        mCond.wait_for(lk, std::chrono::seconds(2), any);
        std::vector<int> n;
        for (auto& [id, c] : mGivenByCall)
            if (c == call) n.push_back(mReturned.count(id) ? mReturned[id] : 0);
        return n;
    }
    int64_t callOf(int64_t id) {
        std::lock_guard<std::mutex> lk(mLock);
        return mGivenByCall.count(id) ? (int64_t)mGivenByCall[id] : -1;
    }
    int returnedTotal() {
        std::lock_guard<std::mutex> lk(mLock);
        int n = 0;
        for (auto& [id, c] : mReturned) n += c;
        return n;
    }

  private:
    std::mutex mLock;
    std::condition_variable mCond;
    std::vector<int> mDelays;
    size_t mCalls = 0;
    int64_t mNextId = 0;
    bool mReleased = false;
    std::map<int64_t, size_t> mGivenByCall;
    std::map<int64_t, int> mReturned;
};

// the session as the thread's parent: imports every buffer (the HAL's buffer cache is not under test here)
class Session : public OutputThreadInterface {
  public:
    CamStatus importBuffer(int32_t, uint64_t, buffer_handle_t, buffer_handle_t** out) override {
        *out = &mHandle;
        return CamStatus::OK;
    }
    void notifyError(int32_t, int32_t, ErrorCode) override {}
    CamStatus processCaptureRequestError(const std::shared_ptr<HalRequest>&, std::vector<NotifyMsg>*,
                                         std::vector<CaptureResult>*) override {
        return CamStatus::OK;
    }
    CamStatus processCaptureResult(std::shared_ptr<HalRequest>&) override { return CamStatus::OK; }
    ssize_t getJpegBufferSize(int32_t, int32_t) const override { return 0; }

  private:
    native_handle_t mNative{};
    buffer_handle_t mHandle = &mNative;
};

static std::vector<HalStreamBuffer> oneStream() {
    HalStreamBuffer b{};
    b.streamId = 0;
    b.bufPtr = nullptr;
    b.acquireFence = -1;
    return {b};
}

// FN on a thread of its own; its result, or nothing if it has not ended in 2 s (the thread is left to itself)
template <typename F>
static std::optional<int> within2s(F fn, long* took) {
    auto p = std::make_shared<std::promise<int>>();
    auto f = p->get_future();
    auto t0 = Clock::now();
    std::thread([p, fn] { p->set_value(fn()); }).detach();
    if (f.wait_for(std::chrono::seconds(2)) != std::future_status::ready) return std::nullopt;
    *took = ms(t0, Clock::now());
    return f.get();
}

static void late() {
    auto svc = ndk::SharedRefBase::make<Service>(std::vector<int>{600});
    auto session = std::make_shared<Session>();
    auto t = std::make_shared<ExternalCameraDeviceSession::BufferRequestThread>(session, svc);
    t->run();
    auto a = oneStream();
    auto t0 = Clock::now();
    int r = t->requestBufferStart(a);
    int w = t->waitForBufferRequestDone(&a);
    long wa = ms(t0, Clock::now());
    check(r == 0 && w != 0 && wa < 400, "late: the request's wait gives up (132 ms)",
          "start " + std::to_string(r) + " wait " + std::to_string(w) + " after " + std::to_string(wa) + " ms");
    long took = 0;
    auto b = oneStream();
    auto rb = within2s([&t, &b] { return t->requestBufferStart(b); }, &took);
    if (!rb) {
        check(false, "late: the request after it ends within 132 ms (+100 ms)", "still waiting after 2 s");
        _exit(1);   // a thread waits in the HAL; nothing after this can be told apart
    }
    check(*rb != 0 && took <= 232, "late: the request after it ends within 132 ms (+100 ms) as one whose buffers did not come",
          "start " + std::to_string(*rb) + " after " + std::to_string(took) + " ms");
    if (*rb == 0) t->waitForBufferRequestDone(&b);   // the HAL's way after a start (the old patch: it started late)
    std::this_thread::sleep_for(std::chrono::milliseconds(700));   // the late answer has come
    auto n = svc->returnedOfCall(0);
    check(n.size() == 1 && n[0] == 1, "late: the late buffer goes back to cameraservice exactly once",
          "times back: " + (n.empty() ? std::string("none") : std::to_string(n[0])));
    auto c = oneStream();
    r = t->requestBufferStart(c);
    w = r == 0 ? t->waitForBufferRequestDone(&c) : -1;
    int64_t call = w == 0 && !c.empty() ? svc->callOf(c[0].bufferId) : -1;
    check(r == 0 && w == 0 && call > 0, "late: a request after the late answer gets a buffer of its own (not the late one)",
          "start " + std::to_string(r) + " wait " + std::to_string(w) + " buffer of call " + std::to_string(call));
    t->requestExitAndWait();
    check(svc->returnedTotal() == (int)n.size(), "late: no other buffer went back",
          std::to_string(svc->returnedTotal()) + " back");
}

static void absent() {
    auto svc = ndk::SharedRefBase::make<Service>(std::vector<int>{-1});
    auto session = std::make_shared<Session>();
    auto t = std::make_shared<ExternalCameraDeviceSession::BufferRequestThread>(session, svc);
    t->run();
    auto a = oneStream();
    int r = t->requestBufferStart(a);
    int w = t->waitForBufferRequestDone(&a);
    check(r == 0 && w != 0, "absent: the request's wait gives up", "start " + std::to_string(r) + " wait " + std::to_string(w));
    long took = 0;
    auto b = oneStream();
    auto rb = within2s([&t, &b] { return t->requestBufferStart(b); }, &took);
    if (!rb) {
        check(false, "absent: the request after it ends within 132 ms (+100 ms)", "still waiting after 2 s");
        svc->release();
        _exit(1);
    }
    check(*rb != 0 && took <= 232, "absent: the request after it ends within 132 ms (+100 ms) as one whose buffers did not come",
          "start " + std::to_string(*rb) + " after " + std::to_string(took) + " ms");
    // the session closes; cameraservice answers 500 ms later
    std::thread([svc] { std::this_thread::sleep_for(std::chrono::milliseconds(500)); svc->release(); }).detach();
    auto rc = within2s([&t] { t->requestExitAndWait(); return 0; }, &took);
    check(rc.has_value() && took >= 400, "absent: the session's close ends once cameraservice answers",
          rc ? "after " + std::to_string(took) + " ms" : std::string("still closing after 2 s"));
    auto n = svc->returnedOfCall(0);
    check(n.size() == 1 && n[0] == 1, "absent: that late buffer goes back to cameraservice exactly once",
          "times back: " + (n.empty() ? std::string("none") : std::to_string(n[0])));
}

int main() {
    late();
    absent();
    printf("camerabuf: %d failed\n", failed);
    fflush(stdout);
    _exit(failed == 0 ? 0 : 1);
}
