// The desktop's clipboard and drag and drop (wl_data_device).
#include "WaylandState.h"

#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdlib>
#include <thread>

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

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

}  // namespace

const wl_data_device_listener kDataDevice = {dataOffer, dataEnter, dataLeave, dataMotion, dataDrop, dataSelection};

namespace {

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
    const int32_t k = image ? 4 : key ? 3 : uris ? 2 : html ? 1 : 0;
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

}  // namespace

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

}  // namespace aidl::android::hardware::graphics::composer3::impl
