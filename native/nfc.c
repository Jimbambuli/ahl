/*
 * ahl_nfc: the NFC helper of AHL's NFC HAL (aosp/vendor/ahl/hal/nfc/Nfc.cpp, bionic, no way to pcscd): the tags on the desktop's
 * contactless smart card reader from here over a socket (protocol ahl_nfc.h).
 *
 *   ahl_nfc                    prints "nfc READER" for each contactless reader pcscd has now
 *   ahl_nfc FD PROGRAM ARG...  starts PROGRAM (ahl sandbox hal) with one end of a socket pair at FD and serves the other end
 *
 * The reader stays the desktop's: only while the HAL wants tags (AHL_NFC_POLL) is there a connection to pcscd and, with a tag on the
 * reader, one to the card, always shared; a card another program holds alone is tried again later.
 * PC/SC tells no reader's kind: a reader is contactless by its name or by the card on it, whose ATR has PC/SC's form for contactless
 * cards (PC/SC part 3, 3.1.3.2.3). A reader with another card on it is none (a security key with NFC in its name).
 * Cards of ISO 14443-4 take APDUs as they are; the commands of storage cards (type 2, MIFARE Classic, ISO 15693) become PC/SC part 3's
 * (READ BINARY, UPDATE BINARY, LOAD KEYS, GENERAL AUTHENTICATE), any other command a transparent exchange where the reader has one.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/eventfd.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include "ahl_nfc.h"

/* pcsc-lite's client library, loaded only here (its headers are not needed to build): winscard.h, pcsclite.h of its stable ABI */
typedef long LONG;
typedef unsigned long DWORD;
#define MAX_ATR 33
typedef struct {
    const char* reader;
    void* user;
    DWORD current, event, atr_len;
    unsigned char atr[MAX_ATR];
} READERSTATE;
typedef struct { unsigned long protocol, length; } IO_REQUEST;

#define S_OK_ 0L
#define E_CANCELLED 0x80100002L
#define E_SHARING 0x8010000BL
#define E_NO_READERS 0x8010002EL
#define E_TIMEOUT 0x8010000AL
#define W_RESET_CARD 0x80100068L
#define SCOPE_SYSTEM 2
#define SHARE_SHARED 2
#define PROTOCOL_ANY 3        /* T=0, T=1 */
#define LEAVE_CARD 0
#define STATE_UNAWARE 0x0000
#define STATE_CHANGED 0x0002
#define STATE_PRESENT 0x0020
#define STATE_MUTE 0x0200
#define INFINITE_ 0xFFFFFFFFUL
#define PNP "\\\\?PnP?\\Notification"
#define MAX_READERS 16

static LONG (*establish)(DWORD, const void*, const void*, LONG*);
static LONG (*release)(LONG);
static LONG (*list_readers)(LONG, const char*, char*, DWORD*);
static LONG (*status_change)(LONG, DWORD, READERSTATE*, DWORD);
static LONG (*cancel)(LONG);
static LONG (*connect_card)(LONG, const char*, DWORD, DWORD, LONG*, DWORD*);
static LONG (*reconnect)(LONG, DWORD, DWORD, DWORD, DWORD*);
static LONG (*disconnect)(LONG, DWORD);
static LONG (*begin)(LONG);
static LONG (*end)(LONG, DWORD);
static LONG (*transmit)(LONG, const IO_REQUEST*, const unsigned char*, DWORD, IO_REQUEST*, unsigned char*, DWORD*);

/* LONG has 64 bits, the codes 32 */
static uint32_t code(LONG r) { return (uint32_t)r; }

static bool load(void) {
    void* l = dlopen("libpcsclite.so.1", RTLD_NOW);
    if (l == NULL) { fprintf(stderr, "ahl_nfc: no PC/SC: %s\n", dlerror()); return false; }
    const struct { void* to; const char* name; } S[] = {
        {&establish, "SCardEstablishContext"}, {&release, "SCardReleaseContext"}, {&list_readers, "SCardListReaders"},
        {&status_change, "SCardGetStatusChange"}, {&cancel, "SCardCancel"}, {&connect_card, "SCardConnect"},
        {&reconnect, "SCardReconnect"}, {&disconnect, "SCardDisconnect"}, {&begin, "SCardBeginTransaction"},
        {&end, "SCardEndTransaction"}, {&transmit, "SCardTransmit"},
    };
    for (size_t i = 0; i < sizeof S / sizeof *S; i++) {
        void* f = dlsym(l, S[i].name);
        if (f == NULL) { fprintf(stderr, "ahl_nfc: libpcsclite.so.1 without %s\n", S[i].name); return false; }
        memcpy(S[i].to, &f, sizeof f);
    }
    return true;
}

/* an ATR the reader made of a contactless card's answers: 3B 8n 80 01, n historical bytes, checksum */
static bool contactless_atr(const uint8_t* a, size_t n) {
    if (n < 5 || a[0] != 0x3B || (a[1] & 0xF0) != 0x80 || a[2] != 0x80 || a[3] != 0x01 || n != 5u + (a[1] & 0x0F)) return false;
    uint8_t x = 0;
    for (size_t i = 1; i < n; i++) x ^= a[i];
    return x == 0;
}

/* parts of the names of contactless readers and slots (the CCID driver's: the maker, the product, its interface) */
static bool contactless_name(const char* name) {
    static const char* const PARTS[] = {
        "contactless", "picc", "nfc", "rfid", " cl ", "-cl", "acr122", "acr125", "acr128", "acr1311", "omnikey 5x21", "5021", "5022", "5023",
        "5025", "5321", "5421", "5422", "5427", "scl01", "scl3711", "sdi01", "3700 f", "3701 f", "4701 f", "4711 f", "prox", "pasori", "rc-s", "springcard",
    };
    for (size_t i = 0; i < sizeof PARTS / sizeof *PARTS; i++) if (strcasestr(name, PARTS[i]) != NULL) return true;
    return false;
}

static bool contactless(const READERSTATE* s) {
    if ((s->event & STATE_PRESENT) && !(s->event & STATE_MUTE) && s->atr_len > 0) return contactless_atr(s->atr, s->atr_len);
    return contactless_name(s->reader);
}

/* the readers' names (in buf) into states, with them pcscd's notice of readers that come and go if it is wanted */
static uint32_t readers(LONG ctx, char* buf, size_t size, READERSTATE* s, bool pnp) {
    DWORD n = size;
    uint32_t k = 0;
    memset(s, 0, (MAX_READERS + 1) * sizeof *s);
    if (list_readers(ctx, NULL, buf, &n) == S_OK_)
        for (const char* p = buf; *p != 0 && k < MAX_READERS; p += strlen(p) + 1) s[k++].reader = p;
    if (pnp) s[k++].reader = PNP;
    return k;
}

static int32_t probe(void) {
    LONG ctx;
    if (!load()) return 0;
    const LONG r = establish(SCOPE_SYSTEM, NULL, NULL, &ctx);
    if (r != S_OK_) { fprintf(stderr, "ahl_nfc: no pcscd (0x%08x)\n", code(r)); return 0; }
    char buf[4096];
    READERSTATE s[MAX_READERS + 1];
    const uint32_t n = readers(ctx, buf, sizeof buf, s, false);
    if (n > 0 && status_change(ctx, 0, s, n) == S_OK_)
        for (uint32_t i = 0; i < n; i++) {
            const bool c = contactless(&s[i]);
            fprintf(stderr, "ahl_nfc: reader \"%s\": %s\n", s[i].reader, c ? "contactless" : "not contactless");
            if (c) printf("nfc %s\n", s[i].reader);
        }
    release(ctx);
    return 0;
}

static int32_t sock = -1;

static void put(uint32_t type, uint32_t seq, uint32_t value, const void* data, size_t n) {
    struct ahl_nfc_msg m = {.type = type, .seq = seq, .value = value};
    if (n > 0) memcpy(m.data, data, n);
    if (send(sock, &m, AHL_NFC_HDR + n, MSG_NOSIGNAL) != (ssize_t)(AHL_NFC_HDR + n)) perror("ahl_nfc: send");
}

/* --- the watcher: a thread that waits for cards with a context of its own, while the HAL wants tags */

static struct {
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t cond;
    bool running, stop, done;
    LONG ctx;
    bool has_ctx;
    /* what it saw last */
    uint32_t change;   /* counts its news */
    bool present;
    char reader[256];
    uint32_t count;    /* pcscd's count of the reader's cards */
    uint8_t atr[MAX_ATR];
    size_t atr_len;
} w = {.lock = PTHREAD_MUTEX_INITIALIZER, .cond = PTHREAD_COND_INITIALIZER};
static int32_t news = -1;

static void tell(const READERSTATE* s) {
    pthread_mutex_lock(&w.lock);
    const uint32_t count = s == NULL ? 0 : (uint32_t)(s->event >> 16) & 0xFFFF;
    const bool same = s == NULL ? !w.present : w.present && strcmp(w.reader, s->reader) == 0 && w.count == count && w.atr_len == s->atr_len && memcmp(w.atr, s->atr, s->atr_len) == 0;
    if (!same) {
        w.present = s != NULL;
        if (s != NULL) {
            snprintf(w.reader, sizeof w.reader, "%s", s->reader);
            w.count = count; w.atr_len = s->atr_len;
            memcpy(w.atr, s->atr, sizeof w.atr);
        }
        w.change++;
        const uint64_t one = 1;
        (void)!write(news, &one, sizeof one);
    }
    pthread_mutex_unlock(&w.lock);
}

/* the readers' cards until pcscd or the set of readers changes */
static void watch(LONG ctx) {
    static char buf[4096];
    static READERSTATE s[MAX_READERS + 1];
    const uint32_t n = readers(ctx, buf, sizeof buf, s, true);
    bool first = true;
    while (!w.stop) {
        /* the first call tells the state now; the notice of readers has none and would not return */
        const LONG r = status_change(ctx, first ? 0 : INFINITE_, s, first ? n - 1 : n);
        if (first && n == 1) tell(NULL);
        else if (r != S_OK_ && code(r) != E_TIMEOUT) { if (code(r) != E_CANCELLED) tell(NULL); return; }
        first = false;
        const READERSTATE* found = NULL;
        for (uint32_t i = 0; i < n; i++) {
            s[i].current = s[i].event & ~(DWORD)STATE_CHANGED;
            if (i < n - 1 && found == NULL && (s[i].event & STATE_PRESENT) && !(s[i].event & STATE_MUTE) && contactless_atr(s[i].atr, s[i].atr_len)) found = &s[i];
        }
        tell(found);
        if (s[n - 1].event & STATE_CHANGED) return;   /* a reader came or went */
    }
}

static void* watcher(void* arg) {
    (void)arg;
    while (!w.stop) {
        LONG ctx;
        const LONG r = establish(SCOPE_SYSTEM, NULL, NULL, &ctx);
        if (r == S_OK_) {
            pthread_mutex_lock(&w.lock); w.ctx = ctx; w.has_ctx = true; pthread_mutex_unlock(&w.lock);
            watch(ctx);
            pthread_mutex_lock(&w.lock); w.has_ctx = false; pthread_mutex_unlock(&w.lock);
            release(ctx);
        } else tell(NULL);
        /* pcscd not there or restarting: again after 2 s; a changed set of readers: after a moment */
        struct timespec t;
        clock_gettime(CLOCK_REALTIME, &t);
        if (r == S_OK_) { t.tv_nsec += 100000000; if (t.tv_nsec >= 1000000000) { t.tv_nsec -= 1000000000; t.tv_sec++; } }
        else t.tv_sec += 2;
        pthread_mutex_lock(&w.lock);
        while (!w.stop && pthread_cond_timedwait(&w.cond, &w.lock, &t) == 0) {}
        pthread_mutex_unlock(&w.lock);
    }
    pthread_mutex_lock(&w.lock); w.done = true; pthread_cond_broadcast(&w.cond); pthread_mutex_unlock(&w.lock);
    return NULL;
}

static void watch_start(void) {
    if (w.running) return;
    w.stop = w.done = w.present = false;
    w.running = pthread_create(&w.thread, NULL, watcher, NULL) == 0;
}

static void watch_stop(void) {
    if (!w.running) return;
    pthread_mutex_lock(&w.lock);
    w.stop = true;
    pthread_cond_broadcast(&w.cond);
    while (!w.done) {   /* again: a wait that begins after a cancel does not see it */
        if (w.has_ctx) cancel(w.ctx);
        struct timespec t;
        clock_gettime(CLOCK_REALTIME, &t);
        t.tv_nsec += 20000000;
        if (t.tv_nsec >= 1000000000) { t.tv_nsec -= 1000000000; t.tv_sec++; }
        pthread_cond_timedwait(&w.cond, &w.lock, &t);
    }
    pthread_mutex_unlock(&w.lock);
    pthread_join(w.thread, NULL);
    w.running = false;
}

/* --- the card */

static LONG ctx, card;
static bool has_ctx, connected, reported, retry;
static DWORD protocol;
static uint32_t seen;   /* the watcher's news done */
static struct ahl_nfc_tag tag;
static char reader[256];
static enum { UNTRIED, PCSC, PN532, NONE } through;   /* the reader's way for a tag's own commands */

/* an APDU to the card or, with the class FF, to the reader; the answer's length without its status word, -1: none; *sw the status word */
static int32_t apdu(const uint8_t* c, size_t n, uint8_t* out, size_t size, uint32_t* sw) {
    uint8_t r[AHL_NFC_MAX_DATA + 2];
    const IO_REQUEST pci = {protocol, sizeof pci};
    LONG e = S_OK_;
    for (uint32_t i = 0; i < 2; i++) {
        DWORD len = sizeof r;
        e = transmit(card, &pci, c, n, NULL, r, &len);
        if (e == S_OK_) {
            if (len < 2 || len - 2 > size) return -1;
            *sw = (uint32_t)r[len - 2] << 8 | r[len - 1];
            memcpy(out, r, len - 2);
            return (int32_t)(len - 2);
        }
        if (code(e) != W_RESET_CARD || reconnect(card, SHARE_SHARED, PROTOCOL_ANY, LEAVE_CARD, &protocol) != S_OK_) break;
        /* another program reset the card: a reader's command is the same after it, a card's application is gone */
        if (c[0] != 0xFF) break;
    }
    fprintf(stderr, "ahl_nfc: no answer (0x%08x)\n", code(e));
    return -1;
}

static bool ok(const uint8_t* c, size_t n, uint8_t* out, size_t size, int32_t* len) {
    uint32_t sw = 0;
    const int32_t r = apdu(c, n, out, size, &sw);
    if (len != NULL) *len = r;
    return r >= 0 && sw == 0x9000;
}

static bool read_block(uint8_t block, uint8_t le, uint8_t* out) {
    const uint8_t c[] = {0xFF, 0xB0, 0x00, block, le};
    int32_t n;
    uint8_t r[256];
    if (!ok(c, sizeof c, r, sizeof r, &n) || n < le) return false;
    memcpy(out, r, le);
    return true;
}

static bool write_block(uint8_t block, const uint8_t* data, uint8_t n) {
    uint8_t c[5 + 32] = {0xFF, 0xD6, 0x00, block, n}, r[16];
    if (n > 32) return false;
    memcpy(c + 5, data, n);
    return ok(c, 5u + n, r, sizeof r, NULL);
}

/* the tag's own command through the reader: PC/SC part 3's transparent exchange, or a PN532's InCommunicateThru (ACS ACR122U) */
static int32_t exchange_through(const uint8_t* f, size_t n, uint8_t* out, size_t size) {
    if (n > 200) return -1;
    uint8_t c[256], r[300];
    int32_t len = -1;
    if (through == UNTRIED && strcasestr(reader, "ACR122") != NULL) through = PN532;
    if (through == PN532) {
        const uint8_t h[] = {0xFF, 0x00, 0x00, 0x00, (uint8_t)(n + 2), 0xD4, 0x42};
        memcpy(c, h, sizeof h); memcpy(c + sizeof h, f, n);
        if (!ok(c, sizeof h + n, r, sizeof r, &len) || len < 3 || r[0] != 0xD5 || r[1] != 0x43 || (r[2] & 0x3F) != 0 || (size_t)len - 3 > size) return -1;
        memcpy(out, r + 3, (size_t)len - 3);
        return len - 3;
    }
    if (through == NONE || begin(card) != S_OK_) return -1;
    static const uint8_t OPEN[] = {0xFF, 0xC2, 0x00, 0x00, 0x02, 0x81, 0x00, 0x00}, CLOSE[] = {0xFF, 0xC2, 0x00, 0x00, 0x02, 0x82, 0x00, 0x00};
    int32_t got = -1;
    const bool opened = ok(OPEN, sizeof OPEN, r, sizeof r, NULL);
    if (through == UNTRIED) through = opened ? PCSC : NONE;
    if (opened) {
        const uint8_t h[] = {0xFF, 0xC2, 0x00, 0x01, (uint8_t)(n + 2), 0x95, (uint8_t)n};   /* transceive */
        memcpy(c, h, sizeof h); memcpy(c + sizeof h, f, n);
        c[sizeof h + n] = 0x00;
        if (n < 0x80 && ok(c, sizeof h + n + 1, r, sizeof r, &len))
            for (int32_t i = 0; i + 1 < len;) {   /* data objects: 97 the tag's answer */
                int32_t l = r[i + 1], at = i + 2;
                if (l == 0x81 && at < len) l = r[at++];
                if (at + l > len) break;
                if (r[i] == 0x97 && (size_t)l <= size) { memcpy(out, r + at, (size_t)l); got = l; }
                i = at + l;
            }
        ok(CLOSE, sizeof CLOSE, r, sizeof r, NULL);
    }
    end(card, LEAVE_CARD);
    return got;
}

/* a type 2 tag's READ: 16 bytes, after the last page from the first again */
static bool t2t_read(uint8_t page, uint8_t* out) {
    if (read_block(page, 16, out)) return true;
    uint32_t p = page;
    for (uint32_t i = 0; i < 4; i++, p++) {
        if (read_block((uint8_t)p, 4, out + 4 * i)) continue;
        if (i == 0 || p == 0) return false;
        p = 0;
        if (!read_block(0, 4, out + 4 * i)) return false;
    }
    return true;
}

static uint32_t t2t(const uint8_t* f, size_t n, uint8_t* out, size_t size, size_t* len) {
    if (n == 2 && f[0] == 0x50) return AHL_NFC_R_SILENT;   /* halt */
    if (n == 2 && f[0] == 0x30) {
        if (t2t_read(f[1], out)) { *len = 16; return AHL_NFC_R_OK; }
    } else if (n == 6 && f[0] == 0xA2) {
        if (write_block(f[1], f + 2, 4)) { out[0] = 0x0A; *len = 1; return AHL_NFC_R_ACK; }
    } else {
        const int32_t r = exchange_through(f, n, out, size);
        if (r < 0) return AHL_NFC_R_TIMEOUT;
        *len = (size_t)r;
        return r == 1 ? AHL_NFC_R_ACK : AHL_NFC_R_OK;
    }
    if (!connected) return AHL_NFC_R_TIMEOUT;
    out[0] = 0x00; *len = 1;   /* not acknowledged */
    return AHL_NFC_R_ACK;
}

/* MIFARE Classic as rw_mfc.cc and android.nfc.tech.MifareClassic have it: one byte 0 is yes, another no */
static uint32_t mifare(const uint8_t* f, size_t n, uint8_t* out, size_t* len) {
    uint8_t r[64];
    bool done = false;
    if (n == 2 && f[0] == 0x50) return AHL_NFC_R_SILENT;
    if (n == 12 && (f[0] == 0x60 || f[0] == 0x61)) {   /* key, block, 4 bytes of the UID, the key's 6 */
        uint8_t k[11] = {0xFF, 0x82, 0x00, 0x00, 0x06};
        const uint8_t a[] = {0xFF, 0x86, 0x00, 0x00, 0x05, 0x01, 0x00, f[1], f[0], 0x00};
        memcpy(k + 5, f + 6, 6);
        const bool alone = begin(card) == S_OK_;   /* the key slot is every program's */
        bool loaded = ok(k, sizeof k, r, sizeof r, NULL);
        if (!loaded) { k[2] = 0x20; loaded = ok(k, sizeof k, r, sizeof r, NULL); }   /* a reader without volatile keys */
        done = loaded && ok(a, sizeof a, r, sizeof r, NULL);
        if (alone) end(card, LEAVE_CARD);
    } else if (n == 2 && f[0] == 0x30) {
        if (read_block(f[1], 16, out)) { *len = 16; return AHL_NFC_R_OK; }
    } else if (n == 18 && f[0] == 0xA0) {
        done = write_block(f[1], f + 2, 16);
    }
    out[0] = done ? 0x00 : 0x03; *len = 1;
    return AHL_NFC_R_OK;
}

static uint32_t t5t(const uint8_t* f, size_t n, uint8_t* out, size_t size, size_t* len) {
    if (n < 2) return AHL_NFC_R_TIMEOUT;
    const uint8_t flags = f[0], cmd = f[1];
    out[0] = 0x00;
    if (flags & 0x04) {   /* inventory */
        out[1] = 0x00;
        memcpy(out + 2, tag.uid, 8);
        *len = 10;
        return cmd == 0x01 ? AHL_NFC_R_OK : AHL_NFC_R_TIMEOUT;
    }
    size_t at = 2;
    if (flags & 0x20) {
        if (n < 10 || memcmp(f + 2, tag.uid, 8) != 0) return AHL_NFC_R_TIMEOUT;   /* to another tag */
        at = 10;
    }
    if (cmd == 0x20 && n == at + 1) {
        uint8_t* p = out + 1;
        if (flags & 0x40) *p++ = 0x00;   /* the block's security status: not locked, as far as the reader tells */
        if (read_block(f[at], 4, p)) { *len = (size_t)(p - out) + 4; return AHL_NFC_R_OK; }
    } else if (cmd == 0x23 && n == at + 2) {
        const uint32_t k = f[at + 1] + 1u;
        const size_t each = (flags & 0x40) ? 5 : 4;
        bool all = 1 + k * each <= size && f[at] + k <= 256;
        for (uint32_t i = 0; all && i < k; i++) {
            uint8_t* p = out + 1 + i * each;
            if (each == 5) *p++ = 0x00;
            all = read_block((uint8_t)(f[at] + i), 4, p);
        }
        if (all) { *len = 1 + k * each; return AHL_NFC_R_OK; }
    } else if (cmd == 0x21 && n == at + 5) {
        if (write_block(f[at], f + at + 1, 4)) { *len = 1; return AHL_NFC_R_OK; }
    } else {
        const int32_t r = exchange_through(f, n, out, size);
        if (r < 1) return AHL_NFC_R_TIMEOUT;
        *len = (size_t)r;
        return AHL_NFC_R_OK;
    }
    out[0] = 0x01; out[1] = 0x0F; *len = 2;   /* an error without more */
    return AHL_NFC_R_OK;
}

static uint32_t iso_dep(const uint8_t* f, size_t n, uint8_t* out, size_t size, size_t* len) {
    if (n == 0) return AHL_NFC_R_TIMEOUT;
    /* the class FF is the reader's (its keys, its lights): no card has it, so none of an app's commands reaches the reader */
    if (f[0] == 0xFF) { out[0] = 0x6E; out[1] = 0x00; *len = 2; return AHL_NFC_R_OK; }
    uint32_t sw = 0;
    const int32_t r = apdu(f, n, out, size - 2, &sw);
    if (r < 0) return AHL_NFC_R_TIMEOUT;
    out[r] = (uint8_t)(sw >> 8); out[r + 1] = (uint8_t)sw;
    *len = (size_t)r + 2;
    return AHL_NFC_R_OK;
}

static void answer(uint32_t seq, const uint8_t* f, size_t n) {
    uint8_t out[AHL_NFC_MAX_DATA];
    size_t len = 0;
    uint32_t r = AHL_NFC_R_TIMEOUT;
    if (connected && reported) switch (tag.kind) {
        case AHL_NFC_T2T: r = t2t(f, n, out, sizeof out, &len); break;
        case AHL_NFC_MIFARE: r = mifare(f, n, out, &len); break;
        case AHL_NFC_T5T: r = t5t(f, n, out, sizeof out, &len); break;
        default: r = iso_dep(f, n, out, sizeof out, &len);
    }
    put(AHL_NFC_REPLY, seq, r, out, r == AHL_NFC_R_OK || r == AHL_NFC_R_ACK ? len : 0);
}

/* what the card is, from its ATR (PC/SC part 3, 3.1.3.2.3) and what the reader tells of it; false: none that Android is told of */
static bool identify(const uint8_t* atr, size_t atr_len) {
    static const uint8_t UID[] = {0xFF, 0xCA, 0x00, 0x00, 0x00}, ATS[] = {0xFF, 0xCA, 0x01, 0x00, 0x00}, PCSC_RID[] = {0xA0, 0x00, 0x00, 0x03, 0x06};
    uint8_t r[256];
    int32_t n = 0;
    memset(&tag, 0, sizeof tag);
    if (!contactless_atr(atr, atr_len)) return false;
    if (!ok(UID, sizeof UID, r, sizeof r, &n) || n < 1 || n > 10) { fprintf(stderr, "ahl_nfc: the reader does not tell the card's UID\n"); return false; }
    tag.uid_len = (uint8_t)n;
    memcpy(tag.uid, r, (size_t)n);
    const uint8_t* h = atr + 4;
    const uint8_t hn = atr[1] & 0x0F;
    tag.sens_res[0] = n == 7 ? 0x44 : 0x04;
    if (hn == 15 && h[0] == 0x80 && h[1] == 0x4F && h[2] == 0x0C && memcmp(h + 3, PCSC_RID, sizeof PCSC_RID) == 0) {   /* a storage card */
        const uint8_t standard = h[8];
        const uint32_t name = (uint32_t)h[9] << 8 | h[10];
        if (standard >= 0x09 && standard <= 0x0C) {   /* ISO 15693 */
            if (n != 8) return false;
            tag.kind = AHL_NFC_T5T;
            if (tag.uid[0] == 0xE0 && tag.uid[7] != 0xE0) for (uint32_t i = 0; i < 8; i++) tag.uid[i] = r[7 - i];
            return true;
        }
        if (standard < 0x01 || standard > 0x03) return false;   /* 01 to 03: ISO 14443 A; FeliCa, contact memory cards */
        /* FF SAK: a type without a name of PC/SC's (ACS) */
        uint8_t sak = (name >> 8) == 0xFF ? (uint8_t)name : 0;
        if (name == 0x0001) sak = 0x08;
        else if (name == 0x0002) sak = 0x18;
        else if (name == 0x0026) sak = 0x09;
        tag.sel_res = sak;
        if ((sak & 0x08) != 0) {
            tag.kind = AHL_NFC_MIFARE;
            tag.sens_res[0] = (sak & 0x10) ? 0x02 : 0x04;
            if (n == 7) tag.sens_res[0] |= 0x40;
            return true;
        }
        uint8_t page[16];
        tag.kind = AHL_NFC_T2T;
        return t2t_read(0, page);
    }
    /* type B: its ATR has the application data, the protocol information and the MBLI; a type A card's ATS the reader tells */
    if (hn == 8 && n == 4 && !ok(ATS, sizeof ATS, r, sizeof r, NULL)) {
        tag.kind = AHL_NFC_ISO_DEP_B;
        memcpy(tag.sensb, tag.uid, 4);
        memcpy(tag.sensb + 4, h, 7);
        tag.attrib = h[7];
        return true;
    }
    tag.kind = AHL_NFC_ISO_DEP_A;
    tag.sel_res = 0x20;
    if (n == 7 && hn == 1 && h[0] == 0x80) tag.sens_res[1] = 0x03;   /* MIFARE DESFire */
    tag.hist_len = hn;
    memcpy(tag.hist, h, hn);
    return true;
}

static void leave(void) {
    if (connected) disconnect(card, LEAVE_CARD);
    connected = retry = false;
    if (reported) put(AHL_NFC_GONE, 0, 0, NULL, 0);
    reported = false;
}

static void look(void) {
    pthread_mutex_lock(&w.lock);
    const bool change = seen != w.change, present = w.present;
    seen = w.change;
    uint8_t atr[MAX_ATR];
    const size_t n = w.atr_len;
    memcpy(atr, w.atr, sizeof atr);
    if (change) snprintf(reader, sizeof reader, "%s", w.reader);
    pthread_mutex_unlock(&w.lock);
    if (change) leave();
    if (!present || connected || (!change && !retry)) return;
    retry = false;
    LONG e = -1;
    for (uint32_t i = 0; i < 2 && e != S_OK_ && code(e) != E_SHARING; i++) {   /* again: a context from before pcscd started anew is of no use */
        if (i > 0 && has_ctx) { release(ctx); has_ctx = false; }
        if (!has_ctx) has_ctx = establish(SCOPE_SYSTEM, NULL, NULL, &ctx) == S_OK_;
        if (has_ctx) e = connect_card(ctx, reader, SHARE_SHARED, PROTOCOL_ANY, &card, &protocol);
    }
    if (e != S_OK_) {
        retry = code(e) == E_SHARING;
        fprintf(stderr, "ahl_nfc: card on \"%s\": %s (0x%08x)\n", reader, retry ? "another program has it alone" : "no connection", code(e));
        return;
    }
    connected = true;
    through = UNTRIED;
    if (!identify(atr, n)) { fprintf(stderr, "ahl_nfc: card on \"%s\": no kind of tag for Android\n", reader); disconnect(card, LEAVE_CARD); connected = false; return; }
    fprintf(stderr, "ahl_nfc: tag of kind %u on \"%s\"\n", tag.kind, reader);   /* never its UID */
    reported = true;
    put(AHL_NFC_TAG, 0, 0, &tag, sizeof tag);
}

static void want(bool on) {
    if (on == w.running) return;
    fprintf(stderr, "ahl_nfc: %s\n", on ? "looks for tags" : "leaves the reader alone");
    if (on) { watch_start(); return; }
    watch_stop();
    leave();
    if (has_ctx) release(ctx);
    has_ctx = false;
    seen = w.change;
}

static void serve(void) {
    const bool pcsc = load();
    news = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    for (;;) {
        struct pollfd p[] = {{.fd = sock, .events = POLLIN}, {.fd = news, .events = POLLIN}};
        const int32_t n = poll(p, 2, retry ? 500 : -1);
        if (n < 0) continue;
        if (p[1].revents & POLLIN) { uint64_t k; (void)!read(news, &k, sizeof k); }
        if (w.running) look();
        if (p[0].revents == 0) continue;
        struct ahl_nfc_msg m;
        const ssize_t r = recv(sock, &m, sizeof m, 0);
        if (r <= 0) return;   /* the HAL ended */
        if (r < AHL_NFC_HDR) continue;
        if (m.type == AHL_NFC_POLL && pcsc) want(m.value != 0);
        else if (m.type == AHL_NFC_EXCHANGE) answer(m.seq, m.data, (size_t)r - AHL_NFC_HDR);
    }
}

int main(int argc, char** argv) {
    if (argc == 1) return probe();
    if (argc < 3) { fprintf(stderr, "usage: ahl_nfc [FD PROGRAM ARG...]\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_nfc"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_nfc: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        serve();
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_nfc: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_nfc: exec");
    return 127;
}
