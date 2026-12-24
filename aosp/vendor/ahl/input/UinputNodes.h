// Input devices that processes of the world make (/dev/uinput: VirtualDeviceManager, accessibility's mouse keys, a test world's shell).
// The kernel's would be devices of the whole machine, and the desktop would take their events. They are kept here instead: this is the
// kernel's part (uinput and the input core), in user space. A process reaches it through libahl_d_uinput (broker/jni/uinput_device.c), one
// connection a device; AOSP's EventHub opens the other end as an evdev node (frameworks/native platform-evdev-nodes).
#pragma once

#include <android-base/unique_fd.h>
#include <linux/input.h>

#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>

namespace android {

class UinputNodes {
public:
    struct Node;
    using Told = std::function<void(const std::string& path)>;
    // created, gone: a node came or went (this object's thread)
    UinputNodes(const char* socket, Told created, Told gone);
    bool has(const std::string& path) const;

private:
    // EventHub::NodeOps
    static int open(const char* path);
    static bool ioctl(int fd, unsigned int request, void* arg, int* result);

    void run();
    // a request or events of the process; false: the device ends
    bool take(const std::string& path, Node& n);

    const Told mCreated, mGone;
    base::unique_fd mListen;
    mutable std::mutex mLock;   // the nodes and what is in them; never held in mCreated or mGone
    std::map<std::string, std::shared_ptr<Node>> mNodes;
};

} // namespace android
