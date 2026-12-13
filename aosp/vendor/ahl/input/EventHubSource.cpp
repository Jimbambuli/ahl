// The reader's events from AHL's Wayland bridge instead of /dev/input (AHL draft §9): InputReader with all its mappers and the
// InputDispatcher stay AOSP's; this is the EventHubInterface below them (InputManager.cpp loads it by ro.input.event_hub_library,
// patch frameworks-native-0013). The bridge is the desktop's only Wayland client: it connects to a seqpacket socket
// (ro.input.event_hub_socket) and sends the seat's input as evdev events of two devices, a touch screen and a keyboard
// (wl_keyboard key codes are evdev codes). The desktop's pointer is a mouse tool on the touch screen (BTN_TOOL_MOUSE, as an
// absolute mouse or a tablet's puck): it hovers where the pointer is, its buttons are the mouse's (BTN_LEFT ...) and press
// there, its wheel (REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES) scrolls there (patch frameworks-native-0029, §9). Like AOSP's EventHub it also reports the
// virtual keyboard (VIRTUAL_KEYBOARD_ID, Virtual.kcm) that KeyCharacterMap.load(VIRTUAL_KEYBOARD) and key injection use.
// Nothing here needs /dev/input, epoll wake ups or CAP_BLOCK_SUSPEND: AOSP's EventHub is never made.
// The mouse tool is an absolute mouse (frameworks-native-0032): PointerChoreographer gives it a pointer, whose controller this
// library makes (createPointerController, by the same property). The desktop draws that pointer: the controller sends the icon
// the window under it chose to the bridge on the same socket, as a shape of the desktop's pointer theme (cursor-shape-v1), or
// as an app's own bitmap (PointerIcon.create). Android's pointer images are never drawn.
#include <EventHub.h>
#include <PointerControllerInterface.h>
#include <SpriteIcon.h>
#include <android-base/logging.h>
#include <android-base/properties.h>
#include <android-base/stringprintf.h>
#include <android-base/unique_fd.h>
#include <input/InputDevice.h>
#include <input/KeyCharacterMap.h>
#include <input/KeyLayoutMap.h>
#include <input/Keyboard.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <utils/Timers.h>

#include <cmath>
#include <cstring>
#include <mutex>

namespace android {
namespace {

// one event of the bridge (vendor/ahl/composer3, the same layout)
struct WireEvent {
    int64_t when;   // CLOCK_MONOTONIC ns
    int32_t device;
    int32_t type, code, value;
};

constexpr int32_t kTouch = 1, kKeyboard = 2, kVirtual = ReservedInputDeviceId::VIRTUAL_KEYBOARD_ID;

// the pointer the bridge shows over Android's windows (the other way on the socket, one message each): a shape of
// wp_cursor_shape_device_v1 (1 default ... 34 zoom_out), kHidden, or kOwnBitmap: an app's own bitmap, whose pixels come with
// the message as a memfd (SCM_RIGHTS; premultiplied ARGB8888, width * 4 bytes a row, display pixels)
struct WirePointer {
    int32_t shape;
    int32_t width, height, hotX, hotY;
};
constexpr int32_t kHidden = 0, kDefault = 1, kOwnBitmap = -1;

// PointerIcon's types as the desktop's shapes (the names of cursor-shape-v1, as CSS cursors). Types without a shape of their
// own (HANDWRITING) are the default pointer.
int32_t shapeOf(PointerIconStyle style) {
    switch (style) {
        case PointerIconStyle::TYPE_NULL: return kHidden;
        case PointerIconStyle::TYPE_CONTEXT_MENU: return 2;
        case PointerIconStyle::TYPE_HELP: return 3;
        case PointerIconStyle::TYPE_HAND: return 4;   // pointer
        case PointerIconStyle::TYPE_WAIT: return 6;
        case PointerIconStyle::TYPE_CELL: return 7;
        case PointerIconStyle::TYPE_CROSSHAIR: return 8;
        case PointerIconStyle::TYPE_TEXT: return 9;
        case PointerIconStyle::TYPE_VERTICAL_TEXT: return 10;
        case PointerIconStyle::TYPE_ALIAS: return 11;
        case PointerIconStyle::TYPE_COPY: return 12;
        case PointerIconStyle::TYPE_NO_DROP: return 14;
        case PointerIconStyle::TYPE_GRAB: return 16;
        case PointerIconStyle::TYPE_GRABBING: return 17;
        case PointerIconStyle::TYPE_HORIZONTAL_DOUBLE_ARROW: return 26;   // ew_resize
        case PointerIconStyle::TYPE_VERTICAL_DOUBLE_ARROW: return 27;     // ns_resize
        case PointerIconStyle::TYPE_TOP_RIGHT_DOUBLE_ARROW: return 28;    // nesw_resize
        case PointerIconStyle::TYPE_TOP_LEFT_DOUBLE_ARROW: return 29;     // nwse_resize
        case PointerIconStyle::TYPE_ALL_SCROLL: return 32;
        case PointerIconStyle::TYPE_ZOOM_IN: return 33;
        case PointerIconStyle::TYPE_ZOOM_OUT: return 34;
        default: return kDefault;   // ARROW, NOT_SPECIFIED, HANDWRITING
    }
}

class EventHubSource : public EventHubInterface {
public:
    EventHubSource() {
        mWidth = base::GetIntProperty<int32_t>("ro.input.event_hub_width", 720);
        mHeight = base::GetIntProperty<int32_t>("ro.input.event_hub_height", 1280);
        const std::string path = base::GetProperty("ro.input.event_hub_socket", "/dev/socket/desktop/input");
        mWake.reset(eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC));
        mListen.reset(socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0));
        sockaddr_un a{.sun_family = AF_UNIX};
        strncpy(a.sun_path, path.c_str(), sizeof(a.sun_path) - 1);
        unlink(path.c_str());
        if (bind(mListen.get(), reinterpret_cast<sockaddr*>(&a), sizeof(a)) != 0 || listen(mListen.get(), 1) != 0)
            PLOG(FATAL) << "event hub source: " << path;
        mKeyboardId.name = "AHL Wayland keyboard";
        mKeyboardId.descriptor = "ahl-wayland-keyboard";
        mTouchId.name = "AHL Wayland pointer";
        mTouchId.descriptor = "ahl-wayland-pointer";
        if (mKeyMap.load(mKeyboardId, nullptr) != OK) LOG(ERROR) << "event hub source: no key map (Generic.kl/kcm)";
        // as EventHub::createVirtualKeyboardLocked
        mVirtualId.name = "Virtual";
        mVirtualId.uniqueId = "<virtual>";
        mVirtualId.descriptor = "ahl-virtual-keyboard";
        if (mVirtualMap.load(mVirtualId, nullptr) != OK) LOG(ERROR) << "event hub source: no key map (Virtual.kcm)";
        mTouchConfig.addProperty("touch.deviceType", "touchScreen");
        LOG(INFO) << "event hub source: " << path << ", touch screen " << mWidth << "x" << mHeight << " and a keyboard";
    }

    void setTracer(std::shared_ptr<InputReaderTracer>) override {}

    ftl::Flags<InputDeviceClass> getDeviceClasses(RawDeviceId id) const override {
        if (id == kTouch) return InputDeviceClass::TOUCH;
        if (id == kKeyboard) return ftl::Flags<InputDeviceClass>(InputDeviceClass::KEYBOARD) | InputDeviceClass::ALPHAKEY;
        if (id == kVirtual)
            return ftl::Flags<InputDeviceClass>(InputDeviceClass::KEYBOARD) | InputDeviceClass::ALPHAKEY | InputDeviceClass::DPAD |
                    InputDeviceClass::VIRTUAL;
        return {};
    }
    InputDeviceIdentifier getDeviceIdentifier(RawDeviceId id) const override {
        return id == kTouch ? mTouchId : id == kKeyboard ? mKeyboardId : id == kVirtual ? mVirtualId : InputDeviceIdentifier();
    }
    int32_t getDeviceControllerNumber(RawDeviceId) const override { return 0; }
    std::optional<PropertyMap> getConfiguration(RawDeviceId id) const override {
        if (id == kTouch) return mTouchConfig;
        return std::nullopt;
    }
    std::optional<RawAbsoluteAxisInfo> getAbsoluteAxisInfo(RawDeviceId id, int axis) const override {
        if (id != kTouch) return std::nullopt;
        if (axis == ABS_X) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = mWidth - 1};
        if (axis == ABS_Y) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = mHeight - 1};
        return std::nullopt;
    }
    bool hasRelativeAxis(RawDeviceId id, int axis) const override {   // the pointer's wheel (CursorScrollAccumulator)
        return id == kTouch && (axis == REL_WHEEL || axis == REL_HWHEEL || axis == REL_WHEEL_HI_RES || axis == REL_HWHEEL_HI_RES);
    }
    bool hasInputProperty(RawDeviceId id, int property) const override { return id == kTouch && property == INPUT_PROP_DIRECT; }
    bool hasMscEvent(RawDeviceId, int) const override { return false; }
    void setKeyRemapping(RawDeviceId, const std::map<int32_t, int32_t>&) const override {}
    status_t mapKey(RawDeviceId id, int32_t scanCode, int32_t usageCode, int32_t metaState, int32_t* outKeycode,
                    int32_t* outMetaState, uint32_t* outFlags) const override {
        // as EventHub::mapKey: the key layout, then the character map's key behavior
        const KeyMap* map = keyMap(id);
        if (map == nullptr || !map->haveKeyLayout()) return NAME_NOT_FOUND;
        if (map->keyLayoutMap->mapKey(scanCode, usageCode, outKeycode, outFlags) != OK) return NAME_NOT_FOUND;
        *outMetaState = metaState;
        if (map->keyCharacterMap) std::tie(*outKeycode, *outMetaState) = map->keyCharacterMap->applyKeyBehavior(*outKeycode, metaState);
        return OK;
    }
    status_t mapAxis(RawDeviceId, int32_t, AxisInfo*) const override { return NAME_NOT_FOUND; }
    void setExcludedDevices(const std::vector<std::string>&) override {}

    std::vector<RawEvent> getEvents(int timeoutMillis) override {
        std::vector<RawEvent> events;
        const nsecs_t now = systemTime(SYSTEM_TIME_MONOTONIC);
        if (!mAdded) {   // the devices exist from the start; the bridge may connect later
            mAdded = true;
            events.push_back({.when = now, .deviceId = kTouch, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kKeyboard, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kVirtual, .type = DEVICE_ADDED});
            return events;
        }
        pollfd p[3] = {{mWake.get(), POLLIN, 0}, {mListen.get(), POLLIN, 0}, {mClient.get(), POLLIN, 0}};
        if (poll(p, mClient.ok() ? 3 : 2, timeoutMillis) <= 0) return events;
        if (p[0].revents) { uint64_t v; (void)read(mWake.get(), &v, sizeof(v)); }
        if (p[1].revents & POLLIN) {
            std::scoped_lock l(mClientLock);
            mClient.reset(accept4(mListen.get(), nullptr, nullptr, SOCK_CLOEXEC | SOCK_NONBLOCK));
            LOG(INFO) << "event hub source: the bridge connected";
            sendPointerLocked();
        }
        if (!mClient.ok() || !(p[2].revents & (POLLIN | POLLHUP))) return events;
        WireEvent w[64];
        const ssize_t n = recv(mClient.get(), w, sizeof(w), 0);
        if (n <= 0) {
            LOG(INFO) << "event hub source: the bridge went";
            std::scoped_lock l(mClientLock);
            mClient.reset();
            return events;
        }
        const nsecs_t read = systemTime(SYSTEM_TIME_MONOTONIC);
        for (size_t i = 0; i < static_cast<size_t>(n) / sizeof(WireEvent); i++) {
            if (w[i].device != kTouch && w[i].device != kKeyboard) continue;
            if (w[i].type == EV_KEY && w[i].device == kKeyboard) {
                std::scoped_lock l(mLock);
                if (w[i].value) mDown.insert(w[i].code); else mDown.erase(w[i].code);
            }
            events.push_back({.when = w[i].when, .readTime = read, .deviceId = w[i].device, .type = w[i].type,
                              .code = w[i].code, .value = w[i].value});
        }
        return events;
    }
    std::vector<TouchVideoFrame> getVideoFrames(RawDeviceId) override { return {}; }
    base::Result<std::pair<InputDeviceSensorType, int32_t>> mapSensor(RawDeviceId, int32_t) const override {
        return base::ResultError("no sensors", NAME_NOT_FOUND);
    }
    std::vector<int32_t> getRawBatteryIds(RawDeviceId) const override { return {}; }
    std::optional<RawBatteryInfo> getRawBatteryInfo(RawDeviceId, int32_t) const override { return std::nullopt; }
    std::vector<int32_t> getRawLightIds(RawDeviceId) const override { return {}; }
    std::optional<RawLightInfo> getRawLightInfo(RawDeviceId, int32_t) const override { return std::nullopt; }
    std::optional<int32_t> getLightBrightness(RawDeviceId, int32_t) const override { return std::nullopt; }
    void setLightBrightness(RawDeviceId, int32_t, int32_t) override {}
    std::optional<std::unordered_map<LightColor, int32_t>> getLightIntensities(RawDeviceId, int32_t) const override {
        return std::nullopt;
    }
    void setLightIntensities(RawDeviceId, int32_t, std::unordered_map<LightColor, int32_t>) override {}
    std::optional<RawLayoutInfo> getRawLayoutInfo(RawDeviceId) const override { return std::nullopt; }
    int32_t getScanCodeState(RawDeviceId id, int32_t scanCode) const override {
        std::scoped_lock l(mLock);
        return id == kKeyboard && mDown.count(scanCode) ? AKEY_STATE_DOWN : AKEY_STATE_UP;
    }
    int32_t getKeyCodeState(RawDeviceId id, int32_t keyCode) const override {
        if (id != kKeyboard || !mKeyMap.haveKeyLayout()) return AKEY_STATE_UNKNOWN;
        std::scoped_lock l(mLock);
        for (int32_t s : mKeyMap.keyLayoutMap->findScanCodesForKey(keyCode))
            if (mDown.count(s)) return AKEY_STATE_DOWN;
        return AKEY_STATE_UP;
    }
    int32_t getSwitchState(RawDeviceId, int32_t) const override { return AKEY_STATE_UNKNOWN; }
    std::optional<int32_t> getAbsoluteAxisValue(RawDeviceId, int32_t) const override { return std::nullopt; }
    base::Result<std::vector<int32_t>> getMtSlotValues(RawDeviceId, int32_t, size_t) const override {
        return base::ResultError("no multi-touch", NAME_NOT_FOUND);
    }
    int32_t getKeyCodeForKeyLocation(RawDeviceId, int32_t locationKeyCode) const override { return locationKeyCode; }
    bool markSupportedKeyCodes(RawDeviceId id, const std::vector<int32_t>& keyCodes, uint8_t* outFlags) const override {
        const KeyMap* map = keyMap(id);
        if (map == nullptr || !map->haveKeyLayout()) return false;
        for (size_t i = 0; i < keyCodes.size(); i++)
            if (!map->keyLayoutMap->findScanCodesForKey(keyCodes[i]).empty()) outFlags[i] = 1;
        return true;
    }
    bool hasScanCode(RawDeviceId id, int32_t scanCode) const override {
        // the touch screen's: BTN_TOUCH (SingleTouchInputMapper), the mouse tool and the mouse's buttons (TouchButtonAccumulator,
        // CursorButtonAccumulator)
        if (id == kTouch) return scanCode == BTN_TOUCH || scanCode == BTN_TOOL_MOUSE || (scanCode >= BTN_MOUSE && scanCode <= BTN_TASK);
        return id == kKeyboard && scanCode > 0 && scanCode < BTN_MISC;
    }
    bool hasKeyCode(RawDeviceId id, int32_t keyCode) const override {
        const KeyMap* map = keyMap(id);
        return map != nullptr && map->haveKeyLayout() && !map->keyLayoutMap->findScanCodesForKey(keyCode).empty();
    }
    bool hasLed(RawDeviceId, int32_t) const override { return false; }
    void setLedState(RawDeviceId, int32_t, bool) override {}
    void getVirtualKeyDefinitions(RawDeviceId, std::vector<VirtualKeyDefinition>&) const override {}
    const std::shared_ptr<KeyCharacterMap> getKeyCharacterMap(RawDeviceId id) const override {
        const KeyMap* map = keyMap(id);
        return map != nullptr ? map->keyCharacterMap : nullptr;
    }
    bool setKeyboardLayoutOverlay(RawDeviceId, std::shared_ptr<KeyCharacterMap>) override { return false; }
    void vibrate(RawDeviceId, const VibrationElement&) override {}
    void cancelVibrate(RawDeviceId) override {}
    std::vector<int32_t> getVibratorIds(RawDeviceId) const override { return {}; }
    std::optional<int32_t> getBatteryCapacity(RawDeviceId, int32_t) const override { return std::nullopt; }
    std::optional<int32_t> getBatteryStatus(RawDeviceId, int32_t) const override { return std::nullopt; }
    void requestReopenDevices() override {}
    void wake() override { uint64_t one = 1; (void)write(mWake.get(), &one, sizeof(one)); }
    void dump(std::string& dump) const override {
        dump += "Event Hub State (AHL Wayland bridge):\n";
        dump += mClient.ok() ? "  bridge connected\n" : "  bridge not connected\n";
    }
    void monitor() const override {}

    // the pointer the bridge shows (the pointer controller): sent now and to a bridge that connects later
    void pointer(const WirePointer& w, base::unique_fd pixels) {
        std::scoped_lock l(mClientLock);
        mPointer = w;
        mPixels = std::move(pixels);
        sendPointerLocked();
    }

    bool isDeviceEnabled(RawDeviceId id) const override { return id == kTouch || id == kKeyboard || id == kVirtual; }
    status_t enableDevice(RawDeviceId) override { return OK; }
    status_t disableDevice(RawDeviceId) override { return OK; }
    std::filesystem::path getSysfsRootPath(RawDeviceId) const override { return {}; }
    void sysfsNodeChanged(const std::string&) override {}
    bool setKernelWakeEnabled(RawDeviceId, bool) override { return false; }

private:
    const KeyMap* keyMap(RawDeviceId id) const {
        return id == kKeyboard ? &mKeyMap : id == kVirtual ? &mVirtualMap : nullptr;
    }

    void sendPointerLocked() {
        if (!mClient.ok()) return;
        iovec v{.iov_base = &mPointer, .iov_len = sizeof(mPointer)};
        alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int))] = {};
        msghdr m{.msg_iov = &v, .msg_iovlen = 1};
        if (mPointer.shape == kOwnBitmap && mPixels.ok()) {
            m.msg_control = control;
            m.msg_controllen = sizeof(control);
            cmsghdr* c = CMSG_FIRSTHDR(&m);
            c->cmsg_level = SOL_SOCKET;
            c->cmsg_type = SCM_RIGHTS;
            c->cmsg_len = CMSG_LEN(sizeof(int));
            const int fd = mPixels.get();
            memcpy(CMSG_DATA(c), &fd, sizeof(fd));
        }
        if (sendmsg(mClient.get(), &m, MSG_NOSIGNAL) < 0) PLOG(WARNING) << "event hub source: the pointer to the bridge";
    }

    int32_t mWidth, mHeight;
    base::unique_fd mWake, mListen;
    std::mutex mClientLock;   // the connection (the reader's thread accepts, the pointer controller sends)
    base::unique_fd mClient;
    WirePointer mPointer{.shape = kDefault};
    base::unique_fd mPixels;
    InputDeviceIdentifier mKeyboardId, mTouchId, mVirtualId;
    KeyMap mKeyMap, mVirtualMap;
    PropertyMap mTouchConfig;
    bool mAdded = false;
    mutable std::mutex mLock;
    std::set<int32_t> mDown;   // scan codes of keys held
};

EventHubSource* gSource = nullptr;   // the one InputManager made

// The mouse's pointer, which the desktop draws (PointerChoreographer's controller of the absolute mouse): it follows the icon
// the window under it chose, hides when it fades (an app's TYPE_NULL, typing) and shows again. Its position is the mouse's,
// which the desktop moved there; no sprite.
class DesktopPointer : public PointerControllerInterface {
public:
    std::string dump() override {
        std::scoped_lock l(mLock);
        return base::StringPrintf("DesktopPointer: at %.1f,%.1f display %d, shape %d%s\n", mX, mY,
                                  mViewport.displayId.val(), mShape.shape, mVisible ? "" : " (faded)");
    }
    vec2 move(float deltaX, float deltaY) override {
        std::scoped_lock l(mLock);
        mX += deltaX;
        mY += deltaY;
        return {0, 0};
    }
    void setPosition(float x, float y) override {
        std::scoped_lock l(mLock);
        mX = x;
        mY = y;
    }
    vec2 getPosition() const override {
        std::scoped_lock l(mLock);
        return {mX, mY};
    }
    vec2 getPositionInLogicalDisplay() const override { return getPosition(); }
    void fade(Transition) override { visible(false); }
    void unfade(Transition) override { visible(true); }
    void setPresentation(Presentation) override {}
    void setSpots(const PointerCoords*, const uint32_t*, BitSet32, ui::LogicalDisplayId) override {}
    void clearSpots() override {}
    ui::LogicalDisplayId getDisplayId() const override {
        std::scoped_lock l(mLock);
        return mViewport.displayId;
    }
    void setDisplayViewport(const DisplayViewport& viewport) override {
        std::scoped_lock l(mLock);
        mViewport = viewport;
    }
    void updatePointerIcon(PointerIconStyle style) override {
        std::scoped_lock l(mLock);
        mShape = {.shape = shapeOf(style)};
        mPixels.reset();
        sendLocked();
    }
    void setCustomPointerIcon(const SpriteIcon& icon) override {
        std::scoped_lock l(mLock);
        mShape = {.shape = kDefault};
        mPixels.reset();
        const AndroidBitmapInfo info = icon.isValid() ? icon.bitmap.getInfo() : AndroidBitmapInfo{};
        const auto* from = static_cast<const uint8_t*>(icon.isValid() ? icon.bitmap.getPixels() : nullptr);
        const bool rgba = info.format == ANDROID_BITMAP_FORMAT_RGBA_8888;
        if (from == nullptr || (!rgba && info.format != ANDROID_BITMAP_FORMAT_BGRA_8888)) {
            LOG(WARNING) << "desktop pointer: an app's icon not in RGBA_8888 or BGRA_8888 (format " << info.format
                         << "): the default pointer";
            sendLocked();
            return;
        }
        const size_t size = size_t{info.width} * info.height * 4;
        base::unique_fd fd(memfd_create("pointer", MFD_CLOEXEC | MFD_ALLOW_SEALING));
        void* at = fd.ok() && ftruncate(fd.get(), static_cast<off_t>(size)) == 0
                ? mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0)
                : MAP_FAILED;
        if (at == MAP_FAILED) {
            PLOG(WARNING) << "desktop pointer: an app's icon " << info.width << "x" << info.height;
            sendLocked();
            return;
        }
        // RGBA or BGRA bytes -> ARGB8888 words (wl_shm), premultiplied
        const bool premultiplied = (info.flags & ANDROID_BITMAP_FLAGS_ALPHA_MASK) != ANDROID_BITMAP_FLAGS_ALPHA_UNPREMUL;
        auto* to = static_cast<uint32_t*>(at);
        for (uint32_t y = 0; y < info.height; y++) {
            const uint8_t* p = from + size_t{y} * info.stride;
            for (uint32_t x = 0; x < info.width; x++, p += 4) {
                uint32_t r = p[rgba ? 0 : 2], g = p[1], b = p[rgba ? 2 : 0];
                const uint32_t a = p[3];
                if (!premultiplied) r = r * a / 255, g = g * a / 255, b = b * a / 255;
                to[size_t{y} * info.width + x] = a << 24 | r << 16 | g << 8 | b;
            }
        }
        munmap(at, size);
        // its size fixed (the compositor maps the pool writable: no F_SEAL_WRITE)
        (void)fcntl(fd.get(), F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_SEAL);
        mShape = {.shape = kOwnBitmap, .width = static_cast<int32_t>(info.width), .height = static_cast<int32_t>(info.height),
                  .hotX = static_cast<int32_t>(std::lround(icon.hotSpotX)),
                  .hotY = static_cast<int32_t>(std::lround(icon.hotSpotY))};
        mPixels = std::move(fd);
        sendLocked();
    }
    void setSkipScreenshotFlagForDisplay(ui::LogicalDisplayId) override {}
    void clearSkipScreenshotFlags() override {}
    ui::Transform getDisplayTransform() const override { return {}; }

private:
    void visible(bool on) {
        std::scoped_lock l(mLock);
        if (mVisible == on) return;
        mVisible = on;
        sendLocked();
    }
    void sendLocked() {
        if (gSource == nullptr) return;
        base::unique_fd pixels;
        if (mVisible && mShape.shape == kOwnBitmap) pixels.reset(dup(mPixels.get()));
        gSource->pointer(mVisible ? mShape : WirePointer{.shape = kHidden}, std::move(pixels));
    }

    mutable std::mutex mLock;
    float mX = 0, mY = 0;
    DisplayViewport mViewport;
    bool mVisible = true;
    WirePointer mShape{.shape = kDefault};
    base::unique_fd mPixels;
};

} // namespace
} // namespace android

extern "C" __attribute__((visibility("default"))) android::EventHubInterface* createEventHub() {
    android::gSource = new android::EventHubSource();
    return android::gSource;
}

// The mouse's pointer is the desktop's; touch spots and a stylus's pointer stay the policy's (frameworks-native-0032)
extern "C" __attribute__((visibility("default"))) void createPointerController(
        android::PointerControllerInterface::ControllerType type, std::shared_ptr<android::PointerControllerInterface>* out) {
    if (type == android::PointerControllerInterface::ControllerType::MOUSE) *out = std::make_shared<android::DesktopPointer>();
}
