// The seat's keyboard (wl_keyboard): keys, its keymap and layout.
#include "WaylandState.h"

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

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
    // a compositor may leave a window behind another one activated (phoc): no configure tells then that it is in front again
    if (t != nullptr && t->activated && st->activeTask != t->id) {
        st->activeTask = t->id;
        st->tell("focus %d", t->id);
        std::scoped_lock l(st->mu);
        st->overlaysFollow();
    }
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
    // Shift+F12: the overlay of measured values in this window, on or off (the broker's: ahl.Meter)
    if (key == KEY_F12 && (st->f12Taken || (state == WL_KEYBOARD_KEY_STATE_PRESSED && st->modifiers == 1 && st->keyboardTask > 0))) {
        st->f12Taken = state == WL_KEYBOARD_KEY_STATE_PRESSED;
        if (st->f12Taken) st->tell("meter %d", st->keyboardTask);
        return;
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
// the modifiers held are Android's own (its meta state follows the keys), those locked the desktop's; the group is the desktop's
// layout in use. The bridge keeps the modifiers held for the wheel's shortcuts (touch gestures)
void keyboardModifiers(void* data, wl_keyboard*, uint32_t, uint32_t depressed, uint32_t, uint32_t locked, uint32_t group) {
    auto* st = static_cast<State*>(data);
    st->modifiers = depressed;   // (for the wheel's shortcuts: the event thread's, as the pointer's events)
    std::scoped_lock l(st->seatMu);
    st->modifiersLocked = locked;
    if (group == st->layoutGroup) {
        st->seatLocksLocked();   // each time: a lock key's release comes before its modifiers
        return;
    }
    st->layoutGroup = group;
    ALOGI("hwc3-wayland: the keyboard's layout %u", group);
    st->seatLayoutLocked();
}
void keyboardRepeat(void*, wl_keyboard*, int32_t, int32_t) {}

}  // namespace

const wl_keyboard_listener kKeyboardL = {keyboardKeymap, keyboardEnter, keyboardLeave, keyboardKey, keyboardModifiers,
                                         keyboardRepeat};

}  // namespace aidl::android::hardware::graphics::composer3::impl
