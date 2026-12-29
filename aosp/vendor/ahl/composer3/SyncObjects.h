// DRM syncobjs for linux-drm-syncobj-v1: the composer's render server makes and reads them (vtest's DRM_SYNC commands, only of
// a server with --sync-objects), as this process has no DRM device.
#pragma once

#include <android-base/unique_fd.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

namespace aidl::android::hardware::graphics::composer3::impl {

class SyncObjects {
   public:
    struct Point {
        uint32_t handle;
        uint64_t point;
    };
    // nothing: a server without them, or a machine without a GPU
    static std::unique_ptr<SyncObjects> open();

    // a timeline, and its descriptor for the compositor
    bool make(uint32_t* handle, ::android::base::unique_fd* fd);
    void drop(uint32_t handle);
    bool signal(Point p);
    // until every point has its fence, at most to `until` (CLOCK_MONOTONIC, ns; 0: a look); others use the connection meanwhile
    bool wait(const std::vector<Point>& points, int64_t until);
    // the fences of points that have one
    bool fences(const std::vector<Point>& points, std::vector<::android::base::unique_fd>* out);
    bool works();

   private:
    bool put(const void* p, size_t n);
    bool get(void* p, size_t n);
    bool descriptor(::android::base::unique_fd* fd);   // an answer that is one
    bool create(uint32_t* handle);

    std::mutex mMu;   // an answer belongs to the command before it
    ::android::base::unique_fd mSocket;   // closed for good with the first failure: the server ends a connection with an error
    uint32_t mScratch = 0;   // a point's fence goes through it to its sync_file
};

}  // namespace aidl::android::hardware::graphics::composer3::impl
