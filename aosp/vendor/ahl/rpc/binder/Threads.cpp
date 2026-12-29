// SPDX-License-Identifier: Apache-2.0
// Threads of RPC binder that end joined, and the notices of a session's end.
#define LOG_TAG "libbinder.RpcThreads"

#include "RpcExtension.h"

#include <binder/BpBinder.h>
#include <log/log.h>

#include "JvmUtils.h"
#include "RpcState.h"

#include <pthread.h>
#include <string.h>
#include <unistd.h>

#include <condition_variable>
#include <mutex>
#include <thread>

namespace android {

#ifndef BINDER_RPC_SINGLE_THREADED
namespace {
struct ThreadReaper {
    const pid_t pid = getpid();
    std::mutex mutex;
    std::condition_variable cv;
    std::vector<pthread_t> ended;
    std::vector<std::thread> endedThreads;
    bool running = false;
    bool startFailureLogged = false;

    static ThreadReaper& get() {
        static std::atomic<ThreadReaper*> current{nullptr};
        ThreadReaper* r = current.load();
        while (r == nullptr || r->pid != getpid()) {
            // After fork() the parent's is of no use: its thread is not in the child (it stays allocated).
            auto* fresh = new ThreadReaper;
            if (current.compare_exchange_strong(r, fresh)) return *fresh;
            delete fresh;
        }
        return *r;
    }

    // mutex held
    void startLocked() {
        if (running) return;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setstacksize(&attr, 64 * 1024);
        pthread_t thread;
        const int error = pthread_create(
                &thread, &attr,
                [](void* p) -> void* {
                    static_cast<ThreadReaper*>(p)->run();
                    return nullptr;
                },
                this);
        pthread_attr_destroy(&attr);
        if (error != 0) {
            // the ended threads wait for the next try
            ALOGE_IF(!startFailureLogged, "No thread to join the ended RPC threads: %s", strerror(error));
            startFailureLogged = true;
            return;
        }
        running = true;
    }

    void run() {
        pthread_setname_np(pthread_self(), "RpcReaper");
        std::unique_lock<std::mutex> l(mutex);
        while (true) {
            cv.wait(l, [&] { return !ended.empty() || !endedThreads.empty(); });
            std::vector<pthread_t> threads;
            std::vector<std::thread> stdThreads;
            threads.swap(ended);
            stdThreads.swap(endedThreads);
            l.unlock();
            for (pthread_t t : threads) pthread_join(t, nullptr);
            for (std::thread& t : stdThreads) t.join();
            l.lock();
        }
    }
};

struct StartArgs {
    std::function<void()> function;
};
} // namespace

int RpcExtension::startThread(std::function<void()> function) {
    auto* args = new StartArgs{std::move(function)};
    pthread_t thread;
    const int error = pthread_create(
            &thread, nullptr,
            [](void* p) -> void* {
                {
                    std::unique_ptr<StartArgs> a(static_cast<StartArgs*>(p));
                    a->function();
                }
                ThreadReaper& r = ThreadReaper::get();
                std::lock_guard<std::mutex> l(r.mutex);
                r.ended.push_back(pthread_self());
                r.startLocked();
                r.cv.notify_one();
                return nullptr;
            },
            args);
    if (error != 0) delete args;
    return error;
}

void RpcExtension::joinWhenEnded(RpcMaybeThread&& thread) {
    ThreadReaper& r = ThreadReaper::get();
    std::lock_guard<std::mutex> l(r.mutex);
    r.endedThreads.push_back(std::move(thread));
    r.startLocked();
    r.cv.notify_one();
}
#else
int RpcExtension::startThread(std::function<void()> function) {
    function();
    return 0;
}

void RpcExtension::joinWhenEnded(RpcMaybeThread&& thread) {
    thread.detach();
}
#endif // BINDER_RPC_SINGLE_THREADED

namespace {
// Attaches the thread to the Java VM while it lives, if it is not attached.
class JavaVmThread {
public:
    JavaVmThread() : mVm(isThreadAttachedToJVM() ? nullptr : getJavaVM()) {
#if (defined(__ANDROID__) || defined(__linux__)) && !defined(__ANDROID_RECOVERY__)
        JNIEnv* env;
        if (mVm != nullptr && mVm->AttachCurrentThread(&env, nullptr) != JNI_OK) {
            mVm = nullptr;
            mVmEnds = true;
        }
#endif
    }
    ~JavaVmThread() {
#if (defined(__ANDROID__) || defined(__linux__)) && !defined(__ANDROID_RECOVERY__)
        if (mVm != nullptr) mVm->DetachCurrentThread();
#endif
    }
    JavaVmThread(const JavaVmThread&) = delete;
    void operator=(const JavaVmThread&) = delete;
    // No Java object may be released or called on this thread.
    bool vmEnds() const { return mVmEnds; }

private:
    decltype(getJavaVM()) mVm;
    bool mVmEnds = false;
};

std::mutex& gNoticesMutex = *new std::mutex;
auto& gNotices = *new std::deque<std::function<void()>>; // with gNoticesMutex

void runNotices() {
    JavaVmThread java;
    while (true) {
        std::function<void()> notice;
        {
            std::lock_guard<std::mutex> l(gNoticesMutex);
            if (gNotices.empty()) return;
            notice = std::move(gNotices.front());
            gNotices.pop_front();
        }
        if (java.vmEnds()) {
            (void)new auto(std::move(notice)); // it may hold Java objects
            continue;
        }
        notice();
    }
}
} // namespace

void RpcExtension::postNotice(std::function<void()> notice) {
    {
        std::lock_guard<std::mutex> l(gNoticesMutex);
        gNotices.push_back(std::move(notice));
    }
    // Without a thread it waits for the one of the next notice, or for one that still runs.
    if (const int error = startThread(runNotices); error != 0) {
        ALOGE("No thread for the notice of an RPC session's end: %s", strerror(error));
    }
}

void RpcExtension::postObituaries(RpcSession& session, std::vector<sp<IBinder>>&& proxies) {
    if (proxies.empty()) return;
    // Not on the thread that finds the end, whose caller may hold its locks, as BR_DEAD_BINDER.
    postNotice([s = sp<RpcSession>::fromExisting(&session), binders = std::move(proxies)] {
        for (const auto& binder : binders) {
            if (binder->remoteBinder() && binder->remoteBinder()->getPrivateAccessor().rpcSession() == s) {
                binder->remoteBinder()->sendObituary();
            }
        }
    });
}

bool RpcExtension::releaseOnJavaThread(const std::function<void()>& release) {
    JavaVmThread java;
    if (java.vmEnds()) return false;
    release();
    return true;
}

} // namespace android
