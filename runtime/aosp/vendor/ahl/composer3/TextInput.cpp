// The desktop's input method (text-input-v3) for the editor Android has focused.
#include "WaylandState.h"

namespace aidl::android::hardware::graphics::composer3::impl {

namespace {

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
    if (st->text.enabled) ALOGI("hwc3-wayland: text input: the focus left Android's window");
    st->text.enabled = false;
    st->text.composing = false;
    st->text.commit.clear(), st->text.preedit.clear(), st->text.before = st->text.after = 0;
}
void textPreedit(void* data, zwp_text_input_v3*, const char* text, int32_t begin, int32_t end) {
    auto* st = static_cast<State*>(data);
    st->text.preedit = text != nullptr ? text : "";
    st->text.begin = begin, st->text.end = end;
}
void textCommitString(void* data, zwp_text_input_v3*, const char* text) {
    static_cast<State*>(data)->text.commit = text != nullptr ? text : "";
}
void textDelete(void* data, zwp_text_input_v3*, uint32_t before, uint32_t after) {
    auto* st = static_cast<State*>(data);
    st->text.before = before, st->text.after = after;
}
void textDoneEvent(void* data, zwp_text_input_v3*, uint32_t serial) { static_cast<State*>(data)->textDone(serial); }

}  // namespace

const zwp_text_input_v3_listener kTextInput = {textEnter, textLeave, textPreedit, textCommitString, textDelete, textDoneEvent};

// the broker's "ime ..." (State::textInput)
void State::textLine(const std::string& line) {
    uint32_t hint = 0, purpose = 0;
    int32_t a = 0, b = 0, c = 0, d = 0, n = 0;
    if (sscanf(line.c_str(), "ime on %u %u", &hint, &purpose) == 2) {
        const bool again = text.wanted;
        text.wanted = true;
        text.hint = hint, text.purpose = purpose;
        text.aroundKnown = text.cursorKnown = false;   // a new editor (or the same one restarted): its state comes anew
        if (again && text.enabled) {   // another editor: enabled anew (text-input-v3: enable at each change of the active input)
            zwp_text_input_v3_disable(textInput);
            zwp_text_input_v3_commit(textInput);
            text.commits++;
            text.enabled = false;
        }
        textSync();
    } else if (line == "ime off") {
        text.wanted = false;
        textSync();
    } else if (line == "ime show" && text.enabled) {   // enabled once more, as the toolkits do at a tap: the compositor shows its keyboard again
        zwp_text_input_v3_enable(textInput);
        ALOGI("hwc3-wayland: text input: the keyboard asked for");
        textState();
    } else if (sscanf(line.c_str(), "ime text %n%*s %d %d", &n, &a, &b) == 2) {
        const size_t at = static_cast<size_t>(n);
        text.around = fromHex(line.substr(at, line.find(' ', at) - at));
        text.cursor = a, text.anchor = b;
        text.aroundKnown = true;
        textState();
    } else if (sscanf(line.c_str(), "ime cursor %d %d %d %d", &a, &b, &c, &d) == 4) {
        text.cx = a, text.cy = b, text.cw = c, text.ch = d;
        text.cursorKnown = true;
        textState();
    }
}

// text input enabled while an editor is on and a window of Android's has the text input focus
void State::textSync() {
    if (textInput == nullptr) return;
    const bool want = text.wanted && textSurface != nullptr;
    if (want == text.enabled) return;
    if (want) {
        zwp_text_input_v3_enable(textInput);
        text.enabled = true;
        text.composing = false;
        const Task* t = taskOf(textSurface);
        ALOGI("hwc3-wayland: text input enabled on task %d: hint 0x%x purpose %u", t ? t->id : 0, text.hint, text.purpose);
        text.applied = false;
        textState();   // its state, committed with the enable
    } else {
        zwp_text_input_v3_disable(textInput);
        zwp_text_input_v3_commit(textInput);
        text.commits++;
        text.enabled = false;
        ALOGI("hwc3-wayland: text input disabled");
    }
}

// the editor's state to the compositor (text-input-v3: double-buffered, applied with the commit)
void State::textState() {
    if (!text.enabled) return;
    zwp_text_input_v3_set_content_type(textInput, text.hint, text.purpose);
    if (text.aroundKnown) {
        zwp_text_input_v3_set_surrounding_text(textInput, text.around.c_str(), text.cursor, text.anchor);
        zwp_text_input_v3_set_text_change_cause(textInput, text.applied ? ZWP_TEXT_INPUT_V3_CHANGE_CAUSE_INPUT_METHOD
                                                                       : ZWP_TEXT_INPUT_V3_CHANGE_CAUSE_OTHER);
    }
    text.applied = false;
    const Task* t = textSurface != nullptr ? taskOf(textSurface) : nullptr;
    if (text.cursorKnown && t != nullptr) {   // display pixels -> the window's surface (logical), as the pointer's inverse
        const int32_t x = static_cast<int32_t>(std::lround((text.cx - t->x) / scale)) + t->margin;
        const int32_t y = static_cast<int32_t>(std::lround((text.cy - t->y) / scale)) + t->margin;
        const int32_t w = std::max(1, static_cast<int32_t>(std::lround(text.cw / scale)));
        const int32_t h = std::max(1, static_cast<int32_t>(std::lround(text.ch / scale)));
        zwp_text_input_v3_set_cursor_rectangle(textInput, x, y, w, h);
        ALOGI("hwc3-wayland: text input: the cursor at %d,%d %dx%d on task %d", x, y, w, h, t->id);
    }
    zwp_text_input_v3_commit(textInput);
    text.commits++;
}

// what the desktop's input method did, to the world's input method (it applies it in text-input-v3's order)
void State::textDone(uint32_t serial) {
    const bool any = !text.commit.empty() || !text.preedit.empty() || text.before != 0 || text.after != 0 || text.composing;
    // the same preedit again and nothing else (a compositor tells the input method's state anew after each of the client's
    // commits, KWin: with an older serial): nothing changes, not applied again (it would replace the editor's composing text
    // with itself, and its new state would be told and answered again)
    const bool same = text.commit.empty() && text.before == 0 && text.after == 0 && text.composing && text.preedit == text.shown &&
                      text.begin == text.shownBegin && text.end == text.shownEnd;
    if (text.enabled && any && !same) {
        char nums[64];
        snprintf(nums, sizeof(nums), " %d %d", text.begin, text.end);
        tellRaw("ime apply " + std::to_string(text.before) + " " + std::to_string(text.after) + " " + hexOf(text.commit) + " " +
                hexOf(text.preedit) + nums);
        ALOGI("hwc3-wayland: text input: done %u (%u commits): delete %u/%u bytes, commit %zu bytes, preedit %zu bytes", serial,
              text.commits, text.before, text.after, text.commit.size(), text.preedit.size());
        text.applied = true;
        text.composing = !text.preedit.empty();
        text.shown = text.preedit, text.shownBegin = text.begin, text.shownEnd = text.end;
    }
    text.commit.clear(), text.preedit.clear(), text.begin = text.end = 0, text.before = text.after = 0;
}

}  // namespace aidl::android::hardware::graphics::composer3::impl
