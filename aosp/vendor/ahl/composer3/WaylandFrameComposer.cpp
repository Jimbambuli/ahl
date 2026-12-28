#include "WaylandFrameComposer.h"

#include "BufferReader.h"

#include <android-base/properties.h>
#include <fcntl.h>
#include <inttypes.h>
#include <android-base/unique_fd.h>
#include <cros_gralloc_handle.h>
#include <drm_fourcc.h>
#include <linux/dma-buf.h>
#include <linux/input-event-codes.h>
#include <log/log.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sync/sync.h>
#include <linux/sockios.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include <algorithm>
#include <cstdlib>
#include <array>
#include <cmath>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <map>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

#include "Display.h"
#include "Layer.h"
#include "Time.h"
#include "alpha-modifier-v1-client-protocol.h"
#include "color-representation-v1-client-protocol.h"
#include "cursor-shape-v1-client-protocol.h"
#include "linux-dmabuf-unstable-v1-client-protocol.h"
#include "pointer-constraints-unstable-v1-client-protocol.h"
#include "pointer-gestures-unstable-v1-client-protocol.h"
#include "presentation-time-client-protocol.h"
#include "relative-pointer-unstable-v1-client-protocol.h"
#include "text-input-unstable-v3-client-protocol.h"
#include "viewporter-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"
#include "xdg-activation-v1-client-protocol.h"
#include "xdg-decoration-unstable-v1-client-protocol.h"
#include "xdg-foreign-unstable-v2-client-protocol.h"
#include "xdg-output-unstable-v1-client-protocol.h"
#include "xdg-session-management-v1-client-protocol.h"
#include "xdg-shell-client-protocol.h"
#include "xdg-toplevel-icon-v1-client-protocol.h"

#ifndef DMA_BUF_IOCTL_EXPORT_SYNC_FILE   // Linux 6.0 uapi, if the headers are older
struct dma_buf_export_sync_file {
    __u32 flags;
    __s32 fd;
};
#define DMA_BUF_IOCTL_EXPORT_SYNC_FILE _IOWR(DMA_BUF_BASE, 2, struct dma_buf_export_sync_file)
#endif

namespace aidl::android::hardware::graphics::composer3::impl {
namespace {

// a task without layers for this long is hidden, not between two of its frames: Android hides a living task (moved to the
// back, the home screen in front), or removes it ("removed" comes then). Other tasks above it on the display do not hide it:
// SurfaceFlinger covers a layer by its own task's only (frameworks/native the-windows-a-host-shows-tasks-in)
constexpr int64_t kGoneAfterNs = 500000000;
// a task with layers waits for the broker's word on it (ahl.DesktopTasks tells "app" or "home" as soon as Android knows the
// task's kind, and every task when the bridge connects); none in this time is an error in the log, the task stays without a
// window until it comes. The bridge connects every 500 ms (loop), the broker tells within milliseconds; one second covers a
// connection made after the task's first frame and a broker busy at boot
constexpr int64_t kToldWithinNs = 1000000000;
// a start by the app of the active window is the user's (an activation with the serial of the user's input there) only within
// AOSP's grace period after that input: ActivityTaskManagerService.ACTIVITY_BG_START_GRACE_PERIOD_MS, the time an app may still
// start activities after its last one started or finished. A start by a timer later comes
// without the focus, as a start without the user's input
constexpr int64_t kStartGraceNs = 10000000000;
constexpr int32_t kTouch = 1, kKeyboard = 2;   // devices of the EventHub source (vendor/ahl/input/EventHubSource.cpp)
// ... and its touch screen of two fingers (multi-touch, slots 0 and 1): the touch gestures of the desktop's pointer, a
// touchpad's pinch and the mouse's shortcuts as two fingers around the pointer (State::Fingers), and the left button as one
// finger where the app takes it so (State::fingerOn)
constexpr int32_t kGestures = 3;
constexpr uint32_t kPressing = 1 << (BTN_LEFT - BTN_MOUSE) | 1 << (BTN_RIGHT - BTN_MOUSE) | 1 << (BTN_MIDDLE - BTN_MOUSE);   // buttons that press (a gesture; the others are keys to Android)
constexpr uint32_t kLeft = 1 << (BTN_LEFT - BTN_MOUSE);
// ... the desktop's touch screen (multi-touch, kTouchSlots slots; there while the seat has touch, kSeatTouch) and the seat's
// mouse as a relative mouse, for Pointer Capture (State::lockedPointer)
constexpr int32_t kTouchScreen = 4, kRelative = 5;
constexpr int32_t kTouchSlots = 10;
constexpr int32_t kMtToolFinger = 0, kMtToolPalm = 2;   // ABS_MT_TOOL_TYPE's MT_TOOL_FINGER and MT_TOOL_PALM
// AOSP's ScaleGestureDetector scales from a span of config_minScalingSpan on (27 mm, 32 mm in a window from sw600dp on, at
// the display's dpi, displayDpi) and once the span changed by more than twice config_viewConfigurationTouchSlop (8 dp)
constexpr double kMinSpanMm = 27, kMinSpanLargeMm = 32, kLargeSwDp = 600, kSpanSlopDp = 16;
constexpr double kStrokeRoom = 1.7;           // the fingers slant where the window has less than this times the least span
constexpr double kZoomDetent = 1.25;          // Ctrl + wheel: a detent zooms by this (up: in), a part of one in proportion
constexpr double kTurnDetent = M_PI / 12;     // Ctrl + Shift + wheel: a detent turns by 15 degrees (down: clockwise)
constexpr int32_t kWheelTicks = 5;            // ... smoothly: the fingers move a detent's way in this many events
constexpr int64_t kTickNs = 16000000;         // ... this far apart
constexpr int64_t kWheelEndNs = 300000000;    // ... and lift when the wheel rested this long
// the seat keyboard's real modifiers (xkb's indices of Shift, Control, Mod1 and Mod4 are fixed: xkbcommon's builtin order)
constexpr uint32_t kModShift = 1u << 0, kModControl = 1u << 2, kModAlt = 1u << 3, kModSuper = 1u << 6;
// ... and the seat itself: whether its keyboard focus is on a window of Android's (type kSeatFocus, value 1 or 0). Game
// controllers are no part of the seat; the source reads them and hands their events on only while the focus is here. A seat
// without a keyboard has no keyboard focus to tell: there the window the desktop shows active (xdg_toplevel's state) has it
constexpr int32_t kSeatDevice = 0, kSeatFocus = 1;
// ... the seat's keyboard as the desktop has it: its keymap (type kSeatKeymap, code the wl_keyboard keymap format, value the
// size; the keymap's descriptor with the message, SCM_RIGHTS; value 0 and no descriptor: the seat has no keyboard) and the
// layout of it in use (type kSeatLayout, value the xkb group of wl_keyboard.modifiers). The source makes the keyboard's key
// character map of them: a key types what it types on the desktop
constexpr int32_t kSeatKeymap = 2, kSeatLayout = 3;
// ... whether the seat has touch (type kSeatTouch, value 1 or 0; the source's touch screen comes and goes with it) and the
// desktop's end of Pointer Capture (type kSeatCaptureEnd: the user's Escape, or the compositor ended the lock)
constexpr int32_t kSeatTouch = 4, kSeatCaptureEnd = 5;
constexpr int32_t kSeatWindow = 6;   // ... the window a device's events are on (State::on)
constexpr int64_t kTurnNs = 1000000000;   // the tasks' new bounds after the display turned, at the latest
constexpr int32_t kNoOpWidth = 720, kNoOpHeight = 1280, kNoOpDpi = 320;   // as findNoOpDisplays (DisplayFinder.cpp)
// The display's dpi is its density (set before the composer starts), as AOSP has it for a display of unknown size
// (DisplayDeviceInfo.setAssumedDensityForExternalDisplay): the one display is on outputs of any size
int32_t displayDpi() {
    static const int32_t dpi = ::android::base::GetIntProperty<int32_t>("ro.sf.lcd_density", kNoOpDpi, 1);
    return dpi;
}
constexpr double kContactMm = 7;   // a finger's contact where nothing tells it (a usual fingertip's)
int32_t contact() { return static_cast<int32_t>(std::lround(kContactMm / 25.4 * displayDpi())); }   // ... in display pixels
constexpr uint32_t kNoOpHz = 30;
// WindowManager's types of the system's dialogs (WindowManager.LayoutParams): a window of no task of one of them is a
// window of the desktop of its own, as on a device it lies over the apps for the user to answer (the crash and ANR dialogs,
// BaseErrorDialog: TYPE_SYSTEM_ALERT, of a persistent process TYPE_SYSTEM_ERROR; TYPE_SYSTEM_DIALOG, TYPE_KEYGUARD_DIALOG)
constexpr int32_t kTypeSystemAlert = 2003, kTypeSystemDialog = 2008, kTypeKeyguardDialog = 2009, kTypeSystemError = 2010;
constexpr int64_t kReconnectNs = 500000000, kReconnectMostNs = 10000000000, kReconnectQuietNs = 60000000000;   // WaylandFrameComposer::run
constexpr int64_t kHangLookNs = 50000000;   // while the compositor does not read: whether it does again
constexpr uint64_t kUnusedFrames = 600;   // a buffer not used in so many frames goes (State::dropUnused)
constexpr size_t kPlanesMost = 16;   // a window's layers the desktop composes, as a display's hardware has few planes: SurfaceFlinger the others
constexpr size_t kUntoldMost = 262144;   // bytes of lines the broker has not read (State::sendUntold)
constexpr int64_t kFeedbackNs = 1000000000;   // a presentation feedback not answered in it: another is asked for
constexpr size_t kRefusedMost = 8;   // buffers of a layer the compositor refused: no more are tried
constexpr int32_t kTypeWallpaper = 2013;   // (an app's live wallpaper: behind the home screen, no window of the desktop)
// an app's uid (Process.FIRST_APPLICATION_UID .. LAST_APPLICATION_UID of any user): its windows of no task (an overlay, its
// own toast view) are windows of the desktop of their app
bool appUid(int32_t uid) { return uid >= 0 && uid % 100000 >= 10000 && uid % 100000 <= 19999; }
// an app's window types that lie over other apps on a device (WindowManager.LayoutParams)
bool overlayType(int32_t type) {
    switch (type) {
        case 2002: case 2003: case 2005: case 2006: case 2007: case 2010:   // PHONE, SYSTEM_ALERT, TOAST, SYSTEM_OVERLAY, PRIORITY_PHONE, SYSTEM_ERROR
        case 2032: case 2038:   // ACCESSIBILITY_OVERLAY, APPLICATION_OVERLAY
            return true;
        default: return false;
    }
}
// a window's input flags (frameworks/native the-windows-a-host-shows-tasks-in, Layer::getWindowInput): WindowManager's NOT_TOUCHABLE and NOT_FOCUSABLE
constexpr uint32_t kNotTouchable = 1, kNotFocusable = 2;
const char* inputText(uint32_t input) {
    switch (input & (kNotTouchable | kNotFocusable)) {
        case kNotTouchable: return " not touchable (no decoration, an empty input region)";
        case kNotFocusable: return " not focusable (never activated by the bridge)";
        case kNotTouchable | kNotFocusable:
            return " not touchable (no decoration, an empty input region), not focusable (never activated by the bridge)";
        default: return " touchable and focusable";
    }
}

// A window that decorates itself (xdg-decoration client side, or a compositor without it): its shadow and the band around it
// to resize it from, as the desktop's windows of that kind have them (GTK's client-side decorations: the toplevel's surface
// is larger than the window, its window geometry the window). Neutral until the desktop's style comes from its Settings
// portal: libadwaita's window.csd (its style sheet, libadwaita 1.10): corners of 15 px, box-shadows
// 0 0 14px 5px 15 %, 0 0 5px 2px 10 %, 0 0 0 1px 5 % black focused, 0 0 10px 5px 8 %, 0 0 0 1px 5 % unfocused; the band
// 12 px wide (logical pixels). The shadow lies outside the window's shape only; the window's own corners are its contents'.
struct BoxShadow {
    int32_t y, blur, spread;
    uint8_t alpha;   // of black, 0..255
};
constexpr BoxShadow kShadowFocused[] = {{0, 14, 5, 38}, {0, 5, 2, 26}, {0, 0, 1, 13}};
constexpr BoxShadow kShadowUnfocused[] = {{0, 10, 5, 20}, {0, 0, 1, 13}, {0, 0, 0, 0}};
constexpr int32_t kCornerRadius = 15, kBand = 12;
constexpr int32_t kMargin = 26;   // the shadow's margin around the window: as far as a shadow reaches (1.5 blur + spread), >= the band

// the window of the desktop a layer belongs to: its task's (the task id, > 0), a window of no task of its own (minus the id
// of the outermost layer that carries the window's type, WindowManager's window surface, < 0; frameworks/native the-windows-a-host-shows-tasks-in,
// frameworks/base overlay-of-a-window-without-task): a system dialog's, or an app's (its owner's uid an app's: an overlay, a toast view of its own), or
// none (0: a layer of the display). appWindows: the windows of no task that have a layer of an app's uid in this frame; a
// layer of another uid on such a window (the system's overlay on it, the broker's caption: frameworks/base overlay-of-a-window-without-task) is its too
int32_t windowOfLayer(const Layer* layer, const std::set<int32_t>& appWindows) {
    if (layer->getTaskId() != 0) return layer->getTaskId();
    const int32_t window = -static_cast<int32_t>(layer->getWindowId() & 0x7fffffff);
    switch (layer->getWindowType()) {
        case 0:
        case kTypeWallpaper:
            return 0;
        case kTypeSystemAlert:
        case kTypeSystemDialog:
        case kTypeKeyguardDialog:
        case kTypeSystemError:
            return window;
        default:
            return appUid(layer->getOwnerUid()) || appWindows.count(window) != 0 ? window : 0;
    }
}

// the logical size and the refresh period (ns, 0: unknown) of the desktop's output (init), for the display finder
std::atomic<int32_t> gOutputWidth{0}, gOutputHeight{0};
std::atomic<int64_t> gOutputPeriod{0};

struct WireEvent {   // as EventHubSource.cpp reads it
    int64_t when;
    int32_t device;
    int32_t type, code, value;
};
// the pointer Android's window under it chose, from EventHubSource.cpp (its pointer controller, frameworks/native event-hub-library): a
// shape of cursor-shape-v1, kPointerHidden, or kPointerOwnBitmap, an app's own bitmap (PointerIcon.create) whose pixels come
// as a memfd with the message (premultiplied ARGB8888, width * 4 bytes a row, display pixels)
struct WirePointer {
    int32_t shape;
    int32_t width, height, hotX, hotY;
};
constexpr int32_t kPointerHidden = 0, kPointerOwnBitmap = -1;
// ... or the reader's Pointer Capture (shape kPointerCapture, width its PointerCaptureMode: 0 none, else captured)
constexpr int32_t kPointerCapture = -2;
// wp_cursor_shape_device_v1.shape (version 1) by name, for the log
constexpr const char* kShapeNames[] = {"hidden", "default", "context_menu", "help", "pointer", "progress", "wait", "cell",
        "crosshair", "text", "vertical_text", "alias", "copy", "move", "no_drop", "not_allowed", "grab", "grabbing", "e_resize",
        "n_resize", "ne_resize", "nw_resize", "s_resize", "se_resize", "sw_resize", "w_resize", "ew_resize", "ns_resize",
        "nesw_resize", "nwse_resize", "col_resize", "row_resize", "all_scroll", "zoom_in", "zoom_out"};
constexpr int32_t kShapes = static_cast<int32_t>(sizeof(kShapeNames) / sizeof(kShapeNames[0]));

int64_t nowNs() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return static_cast<int64_t>(t.tv_sec) * 1000000000 + t.tv_nsec;
}
// The compositor's time of an event (its ms of CLOCK_MONOTONIC, 32 bits, as KWin, Mutter and Weston stamp wl_touch) as
// CLOCK_MONOTONIC ns: what the reader takes as the event's time (velocities and flings of events that come bunched). A time
// not of that clock (in the future, or older than 10 s) is the arrival's
int64_t eventNs(uint32_t ms) {
    const int64_t now = nowNs();
    const uint32_t age = static_cast<uint32_t>(now / 1000000) - ms;
    return age <= 10000 ? now - int64_t{age} * 1000000 : now;
}

// alpha-modifier-v1's factor
uint32_t multiplier(float alpha) { return static_cast<uint32_t>(std::lround(static_cast<double>(alpha) * UINT32_MAX)); }

// the DRM format of the same pixels without their alpha (a layer with BlendMode NONE)
uint32_t opaqueFormat(uint32_t format) {
    switch (format) {
        case DRM_FORMAT_ABGR8888: return DRM_FORMAT_XBGR8888;
        case DRM_FORMAT_ARGB8888: return DRM_FORMAT_XRGB8888;
        case DRM_FORMAT_ABGR2101010: return DRM_FORMAT_XBGR2101010;
        case DRM_FORMAT_ABGR16161616F: return DRM_FORMAT_XBGR16161616F;
        default: return format;
    }
}

// the format every compositor takes in shared memory that has the same pixels with red and blue exchanged, 0 without one
uint32_t exchangedFormat(uint32_t format) {
    switch (format) {
        case DRM_FORMAT_ABGR8888: return DRM_FORMAT_ARGB8888;
        case DRM_FORMAT_XBGR8888: return DRM_FORMAT_XRGB8888;
        default: return 0;
    }
}

// n pixels of 32 bits, exchange: with their first and third byte exchanged (RGBA and BGRA)
void copyPixels(uint32_t* to, const uint32_t* px, size_t n, bool exchange) {
    if (!exchange) { memcpy(to, px, n * 4); return; }
    for (size_t i = 0; i < n; i++) to[i] = (px[i] & 0xff00ff00) | ((px[i] & 0xff) << 16) | ((px[i] >> 16) & 0xff);
}

// a buffer without a GPU is a memfd (vendor/ahl/gralloc), which the desktop takes as wl_shm
bool inSharedMemory(const cros_gralloc_handle* ch) { return fcntl(ch->fds[0], F_GET_SEALS) >= 0; }

// a format of luma and chroma (YCbCr): its colours depend on the matrix and range of the layer's dataspace (BT.601 for a
// video of standard definition), which core Wayland and linux-dmabuf do not tell the desktop: a compositor converts with
// one of its own (KWin: BT.709, the media part's quadrants)
bool isYcbcr(uint32_t format) {
    switch (format) {
        case DRM_FORMAT_NV12: case DRM_FORMAT_NV21: case DRM_FORMAT_NV16: case DRM_FORMAT_NV61: case DRM_FORMAT_P010:
        case DRM_FORMAT_YUV420: case DRM_FORMAT_YVU420: case DRM_FORMAT_YUYV: case DRM_FORMAT_UYVY:
            return true;
        default:
            return false;
    }
}

// A YCbCr layer's matrix coefficients and range (color-representation-v1) from its dataspace: its standard (BT.709, the
// BT.601 ones, BT.2020 and its constant luminance, BT.470 M as FCC's) and range; an unspecified standard or range as BT.601
// and limited (the video's convention, EGL's YUV default, EXT_yuv_surface), the legacy dataspaces (V0 values without their
// fields: JFIF full, the BT.601 ones and BT.709 limited). {0, 0}: none fits (another standard, the extended range)
std::pair<uint32_t, uint32_t> ycbcrOf(common::Dataspace dataspace) {
    constexpr uint32_t kStandardMask = 0x3fu << 16, kRangeMask = 0x7u << 27;
    const uint32_t d = static_cast<uint32_t>(dataspace);
    switch (d) {
        case 0x101: return {WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT601, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_FULL};
        case 0x102:
        case 0x103: return {WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT601, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_LIMITED};
        case 0x104: return {WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT709, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_LIMITED};
        default: break;
    }
    uint32_t coefficients = 0;
    switch ((d & kStandardMask) >> 16) {
        case 0: case 2: case 3: case 4: case 5: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT601; break;
        case 1: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT709; break;
        case 6: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT2020; break;
        case 7: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_BT2020_CL; break;
        case 8: coefficients = WP_COLOR_REPRESENTATION_SURFACE_V1_COEFFICIENTS_FCC; break;
        default: return {0, 0};
    }
    switch ((d & kRangeMask) >> 27) {
        case 1: return {coefficients, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_FULL};
        case 0: case 2: return {coefficients, WP_COLOR_REPRESENTATION_SURFACE_V1_RANGE_LIMITED};
        default: return {0, 0};
    }
}

// Android's buffer transform of a layer (HWC, as ui::Transform composes it: the buffer's flips, then a quarter turn clockwise)
// as Wayland's (wl_surface.set_buffer_transform: what the client says it did to its picture; the compositor shows the buffer
// with the inverse of it): the transform that shows the same picture. Wayland's quarter turns are counter-clockwise for the
// client's side, so the compositor's turn is clockwise, as Android's
uint32_t waylandTransform(common::Transform t) {
    switch (static_cast<int32_t>(t)) {
        case 1: return WL_OUTPUT_TRANSFORM_FLIPPED;        // FLIP_H
        case 2: return WL_OUTPUT_TRANSFORM_FLIPPED_180;    // FLIP_V
        case 3: return WL_OUTPUT_TRANSFORM_180;            // ROT_180
        case 4: return WL_OUTPUT_TRANSFORM_90;             // ROT_90
        case 5: return WL_OUTPUT_TRANSFORM_FLIPPED_270;    // FLIP_H, then ROT_90
        case 6: return WL_OUTPUT_TRANSFORM_FLIPPED_90;     // FLIP_V, then ROT_90
        case 7: return WL_OUTPUT_TRANSFORM_270;            // ROT_270
        default: return WL_OUTPUT_TRANSFORM_NORMAL;
    }
}

// a layer's source crop (its buffer's pixels, w x h) in the transformed buffer, which wp_viewport's source names (surface
// coordinates after the buffer transform): its corners flipped, then turned a quarter clockwise, as the picture is
common::FRect transformedCrop(const common::FRect& c, common::Transform t, float w, float h) {
    const int32_t bits = static_cast<int32_t>(t);
    const auto map = [&](float x, float y) {
        if (bits & 1) x = w - x;
        if (bits & 2) y = h - y;
        if (bits & 4) {
            const float turned = h - y;
            y = x, x = turned;
        }
        return std::pair<float, float>{x, y};
    };
    const auto [x0, y0] = map(c.left, c.top);
    const auto [x1, y1] = map(c.right, c.bottom);
    return {std::min(x0, x1), std::min(y0, y1), std::max(x0, x1), std::max(y0, y1)};
}

// the signed distance of (x, y) to a rectangle with round corners (half sizes hw, hh, radius r) around (0, 0): < 0 inside
double roundedDistance(double x, double y, double hw, double hh, double r) {
    const double qx = std::fabs(x) - hw + r, qy = std::fabs(y) - hh + r;
    const double ox = std::max(qx, 0.0), oy = std::max(qy, 0.0);
    return std::sqrt(ox * ox + oy * oy) + std::min(std::max(qx, qy), 0.0) - r;
}

// the shadow's alpha at (x, y) from the window's centre (logical pixels) of a window of half sizes hw, hh: CSS box-shadows of
// its shape (a blur as a Gaussian of sigma blur / 2, as GTK and browsers draw it), outside that shape only (anti-aliased)
double shadowAlpha(double x, double y, double hw, double hh, const BoxShadow* shadows) {
    const double outside = std::clamp(roundedDistance(x, y, hw, hh, kCornerRadius) + 0.5, 0.0, 1.0);
    if (outside <= 0) return 0;
    double keep = 1;   // 1 - the alpha of the shadows over each other
    for (size_t i = 0; i < 3; i++) {
        const BoxShadow& l = shadows[i];
        if (l.alpha == 0) continue;
        const double d = roundedDistance(x, y - l.y, hw + l.spread, hh + l.spread, std::max(kCornerRadius + l.spread, 0));
        const double a = l.blur > 0 ? 0.5 * std::erfc(d / (l.blur / 2.0 * M_SQRT2)) : std::clamp(0.5 - d, 0.0, 1.0);
        keep *= 1 - a * l.alpha / 255.0;
    }
    return (1 - keep) * outside;
}

int32_t connectUnix(const std::string& path, int32_t type) {
    ::android::base::unique_fd fd(socket(AF_UNIX, type | SOCK_CLOEXEC, 0));
    sockaddr_un a{};
    a.sun_family = AF_UNIX;
    strncpy(a.sun_path, path.c_str(), sizeof(a.sun_path) - 1);
    if (!fd.ok() || connect(fd.get(), reinterpret_cast<sockaddr*>(&a), sizeof(a)) != 0) return -1;
    return fd.release();
}

}  // namespace

struct WaylandFrameComposer::State {
    // what a wl_buffer is made of: its memory (dma-bufs or a memfd, by their inodes) and how they are read. All of it comes with the app's handle: the
    // same memory described otherwise is another wl_buffer
    struct BufferKey {
        std::array<ino_t, DRV_MAX_PLANES> inodes{};
        std::array<uint32_t, DRV_MAX_PLANES> strides{}, offsets{};
        uint32_t planes = 0, width = 0, height = 0, format = 0;
        uint64_t modifier = 0;
        auto operator<=>(const BufferKey&) const = default;
    };
    struct Buffer {
        BufferKey key;
        int64_t layer = -1;              // the layer it is of; -1: a client target
        // the compositor says whether it can read the memory (zwp_linux_buffer_params_v1.create): asked while params is set, then
        // wl, or neither: refused. create_immed would let it end the connection instead, and with it every app's windows
        zwp_linux_buffer_params_v1* params = nullptr;
        wl_buffer* wl = nullptr;
        ::android::base::unique_fd fd;   // the memory: a dma-buf also gives the present fence
        // of a buffer in shared memory whose format the compositor does not take: its pixels with red and blue exchanged, as
        // the buffer was when it was given to the desktop last (exchange); this is what wl is made of then
        uint32_t* exchanged = nullptr;
        size_t exchangedSize = 0;
        ~Buffer() { if (exchanged != nullptr) munmap(exchanged, exchangedSize); }
        uint64_t used = 0;               // the last frame that had it (State::frames)
        bool busy = false;               // attached and not yet released by the compositor
        std::unique_ptr<BufferReader::Source> source;   // to read it (separate), once that was asked for
        bool unreadable = false;         // ... and could not be had
    };
    BufferReader reader;   // (before every Buffer: it ends after them)
    // A window's part of the client target without what other windows' layers left in it (wl_shm, premultiplied ARGB8888, the
    // window's pixels): as many as the compositor may hold at once and one to draw
    struct Sheets {
        static constexpr size_t kCount = 3;
        Buffer buffers[kCount];
        uint32_t* px = nullptr;   // one after the other
        size_t size = 0;          // of one, in pixels
        int32_t w = 0, h = 0;
        size_t shown = 0;         // the one drawn last
        ~Sheets() { if (px != nullptr) munmap(px, size * 4 * kCount); }
    };
    // one pixel of a colour (wl_shm, premultiplied ARGB8888), as large as its surface's viewport makes it
    struct Pixel {
        wl_buffer* wl = nullptr;
        uint32_t* at = nullptr;
    };
    // the shadow of a window that decorates itself, as CSS box-shadows of its shape (wl_shm, premultiplied ARGB8888), in
    // pieces that do not depend on the window's size: four corners and four edges (a strip one logical pixel long, which
    // its surface's viewport stretches along the edge, where the shadow is the same), cut from the shadow of a small window
    // drawn once for a scale and a focus (one wl_shm pool, a wl_buffer per piece). A resize moves and stretches the pieces:
    // no shadow of the window's size is drawn and uploaded with each size (20 ms a size at 4K, scale 1.5)
    static constexpr size_t kPieces = 8;   // corners top left, top right, bottom left, bottom right; edges top, bottom, left, right
    struct ShadowSet {
        wl_buffer* parts[kPieces] = {};
        void* at = nullptr;
        size_t size = 0;
        int32_t scale = 0;   // pixels per logical pixel
    };
    ShadowSet shadows[2];   // unfocused, focused
    const ShadowSet* shadowSet(bool focused);
    struct Shadow {   // a window's pieces (subsurfaces below its base surface)
        wl_surface* surface[kPieces] = {};
        wl_subsurface* sub[kPieces] = {};
        wp_viewport* viewport[kPieces] = {};
        bool on[kPieces] = {};            // a piece attached (an edge has none while the window is smaller than two corners)
        const ShadowSet* set = nullptr;   // the pieces attached
        int32_t w = 0, h = 0, scale = 0;   // the window's logical size they are placed for, the pieces' scale
        bool focused = false;
    };
    // a layer of a task that the desktop composes (Composition DEVICE or SOLID_COLOR, validateDisplay): a wl_subsurface of
    // its task's toplevel, below the toplevel's own surface, showing the layer's buffer (the app's dma-buf, no copy) or its
    // colour. What SurfaceFlinger gave last is kept here, so a window configured after its app's only frame shows it
    struct Plane {
        int32_t task = 0;
        wl_surface* surface = nullptr;   // made when its task's window is committed (commit)
        wl_subsurface* sub = nullptr;
        wp_viewport* viewport = nullptr;
        std::map<BufferKey, std::unique_ptr<Buffer>> buffers;   // one wl_buffer per buffer of the layer's queue
        Buffer* current = nullptr;    // the buffer SurfaceFlinger gave last
        Buffer* attached = nullptr;   // the one its surface shows
        bool colour = false, opaque = false;   // a colour instead of a buffer; a buffer without alpha (BlendMode NONE)
        uint32_t argb = 0;
        // its buffer's transform (wl_surface.set_buffer_transform) and plane alpha (wp_alpha_modifier_v1, a factor on its
        // surface; a colour has its alpha in its pixel), and its buffer's size (the crop's transform)
        common::Transform transform = common::Transform::NONE;
        float alpha = 1.0f;
        uint32_t bufferWidth = 0, bufferHeight = 0;
        wp_alpha_modifier_surface_v1* alphaSurface = nullptr;
        // a YCbCr buffer's matrix coefficients and range (color-representation-v1, from its dataspace), 0: an RGB buffer
        uint32_t coefficients = 0, range = 0;
        wp_color_representation_surface_v1* colorSurface = nullptr;
        Pixel pixel;
        common::Rect frame{0, 0, 0, 0};       // on the display
        common::FRect crop{0, 0, 0, 0};       // of its buffer
        int32_t z = 0;
        bool dirty = true;    // something of it is not committed yet
        uint64_t seen = 0;    // the last frame that had it
    };
    // a window of the desktop: a task's (id > 0), or a window of no task (id < 0, windowOf): a system dialog's, which the
    // broker knows only for its caption ("dialog", "decoration", "gone"; its "move"), or an app's (uid; as a toplevel of its
    // own the same caption, its app's name); the size of a window of no task is Android's (the desktop's sizes are not asked for)
    struct Task {
        State* st = nullptr;
        int32_t id = 0, x = 0, y = 0, w = 0, h = 0;
        bool system() const { return id < 0; }
        wl_surface* surface = nullptr;
        xdg_surface* xsurface = nullptr;
        xdg_toplevel* toplevel = nullptr;
        // an app's window of no task: its app's uid (0: a system dialog's). An overlay (overlayType) is part of the active
        // window of a task (parent), cut to it, and shown nowhere while no such window is active (placeOverlays); any other
        // is a toplevel of its own named as its app, the child of a window of its app where there is one
        int32_t uid = 0, parent = 0;
        bool overlay = false;
        wl_subsurface* sub = nullptr;   // an overlay's, of its parent's surface
        int32_t overX = 0, overY = 0;   // its place on the parent's window (logical)
        int32_t cutX = 0, cutY = 0, cutW = 0, cutH = 0;   // what of it lies within that (logical, of its own window; w 0: nothing)
        std::vector<int32_t> over;      // a task's: the overlays on its window, bottom to top
        // an app's window of no task: its input flags (kNotTouchable, kNotFocusable). Not touchable: no decoration, an empty
        // input region (clicks go to what is below it, also another program's window); not focusable: never activated
        // by the bridge
        uint32_t input = 0;
        // a layer of the desktop instead of a toplevel, where the compositor has zwlr_layer_shell_v1 (KWin): a task in
        // picture-in-picture (above the windows); at Android's place on the display (its margins), Android's size
        zwlr_layer_surface_v1* layer = nullptr;
        int32_t layerX = INT32_MIN, layerY = 0, layerW = 0, layerH = 0;   // its margins and size as committed last (logical)
        uint32_t layerSerial = 0;   // its configure not yet acknowledged
        xdg_toplevel_session_v1* session = nullptr;   // its place in its app's session of the desktop (xdg-session-management)
        std::string sessionName;   // its name there; empty: it is in none
        std::string sessionApp;    // the app id it joined with (appSessions)
        // away: the user sent the window away (minimized), a covered one is not (updateAway)
        bool away = false, suspended = false, entered = false;
        bool leaving = false;      // the desktop was asked to minimize it and has not told yet that it did (KWin: 0.3 s later)
        bool attention = false;    // the desktop's attention is wanted once it is away (attention)
        int32_t onOutputs = 0;     // the outputs it is on (wl_surface.enter, leave)
        zxdg_exported_v2* exported = nullptr;   // the parent of the desktop's own dialogs for it (a portal's parent_window), from the first of them
        std::string exportHandle;
        bool window() const { return toplevel != nullptr || layer != nullptr; }
        std::set<int32_t> uids;   // a task's: the app uids of its layers (in its last frame with layers)
        wp_viewport* viewport = nullptr;
        zxdg_toplevel_decoration_v1* decoration = nullptr;
        bool configured = false, activated = false, shown = false;
        // a system dialog's place and size on the display at its window's last commit
        int32_t placedX = 0, placedY = 0, committedW = 0, committedH = 0;
        int32_t z = 0;           // the highest z of its layers in the last frame
        int64_t missingSince = 0;   // the first frame without layers of it, 0 while it has some
        // Android hides the task while it lives (no layers for kGoneAfterNs): its window stays with its last frame (its
        // planes keep their buffers), in the desktop's task bar and window switcher, as AOSP's desktop mode keeps a hidden
        // task in its task bar; the desktop's activation of it brings the task to the front
        // ("focus": setFocusedTask). Its layers again show it again
        bool hidden = false;
        bool covered() const { return missingSince != 0; }   // no layers now: what the window shows is not on the display
        int64_t seenAt = 0;         // its first frame with layers; it has no toplevel until the broker told its app
        bool overdue = false;       // not told within kToldWithinNs (logged once)
        std::string appId;          // its xdg_toplevel's
        // the desktop's last configure that asks for another size (xdg_surface serial, 0: none open): acknowledged with the
        // commit that shows the task at a new size (the size asked for, or the one Android gave it), or when the broker kept
        // the task's size ("kept"), so the compositor places the window by the size it shows (xdg-shell: ack, then commit)
        uint32_t configureSerial = 0;
        int32_t askedW = 0, askedH = 0;   // the size it asked for (logical)
        int32_t boxW = 0, boxH = 0;   // ... before keepAspect, floating (logical): new bars fit the window into it anew
        int32_t sinceW = 0, sinceH = 0;   // the task's size (pixels) when it came
        // a size told to the broker ("resize") and not yet answered: the window has not shown another size since (fromW,
        // fromH, pixels) and the broker did not keep the size ("kept"). The desktop's sizes meanwhile wait: the latest
        // of them is told with the answer (resize), so the task follows a drag with the size of its end, not every step
        bool resizing = false;
        bool waits = false;   // a buffer of its next frame is not taken yet: the event thread commits it then (commitWaiting)
        bool stale = false;   // the display turned, its bounds are not yet within it: its window keeps its last frame
        int32_t fromW = 0, fromH = 0;
        // the size told last (pixels): not told again. Android has it (applied, or "kept": the task had it already) even
        // while the window does not show it yet (an app's frame at the old size in the new bounds answers the resize):
        // told again, the broker kept it at once, again and again until the app's frame at that size came
        long toldW = 0, toldH = 0;
        uint32_t inputSerial = 0;   // the serial of the desktop's last button or key release on its window (0: none yet)
        int64_t inputAt = 0;        // ... and when it came
        uint32_t pressSerial = 0;   // the serial of the last button press on its window: what move and resize start from
        // the broker's "frames ID on" (AHL Settings' page Performance): each frame of the window is told with the time the
        // desktop showed it, in batches ("frames ID DISCARDED TIME... [| LATENCY...]", microseconds of CLOCK_MONOTONIC)
        bool framesWatched = false;
        int64_t inputWaiting = 0;   // the first key or button press since its last frame: input to presentation
        std::string framesShown, framesLatency;
        uint32_t framesCount = 0, framesDiscarded = 0;
        int64_t framesToldAt = 0;
        bool client = false;        // layers of it are in the client target (validateDisplay): its target surface shows its part of it
        bool dirty = true;          // its window has something to commit (commit)
        std::vector<int64_t> order;   // its planes as they are stacked, bottom to top
        size_t subsurfaces = 0;       // of its planes, as last logged
        // the client target's part of the window: a subsurface over its planes (the toplevel's own surface is the window's
        // base: a transparent pixel, or the shadow and resize band of a window that decorates itself)
        wl_surface* target = nullptr;
        wl_subsurface* targetSub = nullptr;
        wp_viewport* targetViewport = nullptr;
        // while another window's layers lie in its part of the client target: the part without them (separate)
        std::unique_ptr<Sheets> sheets;
        bool separated = false;
        int32_t targetX = 0, targetY = 0, targetW = 0, targetH = 0;   // its place in the client target it shows directly
        // the decoration (xdg-decoration): the broker's wish ("decoration ID server|client", the user's window bar) and what
        // the compositor does; a window it leaves to the client (or a compositor without the protocol) decorates itself:
        // the bridge draws its shadow and the band to resize it from, the broker's side its bar
        bool wantClient = false, framed = false;
        bool maximized = false, fullscreen = false, tiled = false;   // the desktop's states of the window (xdg_toplevel)
        std::string toldState;   // the states told to the broker last
        bool wantsFullscreen = false, awaitsFullscreen = false;   // once the desktop said whether it maximizes; asked, not yet answered
        bool restored = false, child = false;   // the desktop restores it from its session; it has a parent window
        int64_t awaitsSize = 0;   // since when its first configure waits for the task at the size the desktop restores (0: not)
        bool unmaximized = false;   // asked to open floating, for the size chosen in AHL Settings
        int32_t keptW = 0, keptH = 0;   // the floating size told to the broker last ("size", pixels)
        Shadow shadow;
        int32_t margin = 0;      // the window's place in its surface as committed last (logical): the shadow's margin, or 0
        int32_t inset() const;   // the window's place in its surface (logical): the shadow's margin while it has one
    };
    // how a task's window may be activated (xdg-activation-v1), as the broker told it: a token of the desktop's launcher
    // (ahl's XDG_ACTIVATION_TOKEN, a notification's), or one for the user's input in the window of the app that started it
    // (askToken; empty until the compositor gave it); used when its window is configured
    struct Asked {
        std::string token;
    };

    wl_display* dpy = nullptr;
    wl_compositor* compositor = nullptr;
    wl_subcompositor* subcompositor = nullptr;
    wl_shm* shm = nullptr;
    xdg_wm_base* wm = nullptr;
    wp_viewporter* viewporter = nullptr;
    zwp_linux_dmabuf_v1* dmabuf = nullptr;
    zxdg_decoration_manager_v1* decorations = nullptr;
    xdg_activation_v1* activation = nullptr;
    xdg_toplevel_icon_manager_v1* icons = nullptr;
    zxdg_exporter_v2* exporter = nullptr;
    zwlr_layer_shell_v1* layerShell = nullptr;      // layers of the desktop (KWin; Mutter has none)
    xdg_session_manager_v1* sessionManager = nullptr;   // the desktop keeps a window's place per app (KWin, Mutter)
    wp_alpha_modifier_v1* alphaModifier = nullptr;   // a layer's plane alpha (a compositor without it: the client target)
    // a YCbCr layer's matrix and range (color-representation-v1) and the combinations the compositor takes (told at the bind);
    // a compositor without it, or another combination: the client target
    wp_color_representation_manager_v1* colorReps = nullptr;
    std::set<std::pair<uint32_t, uint32_t>> ycbcrTaken;
    wl_seat* seat = nullptr;
    wl_pointer* pointer = nullptr;
    wp_cursor_shape_manager_v1* cursorShapes = nullptr;
    wl_keyboard* keyboard = nullptr;
    wp_presentation* presentation = nullptr;
    zxdg_output_manager_v1* xdgOutputs = nullptr;
    struct Output {
        State* st = nullptr;
        wl_output* wl = nullptr;
        zxdg_output_v1* xdg = nullptr;
        uint32_t global = 0;   // its name in the registry
        std::string name;      // the desktop's (xdg-output)
        int32_t width = 0, height = 0, scale = 1, mhz = 0;   // its current mode (refresh in mHz, 0: unknown) and scale
        int32_t logicalWidth = 0, logicalHeight = 0;         // its size in the desktop's logical pixels (xdg-output)
        // the longer sides: an upright monitor has its mode's sides swapped in the logical size
        double desktopScale() const {
            return logicalWidth > 0 ? static_cast<double>(std::max(width, height)) / std::max(logicalWidth, logicalHeight) : scale;
        }
        // its pixels as it stands: a turned one has its mode's sides swapped
        std::pair<int32_t, int32_t> pixels() const {
            const bool turned = logicalWidth > 0 && logicalWidth != logicalHeight && (logicalWidth > logicalHeight) != (width > height);
            return turned ? std::pair(height, width) : std::pair(width, height);
        }
    };
    std::vector<std::unique_ptr<Output>> outputs;   // as the compositor announced them; the first gives the display's size
    std::string firstOutput;   // the name of the one that did: first again when it is plugged in again
    int32_t displayWidth = kNoOpWidth, displayHeight = kNoOpHeight;   // the display's active config (findWaylandDisplays)
    int64_t turnedAt = 0;   // when it changed
    std::pair<int32_t, int32_t> outputPixels;   // the first output's, as told to the broker ("display"); 0: no output
    int32_t touchWidth = kNoOpWidth, touchHeight = kNoOpHeight;   // the touch screen's axes (EventHubSource)
    // the desktop's scale of the first output: its mode's pixels per logical pixel (xdg-output, so also a fractional one;
    // without xdg-output wl_output's integer scale). The display has the mode's pixels; a window shows its part of the
    // client target at its logical size (wp_viewport), so the compositor shows the buffer's pixels one to one
    double scale = 1.0;
    // the first output's scale as it changes while the world runs (the desktop's display settings): the density follows
    // ("scale", ahl.DesktopTasks), the windows keep their logical size (their tasks get the pixels of it at the new scale),
    // as a Wayland client keeps its window's size at another buffer scale; from the end of init (the scale it found)
    bool outputsKnown = false;
    void outputDone(Output* o);
    void outputNamed(Output* o, const char* name);
    void outputGone(uint32_t global);

    std::mutex mu;   // buffers, tasks, last; the event thread dispatches without it
    std::condition_variable released;
    std::map<BufferKey, std::unique_ptr<Buffer>> buffers;
    // the Buffers by wl_buffer: a release dispatched while its Buffer was dropped finds none
    std::map<wl_buffer*, Buffer*> byWl;
    // the Buffers the compositor is asked for; null: dropped meanwhile. The params stay until the answer: libwayland cannot skip
    // the new object it names
    std::map<zwp_linux_buffer_params_v1*, Buffer*> asking;
    std::map<int64_t, std::set<BufferKey>> refused;   // by layer: the buffers the compositor refused (the client target shows them)
    void commitWaiting();
    // the compositor does not read (it hangs): nothing more is committed until it does, then the last frame. libwayland ends a
    // connection it cannot write to
    bool hangs = false;
    int32_t unreadMost = 0;   // bytes of the socket's buffer the compositor may leave unread: the rest holds what a frame adds
    bool unread() const;
    Buffer* last = nullptr;   // the client target of the last frame; none if that frame had no layer in it
    std::map<int32_t, std::unique_ptr<Task>> tasks;
    std::map<int64_t, std::unique_ptr<Plane>> planes;   // by layer
    Pixel clear;   // a transparent pixel: a window's own surface while none of its layers is in the client target
    std::set<std::pair<uint32_t, uint64_t>> formats;   // the dma-buf formats and modifiers the compositor takes
    std::set<uint32_t> shmFormats;                     // the formats it takes of buffers in shared memory (DRM's codes)
    // the last validateDisplay's result: the layers the desktop composes, the tasks with layers in the client target, and
    // why a layer of a task is in the client target (logged when it changes)
    std::set<int64_t> deviceLayers;
    std::set<int32_t> clientTasks;
    struct ClientLayer {
        int32_t window;   // 0: of the display
        common::Rect frame;
        bool opaque;
    };
    std::vector<ClientLayer> clientLayers;   // what the client target is composed of, bottom to top
    std::map<int64_t, const char*> why;
    std::set<int32_t> removed;   // tasks the broker removed or named home: their layers make no (new) window
    // app id and title of the tasks the broker told as apps, until it removes them or names them home: a task whose layers
    // come again after its window went (Android hid it: an opaque task above it fills the display, TaskFragment.getVisibility)
    // gets a window again, without a new word from the broker (it tells "app" once, and again only on a new title)
    std::map<int32_t, std::pair<std::string, std::string>> told;
    std::map<int32_t, Asked> asked;   // activations of windows not yet configured
    std::string systemAppId, systemTitle;   // the system dialogs' windows' (the broker's "system APPID TITLE")
    // the tasks' minimal sizes (the broker's "minsize ID W H DPI", display pixels): their windows' (xdg_toplevel.set_min_size)
    std::map<int32_t, std::pair<int32_t, int32_t>> minSizes;
    void setMinSize(Task* t);
    std::map<int32_t, int32_t> densities;   // ... and their densities (DPI): a dp is no logical pixel of the desktop
    double pixelsPerDp(int32_t id) const;
    // picture-in-picture: the broker's "pip ID on|off" (a task in Android's pinned mode): a layer above the windows where the
    // compositor has layers, else its toplevel as it is (the user's "Always on Top" of the desktop's window menu)
    std::set<int32_t> pips;
    std::set<int32_t> minimized;   // the broker's "minimize ID" before the window: it is made minimized, until a new start wants it
    std::set<int32_t> fullscreens;   // the broker's "fullscreen ID": its window asks for fullscreen from the start
    // the broker's "aspect ID RATIO BARS": a non-resizable app's aspect ratio, the world's bars above and below it (pixels), and
    // "ratio ID LO HI ORIENT BARS": limits of the window's ratio between the bars (width / height, 0: none; ORIENT 1 stays
    // upright, 2 across), for keepAspect
    struct Aspect { double ratio = 0, lo = 0, hi = 0; int32_t bars = 0, orient = 0; };
    std::map<int32_t, Aspect> aspects;
    void keepAspect(Task* t);
    // the windows' sessions of the desktop (xdg-session-management-v1), one per app (its app id): the desktop puts a window of
    // it where the app's window was (its place, its size), where it keeps them. The broker's "session ID SESSION|- [own]" before
    // "app": the session the app had ("-": a new one; none told: the app's windows are not remembered); "session APPID ID" to
    // the broker when the desktop made a new one
    struct AppSession {
        xdg_session_v1* session = nullptr;
        std::string appId;
        int32_t windows = 0;
        std::set<std::string> names;   // of its toplevels there are
        State* st = nullptr;
    };
    std::map<std::string, std::unique_ptr<AppSession>> appSessions;
    std::map<int32_t, std::string> sessionOf;   // the broker's word per task
    std::set<int32_t> ownSizes;   // ... with "own": the window opens at the task's size, not at the session's
    void configureFirst(Task* t, uint32_t serial);
    void commitFirst(Task* t);
    void keepSize(Task* t);
    void joinSession(Task* t);
    void leaveSession(Task* t);
    void keepPlace(Task* t);
    void updateAway(Task* t);
    void attention(int32_t id);
    bool kwin = false;   // the compositor has protocols of KDE's
    // what the desktop does with windows (tellDesktop): it maximized the last new window unasked, the area it leaves a window
    // (xdg_toplevel.configure_bounds, logical, 0: not told)
    bool maximizes = false, maximizesKnown = false;
    int32_t boundsW = 0, boundsH = 0;
    std::string toldDesktop;   // the "desktop" line told to the broker last
    void tellDesktop();
    void createLayer(Task* t, const char* ns);
    void makeWindow(Task* t, const std::string& title, const std::string& appId);
    std::set<int32_t> exportAsked;   // the broker's "export ID" not yet answered
    void exportWindow(Task* t);
    std::map<int32_t, bool> wishes;   // the broker's decoration of a task's window ("decoration ID client|server"): client side
    // the tasks' icons (the broker's "icon ID SIZE" with a memfd of SIZE x SIZE premultiplied ARGB8888 pixels, the icon of the
    // task's app as its window bar shows it), until the broker removes the task or names it home: the icon of each toplevel
    // of the task (xdg-toplevel-icon-v1), so the desktop's task bar and window switcher show the app's icon also where no
    // desktop entry names the window's app id (the user declined one); a compositor without the protocol (Mutter) shows its own
    struct Icon {
        ::android::base::unique_fd fd;
        int32_t size = 0;
    };
    std::map<int32_t, Icon> taskIcons;
    void setIcon(Task* t);
    std::deque<::android::base::unique_fd> received;   // descriptors that came with the broker's lines, in order (loop's thread)

    std::string tasksPath, inputPath, lines;
    int32_t tasksFd = -1, inputFd = -1;
    std::mutex untoldMu;   // tasksFd's change and untold; after mu
    std::string untold;    // lines the broker has not read yet
    int32_t wake[2] = {-1, -1};
    std::atomic<bool> running{true};
    std::atomic<bool> connected{false};   // from connect to lost: SurfaceFlinger's frames are shown
    bool validated = false;               // a frame was validated on this connection
    std::vector<WireEvent> pending;
    std::map<int32_t, int32_t> windowTold;   // on(): per device

    // the pointer: a mouse tool on the touch screen (EventHubSource): it hovers over the task under it, its buttons press
    Task* pointerTask = nullptr;
    double px = 0, py = 0;
    uint32_t buttons = 0;           // bits of the buttons held (index: code - BTN_MOUSE)
    int32_t pressWindow = 0;        // Android's window they were pressed on (windowAt): the pointer's until they are let go
    int32_t overlayFocus = 0;       // the overlay the broker was told to give Android's focus, 0: none
    int32_t wheel120[2] = {0, 0};   // the wheel's motion of the pointer frame being read, in 1/120 detents (vertical, horizontal)
    bool wheelValue120 = false;     // the frame had axis_value120 events (wl_seat 8): its axis events are not counted again
    // tasks whose app takes the left button as a finger (the app's setting "mouse as touch", DesktopTasks "pointer ID touch"):
    // a touch of the gesture touch screen, as on a device with a mouse and a touch screen. Hover, the other buttons and the
    // wheel stay the mouse's. The mouse tool leaves before the touch and comes back after it, since a hover of another device
    // ends a touch (InputState::shouldCancelPreviousStream). Without its tool the reader has no wheel and no Back or Forward
    // button of the mouse (TouchInputMapper::cookPointerData): neither reaches Android while the finger is down. Of a finger and a
    // pressing button together the later one goes on: the dispatcher cancels the earlier one at its DOWN, which then lets go
    // (the loop's thread, as the pointer's events)
    std::set<int32_t> fingers;
    bool finger() const { return pointerTask != nullptr && fingers.count(pointerTask->id) != 0; }
    bool fingerOn = false;   // the left button (kLeft of buttons) is down as that finger
    void contactPut(int32_t device, int64_t when, int32_t major, int32_t minor) {
        inputAt(when, device, EV_ABS, ABS_MT_TOUCH_MAJOR, major);
        inputAt(when, device, EV_ABS, ABS_MT_TOUCH_MINOR, minor);
    }
    void fingerPut();
    void fingerUp();
    void fingerCancel();
    void mouseOut();
    uint32_t band = 0;   // the pointer is on the resize band of pointerTask's window: its edges (xdg_toplevel resize_edge), 0: not
    // the pointer hovers over Android's window of pointerTask (BTN_TOOL_MOUSE told): not on the band, not over a window of a
    // task without layers (its last frame: the display has another task's there, which must not get the pointer)
    bool hovering = false;
    // the pointer's look over a window: the desktop draws it. A window sets it when the pointer enters (the default, the
    // resize band's arrows), Android's window under it then its icon (EventHubSource's WirePointer): a shape of the desktop's
    // theme (cursor-shape-v1), or an app's own bitmap on a surface of the pointer (wl_pointer.set_cursor)
    uint32_t enterSerial = 0;
    wp_cursor_shape_device_v1* cursorShape = nullptr;
    wl_surface* cursorSurface = nullptr;
    wp_viewport* cursorViewport = nullptr;
    wl_buffer* cursorBuffer = nullptr;
    // Touch gestures: two fingers of the EventHub source's gesture touch screen (kGestures,
    // AOSP's MultiTouchInputMapper) around the pointer, as an app sees two fingers on a touch screen: a touchpad's pinch
    // (zwp_pointer_gestures_v1: scale and rotation, the centre moved by its dx, dy) and the mouse's shortcuts, Ctrl + wheel
    // a pinch (a detent kZoomDetent, smoothly over kWheelTicks events; a high-resolution wheel's part in proportion) and
    // Ctrl + Shift + wheel a turn of two fingers (kTurnDetent a detent), unless the app's setting is off ("gestures ID off",
    // the broker's AppConfig "gestures": then the wheel stays the wheel, with Android's meta state). Shift + wheel stays the
    // wheel: AOSP's own scroll views take a vertical wheel with Shift as horizontal (HorizontalScrollView), the bridge does
    // not change it. A touchpad's swipe and hold are bound and told in the log only: AOSP gives a touchpad's multi-finger
    // swipe to no app (InputDispatcher: trusted targets, the system's navigation), and its hold stops only a fling of a
    // touchpad's two-finger scroll, which comes here as the wheel and does not fling
    zwp_pointer_gestures_v1* pointerGestures = nullptr;
    zwp_pointer_gesture_pinch_v1* pinchGesture = nullptr;
    zwp_pointer_gesture_swipe_v1* swipeGesture = nullptr;
    zwp_pointer_gesture_hold_v1* holdGesture = nullptr;
    void takeGestures();
    uint32_t modifiers = 0;          // the seat keyboard's modifiers held (wl_keyboard.modifiers' depressed, xkb's real ones)
    std::set<int32_t> noShortcuts;   // tasks whose app's setting "mouse shortcuts as touch gestures" is off
    // the two fingers on task's window. A gesture says where they shall be (to); one stroke shows of it what the window has
    // room for, then they lift and go on from there. A stroke that zooms (way 1: apart, -1: closer) goes down a slop before
    // its start, so that AOSP's detector scales from the start on. A radius is zoom * scaleOf (display pixels)
    struct Fingers {
        bool on = false, down = false, started = false;   // started: past the slop
        int32_t task = 0, way = 0;
        struct Place { double cx = 0, cy = 0, zoom = 1, a = 0; } at, to;   // a: radians from the x axis, clockwise
        double slant = 0, start = 0, scaleOf = 1, r = 0;   // r: the radius now; slant: the angle at the gesture's begin; start: the stroke's radius there
        bool pending = false;      // to is not shown yet
        int64_t next = 0;          // no step before this
        int64_t settle = 0;        // the last place again then (0: done): the app's resampling ran ahead of it
        const char* ending = nullptr;   // the gesture ended; the fingers lift once they are there
        int32_t trackingId = 0;
    } two;
    void fingersStart(double cx, double cy, int32_t way);
    void fingersTo(double cx, double cy, double zoom, double turn);
    void fingersStep(int64_t now);
    void fingersTick(int64_t now);
    bool fingersBusy(int64_t now) const { return two.on && (!two.started || two.pending || now < two.next); }
    void fingersEnd(const char* why);
    void fingersPut(double r, int32_t aside = 0);
    void fingersLift();
    double fingersRoom(double cx, double cy, double a);
    double fingersLow();
    // the wheel's gesture: the zoom's logarithm and the angle wanted (the wheel's sum) and where the fingers are; each tick
    // (kTickNs) moves them by the rest over the ticks left
    struct WheelGesture {
        bool on = false, turn = false;
        double logWanted = 0, logAt = 0, angleWanted = 0, angleAt = 0;
        int32_t ticksLeft = 0;
        int64_t nextTick = 0, last = 0;
    } wheelGesture;
    bool wheelShortcut(int32_t v120);
    void wheelTick(int64_t now);
    int64_t wheelTimeout(int64_t now) const;
    // a touchpad's pinch: its task, where it began (display pixels), its centre's motion (logical) and its turn (radians). The
    // fingers go down once it says which way it goes
    bool padPinch = false;
    int32_t padTask = 0;
    double padX = 0, padY = 0, padDx = 0, padDy = 0, padTurn = 0;
    // The desktop's touch screen (wl_touch; Waydroid's hwcomposer was the idea): while the seat has touch the source has
    // a touch screen of kTouchSlots slots (kTouchScreen), and each point of the desktop on a window of Android's is a slot of it
    // at its place on the display, stamped with the compositor's time (eventNs), each wl_touch.frame one report. A point stays
    // with the window it went down on (wl_touch.motion is relative to that surface); a point down off a window of Android's
    // (its shadow, a task Android hides) is not Android's. wl_touch.cancel (the compositor took the sequence: a gesture of its
    // own) makes the points palms (MT_TOOL_PALM): the reader cancels them (ACTION_CANCEL, FLAG_CANCELED), as AOSP's
    // MultiTouchInputMapper does for a palm. The pointer's devices (the mouse tool, a finger of "mouse as touch" and the gestures on the gesture
    // touch screen) are others of the reader's: they and this one go on side by side, as a mouse and a touch screen do
    wl_touch* touch = nullptr;
    struct TouchPoint {
        int32_t slot = 0, task = 0, window = 0;   // window: windowAt where it went down
    };
    std::map<int32_t, TouchPoint> touches;   // the points down on Android's windows, by wl_touch id
    int32_t touchTrackingId = 0;
    bool touchReport = false;     // the frame has events for the reader
    int64_t touchWhen = 0;        // ... the time of its last one
    void takeTouch();
    void seatTouch();
    void touchPut(const Task* t, double lx, double ly, int64_t when, int32_t window);
    // Pointer Capture (View.requestPointerCapture; Waydroid's idea): the reader's capture (the source tells it, kPointerCapture)
    // locks the desktop's pointer on the window that has the keyboard (zwp_pointer_constraints_v1, the window's area, oneshot:
    // whatever ends it ends the capture), and while it is locked the pointer's relative motion (zwp_relative_pointer_v1,
    // unaccelerated, as AOSP's captured mouse gets it), buttons and wheel go to the source's relative mouse (kRelative,
    // SOURCE_MOUSE_RELATIVE); the mouse tool stays where the pointer is held, without events (the source keeps the desktop's
    // pointer hidden meanwhile). The subsurfaces of a window take no input (their input
    // regions are empty): the pointer is always on its toplevel's surface, the one locked. The lock ends with Android's end
    // of the capture (the app's release, Android's focus elsewhere: the desktop's focus left the window), with the user's
    // Escape while it holds the pointer (as a browser ends its pointer lock; the key is not the app's) and with the
    // compositor's end of it (another window active, a move or resize, its own shortcut): then the source ends the capture
    zwp_pointer_constraints_v1* pointerConstraints = nullptr;
    zwp_relative_pointer_manager_v1* relativePointers = nullptr;
    zwp_locked_pointer_v1* lockedPointer = nullptr;
    zwp_relative_pointer_v1* relativePointer = nullptr;
    int32_t captureTask = 0;      // the window locked on
    bool captureLocked = false;   // the compositor holds the pointer (locked)
    double relX = 0, relY = 0;    // the motion not yet sent (the relative mouse moves in whole units)
    uint32_t relButtons = 0;      // the relative mouse's buttons held (index: code - BTN_MOUSE)
    bool escapeTaken = false;     // the Escape key that ended a capture is down: its release is not Android's either
    bool f11Taken = false;   // F11 went to the desktop (its window fullscreen or not): its release too
    void capture(bool on);
    void captureEnd(const char* why, bool desktops);
    int32_t keyboardTask = 0;   // the task whose window has the keyboard (wl_keyboard.enter)
    bool keyboardFocus = false;   // a surface of Android's has it (a task's window or a system dialog's)
    uint32_t seatSerial = 0;      // the serial of the seat's last event to a window of Android's: keyboard focus, key, button

    // The desktop's clipboard (wl_data_device): ClipboardService's clip is the world's only
    // one, the desktop's selection one more participant in it, through the broker's ahl.DesktopClipboard. The bridge gets the
    // desktop's selection while a window of Android's has the keyboard (as AOSP lets only the focused app read the clip) and
    // tells the broker its types ("clip offer N TYPES"); the broker reads what it takes through a pipe it gives with "clip
    // receive N TYPE" (wl_data_offer.receive): text, HTML, links and files (text/uri-list, the document portal's FileTransfer)
    // and images. An app's clip comes from the broker as "clip set T H U K I S TYPE" with a memfd of its text (T bytes, UTF-8),
    // its HTML (H bytes after it), its links (U bytes of text/uri-list), its files' FileTransfer key (K bytes) and an image
    // (I bytes of TYPE), S 1 for one the app marked as sensitive: a selection of the bridge's (wl_data_source) with the serial of the
    // last input on a window of Android's; without the keyboard on one the compositor takes none (Wayland's rule), the clip
    // stays in the world. "clip clear" takes the bridge's selection back. When a program of the desktop replaces the bridge's selection, the broker hears "clip lost".
    // Drag and drop (the same protocol's enter, motion and drop) through the broker's
    // ahl.DesktopDrag: a drag of the desktop over a window of Android's is told as "drag enter N X Y TYPES", "drag move N X
    // Y" (display pixels), "drag leave N", "drag drop N X Y"; TYPES is "own" for an app's drag that comes back; the broker answers "drag accept N 1|0" (a window there takes
    // drags: wl_data_offer.accept), reads with "drag receive N TYPE" and a pipe, ends it with "drag done N 1|0" (consumed:
    // wl_data_offer.finish). An app's drag that may leave its window comes as "drag start T U K" with a memfd of its text (T
    // bytes), text/uri-list (U bytes after it) and its files' FileTransfer key (K bytes after those): when the pointer leaves
    // the app's window with the button held, or the finger, the bridge carries it on as the desktop's drag
    // (wl_data_device.start_drag with the press's serial, copy; its icon a surface for the app's drag shadow) and says "drag out"; the broker answers with
    // the shadow as Android shows it then ("drag icon W H X Y" with a memfd of W x H premultiplied ARGB8888 pixels touched at
    // X Y); the pointer's button stays held for Android until the broker ended Android's drag ("drag released"); "drag gone"
    // when the desktop's drag made of it ended
    wl_data_device_manager* dataDevices = nullptr;
    wl_data_device* dataDevice = nullptr;
    std::map<wl_data_offer*, std::vector<std::string>> offers;   // the desktop's offers as announced (data_offer), their types
    wl_data_offer* selectionOffer = nullptr;   // the desktop's selection (wl_data_device.selection), as told
    wl_data_offer* dragOffer = nullptr;        // a drag of the desktop over a window of Android's
    uint32_t dragNo = 0;                       // ... its number, told with "drag enter" (0: none told)
    uint32_t dragSerial = 0;                   // ... its enter's serial (accept)
    std::string dragType;                      // ... the type accepted for it (the first one told)
    int32_t dragTask = 0;                      // ... the window it is over
    double dragX = 0, dragY = 0;               // ... where on it (logical)
    std::map<uint32_t, wl_data_offer*> dropped;   // drags dropped on a window of Android's, until the broker's "drag done"
    struct DragIcon {   // an app's drag shadow: W x H premultiplied ARGB8888 pixels in a memfd, the touch point at X Y
        std::shared_ptr<::android::base::unique_fd> fd;
        int32_t w = 0, h = 0, x = 0, y = 0;
    };
    struct DragOut {   // an app's drag that may leave its window: its text, links and files' transfer key in a memfd
        std::shared_ptr<::android::base::unique_fd> fd;
        size_t text = 0, uris = 0, key = 0;
        int32_t task = 0;   // the window the press is on
        int32_t touch = -1;   // the touch point it began with (wl_touch id; -1: the pointer)
        std::string mark{};   // offered with it as a type: the drag is this app's when it comes back (dataEnter)
    };
    wl_surface* dragIcon = nullptr;            // the drag icon of the app's drag that went to the desktop: its shadow
    wp_viewport* dragIconViewport = nullptr;
    wl_buffer* dragIconBuffer = nullptr;
    void dragIconGone();
    void showDragIcon(const DragIcon& i);
    std::optional<DragOut> dragOut;            // armed while the press lasts ("drag start")
    std::map<wl_data_source*, DragOut> dragSources;   // the desktop's drags made of apps' drags, until they end
    bool dragHeld = false;                     // the pointer's buttons stay held for Android until "drag released"
    bool heldTouch = false;                    // ... or the touch screen's point, until "drag released"
    void dragLine(const std::string& line);
    void dragOutOf(Task* t);
    bool outside(const Task* t, double x, double y) const {   // a point of its surface (logical) off Android's window
        const double m = t->margin;
        return x < m || y < m || x >= m + t->w / scale || y >= m + t->h / scale;
    }
    void releaseHeld();
    uint32_t selectionNo = 0;                  // the number of the selection told last ("clip offer N")
    struct ClipOut {   // the world's clip as the bridge's selection: its text, HTML, links, files' key and image in a memfd
        std::shared_ptr<::android::base::unique_fd> fd;
        size_t text = 0, html = 0, uris = 0, key = 0, image = 0;
        std::string imageType;
        bool secret = false;
        bool sameTypes(const ClipOut& o) const {
            return (text > 0) == (o.text > 0) && (html > 0) == (o.html > 0) && (uris > 0) == (o.uris > 0) &&
                   (key > 0) == (o.key > 0) && secret == o.secret && (image > 0 ? imageType : "") == (o.image > 0 ? o.imageType : "");
        }
    };
    std::map<wl_data_source*, ClipOut> clipSources;   // made by "clip set", until cancelled
    wl_data_source* clipSource = nullptr;              // the one set last, while the desktop's selection is it
    uint32_t clipSerial = 0;                           // ... with this serial
    void clipLine(const std::string& line);
    // The desktop's text input (text-input-v3): the world's only input
    // method (AhlInputMethod, no window of its own) has the focused editor, the broker's ahl.DesktopInput tells its state:
    // "ime on HINT PURPOSE" (text-input-v3's content type), "ime off", "ime text HEX CURSOR ANCHOR" (the text around the
    // cursor, UTF-8 in hex, byte offsets), "ime cursor X Y W H" (the insertion marker, display pixels). While an editor is on
    // and the seat's text input focus is on a window of Android's (enter: it follows the keyboard focus), the bridge has
    // zwp_text_input_v3 enabled with that state (surface-local logical pixels for the cursor); what the desktop's input method
    // does comes with each done event as "ime apply BEFORE AFTER COMMIT PREEDIT BEGIN END" (bytes to delete around the cursor,
    // the commit and the preedit in hex or "-", the preedit's cursor; text-input-v3's order of applying them is the input
    // method's). Nothing of the text is logged
    zwp_text_input_manager_v3* textInputs = nullptr;
    zwp_text_input_v3* textInput = nullptr;
    wl_surface* textSurface = nullptr;   // the text input focus (enter), a window of Android's
    bool textWanted = false, textEnabled = false, textApplied = false;   // an editor is on; enabled; a done applied since the last state
    bool textComposing = false;          // the last done applied left a preedit
    std::string textShown;               // ... this one, with its cursor
    int32_t textShownBegin = 0, textShownEnd = 0;
    uint32_t textHint = 0, textPurpose = 0, textCommits = 0;
    std::string textAround;              // the text around the cursor (UTF-8), "" with textAroundKnown false: none told
    bool textAroundKnown = false;
    int32_t textCursor = 0, textAnchor = 0;
    bool textCursorKnown = false;
    int32_t textCx = 0, textCy = 0, textCw = 0, textCh = 0;   // the insertion marker (display pixels)
    std::string textCommit, textPreedit;   // the pending state of the next done
    int32_t textBegin = 0, textEnd = 0;
    uint32_t textBefore = 0, textAfter = 0;
    void textLine(const std::string& line);
    void textSync();
    void textState();
    void textDone(uint32_t serial);
    int32_t activeTask = 0;       // the task whose window the desktop shows active (xdg_toplevel's state activated)
    std::mutex seatMu;            // seatFocusTold and its message, the keymap's messages
    bool seatFocusTold = false;
    ::android::base::unique_fd keymapFd;   // the seat keyboard's keymap (wl_keyboard.keymap), kept for a source that connects later
    uint32_t keymapFormat = 0, keymapSize = 0;
    uint32_t layoutGroup = 0;              // its layout in use (wl_keyboard.modifiers' group)
    // what the broker was told last: no window of Android's active ("outside"). At the start and at each connection as if told:
    // nothing is taken from Android's focus before one of its windows was active on the desktop
    bool outsideTold = true;

    // an activation asked for (xdg_activation_v1.activate): whether the compositor grants it is known after a while
    int32_t activateId = 0, topTask = 0;
    int64_t activateDeadline = 0;

    uint64_t frames = 0, acquireFences = 0, acquireSignaled = 0, presentFences = 0, releasedInTime = 0;
    uint64_t clientFrames = 0;   // frames with a task's layer in the client target

    // the display's vsyncs from the desktop (wp_presentation): the feedback of a frame of the window that has the
    // keyboard (else of the first shown one) gives the time it was shown and the refresh of the output it is on; the
    // display's vsync thread follows that grid (Display::setVsyncTimeline). One feedback is asked for at a time.
    Display* display = nullptr;   // mu
    int32_t displayPeriod = 0;    // its active config's vsync period (mu; read when it is made or its config changes,
                                  // as the display holds its own lock then)
    uint32_t presentationClock = CLOCK_MONOTONIC;   // wp_presentation.clock_id
    struct wp_presentation_feedback* feedback = nullptr;   // the one asked for (presentDisplay, mu); the event thread ends it
    int64_t feedbackAt = 0;   // ... when: one of a window no longer shown may never be answered
    Output* feedbackOutput = nullptr;               // its sync_output
    int64_t phase = 0, lastPresented = 0;           // the grid's vsync (CLOCK_MONOTONIC); the previous presentation
    uint64_t lastSeq = 0;
    int64_t offRate = 0;   // the output period that differs from the display's (logged once per value)
    uint64_t presented = 0, discarded = 0, anchored = 0;
    int64_t measured = 0;   // the period between the last two presentations, from their times and MSC
    int64_t meanFrom = 0;   // the presentation at the last line "vsync: presented", for the mean period since (its MSC: meanSeq)
    uint64_t meanSeq = 0;

    void tell(const char* fmt, ...) __attribute__((format(printf, 2, 3))) {
        char line[256];
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(line, sizeof(line), fmt, ap);
        va_end(ap);
        ALOGI("hwc3-wayland: -> broker: %s", line);
        tellRaw(line);
    }
    // a line of any length, not logged (the user's text). It never waits: SurfaceFlinger and the desktop do for who holds mu.
    // While the broker does not read, the lines are kept (loop sends them); too many, and it is told everything on a new connection
    void tellRaw(const std::string& line) {
        std::scoped_lock l(untoldMu);
        if (tasksFd < 0) return;
        untold += line + "\n";
        sendUntold();
    }
    void sendUntold() {   // untoldMu
        const ssize_t n = send(tasksFd, untold.data(), untold.size(), MSG_NOSIGNAL | MSG_DONTWAIT);
        if (n > 0) untold.erase(0, static_cast<size_t>(n));
        if (untold.size() <= kUntoldMost) return;
        ALOGE("hwc3-wayland: the broker does not read its desktop tasks: connected anew");
        untold.clear();
        shutdown(tasksFd, SHUT_RDWR);   // (loop closes it)
    }
    void input(int32_t device, int32_t type, int32_t code, int32_t value) {
        pending.push_back({nowNs(), device, type, code, value});
    }
    void sync(int32_t device) { syncAt(device, nowNs()); }
    void inputAt(int64_t when, int32_t device, int32_t type, int32_t code, int32_t value) {
        pending.push_back({when, device, type, code, value});
    }
    // to the EventHub source, without waiting for it (the event thread): one that has not read so much hangs, and a new connection
    // lets go of all keys and buttons
    void sendInput(const void* at, size_t size) {
        if (inputFd < 0 || send(inputFd, at, size, MSG_NOSIGNAL | MSG_DONTWAIT) >= 0 || errno != EAGAIN) return;
        ALOGE("hwc3-wayland: the EventHub source does not read: connected anew");
        shutdown(inputFd, SHUT_RDWR);
    }
    void syncAt(int32_t device, int64_t when) {
        inputAt(when, device, EV_SYN, SYN_REPORT, 0);
        sendInput(pending.data(), pending.size() * sizeof(WireEvent));
        pending.clear();
    }
    // the desktop's focus is with a window that is not Android's (none of Android's windows active): the broker takes Android's
    // focus from the display ("outside": the app's window loses it, frameworks/base display-focus-of-the-host), until one is active again ("focus").
    // Told after the compositor's events of a round (loop): the activation of one of Android's windows after another
    // (deactivated, then activated) is no "outside"
    void tellOutside() {
        const bool out = activeTask == 0;
        if (out == outsideTold) return;
        outsideTold = out;
        if (out) tell("outside");
    }
    void seatFocus(bool again = false) {   // to the EventHub source: when it changed, and again when the source connects
        const bool focus = keyboard != nullptr ? keyboardFocus : activeTask != 0;
        std::scoped_lock l(seatMu);
        if (focus == seatFocusTold && !again) return;
        seatFocusTold = focus;
        const WireEvent w{nowNs(), kSeatDevice, kSeatFocus, 0, focus ? 1 : 0};
        sendInput(&w, sizeof(w));
    }
    // to the EventHub source: the keyboard's keymap (none: the seat has no keyboard) and the layout in use, when they changed and
    // again when the source connects
    void seatKeymap() {
        std::scoped_lock l(seatMu);
        if (inputFd < 0) return;
        const WireEvent w{nowNs(), kSeatDevice, kSeatKeymap, static_cast<int32_t>(keymapFormat),
                          keymapFd.ok() ? static_cast<int32_t>(keymapSize) : 0};
        iovec v{.iov_base = const_cast<WireEvent*>(&w), .iov_len = sizeof(w)};
        alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int32_t))] = {};
        msghdr m{};
        m.msg_iov = &v;
        m.msg_iovlen = 1;
        if (keymapFd.ok()) {
            m.msg_control = control;
            m.msg_controllen = sizeof(control);
            cmsghdr* c = CMSG_FIRSTHDR(&m);
            c->cmsg_level = SOL_SOCKET;
            c->cmsg_type = SCM_RIGHTS;
            c->cmsg_len = CMSG_LEN(sizeof(int32_t));
            const int32_t fd = keymapFd.get();
            memcpy(CMSG_DATA(c), &fd, sizeof(fd));
        }
        if (sendmsg(inputFd, &m, MSG_NOSIGNAL | MSG_DONTWAIT) < 0 && errno == EAGAIN) shutdown(inputFd, SHUT_RDWR);   // (as sendInput)
        seatLayoutLocked();
    }
    void seatLayoutLocked() {
        const WireEvent w{nowNs(), kSeatDevice, kSeatLayout, 0, static_cast<int32_t>(layoutGroup)};
        sendInput(&w, sizeof(w));
    }
    Task* taskOf(wl_surface* s) {
        if (s == nullptr) return nullptr;   // an event for a surface destroyed meanwhile; a task without a window has none either
        std::scoped_lock l(mu);
        for (auto& [id, t] : tasks)
            if (t->surface == s) return t.get();
        return nullptr;
    }
    Task* taskById(int32_t id) {
        std::scoped_lock l(mu);
        auto it = tasks.find(id);
        return it == tasks.end() ? nullptr : it->second.get();
    }
    // a logical position on a task's window -> display pixels (as touchAt)
    int32_t displayX(const Task* t, double lx) const { return t->x + static_cast<int32_t>(std::lround((lx - t->margin) * scale)); }
    int32_t displayY(const Task* t, double ly) const { return t->y + static_cast<int32_t>(std::lround((ly - t->margin) * scale)); }
    int32_t logical(int32_t pixels) const { return std::max(1, static_cast<int32_t>(std::lround(pixels / scale))); }
    // the window the device's next events are on, to the EventHub source ahead of them (frameworks/native the-windows-a-host-shows-tasks-in)
    void on(int32_t device, int32_t window) {
        if (int32_t& told = windowTold[device]; told != window) input(kSeatDevice, kSeatWindow, device, told = window);
    }
    // Android's window at (lx, ly) of a task's window: the topmost overlay there that takes touches, else the task's. Overlays
    // have no input region of their own on the desktop: the pointer stays on the window while an app moves its overlay under it
    int32_t windowAt(const Task* t, double lx, double ly) {
        std::scoped_lock l(mu);
        const double x = lx - t->margin, y = ly - t->margin;
        for (auto id = t->over.rbegin(); id != t->over.rend(); ++id) {
            auto o = tasks.find(*id);
            if (o == tasks.end() || (o->second->input & kNotTouchable)) continue;
            const Task& w = *o->second;
            const double ox = x - w.overX - w.cutX, oy = y - w.overY - w.cutY;
            if (ox >= 0 && oy >= 0 && ox < w.cutW && oy < w.cutH) return *id;
        }
        return t->id;
    }
    // nothing of Android's is on the display there: the task has no layers now and no overlay lies over it
    bool coveredAt(const Task* t, double lx, double ly) { return t->covered() && windowAt(t, lx, ly) == t->id; }
    void touchAt() { pointerAt(kTouch, ABS_X, ABS_Y); }
    // the pointer's logical position on its window -> display pixels -> the device's axes
    void pointerAt(int32_t device, int32_t xAxis, int32_t yAxis) {
        if (pointerTask == nullptr) return;
        if (buttons == 0 || pressWindow == 0) pressWindow = windowAt(pointerTask, px, py);
        on(device, pressWindow);
        const double x = pointerTask->x + (px - pointerTask->margin) * scale, y = pointerTask->y + (py - pointerTask->margin) * scale;
        input(device, EV_ABS, xAxis, static_cast<int32_t>(x * touchWidth / displayWidth));
        input(device, EV_ABS, yAxis, static_cast<int32_t>(y * touchHeight / displayHeight));
    }

    uint32_t bandEdges(const Task* t, double x, double y) const;
    void showPointer(int32_t shape);
    void showOwnBitmap(int32_t fd, const WirePointer& w);
    void pointerFromAndroid();
    void pointerIn();
    void pointerOut();
    void request(Task* t, const char* what, int32_t a, int32_t b);
    void tellState(Task* t);
    void resize(Task* t);
    void placeShadow(Task* t, int32_t margin);
    void dropShadow(Task* t);
    void taskLine(const std::string& line);
    std::map<int32_t, std::array<int32_t, 5>> bounds(Display* display) const;
    // the windows of no task that are an app's in this frame (windowOf), made at its start (validateDisplay)
    std::set<int32_t> appWindows;
    void noteAppWindows(Display* display) {
        appWindows.clear();
        for (Layer* layer : display->getOrderedLayers())
            if (layer->getTaskId() == 0 && appUid(layer->getOwnerUid()) && layer->getWindowType() != 0)
                appWindows.insert(-static_cast<int32_t>(layer->getWindowId() & 0x7fffffff));
    }
    int32_t windowOf(const Layer* layer) const { return windowOfLayer(layer, appWindows); }
    void layout(Display* display, int64_t now);
    const char* clientReason(Layer* layer, const std::array<int32_t, 5>& task, const std::vector<common::Rect>& below) const;
    bool makePixel(Pixel* p);
    static bool keyOf(const cros_gralloc_handle* ch, bool opaque, BufferKey* key);
    Buffer* import(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const cros_gralloc_handle* ch, bool opaque, int64_t layer);
    void update(Plane* p, Layer* layer, std::vector<std::pair<int64_t, Buffer*>>* replaced);
    void dropSurface(Plane* p);
    void dropBuffer(Buffer* b);
    void dropBuffers(Plane* p);
    void dropUnused(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const Buffer* use, const Buffer* attached);
    void separate(Task* t, Buffer* target, Buffer* before);
    BufferReader::Source* readable(Buffer* b);
    void importShm(Buffer* b);
    void exchange(Buffer* b);
    void dropSheets(Task* t);
    void commit(Task* t);
    void frameShown(int32_t task, int64_t shownAt, int64_t input);
    void createToplevel(Task* t, const std::string& title, const std::string& appId, xdg_toplevel* parentOf = nullptr);
    void inputRegion(Task* t);
    void createSystemToplevel(Task* t);
    void makeSurfaces(Task* t, bool xdg = true);
    // an app's window of no task: its app's name (the broker's "owner UID APPID TITLE", asked with "owner UID")
    std::map<int32_t, std::pair<std::string, std::string>> owners;
    std::set<int32_t> ownersAsked;
    void placeAppWindow(Task* t);
    void placeOverlays(const std::map<int32_t, std::array<int32_t, 5>>& seen);
    void destroyToplevel(Task* t);
    void activateWith(Task* t);
    void askToken(int32_t id, int32_t by, bool grace);
    void refuse(int32_t id);
    bool connect();
    void loop();
    void lost();
    ~State();
};

namespace {

using State = WaylandFrameComposer::State;

// ---- xdg_wm_base, xdg_surface, xdg_toplevel, decoration

void wmPing(void*, xdg_wm_base* wm, uint32_t serial) { xdg_wm_base_pong(wm, serial); }
const xdg_wm_base_listener kWm = {wmPing};

void surfaceConfigure(void* data, xdg_surface* xs, uint32_t serial) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    if (t->configured) {   // a new size: acknowledged with the commit that shows it (commit), else now
        const bool resize = !t->system() && t->askedW > 0 && t->askedH > 0 &&
                (t->askedW != t->st->logical(t->w) || t->askedH != t->st->logical(t->h));
        if (!resize) {
            t->configureSerial = 0;
            xdg_surface_ack_configure(xs, serial);
            // the same size: a change of the decoration, focus or states shows now (the shadow, the window's place in its
            // surface), not with the app's next frame
            if (t->shown && (t->inset() != t->margin || (t->margin > 0 && t->shadow.focused != t->activated))) {
                t->st->commit(t);
                wl_display_flush(t->st->dpy);
            }
            return;
        }
        if (t->configureSerial == 0) t->sinceW = t->w, t->sinceH = t->h;
        t->configureSerial = serial;
        return;
    }
    if (t->awaitsFullscreen) {   // no frame before the answer: the window would show at another size first
        t->awaitsFullscreen = false;
        return;
    }
    // a frame at another size than the one restored would move the window once it follows: KWin centres a size of the client's own
    if (t->restored && t->resizing) {
        if (t->awaitsSize == 0) t->awaitsSize = nowNs();
        t->configureSerial = serial;
        ALOGI("hwc3-wayland: task %d: waits for its restored size %dx%d", t->id, t->askedW, t->askedH);
        return;
    }
    t->st->configureFirst(t, serial);
    t->st->commitFirst(t);
}
const xdg_surface_listener kSurface = {surfaceConfigure};

void toplevelConfigure(void* data, xdg_toplevel*, int32_t width, int32_t height, wl_array* states) {
    auto* t = static_cast<State::Task*>(data);
    bool activated = false, maximized = false, fullscreen = false, tiled = false, suspended = false;
    const uint32_t* s = static_cast<const uint32_t*>(states->data);
    for (size_t i = 0; i < states->size / sizeof(uint32_t); i++) {
        switch (s[i]) {
            case XDG_TOPLEVEL_STATE_ACTIVATED: activated = true; break;
            case XDG_TOPLEVEL_STATE_MAXIMIZED: maximized = true; break;
            case XDG_TOPLEVEL_STATE_FULLSCREEN: fullscreen = true; break;
            case XDG_TOPLEVEL_STATE_TILED_LEFT:
            case XDG_TOPLEVEL_STATE_TILED_RIGHT:
            case XDG_TOPLEVEL_STATE_TILED_TOP:
            case XDG_TOPLEVEL_STATE_TILED_BOTTOM: tiled = true; break;
            case XDG_TOPLEVEL_STATE_SUSPENDED: suspended = true; break;
            default: break;
        }
    }
    if (activated) t->attention = false;
    const int32_t wasActive = t->st->activeTask;
    const bool back = activated && !t->activated;
    if (activated != t->activated) {
        t->activated = activated;
        if (activated) t->st->activeTask = t->id;
        else if (t->st->activeTask == t->id) t->st->activeTask = 0;
        t->st->seatFocus();
        t->st->tell("%s %d", activated ? "focus" : "blur", t->id);
        if (t->system())
            ALOGI("hwc3-wayland: task %d: %s%s", t->id, activated ? "activated" : "not activated",
                  activated && (t->input & kNotFocusable) ? " by the desktop (not focusable: the bridge never asks for it)" : "");
    }
    {   // the states apply with the commit that answers this configure (surfaceConfigure)
        std::scoped_lock l(t->st->mu);
        const bool floating = !maximized && !fullscreen && !tiled;
        // a window restored has the place and the size of the desktop's session; a size chosen in AHL Settings since then, or one
        // that is not to be remembered, is the task's: it goes into the session with the window's first frame
        const bool own = !t->configured && t->restored && t->st->ownSizes.count(t->id) != 0;
        const bool unmaximize = own && maximized && !fullscreen && !t->unmaximized;
        if (unmaximize) {   // (its answer is waited for as fullscreen's)
            t->unmaximized = t->awaitsFullscreen = true;
            xdg_toplevel_unset_maximized(t->toplevel);
        }
        if (unmaximize || (own && floating)) width = height = 0;
        // a window's first configure says whether the desktop maximizes all (a phone's shell), unless it restores that window
        if (!t->system() && !t->child && !t->restored && (floating || (maximized && !t->configured))) {
            t->st->maximizes = maximized, t->st->maximizesKnown = true;
            t->st->tellDesktop();
        }
        if (t->wantsFullscreen && !fullscreen && !(t->st->maximizesKnown ? t->st->maximizes : maximized)) {
            xdg_toplevel_set_fullscreen(t->toplevel, nullptr);
            t->awaitsFullscreen = true;
            ALOGI("hwc3-wayland: task %d: fullscreen from the start, the desktop does not maximize", t->id);
        }
        t->wantsFullscreen = false;
        // a configure of the window's own size restates it (KWin's of the fullscreen size after fullscreen, before the window
        // shows the size asked for): the size asked before stays
        const bool aspect = !t->system() && !maximized && !fullscreen && !tiled && t->st->aspects.count(t->id) != 0;
        const bool restated = width == t->st->logical(t->w) && height == t->st->logical(t->h);
        if (!aspect || !restated) t->askedW = width, t->askedH = height;
        t->maximized = maximized, t->fullscreen = fullscreen, t->tiled = tiled, t->suspended = suspended;
        if (aspect && !restated && width > 0 && height > 0) {
            t->boxW = width, t->boxH = height;
            t->st->keepAspect(t);
        }
        if (!t->system()) {
            t->st->tellState(t);
            if (suspended || back) t->leaving = false;
            t->st->updateAway(t);
            t->st->keepPlace(t);   // (back before the desktop told that it was away)
            t->st->resize(t);
        }
        if (t->st->activeTask != wasActive) {   // the overlays go with the active window (placeOverlays), also when no app draws
            t->st->overlayFocus = 0;   // (told above: Android's focus is the window's)
            if (t->st->display != nullptr && std::any_of(t->st->tasks.begin(), t->st->tasks.end(), [](const auto& o) { return o.second->overlay; }))
                t->st->display->refresh();
        }
    }
}
// The desktop closes a window: a task's is removed (the broker); a system dialog's gets Back, as its Escape key does
// (Dialog.cancel: the crash dialog closes the app as its button does; one that cannot be cancelled, the ANR dialog, stays
// and is answered in it). Back goes to Android's focused window: told only while the dialog is the desktop's active one, which
// has Android's focus too, else answered in the dialog
void toplevelClose(void* data, xdg_toplevel*) {
    auto* t = static_cast<State::Task*>(data);
    if (t->uid != 0) {   // an app's window of no task: Android has no close for it (its app removes it)
        ALOGI("hwc3-wayland: task %d: the desktop's close of a window of no task of uid %d: it stays (its app removes it)", t->id,
              t->uid);
        return;
    }
    if (t->system()) {
        if (!t->activated) {
            ALOGI("hwc3-wayland: task %d: the desktop's close of a system dialog not active: answered in the dialog", t->id);
            return;
        }
        ALOGI("hwc3-wayland: task %d: the desktop's close of a system dialog: Back to it", t->id);
    }
    t->st->tell("close %d", t->id);
}
void toplevelBounds(void* data, xdg_toplevel*, int32_t width, int32_t height) {
    auto* t = static_cast<State::Task*>(data);
    if (t->system() || width <= 0 || height <= 0) return;   // (0: the desktop does not know it)
    std::scoped_lock l(t->st->mu);
    t->st->boundsW = width, t->st->boundsH = height;
    t->st->tellDesktop();
}
void toplevelCapabilities(void*, xdg_toplevel*, wl_array*) {}
const xdg_toplevel_listener kToplevel = {.configure = toplevelConfigure, .close = toplevelClose,
                                         .configure_bounds = toplevelBounds, .wm_capabilities = toplevelCapabilities};   // xdg_wm_base v6

// a layer's configure: acknowledged at once (its size is Android's, set with each commit); the first shows the window
void layerConfigure(void* data, zwlr_layer_surface_v1* l, uint32_t serial, uint32_t, uint32_t) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock lock(t->st->mu);
    zwlr_layer_surface_v1_ack_configure(l, serial);
    if (t->configured) return;
    t->configured = true;
    ALOGI("hwc3-wayland: task %d: layer surface configured", t->id);
    if (t->missingSince == 0) {
        t->st->commit(t);
        wl_display_flush(t->st->dpy);
    }
}
// the desktop took the layer away (its output went): the window goes until there is an output again (layout)
void layerClosed(void* data, zwlr_layer_surface_v1*) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock lock(t->st->mu);
    ALOGI("hwc3-wayland: task %d: the desktop closed its layer surface", t->id);
    t->st->destroyToplevel(t);
    if (t->st->display != nullptr) t->st->display->refresh();
}
const zwlr_layer_surface_v1_listener kLayer = {.configure = layerConfigure, .closed = layerClosed};

// the desktop made a new session of an app's windows: the broker keeps its id for the app's next windows
void sessionCreated(void* data, xdg_session_v1*, const char* id) {
    auto* a = static_cast<State::AppSession*>(data);
    ALOGI("hwc3-wayland: the desktop's session of %s's windows: new", a->appId.c_str());
    a->st->tell("session %s %s", a->appId.c_str(), id);
}
void sessionRestored(void* data, xdg_session_v1*) {
    ALOGI("hwc3-wayland: the desktop's session of %s's windows: restored", static_cast<State::AppSession*>(data)->appId.c_str());
}
void sessionReplaced(void* data, xdg_session_v1*) {
    ALOGI("hwc3-wayland: the desktop's session of %s's windows: taken by another client", static_cast<State::AppSession*>(data)->appId.c_str());
}
const xdg_session_v1_listener kSession = {.created = sessionCreated, .restored = sessionRestored, .replaced = sessionReplaced};
void toplevelSessionRestored(void* data, xdg_toplevel_session_v1*) {
    auto* t = static_cast<State::Task*>(data);
    t->restored = true;
    ALOGI("hwc3-wayland: task %d: the desktop puts its window where the app's was", t->id);
}
void surfaceEnter(void* data, wl_surface*, wl_output*) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    t->entered = true, t->onOutputs++;
    t->st->updateAway(t);
}
void surfaceLeave(void* data, wl_surface*, wl_output*) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    t->onOutputs = std::max(0, t->onOutputs - 1);
    t->st->updateAway(t);
}
const wl_surface_listener kWindowSurface = {.enter = surfaceEnter, .leave = surfaceLeave};   // wl_compositor v4

const xdg_toplevel_session_v1_listener kToplevelSession = {.restored = toplevelSessionRestored};

// what the compositor does (it may decorate a window that asked for client side, or leave one to it that asked for server
// side): a window it leaves to the client draws its shadow and band (from the commit that answers the configure after this),
// and the broker hears it (its side draws the bar)
void decorationConfigure(void* data, zxdg_toplevel_decoration_v1*, uint32_t mode) {
    auto* t = static_cast<State::Task*>(data);
    const bool client = mode == ZXDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE;
    ALOGI("hwc3-wayland: task %d: decoration %s (asked for %s)", t->id, client ? "client side" : "server side (the compositor's)",
          t->wantClient ? "client side" : "server side");
    if (!t->system()) {   // (a system dialog's: no shadow or band, Android's size; the broker's caption where client side)
        std::scoped_lock l(t->st->mu);
        t->framed = client;
    }
    t->st->tell("decoration %d %s", t->id, client ? "client" : "server");
}
const zxdg_toplevel_decoration_v1_listener kDecoration = {decorationConfigure};

// ---- buffers

void bufferRelease(void* data, wl_buffer* wl) {
    auto* st = static_cast<State*>(data);
    {
        std::scoped_lock l(st->mu);
        auto b = st->byWl.find(wl);
        if (b == st->byWl.end()) return;
        b->second->busy = false;
    }
    st->released.notify_all();
}
const wl_buffer_listener kBuffer = {bufferRelease};

void bufferTaken(void* data, zwp_linux_buffer_params_v1* params, wl_buffer* wl) {
    auto* st = static_cast<State*>(data);
    std::scoped_lock l(st->mu);
    zwp_linux_buffer_params_v1_destroy(params);
    State::Buffer* b = st->asking[params];
    st->asking.erase(params);
    if (b == nullptr) {
        wl_buffer_destroy(wl);
        return;
    }
    b->params = nullptr, b->wl = wl;
    st->byWl[wl] = b;
    wl_buffer_add_listener(wl, &kBuffer, st);
    st->commitWaiting();
}
void bufferRefused(void* data, zwp_linux_buffer_params_v1* params) {
    auto* st = static_cast<State*>(data);
    std::scoped_lock l(st->mu);
    zwp_linux_buffer_params_v1_destroy(params);
    State::Buffer* b = st->asking[params];
    st->asking.erase(params);
    if (b == nullptr) return;
    b->params = nullptr;
    ALOGW("hwc3-wayland: layer %" PRId64 ": the compositor refused a buffer %ux%u fourcc %.4s stride %u", b->layer, b->key.width,
          b->key.height, reinterpret_cast<const char*>(&b->key.format), b->key.strides[0]);
    if (b->layer >= 0) {   // SurfaceFlinger composes it, also when the app draws no other frame
        st->refused[b->layer].insert(b->key);
        if (st->display != nullptr) st->display->refresh();
    }
    st->commitWaiting();
}
const zwp_linux_buffer_params_v1_listener kBufferParams = {bufferTaken, bufferRefused};

// ---- seat

// the resize band's pointer: the arrow of its edge or corner (as GTK's client-side decorations)
int32_t bandShape(uint32_t edges) {
    switch (edges) {
        case XDG_TOPLEVEL_RESIZE_EDGE_TOP: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_N_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_S_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_LEFT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_W_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_RIGHT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_E_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_TOP_LEFT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NW_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_TOP_RIGHT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NE_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_LEFT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_SW_RESIZE;
        case XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_SE_RESIZE;
        default: return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
    }
}

// The pointer on a window: over the task it hovers there (a mouse tool on the touch screen); on the band around
// a window that decorates itself it is the desktop's: a press there resizes the window from that edge (xdg_toplevel.resize,
// as GTK's gtk_window_begin_resize_drag)
void pointerEnter(void* data, wl_pointer*, uint32_t serial, wl_surface* s, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    st->enterSerial = serial;   // the pointer's look is set with it, until the next enter
    st->pointerTask = st->taskOf(s);
    st->px = wl_fixed_to_double(x);
    st->py = wl_fixed_to_double(y);
    if (st->pointerTask == nullptr) {
        st->showPointer(WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
        return;
    }
    st->band = st->bandEdges(st->pointerTask, st->px, st->py);
    st->showPointer(st->band != 0 ? bandShape(st->band) : WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    if (st->band == 0) st->pointerIn();
}
void pointerLeave(void* data, wl_pointer*, uint32_t, wl_surface*) {
    auto* st = static_cast<State*>(data);
    if (st->two.on) st->fingersEnd("the pointer left the window");
    if (st->pointerTask == nullptr) return;
    if (st->dragOut && st->dragOut->touch == -1 && st->buttons != 0 && st->band == 0) 
        st->dragOutOf(st->pointerTask);   // (no implicit grab's motion outside)
    if (st->dragHeld) {   // the app's drag went to the desktop: its button stays held for Android until "drag released"
        st->pointerTask = nullptr;
        return;
    }
    if (st->band == 0) st->pointerOut();
    st->band = 0;
    st->pointerTask = nullptr;
}
void pointerMotion(void* data, wl_pointer*, uint32_t, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    st->px = wl_fixed_to_double(x);
    st->py = wl_fixed_to_double(y);
    if (st->two.on) st->fingersEnd("the pointer moved");   // (a touchpad's pinch moves no pointer)
    if (st->pointerTask == nullptr || st->captureLocked) return;
    // a pressed button keeps the pointer where the press was (the window or the band), as the compositor's implicit grab
    const uint32_t band = st->buttons != 0 ? st->band : st->bandEdges(st->pointerTask, st->px, st->py);
    if (band != st->band) st->showPointer(band != 0 ? bandShape(band) : WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    if (band != 0 && st->band == 0) st->pointerOut();   // from the window onto its band
    if (band == 0 && st->band != 0) st->pointerIn();    // and back (Android's window chooses its icon again)
    st->band = band;
    if (band != 0) return;
    if (st->coveredAt(st->pointerTask, st->px, st->py)) {   // the task's last frame: nothing of the display is there
        st->pointerOut();
        return;
    }
    if (!st->hovering && !st->fingerOn) {   // the task shown again under the pointer
        st->pointerIn();
        return;
    }
    // an app's drag that may leave its window: outside it, the desktop's
    if (st->dragOut && st->dragOut->touch == -1 && st->buttons != 0 && st->outside(st->pointerTask, st->px, st->py)) {
        st->dragOutOf(st->pointerTask);
        return;
    }
    if (st->fingerOn) {
        st->fingerPut();
        return;
    }
    st->touchAt();
    st->sync(kTouch);
}
void pointerButton(void* data, wl_pointer*, uint32_t serial, uint32_t, uint32_t button, uint32_t state) {
    auto* st = static_cast<State*>(data);
    if (st->two.on) st->fingersEnd("a button");
    if (st->pointerTask == nullptr || button < BTN_MOUSE || button >= BTN_MOUSE + 32) return;
    // the user's input on this window: its serial is what an activation it causes carries (xdg_activation_token_v1.set_serial;
    // Mutter takes the last button event's serial, KWin any serial since the last press); a press's starts a move or resize
    st->pointerTask->inputSerial = serial;
    st->pointerTask->inputAt = nowNs();
    st->seatSerial = serial;
    const bool pressed = state == WL_POINTER_BUTTON_STATE_PRESSED;
    // the relative mouse's while the pointer is held; a button held since before the lock (the click that asked for the
    // capture) is let go by the mouse tool where it was pressed, and the tool leaves with it: no hover of the absolute
    // mouse while the reader captures (its hover then reaches the app at the capture's end as a touch screen's exit)
    const uint32_t key = 1u << (button - BTN_MOUSE);
    if (st->captureLocked && !pressed && (st->buttons & key) != 0 && (st->relButtons & key) == 0) {
        if (st->fingerOn && key == kLeft) st->fingerUp();
        st->pointerOut();
        return;
    }
    if (st->captureLocked) {
        if (!pressed && !(st->relButtons & key)) return;   // (not held)
        st->relButtons = pressed ? st->relButtons | key : st->relButtons & ~key;
        st->input(kRelative, EV_KEY, static_cast<int32_t>(button), pressed ? 1 : 0);
        st->sync(kRelative);
        ALOGI("hwc3-wayland: Pointer Capture: button %u %s", button, pressed ? "down" : "up");
        return;
    }
    if (pressed) st->pointerTask->pressSerial = serial;
    if (pressed && st->pointerTask->framesWatched && st->pointerTask->inputWaiting == 0) st->pointerTask->inputWaiting = nowNs();
    if (!pressed && st->dragOut && st->dragOut->touch == -1) {   // the app's drag ended in its window: Android's
        ALOGI("hwc3-wayland: an app's drag ended in its window on task %d", st->pointerTask->id);
        st->dragOut.reset();
    }
    if (st->band != 0) {
        if (pressed && button == BTN_LEFT && st->seat != nullptr && st->pointerTask->toplevel != nullptr) {
            ALOGI("hwc3-wayland: task %d: resize from the band, edges %u", st->pointerTask->id, st->band);
            xdg_toplevel_resize(st->pointerTask->toplevel, st->seat, serial, st->band);
        }
        return;
    }
    const bool held = (st->buttons & key) != 0;
    if (st->coveredAt(st->pointerTask, st->px, st->py)) {   // the desktop activates the window ("focus": the task comes to the front)
        if (!pressed && held) st->pointerOut();
        ALOGI("hwc3-wayland: pointer button %u %s on task %d, whose layers Android hides: not Android's", button,
              pressed ? "down" : "up", st->pointerTask->id);
        return;
    }
    if (!pressed && !held) return;   // let go already
    if (button == BTN_LEFT && (pressed ? st->finger() : st->fingerOn)) {
        if (pressed) {
            const bool mouse = (st->buttons & kPressing) != 0;   // (the dispatcher cancels the mouse's gesture at the finger's DOWN)
            if (!mouse) st->mouseOut();
            st->pressWindow = 0;
            st->fingerPut();
            if (mouse) st->mouseOut();
        } else {
            st->fingerUp();
            if (!st->outside(st->pointerTask, st->px, st->py)) st->pointerIn();
        }
        ALOGI("hwc3-wayland: pointer touch %s on task %d", pressed ? "down" : "up", st->pressWindow);
        return;
    }
    const bool over = pressed && st->fingerOn;   // (the dispatcher cancels the touch at the mouse's DOWN)
    if (over && !(key & kPressing)) return;      // (not seen without the tool, and no touch ends for it)
    if (st->buttons == 0 || over) st->pressWindow = 0;
    st->buttons = pressed ? st->buttons | key : st->buttons & ~key;
    st->touchAt();
    if (pressed && !st->hovering) {
        st->input(kTouch, EV_KEY, BTN_TOOL_MOUSE, 1);
        st->hovering = true;
    }
    st->input(kTouch, EV_KEY, static_cast<int32_t>(button), pressed ? 1 : 0);   // the mouse's buttons (CursorButtonAccumulator)
    st->sync(kTouch);
    if (over) st->fingerUp();
    ALOGI("hwc3-wayland: pointer button %u %s on task %d at %d,%d", button, pressed ? "down" : "up", st->pressWindow,
          st->pointerTask->x + static_cast<int32_t>((st->px - st->pointerTask->margin) * st->scale),
          st->pointerTask->y + static_cast<int32_t>((st->py - st->pointerTask->margin) * st->scale));
}
// the wheel: the axis events of a pointer frame, as one event of the wheel's high resolution axes (1/120 detent, evdev's
// REL_WHEEL_HI_RES: up is positive, Wayland's vertical axis: down is positive). A wheel's detents come as axis_value120
// (wl_seat 8); a continuous axis (touchpad, or a compositor without axis_value120) as a distance, 10 logical pixels a detent
// (libinput's and Weston's convention)
void pointerAxis(void* data, wl_pointer*, uint32_t, uint32_t axis, wl_fixed_t value) {
    auto* st = static_cast<State*>(data);
    if (st->wheelValue120 || axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL) return;
    st->wheel120[axis] += static_cast<int32_t>(std::lround(wl_fixed_to_double(value) * 12));
}
void pointerAxisValue120(void* data, wl_pointer*, uint32_t axis, int32_t value120) {
    auto* st = static_cast<State*>(data);
    if (axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL) return;
    if (!st->wheelValue120) st->wheel120[0] = st->wheel120[1] = 0;   // the frame's axis events counted it already
    st->wheelValue120 = true;
    st->wheel120[axis] += value120;
}
void pointerFrame(void* data, wl_pointer*) {
    auto* st = static_cast<State*>(data);
    int32_t v = st->wheel120[0];
    const int32_t h = st->wheel120[1];
    st->wheel120[0] = st->wheel120[1] = 0;
    st->wheelValue120 = false;
    if (st->captureLocked && (v != 0 || h != 0)) {   // the relative mouse's wheel
        if (v != 0) st->input(kRelative, EV_REL, REL_WHEEL_HI_RES, -v);
        if (h != 0) st->input(kRelative, EV_REL, REL_HWHEEL_HI_RES, h);
        st->sync(kRelative);
        return;
    }
    if (st->pointerTask == nullptr || st->band != 0 || (v == 0 && h == 0) || st->coveredAt(st->pointerTask, st->px, st->py)) return;
    if (v != 0 && st->wheelShortcut(v)) v = 0;   // Ctrl (+ Shift) + wheel: two fingers
    if (st->fingerOn || (v == 0 && h == 0)) return;
    if (v != 0) st->input(kTouch, EV_REL, REL_WHEEL_HI_RES, -v);
    if (h != 0) st->input(kTouch, EV_REL, REL_HWHEEL_HI_RES, h);
    st->sync(kTouch);
    ALOGI("hwc3-wayland: wheel %d %d (1/120) on task %d", -v, h, st->pointerTask->id);
}
void pointerAxisSource(void*, wl_pointer*, uint32_t) {}
void pointerAxisStop(void*, wl_pointer*, uint32_t, uint32_t) {}
void pointerAxisDiscrete(void*, wl_pointer*, uint32_t, int32_t) {}
void pointerAxisRelativeDirection(void*, wl_pointer*, uint32_t, uint32_t) {}
const wl_pointer_listener kPointer = {pointerEnter, pointerLeave, pointerMotion, pointerButton, pointerAxis,
                                      pointerFrame, pointerAxisSource, pointerAxisStop, pointerAxisDiscrete,
                                      pointerAxisValue120, pointerAxisRelativeDirection};

// the desktop's keymap: the EventHub source makes the keyboard's key character map of it (the bridge keeps the descriptor; the
// compositor sends a new one when its keymap changes, e.g. another set of layouts)
void keyboardKeymap(void* data, wl_keyboard*, uint32_t format, int32_t fd, uint32_t size) {
    auto* st = static_cast<State*>(data);
    {
        std::scoped_lock l(st->seatMu);
        st->keymapFd.reset(fd);
        st->keymapFormat = format;
        st->keymapSize = size;
    }
    ALOGI("hwc3-wayland: the keyboard's keymap: format %u, %u bytes", format, size);
    st->seatKeymap();
}
void keyboardEnter(void* data, wl_keyboard*, uint32_t serial, wl_surface* s, wl_array* keys) {
    auto* st = static_cast<State*>(data);
    State::Task* t = st->taskOf(s);
    st->keyboardTask = t ? t->id : 0;
    st->keyboardFocus = true;
    st->seatSerial = serial;
    st->seatFocus();
    // the modifiers held already: the next key or click is with them. Not Meta: its release alone is Android's Home
    const auto* held = static_cast<const uint32_t*>(keys->data);
    for (size_t i = 0; i < keys->size / sizeof(uint32_t); i++) {
        for (int32_t k : {KEY_LEFTCTRL, KEY_RIGHTCTRL, KEY_LEFTSHIFT, KEY_RIGHTSHIFT, KEY_LEFTALT, KEY_RIGHTALT}) {
            if (held[i] != static_cast<uint32_t>(k)) continue;
            st->input(kKeyboard, EV_KEY, k, 1);
            st->sync(kKeyboard);
            ALOGI("hwc3-wayland: key %d held at the focus", k);
        }
    }
    ALOGI("hwc3-wayland: keyboard focus on task %d", t ? t->id : -1);
}
void keyboardLeave(void* data, wl_keyboard*, uint32_t, wl_surface*) {
    auto* st = static_cast<State*>(data);
    st->escapeTaken = false;   // (its release goes elsewhere)
    st->keyboardTask = 0;
    st->keyboardFocus = false;
    st->seatFocus();
}
void keyboardKey(void* data, wl_keyboard*, uint32_t serial, uint32_t, uint32_t key, uint32_t state) {
    auto* st = static_cast<State*>(data);
    st->seatSerial = serial;
    // Escape while the desktop holds the pointer for Pointer Capture: the pointer is the user's again (the key is not the app's)
    if (key == KEY_ESC && (st->escapeTaken || (st->captureLocked && state == WL_KEYBOARD_KEY_STATE_PRESSED))) {
        st->escapeTaken = state == WL_KEYBOARD_KEY_STATE_PRESSED;
        if (st->escapeTaken) st->captureEnd("the user's Escape", true);
        return;
    }
    // F11: the window fullscreen or not, as the desktop's programs do (the key is the desktop's, not the app's; Android's
    // immersive mode stays the app's own)
    if (key == KEY_F11 && (st->f11Taken || state == WL_KEYBOARD_KEY_STATE_PRESSED)) {
        std::scoped_lock l(st->mu);
        auto it = st->tasks.find(st->keyboardTask);
        const bool ours = it != st->tasks.end() && it->second->toplevel != nullptr && !it->second->system();
        if (state == WL_KEYBOARD_KEY_STATE_PRESSED && ours) {
            State::Task* t = it->second.get();
            if (t->fullscreen) xdg_toplevel_unset_fullscreen(t->toplevel); else xdg_toplevel_set_fullscreen(t->toplevel, nullptr);
            ALOGI("hwc3-wayland: task %d: F11: %s asked of the desktop", t->id, t->fullscreen ? "not fullscreen" : "fullscreen");
            st->f11Taken = true;
            wl_display_flush(st->dpy);
            return;
        }
        if (state == WL_KEYBOARD_KEY_STATE_RELEASED && st->f11Taken) {
            st->f11Taken = false;
            return;
        }
    }
    if (state == WL_KEYBOARD_KEY_STATE_RELEASED) {   // as a button (Mutter takes the last key release's serial)
        std::scoped_lock l(st->mu);
        auto it = st->tasks.find(st->keyboardTask);
        if (it != st->tasks.end()) it->second->inputSerial = serial, it->second->inputAt = nowNs();
    } else {
        std::scoped_lock l(st->mu);
        auto it = st->tasks.find(st->keyboardTask);
        if (it != st->tasks.end() && it->second->framesWatched && it->second->inputWaiting == 0) it->second->inputWaiting = nowNs();
    }
    st->input(kKeyboard, EV_KEY, static_cast<int32_t>(key), state == WL_KEYBOARD_KEY_STATE_PRESSED ? 1 : 0);
    st->sync(kKeyboard);
    ALOGI("hwc3-wayland: key %u %s", key, state == WL_KEYBOARD_KEY_STATE_PRESSED ? "down" : "up");
}
// the modifiers are Android's own (its meta state follows the keys); the group is the desktop's layout in use. The bridge
// keeps the modifiers held for the wheel's shortcuts (touch gestures)
void keyboardModifiers(void* data, wl_keyboard*, uint32_t, uint32_t depressed, uint32_t, uint32_t, uint32_t group) {
    auto* st = static_cast<State*>(data);
    st->modifiers = depressed;   // (for the wheel's shortcuts: the event thread's, as the pointer's events)
    std::scoped_lock l(st->seatMu);
    if (group == st->layoutGroup) return;
    st->layoutGroup = group;
    ALOGI("hwc3-wayland: the keyboard's layout %u", group);
    st->seatLayoutLocked();
}
void keyboardRepeat(void*, wl_keyboard*, int32_t, int32_t) {}
const wl_keyboard_listener kKeyboardL = {keyboardKeymap, keyboardEnter, keyboardLeave, keyboardKey, keyboardModifiers,
                                         keyboardRepeat};

// ---- the clipboard (State::selectionOffer): the desktop's offers, its selection, the bridge's selection

// the types of a selection the broker takes: text (UTF-8 first, as GTK and Qt offer it; the X11 names Xwayland's programs
// offer), HTML, links and files (text/uri-list, and a file manager's files for a sandboxed program as the document portal's
// FileTransfer) and images; others are not told
constexpr const char* kClipTypes[] = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING", "text/html",
                                      "text/uri-list", "application/vnd.portal.filetransfer",
                                      "image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp"};
constexpr const char* kClipTextTypes[] = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};
// the files of a drag as a FileTransfer of the document portal: its key (what a sandboxed program offers and takes)
constexpr const char* kFileTransfer = "application/vnd.portal.filetransfer";
// with a random number the type that marks an app's drag on the desktop: the compositor's offer names no source
constexpr const char* kOwnDrag = "application/x-ahl-drag-";
// offered beside a password with the content "secret": a clipboard history leaves the selection out (Klipper and others)
constexpr const char* kPasswordHint = "x-kde-passwordManagerHint";

void offerType(void* data, wl_data_offer* o, const char* type) {
    auto* st = static_cast<State*>(data);
    auto it = st->offers.find(o);
    if (it != st->offers.end()) it->second.push_back(type);
}
void offerSourceActions(void*, wl_data_offer*, uint32_t) {}
void offerAction(void*, wl_data_offer*, uint32_t) {}
const wl_data_offer_listener kOffer = {offerType, offerSourceActions, offerAction};

void forgetOffer(State* st, wl_data_offer* o) {
    if (o == nullptr) return;
    st->offers.erase(o);
    wl_data_offer_destroy(o);
}
void dataOffer(void* data, wl_data_device*, wl_data_offer* o) {
    auto* st = static_cast<State*>(data);
    st->offers[o];
    wl_data_offer_add_listener(o, &kOffer, st);
}
// the types of a drag the broker takes: text (as the clipboard's), links or files (text/uri-list) and files as the document
// portal's transfer (a file manager's to a sandboxed program)
constexpr const char* kDragTypes[] = {"application/vnd.portal.filetransfer", "text/uri-list", "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"};

// a drag of the desktop over a window of Android's (DesktopDrag): told with its types and place (display pixels); nothing is
// accepted before the broker says that a window there takes drags
void dataEnter(void* data, wl_data_device*, uint32_t serial, wl_surface* s, wl_fixed_t x, wl_fixed_t y, wl_data_offer* o) {
    auto* st = static_cast<State*>(data);
    if (st->dragOffer != nullptr && st->dragOffer != o) forgetOffer(st, st->dragOffer);
    st->dragOffer = o;
    st->dragNo = 0;
    if (o == nullptr) return;   // a drag without data
    State::Task* t = st->taskOf(s);
    std::string types, own;
    const std::vector<std::string>& offered = st->offers[o];
    for (const auto& [source, d] : st->dragSources)
        if (std::find(offered.begin(), offered.end(), d.mark) != offered.end()) own = d.mark, types = " own";
    if (own.empty())
        for (const char* k : kDragTypes)
            if (std::find(offered.begin(), offered.end(), k) != offered.end()) types += std::string(" ") + k;
    wl_data_offer_accept(o, serial, nullptr);
    if (t == nullptr || t->covered() || types.empty()) {
        ALOGI("hwc3-wayland: a drag of the desktop over task %d: not taken (%s)", t ? t->id : 0,
              t == nullptr ? "no window of a task" : types.empty() ? "no text, links or files" : "its task is hidden");
        return;
    }
    wl_data_offer_set_actions(o, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
    st->dragNo = ++st->selectionNo;   // (one count with the selections': a number names one offer)
    st->dragSerial = serial;
    st->dragType = !own.empty() ? own : types.substr(1, types.find(' ', 1) == std::string::npos ? std::string::npos : types.find(' ', 1) - 1);
    st->dragTask = t->id;
    st->dragX = wl_fixed_to_double(x);
    st->dragY = wl_fixed_to_double(y);
    ALOGI("hwc3-wayland: a drag of the desktop over task %d:%s", t->id, types.c_str());
    st->tell("drag enter %u %d %d%s", st->dragNo, st->displayX(t, st->dragX), st->displayY(t, st->dragY), types.c_str());
}
void dataLeave(void* data, wl_data_device*) {
    auto* st = static_cast<State*>(data);
    if (st->dragNo != 0) st->tell("drag leave %u", st->dragNo);
    forgetOffer(st, st->dragOffer);
    st->dragOffer = nullptr;
    st->dragNo = 0;
}
void dataMotion(void* data, wl_data_device*, uint32_t, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    if (st->dragNo == 0) return;
    st->dragX = wl_fixed_to_double(x);
    st->dragY = wl_fixed_to_double(y);
    State::Task* t = st->taskById(st->dragTask);
    if (t != nullptr) st->tell("drag move %u %d %d", st->dragNo, st->displayX(t, st->dragX), st->displayY(t, st->dragY));
}
// the drop: the offer stays until the broker tells the drag's end (it reads the data meanwhile)
void dataDrop(void* data, wl_data_device*) {
    auto* st = static_cast<State*>(data);
    State::Task* t = st->taskById(st->dragTask);
    if (st->dragNo == 0 || t == nullptr) {
        if (st->dragNo != 0) st->tell("drag leave %u", st->dragNo);   // its window went meanwhile
        forgetOffer(st, st->dragOffer);
    } else {
        ALOGI("hwc3-wayland: a drag of the desktop dropped on task %d", t->id);
        st->dropped[st->dragNo] = st->dragOffer;
        st->tell("drag drop %u %d %d", st->dragNo, st->displayX(t, st->dragX), st->displayY(t, st->dragY));
    }
    st->dragOffer = nullptr;
    st->dragNo = 0;
}
// the desktop's selection, sent when a window of Android's gets the keyboard and whenever it changes while it has it: its
// types to the broker, unless it is the bridge's own (the world's clip) or has none of them. An empty one leaves the world's
// clip as it is
void dataSelection(void* data, wl_data_device*, wl_data_offer* o) {
    auto* st = static_cast<State*>(data);
    if (st->selectionOffer != nullptr && st->selectionOffer != o) forgetOffer(st, st->selectionOffer);
    st->selectionOffer = o;
    if (o == nullptr) {
        ALOGI("hwc3-wayland: the desktop's clipboard is empty: the world's clip stays");
        return;
    }
    if (st->clipSource != nullptr) {   // (it is the bridge's own as long as that is not cancelled)
        ALOGI("hwc3-wayland: the desktop's clipboard is the world's clip");
        return;
    }
    std::string types;
    const std::vector<std::string>& offered = st->offers[o];
    for (const char* k : kClipTypes)
        if (std::find(offered.begin(), offered.end(), k) != offered.end()) types += std::string(" ") + k;
    if (types.empty()) {
        ALOGI("hwc3-wayland: the desktop's clipboard has no text, links, files or image (%zu types): not taken", st->offers[o].size());
        return;
    }
    st->tell("clip offer %u%s", ++st->selectionNo, types.c_str());
}
const wl_data_device_listener kDataDevice = {dataOffer, dataEnter, dataLeave, dataMotion, dataDrop, dataSelection};

void sourceTarget(void*, wl_data_source*, const char*) {}
// N bytes of a memfd into a program's pipe; one that reads nothing for a minute gets no more
void pour(int32_t in, off_t from, size_t n, int32_t out) {
    (void)fcntl(out, F_SETFL, fcntl(out, F_GETFL) | O_NONBLOCK);
    char buf[16384];
    for (size_t done = 0; done < n;) {
        const ssize_t r = pread(in, buf, std::min(sizeof(buf), n - done), from + static_cast<off_t>(done));
        if (r <= 0) return;
        for (ssize_t w = 0; w < r;) {
            pollfd p{out, POLLOUT, 0};
            if (poll(&p, 1, 60000) <= 0) return;
            const ssize_t k = write(out, buf + w, static_cast<size_t>(r - w));
            if (k < 0 && errno == EAGAIN) continue;
            if (k <= 0) return;   // the reader went
            w += k;
        }
        done += static_cast<size_t>(r);
    }
}
// a program of the desktop reads the world's clip: its text or HTML from the memfd into the program's pipe (a thread of its
// own: the reader may be slow, the pipe full)
void sourceSend(void* data, wl_data_source* s, const char* type, int32_t fd) {
    auto* st = static_cast<State*>(data);
    ::android::base::unique_fd out(fd);
    auto it = st->clipSources.find(s);
    if (it == st->clipSources.end()) return;
    const State::ClipOut c = it->second;
    if (c.secret && !strcmp(type, kPasswordHint)) {
        (void)write(out.get(), "secret", 6);   // (an empty pipe takes it at once)
        return;
    }
    const bool html = !strcmp(type, "text/html"), uris = !strcmp(type, "text/uri-list"), key = !strcmp(type, kFileTransfer),
               image = c.image > 0 && c.imageType == type;
    const size_t at[] = {0, c.text, c.text + c.html, c.text + c.html + c.uris, c.text + c.html + c.uris + c.key};
    const int k = image ? 4 : key ? 3 : uris ? 2 : html ? 1 : 0;
    const off_t from = static_cast<off_t>(at[k]);
    const size_t n = image ? c.image : key ? c.key : uris ? c.uris : html ? c.html : c.text;
    ALOGI("hwc3-wayland: the desktop reads the world's clip as %s: %zu bytes", type, n);
    std::thread([c, from, n, out = std::move(out)] {
        pour(c.fd->get(), from, n, out.get());
    }).detach();
}
void sourceCancelled(void* data, wl_data_source* s) {   // another selection replaced it
    auto* st = static_cast<State*>(data);
    if (st->clipSource == s) {   // a program of the desktop made its selection: the broker takes it, also with the same text
        st->clipSource = nullptr;
        st->tell("clip lost");
    }
    st->clipSources.erase(s);
    wl_data_source_destroy(s);
}
void sourceDropPerformed(void*, wl_data_source*) {}
void sourceDropFinished(void*, wl_data_source*) {}
void sourceAction(void*, wl_data_source*, uint32_t) {}
const wl_data_source_listener kSource = {sourceTarget, sourceSend, sourceCancelled, sourceDropPerformed, sourceDropFinished,
                                         sourceAction};

// an app's drag carried on as the desktop's (State::dragOutOf): a program of the desktop reads its text, its links or its
// files' transfer key (a thread of its own, as the clip's)
void dragSourceSend(void* data, wl_data_source* s, const char* type, int32_t fd) {
    auto* st = static_cast<State*>(data);
    ::android::base::unique_fd out(fd);
    auto it = st->dragSources.find(s);
    if (it == st->dragSources.end()) return;
    if (it->second.mark == type) return;   // (it carries no data)
    const bool uris = !strcmp(type, "text/uri-list"), key = !strcmp(type, kFileTransfer);
    const State::DragOut d = it->second;
    const off_t from = key ? static_cast<off_t>(d.text + d.uris) : uris ? static_cast<off_t>(d.text) : 0;
    const size_t n = key ? d.key : uris ? d.uris : d.text;
    ALOGI("hwc3-wayland: the desktop reads an app's drag as %s: %zu bytes", type, n);
    std::thread([d, from, n, out = std::move(out)] {
        pour(d.fd->get(), from, n, out.get());
    }).detach();
}
void dragSourceEnd(State* st, wl_data_source* s, const char* how) {
    ALOGI("hwc3-wayland: an app's drag on the desktop %s", how);
    st->dragSources.erase(s);
    wl_data_source_destroy(s);
    st->dragIconGone();
    st->tell("drag gone");   // (its files' transfer ends with it)
}
void dragSourceCancelled(void* data, wl_data_source* s) { dragSourceEnd(static_cast<State*>(data), s, "ended: not taken"); }
void dragSourceDropPerformed(void*, wl_data_source*) { ALOGI("hwc3-wayland: an app's drag on the desktop dropped"); }
void dragSourceFinished(void* data, wl_data_source* s) { dragSourceEnd(static_cast<State*>(data), s, "taken"); }
const wl_data_source_listener kDragSource = {sourceTarget, dragSourceSend, dragSourceCancelled, dragSourceDropPerformed,
                                             dragSourceFinished, sourceAction};

void seatCapabilities(void* data, wl_seat* seat, uint32_t caps) {
    auto* st = static_cast<State*>(data);
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && st->pointer == nullptr) {
        st->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(st->pointer, &kPointer, st);
        st->takeGestures();
    }
    if ((caps & WL_SEAT_CAPABILITY_TOUCH) && st->touch == nullptr) st->takeTouch();
    if (!(caps & WL_SEAT_CAPABILITY_TOUCH) && st->touch != nullptr) {   // its points go with the source's touch screen
        wl_touch_release(st->touch);
        st->touch = nullptr;
        st->touches.clear();
        st->touchReport = st->heldTouch = false;
        st->seatTouch();
        ALOGI("hwc3-wayland: the seat has no touch");
    }
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && st->keyboard == nullptr) {
        st->keyboard = wl_seat_get_keyboard(seat);
        wl_keyboard_add_listener(st->keyboard, &kKeyboardL, st);
        st->seatFocus();   // from now on the keyboard's
    }
    // the seat lost its pointer or its keyboard (its last one went): the object is released, a new one is taken when the
    // seat has one again (wl_seat: a compositor need not send anything to the old one, Mutter does not)
    if (!(caps & WL_SEAT_CAPABILITY_POINTER) && st->pointer != nullptr) {   // as the pointer leaving the window
        if (st->two.on) st->fingersEnd("the seat lost its pointer");
        st->captureEnd("the seat lost its pointer", true);
        if (st->pinchGesture != nullptr) zwp_pointer_gesture_pinch_v1_destroy(st->pinchGesture);
        if (st->swipeGesture != nullptr) zwp_pointer_gesture_swipe_v1_destroy(st->swipeGesture);
        if (st->holdGesture != nullptr) zwp_pointer_gesture_hold_v1_destroy(st->holdGesture);
        st->pinchGesture = nullptr, st->swipeGesture = nullptr, st->holdGesture = nullptr;
        if (st->pointerTask != nullptr && st->band == 0) st->pointerOut();
        st->pointerTask = nullptr;
        st->band = 0;
        if (st->cursorShape != nullptr) wp_cursor_shape_device_v1_destroy(st->cursorShape);
        st->cursorShape = nullptr;
        wl_pointer_release(st->pointer);
        st->pointer = nullptr;
        ALOGI("hwc3-wayland: the seat has no pointer");
    }
    if (!(caps & WL_SEAT_CAPABILITY_KEYBOARD) && st->keyboard != nullptr) {   // the focus is the active window's until then,
                                                                              // as on a seat without a keyboard
        wl_keyboard_release(st->keyboard);
        st->keyboard = nullptr;
        {
            std::scoped_lock l(st->seatMu);
            st->keymapFd.reset();
            st->layoutGroup = 0;
        }
        st->seatKeymap();   // the source's keyboard goes
        st->keyboardTask = 0;
        st->keyboardFocus = false;
        st->seatFocus();
        ALOGI("hwc3-wayland: the seat has no keyboard");
    }
}
void seatName(void*, wl_seat*, const char*) {}
const wl_seat_listener kSeat = {seatCapabilities, seatName};

// ---- the desktop's text input (State::textInput)

std::string hexOf(const std::string& t) {
    if (t.empty()) return "-";
    static const char* kDigits = "0123456789abcdef";
    std::string h;
    h.reserve(t.size() * 2);
    for (char ch : t) {
        const auto c = static_cast<uint8_t>(ch);
        h += kDigits[c >> 4], h += kDigits[c & 15];
    }
    return h;
}
std::string fromHex(const std::string& h) {
    std::string t;
    if (h == "-") return t;
    for (size_t i = 0; i + 1 < h.size(); i += 2) t += static_cast<char>(std::stoi(h.substr(i, 2), nullptr, 16));
    return t;
}
void textEnter(void* data, zwp_text_input_v3*, wl_surface* s) {
    auto* st = static_cast<State*>(data);
    st->textSurface = s;
    st->textSync();
}
void textLeave(void* data, zwp_text_input_v3*, wl_surface*) {   // the compositor ignores the text input until the next enter
    auto* st = static_cast<State*>(data);
    st->textSurface = nullptr;
    if (st->textEnabled) ALOGI("hwc3-wayland: text input: the focus left Android's window");
    st->textEnabled = false;
    st->textComposing = false;
    st->textCommit.clear(), st->textPreedit.clear(), st->textBefore = st->textAfter = 0;
}
void textPreedit(void* data, zwp_text_input_v3*, const char* text, int32_t begin, int32_t end) {
    auto* st = static_cast<State*>(data);
    st->textPreedit = text != nullptr ? text : "";
    st->textBegin = begin, st->textEnd = end;
}
void textCommitString(void* data, zwp_text_input_v3*, const char* text) {
    static_cast<State*>(data)->textCommit = text != nullptr ? text : "";
}
void textDelete(void* data, zwp_text_input_v3*, uint32_t before, uint32_t after) {
    auto* st = static_cast<State*>(data);
    st->textBefore = before, st->textAfter = after;
}
void textDoneEvent(void* data, zwp_text_input_v3*, uint32_t serial) { static_cast<State*>(data)->textDone(serial); }
const zwp_text_input_v3_listener kTextInput = {textEnter, textLeave, textPreedit, textCommitString, textDelete, textDoneEvent};

// ---- outputs: the first one's current mode and scale give the display's size and its first refresh rate; every one's
// rate is the vsync period of a window on it when the compositor's feedback has none

void outputGeometry(void*, wl_output*, int32_t, int32_t, int32_t, int32_t, int32_t, const char*, const char*, int32_t) {}
void outputMode(void* data, wl_output*, uint32_t flags, int32_t width, int32_t height, int32_t mhz) {
    auto* o = static_cast<State::Output*>(data);
    if (flags & WL_OUTPUT_MODE_CURRENT) o->width = width, o->height = height, o->mhz = std::max(mhz, 0);
}
void outputDone(void* data, wl_output*) {
    auto* o = static_cast<State::Output*>(data);
    if (o->st->xdgOutputs == nullptr) o->st->outputDone(o);   // (with xdg-output: its done, after its logical size)
}
void outputScale(void* data, wl_output*, int32_t factor) { static_cast<State::Output*>(data)->scale = std::max(factor, 1); }
const wl_output_listener kOutput = {outputGeometry, outputMode, outputDone, outputScale};

void xdgOutputPosition(void*, zxdg_output_v1*, int32_t, int32_t) {}
void xdgOutputLogicalSize(void* data, zxdg_output_v1*, int32_t width, int32_t height) {
    auto* o = static_cast<State::Output*>(data);
    o->logicalWidth = width, o->logicalHeight = height;
}
void xdgOutputDone(void* data, zxdg_output_v1*) {
    auto* o = static_cast<State::Output*>(data);
    o->st->outputDone(o);
}
void xdgOutputName(void* data, zxdg_output_v1*, const char* name) {
    auto* o = static_cast<State::Output*>(data);
    o->st->outputNamed(o, name);
}
void xdgOutputDescription(void*, zxdg_output_v1*, const char*) {}
const zxdg_output_v1_listener kXdgOutput = {xdgOutputPosition, xdgOutputLogicalSize, xdgOutputDone, xdgOutputName,
                                            xdgOutputDescription};

// ---- presentation: the display's vsyncs on the grid of the output the window is shown on

int64_t periodOfMhz(int32_t mhz) { return mhz > 0 ? 1000000000000LL / mhz : 0; }

void presentationClockId(void* data, wp_presentation*, uint32_t clock) {
    static_cast<State*>(data)->presentationClock = clock;
}
const wp_presentation_listener kPresentation = {presentationClockId};

void feedbackSyncOutput(void* data, struct wp_presentation_feedback*, wl_output* output) {
    auto* st = static_cast<State*>(data);
    st->feedbackOutput = output ? static_cast<State::Output*>(wl_output_get_user_data(output)) : nullptr;
}
void feedbackPresented(void* data, struct wp_presentation_feedback* f, uint32_t secHi, uint32_t secLo, uint32_t nsec,
                       uint32_t refresh, uint32_t seqHi, uint32_t seqLo, uint32_t flags) {
    auto* st = static_cast<State*>(data);
    wp_presentation_feedback_destroy(f);
    int64_t shownAt = static_cast<int64_t>((static_cast<uint64_t>(secHi) << 32) | secLo) * 1000000000 + nsec;
    if (st->presentationClock != CLOCK_MONOTONIC) {   // the compositor's clock, mapped to Android's (CLOCK_MONOTONIC)
        timespec c;
        if (clock_gettime(static_cast<clockid_t>(st->presentationClock), &c) != 0) {
            std::scoped_lock l(st->mu);
            if (st->feedback == f) st->feedback = nullptr;
            return;
        }
        shownAt += nowNs() - (static_cast<int64_t>(c.tv_sec) * 1000000000 + c.tv_nsec);
    }
    const uint64_t seq = (static_cast<uint64_t>(seqHi) << 32) | seqLo;
    // the period: the compositor's refresh of the output; without one (0: unknown or variable), that output's mode
    const int64_t period = refresh > 0 ? refresh : st->feedbackOutput ? periodOfMhz(st->feedbackOutput->mhz) : 0;
    std::scoped_lock l(st->mu);
    if (st->feedback == f) st->feedback = nullptr;
    st->presented++;
    if (st->lastPresented != 0 && seq > st->lastSeq && shownAt > st->lastPresented)
        st->measured = (shownAt - st->lastPresented) / static_cast<int64_t>(seq - st->lastSeq);
    st->lastPresented = shownAt, st->lastSeq = seq;
    const int32_t displayPeriod = st->displayPeriod;
    if (period <= 0 || st->display == nullptr || displayPeriod <= 0) return;
    if (std::llabs(period - displayPeriod) > displayPeriod / 200) {
        // another rate than the display's mode (a window on another output, the output's mode changed): the display's
        // vsyncs stay as they are; changing the display's mode is not built
        if (st->offRate != period)
            ALOGW("hwc3-wayland: vsync: the window's output refreshes every %" PRId64 " ns, the display's mode every %d ns:"
                  " the display's vsyncs keep its mode", period, displayPeriod);
        st->offRate = period;
        return;
    }
    st->offRate = 0;
    // the grid: snapped to a presentation that is off by more than a quarter period, else moved an eighth of the way
    // (the times of one output are on its grid; a single late one does not move it)
    const int64_t off = st->phase == 0 ? period : (shownAt - st->phase) % period;
    const int64_t error = off > period / 2 ? off - period : off < -period / 2 ? off + period : off;
    if (st->phase == 0 || std::llabs(error) > period / 4) {
        st->phase = shownAt;
    } else {
        st->phase = shownAt - error + error / 8;
    }
    if (st->display->setVsyncTimeline(st->phase, period) == HWC3::Error::None) st->anchored++;
    if (st->anchored == 1)
        ALOGI("hwc3-wayland: vsync from the desktop: presentation clock %u, refresh %u ns (output mode %d mHz), flags 0x%x:"
              " the display's vsyncs every %" PRId64 " ns on the output's grid",
              st->presentationClock, refresh, st->feedbackOutput ? st->feedbackOutput->mhz : 0, flags, period);
    if (st->presented % 120 == 1) {   // with the output's mean period since the last line: the desktop's pace (tests: under load)
        const uint64_t over = st->meanFrom != 0 && seq > st->meanSeq ? seq - st->meanSeq : 0;   // 0: none since (another output)
        const int64_t mean = over > 0 ? (shownAt - st->meanFrom) / static_cast<int64_t>(over) : 0;
        ALOGI("hwc3-wayland: vsync: presented %" PRIu64 " (discarded %" PRIu64 "), anchored %" PRIu64 ", period %" PRId64
              " ns, measured %" PRId64 " ns, phase error %" PRId64 " ns, mean %" PRId64 " ns over %" PRIu64,
              st->presented, st->discarded, st->anchored, period, st->measured, error, mean, over);
        st->meanFrom = shownAt, st->meanSeq = seq;
    }
}
void feedbackDiscarded(void* data, struct wp_presentation_feedback* f) {
    auto* st = static_cast<State*>(data);
    wp_presentation_feedback_destroy(f);
    std::scoped_lock l(st->mu);
    if (st->feedback == f) st->feedback = nullptr;
    st->discarded++;
}
const wp_presentation_feedback_listener kFeedback = {feedbackSyncOutput, feedbackPresented, feedbackDiscarded};

// a frame of a watched window (Task::framesWatched): its own feedback, beside the one of the display's vsyncs
struct FrameFeedback {
    State* st;
    int32_t task;
    int64_t input;
};
void frameSyncOutput(void*, struct wp_presentation_feedback*, wl_output*) {}
void framePresented(void* data, struct wp_presentation_feedback* f, uint32_t secHi, uint32_t secLo, uint32_t nsec,
                    uint32_t, uint32_t, uint32_t, uint32_t) {
    std::unique_ptr<FrameFeedback> fb(static_cast<FrameFeedback*>(data));
    wp_presentation_feedback_destroy(f);
    int64_t shownAt = static_cast<int64_t>((static_cast<uint64_t>(secHi) << 32) | secLo) * 1000000000 + nsec;
    if (fb->st->presentationClock != CLOCK_MONOTONIC) {
        timespec c;
        if (clock_gettime(static_cast<clockid_t>(fb->st->presentationClock), &c) != 0) return;
        shownAt += nowNs() - (static_cast<int64_t>(c.tv_sec) * 1000000000 + c.tv_nsec);
    }
    fb->st->frameShown(fb->task, shownAt, fb->input);
}
void frameDiscarded(void* data, struct wp_presentation_feedback* f) {
    std::unique_ptr<FrameFeedback> fb(static_cast<FrameFeedback*>(data));
    wp_presentation_feedback_destroy(f);
    fb->st->frameShown(fb->task, -1, 0);
}
const wp_presentation_feedback_listener kFrameFeedback = {frameSyncOutput, framePresented, frameDiscarded};


// ---- the dma-buf formats the compositor takes (zwp_linux_dmabuf_v1 version 3: told at the bind)

void dmabufFormat(void*, zwp_linux_dmabuf_v1*, uint32_t) {}
void dmabufModifier(void* data, zwp_linux_dmabuf_v1*, uint32_t format, uint32_t hi, uint32_t lo) {
    static_cast<State*>(data)->formats.emplace(format, (static_cast<uint64_t>(hi) << 32) | lo);
}
const zwp_linux_dmabuf_v1_listener kDmabuf = {dmabufFormat, dmabufModifier};

// ---- the formats it takes in shared memory (wl_shm; its two first codes are not DRM's)

void shmFormat(void* data, wl_shm*, uint32_t format) {
    static_cast<State*>(data)->shmFormats.insert(format == WL_SHM_FORMAT_ARGB8888   ? DRM_FORMAT_ARGB8888
                                                 : format == WL_SHM_FORMAT_XRGB8888 ? DRM_FORMAT_XRGB8888
                                                                                    : format);
}
const wl_shm_listener kShm = {shmFormat};

// ---- color-representation-v1: the matrix coefficients and ranges the compositor takes for YCbCr buffers (at the bind)

void colorAlphaMode(void*, wp_color_representation_manager_v1*, uint32_t) {}
void colorCoefficients(void* data, wp_color_representation_manager_v1*, uint32_t coefficients, uint32_t range) {
    static_cast<State*>(data)->ycbcrTaken.insert({coefficients, range});
}
void colorDone(void*, wp_color_representation_manager_v1*) {}
const wp_color_representation_manager_v1_listener kColorReps = {colorAlphaMode, colorCoefficients, colorDone};

// ---- registry

void global(void* data, wl_registry* r, uint32_t name, const char* iface, uint32_t version) {
    auto* st = static_cast<State*>(data);
    auto bind = [&](const wl_interface* i, uint32_t v) { return wl_registry_bind(r, name, i, std::min(version, v)); };
    if (!strncmp(iface, "org_kde_", 8)) st->kwin = true;
    if (!strcmp(iface, wl_compositor_interface.name)) {
        st->compositor = static_cast<wl_compositor*>(bind(&wl_compositor_interface, 4));
    } else if (!strcmp(iface, xdg_wm_base_interface.name)) {
        st->wm = static_cast<xdg_wm_base*>(bind(&xdg_wm_base_interface, 6));
        xdg_wm_base_add_listener(st->wm, &kWm, st);
    } else if (!strcmp(iface, wp_viewporter_interface.name)) {
        st->viewporter = static_cast<wp_viewporter*>(bind(&wp_viewporter_interface, 1));
    } else if (!strcmp(iface, zwp_linux_dmabuf_v1_interface.name)) {
        st->dmabuf = static_cast<zwp_linux_dmabuf_v1*>(bind(&zwp_linux_dmabuf_v1_interface, 3));
        zwp_linux_dmabuf_v1_add_listener(st->dmabuf, &kDmabuf, st);
    } else if (!strcmp(iface, wl_subcompositor_interface.name)) {
        st->subcompositor = static_cast<wl_subcompositor*>(bind(&wl_subcompositor_interface, 1));
    } else if (!strcmp(iface, wl_shm_interface.name)) {
        st->shm = static_cast<wl_shm*>(bind(&wl_shm_interface, 1));
        wl_shm_add_listener(st->shm, &kShm, st);
    } else if (!strcmp(iface, zxdg_decoration_manager_v1_interface.name)) {
        st->decorations = static_cast<zxdg_decoration_manager_v1*>(bind(&zxdg_decoration_manager_v1_interface, 1));
    } else if (!strcmp(iface, xdg_activation_v1_interface.name)) {
        st->activation = static_cast<xdg_activation_v1*>(bind(&xdg_activation_v1_interface, 1));
    } else if (!strcmp(iface, zxdg_exporter_v2_interface.name)) {
        st->exporter = static_cast<zxdg_exporter_v2*>(bind(&zxdg_exporter_v2_interface, 1));
    } else if (!strcmp(iface, zwlr_layer_shell_v1_interface.name)) {
        st->layerShell = static_cast<zwlr_layer_shell_v1*>(bind(&zwlr_layer_shell_v1_interface, 4));
    } else if (!strcmp(iface, xdg_session_manager_v1_interface.name)) {
        st->sessionManager = static_cast<xdg_session_manager_v1*>(bind(&xdg_session_manager_v1_interface, 1));
    } else if (!strcmp(iface, xdg_toplevel_icon_manager_v1_interface.name)) {
        st->icons = static_cast<xdg_toplevel_icon_manager_v1*>(bind(&xdg_toplevel_icon_manager_v1_interface, 1));
    } else if (!strcmp(iface, wp_color_representation_manager_v1_interface.name)) {
        st->colorReps = static_cast<wp_color_representation_manager_v1*>(bind(&wp_color_representation_manager_v1_interface, 1));
        wp_color_representation_manager_v1_add_listener(st->colorReps, &kColorReps, st);
    } else if (!strcmp(iface, wp_alpha_modifier_v1_interface.name)) {
        st->alphaModifier = static_cast<wp_alpha_modifier_v1*>(bind(&wp_alpha_modifier_v1_interface, 1));
    } else if (!strcmp(iface, wp_presentation_interface.name)) {
        st->presentation = static_cast<wp_presentation*>(bind(&wp_presentation_interface, 1));
        wp_presentation_add_listener(st->presentation, &kPresentation, st);
    } else if (!strcmp(iface, zxdg_output_manager_v1_interface.name)) {
        st->xdgOutputs = static_cast<zxdg_output_manager_v1*>(bind(&zxdg_output_manager_v1_interface, 2));
    } else if (!strcmp(iface, wl_output_interface.name)) {
        auto o = std::make_unique<State::Output>();
        o->st = st;
        o->global = name;
        o->wl = static_cast<wl_output*>(bind(&wl_output_interface, 2));
        wl_output_add_listener(o->wl, &kOutput, o.get());
        if (st->outputsKnown && st->xdgOutputs != nullptr) {   // plugged in later (init does this for those it found)
            o->xdg = zxdg_output_manager_v1_get_xdg_output(st->xdgOutputs, o->wl);
            zxdg_output_v1_add_listener(o->xdg, &kXdgOutput, o.get());
        }
        st->outputs.push_back(std::move(o));
    } else if (!strcmp(iface, wp_cursor_shape_manager_v1_interface.name)) {
        st->cursorShapes = static_cast<wp_cursor_shape_manager_v1*>(bind(&wp_cursor_shape_manager_v1_interface, 1));
    } else if (!strcmp(iface, zwp_text_input_manager_v3_interface.name)) {
        st->textInputs = static_cast<zwp_text_input_manager_v3*>(bind(&zwp_text_input_manager_v3_interface, 1));
    } else if (!strcmp(iface, wl_data_device_manager_interface.name)) {
        st->dataDevices = static_cast<wl_data_device_manager*>(bind(&wl_data_device_manager_interface, 3));
    } else if (!strcmp(iface, zwp_pointer_gestures_v1_interface.name)) {
        st->pointerGestures = static_cast<zwp_pointer_gestures_v1*>(bind(&zwp_pointer_gestures_v1_interface, 3));   // 3: hold
        st->takeGestures();
    } else if (!strcmp(iface, zwp_pointer_constraints_v1_interface.name)) {
        st->pointerConstraints = static_cast<zwp_pointer_constraints_v1*>(bind(&zwp_pointer_constraints_v1_interface, 1));
    } else if (!strcmp(iface, zwp_relative_pointer_manager_v1_interface.name)) {
        st->relativePointers = static_cast<zwp_relative_pointer_manager_v1*>(bind(&zwp_relative_pointer_manager_v1_interface, 1));
    } else if (!strcmp(iface, wl_seat_interface.name) && st->seat == nullptr) {
        st->seat = static_cast<wl_seat*>(bind(&wl_seat_interface, 8));   // 8: axis_value120
        wl_seat_add_listener(st->seat, &kSeat, st);
    }
}
void globalRemove(void* data, wl_registry*, uint32_t name) { static_cast<State*>(data)->outputGone(name); }
const wl_registry_listener kRegistry = {global, globalRemove};

// a token the bridge asked for (askToken): task id's window is activated with it, if it is still there
struct TokenFor {
    State* st;
    int32_t id, by;   // by -1: for the desktop's attention only (attention)
};
void activationDone(void* data, xdg_activation_token_v1* token, const char* value) {
    std::unique_ptr<TokenFor> f(static_cast<TokenFor*>(data));
    xdg_activation_token_v1_destroy(token);
    std::scoped_lock l(f->st->mu);
    if (f->id == 0) { f->st->tell("token %d %s", f->by, value); return; }
    if (f->by == -1) {
        auto t = f->st->tasks.find(f->id);
        if (t != f->st->tasks.end() && t->second->toplevel != nullptr)
            xdg_activation_v1_activate(f->st->activation, value, t->second->surface);
        return;
    }
    auto a = f->st->asked.find(f->id);
    if (a == f->st->asked.end() || !a->second.token.empty()) return;   // the task is gone, or the launcher's token came
    a->second.token = value;
    auto it = f->st->tasks.find(f->id);
    if (it != f->st->tasks.end() && it->second->configured) f->st->activateWith(it->second.get());
}
const xdg_activation_token_v1_listener kActivationToken = {activationDone};

void exportedHandle(void* data, zxdg_exported_v2*, const char* handle) {
    auto* t = static_cast<State::Task*>(data);
    std::scoped_lock l(t->st->mu);
    t->exportHandle = handle;
    t->st->exportAsked.erase(t->id);
    t->st->tell("exported %d %s", t->id, handle);
}
const zxdg_exported_v2_listener kExported = {exportedHandle};

}  // namespace

int32_t State::Task::inset() const { return framed && !maximized && !fullscreen && !tiled ? kMargin : 0; }

// the edges of the band around a window that decorates itself at (x, y) of its surface (logical), 0 on the window or
// beyond the band; within the corners' reach (band and radius) of an edge also the neighbouring one, as GTK
uint32_t State::bandEdges(const Task* t, double x, double y) const {
    if (t->margin == 0) return 0;
    const double lw = logical(t->w), lh = logical(t->h), c = kBand + kCornerRadius;
    x -= t->margin, y -= t->margin;
    if (x < -kBand || y < -kBand || x >= lw + kBand || y >= lh + kBand) return 0;
    uint32_t e = 0;
    if (y < 0) e |= XDG_TOPLEVEL_RESIZE_EDGE_TOP; else if (y >= lh) e |= XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM;
    if (x < 0) e |= XDG_TOPLEVEL_RESIZE_EDGE_LEFT; else if (x >= lw) e |= XDG_TOPLEVEL_RESIZE_EDGE_RIGHT;
    if (e == XDG_TOPLEVEL_RESIZE_EDGE_TOP || e == XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM) {
        if (x < c) e |= XDG_TOPLEVEL_RESIZE_EDGE_LEFT; else if (x >= lw - c) e |= XDG_TOPLEVEL_RESIZE_EDGE_RIGHT;
    } else if (e == XDG_TOPLEVEL_RESIZE_EDGE_LEFT || e == XDG_TOPLEVEL_RESIZE_EDGE_RIGHT) {
        if (y < c) e |= XDG_TOPLEVEL_RESIZE_EDGE_TOP; else if (y >= lh - c) e |= XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM;
    }
    return e;
}

// The pointer's look (enterSerial's): a shape of the desktop's theme (cursor-shape-v1), or none. A compositor without
// cursor-shape-v1 keeps the pointer it shows (a named limit: the bridge draws no pointer images of its own)
void State::showPointer(int32_t shape) {
    if (pointer == nullptr) return;
    if (shape < 0 || shape >= kShapes) shape = WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
    if (shape == kPointerHidden) {
        wl_pointer_set_cursor(pointer, enterSerial, nullptr, 0, 0);
    } else if (cursorShapes != nullptr) {
        if (cursorShape == nullptr) cursorShape = wp_cursor_shape_manager_v1_get_pointer(cursorShapes, pointer);
        wp_cursor_shape_device_v1_set_shape(cursorShape, enterSerial, static_cast<uint32_t>(shape));
    }
    ALOGI("hwc3-wayland: pointer %s on task %d%s", kShapeNames[shape], pointerTask != nullptr ? pointerTask->id : 0,
          cursorShapes == nullptr && shape != kPointerHidden ? " (no cursor-shape-v1: the compositor's)" : "");
}

// an app's own pointer (PointerIcon.create): its bitmap on the pointer's surface, display pixels at the desktop's scale, as a
// desktop program's own pointer
void State::showOwnBitmap(int32_t fd, const WirePointer& w) {
    struct stat st{};
    const int64_t size = int64_t{w.width} * w.height * 4;
    // it lies over the whole desktop: no larger than browsers let a page's be, its hot spot on it
    constexpr int32_t kLargest = 128;   // logical
    const double s = viewporter != nullptr ? scale : 1.0;
    const bool fits = w.width / s <= kLargest && w.height / s <= kLargest && w.hotX >= 0 && w.hotY >= 0 && w.hotX <= w.width && w.hotY <= w.height;
    // the compositor maps the pool writable: a memfd sealed against writing would end the connection (a protocol error)
    const int32_t seals = fd >= 0 ? fcntl(fd, F_GET_SEALS) : -1;
    if (fd < 0 || w.width <= 0 || w.height <= 0 || !fits || fstat(fd, &st) != 0 || st.st_size < size ||
        (seals > 0 && (seals & F_SEAL_WRITE) != 0)) {
        ALOGE("hwc3-wayland: an app's pointer %dx%d too large or without its pixels: the default", w.width, w.height);
        showPointer(WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
        return;
    }
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd, static_cast<int32_t>(size));
    wl_buffer* b = wl_shm_pool_create_buffer(pool, 0, w.width, w.height, w.width * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    if (cursorSurface == nullptr) {
        cursorSurface = wl_compositor_create_surface(compositor);
        if (viewporter != nullptr) cursorViewport = wp_viewporter_get_viewport(viewporter, cursorSurface);
    }
    wl_surface_attach(cursorSurface, b, 0, 0);
    if (cursorViewport != nullptr) wp_viewport_set_destination(cursorViewport, logical(w.width), logical(w.height));
    wl_surface_damage_buffer(cursorSurface, 0, 0, w.width, w.height);
    wl_surface_commit(cursorSurface);
    wl_pointer_set_cursor(pointer, enterSerial, cursorSurface, static_cast<int32_t>(std::lround(w.hotX / s)),
                          static_cast<int32_t>(std::lround(w.hotY / s)));
    if (cursorBuffer != nullptr) wl_buffer_destroy(cursorBuffer);
    cursorBuffer = b;
    ALOGI("hwc3-wayland: pointer own bitmap %dx%d hot spot %d,%d on task %d", w.width, w.height, w.hotX, w.hotY,
          pointerTask != nullptr ? pointerTask->id : 0);
}

// the icon Android's window under the pointer chose (EventHubSource): shown while the pointer hovers over a window of a task
// (not on its band, not as a finger, where the window's own look holds)
void State::pointerFromAndroid() {
    WirePointer w{};
    iovec v{.iov_base = &w, .iov_len = sizeof(w)};
    alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int32_t))] = {};
    msghdr m{};
    m.msg_iov = &v;
    m.msg_iovlen = 1;
    m.msg_control = control;
    m.msg_controllen = sizeof(control);
    const ssize_t n = recvmsg(inputFd, &m, MSG_CMSG_CLOEXEC | MSG_DONTWAIT);
    ::android::base::unique_fd pixels;
    for (cmsghdr* c = n >= 0 ? CMSG_FIRSTHDR(&m) : nullptr; c != nullptr; c = CMSG_NXTHDR(&m, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        int32_t fd;
        memcpy(&fd, CMSG_DATA(c), sizeof(fd));
        pixels.reset(fd);
    }
    if (n == 0) {   // the EventHub source went: connected again later
        close(inputFd);
        inputFd = -1;
        return;
    }
    if (n == static_cast<ssize_t>(sizeof(w)) && w.shape == kPointerCapture) {
        capture(w.width != 0);
        return;
    }
    if (n != static_cast<ssize_t>(sizeof(w)) || pointerTask == nullptr || band != 0) return;
    if (fingerOn && w.shape == kPointerHidden) return;   // (AOSP hides a mouse's pointer at a touch; here the pointer is the finger)
    if (w.shape == kPointerOwnBitmap) {
        showOwnBitmap(pixels.get(), w);
    } else {
        showPointer(w.shape);
    }
}

// the pointer comes over the task's window (it hovers there) or leaves it (a drag ends where it left; a finger's touch is cancelled)
void State::pointerIn() {
    if (coveredAt(pointerTask, px, py)) return;
    touchAt();
    input(kTouch, EV_KEY, BTN_TOOL_MOUSE, 1);
    sync(kTouch);
    hovering = true;
}
void State::pointerOut() {
    if (fingerOn) fingerCancel();
    if (hovering || buttons != 0) mouseOut();
}
// the mouse tool leaves, its buttons held are let go (not the finger's)
void State::mouseOut() {
    const uint32_t finger = fingerOn ? kLeft : 0;
    for (uint32_t i = 0; i < 32; i++)
        if (buttons & ~finger & (1u << i)) input(kTouch, EV_KEY, static_cast<int32_t>(BTN_MOUSE + i), 0);
    buttons &= finger;
    if (hovering) input(kTouch, EV_KEY, BTN_TOOL_MOUSE, 0);
    hovering = false;
    sync(kTouch);
}
// the left button's finger: down at the pointer or moved there, up, or cancelled (a palm, as touchCancel)
void State::fingerPut() {
    input(kGestures, EV_ABS, ABS_MT_SLOT, 0);
    if (!fingerOn) {
        two.trackingId = (two.trackingId + 2) & 0xfffe;
        input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, two.trackingId);
        contactPut(kGestures, nowNs(), contact(), contact());
    }
    pointerAt(kGestures, ABS_MT_POSITION_X, ABS_MT_POSITION_Y);
    sync(kGestures);
    fingerOn = true;
    buttons |= kLeft;
}
void State::fingerUp() {
    input(kGestures, EV_ABS, ABS_MT_SLOT, 0);
    input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, -1);
    sync(kGestures);
    fingerOn = false;
    buttons &= ~kLeft;
}
void State::fingerCancel() {
    input(kGestures, EV_ABS, ABS_MT_SLOT, 0);
    input(kGestures, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolPalm);
    sync(kGestures);
    input(kGestures, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolFinger);
    ALOGI("hwc3-wayland: pointer touch cancelled on task %d", pressWindow);
    fingerUp();
}

// ---- touch gestures (State::two): two fingers of the EventHub source's gesture touch screen around the pointer

// how far the fingers may be from cx, cy at angle a on the window of two.task: both stay inside it (display pixels; <= 0:
// the centre is not on it)
double State::fingersRoom(double cx, double cy, double a) {
    std::scoped_lock l(mu);
    auto it = tasks.find(two.task);
    if (it == tasks.end()) return 0;
    const Task* t = it->second.get();
    const double rx = std::min(cx - t->x, t->x + t->w - 1 - cx), ry = std::min(cy - t->y, t->y + t->h - 1 - cy);
    if (rx <= 0 || ry <= 0) return 0;
    const double c = std::fabs(std::cos(a)), s = std::fabs(std::sin(a));
    return std::min(c > 1e-6 ? rx / c : 1e9, s > 1e-6 ? ry / s : 1e9);
}
double State::pixelsPerDp(int32_t id) const {
    auto it = densities.find(id);
    return it != densities.end() ? it->second / 160.0 : scale;
}
// the least radius AOSP's detector scales at in the window of two.task (and a pixel for rounding)
double State::fingersLow() {
    std::scoped_lock l(mu);
    auto it = tasks.find(two.task);
    const bool large = it != tasks.end() && std::min(it->second->w, it->second->h) / pixelsPerDp(two.task) >= kLargeSwDp;
    return (large ? kMinSpanLargeMm : kMinSpanMm) / 25.4 * displayDpi() / 2 + 1;
}
// both fingers r from the centre of two.at: down (new tracking ids) or moved there; aside: both this many units to the right
void State::fingersPut(double r, int32_t aside) {
    const bool fresh = !two.down;
    on(kGestures, two.task);
    if (fresh) two.trackingId = (two.trackingId + 2) & 0xfffe;
    for (int32_t i = 0; i < 2; i++) {
        const double sign = i == 0 ? -1 : 1;
        const double x = two.at.cx + sign * r * std::cos(two.at.a), y = two.at.cy + sign * r * std::sin(two.at.a);
        input(kGestures, EV_ABS, ABS_MT_SLOT, i);
        if (fresh) input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, two.trackingId + i);
        if (fresh) contactPut(kGestures, nowNs(), contact(), contact());
        input(kGestures, EV_ABS, ABS_MT_POSITION_X, static_cast<int32_t>(std::lround(x * touchWidth / displayWidth)) + aside);
        input(kGestures, EV_ABS, ABS_MT_POSITION_Y, static_cast<int32_t>(std::lround(y * touchHeight / displayHeight)));
    }
    sync(kGestures);
    two.down = true;
    two.r = r;
    if (fresh)
        ALOGI("hwc3-wayland: two fingers down on task %d around %.0f,%.0f, %.0f apart at %.1f degrees", two.task, two.at.cx,
              two.at.cy, 2 * r, two.at.a * 180 / M_PI);
}
void State::fingersLift() {
    for (int32_t i = 0; i < 2; i++) {
        input(kGestures, EV_ABS, ABS_MT_SLOT, i);
        input(kGestures, EV_ABS, ABS_MT_TRACKING_ID, -1);
    }
    sync(kGestures);
    two.down = two.started = false;
    two.settle = 0;
    ALOGI("hwc3-wayland: two fingers up on task %d", two.task);
}
// the gesture is at cx, cy now, zoomed and turned (radians) by this since its begin
void State::fingersTo(double cx, double cy, double zoom, double turn) {
    two.to = {.cx = cx, .cy = cy, .zoom = zoom, .a = two.slant + turn};
    two.pending = true;
    fingersStep(nowNs());
}
// the next event of the fingers on their way to two.to: down, at the stroke's start (past the slop), then the gesture's places;
// where they would leave the window or come closer than AOSP scales they lift there and a new stroke goes on
void State::fingersStep(int64_t now) {
    if (!two.on || now < two.next) return;
    const double room = fingersRoom(two.to.cx, two.to.cy, two.to.a);
    if (room < 1) {
        fingersEnd("the centre is off the window");
        return;
    }
    double dp;
    {
        std::scoped_lock l(mu);
        dp = pixelsPerDp(two.task);
    }
    const double low = std::min(fingersLow(), room), slop = kSpanSlopDp * dp / 2 + 1;
    const bool tight = room < low + 2 * slop;   // no room to scale in: one stroke, as far as it goes
    const double shown = two.at.zoom;
    two.at = two.to;
    if (!two.down) {
        two.at.zoom = shown;
        two.start = two.way > 0 ? low : two.way < 0 ? std::max(room - slop, low) : std::sqrt(low * room);
        two.scaleOf = two.start / shown;
        fingersPut(std::clamp(two.start - two.way * slop, 1.0, std::max(room, 1.0)));
        two.started = two.way == 0;
        two.next = now + kTickNs;
        return;
    }
    if (!two.started) {   // two ticks: a frame of the app's has this one last, its detector begins here
        two.at.zoom = shown;
        fingersPut(two.start);
        two.started = true;
        two.next = now + 2 * kTickNs;
        return;
    }
    const double r = two.to.zoom * two.scaleOf, there = std::clamp(r, low, room);
    if (!tight && std::fabs(r - there) > 0.5) {   // lift at the limit, a new stroke goes on from there
        two.way = std::fabs(std::log(two.to.zoom / shown)) < 1e-3 ? 0 : r > there ? 1 : -1;
        two.at.zoom = two.way == 0 ? shown : there / two.scaleOf;
        if (two.way != 0) fingersPut(there);
        fingersLift();
        two.next = now + kTickNs;
        return;
    }
    fingersPut(there);
    two.pending = false;
    two.settle = now + 2 * kTickNs;   // (a gesture's next event comes before)
}
void State::fingersTick(int64_t now) {
    if (!two.on) return;
    if (!two.started || two.pending) {
        fingersStep(now);
    } else if (two.settle != 0 && now >= two.settle) {
        // one unit towards the middle, as far apart: AOSP's InputConsumer keeps its resampled place while a finger's stays the same
        fingersPut(two.r, two.at.cx < displayWidth / 2.0 ? 1 : -1);
        two.settle = 0;
    } else if (two.settle == 0 && two.ending != nullptr) {
        fingersEnd(two.ending);
    }
}
// a gesture begins at cx, cy: its zoom goes in (way 1), out (-1) or it turns (0). The fingers lie side by side; where the
// window is too narrow for that they slant as much as they need
void State::fingersStart(double cx, double cy, int32_t way) {
    if (two.on) fingersEnd("another gesture");
    if (hovering) pointerOut();   // the mouse tool leaves (AOSP's touchpad pinch too: hover exit first)
    two = Fingers{.on = true, .task = pointerTask->id, .way = way, .trackingId = two.trackingId};
    const double rx = fingersRoom(cx, cy, 0), ry = fingersRoom(cx, cy, M_PI / 2);
    two.slant = std::min(std::acos(std::min(1.0, rx / (kStrokeRoom * fingersLow()))), std::atan2(ry, rx));
    fingersTo(cx, cy, 1, 0);
}
void State::fingersEnd(const char* why) {
    if (!two.on) return;
    if (two.down) fingersLift();
    ALOGI("hwc3-wayland: the two fingers' gesture on task %d ended: %s", two.task, why);
    const int32_t task = two.task;
    two.on = false;
    wheelGesture.on = false;
    padPinch = false;
    if (pointerTask != nullptr && pointerTask->id == task && band == 0 && !coveredAt(pointerTask, px, py)) pointerIn();
}
// Ctrl (+ Shift) + wheel over a window whose app takes the shortcuts: a pinch (a turn) of two fingers around the pointer
// (wheel down: zoom out, turn clockwise); true: the wheel's motion is the fingers'
bool State::wheelShortcut(int32_t v120) {
    if (pointerTask == nullptr || noShortcuts.count(pointerTask->id) != 0 || buttons != 0 || padPinch) return false;
    if (!(modifiers & kModControl) || (modifiers & (kModAlt | kModSuper))) return false;
    const bool turn = (modifiers & kModShift) != 0;
    const int64_t now = nowNs();
    if (wheelGesture.on && wheelGesture.turn != turn) fingersEnd("the other shortcut");
    if (!wheelGesture.on) {
        const double cx = pointerTask->x + (px - pointerTask->margin) * scale, cy = pointerTask->y + (py - pointerTask->margin) * scale;
        // the stroke starts where it has most room: a zoom in close, a zoom out apart, a turn halfway
        fingersStart(cx, cy, turn ? 0 : v120 < 0 ? 1 : -1);
        if (!two.on) return true;
        wheelGesture = WheelGesture{.on = true, .turn = turn};
        ALOGI("hwc3-wayland: Ctrl%s + wheel on task %d: two fingers %s", turn ? " + Shift" : "", two.task,
              turn ? "turn" : "pinch");
    }
    const double detents = v120 / 120.0;
    if (turn) wheelGesture.angleWanted += detents * kTurnDetent; else wheelGesture.logWanted -= detents * std::log(kZoomDetent);
    wheelGesture.ticksLeft = kWheelTicks;
    wheelGesture.nextTick = now;
    wheelGesture.last = now;
    ALOGI("hwc3-wayland: wheel %d (1/120) on task %d: %s now %.4f", -v120, two.task, turn ? "angle" : "zoom",
          turn ? wheelGesture.angleWanted * 180 / M_PI : std::exp(wheelGesture.logWanted));
    wheelTick(now);
    return true;
}
void State::wheelTick(int64_t now) {
    WheelGesture& g = wheelGesture;
    if (!g.on || fingersBusy(now)) return;
    if (g.ticksLeft > 0 && now >= g.nextTick) {
        g.logAt += (g.logWanted - g.logAt) / g.ticksLeft;
        g.angleAt += (g.angleWanted - g.angleAt) / g.ticksLeft;
        g.ticksLeft--;
        g.nextTick = now + kTickNs;
        fingersTo(two.to.cx, two.to.cy, std::exp(g.logAt), g.angleAt);
        return;
    }
    if (g.ticksLeft == 0 && now - g.last >= kWheelEndNs) fingersEnd("the wheel rested");
}
// how long the loop may wait (ns): until the fingers' next step, the wheel's gesture's next tick or its end, else 100 ms
int64_t State::wheelTimeout(int64_t now) const {
    const WheelGesture& g = wheelGesture;
    if (fingersBusy(now)) return std::clamp<int64_t>(two.next - now, 1000000, 100000000);
    if (two.on && two.settle != 0) return std::clamp<int64_t>(two.settle - now, 1000000, 100000000);
    if (two.on && two.ending != nullptr) return 1000000;
    if (!g.on) return 100000000;
    const int64_t at = g.ticksLeft > 0 ? g.nextTick : g.last + kWheelEndNs;
    return std::clamp<int64_t>(at - now, 1000000, 100000000);
}

namespace {
// a touchpad's gestures (zwp_pointer_gestures_v1). Pinch: two fingers around the pointer, apart as the touchpad's scale
// says, turned by its rotation, their centre moved by its dx, dy (logical pixels)
void pinchBegin(void* data, zwp_pointer_gesture_pinch_v1*, uint32_t, uint32_t, wl_surface* s, uint32_t fingers) {
    auto* st = static_cast<State*>(data);
    if (st->two.on) st->fingersEnd("a touchpad's pinch");
    State::Task* t = st->pointerTask;
    if (t == nullptr || t->surface != s || st->band != 0 || st->buttons != 0 || t->covered()) {
        ALOGI("hwc3-wayland: touchpad pinch of %u fingers not on a window of Android's", fingers);
        return;
    }
    st->padX = t->x + (st->px - t->margin) * st->scale, st->padY = t->y + (st->py - t->margin) * st->scale;
    st->padDx = st->padDy = st->padTurn = 0;
    st->padTask = t->id;
    st->padPinch = true;
    ALOGI("hwc3-wayland: touchpad pinch of %u fingers on task %d", fingers, t->id);
}
void pinchUpdate(void* data, zwp_pointer_gesture_pinch_v1*, uint32_t, wl_fixed_t dx, wl_fixed_t dy, wl_fixed_t scale,
                 wl_fixed_t rotation) {
    auto* st = static_cast<State*>(data);
    if (!st->padPinch) return;
    st->padDx += wl_fixed_to_double(dx), st->padDy += wl_fixed_to_double(dy);
    const double z = wl_fixed_to_double(scale), turn = wl_fixed_to_double(rotation) * M_PI / 180;
    ALOGI("hwc3-wayland: touchpad pinch scale %.4f rotation %+.2f moved %+.1f,%+.1f", z, wl_fixed_to_double(rotation),
          st->padDx, st->padDy);
    st->padTurn += turn;
    const double cx = st->padX + st->padDx * st->scale, cy = st->padY + st->padDy * st->scale;
    if (!st->two.on) {
        if (st->pointerTask == nullptr || st->pointerTask->id != st->padTask || st->buttons != 0) {
            st->padPinch = false;
            return;
        }
        const bool zooms = std::fabs(z - 1) >= 0.01;
        if (!zooms && std::fabs(st->padTurn) < M_PI / 180) return;
        st->fingersStart(cx, cy, !zooms ? 0 : z > 1 ? 1 : -1);
        if (!st->two.on) return;
    }
    st->fingersTo(cx, cy, z, st->padTurn);
}
void pinchEnd(void* data, zwp_pointer_gesture_pinch_v1*, uint32_t, uint32_t, int32_t cancelled) {
    auto* st = static_cast<State*>(data);
    if (!st->padPinch) return;
    st->padPinch = false;
    if (cancelled) st->fingersEnd("the touchpad's pinch cancelled"); else st->two.ending = "the touchpad's pinch ended";
}
const zwp_pointer_gesture_pinch_v1_listener kPinch = {pinchBegin, pinchUpdate, pinchEnd};
// swipe and hold: nothing of them reaches an app (State::pointerGestures)
void swipeBegin(void* data, zwp_pointer_gesture_swipe_v1*, uint32_t, uint32_t, wl_surface*, uint32_t fingers) {
    auto* st = static_cast<State*>(data);
    ALOGI("hwc3-wayland: touchpad swipe of %u fingers on task %d: no app's (AOSP gives it to the system's navigation)", fingers,
          st->pointerTask != nullptr ? st->pointerTask->id : 0);
}
void swipeUpdate(void*, zwp_pointer_gesture_swipe_v1*, uint32_t, wl_fixed_t, wl_fixed_t) {}
void swipeEnd(void*, zwp_pointer_gesture_swipe_v1*, uint32_t, uint32_t, int32_t cancelled) {
    ALOGI("hwc3-wayland: touchpad swipe %s", cancelled ? "cancelled" : "ended");
}
const zwp_pointer_gesture_swipe_v1_listener kSwipe = {swipeBegin, swipeUpdate, swipeEnd};
void holdBegin(void* data, zwp_pointer_gesture_hold_v1*, uint32_t, uint32_t, wl_surface*, uint32_t fingers) {
    auto* st = static_cast<State*>(data);
    ALOGI("hwc3-wayland: touchpad hold of %u fingers on task %d: no app's (AOSP: it stops a touchpad scroll's fling, the"
          " wheel here does not fling)", fingers, st->pointerTask != nullptr ? st->pointerTask->id : 0);
}
void holdEnd(void*, zwp_pointer_gesture_hold_v1*, uint32_t, uint32_t, int32_t cancelled) {
    ALOGI("hwc3-wayland: touchpad hold %s", cancelled ? "cancelled" : "ended");
}
const zwp_pointer_gesture_hold_v1_listener kHold = {holdBegin, holdEnd};
}  // namespace
// the gestures of the seat's pointer, once both are there (the compositor's global and the pointer, in either order)
void State::takeGestures() {
    if (pointerGestures == nullptr || pointer == nullptr || pinchGesture != nullptr) return;
    pinchGesture = zwp_pointer_gestures_v1_get_pinch_gesture(pointerGestures, pointer);
    zwp_pointer_gesture_pinch_v1_add_listener(pinchGesture, &kPinch, this);
    swipeGesture = zwp_pointer_gestures_v1_get_swipe_gesture(pointerGestures, pointer);
    zwp_pointer_gesture_swipe_v1_add_listener(swipeGesture, &kSwipe, this);
    if (zwp_pointer_gestures_v1_get_version(pointerGestures) >= ZWP_POINTER_GESTURES_V1_GET_HOLD_GESTURE_SINCE_VERSION) {
        holdGesture = zwp_pointer_gestures_v1_get_hold_gesture(pointerGestures, pointer);
        zwp_pointer_gesture_hold_v1_add_listener(holdGesture, &kHold, this);
    }
    ALOGI("hwc3-wayland: the pointer's gestures (zwp_pointer_gestures_v1 %u): pinch, swipe%s",
          zwp_pointer_gestures_v1_get_version(pointerGestures), holdGesture != nullptr ? ", hold" : "");
}

// ---- the desktop's touch screen (State::touch)

namespace {
void touchDown(void* data, wl_touch*, uint32_t serial, uint32_t time, wl_surface* s, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    State::Task* t = s != nullptr ? st->taskOf(s) : nullptr;
    const double lx = wl_fixed_to_double(x), ly = wl_fixed_to_double(y);
    if (t == nullptr) return;
    // the user's input on this window, as a button's (activation, move)
    t->inputSerial = serial, t->inputAt = nowNs(), t->pressSerial = serial;
    st->seatSerial = serial;
    const double m = t->margin;
    const int32_t window = st->windowAt(t, lx, ly);
    if ((t->covered() && window == t->id) || lx < m || ly < m || lx >= m + t->w / st->scale || ly >= m + t->h / st->scale) {
        ALOGI("hwc3-wayland: touch %d down on task %d off Android's window (%s): not Android's", id, t->id,
              t->covered() ? "its task is hidden" : "its shadow");
        return;
    }
    int32_t slot = 0;   // the first one free
    auto used = [st](int32_t k) {
        return std::any_of(st->touches.begin(), st->touches.end(), [k](const auto& p) { return p.second.slot == k; });
    };
    while (slot < kTouchSlots && used(slot)) slot++;
    if (slot == kTouchSlots) {
        ALOGW("hwc3-wayland: touch %d down on task %d: more than %d points, not Android's", id, t->id, kTouchSlots);
        return;
    }
    if (st->two.on) st->fingersEnd("a touch");
    st->touches[id] = {.slot = slot, .task = t->id, .window = window};
    const int64_t when = eventNs(time);
    st->touchTrackingId = (st->touchTrackingId + 1) & 0xffff;
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, slot);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TRACKING_ID, st->touchTrackingId);
    st->contactPut(kTouchScreen, when, contact(), contact());   // (until wl_touch.shape tells it)
    st->touchPut(t, lx, ly, when, window);
    ALOGI("hwc3-wayland: touch %d down on task %d at %d,%d (slot %d) at the compositor's %u ms, %" PRId64 " us before it came",
          id, window, st->displayX(t, lx), st->displayY(t, ly), slot, time, (nowNs() - when) / 1000);
}
void touchUp(void* data, wl_touch*, uint32_t serial, uint32_t time, int32_t id) {
    auto* st = static_cast<State*>(data);
    auto it = st->touches.find(id);
    if (it == st->touches.end()) return;
    if (State::Task* t = st->taskById(it->second.task)) t->inputSerial = serial, t->inputAt = nowNs();
    st->seatSerial = serial;
    if (st->heldTouch) return;   // (lifted for Android with "drag released")
    if (st->dragOut && st->dragOut->touch == id) st->dragOut.reset();   // the app's drag ended in its window: Android's
    const int64_t when = eventNs(time);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, it->second.slot);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TRACKING_ID, -1);
    st->touchReport = true, st->touchWhen = when;
    ALOGI("hwc3-wayland: touch %d up on task %d (slot %d)", id, it->second.task, it->second.slot);
    st->touches.erase(it);
}
void touchMotion(void* data, wl_touch*, uint32_t time, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    auto* st = static_cast<State*>(data);
    auto it = st->touches.find(id);
    State::Task* t = it != st->touches.end() ? st->taskById(it->second.task) : nullptr;
    if (t == nullptr || t->surface == nullptr || st->heldTouch) return;   // (its window went: the point stays where it was until it lifts)
    if (st->dragOut && st->dragOut->touch == id && st->outside(t, wl_fixed_to_double(x), wl_fixed_to_double(y))) {
        st->dragOutOf(t);
        return;
    }
    const int64_t when = eventNs(time);
    st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, it->second.slot);
    st->touchPut(t, wl_fixed_to_double(x), wl_fixed_to_double(y), when, it->second.window);
}
void touchFrame(void* data, wl_touch*) {
    auto* st = static_cast<State*>(data);
    if (!st->touchReport) return;
    st->touchReport = false;
    st->syncAt(kTouchScreen, st->touchWhen);
}
// the compositor took the points (a gesture of its own): palms, which the reader cancels, then lifted
void touchCancel(void* data, wl_touch*) {
    auto* st = static_cast<State*>(data);
    if (st->heldTouch) return;   // the compositor took the point for the drag made of the app's
    if (st->dragOut && st->dragOut->touch != -1) st->dragOut.reset();
    st->touchReport = false;
    if (st->touches.empty()) {
        st->pending.erase(std::remove_if(st->pending.begin(), st->pending.end(),
                                         [](const WireEvent& w) { return w.device == kTouchScreen; }), st->pending.end());
        return;
    }
    const int64_t when = nowNs();
    for (const auto& [id, p] : st->touches) {
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, p.slot);
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolPalm);
    }
    st->syncAt(kTouchScreen, when);
    for (const auto& [id, p] : st->touches) {
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_SLOT, p.slot);
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TOOL_TYPE, kMtToolFinger);
        st->inputAt(when, kTouchScreen, EV_ABS, ABS_MT_TRACKING_ID, -1);
    }
    st->syncAt(kTouchScreen, when);
    ALOGI("hwc3-wayland: touch cancelled by the compositor: %zu points", st->touches.size());
    st->touches.clear();
}
// the contact's ellipse, in the surface's logical pixels
void touchShape(void* data, wl_touch*, int32_t id, wl_fixed_t major, wl_fixed_t minor) {
    auto* st = static_cast<State*>(data);
    const auto it = st->touches.find(id);
    if (it == st->touches.end() || st->heldTouch || major <= 0 || minor <= 0) return;
    if (!st->touchReport) st->touchWhen = nowNs();
    st->inputAt(st->touchWhen, kTouchScreen, EV_ABS, ABS_MT_SLOT, it->second.slot);
    st->contactPut(kTouchScreen, st->touchWhen, static_cast<int32_t>(std::lround(wl_fixed_to_double(major) * st->scale)),
                   static_cast<int32_t>(std::lround(wl_fixed_to_double(minor) * st->scale)));
    st->touchReport = true;
}
void touchOrientation(void*, wl_touch*, int32_t, wl_fixed_t) {}
const wl_touch_listener kTouchL = {touchDown, touchUp, touchMotion, touchFrame, touchCancel, touchShape, touchOrientation};
}  // namespace

void State::takeTouch() {
    if (touch != nullptr || seat == nullptr) return;
    touch = wl_seat_get_touch(seat);
    wl_touch_add_listener(touch, &kTouchL, this);
    ALOGI("hwc3-wayland: the seat has touch: the world's touch screen");
    seatTouch();
}
// to the EventHub source: whether the seat has touch, when it changed and again when the source connects
void State::seatTouch() {
    const WireEvent w{nowNs(), kSeatDevice, kSeatTouch, 0, touch != nullptr ? 1 : 0};
    sendInput(&w, sizeof(w));
}
// a point at (lx, ly) of its window's surface (logical) -> display pixels -> the touch screen's axes (in the slot chosen)
void State::touchPut(const Task* t, double lx, double ly, int64_t when, int32_t window) {
    const double x = t->x + (lx - t->margin) * scale, y = t->y + (ly - t->margin) * scale;
    on(kTouchScreen, window);
    inputAt(when, kTouchScreen, EV_ABS, ABS_MT_POSITION_X, static_cast<int32_t>(std::lround(x * touchWidth / displayWidth)));
    inputAt(when, kTouchScreen, EV_ABS, ABS_MT_POSITION_Y, static_cast<int32_t>(std::lround(y * touchHeight / displayHeight)));
    touchReport = true, touchWhen = when;
}

// ---- Pointer Capture (State::lockedPointer)

namespace {
void pointerLocked(void* data, zwp_locked_pointer_v1*) {
    auto* st = static_cast<State*>(data);
    st->captureLocked = true;
    st->relX = st->relY = 0;
    ALOGI("hwc3-wayland: Pointer Capture: the desktop holds the pointer on task %d", st->captureTask);
}
void pointerUnlocked(void* data, zwp_locked_pointer_v1*) {
    static_cast<State*>(data)->captureEnd("the compositor ended the lock", true);
}
const zwp_locked_pointer_v1_listener kLocked = {pointerLocked, pointerUnlocked};
// the pointer's motion while locked: unaccelerated (a captured mouse's counts, as AOSP gives them without acceleration)
void relativeMotion(void* data, zwp_relative_pointer_v1*, uint32_t hi, uint32_t lo, wl_fixed_t, wl_fixed_t, wl_fixed_t dx,
                    wl_fixed_t dy) {
    auto* st = static_cast<State*>(data);
    if (!st->captureLocked) return;
    st->relX += wl_fixed_to_double(dx), st->relY += wl_fixed_to_double(dy);
    const int32_t x = static_cast<int32_t>(std::trunc(st->relX)), y = static_cast<int32_t>(std::trunc(st->relY));
    if (x == 0 && y == 0) return;
    st->relX -= x, st->relY -= y;
    const int64_t us = static_cast<int64_t>((uint64_t{hi} << 32) | lo), now = nowNs();
    const int64_t when = us * 1000 <= now && now - us * 1000 <= 10000000000 ? us * 1000 : now;   // (as eventNs)
    if (x != 0) st->inputAt(when, kRelative, EV_REL, REL_X, x);
    if (y != 0) st->inputAt(when, kRelative, EV_REL, REL_Y, y);
    st->syncAt(kRelative, when);
}
const zwp_relative_pointer_v1_listener kRelativeL = {relativeMotion};
}  // namespace

// The reader's Pointer Capture came or went (the source's kPointerCapture)
void State::capture(bool on) {
    if (!on) {
        captureEnd("Android ended it", false);
        return;
    }
    if (lockedPointer != nullptr) return;
    if (pointerConstraints == nullptr || relativePointers == nullptr || pointer == nullptr) {
        ALOGW("hwc3-wayland: Pointer Capture: the compositor has %s: the pointer stays the desktop's",
              pointer == nullptr ? "no pointer on its seat" : "no zwp_pointer_constraints_v1 or zwp_relative_pointer_manager_v1");
        return;
    }
    const int32_t id = keyboard != nullptr ? keyboardTask : activeTask;
    Task* t = taskById(id);
    if (t == nullptr || t->surface == nullptr) {
        ALOGW("hwc3-wayland: Pointer Capture: no window of Android's has the keyboard: the pointer stays the desktop's");
        return;
    }
    if (two.on) fingersEnd("Pointer Capture");
    wl_region* area = wl_compositor_create_region(compositor);   // the window, not its shadow and band
    wl_region_add(area, t->margin, t->margin, logical(t->w), logical(t->h));
    lockedPointer = zwp_pointer_constraints_v1_lock_pointer(pointerConstraints, t->surface, pointer, area,
                                                            ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_ONESHOT);
    wl_region_destroy(area);
    zwp_locked_pointer_v1_add_listener(lockedPointer, &kLocked, this);
    relativePointer = zwp_relative_pointer_manager_v1_get_relative_pointer(relativePointers, pointer);
    zwp_relative_pointer_v1_add_listener(relativePointer, &kRelativeL, this);
    captureTask = t->id;
    ALOGI("hwc3-wayland: Pointer Capture: the pointer locked on task %d's window (once it is over it)", t->id);
}
// The lock ends: Android ended the capture, or the desktop did (desktops: the source ends Android's). The relative mouse's
// buttons held are let go; the mouse tool goes on from where the pointer was held
void State::captureEnd(const char* why, bool desktops) {
    if (lockedPointer == nullptr) return;
    zwp_locked_pointer_v1_destroy(lockedPointer);
    zwp_relative_pointer_v1_destroy(relativePointer);
    lockedPointer = nullptr, relativePointer = nullptr;
    captureLocked = false;
    if (relButtons != 0) {
        for (uint32_t i = 0; i < 32; i++)
            if (relButtons & (1u << i)) input(kRelative, EV_KEY, static_cast<int32_t>(BTN_MOUSE + i), 0);
        sync(kRelative);
        relButtons = 0;
    }
    ALOGI("hwc3-wayland: Pointer Capture: the lock on task %d ended: %s", captureTask, why);
    captureTask = 0;
    if (desktops) {
        const WireEvent w{nowNs(), kSeatDevice, kSeatCaptureEnd, 0, 0};
        sendInput(&w, sizeof(w));
    }
}

// "resize ID W H" (display pixels): the size the desktop asked for last (logical) for the task, unless the window has it or
// a size told before is not answered yet (mu held). A window resizes as a Wayland client does: with the latest configure,
// one size at a time: the next once the broker applied the size ("applied": the app draws it meanwhile, and the next size
// follows a frame of the desktop later, not after the app's frame two frames later), kept it, or the window
// shows another size; the broker applies only the latest of sizes that come faster
void State::resize(Task* t) {
    if (t->resizing || t->askedW <= 0 || t->askedH <= 0 || (t->askedW == logical(t->w) && t->askedH == logical(t->h))) return;
    const long w = std::lround(t->askedW * scale), h = std::lround(t->askedH * scale);
    if (w == t->toldW && h == t->toldH) return;
    t->resizing = true;
    t->fromW = t->w, t->fromH = t->h;
    t->toldW = w, t->toldH = h;
    tell("resize %d %ld %ld", t->id, w, h);
}

// A window keeps what the app asks of its shape where the desktop leaves its size to it (not maximized, tiled or fullscreen:
// xdg-shell lets the window take less than asked, as mpv's keepaspect): a non-resizable app's aspect ratio (of the size asked
// for (askedW, askedH) the largest at which the app, scaled between the world's bars (WindowBar.fit), fills the window; a game
// that runs only across stays across, no band beside it), a resizable app's limits (its manifest's aspect ratios, its fixed
// orientation: upright stays higher than wide, across wider than high, the ratio between is free). Maximized, tiled or
// fullscreen the desktop's size stays, the app is scaled into it with a margin (mu held)
void State::keepAspect(Task* t) {
    auto it = aspects.find(t->id);
    if (it == aspects.end() || t->askedW <= 0 || t->askedH <= 0) return;
    const Aspect& a = it->second;
    const double bw = t->askedW * scale, bh = t->askedH * scale;
    double w = bw, h = bh;
    auto m = minSizes.find(t->id);   // not below the task's minimal size (WindowManager's)
    if (a.ratio > 0) {
        if (std::fabs(a.bars + bw / a.ratio - bh) < 1) return;   // (at the ratio to the pixel: a size it answered before)
        h = a.bars + bw / a.ratio;
        if (h > bh) h = bh, w = (bh - a.bars) * a.ratio;
        if (m != minSizes.end() && w < m->second.first) w = m->second.first, h = a.bars + w / a.ratio;
        if (m != minSizes.end() && h < m->second.second) h = m->second.second, w = (h - a.bars) * a.ratio;
    } else {
        double ah = std::max(2.0, bh - a.bars);   // the app's height between the bars
        if (a.hi > 0 && w > ah * a.hi) w = ah * a.hi;
        if (a.lo > 0 && w < ah * a.lo) ah = w / a.lo;
        if (a.orient == 1 && w >= ah) w = ah - 1;
        if (a.orient == 2 && w <= ah) ah = w - 1;
        h = ah + a.bars;
        if (m != minSizes.end()) w = std::max<double>(w, m->second.first), h = std::max<double>(h, m->second.second);
    }
    const int32_t lw = std::max(1, static_cast<int32_t>(std::floor(w / scale + 1e-3)));
    const int32_t lh = std::max(1, static_cast<int32_t>(std::floor(h / scale + 1e-3)));
    if (lw == t->askedW && lh == t->askedH) return;
    ALOGI("hwc3-wayland: task %d: %dx%d asked, %dx%d at the app's aspect ratio %.4f (bars %d px)", t->id, t->askedW, t->askedH,
          lw, lh, static_cast<double>(lw * scale) / std::max(1.0, lh * scale - a.bars), a.bars);
    t->askedW = lw, t->askedH = lh;
}

// the task's minimal size as its window's (mu held): the desktop's resize stops there, as Android's does; without it a window
// would take a size its task does not (logical pixels, rounded up)
void State::setMinSize(Task* t) {
    auto it = minSizes.find(t->id);
    if (it == minSizes.end() || t->toplevel == nullptr) return;
    const int32_t w = static_cast<int32_t>(std::ceil(it->second.first / scale)), h = static_cast<int32_t>(std::ceil(it->second.second / scale));
    xdg_toplevel_set_min_size(t->toplevel, w, h);
    ALOGI("hwc3-wayland: task %d: minimal size %dx%d", t->id, w, h);
}

// "state ID [maximized] [fullscreen] [tiled] [away]": the desktop's states of the window, when they change (mu held)
void State::tellState(Task* t) {
    std::string states;
    if (t->maximized) states += " maximized";
    if (t->fullscreen) states += " fullscreen";
    if (t->tiled) states += " tiled";
    if (t->away) states += " away";
    if (states == t->toldState) return;
    t->toldState = states;
    tell("state %d%s", t->id, states.c_str());
}

// "desktop PLACE MAXIMIZES W H", when it changes (mu held): the desktop puts an app's next window where the last was (its
// sessions; Mutter's restore a minimized window minimized, so KWin's only), it maximizes new windows unasked, the area it
// leaves a window (logical, 0 0: not told)
void State::tellDesktop() {
    const std::string now = std::to_string(sessionManager != nullptr && kwin) + " " + std::to_string(maximizes) + " " +
                            std::to_string(boundsW) + " " + std::to_string(boundsH);
    if (now == toldDesktop) return;
    toldDesktop = now;
    tell("desktop %s", now.c_str());
}

// What the broker's side of a window asks of the desktop (its window bar, as GTK's header bar asks it): a move or resize
// from the press the user holds on the window (its serial), the desktop's window menu at a point of the window (task
// pixels), minimizing, maximizing. The desktop decides (mu held).
void State::request(Task* t, const char* what, int32_t a, int32_t b) {
    if (t->toplevel == nullptr || seat == nullptr) {
        ALOGW("hwc3-wayland: task %d: %s: no window or no seat", t->id, what);
        return;
    }
    if (!strcmp(what, "move") || !strcmp(what, "edge") || !strcmp(what, "menu")) {
        if (t->pressSerial == 0) {
            ALOGW("hwc3-wayland: task %d: %s: no press of the user on the window", t->id, what);
            return;
        }
        if (!strcmp(what, "move")) {
            xdg_toplevel_move(t->toplevel, seat, t->pressSerial);
        } else if (!strcmp(what, "edge")) {
            xdg_toplevel_resize(t->toplevel, seat, t->pressSerial, static_cast<uint32_t>(a));
        } else {
            xdg_toplevel_show_window_menu(t->toplevel, seat, t->pressSerial,
                                          t->margin + static_cast<int32_t>(std::lround(a / scale)),
                                          t->margin + static_cast<int32_t>(std::lround(b / scale)));
        }
    } else if (!strcmp(what, "minimize")) {
        t->leaving = !t->suspended;
        keepPlace(t);
        xdg_toplevel_set_minimized(t->toplevel);
    } else if (!strcmp(what, "maximize")) {
        xdg_toplevel_set_maximized(t->toplevel);
    } else if (!strcmp(what, "unmaximize")) {
        xdg_toplevel_unset_maximized(t->toplevel);
    }
    ALOGI("hwc3-wayland: task %d: %s %d %d asked of the desktop (serial %u)", t->id, what, a, b, t->pressSerial);
}

// The shadow's pieces for the desktop's scale and a focus (mu held): the shadow of a window just large enough to have a
// straight part on each edge, drawn once into a wl_shm pool, a wl_buffer for each piece of it (an offset and the pool's
// stride). A corner reaches as far into the window along its edges as the corner's radius and the shadow's margin
// (kCornerRadius + kMargin: there the round corner's shadow differs from the edge's), plus the margin outside it
const State::ShadowSet* State::shadowSet(bool focused) {
    ShadowSet& d = shadows[focused ? 1 : 0];
    const int32_t sc = std::max(1, static_cast<int32_t>(std::ceil(scale - 1e-3)));
    if (d.at != nullptr && d.scale == sc) return &d;
    const int32_t m = kMargin, c = kCornerRadius + 2 * kMargin, v = 2 * (kCornerRadius + kMargin) + 2;   // c: a corner piece's side
    const int32_t bw = (v + 2 * m) * sc;
    // one row more than drawn: a piece at the right is checked as offset + stride x height (wl_shm), past the last row's end
    const size_t size = static_cast<size_t>(bw) * static_cast<size_t>(bw + 1) * 4;
    ::android::base::unique_fd fd(memfd_create("ahl-shadow", MFD_CLOEXEC));
    if (!fd.ok() || ftruncate(fd.get(), static_cast<off_t>(size)) != 0) return nullptr;
    void* at = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0);
    if (at == MAP_FAILED) return nullptr;
    const BoxShadow* box = focused ? kShadowFocused : kShadowUnfocused;
    auto* px = static_cast<uint32_t*>(at);
    for (int32_t py = 0; py < bw; py++)   // black, premultiplied: alpha only (the row more stays transparent)
        for (int32_t x0 = 0; x0 < bw; x0++)
            px[static_cast<size_t>(py) * static_cast<size_t>(bw) + static_cast<size_t>(x0)] = static_cast<uint32_t>(std::lround(
                    shadowAlpha((x0 + 0.5) / sc - m - v / 2.0, (py + 0.5) / sc - m - v / 2.0, v / 2.0, v / 2.0, box) * 255)) << 24;
    if (d.at != nullptr) {   // another scale: the windows get the new pieces (placeShadow)
        for (wl_buffer*& b : d.parts) wl_buffer_destroy(b);
        munmap(d.at, d.size);
    }
    const int32_t far = v + 2 * m - c;   // where the right and bottom corners begin (logical)
    const std::array<std::array<int32_t, 4>, kPieces> rect = {{   // x, y, w, h of each piece in the drawn shadow (logical)
        {0, 0, c, c}, {far, 0, c, c}, {0, far, c, c}, {far, far, c, c},
        {c, 0, 1, m}, {c, v + m, 1, m}, {0, c, m, 1}, {v + m, c, m, 1}}};
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), static_cast<int32_t>(size));
    for (size_t i = 0; i < kPieces; i++)
        d.parts[i] = wl_shm_pool_create_buffer(pool, (rect[i][1] * sc * bw + rect[i][0] * sc) * 4, rect[i][2] * sc,
                                               rect[i][3] * sc, bw * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    d.at = at, d.size = size, d.scale = sc;
    return &d;
}

// the window's shadow pieces around its window (logical size w x h, at the margin m of its surface), below its base surface
// (mu held): made once, then moved and stretched with the window's size; the pieces of its focus
void State::placeShadow(Task* t, int32_t m) {
    Shadow& d = t->shadow;
    const ShadowSet* set = shadowSet(t->activated);
    if (set == nullptr) return;
    const int32_t lw = logical(t->w), lh = logical(t->h), c = kCornerRadius + 2 * kMargin;
    const int32_t sw = lw + 2 * m, sh = lh + 2 * m;   // the surface's size
    const bool fresh = d.set != set || d.scale != set->scale;   // other pieces (focus, or the scale drew them anew)
    if (!fresh && d.w == lw && d.h == lh) return;
    const std::array<std::array<int32_t, 4>, kPieces> at = {{   // x, y, w, h of each piece on the surface (logical)
        {0, 0, c, c}, {sw - c, 0, c, c}, {0, sh - c, c, c}, {sw - c, sh - c, c, c},
        {c, 0, sw - 2 * c, m}, {c, sh - m, sw - 2 * c, m}, {0, c, m, sh - 2 * c}, {sw - m, c, m, sh - 2 * c}}};
    for (size_t i = 0; i < kPieces; i++) {
        if (d.surface[i] == nullptr) {
            d.surface[i] = wl_compositor_create_surface(compositor);
            d.sub[i] = wl_subcompositor_get_subsurface(subcompositor, d.surface[i], t->surface);
            d.viewport[i] = wp_viewporter_get_viewport(viewporter, d.surface[i]);
            wl_region* none = wl_compositor_create_region(compositor);   // the pointer is on the toplevel's surface
            wl_surface_set_input_region(d.surface[i], none);
            wl_region_destroy(none);
            wl_subsurface_place_below(d.sub[i], t->surface);
        }
        const bool shown = at[i][2] > 0 && at[i][3] > 0;   // a window smaller than two corners has no edge piece
        if (fresh || shown != d.on[i]) {
            wl_surface_attach(d.surface[i], shown ? set->parts[i] : nullptr, 0, 0);
            if (shown) wl_surface_damage_buffer(d.surface[i], 0, 0, INT32_MAX, INT32_MAX);
            d.on[i] = shown;
        }
        if (shown) wp_viewport_set_destination(d.viewport[i], at[i][2], at[i][3]);
        wl_subsurface_set_position(d.sub[i], at[i][0], at[i][1]);
        wl_surface_commit(d.surface[i]);   // (synchronised: applies with the toplevel's commit)
    }
    d.set = set, d.w = lw, d.h = lh, d.scale = set->scale, d.focused = t->activated;
}

void State::dropShadow(Task* t) {
    Shadow& d = t->shadow;
    for (size_t i = 0; i < kPieces; i++) {
        if (d.surface[i] == nullptr) continue;
        wp_viewport_destroy(d.viewport[i]);
        wl_subsurface_destroy(d.sub[i]);
        wl_surface_destroy(d.surface[i]);
    }
    d = {};
}

// a window's surface, its xdg_surface and the client target's part of it (a subsurface over its planes)
void State::makeSurfaces(Task* t, bool xdg) {
    t->surface = wl_compositor_create_surface(compositor);
    wl_surface_add_listener(t->surface, &kWindowSurface, t);
    if (xdg) {
        t->xsurface = xdg_wm_base_get_xdg_surface(wm, t->surface);
        xdg_surface_add_listener(t->xsurface, &kSurface, t);
    }
    t->viewport = wp_viewporter_get_viewport(viewporter, t->surface);
    t->target = wl_compositor_create_surface(compositor);   // over the planes (commit stacks them)
    t->targetSub = wl_subcompositor_get_subsurface(subcompositor, t->target, t->surface);
    t->targetViewport = wp_viewporter_get_viewport(viewporter, t->target);
    wl_region* none = wl_compositor_create_region(compositor);   // the pointer is on the window's surface
    wl_surface_set_input_region(t->target, none);
    wl_region_destroy(none);
    inputRegion(t);
}

// a window of no task that is not touchable takes no input at all: an empty input region of its surface (its planes' are
// empty), so the desktop hands what is under it to the window below, nor does an overlay (windowAt); else the whole surface
// (applies with its next commit)
void State::inputRegion(Task* t) {
    if (t->overlay || (t->input & kNotTouchable)) {
        wl_region* none = wl_compositor_create_region(compositor);
        wl_surface_set_input_region(t->surface, none);
        wl_region_destroy(none);
    } else {
        wl_surface_set_input_region(t->surface, nullptr);
    }
}

// A request has at most 4096 bytes (libwayland's buffer): a longer one ends the connection, and with it every window. So a
// title is cut, at the start of a UTF-8 character.
void setTitle(xdg_toplevel* toplevel, const std::string& title) {
    constexpr size_t kMax = 1024;
    size_t n = std::min(title.size(), kMax);
    while (n > 0 && n < title.size() && (static_cast<uint8_t>(title[n]) & 0xc0) == 0x80) n--;
    xdg_toplevel_set_title(toplevel, title.substr(0, n).c_str());
}

void State::createToplevel(Task* t, const std::string& title, const std::string& appId, xdg_toplevel* parentOf) {
    makeSurfaces(t);
    t->toplevel = xdg_surface_get_toplevel(t->xsurface);
    t->appId = appId;
    xdg_toplevel_add_listener(t->toplevel, &kToplevel, t);
    setTitle(t->toplevel, title);
    xdg_toplevel_set_app_id(t->toplevel, appId.c_str());
    t->restored = false, t->child = parentOf != nullptr;
    t->awaitsSize = 0, t->unmaximized = false, t->configureSerial = 0, t->keptW = t->keptH = 0;
    if (parentOf != nullptr) xdg_toplevel_set_parent(t->toplevel, parentOf);
    // the decoration the broker asked for (the user's window bar; a system dialog's: the compositor's); without the
    // protocol (Mutter) the window decorates itself
    auto wish = wishes.find(t->id);
    t->wantClient = (!t->system() && wish != wishes.end() && wish->second) || (t->input & kNotTouchable);   // (no decoration)
    if (decorations != nullptr) {
        t->decoration = zxdg_decoration_manager_v1_get_toplevel_decoration(decorations, t->toplevel);
        zxdg_toplevel_decoration_v1_add_listener(t->decoration, &kDecoration, t);
        zxdg_toplevel_decoration_v1_set_mode(t->decoration, t->wantClient ? ZXDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE
                                                                          : ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
    } else if (!t->system()) {
        t->framed = true;
        ALOGI("hwc3-wayland: task %d: decoration client side (the compositor has no xdg-decoration)", t->id);
        tell("decoration %d client", t->id);
    } else if (t->input & kNotTouchable) {
        ALOGI("hwc3-wayland: task %d: no decoration (not touchable; the compositor has no xdg-decoration)", t->id);
    } else {   // a window of no task, a system dialog's or an app's: the broker's caption above it (no shadow or band:
        // Android's size), as the desktop would decorate it
        ALOGI("hwc3-wayland: task %d: decoration client side (the compositor has no xdg-decoration): the broker's caption", t->id);
        tell("decoration %d client", t->id);
    }
    if (t->system()) {   // Android's size: the desktop is asked not to change it
        xdg_toplevel_set_min_size(t->toplevel, logical(t->w), logical(t->h));
        xdg_toplevel_set_max_size(t->toplevel, logical(t->w), logical(t->h));
    } else {
        setMinSize(t);
        joinSession(t);   // before the first commit: the desktop puts it where the app's window was
        exportWindow(t);
        // the app's window was fullscreen when it closed (the broker remembers it); the world's first window has to see first
        // whether the desktop maximizes (its first configure)
        t->awaitsFullscreen = false;
        t->wantsFullscreen = fullscreens.count(t->id) != 0 && !maximizesKnown;
        if (fullscreens.count(t->id) != 0 && maximizesKnown && !maximizes) {
            xdg_toplevel_set_fullscreen(t->toplevel, nullptr);
            ALOGI("hwc3-wayland: task %d: fullscreen from the start", t->id);
        }
        if (minimized.erase(t->id) != 0) {
            t->leaving = true;
            keepPlace(t);
            xdg_toplevel_set_minimized(t->toplevel);
            ALOGI("hwc3-wayland: task %d: minimized from the start", t->id);
        }
    }
    setIcon(t);
    wl_surface_commit(t->surface);   // no buffer: asks for the first configure
    ALOGI("hwc3-wayland: task %d: xdg_toplevel \"%s\" app id %s for %d,%d %dx%d, %.1f ms after its first layers", t->id,
          title.c_str(), appId.c_str(), t->x, t->y, t->w, t->h, static_cast<double>(nowNs() - t->seenAt) / 1e6);
}

// A layer of the desktop for the window (mu held; zwlr_layer_shell_v1): above the windows, never keyboard focus, at Android's
// place on the display (anchored top left, the margins), Android's size (commit). No decoration, no entry in the desktop's task bar
void State::createLayer(Task* t, const char* ns) {
    makeSurfaces(t, false);
    t->layer = zwlr_layer_shell_v1_get_layer_surface(layerShell, t->surface, nullptr, ZWLR_LAYER_SHELL_V1_LAYER_TOP, ns);
    zwlr_layer_surface_v1_add_listener(t->layer, &kLayer, t);
    zwlr_layer_surface_v1_set_anchor(t->layer, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
    zwlr_layer_surface_v1_set_keyboard_interactivity(t->layer, 0);   // none (the enum of later versions of the protocol)
    zwlr_layer_surface_v1_set_exclusive_zone(t->layer, -1);   // at its place, whatever panels reserve
    t->layerX = static_cast<int32_t>(std::lround(t->x / scale)), t->layerY = static_cast<int32_t>(std::lround(t->y / scale));
    t->layerW = logical(t->w), t->layerH = logical(t->h);
    zwlr_layer_surface_v1_set_margin(t->layer, t->layerY, 0, 0, t->layerX);
    zwlr_layer_surface_v1_set_size(t->layer, static_cast<uint32_t>(t->layerW), static_cast<uint32_t>(t->layerH));
    wl_surface_commit(t->surface);   // no buffer: asks for the first configure
    ALOGI("hwc3-wayland: task %d: a layer surface (top, %s) for %d,%d %dx%d, %.1f ms after its first layers", t->id,
          ns, t->x, t->y, t->w, t->h, static_cast<double>(nowNs() - t->seenAt) / 1e6);
}

// A task's window (mu held): in picture-in-picture a layer above the windows where the compositor has layers, else a toplevel
void State::makeWindow(Task* t, const std::string& title, const std::string& appId) {
    if (pips.count(t->id) != 0 && layerShell != nullptr) {
        createLayer(t, appId.c_str());
        return;
    }
    createToplevel(t, title, appId);
    if (pips.count(t->id) != 0) ALOGI("hwc3-wayland: task %d: picture-in-picture as a toplevel (the compositor has no layers)", t->id);
}

// the window's handle for a dialog of the desktop's (xdg-foreign), where the broker asked for it (mu held)
void State::exportWindow(Task* t) {
    if (exporter == nullptr || t->toplevel == nullptr || exportAsked.count(t->id) == 0) return;
    if (t->exported == nullptr) {
        t->exported = zxdg_exporter_v2_export_toplevel(exporter, t->surface);
        zxdg_exported_v2_add_listener(t->exported, &kExported, t);
    } else if (!t->exportHandle.empty()) {
        exportAsked.erase(t->id);
        tell("exported %d %s", t->id, t->exportHandle.c_str());
    }
}

// the task's window in its app's session of the desktop (mu held), where the broker told one: the first window of the app
// takes the app's window's place ("main"), others are new in it
void State::joinSession(Task* t) {
    auto told = sessionOf.find(t->id);
    if (sessionManager == nullptr || told == sessionOf.end() || t->toplevel == nullptr || !t->sessionName.empty()) return;
    auto& a = appSessions[t->appId];
    if (a == nullptr) {
        a = std::make_unique<AppSession>();
        a->appId = t->appId;
        a->st = this;
        a->session = xdg_session_manager_v1_get_session(sessionManager, XDG_SESSION_MANAGER_V1_REASON_LAUNCH,
                                                        told->second == "-" ? nullptr : told->second.c_str());
        xdg_session_v1_add_listener(a->session, &kSession, a.get());
    }
    const std::string name = a->names.count("main") == 0 ? "main" : "task" + std::to_string(t->id);
    a->names.insert(name);
    t->sessionName = name;
    t->sessionApp = t->appId;
    a->windows++;
    t->session = name == "main" ? xdg_session_v1_restore_toplevel(a->session, t->toplevel, name.c_str())
                                : xdg_session_v1_add_toplevel(a->session, t->toplevel, name.c_str());
    xdg_toplevel_session_v1_add_listener(t->session, &kToplevelSession, t);
    ALOGI("hwc3-wayland: task %d: window \"%s\" of %s's session of the desktop", t->id, name.c_str(), t->appId.c_str());
}

void State::leaveSession(Task* t) {
    if (t->sessionName.empty()) return;
    t->sessionName.clear();
    if (t->session != nullptr) xdg_toplevel_session_v1_destroy(t->session);
    t->session = nullptr;
    auto it = appSessions.find(t->sessionApp);
    if (it == appSessions.end()) return;
    if (--it->second->windows > 0) return;   // (a name is not given twice in one session object: it stays taken)
    xdg_session_v1_destroy(it->second->session);   // the desktop keeps it for the app's next window
    appSessions.erase(it);
}

// a window's first configure is answered: its frames show from now on (mu held)
void State::configureFirst(Task* t, uint32_t serial) {
    t->awaitsSize = 0, t->configureSerial = 0;
    xdg_surface_ack_configure(t->xsurface, serial);   // before the first buffer
    ALOGI("hwc3-wayland: task %d: toplevel configured", t->id);
    t->configured = true;
    activateWith(t);   // before its first buffer: the compositor decides with it when it maps the window
}
void State::commitFirst(Task* t) {
    // the frame with its first layers came before this: it is shown now, from what that frame gave (its layers' buffers,
    // which SurfaceFlinger keeps until their next ones). An app that draws once gives no later frame to show it with
    if (t->missingSince == 0) {
        commit(t);
        wl_display_flush(dpy);
    }
}

// The size of the app's window that the desktop keeps in its session, told to the broker when it changes, so that both keep the
// same one: "size ID W H" (pixels). None while the desktop sizes the window or its answer is under way (mu held)
void State::keepSize(Task* t) {
    if (t->sessionName != "main") return;
    if (t->maximized || t->fullscreen || t->tiled || t->resizing || t->configureSerial != 0 ||
        (t->w == t->keptW && t->h == t->keptH)) return;
    t->keptW = t->w, t->keptH = t->h;
    tell("size %d %d %d", t->id, t->w, t->h);
}

// Whether the user sent the window away (mu held). KWin's state "suspended" says that; Mutter's comes for a covered window as
// well, 3 s late, but only a minimized one leaves its outputs (measured with KWin 6.8, Mutter 51)
void State::updateAway(Task* t) {
    const bool away = !t->system() && t->toplevel != nullptr && !t->activated && (kwin ? t->suspended : t->entered && t->onOutputs == 0);
    if (away == t->away) return;
    t->away = away;
    tellState(t);
    keepPlace(t);
    if (away && t->attention) attention(t->id);
}

// KWin keeps with a window's place that it was minimized, and starts the app's next window minimized, whatever token opens
// it: the session does not have the window while it is, from the request on, as the app may end before KWin tells of it
// (mu held; at each change, as the world may end any time)
void State::keepPlace(Task* t) {
    auto it = appSessions.find(t->appId);
    const bool out = t->away || t->leaving;
    if (!kwin || t->sessionName.empty() || out == (t->session == nullptr) || it == appSessions.end()) return;
    if (out) {
        xdg_session_v1_remove_toplevel(it->second->session, t->sessionName.c_str());
        xdg_toplevel_session_v1_destroy(t->session);
        t->session = nullptr;
    } else {
        t->session = xdg_session_v1_add_toplevel(it->second->session, t->toplevel, t->sessionName.c_str());
        xdg_toplevel_session_v1_add_listener(t->session, &kToplevelSession, t);
    }
}

// A dialog of the system (no task) asks the user, over the app the user works in, as on a device: while a window of an
// app of the world is active, it is activated with a token for the user's last input there (xdg-activation-v1, as an
// app's start from the active window); otherwise the compositor decides (it may show that the window wants attention)
void State::createSystemToplevel(Task* t) {
    if (systemAppId.empty()) return;   // until the broker told the system's app id
    for (auto& [id, other] : tasks)
        if (id > 0 && other->activated) askToken(t->id, id, false);
    tell("dialog %d %d %d", t->id, t->w, t->h);   // the broker's caption of it, where the compositor does not decorate it
    createToplevel(t, systemTitle, systemAppId);
}

// An app's window of no task that is no overlay (mu held): a toplevel of its own named as its app, once the broker told the
// app of the uid, the child of a window of its app where there is one, with the broker's caption where the desktop does not
// decorate it, as a system dialog's (its app's name, a drag moves it). It is not activated: whether it takes the focus is the
// compositor's policy
void State::placeAppWindow(Task* t) {
    if (t->surface != nullptr || t->overlay || outputs.empty()) return;
    Task* any = nullptr;   // the topmost window of its app
    for (auto& [id, o] : tasks)
        if (id > 0 && o->toplevel != nullptr && o->uids.count(t->uid) != 0 && (any == nullptr || o->z > any->z)) any = o.get();
    auto named = owners.find(t->uid);
    if (named == owners.end()) {
        if (ownersAsked.insert(t->uid).second) tell("owner %d", t->uid);
        ALOGI("hwc3-wayland: task %d: no window of uid %d shown: a toplevel of its own once the broker named its app", t->id, t->uid);
        return;
    }
    if (!(t->input & kNotTouchable)) tell("dialog %d %d %d %d", t->id, t->w, t->h, t->uid);   // the broker's caption of it (the app's name), as a system dialog's
    createToplevel(t, named->second.second, named->second.first, any != nullptr ? any->toplevel : nullptr);
    if (t->input != 0) ALOGI("hwc3-wayland: task %d:%s", t->id, inputText(t->input));
    if (any != nullptr) ALOGI("hwc3-wayland: task %d: the child of task %d's window (xdg_toplevel.set_parent)", t->id, any->id);
}

// The apps' overlays (mu held; their layers' and the tasks' bounds are this frame's): each is a subsurface of the active window
// where that is a task's, cut to it, so it lies over Android's apps as on a device and never over another program. Android
// lays them out within that window (the broker's OverlayArea). Without such a window they are on no surface; for their
// apps they stay shown
void State::placeOverlays(const std::map<int32_t, std::array<int32_t, 5>>& seen) {
    auto a = tasks.find(activeTask);
    Task* active = a != tasks.end() && a->first > 0 && a->second->toplevel != nullptr && a->second->shown ? a->second.get() : nullptr;
    std::vector<Task*> on;
    for (auto& [id, t] : tasks) {
        if (!t->overlay) continue;
        const bool shows = active != nullptr && seen.count(id) != 0;
        if (t->surface != nullptr && (!shows || t->parent != active->id)) destroyToplevel(t.get());
        if (!shows) continue;
        if (t->surface == nullptr) {
            makeSurfaces(t.get(), false);
            t->sub = wl_subcompositor_get_subsurface(subcompositor, t->surface, active->surface);
            wl_subsurface_set_desync(t->sub);   // its frames do not wait for the window's
            t->parent = active->id;
            t->configured = true;
            ALOGI("hwc3-wayland: task %d: an overlay of uid %d on task %d's window%s", id, t->uid, active->id, inputText(t->input));
        }
        on.push_back(t.get());
        const int32_t x = static_cast<int32_t>(std::lround((t->x - active->x) / scale)), y = static_cast<int32_t>(std::lround((t->y - active->y) / scale));
        const int32_t left = std::max(x, 0), top = std::max(y, 0);
        const int32_t w = std::max(0, std::min(x + logical(t->w), logical(active->w)) - left), h = std::max(0, std::min(y + logical(t->h), logical(active->h)) - top);
        if (x == t->overX && y == t->overY && left - x == t->cutX && top - y == t->cutY && w == t->cutW && h == t->cutH) continue;
        if (left - x != t->cutX || top - y != t->cutY || w != t->cutW || h != t->cutH) {
            t->dirty = true;
            for (auto& [layer, p] : planes)
                if (p->task == id) p->dirty = true;
        }
        t->overX = x, t->overY = y, t->cutX = left - x, t->cutY = top - y, t->cutW = w, t->cutH = h;
        active->dirty = true;
        ALOGI("hwc3-wayland: task %d: at %d,%d on task %d's window, %dx%d of it from %d,%d within", id, x, y, active->id, w, h, t->cutX, t->cutY);
    }
    if (active == nullptr) return;
    std::stable_sort(on.begin(), on.end(), [](const Task* l, const Task* r) { return l->z < r->z; });
    std::vector<int32_t> ids;
    int32_t focus = 0;   // the topmost that takes the keys has Android's focus, as on a device
    for (const Task* t : on) {
        ids.push_back(t->id);
        if (!(t->input & kNotFocusable)) focus = t->id;
    }
    if (ids != active->over) active->over = std::move(ids), active->dirty = true;
    if (focus != overlayFocus) {
        overlayFocus = focus;
        tell("focus %d", focus != 0 ? focus : active->id);
    }
}

// a window's surfaces go (a task's removed, a window of no task gone); first the overlays on it, which are placed anew
// (placeOverlays)
void State::destroyToplevel(Task* t) {
    if (t->surface == nullptr) return;
    for (auto& [id, o] : tasks)
        if (o->sub != nullptr && o->parent == t->id) destroyToplevel(o.get());
    if (pointerTask == t) {   // the mouse tool leaves with it (the compositor's leave then names no window of a task)
        if (band == 0) pointerOut();
        pointerTask = nullptr, band = 0, hovering = false;
    }
    if (two.on && two.task == t->id) fingersEnd("its window went");   // (after the pointer: mu is held)
    if (activeTask == t->id) {
        activeTask = 0;
        seatFocus();
    }
    for (auto& [id, p] : planes)
        if (p->task == t->id) dropSurface(p.get());
    t->order.clear();
    dropSheets(t);
    if (t->decoration) zxdg_toplevel_decoration_v1_destroy(t->decoration);
    wp_viewport_destroy(t->targetViewport);
    wl_subsurface_destroy(t->targetSub);
    wl_surface_destroy(t->target);
    dropShadow(t);
    wp_viewport_destroy(t->viewport);
    if (t->exported != nullptr) zxdg_exported_v2_destroy(t->exported);
    t->exported = nullptr, t->exportHandle.clear();
    if (t->toplevel != nullptr) xdg_toplevel_destroy(t->toplevel);
    // after the toplevel: KWin keeps a window's place in its session when its toplevel goes (XdgToplevelWindow::handleRoleDestroyed),
    // only while the window is still in the session
    leaveSession(t);
    if (t->sub != nullptr) {
        wl_subsurface_destroy(t->sub);
        if (auto on = tasks.find(t->parent); on != tasks.end()) std::erase(on->second->over, t->id);
        if (overlayFocus == t->id) {
            overlayFocus = 0;
            if (activeTask > 0) tell("focus %d", activeTask);
        }
    }
    if (t->layer != nullptr) zwlr_layer_surface_v1_destroy(t->layer);
    if (t->xsurface != nullptr) xdg_surface_destroy(t->xsurface);
    wl_surface_destroy(t->surface);
    ALOGI("hwc3-wayland: task %d: %s destroyed", t->id, t->toplevel != nullptr ? "xdg_toplevel" : t->layer != nullptr ? "layer surface" : "overlay");
    t->surface = nullptr, t->xsurface = nullptr, t->toplevel = nullptr, t->sub = nullptr, t->decoration = nullptr, t->layer = nullptr;
    t->layerX = INT32_MIN, t->framed = false;
    t->viewport = nullptr, t->target = nullptr, t->targetSub = nullptr, t->targetViewport = nullptr;
    t->configured = false, t->shown = false, t->activated = false, t->subsurfaces = 0, t->margin = 0, t->dirty = true;
    t->suspended = false, t->leaving = false, t->entered = false, t->onOutputs = 0;
    updateAway(t);   // (of picture-in-picture: what comes instead is shown)
    t->parent = 0, t->over.clear();
    t->overX = t->overY = t->cutX = t->cutY = t->cutW = t->cutH = 0;
}

// The task's icon on its toplevel (mu held; applies with the toplevel's next commit): one buffer of the broker's pixels
// (wl_shm, the size the broker drew, scale 1), destroyed with the icon object once it is set (the toplevel keeps its icon)
void State::setIcon(Task* t) {
    auto it = taskIcons.find(t->id);
    if (icons == nullptr || t->toplevel == nullptr || it == taskIcons.end()) return;
    const int32_t size = it->second.size;
    wl_shm_pool* pool = wl_shm_create_pool(shm, it->second.fd.get(), size * size * 4);
    wl_buffer* buffer = wl_shm_pool_create_buffer(pool, 0, size, size, size * 4, WL_SHM_FORMAT_ARGB8888);
    xdg_toplevel_icon_v1* icon = xdg_toplevel_icon_manager_v1_create_icon(icons);
    xdg_toplevel_icon_v1_add_buffer(icon, buffer, 1);
    xdg_toplevel_icon_manager_v1_set_icon(icons, t->toplevel, icon);
    xdg_toplevel_icon_v1_destroy(icon);
    wl_buffer_destroy(buffer);
    wl_shm_pool_destroy(pool);
    ALOGI("hwc3-wayland: task %d: icon %dx%d (xdg-toplevel-icon-v1)", t->id, size, size);
}

// The first output told its state anew (done; the event thread): a new scale of it is the desktop's (init found the first),
// the display keeps its pixels. The density follows ("scale"); each window keeps its logical size: its task is resized to
// the pixels of that size at the new scale (resize, as the desktop's configure would ask), a system dialog's keeps Android's
// size (its minimal and maximal size anew). A turned output turns the display: the broker chooses the display's mode of that
// size ("display"). A new mode of the output (its pixels, its rate) is not followed: the display has the modes init found
void State::outputDone(Output* o) {
    std::scoped_lock l(mu);
    if (display != nullptr && std::any_of(tasks.begin(), tasks.end(), [](const auto& t) { return t.second->surface == nullptr; }))
        display->refresh();   // a window waits for an output (layout), also when nothing draws
    if (!outputsKnown || outputs.empty() || outputs.front().get() != o || o->width <= 0) return;
    if (std::minmax(o->width, o->height) != std::minmax(displayWidth, displayHeight)) {
        ALOGW("hwc3-wayland: the first output's mode is %dx%d now, the display keeps %dx%d", o->width, o->height, displayWidth,
              displayHeight);
    } else if (o->pixels() != outputPixels) {
        outputPixels = o->pixels();
        ALOGI("hwc3-wayland: the first output is %dx%d now: the display turns", outputPixels.first, outputPixels.second);
        tell("display %d %d", outputPixels.first, outputPixels.second);
    }
    const double now = o->desktopScale();
    if (std::fabs(now - scale) < 1e-3) return;
    const double before = scale;
    ALOGI("hwc3-wayland: the desktop's scale %.3f -> %.3f (logical %dx%d): the density follows, the windows keep their size",
          before, now, o->logicalWidth, o->logicalHeight);
    scale = now;
    tell("scale %ld", std::lround(scale * 120));
    for (auto& [id, t] : tasks) {
        if (t->surface == nullptr) continue;
        t->dirty = true;
        for (auto& [layer, p] : planes)
            if (p->task == id) p->dirty = true;
        if (t->overlay) {   // its place and size anew (placeOverlays)
        } else if (t->system()) {
            xdg_toplevel_set_min_size(t->toplevel, logical(t->w), logical(t->h));
            xdg_toplevel_set_max_size(t->toplevel, logical(t->w), logical(t->h));
        } else if (!t->maximized && !t->fullscreen && !t->tiled) {   // (the desktop's configure sizes those)
            t->askedW = std::max(1, static_cast<int32_t>(std::lround(t->w / before)));
            t->askedH = std::max(1, static_cast<int32_t>(std::lround(t->h / before)));
            resize(t.get());
        }
        if (t->shown && t->configureSerial == 0) commit(t.get());   // the window at its new logical size now
    }
}

void State::outputNamed(Output* o, const char* name) {
    std::scoped_lock l(mu);
    o->name = name;
    if (!outputsKnown || o->name != firstOutput) return;
    auto it = std::find_if(outputs.begin(), outputs.end(), [&](const auto& q) { return q.get() == o; });
    std::rotate(outputs.begin(), it, it + 1);
}

// An output was unplugged or switched off: the next one is the first then. Without any the last scale stays
void State::outputGone(uint32_t global) {
    Output* next = nullptr;
    {
        std::scoped_lock l(mu);
        auto it = std::find_if(outputs.begin(), outputs.end(), [&](const auto& q) { return q->global == global; });
        if (it == outputs.end()) return;
        if (feedbackOutput == it->get()) feedbackOutput = nullptr;
        if ((*it)->xdg != nullptr) zxdg_output_v1_destroy((*it)->xdg);
        wl_output_destroy((*it)->wl);
        const bool first = it == outputs.begin();
        outputs.erase(it);
        if (first && !outputs.empty()) next = outputs.front().get();
    }
    if (next != nullptr) outputDone(next);
}

// xdg-activation-v1: the bridge asks the compositor to activate a window only with what shows that
// the user wants it: the desktop launcher's token, or a token for the user's input in the window of the app that started
// it (its serial, the seat, that window: what the protocol asks for, xdg_activation_token_v1.set_serial/set_surface).
// Without either it asks for nothing: whether a new window takes the focus is then the compositor's policy (KWin: focus
// stealing prevention; Mutter: focus-new-windows). Called with mu held, once the task's window is configured.
void State::activateWith(Task* t) {
    auto a = asked.find(t->id);
    if (a == asked.end() || a->second.token.empty() || activation == nullptr) return;
    ALOGI("hwc3-wayland: task %d: activation with the token %s", t->id, a->second.token.c_str());
    xdg_activation_v1_activate(activation, a->second.token.c_str(), t->surface);
    asked.erase(a);
    activateId = t->id;
    activateDeadline = nowNs() + 1000000000;
}

// a token for the user's last input in the window of task by, whose app started task id: asked for at the start, as the app
// may end that window before the new one is there. grace: only within AOSP's grace period after the input. id 0: for a
// program of the desktop that the app opens, told to the broker ("token BY TOKEN", "-" for none). mu held
void State::askToken(int32_t id, int32_t by, bool grace) {
    auto it = tasks.find(by);
    if (activation == nullptr || seat == nullptr || it == tasks.end() || it->second->surface == nullptr || it->second->inputSerial == 0) {
        ALOGI("hwc3-wayland: task %d: started by task %d, no input of the user there: no activation", id, by);
        if (id == 0) tell("token %d -", by); else attention(id);
        return;
    }
    const Task* from = it->second.get();
    if (const int64_t since = nowNs() - from->inputAt; grace && since >= kStartGraceNs) {
        ALOGI("hwc3-wayland: task %d: started by task %d, no input of the user within %" PRId64 " s (the last %.1f s before): no "
              "activation", id, by, kStartGraceNs / 1000000000, static_cast<double>(since) / 1e9);
        if (id == 0) tell("token %d -", by); else attention(id);
        return;
    }
    if (id != 0) asked.try_emplace(id);
    xdg_activation_token_v1* token = xdg_activation_v1_get_activation_token(activation);
    xdg_activation_token_v1_add_listener(token, &kActivationToken, new TokenFor{this, id, by});
    xdg_activation_token_v1_set_serial(token, from->inputSerial, seat);
    xdg_activation_token_v1_set_surface(token, from->surface);
    if (auto app = told.find(id); app != told.end()) xdg_activation_token_v1_set_app_id(token, app->second.first.c_str());
    xdg_activation_token_v1_commit(token);
    wl_display_flush(dpy);
    ALOGI("hwc3-wayland: task %d: started by task %d: a token for its input (serial %u)", id, by, from->inputSerial);
}

// an activity was started into a task whose window the desktop does not show, and nothing shows that the user wants it: the
// desktop marks the window in its task bar and activates nothing (mu held). Mutter marks it for a token asked for without an
// input of the user's. KWin 6.8 grants such a token (the focus would go there) and marks the window for one it does not know;
// where no window is active it shows it
void State::attention(int32_t id) {
    auto it = tasks.find(id);
    if (activation == nullptr || it == tasks.end() || it->second->toplevel == nullptr) return;
    it->second->attention = !it->second->away;   // (it is on its way out)
    if (!it->second->away) return;
    ALOGI("hwc3-wayland: task %d: attention asked of the desktop", id);
    if (kwin) {
        xdg_activation_v1_activate(activation, "no-input", it->second->surface);
    } else {
        xdg_activation_token_v1* token = xdg_activation_v1_get_activation_token(activation);
        xdg_activation_token_v1_add_listener(token, &kActivationToken, new TokenFor{this, id, -1});
        xdg_activation_token_v1_commit(token);
    }
    wl_display_flush(dpy);
}

// Android focused a task whose window the desktop did not activate: the active window keeps the focus (DesktopTasks)
void State::refuse(int32_t id) {
    int32_t active = 0;
    for (auto& [other, t] : tasks)
        if (t->activated && !t->system()) active = other;
    if (id > 0 && active != 0 && active != id) tell("refused %d %d", id, active);
}

// the broker's lines of the clipboard (ahl.DesktopClipboard; State::selectionOffer): "clip receive N TYPE" with the write end
// of a pipe: the desktop's selection N in that type into it (wl_data_offer.receive; a selection replaced since: the pipe is
// closed, the broker reads nothing); "clip set T H U K I S TYPE" with a memfd: the world's clip as the desktop's selection, in
// this order text (T bytes), HTML (H), text/uri-list (U), its files' FileTransfer key (K) and an image of TYPE (I); a type
// with 0 bytes is not offered; S 1: a sensitive one. "clip clear": the world has no clip any more
void State::clipLine(const std::string& line) {
    uint32_t no = 0;
    char type[64];
    size_t text = 0, html = 0, uris = 0, key = 0, image = 0;
    char imageType[64] = "";
    if (sscanf(line.c_str(), "clip receive %u %63s", &no, type) == 2) {
        if (received.empty()) {
            ALOGE("hwc3-wayland: %s without its pipe", line.c_str());
            return;
        }
        ::android::base::unique_fd fd = std::move(received.front());
        received.pop_front();
        if (no != selectionNo || selectionOffer == nullptr || clipSource != nullptr) {
            ALOGI("hwc3-wayland: the desktop's selection %u is not the clipboard's any more: nothing to read", no);
            return;
        }
        wl_data_offer_receive(selectionOffer, type, fd.get());   // (the request carries a copy of the descriptor)
        ALOGI("hwc3-wayland: the broker reads the desktop's selection %u as %s", no, type);
        return;
    }
    if (line == "clip clear") {
        if (clipSource == nullptr) return;   // the desktop's selection is its own
        clipSources.erase(clipSource);
        wl_data_source_destroy(clipSource);   // the compositor's selection ends with it, whoever has the keyboard
        clipSource = nullptr;
        ALOGI("hwc3-wayland: the world's clip was cleared: the desktop's selection of it too");
        return;
    }
    int32_t secret = 0;
    if (sscanf(line.c_str(), "clip set %zu %zu %zu %zu %zu %d %63s", &text, &html, &uris, &key, &image, &secret, imageType) >= 6) {
        if (image > 0 && strncmp(imageType, "image/", 6) != 0) {
            ALOGE("hwc3-wayland: %s: no image type", line.c_str());
            return;
        }
        if (received.empty()) {
            ALOGE("hwc3-wayland: %s without its memfd", line.c_str());
            return;
        }
        auto fd = std::make_shared<::android::base::unique_fd>(std::move(received.front()));
        received.pop_front();
        struct stat sb;
        const ClipOut out{fd, text, html, uris, key, image, image > 0 ? imageType : "", secret != 0};
        if (fstat(fd->get(), &sb) != 0 || static_cast<size_t>(sb.st_size) < text + html + uris + key + image) {
            ALOGE("hwc3-wayland: %s: the memfd has not that much", line.c_str());
            return;
        }
        if (dataDevice == nullptr || !keyboardFocus) {   // Wayland: only the client with the keyboard sets the selection
            ALOGI("hwc3-wayland: the world's clip (%zu bytes of text) is not the desktop's: %s", text,
                  dataDevice == nullptr ? "the compositor has no wl_data_device_manager" : "no window of the world has the keyboard");
            return;
        }
        if (clipSource != nullptr && seatSerial == clipSerial && clipSources.count(clipSource) != 0 &&
            clipSources[clipSource].sameTypes(out)) {
            // no input since the bridge's selection was set: a compositor takes a selection only with a newer serial (Mutter),
            // so the selection there is (with the same types) gives the new clip
            clipSources[clipSource] = out;
            ALOGI("hwc3-wayland: the world's clip is the desktop's selection: %zu bytes of text%s (its selection of serial %u)",
                  text, html > 0 ? " and HTML" : "", seatSerial);
            return;
        }
        wl_data_source* s = wl_data_device_manager_create_data_source(dataDevices);
        wl_data_source_add_listener(s, &kSource, this);
        if (text > 0)
            for (const char* k : kClipTextTypes) wl_data_source_offer(s, k);
        if (html > 0) wl_data_source_offer(s, "text/html");
        if (uris > 0) wl_data_source_offer(s, "text/uri-list");
        if (key > 0) wl_data_source_offer(s, kFileTransfer);
        if (image > 0) wl_data_source_offer(s, imageType);
        if (secret != 0) wl_data_source_offer(s, kPasswordHint);
        clipSources[s] = out;
        wl_data_device_set_selection(dataDevice, s, seatSerial);   // (the one before: cancelled by the compositor)
        clipSource = s;
        clipSerial = seatSerial;
        ALOGI("hwc3-wayland: the world's clip is the desktop's selection: %zu bytes of text%s%s%s%s%s (serial %u)", text,
              html > 0 ? " and HTML" : "", uris > 0 ? ", links" : "", key > 0 ? ", files' transfer" : "",
              image > 0 ? ", image " : "", image > 0 ? imageType : "", seatSerial);
        return;
    }
    ALOGE("hwc3-wayland: %s?", line.c_str());
}

// the broker's lines of drag and drop (ahl.DesktopDrag; State::dragOffer): "drag accept N 1|0" (a window under the desktop's
// drag N takes drags), "drag receive N TYPE" with the write end of a pipe (the drag's data in that type), "drag done N 1|0"
// (its end: consumed or not); "drag start T U K" with a memfd (an app's drag that may leave its window: T bytes of text, U of
// text/uri-list, K of the key of its files' FileTransfer of the document portal), "drag icon W H X Y" with a memfd (its
// shadow, the drag that went to the desktop's icon), "drag released" (Android's drag that went to the desktop ended: the pointer's buttons go)
void State::dragLine(const std::string& line) {
    uint32_t no = 0, yes = 0;
    char type[64];
    size_t text = 0, uris = 0, key = 0;
    if (sscanf(line.c_str(), "drag accept %u %u", &no, &yes) == 2) {
        if (no != dragNo || dragOffer == nullptr) return;   // (it left meanwhile)
        wl_data_offer_accept(dragOffer, dragSerial, yes ? dragType.c_str() : nullptr);
        ALOGI("hwc3-wayland: the desktop's drag %u: %s", no, yes ? "taken by the window under it" : "no window under it takes it");
        return;
    }
    if (sscanf(line.c_str(), "drag receive %u %63s", &no, type) == 2) {
        if (received.empty()) {
            ALOGE("hwc3-wayland: %s without its pipe", line.c_str());
            return;
        }
        ::android::base::unique_fd fd = std::move(received.front());
        received.pop_front();
        wl_data_offer* o = no == dragNo ? dragOffer : dropped.count(no) != 0 ? dropped[no] : nullptr;
        if (o == nullptr) {
            ALOGI("hwc3-wayland: the desktop's drag %u is gone: nothing to read", no);
            return;
        }
        wl_data_offer_receive(o, type, fd.get());
        ALOGI("hwc3-wayland: the broker reads the desktop's drag %u as %s", no, type);
        return;
    }
    if (sscanf(line.c_str(), "drag done %u %u", &no, &yes) == 2) {
        auto it = dropped.find(no);
        if (it == dropped.end()) return;
        if (yes) wl_data_offer_finish(it->second);
        ALOGI("hwc3-wayland: the desktop's drag %u %s", no, yes ? "was taken: finished" : "was not taken");
        forgetOffer(this, it->second);
        dropped.erase(it);
        return;
    }
    int32_t iw = 0, ih = 0, ix = 0, iy = 0;
    if (sscanf(line.c_str(), "drag icon %d %d %d %d", &iw, &ih, &ix, &iy) == 4) {
        if (received.empty()) {
            ALOGE("hwc3-wayland: %s without its memfd", line.c_str());
            return;
        }
        auto fd = std::make_shared<::android::base::unique_fd>(std::move(received.front()));
        received.pop_front();
        struct stat sb;
        if (iw <= 0 || iw > 4096 || ih <= 0 || ih > 4096 || fstat(fd->get(), &sb) != 0 ||
            static_cast<size_t>(sb.st_size) < size_t{4} * static_cast<size_t>(iw) * static_cast<size_t>(ih)) {
            ALOGE("hwc3-wayland: %s: no shadow of that size in the memfd: no icon", line.c_str());
            return;
        }
        if (dragIcon == nullptr) {
            ALOGI("hwc3-wayland: an app's drag's shadow %dx%d: the desktop's drag made of it ended", iw, ih);
            return;
        }
        showDragIcon(DragIcon{fd, iw, ih, ix, iy});
        ALOGI("hwc3-wayland: an app's drag that went to the desktop: its shadow %dx%d its drag icon", iw, ih);
        return;
    }
    if (sscanf(line.c_str(), "drag start %zu %zu %zu", &text, &uris, &key) >= 2) {
        if (received.empty()) {
            ALOGE("hwc3-wayland: %s without its memfd", line.c_str());
            return;
        }
        auto fd = std::make_shared<::android::base::unique_fd>(std::move(received.front()));
        received.pop_front();
        struct stat sb;
        if (fstat(fd->get(), &sb) != 0 || static_cast<size_t>(sb.st_size) < text + uris + key) {
            ALOGE("hwc3-wayland: %s: the memfd has not that much", line.c_str());
            return;
        }
        const bool pressed = pointerTask != nullptr && buttons != 0, touched = !pressed && touches.size() == 1;
        if ((!pressed && !touched) || dataDevice == nullptr) {   // (the press ended meanwhile)
            ALOGI("hwc3-wayland: an app's drag: no press of the pointer or a finger on a window of Android's: it stays Android's");
            return;
        }
        dragOut = DragOut{fd, text, uris, key, pressed ? pointerTask->id : touches.begin()->second.task,
                          pressed ? -1 : touches.begin()->first};
        ALOGI("hwc3-wayland: an app's drag on task %d (%s) may leave its window: %zu bytes of text, %zu of links, %zu of a transfer",
              dragOut->task, pressed ? "pointer" : "touch", text, uris, key);
        return;
    }
    if (line == "drag released") {
        if (heldTouch) {
            heldTouch = false;
            touchCancel(this, touch);
        }
        if (dragHeld) releaseHeld();
        return;
    }
    ALOGE("hwc3-wayland: %s?", line.c_str());
}

// the pointer with the button held, or the finger, leaves the window of the app's drag (dragOut): the desktop's drag from the
// press, with the app's text and links; Android's drag ends without a drop (the broker, "drag out"), its button stays held until then
void State::dragOutOf(Task* t) {
    DragOut d = *dragOut;
    dragOut.reset();
    if (t == nullptr || t->id != d.task || t->pressSerial == 0) return;
    wl_data_source* s = wl_data_device_manager_create_data_source(dataDevices);
    wl_data_source_add_listener(s, &kDragSource, this);
    if (d.text > 0)
        for (const char* k : kClipTextTypes) wl_data_source_offer(s, k);
    if (d.uris > 0) wl_data_source_offer(s, "text/uri-list");
    if (d.key > 0) wl_data_source_offer(s, kFileTransfer);
    d.mark = kOwnDrag + std::to_string(arc4random()) + std::to_string(arc4random());
    wl_data_source_offer(s, d.mark.c_str());
    wl_data_source_set_actions(s, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
    dragSources[s] = d;
    // its icon: a surface of the drag's role for the app's shadow, which the broker sends as Android shows it now ("drag icon")
    dragIconGone();
    if (shm != nullptr) {
        dragIcon = wl_compositor_create_surface(compositor);
        if (viewporter != nullptr) dragIconViewport = wp_viewporter_get_viewport(viewporter, dragIcon);
    }
    wl_data_device_start_drag(dataDevice, s, t->surface, dragIcon, t->pressSerial);
    if (d.touch != -1) {
        heldTouch = true;
    } else {
        dragHeld = true;
    }
    ALOGI("hwc3-wayland: an app's drag left its window on task %d: the desktop's drag (serial %u)%s", t->id, t->pressSerial,
          dragIcon != nullptr ? ", its drag icon for its shadow" : "");
    tell("drag out");
}

// the app's shadow on the drag icon (attached after start_drag: the offset moves it from the hotspot, in logical units)
void State::showDragIcon(const DragIcon& i) {
    if (dragIconBuffer != nullptr) wl_buffer_destroy(dragIconBuffer);
    wl_shm_pool* pool = wl_shm_create_pool(shm, i.fd->get(), 4 * i.w * i.h);
    dragIconBuffer = wl_shm_pool_create_buffer(pool, 0, i.w, i.h, i.w * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    wl_surface_attach(dragIcon, dragIconBuffer, -logical(i.x), -logical(i.y));
    if (dragIconViewport != nullptr) wp_viewport_set_destination(dragIconViewport, logical(i.w), logical(i.h));
    wl_surface_damage_buffer(dragIcon, 0, 0, i.w, i.h);
    wl_surface_commit(dragIcon);
}

// the drag icon of the app's drag that went to the desktop goes with it
void State::dragIconGone() {
    if (dragIconViewport != nullptr) wp_viewport_destroy(dragIconViewport);
    if (dragIcon != nullptr) wl_surface_destroy(dragIcon);
    if (dragIconBuffer != nullptr) wl_buffer_destroy(dragIconBuffer);
    dragIcon = nullptr;
    dragIconViewport = nullptr;
    dragIconBuffer = nullptr;
}

// the buttons held for Android's drag that went to the desktop go (the pointer is elsewhere: no hover either)
void State::releaseHeld() {
    dragHeld = false;
    if (fingerOn) fingerUp();
    mouseOut();
    ALOGI("hwc3-wayland: Android's drag that went to the desktop ended: the pointer's buttons released");
}

// the broker's lines (ahl.DesktopTasks), told as soon as Android knows a task, before or after its first layers: "app ID APPID
// TITLE", the task's window is made named as its app (again: a new title); "home ID", the home task is no window of the
// desktop: it gets none, its layers make none; "removed ID", the task is gone (its window goes without
// waiting for a frame without its layers); "activate ID TOKEN", an activity was started into the task from the desktop's
// launcher or a notification with this token; "launched ID BY", an activity was started into the task by the app of task BY, the task the
// desktop had active (xdg-activation-v1, activateWith); "attention ID", one without the user (attention); "kept ID", the broker left the task's size as it was after the desktop's
// "resize" (the open configure is acknowledged now); "pointer ID touch|mouse", the left button over the task's window is a finger
// (the app's setting "mouse as touch") or the mouse; "gestures ID on|off", the app's setting "mouse shortcuts as touch
// gestures" (Ctrl + wheel: two fingers; off: the wheel); "decoration ID client|server", before "app" and when the user changes
// it: the decoration the window asks the compositor for (xdg-decoration; client: the window bar is the broker's side's, the
// bridge draws the shadow and the band); "icon ID SIZE" with a memfd of the pixels, the icon of the task's toplevels
// (setIcon); "move ID", "edge ID EDGES", "menu ID X Y", "minimize ID", "maximize ID on|off": what
// the window bar asks of the desktop (request). The bridge tells back "decoration ID client|server" (what the compositor
// does; client also without the protocol) and "state ID [maximized] [fullscreen] [tiled] [away]", "desktop PLACE MAXIMIZES W H" (tellDesktop); of a system dialog's window (ID
// < 0) "dialog ID W H" (made, a new size: display pixels), "decoration ID client|server" and "gone ID", for its caption, which
// asks "move ID"; of an app's window of no task that is a toplevel of its own "owner UID", answered "owner UID APPID TITLE"
// (the app of UID, the window's name), and its caption's as a system dialog's, "dialog ID W H UID" (the app's name)
// the broker's "ime ..." (State::textInput)
void State::textLine(const std::string& line) {
    uint32_t hint = 0, purpose = 0;
    int32_t a = 0, b = 0, c = 0, d = 0, n = 0;
    if (sscanf(line.c_str(), "ime on %u %u", &hint, &purpose) == 2) {
        const bool again = textWanted;
        textWanted = true;
        textHint = hint, textPurpose = purpose;
        textAroundKnown = textCursorKnown = false;   // a new editor (or the same one restarted): its state comes anew
        if (again && textEnabled) {   // another editor: enabled anew (text-input-v3: enable at each change of the active input)
            zwp_text_input_v3_disable(textInput);
            zwp_text_input_v3_commit(textInput);
            textCommits++;
            textEnabled = false;
        }
        textSync();
    } else if (line == "ime off") {
        textWanted = false;
        textSync();
    } else if (sscanf(line.c_str(), "ime text %n%*s %d %d", &n, &a, &b) == 2) {
        const size_t at = static_cast<size_t>(n);
        textAround = fromHex(line.substr(at, line.find(' ', at) - at));
        textCursor = a, textAnchor = b;
        textAroundKnown = true;
        textState();
    } else if (sscanf(line.c_str(), "ime cursor %d %d %d %d", &a, &b, &c, &d) == 4) {
        textCx = a, textCy = b, textCw = c, textCh = d;
        textCursorKnown = true;
        textState();
    }
}

// text input enabled while an editor is on and a window of Android's has the text input focus
void State::textSync() {
    if (textInput == nullptr) return;
    const bool want = textWanted && textSurface != nullptr;
    if (want == textEnabled) return;
    if (want) {
        zwp_text_input_v3_enable(textInput);
        textEnabled = true;
        textComposing = false;
        const Task* t = taskOf(textSurface);
        ALOGI("hwc3-wayland: text input enabled on task %d: hint 0x%x purpose %u", t ? t->id : 0, textHint, textPurpose);
        textApplied = false;
        textState();   // its state, committed with the enable
    } else {
        zwp_text_input_v3_disable(textInput);
        zwp_text_input_v3_commit(textInput);
        textCommits++;
        textEnabled = false;
        ALOGI("hwc3-wayland: text input disabled");
    }
}

// the editor's state to the compositor (text-input-v3: double-buffered, applied with the commit)
void State::textState() {
    if (!textEnabled) return;
    zwp_text_input_v3_set_content_type(textInput, textHint, textPurpose);
    if (textAroundKnown) {
        zwp_text_input_v3_set_surrounding_text(textInput, textAround.c_str(), textCursor, textAnchor);
        zwp_text_input_v3_set_text_change_cause(textInput, textApplied ? ZWP_TEXT_INPUT_V3_CHANGE_CAUSE_INPUT_METHOD
                                                                       : ZWP_TEXT_INPUT_V3_CHANGE_CAUSE_OTHER);
    }
    textApplied = false;
    const Task* t = textSurface != nullptr ? taskOf(textSurface) : nullptr;
    if (textCursorKnown && t != nullptr) {   // display pixels -> the window's surface (logical), as the pointer's inverse
        const int32_t x = static_cast<int32_t>(std::lround((textCx - t->x) / scale)) + t->margin;
        const int32_t y = static_cast<int32_t>(std::lround((textCy - t->y) / scale)) + t->margin;
        const int32_t w = std::max(1, static_cast<int32_t>(std::lround(textCw / scale)));
        const int32_t h = std::max(1, static_cast<int32_t>(std::lround(textCh / scale)));
        zwp_text_input_v3_set_cursor_rectangle(textInput, x, y, w, h);
        ALOGI("hwc3-wayland: text input: the cursor at %d,%d %dx%d on task %d", x, y, w, h, t->id);
    }
    zwp_text_input_v3_commit(textInput);
    textCommits++;
}

// what the desktop's input method did, to the world's input method (it applies it in text-input-v3's order)
void State::textDone(uint32_t serial) {
    const bool any = !textCommit.empty() || !textPreedit.empty() || textBefore != 0 || textAfter != 0 || textComposing;
    // the same preedit again and nothing else (a compositor tells the input method's state anew after each of the client's
    // commits, KWin: with an older serial): nothing changes, not applied again (it would replace the editor's composing text
    // with itself, and its new state would be told and answered again)
    const bool same = textCommit.empty() && textBefore == 0 && textAfter == 0 && textComposing && textPreedit == textShown &&
                      textBegin == textShownBegin && textEnd == textShownEnd;
    if (textEnabled && any && !same) {
        char nums[64];
        snprintf(nums, sizeof(nums), " %d %d", textBegin, textEnd);
        tellRaw("ime apply " + std::to_string(textBefore) + " " + std::to_string(textAfter) + " " + hexOf(textCommit) + " " +
                hexOf(textPreedit) + nums);
        ALOGI("hwc3-wayland: text input: done %u (%u commits): delete %u/%u bytes, commit %zu bytes, preedit %zu bytes", serial,
              textCommits, textBefore, textAfter, textCommit.size(), textPreedit.size());
        textApplied = true;
        textComposing = !textPreedit.empty();
        textShown = textPreedit, textShownBegin = textBegin, textShownEnd = textEnd;
    }
    textCommit.clear(), textPreedit.clear(), textBegin = textEnd = 0, textBefore = textAfter = 0;
}

void State::taskLine(const std::string& line) {
    if (line.rfind("clip ", 0) == 0) {
        clipLine(line);
        return;
    }
    if (line.rfind("drag ", 0) == 0) {
        dragLine(line);
        return;
    }
    if (line.rfind("ime ", 0) == 0) {
        textLine(line);
        return;
    }
    int32_t id = 0, n = 0;
    char appId[256];
    if (sscanf(line.c_str(), "system %255s %n", appId, &n) == 1) {   // the system dialogs' windows' app id and title
        std::unique_lock l(mu);
        systemAppId = appId;
        systemTitle = n > 0 ? line.c_str() + n : "";
        for (auto& [w, t] : tasks)
            if (t->system() && t->uid == 0 && t->toplevel == nullptr) createSystemToplevel(t.get());
        return;
    }
    int32_t uid = 0;
    if (sscanf(line.c_str(), "owner %d %255s %n", &uid, appId, &n) == 2) {   // the app of a uid: its windows of no task
        std::unique_lock l(mu);
        owners[uid] = {appId, n > 0 ? line.c_str() + n : ""};
        for (auto& [w, t] : tasks)
            if (t->uid == uid && t->missingSince == 0) placeAppWindow(t.get());
        return;
    }
    if (sscanf(line.c_str(), "removed %d", &id) == 1 || sscanf(line.c_str(), "home %d", &id) == 1) {
        std::unique_lock l(mu);
        told.erase(id);
        asked.erase(id);
        fingers.erase(id);
        wishes.erase(id);
        taskIcons.erase(id);
        pips.erase(id);
        exportAsked.erase(id);
        fullscreens.erase(id);
        minimized.erase(id);
        aspects.erase(id);
        sessionOf.erase(id);
        ownSizes.erase(id);
        auto it = tasks.find(id);
        if (!removed.insert(id).second && it == tasks.end()) return;   // told twice (the desktop's close, onTaskRemoved)
        if (it == tasks.end()) {
            ALOGI("hwc3-wayland: task %d: %s before its first layers", id, line.c_str());
            return;
        }
        if (it->second->window()) {   // a removed task's window
            destroyToplevel(it->second.get());
            tell("gone %d", id);
        } else {
            ALOGI("hwc3-wayland: task %d: %s, no window", id, line.c_str());
        }
        if (topTask == id) topTask = 0;
        tasks.erase(it);
        return;
    }
    if (sscanf(line.c_str(), "attention %d", &id) == 1) {
        std::unique_lock l(mu);
        attention(id);
        return;
    }
    if (sscanf(line.c_str(), "token %d", &id) == 1) {   // the app of the task opens a program of the desktop
        std::unique_lock l(mu);
        askToken(0, id, true);
        return;
    }
    if (sscanf(line.c_str(), "export %d", &id) == 1) {   // answered "exported ID HANDLE", "-" for none
        std::unique_lock l(mu);
        exportAsked.insert(id);
        auto it = tasks.find(id);
        if (exporter == nullptr) tell("exported %d -", id);
        else if (it != tasks.end()) exportWindow(it->second.get());   // else once its window is made
        return;
    }
    int32_t size = 0;
    if (sscanf(line.c_str(), "icon %d %d", &id, &size) == 2) {   // the task's icon: its pixels came with the line (a memfd)
        if (received.empty()) {
            ALOGE("hwc3-wayland: task %d: icon without its pixels", id);
            return;
        }
        ::android::base::unique_fd fd = std::move(received.front());
        received.pop_front();
        struct stat st;
        if (size < 16 || size > 512 || fstat(fd.get(), &st) != 0 || st.st_size < static_cast<off_t>(size) * size * 4) {
            ALOGE("hwc3-wayland: task %d: icon of %d px: not %d x %d pixels", id, size, size, size);
            return;
        }
        std::unique_lock l(mu);
        if (removed.count(id) != 0) return;
        taskIcons[id] = Icon{std::move(fd), size};
        auto it = tasks.find(id);
        if (it == tasks.end() || it->second->toplevel == nullptr) return;   // its toplevel gets it when it is made
        setIcon(it->second.get());
        if (it->second->configured) wl_surface_commit(it->second->surface);   // (double-buffered state)
        return;
    }
    char how[16];
    if (sscanf(line.c_str(), "decoration %d %15s", &id, how) == 2) {   // the decoration the broker asks for (the window bar)
        std::unique_lock l(mu);
        const bool client = !strcmp(how, "client");
        wishes[id] = client;
        auto it = tasks.find(id);
        if (it == tasks.end() || it->second->toplevel == nullptr || it->second->wantClient == client) return;
        it->second->wantClient = client;   // a window there is: the compositor answers (decorationConfigure, a configure)
        if (it->second->decoration != nullptr)
            zxdg_toplevel_decoration_v1_set_mode(it->second->decoration, client ? ZXDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE
                                                                                : ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
        else if (!it->second->system())   // no xdg-decoration: the window still decorates itself, whatever was asked
            tell("decoration %d client", id);
        return;
    }
    // what the broker's side of a window asks of the desktop (request): "move ID", "edge ID EDGES" (xdg_toplevel resize_edge),
    // "menu ID X Y" (task pixels), "minimize ID", "maximize ID on|off"
    int32_t a = 0, b = 0;
    char what[16];
    if (sscanf(line.c_str(), "move %d", &id) == 1 || sscanf(line.c_str(), "minimize %d", &id) == 1 ||
        sscanf(line.c_str(), "edge %d %d", &id, &a) == 2 || sscanf(line.c_str(), "menu %d %d %d", &id, &a, &b) == 3 ||
        sscanf(line.c_str(), "maximize %d %15s", &id, how) == 2) {
        sscanf(line.c_str(), "%15s", what);
        if (!strcmp(what, "maximize")) strcpy(what, strcmp(how, "off") ? "maximize" : "unmaximize");
        std::unique_lock l(mu);
        auto it = tasks.find(id);
        const bool window = it != tasks.end() && it->second->toplevel != nullptr;
        if (!strcmp(what, "minimize")) {   // the user went on before the window was there: its start is no longer wanted
            if (!window && removed.count(id) == 0) minimized.insert(id);
            if (!window || !it->second->shown) asked.erase(id);
        }
        if (it != tasks.end() && (window || strcmp(what, "minimize"))) request(it->second.get(), what, a, b);
        return;
    }
    int32_t w = 0, h = 0;
    if (int32_t dpi = 0; sscanf(line.c_str(), "minsize %d %d %d %d", &id, &w, &h, &dpi) >= 3) {   // the task's minimal size: its window's
        std::unique_lock l(mu);
        minSizes[id] = {w, h};
        if (dpi > 0) densities[id] = dpi;
        auto it = tasks.find(id);
        if (it != tasks.end() && it->second->toplevel != nullptr) {
            setMinSize(it->second.get());
            if (it->second->configured) wl_surface_commit(it->second->surface);   // (double-buffered state)
        }
        return;
    }
    double ratio = 0, lo = 0, hi = 0;
    int32_t bars = 0, orient = 0;
    const bool fixedRatio = sscanf(line.c_str(), "aspect %d %lf %d", &id, &ratio, &bars) == 3;
    const bool limits = !fixedRatio && sscanf(line.c_str(), "ratio %d %lf %lf %d %d", &id, &lo, &hi, &orient, &bars) == 5;
    if (fixedRatio || limits || sscanf(line.c_str(), "aspect %d -", &id) == 1) {
        std::unique_lock l(mu);   // an app's aspect ratio or its limits (keepAspect), "-": none
        if (fixedRatio && ratio > 0) aspects[id] = {ratio, 0, 0, bars, 0};
        else if (limits && (lo > 0 || hi > 0 || orient > 0)) aspects[id] = {0, lo, hi, bars, orient};
        else aspects.erase(id);
        auto it = tasks.find(id);
        if (it == tasks.end() || aspects.count(id) == 0) return;
        Task* t = it->second.get();   // the desktop's last size anew at the ratio and bars told now (while resized: with its answer)
        if (!t->configured || t->toplevel == nullptr || t->boxW <= 0 || t->maximized || t->fullscreen || t->tiled) return;
        t->askedW = t->boxW, t->askedH = t->boxH;
        keepAspect(t);
        resize(t);
        return;
    }
    if (sscanf(line.c_str(), "fullscreen %d", &id) == 1) {   // before "app": its window asks for fullscreen from the start
        std::unique_lock l(mu);
        fullscreens.insert(id);
        return;
    }
    char sid[256];
    char whose[8];
    if (const int n = sscanf(line.c_str(), "session %d %255s %7s", &id, sid, whose); n >= 2) {   // before "app": the app's session of the desktop
        std::unique_lock l(mu);
        sessionOf[id] = sid;
        if (n == 3 && !strcmp(whose, "own")) ownSizes.insert(id);
        return;
    }
    if (sscanf(line.c_str(), "pip %d %15s", &id, how) == 2) {   // the task in picture-in-picture (on) or out of it (off)
        std::unique_lock l(mu);
        const bool on = strcmp(how, "on") == 0;
        if (on == (pips.count(id) != 0)) return;
        if (on) pips.insert(id); else pips.erase(id);
        auto it = tasks.find(id);
        auto named = told.find(id);
        if (it == tasks.end() || named == told.end() || !it->second->window() || layerShell == nullptr) {
            ALOGI("hwc3-wayland: task %d: picture-in-picture %s%s", id, how, layerShell == nullptr ? " (its toplevel stays)" : "");
            return;
        }
        ALOGI("hwc3-wayland: task %d: picture-in-picture %s: its window anew", id, how);
        destroyToplevel(it->second.get());   // (a toplevel becomes a layer, or back)
        makeWindow(it->second.get(), named->second.second, named->second.first);
        return;
    }
    if (sscanf(line.c_str(), "pointer %d %15s", &id, how) == 2) {   // the app's left button: "touch" (a finger) or "mouse"
        if (!strcmp(how, "touch")) fingers.insert(id); else fingers.erase(id);
        return;
    }
    if (sscanf(line.c_str(), "frames %d %15s", &id, how) == 2) {   // a window's frames told ("on") or not ("off")
        std::scoped_lock l(mu);
        auto it = tasks.find(id);
        if (it == tasks.end()) return;
        Task* t = it->second.get();
        t->framesWatched = strcmp(how, "on") == 0;
        t->framesShown.clear(), t->framesLatency.clear();
        t->framesCount = 0, t->framesDiscarded = 0, t->framesToldAt = nowNs(), t->inputWaiting = 0;
        return;
    }
    if (sscanf(line.c_str(), "gestures %d %15s", &id, how) == 2) {   // the app's mouse shortcuts as touch gestures: "on", "off"
        if (!strcmp(how, "off")) noShortcuts.insert(id); else noShortcuts.erase(id);
        ALOGI("hwc3-wayland: task %d: the mouse's shortcuts %s touch gestures", id, strcmp(how, "off") ? "are" : "are no");
        if (two.on && two.task == id && wheelGesture.on && strcmp(how, "off") == 0) fingersEnd("the app's shortcuts are off");
        return;
    }
    if (sscanf(line.c_str(), "applied %d", &id) == 1) {   // the task has the size told: the desktop's next one, if any
        std::unique_lock l(mu);
        auto it = tasks.find(id);
        if (it == tasks.end() || !it->second->resizing) return;
        it->second->resizing = false;   // the app's frame at that size answers the configure (commit)
        resize(it->second.get());
        return;
    }
    if (sscanf(line.c_str(), "kept %d", &id) == 1) {   // the broker left the task's size as it was: the configure's answer
        std::unique_lock l(mu);
        auto it = tasks.find(id);
        if (it == tasks.end()) return;
        Task* t = it->second.get();
        if (t->resizing) {   // answered: the desktop's latest size, if it asked for another one meanwhile
            t->resizing = false;
            resize(t);
        }
        if (t->configureSerial == 0 || t->resizing) return;   // (a newer size is under way: its frame answers the configure)
        if (t->awaitsSize != 0) {
            configureFirst(t, t->configureSerial);
            commitFirst(t);
            return;
        }
        xdg_surface_ack_configure(t->xsurface, t->configureSerial);
        t->configureSerial = 0;
        if (t->shown) commit(t);
        return;
    }
    char token[256];
    int32_t by = 0;
    const bool withToken = sscanf(line.c_str(), "activate %d %255s", &id, token) == 2;
    if (withToken || sscanf(line.c_str(), "launched %d %d", &id, &by) == 2) {
        std::unique_lock l(mu);
        if (removed.count(id) != 0) return;
        minimized.erase(id);
        if (!withToken) {
            if (asked.count(id) == 0) askToken(id, by, true);   // the launcher's token is the stronger word
            return;
        }
        asked[id].token = token;
        auto it = tasks.find(id);
        if (it != tasks.end() && it->second->configured) activateWith(it->second.get());   // a task brought to the front
        return;
    }
    if (sscanf(line.c_str(), "app %d %255s %n", &id, appId, &n) == 2) {
        std::unique_lock l(mu);
        auto it = tasks.find(id);
        const std::string title = n > 0 ? line.c_str() + n : "";
        if (removed.count(id) != 0) return;
        told[id] = {appId, title};
        if (it == tasks.end()) {   // its window is made with its first layers (layout)
            ALOGI("hwc3-wayland: task %d: app %s \"%s\" before its first layers, at monotonic %" PRId64 " ms", id, appId,
                  title.c_str(), nowNs() / 1000000);
            return;
        }
        Task* t = it->second.get();
        ALOGI("hwc3-wayland: task %d: app %s \"%s\" %.1f ms after its first layers", id, appId, title.c_str(),
              static_cast<double>(nowNs() - t->seenAt) / 1e6);
        if (!t->window()) {
            makeWindow(t, title, appId);
        } else if (t->toplevel != nullptr) {   // a new title (its task description)
            xdg_toplevel_set_app_id(t->toplevel, appId);
            t->appId = appId;
            setTitle(t->toplevel, title);
        }
    }
}

// which task is where: SurfaceFlinger's layers carry their task's id (frameworks/native the-windows-a-host-shows-tasks-in, Layer::getTaskId), a system
// dialog's layers their window (windowOf). A task is its bounds from SurfaceFlinger (WindowManager's, frameworks/native the-windows-a-host-shows-tasks-in,
// Layer::getTaskBounds), whichever of its layers a frame has (an activity made again has no layer for a frame: its window
// keeps its size); a system dialog the bounds of its layers' display frames. On the display: left, top, right, bottom, and
// the highest z of its layers
std::map<int32_t, std::array<int32_t, 5>> State::bounds(Display* display) const {
    std::map<int32_t, std::array<int32_t, 5>> seen;
    for (Layer* layer : display->getOrderedLayers()) {
        const int32_t id = windowOf(layer);
        if (id == 0 || removed.count(id) != 0) continue;
        common::Rect f = id > 0 ? layer->getTaskBounds() : layer->getDisplayFrame();   // within the display: wp_viewport's source must be
        f.left = std::max(f.left, 0), f.top = std::max(f.top, 0), f.right = std::min(f.right, displayWidth), f.bottom = std::min(f.bottom, displayHeight);
        if (f.right <= f.left || f.bottom <= f.top) continue;
        auto [it, fresh] = seen.try_emplace(id, std::array<int32_t, 5>{f.left, f.top, f.right, f.bottom, layer->getZOrder()});
        if (fresh) continue;
        auto& b = it->second;
        b = {std::min(b[0], f.left), std::min(b[1], f.top), std::max(b[2], f.right), std::max(b[3], f.bottom),
             std::max(b[4], layer->getZOrder())};
    }
    return seen;
}

// A task seen the first time gets its toplevel once the broker told its app (now, or later in taskLine); one without layers
// in the frames of kGoneAfterNs is hidden (loop): its window keeps its last frame until its layers come again (Android shows
// the task again: the task above it went, or the desktop's activation or a start brought it to the front). A task hidden
// before it had a window gets one with the name told when its layers come. Android's top task is the one with the highest layer.
void State::layout(Display* display, int64_t now) {
    const std::map<int32_t, std::array<int32_t, 5>> seen = bounds(display);
    std::set<int32_t> beyond;   // the tasks whose bounds the display does not hold
    std::map<int32_t, std::set<int32_t>> uids;   // the app uids of each window's layers (frameworks/native the-windows-a-host-shows-tasks-in)
    std::set<int32_t> overlays;                  // the windows of no task of an overlay's type
    std::map<int32_t, uint32_t> inputs;          // a window of no task: the input flags all of its app's layers have
    for (Layer* layer : display->getOrderedLayers()) {
        const int32_t id = windowOf(layer);
        if (const auto f = layer->getTaskBounds(); id > 0 && (f.right > displayWidth || f.bottom > displayHeight)) beyond.insert(id);
        if (id != 0 && appUid(layer->getOwnerUid())) uids[id].insert(layer->getOwnerUid());
        if (id < 0 && appUid(layer->getOwnerUid())) {
            auto [in, first] = inputs.try_emplace(id, layer->getWindowInput());
            if (!first) in->second &= layer->getWindowInput();
            if (overlayType(layer->getWindowType())) overlays.insert(id);
        }
    }
    for (auto& [id, t] : tasks)
        if (seen.count(id) == 0 && t->missingSince == 0) t->missingSince = now;
    int32_t top = 0, topZ = INT32_MIN;
    for (auto& [id, b] : seen) {
        auto& t = tasks[id];
        const bool fresh = t == nullptr;
        if (fresh) {
            t = std::make_unique<Task>();
            t->st = this;
            t->id = id;
            t->seenAt = now;
        }
        // SurfaceFlinger turns the display a few frames before WindowManager sizes the tasks: cut to the turned display the old
        // bounds would answer the desktop's configure with a size nobody asked for
        // or its bounds are the new size already, cut to the display before the turn (two turns within a few frames)
        const int32_t w = b[2] - b[0], h = b[3] - b[1];
        const int32_t aw = static_cast<int32_t>(std::lround(t->askedW * scale)), ah = static_cast<int32_t>(std::lround(t->askedH * scale));
        const bool cut = (w != aw || h != ah) && w == std::min(aw, displayHeight) && h == std::min(ah, displayWidth);
        t->stale = !fresh && (beyond.count(id) != 0 || cut) && now - turnedAt < kTurnNs;
        if (t->stale) {
            t->missingSince = 0;
            continue;
        }
        const int32_t x = b[0], y = b[1];
        if (fresh || x != t->x || y != t->y || b[2] - x != t->w || b[3] - y != t->h) {
            ALOGI("hwc3-wayland: task %d at %d,%d %dx%d", id, x, y, b[2] - x, b[3] - y);
            t->dirty = true;
            for (auto& [layer, p] : planes)   // their places are relative to the task's
                if (p->task == id) p->dirty = true;
        }
        const bool resized = b[2] - x != t->w || b[3] - y != t->h;
        t->x = x, t->y = y, t->w = b[2] - x, t->h = b[3] - y, t->z = b[4], t->missingSince = 0;
        if (auto u = uids.find(id); u != uids.end()) t->uids = u->second;
        // a window of no task of an app's uid (one owner per window: WindowManager's of its content) is the app's; a system
        // dialog's type with it is an app's too (TYPE_SYSTEM_ALERT of an app of target SDK < 26)
        if (fresh && id < 0 && !t->uids.empty()) t->uid = *t->uids.begin(), t->overlay = overlays.count(id) != 0;
        if (auto in = inputs.find(id); t->uid != 0 && in != inputs.end() && in->second != t->input) {
            // its decoration is the one it was made with; what it takes follows at once
            if (!fresh) ALOGI("hwc3-wayland: task %d: input flags%s (were %u)", id, inputText(in->second), t->input);
            t->input = in->second;
            if (t->surface != nullptr) { inputRegion(t.get()); t->dirty = true; }
        }
        if (t->awaitsSize != 0 && resized) {   // the size restored, or the one Android gave it: this frame is its window's first
            t->resizing = false;
            configureFirst(t.get(), t->configureSerial);
        }
        if (t->hidden) {   // Android shows the hidden task again: its window shows its frames again
            t->hidden = false;
            ALOGI("hwc3-wayland: task %d: layers again, its window shows them", id);
            tell("shown %d", id);
        }
        if (t->system() && t->toplevel != nullptr && resized) {   // Android's new size (createToplevel)
            xdg_toplevel_set_min_size(t->toplevel, logical(t->w), logical(t->h));
            xdg_toplevel_set_max_size(t->toplevel, logical(t->w), logical(t->h));
            if (t->uid == 0) tell("dialog %d %d %d", id, t->w, t->h);
            else if (!(t->input & kNotTouchable)) tell("dialog %d %d %d %d", id, t->w, t->h, t->uid);
        }
        if (t->uid != 0) {   // an app's window of no task: placed below, once its app's windows are known in this frame
            if (fresh)
                ALOGI("hwc3-wayland: task %d: a window of no task of uid %d, first layers at monotonic %" PRId64 " ms", id, t->uid,
                      now / 1000000);
        } else if (fresh) {   // no window before the broker told its app: the home task gets none
            auto named = told.find(id);
            if (t->system()) {   // a dialog of the system: no broker's word on it, the system's app id
                ALOGI("hwc3-wayland: task %d: a system dialog of no task, first layers at monotonic %" PRId64 " ms", id,
                      now / 1000000);
                createSystemToplevel(t.get());
            } else if (named != told.end()) {
                ALOGI("hwc3-wayland: task %d: first layers at monotonic %" PRId64 " ms, its app told before", id, now / 1000000);
                makeWindow(t.get(), named->second.second, named->second.first);
            } else {
                ALOGI("hwc3-wayland: task %d: first layers at monotonic %" PRId64 " ms, waiting for the broker to tell its app",
                      id, now / 1000000);
            }
        }
        if (auto named = told.find(id); !fresh && id > 0 && t->surface == nullptr && named != told.end() && !outputs.empty()) {
            ALOGI("hwc3-wayland: task %d: its window again", id);   // (the desktop had taken its layer away)
            makeWindow(t.get(), named->second.second, named->second.first);
        }
        if (id > 0 && b[4] > topZ) topZ = b[4], top = id;
    }
    for (auto& [id, t] : tasks)   // when it comes, and anew when its parent's window went
        if (t->uid != 0 && seen.count(id) != 0) placeAppWindow(t.get());
    placeOverlays(seen);
    if (top != 0 && top != topTask) {   // Android brought a task to the front: the desktop decides (activation)
        topTask = top;
        Task* t = tasks[top].get();
        // without a word from the broker how (activateWith), nothing shows that the user wants it: no activation
        if (t->configured && !t->activated && activateId != top && asked.count(top) == 0) refuse(top);
    }
}

// Which of a task's layers the desktop composes: each as a wl_subsurface of its task's
// window, so a window shows the layers of its task and nothing else, wherever the tasks lie on the display. A layer stays
// in SurfaceFlinger's client target (the reason, else nullptr) when SurfaceFlinger composes it itself (shadows, blur and
// the like), when a subsurface cannot show it the same (core Wayland with its buffer transform, wp_viewporter, linux-dmabuf
// and, where the compositor has them, alpha-modifier-v1 for a plane alpha and color-representation-v1 for a YCbCr buffer's
// matrix and range, its dataspace's: no coverage blending, no colour transform, a place off the desktop's logical pixels at
// a fractional scale, a format the compositor does not take, a plane alpha without alpha-modifier-v1, a YCbCr buffer without
// color-representation-v1, of 10 bits or of a matrix and range it does not take), or when it lies over such a layer of its task (the
// client target is the window's top surface).
const char* State::clientReason(Layer* layer, const std::array<int32_t, 5>& task, const std::vector<common::Rect>& below) const {
    const Composition type = layer->getCompositionType();
    if (type == Composition::CLIENT) return "SurfaceFlinger composes it";
    const common::Rect f = layer->getDisplayFrame();
    for (const common::Rect& c : below)
        if (f.left < c.right && c.left < f.right && f.top < c.bottom && c.top < f.bottom) return "over a layer in the client target";
    const auto whole = [this](int32_t pixels) { return std::fabs(pixels / scale - std::round(pixels / scale)) < 1e-3; };
    const int32_t w = f.right - f.left, h = f.bottom - f.top;
    if (!whole(f.left - task[0]) || !whole(f.top - task[1]) || (w != task[2] - task[0] && !whole(w)) ||
        (h != task[3] - task[1] && !whole(h)))
        return "off the desktop's logical pixels";
    if (type == Composition::SOLID_COLOR) return nullptr;
    if (type != Composition::DEVICE) return "its composition type";
    if (layer->getPlaneAlpha() < 1.0f && alphaModifier == nullptr) return "a plane alpha (the compositor has no alpha-modifier-v1)";
    if (layer->getBlendMode() == common::BlendMode::COVERAGE) return "coverage blending";
    if (const auto& m = layer->getColorTransform()) {
        for (size_t i = 0; i < 16; i++)
            if (std::fabs((*m)[i] - (i % 5 == 0 ? 1.0f : 0.0f)) > 1e-6f) return "a colour transform";
    }
    const buffer_handle_t handle = layer->getBuffer().getBuffer();
    if (handle == nullptr) return "no buffer";
    const auto* ch = reinterpret_cast<const cros_gralloc_handle*>(handle);
    const uint32_t format = layer->getBlendMode() == common::BlendMode::NONE ? opaqueFormat(ch->format) : ch->format;
    if (inSharedMemory(ch)) {
        if (isYcbcr(ch->format)) return "a YCbCr buffer in shared memory";
        if (shmFormats.count(format) == 0 && exchangedFormat(format) == 0) return "a format the compositor does not take";
        if (ch->offsets[0] + uint64_t{ch->strides[0]} * ch->height > INT32_MAX) return "larger than a wl_shm buffer";
    } else if (isYcbcr(ch->format)) {
        // the desktop is not told a buffer's transfer, and KWin shows one of 10 bits with another than an SDR video's
        if (ch->format == DRM_FORMAT_P010) return "a YCbCr buffer of 10 bits (its transfer is not told to the compositor)";
        if (colorReps == nullptr) return "a YCbCr buffer (the compositor has no color-representation-v1)";
        const auto cr = ycbcrOf(layer->getDataspace());
        if (cr.first == 0 || ycbcrTaken.count(cr) == 0) return "a YCbCr buffer of a matrix and range the compositor does not take";
    }
    if (!inSharedMemory(ch) && formats.count({format, ch->format_modifier}) == 0) return "a format the compositor does not take";
    if (auto r = refused.find(layer->getId()); r != refused.end()) {
        BufferKey key;
        if (r->second.size() >= kRefusedMost || !keyOf(ch, layer->getBlendMode() == common::BlendMode::NONE, &key) ||
            r->second.count(key) != 0)
            return "the compositor refused its buffer";
    }
    const common::FRect c = layer->getSourceCrop();
    if (c.left < 0 || c.top < 0 || c.right > ch->width || c.bottom > ch->height || c.right - c.left < 1 || c.bottom - c.top < 1)
        return "a source crop outside its buffer";
    return nullptr;
}

bool State::makePixel(Pixel* p) {
    ::android::base::unique_fd fd(memfd_create("ahl-pixel", MFD_CLOEXEC));
    if (!fd.ok() || ftruncate(fd.get(), sizeof(uint32_t)) != 0) return false;
    void* at = mmap(nullptr, sizeof(uint32_t), PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0);
    if (at == MAP_FAILED) return false;
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), sizeof(uint32_t));
    p->wl = wl_shm_pool_create_buffer(pool, 0, 1, 1, sizeof(uint32_t), WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    p->at = static_cast<uint32_t*>(at);
    *p->at = 0;
    return true;
}

bool State::keyOf(const cros_gralloc_handle* ch, bool opaque, BufferKey* key) {
    if (ch->num_planes == 0 || ch->num_planes > DRV_MAX_PLANES) return false;
    key->planes = ch->num_planes, key->width = ch->width, key->height = ch->height;
    key->format = opaque ? opaqueFormat(ch->format) : ch->format, key->modifier = ch->format_modifier;
    for (uint32_t i = 0; i < ch->num_planes; i++) {
        struct stat st{};
        if (fstat(ch->fds[i], &st) != 0) return false;
        key->inodes[i] = st.st_ino, key->strides[i] = ch->strides[i], key->offsets[i] = ch->offsets[i];
    }
    return true;
}

// the wl_buffer of a buffer in shared memory: of its own memory, or of a copy where the compositor does not take its format.
// Neither in b if it cannot be had
void State::importShm(Buffer* b) {
    const BufferKey& k = b->key;
    const bool direct = shmFormats.count(k.format) != 0;
    const uint32_t format = direct ? k.format : exchangedFormat(k.format);
    const uint64_t stride = direct ? k.strides[0] : uint64_t{k.width} * 4, offset = direct ? k.offsets[0] : 0;
    const uint64_t size = offset + stride * k.height;
    if (format == 0 || k.planes != 1 || size == 0 || size > INT32_MAX) return;
    ::android::base::unique_fd copy;
    if (!direct) {
        copy.reset(memfd_create("ahl-exchanged", MFD_CLOEXEC));
        void* at = copy.ok() && ftruncate(copy.get(), static_cast<off_t>(size)) == 0
                           ? mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, copy.get(), 0)
                           : MAP_FAILED;
        if (at == MAP_FAILED) return;
        b->exchanged = static_cast<uint32_t*>(at), b->exchangedSize = size;
    }
    wl_shm_pool* pool = wl_shm_create_pool(shm, direct ? b->fd.get() : copy.get(), static_cast<int32_t>(size));
    b->wl = wl_shm_pool_create_buffer(pool, static_cast<int32_t>(offset), static_cast<int32_t>(k.width), static_cast<int32_t>(k.height),
                                      static_cast<int32_t>(stride),
                                      format == DRM_FORMAT_ARGB8888   ? WL_SHM_FORMAT_ARGB8888
                                      : format == DRM_FORMAT_XRGB8888 ? WL_SHM_FORMAT_XRGB8888
                                                                      : format);
    wl_shm_pool_destroy(pool);
    byWl[b->wl] = b;
    wl_buffer_add_listener(b->wl, &kBuffer, this);
    ALOGI("hwc3-wayland: buffer %ux%u fourcc %.4s in shared memory%s", k.width, k.height, reinterpret_cast<const char*>(&k.format),
          direct ? "" : ", copied with red and blue exchanged: the compositor does not take it");
}

// the copy of a buffer (importShm) as the buffer is now
void State::exchange(Buffer* b) {
    if (b->exchanged == nullptr) return;
    const auto from = reader.read(0, readable(b), 0, 0, b->key.width, b->key.height);
    if (from.px == nullptr) return;
    for (uint32_t y = 0; y < b->key.height; y++)
        copyPixels(b->exchanged + size_t{y} * b->key.width, from.px + y * from.stride, b->key.width, true);
}

// the wl_buffer of a gralloc buffer (the handle of a buffer differs between imports), asked for once
State::Buffer* State::import(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const cros_gralloc_handle* ch, bool opaque, int64_t layer) {
    BufferKey key;
    if (!keyOf(ch, opaque, &key)) return nullptr;
    auto& b = (*cache)[key];
    if (b != nullptr) {
        b->used = frames;
        return b.get();
    }
    b = std::make_unique<Buffer>();
    b->key = key;
    b->used = frames;
    b->layer = layer;
    b->fd.reset(dup(ch->fds[0]));   // keeps the inode, and gives the buffer's fences
    if (inSharedMemory(ch)) {
        importShm(b.get());
        if (b->wl == nullptr && layer >= 0) {   // SurfaceFlinger composes it, as with a refused one
            refused[layer].insert(key);
            if (display != nullptr) display->refresh();
        }
        return b.get();
    }
    if (dmabuf == nullptr) {
        ALOGE("hwc3-wayland: the compositor has no linux-dmabuf for a buffer of the GPU: it is not shown");
        return b.get();
    }
    zwp_linux_buffer_params_v1* params = b->params = zwp_linux_dmabuf_v1_create_params(dmabuf);
    asking[params] = b.get();
    zwp_linux_buffer_params_v1_add_listener(params, &kBufferParams, this);
    for (uint32_t i = 0; i < ch->num_planes; i++)
        zwp_linux_buffer_params_v1_add(params, ch->fds[i], i, ch->offsets[i], ch->strides[i],
                                       static_cast<uint32_t>(ch->format_modifier >> 32),
                                       static_cast<uint32_t>(ch->format_modifier & 0xffffffff));
    zwp_linux_buffer_params_v1_create(params, static_cast<int32_t>(ch->width), static_cast<int32_t>(ch->height), key.format, 0);
    return b.get();
}

void State::dropSurface(Plane* p) {
    if (p->surface == nullptr) return;
    if (p->alphaSurface != nullptr) wp_alpha_modifier_surface_v1_destroy(p->alphaSurface);
    if (p->colorSurface != nullptr) wp_color_representation_surface_v1_destroy(p->colorSurface);
    p->alphaSurface = nullptr, p->colorSurface = nullptr;
    wp_viewport_destroy(p->viewport);
    wl_subsurface_destroy(p->sub);
    wl_surface_destroy(p->surface);
    p->surface = nullptr, p->sub = nullptr, p->viewport = nullptr, p->attached = nullptr;
    p->dirty = true;
}

void State::dropBuffer(Buffer* b) {
    if (b->params != nullptr) asking[b->params] = nullptr;
    if (b->wl == nullptr) return;
    byWl.erase(b->wl);
    wl_buffer_destroy(b->wl);
}

void State::dropBuffers(Plane* p) {
    for (auto& [key, b] : p->buffers) dropBuffer(b.get());
    p->buffers.clear();
    p->current = p->attached = nullptr;
}

// The buffers no window shows and none will: of another size or format than the one in use (its queue made new ones), or not used
// for long. Each keeps its memory, also after its queue let go of it
void State::dropUnused(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const Buffer* use, const Buffer* attached) {
    if (use == nullptr) return;
    std::erase_if(*cache, [&](const auto& e) {
        Buffer* b = e.second.get();
        if (b == use || b == attached || b->busy) return false;
        if (b->key.width == use->key.width && b->key.height == use->key.height && b->key.format == use->key.format &&
            frames - b->used < kUnusedFrames)
            return false;
        dropBuffer(b);
        return true;
    });
}

// what SurfaceFlinger gave for a layer the desktop composes, into its plane (mu held); a buffer that another one replaced
// goes to `replaced` (its release fence, presentDisplay)
void State::update(Plane* p, Layer* layer, std::vector<std::pair<int64_t, Buffer*>>* replaced) {
    const int32_t task = windowOf(layer);
    if (p->task != task) {   // a subsurface belongs to one window
        dropSurface(p);
        for (int32_t id : {p->task, task}) {
            auto it = tasks.find(id);
            if (it != tasks.end()) it->second->dirty = true;
        }
        p->task = task;
    }
    const common::Rect f = layer->getDisplayFrame();
    if (f != p->frame || layer->getZOrder() != p->z) p->frame = f, p->z = layer->getZOrder(), p->dirty = true;
    if (layer->getCompositionType() == Composition::SOLID_COLOR) {
        const Color c = layer->getColor();
        const float a = std::clamp(c.a * layer->getPlaneAlpha(), 0.0f, 1.0f);
        const auto part = [a](float v) { return static_cast<uint32_t>(std::lround(std::clamp(v, 0.0f, 1.0f) * a * 255)); };
        const uint32_t argb = (part(1.0f) << 24) | (part(c.r) << 16) | (part(c.g) << 8) | part(c.b);
        if (!p->colour || argb != p->argb) p->dirty = true;
        if (!p->colour) dropBuffers(p);
        p->colour = true, p->argb = argb;
    } else {
        const auto* ch = reinterpret_cast<const cros_gralloc_handle*>(layer->getBuffer().getBuffer());
        const bool opaque = layer->getBlendMode() == common::BlendMode::NONE;
        if (p->colour || opaque != p->opaque) dropBuffers(p);
        p->colour = false, p->opaque = opaque;
        Buffer* b = import(&p->buffers, ch, opaque, layer->getId());
        if (b != nullptr && b != p->current) {
            if (p->current != nullptr) replaced->emplace_back(layer->getId(), p->current);
            exchange(b);
            p->current = b, p->dirty = true;
        }
        const common::FRect c = layer->getSourceCrop();
        if (c != p->crop) p->crop = c, p->dirty = true;
        if (ch != nullptr && (ch->width != p->bufferWidth || ch->height != p->bufferHeight))
            p->bufferWidth = ch->width, p->bufferHeight = ch->height, p->dirty = true;
        const auto cr = ch != nullptr && isYcbcr(ch->format) ? ycbcrOf(layer->getDataspace()) : std::pair<uint32_t, uint32_t>{0, 0};
        if (cr.first != p->coefficients || cr.second != p->range) {
            ALOGI("hwc3-wayland: layer %" PRId64 ": YCbCr matrix %u range %u (color-representation-v1; dataspace 0x%x)",
                  layer->getId(), cr.first, cr.second, static_cast<uint32_t>(layer->getDataspace()));
            p->coefficients = cr.first, p->range = cr.second, p->dirty = true;
        }
        const common::Transform transform = layer->getTransform();
        const float alpha = std::clamp(layer->getPlaneAlpha(), 0.0f, 1.0f);
        if (transform != p->transform || alpha != p->alpha) {
            if (transform != p->transform)
                ALOGI("hwc3-wayland: layer %" PRId64 ": buffer transform %d (Wayland's %u)", layer->getId(),
                      static_cast<int32_t>(transform), waylandTransform(transform));
            if ((alpha < 1.0f) != (p->alpha < 1.0f))   // (not each step of an animation)
                ALOGI("hwc3-wayland: layer %" PRId64 ": plane alpha %.2f (alpha-modifier-v1)", layer->getId(),
                      static_cast<double>(alpha));
            p->transform = transform, p->alpha = alpha, p->dirty = true;
        }
    }
    if (p->dirty) {
        auto it = tasks.find(task);
        if (it != tasks.end()) it->second->dirty = true;
    }
}

// The client target to read its pixels, nullptr if they are not 32 bits a pixel or neither the CPU nor the GPU can read it (mu held)
BufferReader::Source* State::readable(Buffer* b) {
    switch (b->key.format) {
        case DRM_FORMAT_ABGR8888: case DRM_FORMAT_XBGR8888: case DRM_FORMAT_ARGB8888: case DRM_FORMAT_XRGB8888: break;
        default: return nullptr;
    }
    if (b->source == nullptr && !b->unreadable) {
        b->source = reader.open(b->fd.get(), b->key.width, b->key.height, b->key.modifier, b->key.offsets[0], b->key.strides[0]);
        b->unreadable = b->source == nullptr;
        if (b->unreadable) ALOGW("hwc3-wayland: a client target that cannot be read: windows show other windows' layers over them");
    }
    return b->source.get();
}

void State::dropSheets(Task* t) {
    if (t->sheets == nullptr) return;
    for (Buffer& b : t->sheets->buffers) dropBuffer(&b);
    t->sheets = nullptr, t->separated = false;
}

// SurfaceFlinger has one client target for the display, where Android's tasks lie over each other while the desktop shows
// their windows side by side. Where a layer of another window is in this window's part of it (mu held), the window gets a copy
// without it: transparent where the window has no such layer itself, and the last pixels it had where the other one covers its
// own layer (NAMED LIMIT: that part stands still until it is uncovered). before: the client target it showed until now
void State::separate(Task* t, Buffer* target, Buffer* before) {
    const bool was = t->separated;
    t->separated = false;
    if (t->surface == nullptr || t->w <= 0 || t->h <= 0) return;
    const auto clip = [t](const common::Rect& f) {
        return common::Rect{std::clamp(f.left - t->x, 0, t->w), std::clamp(f.top - t->y, 0, t->h),
                            std::clamp(f.right - t->x, 0, t->w), std::clamp(f.bottom - t->y, 0, t->h)};
    };
    std::vector<ClientLayer> in;
    std::vector<int32_t> xs{0, t->w}, ys{0, t->h};
    bool others = false;
    for (const ClientLayer& c : clientLayers) {
        const common::Rect f = clip(c.frame);
        if (f.left >= f.right || f.top >= f.bottom) continue;
        in.push_back({c.window, f, c.opaque});
        others |= c.window != t->id;
        xs.insert(xs.end(), {f.left, f.right}), ys.insert(ys.end(), {f.top, f.bottom});
    }
    BufferReader::Source* from = others ? readable(target) : nullptr;
    if (from == nullptr) {
        if (t->sheets != nullptr && !was && std::none_of(std::begin(t->sheets->buffers), std::end(t->sheets->buffers), [](const Buffer& b) { return b.busy; }))
            dropSheets(t);
        return;
    }
    // whose each cell between the layers' edges is
    enum Cell : uint8_t { kFree, kOwn, kCovered, kOther };
    for (auto* v : {&xs, &ys}) std::sort(v->begin(), v->end()), v->erase(std::unique(v->begin(), v->end()), v->end());
    const size_t columns = xs.size() - 1, rows = ys.size() - 1;
    std::vector<Cell> cells(columns * rows, kFree);
    const auto at = [](const std::vector<int32_t>& v, int32_t x) { return static_cast<size_t>(std::lower_bound(v.begin(), v.end(), x) - v.begin()); };
    for (const ClientLayer& c : in)
        for (size_t y = at(ys, c.frame.top), y1 = at(ys, c.frame.bottom); y < y1; y++)
            for (size_t x = at(xs, c.frame.left), x1 = at(xs, c.frame.right); x < x1; x++) {
                Cell& cell = cells[y * columns + x];
                if (c.window != t->id) cell = cell == kOwn || cell == kCovered ? kCovered : kOther;
                else if (cell != kCovered || c.opaque) cell = kOwn;
            }
    std::unique_ptr<Sheets> old;   // of another size: its pixels are the last ones still
    if (t->sheets != nullptr && (t->sheets->w != t->w || t->sheets->h != t->h)) old = std::move(t->sheets);
    if (t->sheets == nullptr) {
        auto n = std::make_unique<Sheets>();
        n->w = t->w, n->h = t->h, n->size = static_cast<size_t>(t->w) * static_cast<size_t>(t->h);
        const size_t bytes = n->size * 4;
        ::android::base::unique_fd fd(memfd_create("ahl-sheets", MFD_CLOEXEC));
        void* px = !fd.ok() || bytes * Sheets::kCount > INT32_MAX || ftruncate(fd.get(), static_cast<off_t>(bytes * Sheets::kCount)) != 0
                           ? MAP_FAILED
                           : mmap(nullptr, bytes * Sheets::kCount, PROT_READ | PROT_WRITE, MAP_SHARED, fd.get(), 0);
        if (px != MAP_FAILED) {
            n->px = static_cast<uint32_t*>(px);
            wl_shm_pool* pool = wl_shm_create_pool(shm, fd.get(), static_cast<int32_t>(bytes * Sheets::kCount));
            for (size_t i = 0; i < Sheets::kCount; i++) {
                Buffer& b = n->buffers[i];
                b.wl = wl_shm_pool_create_buffer(pool, static_cast<int32_t>(bytes * i), t->w, t->h, t->w * 4, WL_SHM_FORMAT_ARGB8888);
                byWl[b.wl] = &b;
                wl_buffer_add_listener(b.wl, &kBuffer, this);
            }
            wl_shm_pool_destroy(pool);
            t->sheets = std::move(n);
        }
        if (!was && t->sheets != nullptr)
            ALOGI("hwc3-wayland: task %d: other windows' layers in its part of the client target, shown without them", t->id);
    }
    if (t->sheets != nullptr) {
        Sheets& s = *t->sheets;
        size_t next = 0;
        while (next < Sheets::kCount && (s.buffers[next].busy || (was && old == nullptr && next == s.shown))) next++;
        if (next == Sheets::kCount) {   // the compositor holds them all: the window keeps the last one for this frame
            t->separated = was && old == nullptr;
            return;
        }
        // the window's part of the client target, as far as that reaches
        const int32_t partX = std::max(t->x, 0), partY = std::max(t->y, 0);
        const int32_t partW = std::min(t->x + t->w, static_cast<int32_t>(target->key.width)) - partX;
        const int32_t partH = std::min(t->y + t->h, static_cast<int32_t>(target->key.height)) - partY;
        BufferReader::Pixels part;
        if (partW > 0 && partH > 0) {
            part = reader.read(0, from, static_cast<uint32_t>(partX), static_cast<uint32_t>(partY), static_cast<uint32_t>(partW), static_cast<uint32_t>(partH));
            if (part.px == nullptr) {   // the window keeps its last picture, as above
                t->separated = was && old == nullptr;
                if (old != nullptr)
                    for (Buffer& b : old->buffers) dropBuffer(&b);
                return;
            }
        }
        // the window's last pixels: the last sheet's, else those of the client target it showed directly
        const Sheets* last = old != nullptr ? old.get() : was ? &s : nullptr;
        const uint32_t* kept = nullptr;
        size_t keptStride = 0;
        int32_t keptW = 0, keptH = 0;
        bool swap = false;
        BufferReader::Source* direct = nullptr;
        const auto swapped = [](const Buffer* b) { return b->key.format == DRM_FORMAT_ABGR8888 || b->key.format == DRM_FORMAT_XBGR8888; };
        if (was && last != nullptr) {
            kept = last->px + last->shown * last->size, keptStride = static_cast<size_t>(last->w), keptW = last->w, keptH = last->h;
        } else if (before != nullptr && before != target && t->targetX >= 0 && t->targetY >= 0 && (direct = readable(before)) != nullptr) {
            swap = swapped(before);
            keptW = std::min(t->targetW, static_cast<int32_t>(before->key.width) - t->targetX);
            keptH = std::min(t->targetH, static_cast<int32_t>(before->key.height) - t->targetY);
            if (keptW > 0 && keptH > 0) {
                const auto last = reader.read(1, direct, static_cast<uint32_t>(t->targetX), static_cast<uint32_t>(t->targetY),
                                              static_cast<uint32_t>(keptW), static_cast<uint32_t>(keptH));
                kept = last.px, keptStride = last.stride;
            }
        }
        uint32_t* to = s.px + next * s.size;
        for (size_t row = 0; row < rows; row++)
            for (int32_t y = ys[row]; y < ys[row + 1]; y++)
                for (size_t column = 0; column < columns; column++) {
                    const int32_t x = xs[column], n = xs[column + 1] - x;
                    uint32_t* px = to + static_cast<size_t>(y) * static_cast<size_t>(t->w) + x;
                    const Cell cell = cells[row * columns + column];
                    int32_t got = 0;
                    if (cell == kFree || cell == kOwn) {   // (free: transparent there, or a shadow of the window's layers)
                        const int32_t dx = t->x + x, dy = t->y + y;
                        const int32_t skip = std::clamp(-dx, 0, n);
                        if (skip > 0) memset(px, 0, static_cast<size_t>(skip) * 4);
                        got = skip;
                        if (dy >= 0 && dy < static_cast<int32_t>(target->key.height)) {
                            const int32_t most = std::clamp(static_cast<int32_t>(target->key.width) - dx - skip, 0, n - skip);
                            if (most > 0)
                                copyPixels(px + skip, part.px + static_cast<size_t>(dy - partY) * part.stride + (dx + skip - partX), static_cast<size_t>(most), swapped(target));
                            got += most;
                        }
                    } else if (cell == kCovered && kept != nullptr && y < keptH && x < keptW) {
                        got = std::min(n, keptW - x);
                        copyPixels(px, kept + static_cast<size_t>(y) * keptStride + x, static_cast<size_t>(got), swap);
                    }
                    if (got < n) memset(px + got, 0, static_cast<size_t>(n - got) * 4);
                }
        s.shown = next, t->separated = true;
    }
    if (old != nullptr)
        for (Buffer& b : old->buffers) dropBuffer(&b);
}

// a task's window as the last frame has it, in one commit of its toplevel (mu held; the window is configured): the
// toplevel's own surface is its base (a transparent pixel, or the shadow and band of a window that decorates itself), over it
// its planes and the target surface with the task's part of the client target while layers of the task are in it
// (subsurfaces, synchronised: their state applies with the toplevel's commit). The window lies in its surface at the margin
// of its shadow, its window geometry
// (the event thread) told in batches: at most every 250 ms or 40 frames
void State::frameShown(int32_t task, int64_t shownAt, int64_t input) {
    std::string line;
    {
        std::scoped_lock l(mu);
        auto it = tasks.find(task);
        if (it == tasks.end() || !it->second->framesWatched) return;
        Task* t = it->second.get();
        if (shownAt < 0) {
            t->framesDiscarded++;
        } else {
            t->framesShown += " " + std::to_string(shownAt / 1000);
            if (input > 0 && shownAt > input) t->framesLatency += " " + std::to_string((shownAt - input) / 1000);
        }
        if (++t->framesCount < 40 && nowNs() - t->framesToldAt < 250000000) return;
        line = "frames " + std::to_string(task) + " " + std::to_string(t->framesDiscarded) + t->framesShown +
               (t->framesLatency.empty() ? "" : " |" + t->framesLatency);
        t->framesShown.clear(), t->framesLatency.clear();
        t->framesCount = 0, t->framesDiscarded = 0, t->framesToldAt = nowNs();
    }
    tellRaw(line);
}

// the part of a source rectangle that shows at `seen` where all of it shows at `at`, in the 1/256 of wp_viewport within it
common::FRect part(const common::FRect& c, const common::Rect& at, const common::Rect& seen) {
    const auto place = [](float from, float to, int32_t a, int32_t b, int32_t v) {
        return v == b ? to : std::floor((from + (to - from) * static_cast<float>(v - a) / static_cast<float>(b - a)) * 256) / 256;
    };
    common::FRect r{place(c.left, c.right, at.left, at.right, seen.left), place(c.top, c.bottom, at.top, at.bottom, seen.top),
                    place(c.left, c.right, at.left, at.right, seen.right), place(c.top, c.bottom, at.top, at.bottom, seen.bottom)};
    if (r.right - r.left < 1.0f / 256) r.left = std::max(c.left, r.right - 1.0f / 256), r.right = r.left + 1.0f / 256;
    if (r.bottom - r.top < 1.0f / 256) r.top = std::max(c.top, r.bottom - 1.0f / 256), r.bottom = r.top + 1.0f / 256;
    return r;
}

void State::commit(Task* t) {
    if (t->layer != nullptr && !t->configured) return;   // (until its first configure)
    if (t->stale) return;
    // a buffer the compositor has not answered for: the window keeps its last frame whole until then
    t->waits = hangs || (t->client && last != nullptr && last->params != nullptr);
    for (auto& [id, p] : planes)
        if (p->task == t->id && !p->colour && p->current != nullptr && p->current->params != nullptr) t->waits = true;
    if (t->waits) return;
    if (t->configureSerial != 0 && t->xsurface != nullptr && (t->w != t->sinceW || t->h != t->sinceH)) {   // the configure's answer
        xdg_surface_ack_configure(t->xsurface, t->configureSerial);
        t->configureSerial = 0;
    }
    if (t->resizing && (t->w != t->fromW || t->h != t->fromH)) {   // the broker's resize is answered: the next size, if any
        t->resizing = false;
        resize(t);
    }
    const int32_t m = t->inset();
    const bool moved = m != t->margin;   // the window's place in its surface changed: every subsurface moves with it
    if (moved)
        ALOGI("hwc3-wayland: task %d: %s", t->id, m > 0 ? "decorates itself: a shadow and a resize band around it" : "no shadow");
    t->margin = m;
    const bool within = t->sub == nullptr || t->cutW > 0 && t->cutH > 0;   // of an overlay: something of it is on the window
    std::vector<std::pair<int64_t, Plane*>> order;
    for (auto& [id, p] : planes)
        if (p->task == t->id && (p->colour || (p->current != nullptr && p->current->wl != nullptr))) order.emplace_back(id, p.get());
    std::stable_sort(order.begin(), order.end(), [](const auto& a, const auto& b) { return a.second->z < b.second->z; });
    for (auto& [id, p] : order) {
        if (p->surface == nullptr) {
            p->surface = wl_compositor_create_surface(compositor);
            p->sub = wl_subcompositor_get_subsurface(subcompositor, p->surface, t->surface);
            p->viewport = wp_viewporter_get_viewport(viewporter, p->surface);
            if (alphaModifier != nullptr) p->alphaSurface = wp_alpha_modifier_v1_get_surface(alphaModifier, p->surface);
            wl_region* none = wl_compositor_create_region(compositor);   // the pointer is on the toplevel's surface
            wl_surface_set_input_region(p->surface, none);
            wl_region_destroy(none);
            p->dirty = true;
        }
        if (!p->dirty && !moved) continue;
        // its place on the surface; of an overlay what lies within the cut
        common::Rect at{m + static_cast<int32_t>(std::lround((p->frame.left - t->x) / scale)), m + static_cast<int32_t>(std::lround((p->frame.top - t->y) / scale)), 0, 0};
        at.right = at.left + logical(p->frame.right - p->frame.left), at.bottom = at.top + logical(p->frame.bottom - p->frame.top);
        common::Rect seen = at;
        if (t->sub != nullptr) {
            seen = {std::max(at.left, t->cutX), std::max(at.top, t->cutY), std::min(at.right, t->cutX + t->cutW), std::min(at.bottom, t->cutY + t->cutH)};
            if (seen.left >= seen.right || seen.top >= seen.bottom) {
                wl_surface_attach(p->surface, nullptr, 0, 0);
                wl_surface_commit(p->surface);
                p->attached = nullptr, p->dirty = false;
                continue;
            }
        }
        if (p->colour) {
            if (p->pixel.wl == nullptr && !makePixel(&p->pixel)) continue;
            *p->pixel.at = p->argb;
            wl_surface_attach(p->surface, p->pixel.wl, 0, 0);
            wl_surface_damage_buffer(p->surface, 0, 0, 1, 1);
            wp_viewport_set_source(p->viewport, wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1));
            wl_surface_set_buffer_transform(p->surface, WL_OUTPUT_TRANSFORM_NORMAL);
            if (p->alphaSurface != nullptr) wp_alpha_modifier_surface_v1_set_multiplier(p->alphaSurface, multiplier(1.0f));
            if (p->colorSurface != nullptr) wp_color_representation_surface_v1_destroy(p->colorSurface);   // RGB
            p->colorSurface = nullptr;
        } else {
            if (p->attached != p->current) {
                wl_surface_attach(p->surface, p->current->wl, 0, 0);
                wl_surface_damage_buffer(p->surface, 0, 0, INT32_MAX, INT32_MAX);
                p->current->busy = true;
                p->attached = p->current;
            }
            // the crop in the buffer as the transform turns it (the viewport's source is in the surface's coordinates)
            common::FRect c = transformedCrop(p->crop, p->transform, static_cast<float>(p->bufferWidth),
                                                    static_cast<float>(p->bufferHeight));
            wl_surface_set_buffer_transform(p->surface, static_cast<int32_t>(waylandTransform(p->transform)));
            if (t->sub != nullptr) c = part(c, at, seen);
            wp_viewport_set_source(p->viewport, wl_fixed_from_double(c.left), wl_fixed_from_double(c.top),
                                   wl_fixed_from_double(c.right - c.left), wl_fixed_from_double(c.bottom - c.top));
            // a YCbCr buffer's matrix and range (validateDisplay: one the compositor takes); an RGB buffer has none (unset)
            if (p->coefficients != 0) {
                if (p->colorSurface == nullptr) p->colorSurface = wp_color_representation_manager_v1_get_surface(colorReps, p->surface);
                wp_color_representation_surface_v1_set_coefficients_and_range(p->colorSurface, p->coefficients, p->range);
            } else if (p->colorSurface != nullptr) {
                wp_color_representation_surface_v1_destroy(p->colorSurface);
                p->colorSurface = nullptr;
            }
            if (p->alphaSurface != nullptr)   // the plane alpha, as SurfaceFlinger's blending applies it (validateDisplay)
                wp_alpha_modifier_surface_v1_set_multiplier(p->alphaSurface, multiplier(p->alpha));
        }
        wp_viewport_set_destination(p->viewport, seen.right - seen.left, seen.bottom - seen.top);
        wl_subsurface_set_position(p->sub, seen.left - t->cutX, seen.top - t->cutY);
        wl_surface_commit(p->surface);
        p->dirty = false;
    }
    std::vector<int64_t> ids;
    for (auto& [id, p] : order)
        if (p->surface != nullptr) ids.push_back(id);
    if (ids.size() != t->subsurfaces) {   // a layer of the task came or went (all of them stacked, more than one: content twice)
        std::string l;
        for (int64_t id : ids) l += " " + std::to_string(id);
        ALOGI("hwc3-wayland: task %d: %zu subsurfaces (layers%s)", t->id, ids.size(), l.c_str());
        t->subsurfaces = ids.size();
    }
    if (ids != t->order) {   // bottom to top over the base, each over the one before; the target surface over them all
        wl_surface* below = t->surface;
        for (auto& [id, p] : order) {
            if (p->surface == nullptr) continue;
            wl_subsurface_place_above(p->sub, below);
            below = p->surface;
        }
        wl_subsurface_place_above(t->targetSub, below);
        t->order = ids;
    }
    wl_surface* below = t->target;   // the overlays over all of it (theirs are applied with this window's commit)
    for (int32_t id : t->over) {
        Task* o = tasks[id].get();
        wl_subsurface_set_position(o->sub, m + o->overX + o->cutX, m + o->overY + o->cutY);
        wl_subsurface_place_above(o->sub, below);
        below = o->surface;
    }
    const bool separated = t->client && t->separated && t->sheets != nullptr;
    Buffer* target = separated ? &t->sheets->buffers[t->sheets->shown]
                     : t->client && last != nullptr && last->wl != nullptr ? last : nullptr;
    if (target != nullptr && t->sub != nullptr && within) {   // an overlay's: what lies within the cut
        const common::FRect whole{separated ? 0.0f : static_cast<float>(t->x), separated ? 0.0f : static_cast<float>(t->y),
                                  static_cast<float>(t->w + (separated ? 0 : t->x)), static_cast<float>(t->h + (separated ? 0 : t->y))};
        const common::FRect c = part(whole, {0, 0, logical(t->w), logical(t->h)}, {t->cutX, t->cutY, t->cutX + t->cutW, t->cutY + t->cutH});
        wl_surface_attach(t->target, target->wl, 0, 0);
        wp_viewport_set_source(t->targetViewport, wl_fixed_from_double(c.left), wl_fixed_from_double(c.top),
                               wl_fixed_from_double(c.right - c.left), wl_fixed_from_double(c.bottom - c.top));
        if (!separated) t->targetX = t->x, t->targetY = t->y, t->targetW = t->w, t->targetH = t->h;
        wp_viewport_set_destination(t->targetViewport, t->cutW, t->cutH);
        wl_surface_damage_buffer(t->target, 0, 0, INT32_MAX, INT32_MAX);
        target->busy = true;
    } else if (target != nullptr && within) {
        wl_surface_attach(t->target, target->wl, 0, 0);
        wp_viewport_set_source(t->targetViewport, wl_fixed_from_int(separated ? 0 : t->x), wl_fixed_from_int(separated ? 0 : t->y),
                               wl_fixed_from_int(t->w), wl_fixed_from_int(t->h));
        if (!separated) t->targetX = t->x, t->targetY = t->y, t->targetW = t->w, t->targetH = t->h;
        wp_viewport_set_destination(t->targetViewport, logical(t->w), logical(t->h));
        wl_surface_damage_buffer(t->target, 0, 0, INT32_MAX, INT32_MAX);
        target->busy = true;
    } else {
        wl_surface_attach(t->target, nullptr, 0, 0);   // hidden
    }
    wl_subsurface_set_position(t->targetSub, m, m);
    wl_surface_commit(t->target);
    // the base (a transparent pixel as large as the surface); its commit carries the window's presentation feedback
    // (presentDisplay): it is damaged with every commit. A window that decorates itself has its shadow's pieces below it
    if (t->sub != nullptr) {
        wl_surface_attach(t->surface, within ? clear.wl : nullptr, 0, 0);
        if (within) wp_viewport_set_destination(t->viewport, t->cutW, t->cutH);
        wl_surface_damage_buffer(t->surface, 0, 0, INT32_MAX, INT32_MAX);
    } else if (m > 0) {
        placeShadow(t, m);
        wl_surface_attach(t->surface, clear.wl, 0, 0);
        wp_viewport_set_source(t->viewport, wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1));
        wp_viewport_set_destination(t->viewport, logical(t->w) + 2 * m, logical(t->h) + 2 * m);
        wl_surface_damage_buffer(t->surface, 0, 0, INT32_MAX, INT32_MAX);
        wl_region* in = wl_compositor_create_region(compositor);   // the window and the band around it
        wl_region_add(in, m - kBand, m - kBand, logical(t->w) + 2 * kBand, logical(t->h) + 2 * kBand);
        wl_surface_set_input_region(t->surface, in);
        wl_region_destroy(in);
    } else {
        // a system dialog's window that changes its size moves by its move on the display (the attach's offset), so its
        // pixels stay while its caption grows it at the top; a move alone is the desktop's to make
        int32_t dx = 0, dy = 0;
        if (t->system() && t->shown && t->toplevel != nullptr && (t->w != t->committedW || t->h != t->committedH)) {
            dx = static_cast<int32_t>(std::lround(t->x / scale) - std::lround(t->placedX / scale));
            dy = static_cast<int32_t>(std::lround(t->y / scale) - std::lround(t->placedY / scale));
            if (dx != 0 || dy != 0) ALOGI("hwc3-wayland: task %d: moved by %d,%d on the desktop, as on the display", t->id, dx, dy);
        }
        t->placedX = t->x, t->placedY = t->y, t->committedW = t->w, t->committedH = t->h;
        wl_surface_attach(t->surface, clear.wl, dx, dy);
        wp_viewport_set_source(t->viewport, wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1), wl_fixed_from_int(-1));
        wp_viewport_set_destination(t->viewport, logical(t->w), logical(t->h));
        wl_surface_damage_buffer(t->surface, 0, 0, INT32_MAX, INT32_MAX);
        if (moved) wl_surface_set_input_region(t->surface, nullptr);   // all of it
        dropShadow(t);   // no shadow while maximized, fullscreen, tiled or decorated by the compositor
    }
    if (t->xsurface != nullptr) xdg_surface_set_window_geometry(t->xsurface, m, m, logical(t->w), logical(t->h));
    if (t->layer != nullptr) {   // Android's place on the display and its size: the layer's margins and size
        const int32_t lx = static_cast<int32_t>(std::lround(t->x / scale)), ly = static_cast<int32_t>(std::lround(t->y / scale));
        if (lx != t->layerX || ly != t->layerY || logical(t->w) != t->layerW || logical(t->h) != t->layerH) {
            t->layerX = lx, t->layerY = ly, t->layerW = logical(t->w), t->layerH = logical(t->h);
            zwlr_layer_surface_v1_set_margin(t->layer, ly, 0, 0, lx);
            zwlr_layer_surface_v1_set_size(t->layer, static_cast<uint32_t>(t->layerW), static_cast<uint32_t>(t->layerH));
        }
    }
    wl_surface_commit(t->surface);
    t->dirty = false;
    keepSize(t);
    if (t->shown) return;
    t->shown = true;
    ALOGI("hwc3-wayland: task %d: first frame %.1f ms after its first layers", t->id,
          static_cast<double>(nowNs() - t->seenAt) / 1e6);
    if (t->system()) return;   // the broker knows no such task
    tell("shown %d", t->id);
    // a new window the compositor did not activate (yet): Android's focus, which its start moved there, goes back to
    // the active window; the compositor's activation of it (configure, "focus") moves it again
    if (!t->activated) refuse(t->id);
}

bool State::unread() const {
    int32_t n = 0;
    return (wl_display_flush(dpy) < 0 && errno == EAGAIN) || (ioctl(wl_display_get_fd(dpy), SIOCOUTQ, &n) == 0 && n > unreadMost);
}

// the frames that waited for the compositor (the event thread, mu held)
void State::commitWaiting() {
    for (auto& [id, t] : tasks)
        if (t->waits && t->configured && t->surface != nullptr) commit(t.get());
    wl_display_flush(dpy);
}

void State::loop() {
    int64_t nextConnect = 0;
    for (;;) {
        if (!running) return;
        const int64_t now = nowNs();
        if ((tasksFd < 0 || inputFd < 0) && now >= nextConnect) {   // the broker's desktop tasks and the EventHub source start later
            if (tasksFd < 0 && (tasksFd = connectUnix(tasksPath, SOCK_STREAM)) >= 0) {
                ALOGI("hwc3-wayland: the broker's desktop tasks %s (they tell every task now)%s", tasksPath.c_str(),
                      icons != nullptr ? "" : "; the compositor has no xdg-toplevel-icon-v1: a window shows the icon the desktop has for its app id");
                tell("scale %ld", std::lround(scale * 120));   // the desktop's scale, in 1/120 (as wp_fractional_scale_v1)
                {
                    std::scoped_lock l(mu);
                    if (outputPixels.first > 0) tell("display %d %d", outputPixels.first, outputPixels.second);
                    toldDesktop.clear();
                    tellDesktop();
                }
                outsideTold = true;   // (as if told: the broker's focus is Android's own at its connection)
                if (activeTask != 0) tell("focus %d", activeTask);
            }
            if (inputFd < 0 && (inputFd = connectUnix(inputPath, SOCK_SEQPACKET)) >= 0) {
                ALOGI("hwc3-wayland: EventHub source %s", inputPath.c_str());
                windowTold.clear();
                seatFocus(true);
                seatKeymap();
                seatTouch();
            }
            nextConnect = now + 500000000;
        }
        {
            std::unique_lock l(mu);
            for (auto it = tasks.begin(); it != tasks.end();) {
                Task* t = it->second.get();
                if (t->missingSince == 0 || now - t->missingSince < kGoneAfterNs || t->hidden) {
                    ++it;
                    continue;
                }
                if (!t->system() && t->window()) {   // Android hides a living task: its window stays (Task.hidden)
                    t->hidden = true;
                    ALOGI("hwc3-wayland: task %d: no layers for %" PRId64 " ms: Android hides it, its window stays with its"
                          " last frame", t->id, (now - t->missingSince) / 1000000);
                    tell("hidden %d", t->id);
                    ++it;
                    continue;
                }
                if (it->second->surface != nullptr) {
                    const bool caption = it->second->uid == 0 || it->second->toplevel != nullptr;   // (not an overlay's)
                    destroyToplevel(it->second.get());
                    if (caption) tell("gone %d", it->first);   // (a toplevel of no task: its caption goes)
                } else {
                    ALOGI("hwc3-wayland: task %d: gone before the broker told its app, no window", it->first);
                }
                if (topTask == it->first) topTask = 0;
                asked.erase(it->first);
                it = tasks.erase(it);
            }
            for (auto& [id, t] : tasks) {   // Android has the size told, the task shows another one all the same
                if (t->awaitsSize == 0 || now - t->awaitsSize < kToldWithinNs) continue;
                ALOGW("hwc3-wayland: task %d: not at its restored size in %" PRId64 " ms", id, (now - t->awaitsSize) / 1000000);
                t->resizing = false;
                configureFirst(t.get(), t->configureSerial);
                commitFirst(t.get());
            }
            for (auto& [id, t] : tasks) {   // not told in time: no window (no makeshift one), a loud error
                if (t->surface != nullptr || t->overlay || t->overdue || t->missingSince != 0 || now - t->seenAt < kToldWithinNs)
                    continue;
                t->overdue = true;
                ALOGE("hwc3-wayland: task %d: the broker's desktop tasks (%s) did not tell its app in %" PRId64
                      " ms: no window until they do", id, tasksFd >= 0 ? "connected" : "not connected",
                      (now - t->seenAt) / 1000000);
            }
        }
        if (activateId != 0 && now >= activateDeadline) {   // what the compositor did is what holds
            std::unique_lock l(mu);
            auto it = tasks.find(activateId);
            if (it != tasks.end() && it->second->system()) {   // the broker knows no such task
                ALOGI("hwc3-wayland: task %d: %s", activateId, it->second->activated ? "activated" : "activation refused");
            } else if (it != tasks.end()) {
                if (it->second->activated) {
                    tell("focus %d", activateId);
                } else {
                    int32_t active = 0;
                    for (auto& [id, t] : tasks)
                        if (t->activated) active = id;
                    tell("refused %d %d", activateId, active);
                }
            }
            activateId = 0;
        }
        bool broken = wl_display_get_error(dpy) != 0;   // after a protocol error prepare_read fails for good: no endless loop
        while (!broken && wl_display_prepare_read(dpy) != 0) broken = wl_display_dispatch_pending(dpy) < 0;
        if (broken) {
            const wl_interface* on = nullptr;
            uint32_t id = 0;
            const int32_t e = wl_display_get_error(dpy);
            const uint32_t code = e == EPROTO ? wl_display_get_protocol_error(dpy, &on, &id) : 0;
            ALOGE("hwc3-wayland: the compositor's connection broke (%s; %s error %u)", strerror(e), on ? on->name : "no protocol", code);
            return;
        }
        const bool full = wl_display_flush(dpy) < 0 && errno == EAGAIN;
        int64_t timeout = wheelTimeout(nowNs());
        {
            std::scoped_lock l(mu);
            if (hangs && !unread()) {
                ALOGI("hwc3-wayland: the compositor reads again");
                hangs = false;
                commitWaiting();
            }
            if (hangs) timeout = std::min(timeout, kHangLookNs);
        }
        bool behind;
        {
            std::scoped_lock l(untoldMu);
            if (!untold.empty()) sendUntold();
            behind = !untold.empty();
        }
        pollfd p[4] = {{wl_display_get_fd(dpy), static_cast<int16_t>(full ? POLLIN | POLLOUT : POLLIN), 0}, {wake[0], POLLIN, 0},
                       {tasksFd, static_cast<int16_t>(behind ? POLLIN | POLLOUT : POLLIN), 0}, {inputFd, POLLIN, 0}};
        const int32_t r = poll(p, 4, static_cast<int32_t>(timeout / 1000000));   // (a closed socket's -1 is not polled)
        if (r > 0 && (p[0].revents & (POLLIN | POLLERR | POLLHUP))) {
            wl_display_read_events(dpy);
        } else {
            wl_display_cancel_read(dpy);
        }
        if (wl_display_dispatch_pending(dpy) < 0) continue;   // (told above)
        tellOutside();
        // touch events without their frame (Mutter 51 sends none after a point's up): the round's events are one report
        if (touchReport) touchFrame(this, touch);
        fingersTick(nowNs());
        wheelTick(nowNs());
        if (r > 0 && (p[1].revents & POLLIN)) {
            char c[16];
            (void)read(wake[0], c, sizeof(c));
        }
        if (r > 0 && inputFd >= 0 && (p[3].revents & (POLLIN | POLLHUP))) {
            pointerFromAndroid();
            wl_display_flush(dpy);
        }
        if (r > 0 && tasksFd >= 0 && (p[2].revents & (POLLIN | POLLHUP))) {
            // the lines, and the descriptors that come with some of them ("icon"): each is taken by its line, in order
            char buf[1024];
            alignas(cmsghdr) char control[CMSG_SPACE(4 * sizeof(int))];
            iovec v{buf, sizeof(buf)};
            msghdr m{};
            m.msg_iov = &v;
            m.msg_iovlen = 1;
            m.msg_control = control;
            m.msg_controllen = sizeof(control);
            const ssize_t n = recvmsg(tasksFd, &m, MSG_CMSG_CLOEXEC);
            for (cmsghdr* c = n > 0 ? CMSG_FIRSTHDR(&m) : nullptr; c != nullptr; c = CMSG_NXTHDR(&m, c)) {
                if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
                const size_t k = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
                for (size_t i = 0; i < k; i++) {
                    int fd;
                    memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(fd));
                    received.emplace_back(fd);
                }
            }
            if (n <= 0) {
                std::scoped_lock l(untoldMu);
                close(tasksFd);
                tasksFd = -1;
                untold.clear();
                lines.clear();
                received.clear();
                continue;
            }
            if (m.msg_flags & MSG_CTRUNC) ALOGE("hwc3-wayland: descriptors of the broker's lines cut off");
            lines.append(buf, static_cast<size_t>(n));
            for (size_t e; (e = lines.find('\n')) != std::string::npos; lines.erase(0, e + 1)) taskLine(lines.substr(0, e));
            wl_display_flush(dpy);
        }
    }
}

// the broker and the EventHub source hear of the end: they let go of keys, buttons and the windows' states
void State::lost() {
    connected = false;
    std::scoped_lock l(mu, seatMu, untoldMu);
    for (int32_t* fd : {&tasksFd, &inputFd}) {
        if (*fd >= 0) close(*fd);
        *fd = -1;
    }
}

State::~State() {
    for (auto& [id, p] : planes)
        if (p->pixel.at != nullptr) munmap(p->pixel.at, sizeof(uint32_t));
    if (clear.at != nullptr) munmap(clear.at, sizeof(uint32_t));
    for (ShadowSet& s : shadows)
        if (s.at != nullptr) munmap(s.at, s.size);
    for (int32_t fd : {tasksFd, inputFd, wake[0], wake[1]})
        if (fd >= 0) close(fd);
    if (dpy != nullptr) wl_display_disconnect(dpy);
}

WaylandFrameComposer::WaylandFrameComposer() : mState(std::make_shared<State>()) {}

WaylandFrameComposer::~WaylandFrameComposer() {
    mRunning = false;
    const auto s = state();
    s->running = false;
    if (s->wake[1] >= 0) (void)write(s->wake[1], "x", 1);
    if (mThread.joinable()) mThread.join();
}

std::shared_ptr<WaylandFrameComposer::State> WaylandFrameComposer::state() {
    std::scoped_lock l(mStateLock);
    return mState;
}

void WaylandFrameComposer::run() {
    int64_t pause = kReconnectNs;
    for (;;) {
        std::shared_ptr<State> old = state();
        const int64_t since = nowNs();
        old->loop();
        if (!mRunning) return;
        old->lost();
        // a connection that breaks again and again (what a window shows breaks it) is made ever less often
        pause = nowNs() - since > kReconnectQuietNs ? kReconnectNs : std::min(2 * pause, kReconnectMostNs);
        std::shared_ptr<State> next;
        for (bool told = false;; told = true) {
            std::this_thread::sleep_for(std::chrono::nanoseconds(pause));
            if (!mRunning) return;
            next = std::make_shared<State>();
            if (next->connect()) break;
            if (!told) ALOGW("hwc3-wayland: the desktop's compositor does not answer: no windows until it does");
        }
        Display* display = nullptr;
        {
            std::scoped_lock l(mStateLock, old->mu);
            next->display = display = old->display;
            next->displayPeriod = old->displayPeriod;
            // the display stays as Android has it; the broker hears of another output ("display")
            next->displayWidth = old->displayWidth, next->displayHeight = old->displayHeight;
            next->turnedAt = old->turnedAt;
            next->connected = true;
            mState = next;
        }
        ALOGI("hwc3-wayland: connected again");
        if (display != nullptr) display->refresh();
    }
}

HWC3::Error WaylandFrameComposer::init() {
    State& s = *mState;
    if (!s.connect()) {
        ALOGW("hwc3-wayland: no Wayland connection (WAYLAND_DISPLAY %s): no windows", getenv("WAYLAND_DISPLAY") ?: "unset");
        // the size a display without a desktop is to have
        int32_t w = 0, h = 0;
        if (sscanf(::android::base::GetProperty("ro.vendor.ahl.display", "").c_str(), "%dx%d", &w, &h) == 2 && w > 0 && h > 0)
            gOutputWidth = w, gOutputHeight = h;
        return HWC3::Error::None;
    }
    gOutputWidth = s.displayWidth, gOutputHeight = s.displayHeight;
    gOutputPeriod = !s.outputs.empty() ? periodOfMhz(s.outputs.front()->mhz) : 0;
    s.connected = true;
    mThread = std::thread([this] { run(); });
    return HWC3::Error::None;
}

bool State::connect() {
    State& s = *this;
    // WAYLAND_DISPLAY: the desktop's socket (an absolute path in AHL's sandbox). Without a desktop the display works as one
    // that is not connected: SurfaceFlinger composes, nothing is shown (as the no-op frame composer)
    s.dpy = wl_display_connect(nullptr);
    if (s.dpy == nullptr) {
        return false;
    }
    wl_registry_add_listener(wl_display_get_registry(s.dpy), &kRegistry, &s);
    wl_display_roundtrip(s.dpy);
    wl_display_roundtrip(s.dpy);
    if (!s.compositor || !s.subcompositor || !s.shm || !s.wm || !s.viewporter) {
        ALOGE("hwc3-wayland: the compositor lacks wl_compositor, wl_subcompositor, wl_shm, xdg_wm_base or wp_viewporter: no windows");
        wl_display_disconnect(s.dpy);
        s.dpy = nullptr;
        return false;
    }
    if (!s.makePixel(&s.clear)) {   // a window's base without a shadow
        ALOGE("hwc3-wayland: no wl_shm pixel: no windows");
        wl_display_disconnect(s.dpy);
        s.dpy = nullptr;
        return false;
    }
    if (s.dataDevices != nullptr && s.seat != nullptr) {   // the clipboard (State::selectionOffer)
        s.dataDevice = wl_data_device_manager_get_data_device(s.dataDevices, s.seat);
        wl_data_device_add_listener(s.dataDevice, &kDataDevice, &s);
    }
    if (s.textInputs != nullptr && s.seat != nullptr) {   // the desktop's text input (State::textInput)
        s.textInput = zwp_text_input_manager_v3_get_text_input(s.textInputs, s.seat);
        zwp_text_input_v3_add_listener(s.textInput, &kTextInput, &s);
    }
    if (s.xdgOutputs != nullptr) {   // the outputs' logical sizes
        for (auto& o : s.outputs) {
            o->xdg = zxdg_output_manager_v1_get_xdg_output(s.xdgOutputs, o->wl);
            zxdg_output_v1_add_listener(o->xdg, &kXdgOutput, o.get());
        }
        wl_display_roundtrip(s.dpy);
    }
    const State::Output* first = s.outputs.empty() ? nullptr : s.outputs.front().get();
    if (first != nullptr && first->width > 0 && first->height > 0) {   // the display has the output's pixels
        s.outputPixels = first->pixels();
        std::tie(s.displayWidth, s.displayHeight) = s.outputPixels;
        s.scale = first->desktopScale();
        s.firstOutput = first->name;
    }
    s.outputsKnown = true;
    s.touchWidth = ::android::base::GetIntProperty<int32_t>("ro.input.event_hub_width", kNoOpWidth);
    s.touchHeight = ::android::base::GetIntProperty<int32_t>("ro.input.event_hub_height", kNoOpHeight);
    ALOGI("hwc3-wayland: connected; decoration %s, activation %s, seat %s, presentation %s (clock %u); outputs %zu, the"
          " first %dx%d scale %d %d mHz: display %dx%d, logical %dx%d, scale %.3f; text input %s",
          s.decorations ? "yes" : "no", s.activation ? "yes" : "no", s.seat ? "yes" : "no", s.presentation ? "yes" : "no",
          s.presentationClock, s.outputs.size(), first ? first->width : 0, first ? first->height : 0,
          first ? first->scale : 1, first ? first->mhz : 0, s.displayWidth, s.displayHeight, first ? first->logicalWidth : 0,
          first ? first->logicalHeight : 0, s.scale, s.textInput ? "yes" : "no (the compositor has no zwp_text_input_v3)");
    s.tasksPath = ::android::base::GetProperty("ro.vendor.hwcomposer.wayland.tasks", "/dev/socket/desktop/tasks");
    s.inputPath = ::android::base::GetProperty("ro.input.event_hub_socket", "/dev/socket/desktop/input");
    int32_t room = 0;
    socklen_t size = sizeof(room);
    (void)getsockopt(wl_display_get_fd(s.dpy), SOL_SOCKET, SO_SNDBUF, &room, &size);
    s.unreadMost = room / 4;
    return pipe2(s.wake, O_CLOEXEC | O_NONBLOCK) == 0;
}

HWC3::Error findWaylandDisplays(std::vector<DisplayMultiConfigs>* outDisplays) {
    const int32_t w = gOutputWidth > 0 ? gOutputWidth.load() : kNoOpWidth, h = gOutputHeight > 0 ? gOutputHeight.load() : kNoOpHeight;
    // the vsync period of the output's mode; without a desktop (or a rate of its output) the no-op display's
    const int64_t period = gOutputPeriod > 0 ? gOutputPeriod.load() : HertzToPeriodNanos(kNoOpHz);
    std::vector<DisplayConfig> configs = {DisplayConfig(0, w, h, displayDpi(), displayDpi(), static_cast<int32_t>(period))};
    if (w != h) configs.emplace_back(1, h, w, displayDpi(), displayDpi(), static_cast<int32_t>(period));   // the output turned
    outDisplays->push_back(DisplayMultiConfigs{.displayId = 0, .activeConfigId = 0, .configs = std::move(configs)});
    ALOGI("hwc3-wayland: display %dx%d, vsync period %" PRId64 " ns (%s)", w, h, period,
          gOutputPeriod > 0 ? "the output's mode" : "no rate of an output: the no-op display's");
    return HWC3::Error::None;
}

HWC3::Error WaylandFrameComposer::registerOnHotplugCallback(const HotplugCallback&) { return HWC3::Error::None; }
HWC3::Error WaylandFrameComposer::unregisterOnHotplugCallback() { return HWC3::Error::None; }
HWC3::Error WaylandFrameComposer::onDisplayCreate(Display* display) {
    ALOGI("hwc3-wayland: display %" PRId64, display->getId());
    int32_t period = 0;
    (void)display->getDisplayVsyncPeriod(&period);
    std::scoped_lock k(mStateLock);
    std::scoped_lock l(mState->mu);
    mState->display = display;
    mState->displayPeriod = period;
    return HWC3::Error::None;
}
HWC3::Error WaylandFrameComposer::onDisplayDestroy(Display* display) {
    std::scoped_lock k(mStateLock);
    std::scoped_lock l(mState->mu);
    if (mState->display == display) mState->display = nullptr;
    return HWC3::Error::None;
}
HWC3::Error WaylandFrameComposer::onDisplayClientTargetSet(Display*) { return HWC3::Error::None; }
HWC3::Error WaylandFrameComposer::onActiveConfigChange(Display* display) {
    int32_t period = 0, config = 0, w = 0, h = 0;
    (void)display->getDisplayVsyncPeriod(&period);
    if (auto e = display->getActiveConfig(&config); e != HWC3::Error::None) return e;
    if (auto e = display->getDisplayAttribute(config, DisplayAttribute::WIDTH, &w); e != HWC3::Error::None) return e;
    if (auto e = display->getDisplayAttribute(config, DisplayAttribute::HEIGHT, &h); e != HWC3::Error::None) return e;
    std::scoped_lock k(mStateLock);
    std::scoped_lock l(mState->mu);
    if (mState->display != display) return HWC3::Error::None;
    mState->displayPeriod = period;
    if (w == mState->displayWidth && h == mState->displayHeight) return HWC3::Error::None;
    mState->displayWidth = w, mState->displayHeight = h;
    mState->turnedAt = nowNs();
    ALOGI("hwc3-wayland: the display is %dx%d now", w, h);
    return HWC3::Error::None;
}

// The desktop composes: a task's layers stay DEVICE (or SOLID_COLOR) and become subsurfaces of the task's window; those
// that cannot (clientReason) go to SurfaceFlinger's client target. A system dialog of no task is a window of its own the
// same way (windowOf). Other layers of no task and those of the home task belong to the display, not to a window: they
// are left as SurfaceFlinger asked for them and shown in no window.
HWC3::Error WaylandFrameComposer::validateDisplay(Display* display, DisplayChanges* outChanges) {
    const auto current = state();
    State& s = *current;
    if (!s.connected) return HWC3::Error::None;
    std::scoped_lock l(s.mu);
    s.validated = true;
    s.deviceLayers.clear();
    s.clientTasks.clear();
    s.clientLayers.clear();
    s.noteAppWindows(display);
    const auto bounds = s.bounds(display);
    std::map<int32_t, std::vector<common::Rect>> client;   // the frames of a task's layers in the client target so far
    std::map<int32_t, size_t> subsurfaces;   // of a window
    std::map<int64_t, const char*> why;
    for (Layer* layer : display->getOrderedLayers()) {
        const int32_t id = s.windowOf(layer);
        const auto task = bounds.find(id);
        const auto drawn = [&s, layer](int32_t window) {
            s.clientLayers.push_back({window, layer->getDisplayFrame(), layer->getBlendMode() == common::BlendMode::NONE && layer->getPlaneAlpha() >= 1.0f});
        };
        if (task == bounds.end()) {
            if (layer->getCompositionType() == Composition::CLIENT) drawn(0);
            continue;
        }
        const char* reason = s.clientReason(layer, task->second, client[id]);
        if (reason == nullptr && ++subsurfaces[id] > kPlanesMost) reason = "more layers than a window has subsurfaces";
        const auto before = s.why.find(layer->getId());
        if (before == s.why.end() || before->second != reason)
            ALOGI("hwc3-wayland: layer %" PRId64 " of task %d: %s%s", layer->getId(), id,
                  reason ? "in the client target: " : "a subsurface of its window", reason ? reason : "");
        why[layer->getId()] = reason;
        if (reason == nullptr) {
            s.deviceLayers.insert(layer->getId());
            continue;
        }
        client[id].push_back(layer->getDisplayFrame());
        drawn(id);
        s.clientTasks.insert(id);
        if (layer->getCompositionType() != Composition::CLIENT)
            outChanges->addLayerCompositionChange(display->getId(), layer->getId(), Composition::CLIENT);
    }
    s.why = std::move(why);
    std::erase_if(s.refused, [&s](const auto& r) { return s.why.count(r.first) == 0; });   // layers that are gone
    return HWC3::Error::None;
}

HWC3::Error WaylandFrameComposer::presentDisplay(
    Display* display, ::android::base::unique_fd* outDisplayFence,
    std::unordered_map<int64_t, ::android::base::unique_fd>* outLayerFences) {
    const auto current = state();
    State& s = *current;
    if (!s.connected) return HWC3::Error::None;
    // the compositor gets buffers finished (no explicit sync protocol here): the layers' and the client target's
    for (Layer* layer : display->getOrderedLayers()) {
        if (layer->getCompositionType() != Composition::DEVICE) continue;
        ::android::base::unique_fd acquire = layer->getBuffer().getFence();
        if (acquire.ok()) (void)sync_wait(acquire.get(), 1000);
    }
    std::unique_lock l(s.mu);
    if (!s.validated) return HWC3::Error::None;   // (connected since the frame was validated: the refresh brings the next)
    s.frames++;
    State::Buffer* target = nullptr;   // the client target, if a task has layers in it
    buffer_handle_t handle = display->getClientTarget().getBuffer();
    if (!s.clientTasks.empty() && handle != nullptr) {
        ::android::base::unique_fd acquire = display->getClientTarget().getFence();
        if (acquire.ok()) {
            s.acquireFences++;
            l.unlock();
            const bool signaled = sync_wait(acquire.get(), 1000) == 0;
            l.lock();
            if (signaled) s.acquireSignaled++;
        }
        const auto* ch = reinterpret_cast<const cros_gralloc_handle*>(handle);
        const size_t known = s.buffers.size();
        target = s.import(&s.buffers, ch, false, -1);   // one wl_buffer per client target buffer: the same for every task's surface
        if (target == nullptr) return HWC3::Error::BadParameter;
        if (s.buffers.size() != known)
            ALOGI("hwc3-wayland: client target buffer %ux%u fourcc %.4s modifier %" PRIx64 " stride %u", ch->width,
                  ch->height, reinterpret_cast<const char*>(&ch->format), ch->format_modifier, ch->strides[0]);
        s.clientFrames++;
        s.exchange(target);
    }
    s.layout(display, nowNs());
    std::vector<std::pair<int64_t, State::Buffer*>> replaced;   // layers' previous buffers
    for (Layer* layer : display->getOrderedLayers()) {
        if (s.deviceLayers.count(layer->getId()) == 0) continue;
        auto& p = s.planes[layer->getId()];
        if (p == nullptr) p = std::make_unique<State::Plane>();
        p->seen = s.frames;
        s.update(p.get(), layer, &replaced);
    }
    for (auto it = s.planes.begin(); it != s.planes.end();) {   // layers that are gone, or in the client target now
        State::Plane* p = it->second.get();
        auto t = s.tasks.find(p->task);
        // kept: the planes of a window whose task has no layers now (Android hides it: its window keeps its last frame)
        if (p->seen == s.frames || (t != s.tasks.end() && t->second->window() && t->second->covered())) {
            ++it;
            continue;
        }
        if (t != s.tasks.end()) t->second->dirty = true, t->second->order.clear();
        s.dropSurface(p);
        s.dropBuffers(p);
        if (p->pixel.wl != nullptr) {
            wl_buffer_destroy(p->pixel.wl);
            munmap(p->pixel.at, sizeof(uint32_t));
        }
        replaced.erase(std::remove_if(replaced.begin(), replaced.end(), [&](const auto& r) { return r.first == it->first; }),
                       replaced.end());
        it = s.planes.erase(it);
    }
    State::Buffer* prev = s.last;
    s.last = target;
    uint32_t shown = 0;
    for (auto& [id, t] : s.tasks) {
        const bool client = s.clientTasks.count(id) != 0;
        if (client != t->client || client) t->dirty = true;   // the client target is new with every frame that has one
        if (client && target != nullptr) s.separate(t.get(), target, t->client ? prev : nullptr);
        else t->separated = false;
        t->client = client;
    }
    // the window whose frame tells the display's vsyncs: the one with the keyboard, else the first one shown, when this
    // frame has something for it
    State::Task* paced = nullptr;
    for (auto& [id, t] : s.tasks)
        if (t->configured && t->dirty && !t->stale && (paced == nullptr || id == s.keyboardTask)) paced = t.get();
    if (!s.hangs && s.unread()) {
        ALOGW("hwc3-wayland: the compositor does not read: the windows keep their last frame until it does");
        s.hangs = true;
        (void)write(s.wake[1], "x", 1);
    }
    if (!s.hangs && paced != nullptr && s.presentation != nullptr && (s.feedback == nullptr || nowNs() - s.feedbackAt > kFeedbackNs)) {
        s.feedbackAt = nowNs();
        s.feedback = wp_presentation_feedback(s.presentation, paced->surface);
        wp_presentation_feedback_add_listener(s.feedback, &kFeedback, &s);
    }
    for (auto& [id, t] : s.tasks) {
        if (!t->configured || !t->dirty || t->stale) continue;
        if (!s.hangs && t->framesWatched && s.presentation != nullptr) {
            wp_presentation_feedback_add_listener(wp_presentation_feedback(s.presentation, t->surface), &kFrameFeedback,
                                                  new FrameFeedback{&s, id, t->inputWaiting});
            t->inputWaiting = 0;
        }
        s.commit(t.get());
        shown++;
    }
    wl_display_flush(s.dpy);
    // the fences: a buffer that this frame replaced is given back (wl_buffer.release) and the compositor's reads of it are
    // done (the dma-buf's implicit fences as a sync_file): a layer's previous buffer as the layer's release fence, the
    // previous client target as the present fence; SurfaceFlinger releases the buffers with them
    if (prev != nullptr && prev != target) replaced.emplace_back(-1, prev);
    if (!replaced.empty()) {
        const auto idle = [&replaced] {
            return std::none_of(replaced.begin(), replaced.end(), [](const auto& r) { return r.second->busy; });
        };
        if (s.released.wait_for(l, std::chrono::milliseconds(50), idle)) s.releasedInTime++;
        for (auto& [layer, b] : replaced) {
            dma_buf_export_sync_file e{.flags = DMA_BUF_SYNC_WRITE, .fd = -1};
            if (ioctl(b->fd.get(), DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &e) != 0 || e.fd < 0) continue;
            if (layer < 0) outDisplayFence->reset(e.fd); else (*outLayerFences)[layer].reset(e.fd);
            s.presentFences++;
        }
    }
    for (auto& [id, p] : s.planes) s.dropUnused(&p->buffers, p->current, p->attached);
    s.dropUnused(&s.buffers, target, nullptr);
    if (s.frames % 300 == 1)
        ALOGI("hwc3-wayland: frames %" PRIu64 " (%" PRIu64 " with layers of a task in the client target), planes %zu, acquire"
              " fences %" PRIu64 " (signaled %" PRIu64 "), release fences %" PRIu64 ", previous buffers released in time %"
              PRIu64 ", tasks %zu, committed %u",
              s.frames, s.clientFrames, s.planes.size(), s.acquireFences, s.acquireSignaled, s.presentFences,
              s.releasedInTime, s.tasks.size(), shown);
    return HWC3::Error::None;
}

}  // namespace aidl::android::hardware::graphics::composer3::impl
