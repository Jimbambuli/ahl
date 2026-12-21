// The reader's events from AHL's Wayland bridge instead of /dev/input (AHL draft §9): InputReader with all its mappers and the
// InputDispatcher stay AOSP's; this is the EventHubInterface below them (InputManager.cpp loads it by ro.input.event_hub_library,
// patch frameworks-native-0013). The bridge is the desktop's only Wayland client: it connects to a seqpacket socket
// (ro.input.event_hub_socket) and sends the seat's input as evdev events of two devices, a touch screen and a keyboard
// (wl_keyboard key codes are evdev codes; what a key types is the desktop's keymap, which the bridge hands on: the keyboard's
// key character map is made of it, see desktopMap). The desktop's pointer is a mouse tool on the touch screen (BTN_TOOL_MOUSE, as an
// absolute mouse or a tablet's puck): it hovers where the pointer is, its buttons are the mouse's (BTN_LEFT ...) and press
// there, its wheel (REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES) scrolls there (patch frameworks-native-0029, §9). A third
// device is a touch screen of two fingers (multi-touch with slots, AOSP's MultiTouchInputMapper): the bridge puts them around
// the pointer for the desktop's touch gestures, a touchpad's pinch and the mouse's shortcuts (Ctrl + wheel), so an app sees
// two fingers on a touch screen. The desktop's own touch screen (the seat's wl_touch) is a fourth device, a multi-touch screen
// of kTouchSlots slots that exists while the seat has touch (as a touch screen plugged in and out): its points are where the
// desktop's fingers are on Android's windows, at the compositor's times, a sequence the compositor takes for itself a palm
// (MT_TOOL_PALM: the reader cancels those pointers, ACTION_CANCEL). A fifth device is the seat's mouse as a relative mouse
// (CursorInputMapper) for Pointer Capture (View.requestPointerCapture): the reader's capture state comes to this library as
// the listener between the reader and the next stage (frameworks-native-0048) and goes to the bridge, which then locks the
// desktop's pointer on the focused window and sends its relative motion, buttons and wheel on this device (the reader's
// SOURCE_MOUSE_RELATIVE); without capture it is silent. When the desktop ends the lock (the user's Escape, the compositor's
// own end), the bridge says so and the capture ends as the reader ends one (the dispatcher tells the app). A sixth device is a
// touch screen of the key mapping (R71, "the key mapping" below): keys and a game controller's buttons and sticks of an app whose
// mapping is on are fingers at the places the user set on its window. Like AOSP's EventHub it also reports the
// virtual keyboard (VIRTUAL_KEYBOARD_ID, Virtual.kcm) that KeyCharacterMap.load(VIRTUAL_KEYBOARD) and key injection use.
// Nothing here needs /dev/input, epoll wake ups or CAP_BLOCK_SUSPEND: AOSP's EventHub is never made.
// The mouse tool is an absolute mouse (frameworks-native-0032): PointerChoreographer gives it a pointer, whose controller this
// library makes (createPointerController, by the same property). The desktop draws that pointer: the controller sends the icon
// the window under it chose to the bridge on the same socket, as a shape of the desktop's pointer theme (cursor-shape-v1), or
// as an app's own bitmap (PointerIcon.create). Android's pointer images are never drawn.
// Game controllers are no part of a Wayland seat: they are the kernel's evdev devices, and AOSP's EventHub reads them from
// /dev/input as on a device (its key layouts, axes, vibrators, batteries and lights; frameworks-native-0033). This source owns
// one and hands on its game controllers alone, beside the two devices of the seat, with what reads nothing the user types or
// points: a motion sensor (a controller's own node, which InputReader puts together with the controller as on a device) and a
// device that only vibrates. A keyboard, a pointer or a touch device there (also a controller's touchpad) is the desktop's and
// reaches Android through the bridge, so EventHub's device of it is disabled (closed) as soon as it is known, before anything
// is read from it. A sandbox without /dev/input is a device without game controllers. As a keyboard's
// keys, a controller's events are an app's only while a window of Android's has the seat's keyboard focus, which the bridge
// tells (on a seat without a keyboard: while the desktop shows a window of Android's active): what comes while the focus is
// elsewhere is dropped, and the reader told so (SYN_DROPPED: it lets go of the buttons held and centres the axes,
// frameworks-native-0034).
#include <EventHub.h>
#include <InputListener.h>
#include <NotifyArgs.h>
#include <PointerControllerInterface.h>
#include <SpriteIcon.h>
#include <android-base/logging.h>
#include <android-base/properties.h>
#include <android-base/stringprintf.h>
#include <android-base/unique_fd.h>
#include <input/InputDevice.h>
#include <input/InputEventLabels.h>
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
#include <xkbcommon/xkbcommon.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <functional>
#include <map>
#include <sstream>
#include <mutex>
#include <set>
#include <thread>

namespace android {
namespace {

// one event of the bridge (vendor/ahl/composer3, the same layout)
struct WireEvent {
    int64_t when;   // CLOCK_MONOTONIC ns
    int32_t device;
    int32_t type, code, value;
};

constexpr int32_t kTouch = 1, kKeyboard = 2, kGestures = 3, kVirtual = ReservedInputDeviceId::VIRTUAL_KEYBOARD_ID;
constexpr int32_t kTouchScreen = 4, kRelative = 5;   // the desktop's touch screen (while the seat has one), the relative mouse
constexpr int32_t kKeymap = 6;         // the key mapping's touch screen (KeyMapping)
constexpr int32_t kGestureSlots = 2;   // the gesture touch screen's fingers
constexpr int32_t kTouchSlots = 10;    // the desktop's touch screen's (Android's MAX_POINTERS is 16), and the key mapping's
// the seat itself: its keyboard focus is on a window of Android's (type kSeatFocus, value 1) or elsewhere (0)
constexpr int32_t kSeat = 0, kSeatFocus = 1;
// ... the seat's keyboard: the desktop's keymap (type kSeatKeymap, code its wl_keyboard format, value its size, the descriptor
// with the message; value 0: the seat has no keyboard) and its layout in use (type kSeatLayout, value the xkb group)
constexpr int32_t kSeatKeymap = 2, kSeatLayout = 3;
// ... whether the seat has touch (type kSeatTouch, value 1 or 0), and the desktop's end of Pointer Capture (type kSeatCaptureEnd)
constexpr int32_t kSeatTouch = 4, kSeatCaptureEnd = 5;
// ... the key mapping of the window with the seat's keyboard (type kSeatMapping, value the length of its text, which follows
// this event as the rest of the message; value 0: none): "X Y W H PW PH" (the window on the touch screen's axes, and its size in
// display pixels: the touch screen's axes are scaled apart, a radius is the display's), then its bindings
// as the broker's AppConfig "keys" made them (DesktopTasks.keymap): "t KEY X Y" a tap, "s UP LEFT DOWN RIGHT X Y R" a stick of
// four keys, "a AXIS AXIS X Y R" a controller's stick (Android's key codes and axes; places and radius in 1/10000 of the
// window, the radius of its shorter side)
constexpr int32_t kSeatMapping = 6;
constexpr int32_t kXkbV1 = 1;   // WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1
// The name the keyboard's key character map is loaded under (KeyCharacterMap::getLoadFileName, in the InputDevice of every
// process): this prefix and the desktop's name of the layout. KeyboardLayoutManager takes a keyboard of such a map as set up,
// with the desktop's layout (frameworks-base-0040): it chooses no layout of Android's for it and asks for none
constexpr const char* kDesktopKeymap = "desktop-keymap:";
// the devices of AOSP's EventHub (game controllers): its ids from here on
constexpr int32_t kEvdev = 0x100;
constexpr bool evdev(int32_t id) { return id >= kEvdev; }

// the pointer the bridge shows over Android's windows (the other way on the socket, one message each): a shape of
// wp_cursor_shape_device_v1 (1 default ... 34 zoom_out), kHidden, or kOwnBitmap: an app's own bitmap, whose pixels come with
// the message as a memfd (SCM_RIGHTS; premultiplied ARGB8888, width * 4 bytes a row, display pixels)
struct WirePointer {
    int32_t shape;
    int32_t width, height, hotX, hotY;
};
constexpr int32_t kHidden = 0, kDefault = 1, kOwnBitmap = -1;
// ... or Pointer Capture's state (shape kCapture, width the reader's PointerCaptureMode: 0 none, else captured)
constexpr int32_t kCapture = -2;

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
        // two devices of the desktop's seat, each its own (as EventHub's location, EVIOCGPHYS, tells two nodes apart): without
        // it InputReader takes them for nodes of one device (InputReader.cpp isSubDevice: the same vendor, product, bus,
        // version, unique id and location) and makes one keyboard and touch screen of them, named as the pointer
        mKeyboardId.name = "AHL Wayland keyboard";
        mKeyboardId.descriptor = "ahl-wayland-keyboard";
        mKeyboardId.location = "wayland-seat/keyboard";
        mTouchId.name = "AHL Wayland pointer";
        mTouchId.descriptor = "ahl-wayland-pointer";
        mTouchId.location = "wayland-seat/pointer";
        mGesturesId.name = "AHL Wayland gestures";
        mGesturesId.descriptor = "ahl-wayland-gestures";
        mGesturesId.location = "wayland-seat/gestures";
        mTouchScreenId.name = "AHL Wayland touch screen";
        mTouchScreenId.descriptor = "ahl-wayland-touchscreen";
        mTouchScreenId.location = "wayland-seat/touch";
        mRelativeId.name = "AHL Wayland relative pointer";
        mRelativeId.descriptor = "ahl-wayland-relative-pointer";
        mRelativeId.location = "wayland-seat/relative-pointer";
        mKeymapId.name = "AHL key mapping";
        mKeymapId.descriptor = "ahl-key-mapping";
        mKeymapId.location = "wayland-seat/key-mapping";
        if (mKeyMap.load(mKeyboardId, nullptr) != OK) LOG(ERROR) << "event hub source: no key map (Generic.kl/kcm)";
        std::ifstream generic(mKeyMap.keyCharacterMapFile);
        std::stringstream text;
        text << generic.rdbuf();
        mGenericKcm = text.str();
        mXkb = xkb_context_new(static_cast<xkb_context_flags>(XKB_CONTEXT_NO_DEFAULT_INCLUDES | XKB_CONTEXT_NO_ENVIRONMENT_NAMES));
        // as EventHub::createVirtualKeyboardLocked
        mVirtualId.name = "Virtual";
        mVirtualId.uniqueId = "<virtual>";
        mVirtualId.descriptor = "ahl-virtual-keyboard";
        if (mVirtualMap.load(mVirtualId, nullptr) != OK) LOG(ERROR) << "event hub source: no key map (Virtual.kcm)";
        mTouchConfig.addProperty("touch.deviceType", "touchScreen");
        mGesturesConfig.addProperty("touch.deviceType", "touchScreen");
        mTouchScreenConfig.addProperty("touch.deviceType", "touchScreen");
        mKeymapConfig.addProperty("touch.deviceType", "touchScreen");
        LOG(INFO) << "event hub source: " << path << ", touch screen " << mWidth << "x" << mHeight
                  << ", a keyboard with the desktop's keymap when the bridge has one";
        mEvdev = std::make_unique<EventHub>();
        std::thread([this] { readControllers(); }).detach();   // for the life of the process, as the reader
    }

    void setTracer(std::shared_ptr<InputReaderTracer>) override {}

    // A device of AOSP's EventHub (evdev(id)) answers for itself; below it the seat's devices
    ftl::Flags<InputDeviceClass> getDeviceClasses(RawDeviceId id) const override {
        if (evdev(id)) return mEvdev->getDeviceClasses(id - kEvdev);
        if (id == kTouch) return InputDeviceClass::TOUCH;
        if (id == kGestures || id == kTouchScreen || id == kKeymap)
            return ftl::Flags<InputDeviceClass>(InputDeviceClass::TOUCH) | InputDeviceClass::TOUCH_MT;
        if (id == kRelative) return InputDeviceClass::CURSOR;
        if (id == kKeyboard) return ftl::Flags<InputDeviceClass>(InputDeviceClass::KEYBOARD) | InputDeviceClass::ALPHAKEY;
        if (id == kVirtual)
            return ftl::Flags<InputDeviceClass>(InputDeviceClass::KEYBOARD) | InputDeviceClass::ALPHAKEY | InputDeviceClass::DPAD |
                    InputDeviceClass::VIRTUAL;
        return {};
    }
    InputDeviceIdentifier getDeviceIdentifier(RawDeviceId id) const override {
        if (evdev(id)) return mEvdev->getDeviceIdentifier(id - kEvdev);
        return id == kTouch ? mTouchId : id == kGestures ? mGesturesId : id == kKeyboard ? mKeyboardId
                : id == kTouchScreen ? mTouchScreenId : id == kRelative ? mRelativeId : id == kKeymap ? mKeymapId
                : id == kVirtual ? mVirtualId : InputDeviceIdentifier();
    }
    int32_t getDeviceControllerNumber(RawDeviceId id) const override {
        return evdev(id) ? mEvdev->getDeviceControllerNumber(id - kEvdev) : 0;
    }
    std::optional<PropertyMap> getConfiguration(RawDeviceId id) const override {
        if (evdev(id)) return mEvdev->getConfiguration(id - kEvdev);
        if (id == kTouch) return mTouchConfig;
        if (id == kGestures) return mGesturesConfig;
        if (id == kTouchScreen) return mTouchScreenConfig;
        if (id == kKeymap) return mKeymapConfig;
        return std::nullopt;
    }
    std::optional<RawAbsoluteAxisInfo> getAbsoluteAxisInfo(RawDeviceId id, int axis) const override {
        if (evdev(id)) return mEvdev->getAbsoluteAxisInfo(id - kEvdev, axis);
        if (id == kGestures || id == kTouchScreen || id == kKeymap) {   // the axes of the touch screen's (the display's)
            if (axis == ABS_MT_POSITION_X) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = mWidth - 1};
            if (axis == ABS_MT_POSITION_Y) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = mHeight - 1};
            if (axis == ABS_MT_SLOT)
                return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = (id == kGestures ? kGestureSlots : kTouchSlots) - 1};
            if (axis == ABS_MT_TRACKING_ID) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = 0xffff};
            // (a finger, or a palm: the compositor took the sequence)
            if (axis == ABS_MT_TOOL_TYPE && id == kTouchScreen) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = MT_TOOL_PALM};
            return std::nullopt;
        }
        if (id != kTouch) return std::nullopt;
        if (axis == ABS_X) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = mWidth - 1};
        if (axis == ABS_Y) return RawAbsoluteAxisInfo{.minValue = 0, .maxValue = mHeight - 1};
        return std::nullopt;
    }
    bool hasRelativeAxis(RawDeviceId id, int axis) const override {   // the pointer's wheel (CursorScrollAccumulator)
        if (evdev(id)) return mEvdev->hasRelativeAxis(id - kEvdev, axis);
        const bool wheel = axis == REL_WHEEL || axis == REL_HWHEEL || axis == REL_WHEEL_HI_RES || axis == REL_HWHEEL_HI_RES;
        return (id == kTouch && wheel) || (id == kRelative && (wheel || axis == REL_X || axis == REL_Y));
    }
    bool hasInputProperty(RawDeviceId id, int property) const override {
        if (evdev(id)) return mEvdev->hasInputProperty(id - kEvdev, property);
        return (id == kTouch || id == kGestures || id == kTouchScreen || id == kKeymap) && property == INPUT_PROP_DIRECT;
    }
    bool hasMscEvent(RawDeviceId id, int mscEvent) const override {
        return evdev(id) && mEvdev->hasMscEvent(id - kEvdev, mscEvent);
    }
    void setKeyRemapping(RawDeviceId id, const std::map<int32_t, int32_t>& keyRemapping) const override {
        if (evdev(id)) mEvdev->setKeyRemapping(id - kEvdev, keyRemapping);
    }
    status_t mapKey(RawDeviceId id, int32_t scanCode, int32_t usageCode, int32_t metaState, int32_t* outKeycode,
                    int32_t* outMetaState, uint32_t* outFlags) const override {
        if (evdev(id)) return mEvdev->mapKey(id - kEvdev, scanCode, usageCode, metaState, outKeycode, outMetaState, outFlags);
        // as EventHub::mapKey: the character map's key (the desktop's layout moves letters: map key), else the key layout's,
        // then the character map's key behavior
        const KeyMap* map = keyMap(id);
        if (map == nullptr || !map->haveKeyLayout()) return NAME_NOT_FOUND;
        const std::shared_ptr<KeyCharacterMap> kcm = getKeyCharacterMap(id);
        if (kcm != nullptr && kcm->mapKey(scanCode, usageCode, outKeycode) == OK) {
            *outFlags = 0;
        } else if (map->keyLayoutMap->mapKey(scanCode, usageCode, outKeycode, outFlags) != OK) {
            return NAME_NOT_FOUND;
        }
        *outMetaState = metaState;
        if (kcm != nullptr) std::tie(*outKeycode, *outMetaState) = kcm->applyKeyBehavior(*outKeycode, metaState);
        return OK;
    }
    status_t mapAxis(RawDeviceId id, int32_t scanCode, AxisInfo* outAxisInfo) const override {
        return evdev(id) ? mEvdev->mapAxis(id - kEvdev, scanCode, outAxisInfo) : NAME_NOT_FOUND;
    }
    void setExcludedDevices(const std::vector<std::string>& devices) override { mEvdev->setExcludedDevices(devices); }

    std::vector<RawEvent> getEvents(int timeoutMillis) override {
        std::vector<RawEvent> events;
        const nsecs_t now = systemTime(SYSTEM_TIME_MONOTONIC);
        if (!mAdded) {   // the devices exist from the start; the bridge may connect later
            mAdded = true;
            {
                std::scoped_lock l(mLock);
                mDesktopMap = desktopMap();   // Generic.kcm's characters until the desktop's keymap comes
            }
            events.push_back({.when = now, .deviceId = kTouch, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kKeyboard, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kGestures, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kRelative, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kKeymap, .type = DEVICE_ADDED});
            events.push_back({.when = now, .deviceId = kVirtual, .type = DEVICE_ADDED});
            return events;
        }
        if (takeControllers(events)) return events;
        pollfd p[3] = {{mWake.get(), POLLIN, 0}, {mListen.get(), POLLIN, 0}, {mClient.get(), POLLIN, 0}};
        if (poll(p, mClient.ok() ? 3 : 2, timeoutMillis) <= 0) return events;
        if (p[0].revents) { uint64_t v; (void)read(mWake.get(), &v, sizeof(v)); }
        if (p[1].revents & POLLIN) {
            std::scoped_lock l(mClientLock);
            mClient.reset(accept4(mListen.get(), nullptr, nullptr, SOCK_CLOEXEC | SOCK_NONBLOCK));
            LOG(INFO) << "event hub source: the bridge connected";
            sendPointerLocked();
            if (mCapture != 0) sendCaptureLocked();
        }
        if (mClient.ok() && (p[2].revents & (POLLIN | POLLHUP))) {
            WireEvent w[128];   // (a key mapping's text after its event: up to kMappingText bytes)
            iovec v{.iov_base = w, .iov_len = sizeof(w)};
            alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int))] = {};
            msghdr m{.msg_iov = &v, .msg_iovlen = 1, .msg_control = control, .msg_controllen = sizeof(control)};
            const ssize_t n = recvmsg(mClient.get(), &m, MSG_CMSG_CLOEXEC);
            base::unique_fd received;   // the keymap's
            for (cmsghdr* c = n > 0 ? CMSG_FIRSTHDR(&m) : nullptr; c != nullptr; c = CMSG_NXTHDR(&m, c)) {
                if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
                int fd;
                memcpy(&fd, CMSG_DATA(c), sizeof(fd));
                received.reset(fd);
            }
            if (n <= 0) {
                LOG(INFO) << "event hub source: the bridge went";
                std::scoped_lock l(mClientLock);
                mClient.reset();
                seatFocus(false);   // with it the seat
                mapping(events, "", systemTime(SYSTEM_TIME_MONOTONIC));
                keysLeft(events, systemTime(SYSTEM_TIME_MONOTONIC));
                touchScreen(events, false, systemTime(SYSTEM_TIME_MONOTONIC));
            }
            const nsecs_t read = systemTime(SYSTEM_TIME_MONOTONIC);
            for (size_t i = 0; n > 0 && i < static_cast<size_t>(n) / sizeof(WireEvent); i++) {
                if (w[i].device == kSeat && w[i].type == kSeatFocus) {
                    seatFocus(w[i].value != 0);
                    if (w[i].value == 0) keysLeft(events, w[i].when);
                }
                if (w[i].device == kSeat && w[i].type == kSeatKeymap) keymap(events, w[i], std::move(received));
                if (w[i].device == kSeat && w[i].type == kSeatLayout) layout(events, w[i].value);
                if (w[i].device == kSeat && w[i].type == kSeatTouch) touchScreen(events, w[i].value != 0, w[i].when);
                if (w[i].device == kSeat && w[i].type == kSeatCaptureEnd) captureEnd();
                if (w[i].device == kSeat && w[i].type == kSeatMapping) {   // its text is the rest of the message
                    const size_t at = (i + 1) * sizeof(WireEvent), got = static_cast<size_t>(n);
                    const size_t length = std::min(static_cast<size_t>(std::max(w[i].value, 0)), got > at ? got - at : 0);
                    mapping(events, std::string(reinterpret_cast<const char*>(w) + at, length), w[i].when);
                    break;
                }
                if (w[i].type == EV_KEY && w[i].device == kKeyboard && mappedKey(events, w[i].code, w[i].value, w[i].when)) continue;
                if (w[i].device != kTouch && w[i].device != kKeyboard && w[i].device != kGestures && w[i].device != kRelative &&
                    (w[i].device != kTouchScreen || !mTouchScreen))
                    continue;
                if (w[i].type == EV_KEY && w[i].device == kKeyboard) {
                    std::scoped_lock l(mLock);
                    if (w[i].value) mDown.insert(w[i].code); else mDown.erase(w[i].code);
                }
                events.push_back({.when = w[i].when, .readTime = read, .deviceId = w[i].device, .type = w[i].type,
                                  .code = w[i].code, .value = w[i].value});
            }
        }
        takeControllers(events);
        return events;
    }
    std::vector<TouchVideoFrame> getVideoFrames(RawDeviceId) override { return {}; }
    base::Result<std::pair<InputDeviceSensorType, int32_t>> mapSensor(RawDeviceId id, int32_t absCode) const override {
        if (evdev(id)) return mEvdev->mapSensor(id - kEvdev, absCode);
        return base::ResultError("no sensors", NAME_NOT_FOUND);
    }
    std::vector<int32_t> getRawBatteryIds(RawDeviceId id) const override {
        return evdev(id) ? mEvdev->getRawBatteryIds(id - kEvdev) : std::vector<int32_t>();
    }
    std::optional<RawBatteryInfo> getRawBatteryInfo(RawDeviceId id, int32_t batteryId) const override {
        return evdev(id) ? mEvdev->getRawBatteryInfo(id - kEvdev, batteryId) : std::nullopt;
    }
    std::vector<int32_t> getRawLightIds(RawDeviceId id) const override {
        return evdev(id) ? mEvdev->getRawLightIds(id - kEvdev) : std::vector<int32_t>();
    }
    std::optional<RawLightInfo> getRawLightInfo(RawDeviceId id, int32_t lightId) const override {
        return evdev(id) ? mEvdev->getRawLightInfo(id - kEvdev, lightId) : std::nullopt;
    }
    std::optional<int32_t> getLightBrightness(RawDeviceId id, int32_t lightId) const override {
        return evdev(id) ? mEvdev->getLightBrightness(id - kEvdev, lightId) : std::nullopt;
    }
    void setLightBrightness(RawDeviceId id, int32_t lightId, int32_t brightness) override {
        if (evdev(id)) mEvdev->setLightBrightness(id - kEvdev, lightId, brightness);
    }
    std::optional<std::unordered_map<LightColor, int32_t>> getLightIntensities(RawDeviceId id, int32_t lightId) const override {
        return evdev(id) ? mEvdev->getLightIntensities(id - kEvdev, lightId) : std::nullopt;
    }
    void setLightIntensities(RawDeviceId id, int32_t lightId, std::unordered_map<LightColor, int32_t> intensities) override {
        if (evdev(id)) mEvdev->setLightIntensities(id - kEvdev, lightId, std::move(intensities));
    }
    std::optional<RawLayoutInfo> getRawLayoutInfo(RawDeviceId id) const override {
        return evdev(id) ? mEvdev->getRawLayoutInfo(id - kEvdev) : std::nullopt;
    }
    int32_t getScanCodeState(RawDeviceId id, int32_t scanCode) const override {
        if (evdev(id)) return mEvdev->getScanCodeState(id - kEvdev, scanCode);
        std::scoped_lock l(mLock);
        return id == kKeyboard && mDown.count(scanCode) ? AKEY_STATE_DOWN : AKEY_STATE_UP;
    }
    int32_t getKeyCodeState(RawDeviceId id, int32_t keyCode) const override {
        if (evdev(id)) return mEvdev->getKeyCodeState(id - kEvdev, keyCode);
        if (id != kKeyboard || !mKeyMap.haveKeyLayout()) return AKEY_STATE_UNKNOWN;
        std::scoped_lock l(mLock);
        for (int32_t s : mKeyMap.keyLayoutMap->findScanCodesForKey(keyCode))
            if (mDown.count(s)) return AKEY_STATE_DOWN;
        return AKEY_STATE_UP;
    }
    int32_t getSwitchState(RawDeviceId id, int32_t sw) const override {
        return evdev(id) ? mEvdev->getSwitchState(id - kEvdev, sw) : AKEY_STATE_UNKNOWN;
    }
    std::optional<int32_t> getAbsoluteAxisValue(RawDeviceId id, int32_t axis) const override {
        if (evdev(id)) return mEvdev->getAbsoluteAxisValue(id - kEvdev, axis);
        if ((id == kGestures || id == kTouchScreen || id == kKeymap) && axis == ABS_MT_SLOT) return 0;   // (the reader's state at its start: slot 0, no finger)
        return std::nullopt;
    }
    base::Result<std::vector<int32_t>> getMtSlotValues(RawDeviceId id, int32_t axis, size_t slotCount) const override {
        if (evdev(id)) return mEvdev->getMtSlotValues(id - kEvdev, axis, slotCount);
        if (id != kGestures && id != kTouchScreen && id != kKeymap) return base::ResultError("no multi-touch", NAME_NOT_FOUND);
        // as EVIOCGMTSLOTS: the axis, then its value in each slot; at the reader's start (or reset) no finger is down
        std::vector<int32_t> values(slotCount + 1, axis == ABS_MT_TRACKING_ID ? -1 : 0);
        values[0] = axis;
        return values;
    }
    int32_t getKeyCodeForKeyLocation(RawDeviceId id, int32_t locationKeyCode) const override {
        return evdev(id) ? mEvdev->getKeyCodeForKeyLocation(id - kEvdev, locationKeyCode) : locationKeyCode;
    }
    bool markSupportedKeyCodes(RawDeviceId id, const std::vector<int32_t>& keyCodes, uint8_t* outFlags) const override {
        if (evdev(id)) return mEvdev->markSupportedKeyCodes(id - kEvdev, keyCodes, outFlags);
        const KeyMap* map = keyMap(id);
        if (map == nullptr || !map->haveKeyLayout()) return false;
        for (size_t i = 0; i < keyCodes.size(); i++)
            if (!map->keyLayoutMap->findScanCodesForKey(keyCodes[i]).empty()) outFlags[i] = 1;
        return true;
    }
    bool hasScanCode(RawDeviceId id, int32_t scanCode) const override {
        if (evdev(id)) return mEvdev->hasScanCode(id - kEvdev, scanCode);
        // the touch screen's: BTN_TOUCH (SingleTouchInputMapper), the mouse tool and the mouse's buttons (TouchButtonAccumulator,
        // CursorButtonAccumulator)
        if (id == kTouch) return scanCode == BTN_TOUCH || scanCode == BTN_TOOL_MOUSE || (scanCode >= BTN_MOUSE && scanCode <= BTN_TASK);
        if (id == kRelative) return scanCode >= BTN_MOUSE && scanCode <= BTN_TASK;   // (CursorButtonAccumulator)
        return id == kKeyboard && scanCode > 0 && scanCode < BTN_MISC;
    }
    bool hasKeyCode(RawDeviceId id, int32_t keyCode) const override {
        if (evdev(id)) return mEvdev->hasKeyCode(id - kEvdev, keyCode);
        const KeyMap* map = keyMap(id);
        return map != nullptr && map->haveKeyLayout() && !map->keyLayoutMap->findScanCodesForKey(keyCode).empty();
    }
    bool hasLed(RawDeviceId id, int32_t led) const override { return evdev(id) && mEvdev->hasLed(id - kEvdev, led); }
    void setLedState(RawDeviceId id, int32_t led, bool on) override {
        if (evdev(id)) mEvdev->setLedState(id - kEvdev, led, on);
    }
    void getVirtualKeyDefinitions(RawDeviceId id, std::vector<VirtualKeyDefinition>& outVirtualKeys) const override {
        if (evdev(id)) mEvdev->getVirtualKeyDefinitions(id - kEvdev, outVirtualKeys);
    }
    const std::shared_ptr<KeyCharacterMap> getKeyCharacterMap(RawDeviceId id) const override {
        if (evdev(id)) return mEvdev->getKeyCharacterMap(id - kEvdev);
        if (id == kKeyboard) {
            std::scoped_lock l(mLock);
            return mDesktopMap;
        }
        const KeyMap* map = keyMap(id);
        return map != nullptr ? map->keyCharacterMap : nullptr;
    }
    bool setKeyboardLayoutOverlay(RawDeviceId id, std::shared_ptr<KeyCharacterMap> map) override {
        return evdev(id) && mEvdev->setKeyboardLayoutOverlay(id - kEvdev, std::move(map));
    }
    void vibrate(RawDeviceId id, const VibrationElement& effect) override {
        if (evdev(id)) mEvdev->vibrate(id - kEvdev, effect);
    }
    void cancelVibrate(RawDeviceId id) override {
        if (evdev(id)) mEvdev->cancelVibrate(id - kEvdev);
    }
    std::vector<int32_t> getVibratorIds(RawDeviceId id) const override {
        return evdev(id) ? mEvdev->getVibratorIds(id - kEvdev) : std::vector<int32_t>();
    }
    std::optional<int32_t> getBatteryCapacity(RawDeviceId id, int32_t batteryId) const override {
        return evdev(id) ? mEvdev->getBatteryCapacity(id - kEvdev, batteryId) : std::nullopt;
    }
    std::optional<int32_t> getBatteryStatus(RawDeviceId id, int32_t batteryId) const override {
        return evdev(id) ? mEvdev->getBatteryStatus(id - kEvdev, batteryId) : std::nullopt;
    }
    void requestReopenDevices() override { mEvdev->requestReopenDevices(); }
    void wake() override { uint64_t one = 1; (void)write(mWake.get(), &one, sizeof(one)); }
    void dump(std::string& dump) const override {
        dump += "Event Hub State (AHL Wayland bridge):\n";
        dump += mClient.ok() ? "  bridge connected\n" : "  bridge not connected\n";
        {
            std::scoped_lock l(mEvdevLock);
            dump += base::StringPrintf("  seat's keyboard focus on a window of Android's: %s\n  game controllers (devices below):",
                                       mSeatFocus ? "yes" : "no");
            for (RawDeviceId id : mControllers) dump += base::StringPrintf(" %d", id);
            dump += "\n";
        }
        mEvdev->dump(dump);
    }
    void monitor() const override { mEvdev->monitor(); }

    // the pointer the bridge shows (the pointer controller): sent now and to a bridge that connects later
    void pointer(const WirePointer& w, base::unique_fd pixels) {
        std::scoped_lock l(mClientLock);
        mPointer = w;
        mPixels = std::move(pixels);
        sendPointerLocked();
    }
    // the reader's Pointer Capture (its listener, the reader's thread): to the bridge now and to one that connects later
    void capture(int32_t mode) {
        std::scoped_lock l(mClientLock);
        if (mode == mCapture) return;
        mCapture = mode;
        LOG(INFO) << "event hub source: Pointer Capture " << (mode != 0 ? "on" : "off");
        sendCaptureLocked();
        sendPointerLocked();   // hidden meanwhile, then the controller's again
    }
    // what ends a capture as the reader would (ReaderListener::end), called on the reader's thread
    void setCaptureEnd(std::function<void()> end) { mEndCapture = std::move(end); }

    bool isDeviceEnabled(RawDeviceId id) const override {
        if (evdev(id)) return mEvdev->isDeviceEnabled(id - kEvdev);
        return id == kTouch || id == kKeyboard || id == kGestures || id == kVirtual || id == kRelative || id == kKeymap ||
                (id == kTouchScreen && mTouchScreen);
    }
    status_t enableDevice(RawDeviceId id) override { return evdev(id) ? mEvdev->enableDevice(id - kEvdev) : OK; }
    status_t disableDevice(RawDeviceId id) override { return evdev(id) ? mEvdev->disableDevice(id - kEvdev) : OK; }
    std::filesystem::path getSysfsRootPath(RawDeviceId id) const override {
        return evdev(id) ? mEvdev->getSysfsRootPath(id - kEvdev) : std::filesystem::path();
    }
    void sysfsNodeChanged(const std::string& sysfsNodePath) override { mEvdev->sysfsNodeChanged(sysfsNodePath); }
    bool setKernelWakeEnabled(RawDeviceId id, bool enabled) override {
        return evdev(id) && mEvdev->setKernelWakeEnabled(id - kEvdev, enabled);
    }

private:
    const KeyMap* keyMap(RawDeviceId id) const {
        return id == kKeyboard ? &mKeyMap : id == kVirtual ? &mVirtualMap : nullptr;
    }

    // What a device among EventHub's (id: EventHub's own) is to Android, or null when it is the desktop's: a game controller (a
    // device with a gamepad's buttons, or a joystick), a motion sensor (INPUT_PROP_ACCELEROMETER) or a vibrator alone, none of
    // them with a keyboard's keys (a keyboard's media keys with a volume axis and numbered buttons are a joystick to EventHub, and
    // the desktop's all the same). Never a keyboard with letters, a pointer or a touch device.
    const char* androidsDevice(RawDeviceId id) const {
        const ftl::Flags<InputDeviceClass> classes = mEvdev->getDeviceClasses(id);
        if (classes.any(ftl::Flags<InputDeviceClass>(InputDeviceClass::ALPHAKEY) | InputDeviceClass::CURSOR |
                        InputDeviceClass::TOUCH | InputDeviceClass::TOUCH_MT | InputDeviceClass::TOUCHPAD))
            return nullptr;
        if (classes.test(InputDeviceClass::GAMEPAD)) return "game controller";
        ftl::Flags<InputDeviceClass> own = classes;   // what the device does (EXTERNAL: where it is)
        own.clear(InputDeviceClass::EXTERNAL);
        const char* kind = own.test(InputDeviceClass::JOYSTICK)                         ? "game controller"
                : own.test(InputDeviceClass::SENSOR)                                    ? "motion sensor"
                : own == ftl::Flags<InputDeviceClass>(InputDeviceClass::VIBRATOR)       ? "vibrator"
                                                                                        : nullptr;
        if (kind == nullptr) return nullptr;
        for (int32_t code = 1; code <= KEY_MAX; code++) {   // the keys EventHub counts as a keyboard's (openDeviceLocked)
            if (code == BTN_MISC) code = BTN_WHEEL;
            if (mEvdev->hasScanCode(id, code)) return nullptr;
        }
        return kind;
    }

    // EventHub's thread: its devices and events, the game controllers' for the reader (getEvents)
    void readControllers() {
        for (;;) {
            std::vector<RawEvent> in = mEvdev->getEvents(-1);
            std::scoped_lock l(mEvdevLock);
            for (RawEvent& e : in) {
                if (e.type == DEVICE_ADDED) {
                    const InputDeviceIdentifier identifier = mEvdev->getDeviceIdentifier(e.deviceId);
                    const char* kind = androidsDevice(e.deviceId);
                    if (kind == nullptr) {
                        if (e.deviceId != kVirtual) {   // (EventHub's own virtual keyboard: this source has its own)
                            mEvdev->disableDevice(e.deviceId);
                            LOG(INFO) << "event hub source: \"" << identifier.name << "\" is the desktop's: closed, nothing read";
                        }
                        continue;
                    }
                    mControllers.insert(e.deviceId);
                    LOG(INFO) << "event hub source: " << kind << " \"" << identifier.name << "\"";
                } else if (e.type == DEVICE_REMOVED) {
                    if (mControllers.erase(e.deviceId) == 0) continue;
                } else if (!mSeatFocus || mControllers.count(e.deviceId) == 0) {
                    continue;
                }
                e.deviceId += kEvdev;
                mPending.push_back(e);
            }
            if (!mPending.empty()) wake();
        }
    }
    // what readControllers has for the reader, after events; whether there was something
    bool takeControllers(std::vector<RawEvent>& events) {
        std::vector<RawEvent> pending;
        {
            std::scoped_lock l(mEvdevLock);
            if (mPending.empty()) return false;
            pending.swap(mPending);
        }
        for (const RawEvent& e : pending)
            if (!mappedController(events, e)) events.push_back(e);
        return true;
    }
    // The seat's keyboard focus came to a window of Android's or left them: the controllers' events from then on are dropped,
    // as the kernel tells of events it dropped (the reader resets the device at the next report: InputDevice::process)
    void seatFocus(bool focus) {
        std::scoped_lock l(mEvdevLock);
        if (focus == mSeatFocus) return;
        mSeatFocus = focus;
        LOG(INFO) << "event hub source: the seat's keyboard focus " << (focus ? "on a window of Android's" : "elsewhere");
        if (focus) return;
        const nsecs_t now = systemTime(SYSTEM_TIME_MONOTONIC);
        for (RawDeviceId id : mControllers) {
            mPending.push_back({.when = now, .readTime = now, .deviceId = id + kEvdev, .type = EV_SYN, .code = SYN_DROPPED});
            mPending.push_back({.when = now, .readTime = now, .deviceId = id + kEvdev, .type = EV_SYN, .code = SYN_REPORT});
        }
    }

    // The seat's keyboard focus left Android's windows: no key of the seat is held for Android from then on (wl_keyboard.leave:
    // the client holds none; the release of a key held then goes elsewhere, e.g. Alt of the desktop's Alt+F8). Each key still
    // down is let go here, so that it does not repeat and no modifier stays on for the next key (Alt+Escape: HOME).
    void keysLeft(std::vector<RawEvent>& events, nsecs_t when) {
        std::set<int32_t> down;
        {
            std::scoped_lock l(mLock);
            down.swap(mDown);
        }
        mMappedKeys.clear();   // (their releases go elsewhere; the mapping's fingers lift with the mapping's end)
        if (down.empty()) return;
        for (int32_t code : down)
            events.push_back({.when = when, .readTime = when, .deviceId = kKeyboard, .type = EV_KEY, .code = code, .value = 0});
        events.push_back({.when = when, .readTime = when, .deviceId = kKeyboard, .type = EV_SYN, .code = SYN_REPORT});
    }

    // The desktop's keymap came (the bridge's wl_keyboard.keymap). A keymap the same as before (a bridge connected again, the
    // seat's keyboard back) changes nothing; none (the seat lost its keyboard) neither: the keyboard stays with the last one
    // the desktop had, as a device of its seat (the configuration of the apps keeps its keyboard).
    void keymap(std::vector<RawEvent>& events, const WireEvent& w, base::unique_fd fd) {
        std::string text;
        if (w.value > 0 && fd.ok() && w.code == kXkbV1) {
            void* p = mmap(nullptr, static_cast<size_t>(w.value), PROT_READ, MAP_PRIVATE, fd.get(), 0);
            if (p != MAP_FAILED) {
                text.assign(static_cast<const char*>(p), strnlen(static_cast<const char*>(p), static_cast<size_t>(w.value)));
                munmap(p, static_cast<size_t>(w.value));
            } else {
                PLOG(ERROR) << "event hub source: the desktop's keymap";
            }
        }
        if (text.empty()) {
            LOG(INFO) << "event hub source: the seat has no keyboard (the keyboard keeps the desktop's last keymap)";
            return;
        }
        if (text == mKeymapText) return;
        mKeymapText = text;
        xkb_keymap* k = mXkb == nullptr ? nullptr
                : xkb_keymap_new_from_string(mXkb, text.c_str(), XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
        if (k == nullptr) {
            LOG(ERROR) << "event hub source: the desktop's keymap does not compile";
            return;
        }
        if (mKeymap != nullptr) xkb_keymap_unref(mKeymap);
        mKeymap = k;
        if (mGroup >= xkb_keymap_num_layouts(mKeymap)) mGroup = 0;
        keyboardAnew(events, w.when);
    }
    // the desktop's layout in use (another of the keymap's groups)
    void layout(std::vector<RawEvent>& events, int32_t group) {
        if (group < 0 || static_cast<uint32_t>(group) == mGroup) return;
        mGroup = static_cast<uint32_t>(group);
        if (mKeymap != nullptr && mGroup >= xkb_keymap_num_layouts(mKeymap)) mGroup = 0;
        if (mKeymap != nullptr) keyboardAnew(events, systemTime(SYSTEM_TIME_MONOTONIC));
    }
    // The keyboard with the character map of the keymap's layout in use: as a device whose character map changed it goes and
    // comes again in one read (the reader tells the devices' change once: a keyboard all along, the configuration stays; the
    // new device's map is what KeyCharacterMap.load and KeyEvent's characters of every process take)
    void keyboardAnew(std::vector<RawEvent>& events, nsecs_t when) {
        std::shared_ptr<KeyCharacterMap> map = desktopMap();
        if (map == nullptr) return;
        {
            std::scoped_lock l(mLock);
            mDesktopMap = map;
        }
        events.push_back({.when = when, .deviceId = kKeyboard, .type = DEVICE_REMOVED});
        events.push_back({.when = when, .deviceId = kKeyboard, .type = DEVICE_ADDED});
    }

    // The character map of the desktop's layout in use: Android's Generic.kcm (the keys' behavior beside their characters:
    // fallbacks, numbers, the numeric keypad) under an overlay of what the layout types where that differs from it, as an
    // overlay of Android's keyboard layouts is made (map key for a letter or AltGr the layout puts on another key; per key its
    // characters with Shift, Caps Lock, AltGr (ralt) and Shift+AltGr; a dead key as its combining accent). Loaded under
    // kDesktopKeymap and the layout's name.
    std::shared_ptr<KeyCharacterMap> desktopMap() {
        const char* name = mKeymap != nullptr ? xkb_keymap_layout_get_name(mKeymap, mGroup) : nullptr;
        const std::string loadName = std::string(kDesktopKeymap) + (name != nullptr ? name : "");
        auto generic = KeyCharacterMap::loadContents(loadName, mGenericKcm.c_str(), KeyCharacterMap::Format::BASE);
        if (!generic.ok()) {
            LOG(ERROR) << "event hub source: Generic.kcm: " << generic.error();
            return nullptr;
        }
        if (mKeymap == nullptr) return *generic;
        const xkb_mod_mask_t sh = modMask(XKB_MOD_NAME_SHIFT), lk = modMask(XKB_MOD_NAME_CAPS), l3 = modMask("Mod5");
        // the six states of a key: base, shift, capslock, shift+capslock, ralt (AltGr: level 3), shift+ralt
        const xkb_mod_mask_t dep[6] = {0, sh, 0, sh, l3, sh | l3}, lck[6] = {0, 0, lk, lk, 0, 0};
        constexpr int32_t kMeta[6] = {0,
                                      AMETA_SHIFT_ON | AMETA_SHIFT_LEFT_ON,
                                      AMETA_CAPS_LOCK_ON,
                                      AMETA_SHIFT_ON | AMETA_SHIFT_LEFT_ON | AMETA_CAPS_LOCK_ON,
                                      AMETA_ALT_ON | AMETA_ALT_RIGHT_ON,
                                      AMETA_SHIFT_ON | AMETA_SHIFT_LEFT_ON | AMETA_ALT_ON | AMETA_ALT_RIGHT_ON};
        constexpr const char* kState[6] = {"base", "shift", "capslock", "shift+capslock", "ralt", "shift+ralt"};
        xkb_state* st = xkb_state_new(mKeymap);
        std::string maps, keys;
        std::set<int32_t> done;
        int32_t count = 0;
        for (int32_t e = 1; e < 256; e++) {
            const xkb_keysym_t* syms = nullptr;
            const int n = xkb_keymap_key_get_syms_by_level(mKeymap, e + 8, mGroup, 0, &syms);
            if (n <= 0) continue;
            const xkb_keysym_t first = xkb_keysym_to_lower(syms[0]);
            if (first >= XKB_KEY_KP_Space && first <= XKB_KEY_KP_9) continue;   // the keypad keeps Android's Num Lock
            int32_t keyCode = 0;
            uint32_t flags = 0;
            if (mKeyMap.keyLayoutMap->mapKey(e, 0, &keyCode, &flags) != OK) keyCode = AKEYCODE_UNKNOWN;
            int32_t moved = keyCode;   // the key the layout makes of it
            if (first >= XKB_KEY_a && first <= XKB_KEY_z) moved = AKEYCODE_A + static_cast<int32_t>(first - XKB_KEY_a);
            if (first == XKB_KEY_ISO_Level3_Shift) moved = AKEYCODE_ALT_RIGHT;
            if (moved == AKEYCODE_UNKNOWN || done.count(moved)) continue;
            const char* label = InputEventLookup::getLabelByKeyCode(moved);
            if (label == nullptr) continue;
            char16_t c[6];
            bool differs = moved != keyCode;
            for (int32_t s = 0; s < 6; s++) {
                xkb_state_update_mask(st, dep[s], 0, lck[s], 0, 0, mGroup);
                c[s] = character(xkb_state_key_get_one_sym(st, e + 8));
                if (c[s] != (*generic)->getCharacter(moved, kMeta[s])) differs = true;
            }
            // a key that types nothing in the layout (Return, Tab, Escape, a modifier, a function key) is Generic.kcm's
            if (moved != AKEYCODE_ALT_RIGHT && std::all_of(c, c + 6, [](char16_t x) { return x == 0; })) continue;
            if (!differs) continue;
            done.insert(moved);
            if (moved != keyCode) maps += base::StringPrintf("map key %d %s\n", e, label);
            if (moved == AKEYCODE_ALT_RIGHT) continue;   // a modifier: no characters
            count++;
            keys += base::StringPrintf("key %s {\n", label);
            const char16_t shown = first >= XKB_KEY_a && first <= XKB_KEY_z ? static_cast<char16_t>(u'A' + (first - XKB_KEY_a)) : c[0];
            if (shown != 0) keys += base::StringPrintf("    label: '\\u%04x'\n", shown);
            // Generic.kcm's fallbacks of the key with Alt, Meta and Ctrl (Alt+Space: SEARCH), as the overlay replaces the key
            constexpr std::pair<const char*, int32_t> kFallback[3] = {{"alt", AMETA_ALT_ON | AMETA_ALT_LEFT_ON},
                                                                       {"meta", AMETA_META_ON | AMETA_META_LEFT_ON},
                                                                       {"ctrl", AMETA_CTRL_ON | AMETA_CTRL_LEFT_ON}};
            for (const auto& [state, meta] : kFallback) {
                KeyCharacterMap::FallbackAction a;
                const char* to = (*generic)->getFallbackAction(moved, meta, &a) ? InputEventLookup::getLabelByKeyCode(a.keyCode) : nullptr;
                if (to != nullptr) keys += base::StringPrintf("    %s: fallback %s\n", state, to);
            }
            for (int32_t s = 0; s < 6; s++)
                keys += c[s] != 0 ? base::StringPrintf("    %s: '\\u%04x'\n", kState[s], c[s])
                                  : base::StringPrintf("    %s: none\n", kState[s]);
            keys += "}\n";
        }
        xkb_state_unref(st);
        const std::string overlayText = "type OVERLAY\n" + maps + keys;
        auto overlay = KeyCharacterMap::loadContents(loadName, overlayText.c_str(), KeyCharacterMap::Format::OVERLAY);
        if (!overlay.ok()) {
            LOG(ERROR) << "event hub source: the desktop's layout as a key character map: " << overlay.error();
            return nullptr;
        }
        (*generic)->combine(**overlay);
        LOG(INFO) << "event hub source: the desktop's keymap, layout " << mGroup << " \"" << (name != nullptr ? name : "")
                  << "\": " << count << " keys of its own";
        return *generic;
    }
    xkb_mod_mask_t modMask(const char* name) const {
        const xkb_mod_index_t i = xkb_keymap_mod_get_index(mKeymap, name);
        return i == XKB_MOD_INVALID ? 0 : (1u << i);
    }
    // a keysym as a .kcm writes its character: a dead key as its combining accent (KeyCharacterMap's COMBINING_ACCENT), no
    // control characters (Return, Tab, Escape: the keys' own in Generic.kcm), 16 bits (a .kcm character)
    static char16_t character(xkb_keysym_t ks) {
        switch (ks) {
            case XKB_KEY_dead_grave: return 0x300;
            case XKB_KEY_dead_acute: return 0x301;
            case XKB_KEY_dead_circumflex: return 0x302;
            case XKB_KEY_dead_tilde: return 0x303;
            case XKB_KEY_dead_macron: return 0x304;
            case XKB_KEY_dead_breve: return 0x306;
            case XKB_KEY_dead_abovedot: return 0x307;
            case XKB_KEY_dead_diaeresis: return 0x308;
            case XKB_KEY_dead_abovering: return 0x30a;
            case XKB_KEY_dead_doubleacute: return 0x30b;
            case XKB_KEY_dead_caron: return 0x30c;
            case XKB_KEY_dead_cedilla: return 0x327;
            case XKB_KEY_dead_ogonek: return 0x328;
        }
        const uint32_t u = xkb_keysym_to_utf32(ks);
        return u < 0x20 || u == 0x7f || u > 0xffff ? 0 : static_cast<char16_t>(u);
    }

    // ---- the key mapping (R71): keys of the seat's keyboard and a game controller's buttons and sticks as fingers on a touch
    // screen of their own (kKeymap, AOSP's MultiTouchInputMapper), at the places the user set on the app's window: a key held
    // is a finger held there (a tap when let go at once); a stick of four keys or a controller's stick is a finger down at its
    // centre and moved out by its radius the way it points. Each binding is a finger of its own (pointer ids side by side).
    // What a binding takes is not the app's: the key, the button, the stick's axes; everything else goes on as before. The
    // bridge tells the mapping of the window with the keyboard (kSeatMapping) and none while the app's setting is off, an editor
    // has the input method, the editor of the mapping is open or no window of Android's has the keyboard: the fingers lift then
    struct Binding {
        char kind = 't';               // 't' a tap, 's' a stick of four keys, 'a' a controller's stick
        int32_t codes[4] = {};         // t: its key; s: up, left, down, right; a: its two axes (x, y)
        int32_t x = 0, y = 0, r = 0;   // in 1/10000 of the window (r: of its shorter side)
        uint32_t held = 0;             // t: its key down; s: the bits of its keys down (as codes)
        float ax = 0, ay = 0;          // a: where the stick is (-1 .. 1)
        int32_t slot = -1;             // its finger (-1: none)
        int32_t fx = 0, fy = 0;        // ... and where it is
    };

    // the bridge's mapping (text: "X Y W H" and the bindings, "" none); a new window place keeps the fingers, new bindings lift them
    void mapping(std::vector<RawEvent>& events, const std::string& text, nsecs_t when) {
        std::istringstream in(text);
        int32_t x = 0, y = 0, w = 0, h = 0, pw = 0, ph = 0;
        std::vector<Binding> bindings;
        bool ok = !text.empty() && static_cast<bool>(in >> x >> y >> w >> h >> pw >> ph) && w > 0 && h > 0 && pw > 0 && ph > 0;
        for (std::string kind; ok && in >> kind;) {
            Binding b;
            b.kind = kind.size() == 1 ? kind[0] : '?';
            const int32_t codes = b.kind == 't' ? 1 : b.kind == 's' ? 4 : b.kind == 'a' ? 2 : 0;
            for (int32_t c = 0; c < codes; c++) ok = ok && static_cast<bool>(in >> b.codes[c]);
            ok = ok && codes > 0 && static_cast<bool>(in >> b.x >> b.y) && (b.kind == 't' || static_cast<bool>(in >> b.r));
            bindings.push_back(b);
        }
        if (!text.empty() && !ok) LOG(ERROR) << "event hub source: a key mapping not understood: \"" << text << "\"";
        if (!ok) bindings.clear(), w = 0;
        const bool same = ok && mMapOn && bindings.size() == mMap.size() &&
                std::equal(bindings.begin(), bindings.end(), mMap.begin(), [](const Binding& a, const Binding& b) {
                    return a.kind == b.kind && std::equal(a.codes, a.codes + 4, b.codes) && a.x == b.x && a.y == b.y && a.r == b.r;
                });
        if (!same) liftAll(events, when);
        if (ok && (!mMapOn || x != mMapX || y != mMapY || w != mMapW || h != mMapH || !same))
            LOG(INFO) << "event hub source: key mapping on the window at " << x << "," << y << " " << w << "x" << h << ": "
                      << bindings.size() << " bindings" << (same ? " (the same, the window moved)" : "");
        else if (!ok && mMapOn)
            LOG(INFO) << "event hub source: key mapping off";
        mMapOn = ok;
        mMapX = x, mMapY = y, mMapW = w, mMapH = h, mMapPixelsW = pw, mMapPixelsH = ph;
        if (!same) mMap = std::move(bindings);
    }
    // a key of the seat's keyboard (scan code): the mapping's when it binds its key code (and then its release and repeats too)
    bool mappedKey(std::vector<RawEvent>& events, int32_t scan, int32_t value, nsecs_t when) {
        auto held = mMappedKeys.find(scan);
        if (held != mMappedKeys.end() && value != 1) {
            if (value == 0) {
                press(events, held->second, false, when);
                mMappedKeys.erase(held);
            }
            return true;
        }
        if (held != mMappedKeys.end()) mMappedKeys.erase(held);   // (its release went elsewhere: down anew)
        if (!mMapOn || value != 1) return false;
        int32_t keyCode = AKEYCODE_UNKNOWN, meta = 0;
        uint32_t flags = 0;
        if (mapKey(kKeyboard, scan, 0, 0, &keyCode, &meta, &flags) != OK || !press(events, keyCode, true, when)) return false;
        mMappedKeys[scan] = keyCode;
        return true;
    }
    // a controller's event: the mapping's when it binds the button's key code or the axis
    bool mappedController(std::vector<RawEvent>& events, const RawEvent& e) {
        if (!evdev(e.deviceId)) return false;
        const RawDeviceId raw = e.deviceId - kEvdev;
        if (e.type == EV_KEY) {
            const auto button = std::make_pair(e.deviceId, e.code);
            auto held = mMappedButtons.find(button);
            if (held != mMappedButtons.end() && e.value != 1) {
                if (e.value == 0) {
                    press(events, held->second, false, e.when);
                    mMappedButtons.erase(held);
                }
                return true;
            }
            if (held != mMappedButtons.end()) mMappedButtons.erase(held);   // (its release was dropped: down anew)
            if (!mMapOn || e.value != 1) return false;
            int32_t keyCode = AKEYCODE_UNKNOWN, meta = 0;
            uint32_t flags = 0;
            if (mEvdev->mapKey(raw, e.code, 0, 0, &keyCode, &meta, &flags) != OK || !press(events, keyCode, true, e.when)) return false;
            mMappedButtons[button] = keyCode;
            return true;
        }
        if (e.type != EV_ABS || !mMapOn) return false;
        AxisInfo info;
        if (mEvdev->mapAxis(raw, e.code, &info) != OK || info.mode == AxisInfo::MODE_SPLIT) return false;
        const std::optional<RawAbsoluteAxisInfo> range = mEvdev->getAbsoluteAxisInfo(raw, e.code);
        if (!range || range->maxValue <= range->minValue) return false;
        const float span = static_cast<float>(range->maxValue - range->minValue);
        float v = 2.0f * static_cast<float>(e.value - range->minValue) / span - 1.0f;
        const float flat = std::max(2.0f * static_cast<float>(range->flat) / span, 0.1f);   // (as the reader centres it, at least 10 %)
        if (std::fabs(v) < flat) v = 0;
        if (info.mode == AxisInfo::MODE_INVERT) v = -v;
        bool taken = false;
        for (Binding& b : mMap) {
            if (b.kind != 'a' || (b.codes[0] != info.axis && b.codes[1] != info.axis)) continue;
            (b.codes[0] == info.axis ? b.ax : b.ay) = v;
            place(events, b, e.when);
            taken = true;
        }
        return taken;
    }
    // a key code down or up: the bindings of it (whether there is one)
    bool press(std::vector<RawEvent>& events, int32_t keyCode, bool down, nsecs_t when) {
        bool taken = false;
        for (Binding& b : mMap) {
            const int32_t n = b.kind == 't' ? 1 : b.kind == 's' ? 4 : 0;
            for (int32_t c = 0; c < n; c++) {
                if (b.codes[c] != keyCode) continue;
                if (down) b.held |= 1u << c; else b.held &= ~(1u << c);
                taken = true;
            }
            if (n > 0 && std::find(b.codes, b.codes + n, keyCode) != b.codes + n) place(events, b, when);
        }
        return taken;
    }
    // a binding's finger where its keys or stick put it: down, moved or lifted
    void place(std::vector<RawEvent>& events, Binding& b, nsecs_t when) {
        const double cx = mMapX + b.x * static_cast<double>(mMapW) / 10000, cy = mMapY + b.y * static_cast<double>(mMapH) / 10000;
        const double r = b.r * static_cast<double>(std::min(mMapPixelsW, mMapPixelsH)) / 10000;   // (display pixels)
        const double rx = r * mMapW / mMapPixelsW, ry = r * mMapH / mMapPixelsH;
        double dx = 0, dy = 0;
        bool want = mMapOn;
        if (b.kind == 't') {
            want = want && b.held != 0;
        } else if (b.kind == 's') {
            const auto on = [&](int32_t c) { return static_cast<double>((b.held >> c) & 1u); };
            dx = on(3) - on(1), dy = on(2) - on(0);
            const double length = std::hypot(dx, dy);
            if (length > 0) dx /= length, dy /= length;
            want = want && b.held != 0;
        } else {
            dx = b.ax, dy = b.ay;
            const double length = std::hypot(dx, dy);
            if (length > 1) dx /= length, dy /= length;
            want = want && length > 0;
        }
        const int32_t x = static_cast<int32_t>(std::lround(cx + rx * dx)), y = static_cast<int32_t>(std::lround(cy + ry * dy));
        if (!want) {
            if (b.slot >= 0) finger(events, b, -1, 0, 0, when);
            return;
        }
        if (b.slot < 0) {
            int32_t slot = 0;
            while (slot < kTouchSlots && (mSlots & (1u << slot))) slot++;
            if (slot == kTouchSlots) return;   // (ten fingers down: no more)
            mSlots |= 1u << slot;
            b.slot = slot;
            mTrackingId = (mTrackingId + 1) & 0xffff;
            // a stick's finger goes down at its centre, then out (where the app sees a stick's touch begin)
            finger(events, b, mTrackingId, static_cast<int32_t>(std::lround(cx)), static_cast<int32_t>(std::lround(cy)), when);
        }
        if (x != b.fx || y != b.fy) finger(events, b, 0, x, y, when);
    }
    // one report of a binding's finger: down (id > 0, a tracking id), moved (0) or up (-1)
    void finger(std::vector<RawEvent>& events, Binding& b, int32_t id, int32_t x, int32_t y, nsecs_t when) {
        const auto add = [&](int32_t type, int32_t code, int32_t value) {
            events.push_back({.when = when, .readTime = when, .deviceId = kKeymap, .type = type, .code = code, .value = value});
        };
        add(EV_ABS, ABS_MT_SLOT, b.slot);
        if (id != 0) add(EV_ABS, ABS_MT_TRACKING_ID, id);
        if (id >= 0) {
            add(EV_ABS, ABS_MT_POSITION_X, x);
            add(EV_ABS, ABS_MT_POSITION_Y, y);
        }
        add(EV_SYN, SYN_REPORT, 0);
        if (id > 0 || id < 0)
            LOG(INFO) << "event hub source: key mapping: finger " << b.slot << (id > 0 ? " down" : " up") << " for "
                      << (b.kind == 't' ? "the key " : b.kind == 's' ? "the stick of the keys " : "the stick of the axes ")
                      << b.codes[0] << (id > 0 ? base::StringPrintf(" at %d,%d", x, y) : std::string());
        if (id < 0) {
            mSlots &= ~(1u << b.slot);
            b.slot = -1;
        } else {
            b.fx = x, b.fy = y;
        }
    }
    // the mapping goes or changes: its fingers lift, its keys and buttons held stay its own until they are let go
    void liftAll(std::vector<RawEvent>& events, nsecs_t when) {
        for (Binding& b : mMap) {
            b.held = 0, b.ax = b.ay = 0;
            if (b.slot >= 0) finger(events, b, -1, 0, 0, when);
        }
    }

    // The seat's touch came or went: the touch screen comes or goes with it (fingers on it go with the device, as the reader
    // lets go of a device's pointers when it is removed)
    void touchScreen(std::vector<RawEvent>& events, bool on, nsecs_t when) {
        if (on == mTouchScreen) return;
        mTouchScreen = on;
        LOG(INFO) << "event hub source: the seat " << (on ? "has" : "has no") << " touch: the touch screen " << (on ? "comes" : "goes");
        events.push_back({.when = when, .deviceId = kTouchScreen, .type = on ? DEVICE_ADDED : DEVICE_REMOVED});
    }
    // the desktop ended the lock of Pointer Capture (the user's Escape, or the compositor ended it)
    void captureEnd() {
        LOG(INFO) << "event hub source: the desktop ended Pointer Capture";
        if (mEndCapture) mEndCapture();
    }
    void sendCaptureLocked() {
        if (!mClient.ok()) return;
        WirePointer w{.shape = kCapture, .width = mCapture};
        if (send(mClient.get(), &w, sizeof(w), MSG_NOSIGNAL) < 0) PLOG(WARNING) << "event hub source: Pointer Capture to the bridge";
    }

    // The controller's pointer; while the reader captures the pointer the desktop's stays hidden (AOSP fades it at the capture,
    // a mouse event meanwhile, the mouse tool's release of a button held since before it, would unfade it)
    void sendPointerLocked() {
        if (!mClient.ok()) return;
        WirePointer w = mCapture != 0 ? WirePointer{.shape = kHidden} : mPointer;
        iovec v{.iov_base = &w, .iov_len = sizeof(w)};
        alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int))] = {};
        msghdr m{.msg_iov = &v, .msg_iovlen = 1};
        if (w.shape == kOwnBitmap && mPixels.ok()) {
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
    int32_t mCapture = 0;   // the reader's PointerCaptureMode (mClientLock)
    std::function<void()> mEndCapture;
    InputDeviceIdentifier mKeyboardId, mTouchId, mGesturesId, mTouchScreenId, mRelativeId, mKeymapId, mVirtualId;
    KeyMap mKeyMap, mVirtualMap;
    PropertyMap mTouchConfig, mGesturesConfig, mTouchScreenConfig, mKeymapConfig;
    bool mTouchScreen = false;   // the seat has touch: the touch screen is there (the reader's thread)
    bool mAdded = false;
    // the keyboard (the reader's thread): the desktop's keymap, its layout in use, the character map made of them
    std::string mGenericKcm, mKeymapText;
    xkb_context* mXkb = nullptr;
    xkb_keymap* mKeymap = nullptr;
    uint32_t mGroup = 0;
    std::shared_ptr<KeyCharacterMap> mDesktopMap;   // (mLock)
    mutable std::mutex mLock;
    std::set<int32_t> mDown;   // scan codes of keys held
    std::unique_ptr<EventHub> mEvdev;   // AOSP's, on /dev/input
    mutable std::mutex mEvdevLock;
    std::set<RawDeviceId> mControllers;   // its devices the reader has (EventHub's ids)
    std::vector<RawEvent> mPending;       // their events for the reader
    bool mSeatFocus = false;
    // the key mapping (the reader's thread): the window's place on the touch screen's axes, its bindings, the fingers' slots
    bool mMapOn = false;
    int32_t mMapX = 0, mMapY = 0, mMapW = 0, mMapH = 0, mMapPixelsW = 1, mMapPixelsH = 1;
    std::vector<Binding> mMap;
    uint32_t mSlots = 0;
    int32_t mTrackingId = 0;
    std::map<int32_t, int32_t> mMappedKeys;   // the keyboard's keys (scan codes) the mapping took when they went down: their key codes
    std::map<std::pair<RawDeviceId, int32_t>, int32_t> mMappedButtons;   // ... and the controllers' buttons
};

EventHubSource* gSource = nullptr;   // the one InputManager made

// The listener between the reader and the next stage (frameworks-native-0048): it hands everything on and tells the source
// the reader's Pointer Capture. When the desktop ends the lock, it ends the capture as the reader ends one: a capture change
// to "none" to the next stage (the dispatcher takes a reader's end of a capture at any sequence number, tells the app and
// asks the reader to end its own, whose end then changes nothing)
class ReaderListener : public InputListenerInterface {
public:
    explicit ReaderListener(InputListenerInterface& next) : mNext(next) {
        if (gSource != nullptr) gSource->setCaptureEnd([this] { end(); });
    }
    void notifyInputDevicesChanged(const NotifyInputDevicesChangedArgs& a) override { mNext.notify(a); }
    void notifyKey(const NotifyKeyArgs& a) override { mNext.notify(a); }
    void notifyMotion(const NotifyMotionArgs& a) override { mNext.notify(a); }
    void notifySwitch(const NotifySwitchArgs& a) override { mNext.notify(a); }
    void notifySensor(const NotifySensorArgs& a) override { mNext.notify(a); }
    void notifyVibratorState(const NotifyVibratorStateArgs& a) override { mNext.notify(a); }
    void notifyDeviceReset(const NotifyDeviceResetArgs& a) override { mNext.notify(a); }
    void notifyPointerCaptureChanged(const NotifyPointerCaptureChangedArgs& a) override {
        mCaptured = a.request.isEnable();
        if (gSource != nullptr) gSource->capture(static_cast<int32_t>(a.request.mode));
        mNext.notify(a);
    }

private:
    void end() {   // (the reader's thread, as the reader's own notifications)
        if (!mCaptured) return;
        mCaptured = false;
        if (gSource != nullptr) gSource->capture(0);
        mNext.notify(NotifyPointerCaptureChangedArgs(mIds.nextId(), systemTime(SYSTEM_TIME_MONOTONIC), PointerCaptureRequest()));
    }

    InputListenerInterface& mNext;
    IdGenerator mIds{IdGenerator::Source::INPUT_READER};
    bool mCaptured = false;
};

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

// The reader's listener: the next stage's, with the reader's Pointer Capture for the bridge (frameworks-native-0048)
extern "C" __attribute__((visibility("default"))) void createReaderListener(
        android::InputListenerInterface& next, std::unique_ptr<android::InputListenerInterface>* out) {
    *out = std::make_unique<android::ReaderListener>(next);
}

// The mouse's pointer is the desktop's; touch spots and a stylus's pointer stay the policy's (frameworks-native-0032)
extern "C" __attribute__((visibility("default"))) void createPointerController(
        android::PointerControllerInterface::ControllerType type, std::shared_ptr<android::PointerControllerInterface>* out) {
    if (type == android::PointerControllerInterface::ControllerType::MOUSE) *out = std::make_shared<android::DesktopPointer>();
}
