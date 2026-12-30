// The radio HAL's SMS PDUs (hal/radio/Pdu.cpp): what an app may put into an SMS-SUBMIT, also malformed, and the parts of a received message.
#include "../aosp/vendor/ahl/hal/radio/Pdu.h"

#include <cstdio>

using namespace ahl::radio::pdu;

static int32_t failed = 0;

static void check(const char* what, bool holds) {
    printf("%s %s\n", holds ? "ok  " : "FAIL", what);
    if (!holds) failed = 1;
}

int main() {
    const std::string to = "0B911497214365F700";   // +41791234567, then the protocol
    Error e;
    auto s = parseSubmit("07911497949900F0", "2100" + to + "0005C8309BFD06", &e);
    check("a text with its number, SMSC and the report asked for",
          s && s->body == "Hallo" && s->number == "+41791234567" && s->smsc == "+41794999000" && s->report && s->text);
    s = parseSubmit("", "0100" + to + "00039B4D18", &e);
    check("an escape after an escape is a space, no NUL", s && s->body == " a");
    s = parseSubmit("", "01000081", &e);
    check("no number and nothing after it: refused", !s && e == Error::FORMAT);
    s = parseSubmit("", "4100" + to + "0403027000", &e);
    check("data that ends with an empty element of its header: taken", s && !s->text && s->body.empty());
    s = parseSubmit("", "4100" + to + "040205FF", &e);
    check("a header longer than the data: refused", !s && e == Error::FORMAT);

    Deliver d;
    d.number = "+41791234567";
    d.body.assign(160, 'a');
    check("160 characters: one PDU", encodeDeliver(d, 1).size() == 1);
    d.body += 'a';
    check("161: two", encodeDeliver(d, 1).size() == 2);
    d.body.clear();
    for (int32_t i = 0; i < 36; i++) d.body += "\xF0\x9F\x98\x80";   // D83D DE00: 144 octets
    const auto parts = encodeDeliver(d, 1);
    check("surrogate pairs in two PDUs: none is split", parts.size() == 2 && parts[0].back() == 0x00 && parts[0][parts[0].size() - 2] == 0xDE);

    const auto t = parseTime("2026-12-30T10:11:12+01:00");
    check("a time with its offset", t && t->hour == 10 && t->offsetMinutes == 60);
    check("no time", !parseTime("soon"));
    return failed;
}
