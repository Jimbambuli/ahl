// The lines of the broker (ahl.DesktopTasks).
#include "WaylandState.h"

#include <inttypes.h>
#include <sys/stat.h>

namespace aidl::android::hardware::graphics::composer3::impl {

// the broker's lines (ahl.DesktopTasks), told as soon as Android knows a task, before or after its first layers: "app ID APPID
// TITLE", the task's window is made named as its app (again: a new title); "home ID", the home task is no window of the
// desktop: it gets none, its layers make none; "removed ID", the task is gone (its window goes without
// waiting for a frame without its layers); "activate ID TOKEN", an activity was started into the task from the desktop's
// launcher or a notification with this token; "launched ID BY", an activity was started into the task by the app of task BY, the task the
// desktop had active (xdg-activation-v1, activateWith); "attention ID", one without the user (attention); "parent ID BY", before "app": the task is a dialog of the system for the app in task BY (attachDialog); "kept ID", the broker left the task's size as it was after the desktop's
// "resize" (the open configure is acknowledged now); "pointer ID touch|mouse", the left button over the task's window is a finger
// (the app's setting "mouse as touch") or the mouse; "gestures ID on|off", the app's setting "mouse shortcuts as touch
// gestures" (Ctrl + wheel: two fingers; off: the wheel); "decoration ID client|server", before "app" and when the user changes
// it: the decoration the window asks the compositor for (xdg-decoration; client: the window bar is the broker's side's, the
// bridge draws the shadow and the band); "icon ID SIZE" with a memfd of the pixels, the icon of the task's toplevels
// (setIcon); "move ID", "edge ID EDGES", "menu ID X Y", "minimize ID", "maximize ID on|off": what
// the window bar asks of the desktop (request; where the desktop does not minimize, "minimize" takes the
// window away until "front ID", a start, or its layers after a frame without them: toBackground). The bridge tells back "decoration ID client|server" (what the compositor
// does; client also without the protocol) and "state ID [maximized] [fullscreen] [tiled] [away]", "desktop PLACE MAXIMIZES W H" (tellDesktop), "capabilities [minimize] [menu]" (tellCapabilities),
// "unshown ID" (in the background before its first frame); of a system dialog's window (ID
// < 0) "dialog ID W H" (made, a new size: display pixels), "decoration ID client|server" and "gone ID", for its caption, which
// asks "move ID"; of an app's window of no task that is a toplevel of its own "owner UID", answered "owner UID APPID TITLE"
// (the app of UID, the window's name), and its caption's as a system dialog's, "dialog ID W H UID" (the app's name)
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
        dialogOf.erase(id);
        fingers.erase(id);
        wishes.erase(id);
        taskIcons.erase(id);
        pips.erase(id);
        exportAsked.erase(id);
        fullscreens.erase(id);
        minimized.erase(id);
        background.erase(id);
        aspects.erase(id);
        sessionOf.erase(id);
        ownSizes.erase(id);
        fast.erase(id);
        watched.erase(id);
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
    if (sscanf(line.c_str(), "front %d", &id) == 1) {   // Android brought the task to its front: it may have a window again
        std::unique_lock l(mu);
        minimized.erase(id);
        background.erase(id);
        return;
    }
    int32_t of = 0;
    if (sscanf(line.c_str(), "parent %d %d", &id, &of) == 2) {
        std::unique_lock l(mu);
        for (auto up = std::optional(of); up; ) {   // a circle of parents would be a protocol error, the end of the connection
            if (*up == id) return;
            auto next = dialogOf.find(*up);
            up = next != dialogOf.end() ? std::optional(next->second) : std::nullopt;
        }
        if (auto known = dialogOf.find(id); known != dialogOf.end() && known->second == of) return;   // told with each new title
        dialogOf[id] = of;
        if (auto it = tasks.find(id); it != tasks.end()) {
            detachDialog(it->second.get());   // (it was another app's)
            attachDialog(it->second.get());
            wl_display_flush(dpy);
        }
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
    if (const int32_t n = sscanf(line.c_str(), "session %d %255s %7s", &id, sid, whose); n >= 2) {   // before "app": the app's session of the desktop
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
    if (line.rfind("meter ", 0) == 0) {   // the overlay of measured values (Meter.cpp)
        ::android::base::unique_fd fd;
        int32_t w = 0, h = 0, y = 0;
        if (sscanf(line.c_str(), "meter %d %d %d %d", &id, &w, &h, &y) == 4) {
            if (received.empty()) {
                ALOGE("hwc3-wayland: %s without its memfd", line.c_str());
                return;
            }
            fd = std::move(received.front());
            received.pop_front();
        }
        meterLine(id, w, h, y, fd);
        return;
    }
    if (sscanf(line.c_str(), "vsync %d %15s", &id, how) == 2) {   // the app draws as fast as it can ("fast") or with the desktop ("on")
        std::scoped_lock l(mu);
        if (strcmp(how, "fast") == 0) fast.insert(id); else fast.erase(id);
        return;
    }
    if (sscanf(line.c_str(), "frames %d %15s", &id, how) == 2) {   // a window's frames told ("on") or not ("off")
        std::scoped_lock l(mu);
        const bool on = strcmp(how, "on") == 0;
        if (on) watched.insert(id); else watched.erase(id);   // (told with "app", before its first layers)
        auto it = tasks.find(id);
        if (it == tasks.end()) return;
        Task* t = it->second.get();
        t->framesWatched = on;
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
        if (t->configures.empty() || t->resizing) return;   // (a newer size is under way: its frame answers the configure)
        if (t->awaitsSize != 0) {
            configureFirst(t, t->configures.back().serial);
            commitFirst(t);
            return;
        }
        xdg_surface_ack_configure(t->xsurface, t->configures.back().serial);
        t->configures.clear();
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
        background.erase(id);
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

}  // namespace aidl::android::hardware::graphics::composer3::impl
