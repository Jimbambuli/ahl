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

}  // namespace

const zwp_text_input_v3_listener kTextInput = {textEnter, textLeave, textPreedit, textCommitString, textDelete, textDoneEvent};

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

}  // namespace aidl::android::hardware::graphics::composer3::impl
