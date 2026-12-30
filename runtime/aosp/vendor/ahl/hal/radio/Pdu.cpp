/*
 * SMS PDUs (Pdu.h): 3GPP TS 23.040 (PDU layout, addresses, user data header, time stamps), TS 23.038 (GSM 7 bit default
 * alphabet and its extension table, data coding scheme).
 */
#include "Pdu.h"

#include <cstdio>
#include <cstdlib>

namespace ahl::radio::pdu {

namespace {

// TS 23.038 6.2.1: the default alphabet (septet -> code point); 0x1B is the escape to the extension table
const char32_t kGsm[128] = {
        U'@',  U'£', U'$',  U'¥', U'è', U'é', U'ù', U'ì', U'ò', U'Ç', U'\n', U'Ø', U'ø', U'\r', U'Å', U'å',
        U'Δ',  U'_', U'Φ',  U'Γ', U'Λ', U'Ω', U'Π', U'Ψ', U'Σ', U'Θ', U'Ξ',  0,    U'Æ', U'æ',  U'ß', U'É',
        U' ',  U'!', U'"',  U'#', U'¤', U'%', U'&', U'\'', U'(', U')', U'*', U'+', U',', U'-',  U'.', U'/',
        U'0',  U'1', U'2',  U'3', U'4', U'5', U'6', U'7', U'8', U'9', U':',  U';', U'<', U'=',  U'>', U'?',
        U'¡',  U'A', U'B',  U'C', U'D', U'E', U'F', U'G', U'H', U'I', U'J',  U'K', U'L', U'M',  U'N', U'O',
        U'P',  U'Q', U'R',  U'S', U'T', U'U', U'V', U'W', U'X', U'Y', U'Z',  U'Ä', U'Ö', U'Ñ',  U'Ü', U'§',
        U'¿',  U'a', U'b',  U'c', U'd', U'e', U'f', U'g', U'h', U'i', U'j',  U'k', U'l', U'm',  U'n', U'o',
        U'p',  U'q', U'r',  U's', U't', U'u', U'v', U'w', U'x', U'y', U'z',  U'ä', U'ö', U'ñ',  U'ü', U'à',
};
// TS 23.038 6.2.1.1: the extension table's characters (after the escape)
struct Ext { uint8_t septet; char32_t cp; };
const Ext kGsmExt[] = {{0x0A, U'\f'}, {0x14, U'^'}, {0x28, U'{'}, {0x29, U'}'}, {0x2F, U'\\'}, {0x3C, U'['},
                       {0x3D, U'~'}, {0x3E, U']'}, {0x40, U'|'}, {0x65, U'€'}};
constexpr uint8_t ESC = 0x1B;

int32_t hexDigit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}


std::u32string fromUtf8(const std::string& s) {
    std::u32string r;
    for (size_t i = 0; i < s.size();) {
        const uint8_t c = s[i];
        size_t n = c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : (c >> 3) == 30 ? 4 : 0;
        if (n == 0 || i + n > s.size()) { r.push_back(U'�'); i++; continue; }
        char32_t cp = n == 1 ? c : n == 2 ? (c & 0x1F) : n == 3 ? (c & 0x0F) : (c & 0x07);
        bool good = true;
        for (size_t k = 1; k < n; k++) {
            const uint8_t x = s[i + k];
            if ((x & 0xC0) != 0x80) { good = false; break; }
            cp = cp << 6 | (x & 0x3F);
        }
        if (!good) { r.push_back(U'�'); i++; continue; }
        r.push_back(cp);
        i += n;
    }
    return r;
}

void appendUtf8(std::string& r, char32_t cp) {
    if (cp < 0x80) r += static_cast<char>(cp);
    else if (cp < 0x800) { r += static_cast<char>(0xC0 | cp >> 6); r += static_cast<char>(0x80 | (cp & 0x3F)); }
    else if (cp < 0x10000) {
        r += static_cast<char>(0xE0 | cp >> 12); r += static_cast<char>(0x80 | (cp >> 6 & 0x3F)); r += static_cast<char>(0x80 | (cp & 0x3F));
    } else {
        r += static_cast<char>(0xF0 | cp >> 18); r += static_cast<char>(0x80 | (cp >> 12 & 0x3F));
        r += static_cast<char>(0x80 | (cp >> 6 & 0x3F)); r += static_cast<char>(0x80 | (cp & 0x3F));
    }
}

/** the septets of a code point in the default alphabet (one, or the escape and one), none if it has none */
std::vector<uint8_t> gsmSeptets(char32_t cp) {
    for (uint8_t i = 0; i < 128; i++)
        if (i != ESC && kGsm[i] == cp) return {i};
    for (const Ext& e : kGsmExt)
        if (e.cp == cp) return {ESC, e.septet};
    return {};
}

/** septets to UTF-8: an escape takes the extension table's character, else the default one (TS 23.038 6.2.1.1) */
std::string gsmToUtf8(const std::vector<uint8_t>& septets) {
    std::string r;
    for (size_t i = 0; i < septets.size(); i++) {
        if (septets[i] == ESC && i + 1 < septets.size()) {
            const uint8_t s = septets[++i];
            char32_t cp = s == ESC ? U' ' : kGsm[s];   // (a further table's: a space)
            for (const Ext& e : kGsmExt) if (e.septet == s) cp = e.cp;
            appendUtf8(r, cp);
        } else if (septets[i] != ESC) appendUtf8(r, kGsm[septets[i] & 0x7F]);
    }
    return r;
}

/** n septets at bit position bit of bytes (TS 23.038 6.1.2.1.1: packed, least significant bit first) */
std::vector<uint8_t> unpack(const std::vector<uint8_t>& bytes, size_t bit, size_t n) {
    std::vector<uint8_t> r;
    for (size_t i = 0; i < n; i++, bit += 7) {
        uint32_t v = 0;
        for (size_t k = 0; k < 7; k++) {
            const size_t b = bit + k;
            if (b / 8 < bytes.size() && (bytes[b / 8] >> (b % 8) & 1)) v |= 1u << k;
        }
        r.push_back(static_cast<uint8_t>(v));
    }
    return r;
}

/** septets packed into bytes from bit position bit (bytes grows as needed) */
void pack(std::vector<uint8_t>& bytes, size_t bit, const std::vector<uint8_t>& septets) {
    for (uint8_t s : septets) {
        for (size_t k = 0; k < 7; k++, bit++) {
            if (bit / 8 >= bytes.size()) bytes.push_back(0);
            if (s >> k & 1) bytes[bit / 8] |= static_cast<uint8_t>(1u << (bit % 8));
        }
    }
}

/** UTF-16 (big endian) to UTF-8 */
std::string ucs2ToUtf8(const uint8_t* p, size_t n) {
    std::string r;
    for (size_t i = 0; i + 1 < n; i += 2) {
        char32_t u = p[i] << 8 | p[i + 1];
        if (u >= 0xD800 && u < 0xDC00 && i + 3 < n) {
            const char32_t l = p[i + 2] << 8 | p[i + 3];
            if (l >= 0xDC00 && l < 0xE000) { u = 0x10000 + ((u - 0xD800) << 10) + (l - 0xDC00); i += 2; }
        }
        appendUtf8(r, u);
    }
    return r;
}

/** the digits of an address field (BCD, TS 23.040 9.1.2.3: 0-9 * # a b c, 0xF fills) */
std::string bcdDigits(const uint8_t* p, size_t octets, size_t digits) {
    static const char kDigits[] = "0123456789*#abc";
    std::string r;
    for (size_t i = 0; i < octets && r.size() < digits; i++) {
        for (uint8_t nibble : {static_cast<uint8_t>(p[i] & 0x0F), static_cast<uint8_t>(p[i] >> 4)}) {
            if (r.size() >= digits || nibble == 0x0F) break;
            r += kDigits[nibble];
        }
    }
    return r;
}

/** a number as BCD octets: its digits (without "+"), 0xF to fill */
std::vector<uint8_t> bcd(const std::string& digits) {
    std::vector<uint8_t> r;
    auto nibble = [](char c) -> uint8_t {
        switch (c) {
            case '*': return 0xA;
            case '#': return 0xB;
            case 'a': case 'A': return 0xC;
            case 'b': case 'B': return 0xD;
            case 'c': case 'C': return 0xE;
            default: return static_cast<uint8_t>(c - '0');
        }
    };
    for (size_t i = 0; i < digits.size(); i += 2)
        r.push_back(static_cast<uint8_t>(nibble(digits[i]) | (i + 1 < digits.size() ? nibble(digits[i + 1]) : 0x0F) << 4));
    return r;
}

bool isDialable(const std::string& s) {
    if (s.empty()) return false;
    for (size_t i = 0; i < s.size(); i++)
        if (!((s[i] >= '0' && s[i] <= '9') || s[i] == '*' || s[i] == '#' || (i == 0 && s[i] == '+'))) return false;
    return s != "+";
}

/** an address field (TP-OA, TP-DA, TP-RA: TS 23.040 9.1.2.5): digits international ("+") or unknown, else a name in the
 *  default alphabet (type of number alphanumeric: its length the semi-octets it takes) */
std::vector<uint8_t> address(const std::string& number) {
    std::vector<uint8_t> r;
    if (isDialable(number)) {
        const bool intl = number[0] == '+';
        const std::string digits = intl ? number.substr(1) : number;
        r.push_back(static_cast<uint8_t>(digits.size()));
        r.push_back(intl ? 0x91 : 0x81);
        for (uint8_t b : bcd(digits)) r.push_back(b);
        return r;
    }
    std::vector<uint8_t> septets;
    for (char32_t cp : fromUtf8(number)) {
        std::vector<uint8_t> s = gsmSeptets(cp);
        if (s.empty()) s = {0x3F};   // '?'
        if (septets.size() + s.size() > 11) break;   // 11 septets: 10 octets, the field's longest
        septets.insert(septets.end(), s.begin(), s.end());
    }
    std::vector<uint8_t> packed;
    pack(packed, 0, septets);
    r.push_back(static_cast<uint8_t>((septets.size() * 7 + 3) / 4));
    r.push_back(0xD0);
    r.insert(r.end(), packed.begin(), packed.end());
    return r;
}

/** the SMSC's address in front of a PDU (TS 24.011 8.2.5.2: its length in octets with the type) */
std::vector<uint8_t> smscAddress(const std::string& number) {
    if (!isDialable(number)) return {0};
    const bool intl = number[0] == '+';
    std::vector<uint8_t> digits = bcd(intl ? number.substr(1) : number);
    std::vector<uint8_t> r{static_cast<uint8_t>(digits.size() + 1), static_cast<uint8_t>(intl ? 0x91 : 0x81)};
    r.insert(r.end(), digits.begin(), digits.end());
    return r;
}

uint8_t swappedBcd(int32_t v) { return static_cast<uint8_t>((v % 10) << 4 | (v / 10 % 10)); }

/** TP-SCTS, TP-DT (TS 23.040 9.2.3.11): the local time and its offset from UTC in quarters of an hour */
std::vector<uint8_t> timestamp(const Time& t) {
    const int32_t quarters = std::abs(t.offsetMinutes) / 15;
    uint8_t tz = swappedBcd(quarters);
    if (t.offsetMinutes < 0) tz |= 0x08;
    return {swappedBcd(t.year % 100), swappedBcd(t.month), swappedBcd(t.day), swappedBcd(t.hour), swappedBcd(t.minute),
            swappedBcd(t.second), tz};
}

}  // namespace

std::optional<std::vector<uint8_t>> fromHex(const std::string& s) {
    if (s.size() % 2) return std::nullopt;
    std::vector<uint8_t> r;
    for (size_t i = 0; i < s.size(); i += 2) {
        const int32_t h = hexDigit(s[i]), l = hexDigit(s[i + 1]);
        if (h < 0 || l < 0) return std::nullopt;
        r.push_back(static_cast<uint8_t>(h << 4 | l));
    }
    return r;
}

std::string toHex(const std::vector<uint8_t>& bytes) {
    static const char kHex[] = "0123456789ABCDEF";
    std::string r;
    for (uint8_t b : bytes) { r += kHex[b >> 4]; r += kHex[b & 0xF]; }
    return r;
}

std::optional<Submit> parseSubmit(const std::string& smscHex, const std::string& pduHex, Error* error) {
    *error = Error::FORMAT;
    Submit r;
    if (!smscHex.empty()) {   // the SMSC's address as in front of a PDU (Android: SmsMessage.getSubmitPdu's encodedScAddress)
        auto sc = fromHex(smscHex);
        if (!sc) return std::nullopt;
        if (!sc->empty() && (*sc)[0] > 1 && sc->size() >= static_cast<size_t>((*sc)[0]) + 1) {
            const size_t octets = (*sc)[0] - 1;
            r.smsc = bcdDigits(sc->data() + 2, octets, octets * 2);
            if (((*sc)[1] & 0x70) == 0x10) r.smsc = "+" + r.smsc;
        }
    }
    auto p = fromHex(pduHex);
    if (!p) return std::nullopt;
    const std::vector<uint8_t>& b = *p;
    size_t i = 0;
    auto need = [&](size_t n) { return i + n <= b.size(); };
    if (!need(3)) return std::nullopt;
    const uint8_t first = b[i++];
    if ((first & 0x03) != 0x01) return std::nullopt;   // TP-MTI: SMS-SUBMIT
    const uint8_t vpf = first >> 3 & 0x03;
    r.report = first & 0x20;
    const bool udhi = first & 0x40;
    i++;   // TP-MR (the modem's)
    const size_t digits = b[i++];
    if (!need(1 + (digits + 1) / 2)) return std::nullopt;
    const uint8_t toa = b[i++];
    if ((toa & 0x70) == 0x50) {   // alphanumeric
        r.number = gsmToUtf8(unpack(std::vector<uint8_t>(b.begin() + i, b.begin() + i + (digits + 1) / 2), 0, digits * 4 / 7));
    } else {
        r.number = bcdDigits(b.data() + i, (digits + 1) / 2, digits);
        if ((toa & 0x70) == 0x10) r.number = "+" + r.number;
    }
    i += (digits + 1) / 2;
    if (!need(2)) return std::nullopt;
    i++;   // TP-PID
    const uint8_t dcs = b[i++];
    i += vpf == 2 ? 1 : vpf == 0 ? 0 : 7;   // TP-VP: relative 1 octet, enhanced and absolute 7
    if (!need(1)) return std::nullopt;
    const size_t udl = b[i++];
    const std::vector<uint8_t> ud(b.begin() + i, b.end());

    // TS 23.038 4: the alphabet (0: GSM 7 bit, 1: 8 bit data, 2: UCS-2)
    int32_t alphabet = 0;
    if ((dcs & 0x80) == 0) {   // general data coding (00xx) and automatic deletion (01xx)
        if (dcs & 0x20) { *error = Error::UNSUPPORTED; return std::nullopt; }   // compressed
        alphabet = dcs >> 2 & 0x03;
        if (alphabet == 3) alphabet = 0;
    } else if ((dcs & 0xF0) == 0xF0) alphabet = dcs & 0x04 ? 1 : 0;
    else if ((dcs & 0xF0) == 0xE0) alphabet = 2;
    else if ((dcs & 0xF0) == 0xC0 || (dcs & 0xF0) == 0xD0) alphabet = 0;
    else { *error = Error::UNSUPPORTED; return std::nullopt; }

    size_t headerOctets = 0;
    if (udhi) {   // TS 23.040 9.2.3.24: the user data header's information elements
        if (ud.empty() || ud.size() < static_cast<size_t>(ud[0]) + 1) return std::nullopt;
        headerOctets = ud[0] + 1;
        for (size_t k = 1; k + 1 < headerOctets;) {
            const uint8_t iei = ud[k], len = ud[k + 1];
            if (k + 2 + len > headerOctets) return std::nullopt;
            const uint8_t* v = ud.data() + k + 2;
            if (iei == 0x00 && len == 3) { r.concatRef = v[0]; r.parts = v[1]; r.part = v[2]; }
            else if (iei == 0x08 && len == 4) { r.concatRef = v[0] << 8 | v[1]; r.parts = v[2]; r.part = v[3]; }
            else if (iei == 0x04 || iei == 0x05) r.ports = true;
            else if (iei == 0x24 || iei == 0x25) { *error = Error::UNSUPPORTED; return std::nullopt; }   // national language tables
            k += 2 + len;
        }
        if (r.concatRef >= 0 && (r.parts < 1 || r.part < 1 || r.part > r.parts)) return std::nullopt;
    }
    if (alphabet == 0) {
        const size_t headerSeptets = (headerOctets * 8 + 6) / 7;
        if (udl < headerSeptets || (udl * 7 + 7) / 8 > ud.size()) return std::nullopt;
        r.body = gsmToUtf8(unpack(ud, headerSeptets * 7, udl - headerSeptets));
    } else {
        if (udl > ud.size() || udl < headerOctets) return std::nullopt;
        if (alphabet == 2) r.body = ucs2ToUtf8(ud.data() + headerOctets, udl - headerOctets);
        else { r.text = false; r.body.assign(ud.begin() + headerOctets, ud.begin() + udl); }
    }
    *error = Error::NONE;
    return r;
}

std::optional<Time> parseTime(const std::string& s) {
    Time t;
    char sep = 0;
    int32_t n = 0;
    if (sscanf(s.c_str(), "%4d-%2d-%2d%c%2d:%2d:%2d%n", &t.year, &t.month, &t.day, &sep, &t.hour, &t.minute, &t.second, &n) < 7 ||
        (sep != 'T' && sep != ' '))
        return std::nullopt;
    size_t i = n;
    if (i < s.size() && (s[i] == '.' || s[i] == ',')) while (++i < s.size() && s[i] >= '0' && s[i] <= '9') {}
    if (i < s.size() && (s[i] == '+' || s[i] == '-')) {
        const int32_t sign = s[i] == '-' ? -1 : 1;
        std::string d;
        for (size_t k = i + 1; k < s.size(); k++) if (s[k] >= '0' && s[k] <= '9') d += s[k];
        if (d.size() != 2 && d.size() != 4) return std::nullopt;
        t.offsetMinutes = sign * (std::atoi(d.substr(0, 2).c_str()) * 60 + (d.size() == 4 ? std::atoi(d.substr(2).c_str()) : 0));
    }
    return t;
}

std::vector<std::vector<uint8_t>> encodeDeliver(const Deliver& d, uint8_t concatRef) {
    // the alphabet: the default one where it has every character, else UCS-2; data as 8 bit
    std::vector<std::vector<uint8_t>> units;   // per character: its septets, UTF-16 units or byte
    int32_t alphabet = 0;
    if (!d.text) {
        alphabet = 1;
        for (unsigned char c : d.body) units.push_back({c});
    } else {
        const std::u32string cps = fromUtf8(d.body);
        for (char32_t cp : cps) {
            std::vector<uint8_t> s = gsmSeptets(cp);
            if (s.empty()) { alphabet = 2; break; }
            units.push_back(s);
        }
        if (alphabet == 2) {
            units.clear();
            for (char32_t cp : cps) {
                if (cp >= 0x10000) {   // a surrogate pair: one unit of two, never split
                    const char32_t v = cp - 0x10000, h = 0xD800 + (v >> 10), l = 0xDC00 + (v & 0x3FF);
                    units.push_back({static_cast<uint8_t>(h >> 8), static_cast<uint8_t>(h), static_cast<uint8_t>(l >> 8), static_cast<uint8_t>(l)});
                } else units.push_back({static_cast<uint8_t>(cp >> 8), static_cast<uint8_t>(cp)});
            }
        }
    }
    // the room of one PDU: 160 septets, 140 octets; of a part, less its header (6 octets: 153 septets, 134 octets)
    const size_t whole = alphabet == 0 ? 160 : 140, partRoom = alphabet == 0 ? 153 : 134;
    size_t total = 0;
    for (const auto& u : units) total += u.size();
    std::vector<std::vector<std::vector<uint8_t>>> parts(1);
    if (total > whole) {
        size_t used = 0;
        for (const auto& u : units) {
            if (used + u.size() > partRoom) { parts.emplace_back(); used = 0; }
            parts.back().push_back(u);
            used += u.size();
        }
    } else parts[0] = units;
    if (parts.size() > 255) parts.resize(255);

    uint8_t dcs = alphabet == 0 ? 0x00 : alphabet == 1 ? 0x04 : 0x08;
    if (d.messageClass >= 0 && d.messageClass <= 3) dcs |= static_cast<uint8_t>(0x10 | d.messageClass);
    const std::vector<uint8_t> sc = smscAddress(d.smsc), oa = address(d.number), scts = timestamp(d.time);
    std::vector<std::vector<uint8_t>> r;
    for (size_t k = 0; k < parts.size(); k++) {
        const bool concat = parts.size() > 1;
        std::vector<uint8_t> p(sc);
        p.push_back(static_cast<uint8_t>(0x04 | (concat ? 0x40 : 0)));   // SMS-DELIVER, no more messages, TP-UDHI
        p.insert(p.end(), oa.begin(), oa.end());
        p.push_back(0x00);   // TP-PID
        p.push_back(dcs);
        p.insert(p.end(), scts.begin(), scts.end());
        std::vector<uint8_t> ud;
        if (concat) ud = {0x05, 0x00, 0x03, concatRef, static_cast<uint8_t>(parts.size()), static_cast<uint8_t>(k + 1)};
        size_t udl;
        if (alphabet == 0) {
            std::vector<uint8_t> septets;
            for (const auto& u : parts[k]) septets.insert(septets.end(), u.begin(), u.end());
            const size_t headerSeptets = (ud.size() * 8 + 6) / 7;
            pack(ud, headerSeptets * 7, septets);
            udl = headerSeptets + septets.size();
            ud.resize((udl * 7 + 7) / 8);
        } else {
            for (const auto& u : parts[k]) ud.insert(ud.end(), u.begin(), u.end());
            udl = ud.size();
        }
        p.push_back(static_cast<uint8_t>(udl));
        p.insert(p.end(), ud.begin(), ud.end());
        r.push_back(std::move(p));
    }
    return r;
}

std::vector<uint8_t> encodeStatusReport(uint8_t mr, const std::string& number, const Time& taken, const Time& discharged,
                                        uint8_t status) {
    std::vector<uint8_t> p{0x00, 0x06, mr};   // no SMSC address; SMS-STATUS-REPORT, no more messages, of an SMS-SUBMIT
    const std::vector<uint8_t> ra = address(number), scts = timestamp(taken), dt = timestamp(discharged);
    p.insert(p.end(), ra.begin(), ra.end());
    p.insert(p.end(), scts.begin(), scts.end());
    p.insert(p.end(), dt.begin(), dt.end());
    p.push_back(status);
    return p;
}

}  // namespace ahl::radio::pdu
