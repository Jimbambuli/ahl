/*
 * The protocol between AHL's fingerprint HAL (aosp/vendor/ahl/hal/fingerprint: ahl_fingerprint, bionic, a sandbox of its own)
 * and its fingerprint helper (rust/fprint, glibc: the desktop's fprintd, net.reactivated.Fprint on the system bus).
 *
 * The helper starts the HAL (ahl sandbox hal: `ahl_fprint FD PROGRAM ARG...`) and hands it one end of a socket pair at fd
 * AHL_FPRINT_FD; it ends with the HAL. The socket is SOCK_SEQPACKET: one ahl_fprint_msg per message.
 *
 * The fingers are fprintd's (its finger names, libfprint's FpFinger 1..10); a finger's number is its enrollment id in
 * Android. The fingers are those of the desktop's user (fprintd's "" user: the caller's), on fprintd's default device.
 */
#pragma once
#include <stdint.h>

#define AHL_FPRINT_FD 9   /* the HAL's end of the socket */

/* fprintd's finger names by number - 1 (fprintd's src/device.c fingers[], libfprint's FpFinger) */
#define AHL_FPRINT_NAMES                                                                                              \
    { "left-thumb", "left-index-finger", "left-middle-finger", "left-ring-finger", "left-little-finger", "right-thumb",  \
      "right-index-finger", "right-middle-finger", "right-ring-finger", "right-little-finger" }
#define AHL_FPRINT_NFINGERS 10

enum ahl_fprint_type {
    /* HAL: */
    AHL_FPRINT_LIST = 1,     /* the user's enrolled fingers: answered by FINGERS */
    AHL_FPRINT_VERIFY = 2,   /* op: the device claimed (Device.Claim) and any enrolled finger verified, again after each
                                result that does not end it (no match), until a match, an error or STOP; answered by RESULTs */
    AHL_FPRINT_STOP = 3,     /* op: verifying stops, the device is released (nothing is sent back) */
    /* helper: */
    AHL_FPRINT_FINGERS = 16, /* value: bit N-1 for finger N enrolled; status AHL_FPRINT_OK or why there is no list */
    AHL_FPRINT_RESULT = 17,  /* op; value AHL_FPRINT_R_*; finger: the finger fprintd verifies (VerifyFingerSelected), 0: any or
                                not known; status for AHL_FPRINT_R_ERROR. The op has ended with a result other than
                                AHL_FPRINT_R_NO_MATCH and the retries (the device is released then) */
};

enum ahl_fprint_status {
    AHL_FPRINT_OK = 0,
    AHL_FPRINT_NO_DEVICE = 1,   /* no fprintd (not on the bus, no right to talk to it) or no device */
    AHL_FPRINT_BUSY = 2,        /* the device is claimed by another program of the desktop (AlreadyInUse) */
    AHL_FPRINT_DENIED = 3,      /* the desktop does not let the user verify (PermissionDenied: polkit) */
    AHL_FPRINT_NONE = 4,        /* no finger enrolled (NoEnrolledPrints) */
    AHL_FPRINT_FAILED = 5,      /* another error of fprintd */
};

enum ahl_fprint_result {   /* fprintd's VerifyStatus results */
    AHL_FPRINT_R_MATCH = 1,            /* verify-match: ends */
    AHL_FPRINT_R_NO_MATCH = 2,         /* verify-no-match: the helper verifies again */
    AHL_FPRINT_R_RETRY_SCAN = 3,       /* verify-retry-scan */
    AHL_FPRINT_R_SWIPE_TOO_SHORT = 4,  /* verify-swipe-too-short */
    AHL_FPRINT_R_NOT_CENTERED = 5,     /* verify-finger-not-centered */
    AHL_FPRINT_R_REMOVE_AND_RETRY = 6, /* verify-remove-and-retry */
    AHL_FPRINT_R_DISCONNECTED = 7,     /* verify-disconnected, or fprintd gone while verifying: ends */
    AHL_FPRINT_R_UNKNOWN_ERROR = 8,    /* verify-unknown-error: ends */
    AHL_FPRINT_R_ERROR = 9,            /* the claim or the start failed (status): ends */
};

struct ahl_fprint_msg {
    uint32_t type;
    uint32_t op;       /* VERIFY, STOP, RESULT: the HAL's number of the operation */
    uint32_t value;
    uint32_t status;
    uint32_t finger;
};
