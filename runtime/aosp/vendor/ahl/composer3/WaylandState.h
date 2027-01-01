// What the files of WaylandFrameComposer share: the connection's state (one struct, a new connection has a new one), and what
// one of them offers the others. The locks: WaylandFrameComposer::mStateLock, then State::mu, then State::untoldMu.
#pragma once

#include "WaylandFrameComposer.h"

#include "BufferReader.h"

#include <android-base/unique_fd.h>
#include <cros_gralloc_handle.h>
#include <errno.h>
#include <linux/input-event-codes.h>
#include <log/log.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <time.h>
#include <wayland-client.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <map>
#include <string_view>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "Display.h"
#include "Layer.h"
#include "SyncObjects.h"
#include "alpha-modifier-v1-client-protocol.h"
#include "color-representation-v1-client-protocol.h"
#include "cursor-shape-v1-client-protocol.h"
#include "linux-dmabuf-unstable-v1-client-protocol.h"
#include "linux-drm-syncobj-v1-client-protocol.h"
#include "pointer-constraints-unstable-v1-client-protocol.h"
#include "pointer-gestures-unstable-v1-client-protocol.h"
#include "presentation-time-client-protocol.h"
#include "relative-pointer-unstable-v1-client-protocol.h"
#include "text-input-unstable-v3-client-protocol.h"
#include "viewporter-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"
#include "xdg-activation-v1-client-protocol.h"
#include "xdg-decoration-unstable-v1-client-protocol.h"
#include "xdg-dialog-v1-client-protocol.h"
#include "xdg-foreign-unstable-v2-client-protocol.h"
#include "xdg-output-unstable-v1-client-protocol.h"
#include "xdg-session-management-v1-client-protocol.h"
#include "xdg-shell-client-protocol.h"
#include "xdg-toplevel-icon-v1-client-protocol.h"

namespace aidl::android::hardware::graphics::composer3::impl {

constexpr int32_t kTouch = 1, kKeyboard = 2;   // devices of the EventHub source (vendor/ahl/input/EventHubSource.cpp)
// ... and its touch screen of two fingers (multi-touch, slots 0 and 1): the touch gestures of the desktop's pointer, a
// touchpad's pinch and the mouse's shortcuts as two fingers around the pointer (State::Fingers), and the left button as one
// finger where the app takes it so (State::fingerOn)
constexpr int32_t kGestures = 3;
// ... the desktop's touch screen (multi-touch, kTouchSlots slots; there while the seat has touch, kSeatTouch) and the seat's
// mouse as a relative mouse, for Pointer Capture (State::lockedPointer)
constexpr int32_t kTouchScreen = 4, kRelative = 5;
constexpr int32_t kTouchSlots = 10;
constexpr int32_t kMtToolFinger = 0, kMtToolPalm = 2;   // ABS_MT_TOOL_TYPE's MT_TOOL_FINGER and MT_TOOL_PALM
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
constexpr int32_t kSeatLocks = 7;    // ... the seat's locked modifiers (value wl_keyboard.modifiers' mods_locked: Num Lock, Caps Lock)
constexpr int32_t kNoOpWidth = 720, kNoOpHeight = 1280, kNoOpDpi = 320;   // as findNoOpDisplays (DisplayFinder.cpp)
constexpr size_t kUntoldMost = 262144;   // bytes of lines the broker has not read (State::sendUntold)
// a window's input flags (frameworks/native the-windows-a-host-shows-tasks-in, Layer::getWindowInput): WindowManager's NOT_TOUCHABLE and NOT_FOCUSABLE
constexpr uint32_t kNotTouchable = 1, kNotFocusable = 2;
constexpr int32_t kCornerRadius = 15, kBand = 12;
constexpr int32_t kMargin = 26;   // the shadow's margin around the window: as far as a shadow reaches (1.5 blur + spread), >= the band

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

inline int64_t nowNs() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return static_cast<int64_t>(t.tv_sec) * 1000000000 + t.tv_nsec;
}

// Layers.cpp
bool appUid(int32_t uid);
int32_t windowOfLayer(const Layer* layer, const std::set<int32_t>& appWindows);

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
        bool busy = false;               // attached without a release point, and not yet released by the compositor
        std::unique_ptr<BufferReader::Source> source;   // to read it (separate), once that was asked for
        bool unreadable = false;         // ... and could not be had
        // where the compositor tells that it let go of the buffer on a surface: a timeline each, as surfaces may do so in any order
        struct Release {
            wl_surface* surface;   // nullptr: that is gone
            wp_linux_drm_syncobj_timeline_v1* line;
            uint32_t handle;
            uint64_t point = 0;
            bool pending = false;
        };
        bool gpu = false;   // a dma-buf: has fences
        std::vector<Release> releases;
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
    struct Meter {   // the overlay of measured values over a window (Meter.cpp); no surface: none
        wl_surface* surface = nullptr;
        wl_subsurface* sub = nullptr;
        wp_viewport* viewport = nullptr;
        int32_t y = 0;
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
        wp_linux_drm_syncobj_surface_v1* sync = nullptr;   // while its buffer has points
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
        bool attached = false;              // the child of another task's window (attachDialog)
        xdg_dialog_v1* dialog = nullptr;    // ... and modal to it, where the compositor has xdg-dialog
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
        // the desktop's configures that ask for another size (xdg_surface serial, logical size, the task's in pixels when it came),
        // oldest first: each is acknowledged with the commit that shows its size, not a later one's (answer), the last also when Android
        // gave the task another size or the broker kept the one it has ("kept"), so the compositor places the window by the size it
        // shows (xdg-shell: ack, then commit; KWin takes the size of an answer for the window's and asks for it at a drag's end)
        struct Configure {
            uint32_t serial;
            int32_t w, h, sinceW, sinceH;
        };
        std::vector<Configure> configures;
        int32_t askedW = 0, askedH = 0;   // the size it asked for (logical)
        int32_t boxW = 0, boxH = 0;   // ... before keepAspect, floating (logical): new bars fit the window into it anew
        // a size told to the broker ("resize") and not yet answered: the window has not shown another size since (fromW,
        // fromH, pixels) and the broker did not keep the size ("kept"). The desktop's sizes meanwhile wait: the latest
        // of them is told with the answer (resize), so the task follows a drag with the size of its end, not every step
        bool resizing = false;
        bool waits = false;   // a buffer of its next frame is not taken yet: the event thread commits it then (commitWaiting)
        bool stale = false;   // the display turned, its bounds are not yet within it, or it is shown again and its app has not drawn: its window keeps its last frame
        int32_t fromW = 0, fromH = 0;
        // the size told last (pixels): not told again. Android has it (applied, or "kept": the task had it already) even
        // while the window does not show it yet (an app's frame at the old size in the new bounds answers the resize):
        // told again, the broker kept it at once, again and again until the app's frame at that size came
        int32_t toldW = 0, toldH = 0;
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
        // whether it draws all the time (timesNow): its frames since pacedAt
        bool lively = false;
        int64_t pacedAt = 0;
        uint32_t paced = 0;
        bool client = false;        // layers of it are in the client target (validateDisplay): its target surface shows its part of it
        bool dirty = true;          // its window has something to commit (commit)
        std::vector<int64_t> order;   // its planes as they are stacked, bottom to top
        size_t subsurfaces = 0;       // of its planes, as last logged
        // the client target's part of the window: a subsurface over its planes (the toplevel's own surface is the window's
        // base: a transparent pixel, or the shadow and resize band of a window that decorates itself)
        wl_surface* target = nullptr;
        wl_subsurface* targetSub = nullptr;
        wp_viewport* targetViewport = nullptr;
        wp_linux_drm_syncobj_surface_v1* targetSync = nullptr;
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
        int64_t awaitsSize = 0;   // since when its first configure waits for the task at the size the desktop restores or has fullscreen (0: not)
        bool unmaximized = false;   // asked to open floating, for the size chosen in AHL Settings
        int32_t keptW = 0, keptH = 0;   // the floating size told to the broker last ("size", pixels)
        Shadow shadow;
        Meter meter;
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
    // Explicit synchronization of dma-bufs. Without it a compositor waits for a buffer's implicit fences, and a finished one still had
    // some of the GPU's queue there (seen with amdgpu): of an app that draws more than is shown most frames came too late
    wp_linux_drm_syncobj_manager_v1* syncManager = nullptr;
    std::unique_ptr<SyncObjects> syncs;
    wp_linux_drm_syncobj_timeline_v1* finished = nullptr;   // point 1 is signaled: SurfaceFlinger's buffers are waited for before
    // a YCbCr layer's matrix and range (color-representation-v1) and the combinations the compositor takes (told at the bind);
    // a compositor without it, or another combination: the client target
    wp_color_representation_manager_v1* colorReps = nullptr;
    std::set<std::pair<uint32_t, uint32_t>> ycbcrTaken;
    wl_seat* seat = nullptr;
    wl_pointer* pointer = nullptr;
    wp_cursor_shape_manager_v1* cursorShapes = nullptr;
    wl_keyboard* keyboard = nullptr;
    xdg_wm_dialog_v1* wmDialog = nullptr;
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
    int64_t turnedAt = 0;   // when it changed, or was asked to
    std::pair<int32_t, int32_t> outputPixels;   // the first output's; 0: no output
    std::pair<int32_t, int32_t> askedPixels;    // the display's size the broker was asked for ("display") until the display has it; 0: none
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
    std::shared_ptr<void> heldBuffers;   // quirkKeepBuffer's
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
    // Windows whose layers would be mixed in the client target, one's not opaque over the other's: they are in it in turns, as no
    // picture of both can be taken apart. Who waits keeps its last picture and is in the next frame, which is asked for
    struct Turn {
        uint64_t drew = 0;     // the frame (validated) that had its layers last
        bool owed = true;      // something of it may have changed since
        size_t layers = 0;     // its layers as they were then (their buffers, places)
        int64_t waits = 0;     // since when it is left out with something new (0: not)
    };
    std::map<int32_t, Turn> turns;   // of the windows that are mixed now
    std::set<int32_t> waiting;       // not in this frame's client target
    uint64_t turn = 0;
    bool turnAsked = false;          // the next frame is the one asked for here, not one of a change
    void takeTurns(const std::vector<std::pair<int32_t, Layer*>>& layers, const std::map<int32_t, std::array<int32_t, 5>>& bounds,
                   const std::map<int64_t, const char*>& reasons);
    // what the turns cost since the last summary of them: frames with windows mixed, those of a window's left out though it had
    // something new, the longest a window waited, and why the layers of the ones left out are in the client target
    struct TurnsCost {
        int64_t since = 0, longest = 0;   // since 0: none
        uint64_t frames = 0, leftOut = 0;
        size_t windows = 0;   // mixed at once, at most
        std::map<std::string_view, uint64_t> kinds;
    } turnsCost;
    int64_t turnsToldEvery = 10000000000;   // the first after 10 s, later ones a minute apart
    void tellTurns(int64_t now);
    std::map<int64_t, const char*> why;
    std::set<int32_t> removed;   // tasks the broker removed or named home: their layers make no (new) window
    // app id and title of the tasks the broker told as apps, until it removes them or names them home: a task whose layers
    // come again after its window went (Android hid it: an opaque task above it fills the display, TaskFragment.getVisibility)
    // gets a window again, without a new word from the broker (it tells "app" once, and again only on a new title)
    std::map<int32_t, std::pair<std::string, std::string>> told;
    std::map<int32_t, int32_t> dialogOf;   // a dialog's task and the task it asks for (the broker's "parent"); no circle in it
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
    // What the desktop can do of a window (xdg_toplevel.wm_capabilities, before the first window's first configure): all, unless it says
    // otherwise. Where it does not minimize, a task sent away has no window until Android shows it again, as an app on a phone
    bool minimizes = true, menus = true, capabilitiesKnown = false;
    void tellCapabilities();
    std::set<int32_t> background;   // such tasks, until a frame has no layers of them (layout) or a start wants them
    void toBackground(Task* t);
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
    bool fingerLast = false;   // no motion of the mouse since that finger: an app that hides the pointer meanwhile does so for a touch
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
    struct PadPinch {
        bool on = false;
        int32_t task = 0;
        double x = 0, y = 0, dx = 0, dy = 0, turn = 0;
    } pad;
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
    bool f12Taken = false;   // Shift+F12 went to the broker (the overlay of measured values): its release too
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
    // cursor, UTF-8 in hex, byte offsets), "ime show" (the app asks for the keyboard), "ime cursor X Y W H" (the insertion marker, display pixels). While an editor is on
    // and the seat's text input focus is on a window of Android's (enter: it follows the keyboard focus), the bridge has
    // zwp_text_input_v3 enabled with that state (surface-local logical pixels for the cursor); what the desktop's input method
    // does comes with each done event as "ime apply BEFORE AFTER COMMIT PREEDIT BEGIN END" (bytes to delete around the cursor,
    // the commit and the preedit in hex or "-", the preedit's cursor; text-input-v3's order of applying them is the input
    // method's). Nothing of the text is logged
    zwp_text_input_manager_v3* textInputs = nullptr;
    zwp_text_input_v3* textInput = nullptr;
    wl_surface* textSurface = nullptr;   // the text input focus (enter), a window of Android's
    struct Text {   // the editor as the broker told it, and what the desktop's input method did
        bool wanted = false, enabled = false, applied = false;   // an editor is on; enabled; a done applied since the last state
        bool composing = false;          // the last done applied left a preedit
        std::string shown;               // ... this one, with its cursor
        int32_t shownBegin = 0, shownEnd = 0;
        uint32_t hint = 0, purpose = 0, commits = 0;
        std::string around;              // the text around the cursor (UTF-8), "" with aroundKnown false: none told
        bool aroundKnown = false;
        int32_t cursor = 0, anchor = 0;
        bool cursorKnown = false;
        int32_t cx = 0, cy = 0, cw = 0, ch = 0;   // the insertion marker (display pixels)
        std::string commit, preedit;   // the pending state of the next done
        int32_t begin = 0, end = 0;
        uint32_t before = 0, after = 0;
    } text;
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
    uint32_t modifiersLocked = 0;          // its locked modifiers (mods_locked)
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
    // the display's mode has the output's rate, or `times` it while an app that asked for it (fast) draws in the active window:
    // it draws and SurfaceFlinger composes so much more often, the desktop shows the newest frame at each of its vsyncs (mu)
    int64_t outputPeriod = 0, newPeriod = 0;   // the output's vsync period the display follows; the one it is to follow (presentDisplay), 0: it stays
    int32_t times = 1;
    std::set<int32_t> fast;  // the tasks ("vsync ID fast")
    std::set<int32_t> watched;   // the tasks whose frames are told ("frames ID on"), their windows there or not (Task::framesWatched)
    int32_t timesNow(int64_t now);
    void meterLine(int32_t id, int32_t w, int32_t h, int32_t y, const ::android::base::unique_fd& fd);
    void placeMeter(Task* t);
    void dropMeter(Task* t);
    void tellRate();
    struct Grid {
        int64_t phase = 0, lastPresented = 0;           // the grid's vsync (CLOCK_MONOTONIC); the previous presentation
        uint64_t lastSeq = 0;
        int64_t offRate = 0, offSince = 0;   // the output period that differs from the display's, the first presentation with it
        uint64_t presented = 0, discarded = 0, anchored = 0;
        int64_t measured = 0;   // the period between the last two presentations, from their times and MSC
        int64_t meanFrom = 0;   // the presentation at the last line "vsync: presented", for the mean period since (its MSC: meanSeq)
        uint64_t meanSeq = 0;
    } grid;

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
        seatLocksLocked();
    }
    void seatLocksLocked() {
        const WireEvent w{nowNs(), kSeatDevice, kSeatLocks, 0, static_cast<int32_t>(modifiersLocked)};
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
    void answer(Task* t);
    void overlaysFollow();
    void askDisplay();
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
    void openSync();
    void attach(wl_surface* surface, wp_linux_drm_syncobj_surface_v1** sync, Buffer* b);
    void attach(wl_surface* surface, wp_linux_drm_syncobj_surface_v1** sync, const Pixel& pixel);
    Buffer::Release* releaseOn(Buffer* b, wl_surface* surface);
    void surfaceGone(wl_surface* surface, wp_linux_drm_syncobj_surface_v1** sync);
    void drop(const Buffer::Release& r);
    bool held(Buffer* b);
    std::vector<::android::base::unique_fd> releaseFences(std::unique_lock<std::mutex>* l, const std::vector<std::pair<int64_t, Buffer*>>& replaced);
    void dropBuffer(Buffer* b);
    void dropBuffers(Plane* p);
    void dropUnused(std::map<BufferKey, std::unique_ptr<Buffer>>* cache, const Buffer* use, const Buffer* attached);
    void separate(Task* t, Buffer* target, Buffer* before, bool waits);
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
    void attachDialog(Task* t);
    void attachDialogsOf(int32_t id);
    void detachDialog(Task* t);
    void askToken(int32_t id, int32_t by, bool grace);
    void refuse(int32_t id);
    bool connect();
    void loop();
    void lost();
    ~State();
};

using State = WaylandFrameComposer::State;

// WaylandFrameComposer.cpp
int32_t displayDpi();

// Window.cpp
const char* inputText(uint32_t input);
extern const xdg_wm_base_listener kWm;
void setTitle(xdg_toplevel* toplevel, const std::string& title);

// Buffers.cpp
uint32_t opaqueFormat(uint32_t format);
uint32_t exchangedFormat(uint32_t format);
void copyPixels(uint32_t* to, const uint32_t* px, size_t n, bool exchange);
bool inSharedMemory(const cros_gralloc_handle* ch);
bool isYcbcr(uint32_t format);
std::pair<uint32_t, uint32_t> ycbcrOf(common::Dataspace dataspace);
uint32_t waylandTransform(common::Transform t);
extern const wl_buffer_listener kBuffer;
extern const zwp_linux_dmabuf_v1_listener kDmabuf;
extern const wl_shm_listener kShm;
extern const wp_color_representation_manager_v1_listener kColorReps;

// Presentation.cpp
// a frame of a watched window (Task::framesWatched): its own feedback, beside the one of the display's vsyncs
struct FrameFeedback {
    State* st;
    int32_t task;
    int64_t input;
};
int64_t periodOfMhz(int32_t mhz);
std::vector<DisplayConfig> displayConfigs(int32_t w, int32_t h, int64_t period);
extern const wp_presentation_listener kPresentation;
extern const wp_presentation_feedback_listener kFeedback;
extern const wp_presentation_feedback_listener kFrameFeedback;

// Outputs.cpp
extern const wl_output_listener kOutput;
extern const zxdg_output_v1_listener kXdgOutput;

// Pointer.cpp
extern const wl_pointer_listener kPointer;

// Keyboard.cpp
extern const wl_keyboard_listener kKeyboardL;

// Touch.cpp
int32_t contact();
void touchFrame(void* data, wl_touch*);
// a round of the connection was read; null without its file (quirks/)
__attribute__((weak)) void quirkTouchRound(State* st);
void touchCancel(void* data, wl_touch*);

// (mu held) whether the quirk destroys the wl_buffer of a buffer that is dropped, later; a round of the connection. Null without their file (quirks/)
__attribute__((weak)) bool quirkKeepBuffer(State* st, State::Buffer* b);
__attribute__((weak)) void quirkKeptBuffers(State* st);

// DataDevice.cpp
extern const wl_data_device_listener kDataDevice;

// TextInput.cpp
extern const zwp_text_input_v3_listener kTextInput;

}  // namespace aidl::android::hardware::graphics::composer3::impl
