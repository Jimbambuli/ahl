/*
 * The protocol between AHL's NFC HAL (aosp/vendor/ahl/hal/nfc: bionic, a sandbox of its own) and its NFC helper (rust/nfc, glibc:
 * the desktop's contactless smart card reader, PC/SC).
 *
 * The helper starts the HAL (ahl sandbox hal: `ahl_nfc FD PROGRAM ARG...`) and hands it one end of a socket pair at fd AHL_NFC_FD; it ends
 * with the HAL. The socket is SOCK_SEQPACKET: one ahl_nfc_msg per message, its data as long as the message.
 */
#pragma once
#include <stdint.h>

#define AHL_NFC_FD 9   /* the HAL's end of the socket */

enum ahl_nfc_type {
    /* HAL: */
    AHL_NFC_POLL = 1,      /* value 1: a tag in the field is wanted: TAG for the one there now or the next; 0: nobody wants one, the
                              reader and pcscd are left alone (no connection to either) */
    AHL_NFC_EXCHANGE = 2,  /* seq, data: a frame for the tag as NCI's data packets have it; answered by one REPLY */
    /* helper: */
    AHL_NFC_TAG = 16,      /* data: struct ahl_nfc_tag; the helper is connected to the card (shared) */
    AHL_NFC_GONE = 17,     /* the tag of the last TAG left the field */
    AHL_NFC_REPLY = 18,    /* seq, value AHL_NFC_R_*, data */
};

enum ahl_nfc_result {
    AHL_NFC_R_OK = 0,        /* data: the tag's answer */
    AHL_NFC_R_ACK = 1,       /* a type 2 tag's 4-bit answer: data has one byte (0x0A: acknowledged) */
    AHL_NFC_R_TIMEOUT = 2,   /* no answer: the tag is gone, does not know the command, or the reader cannot send it */
    AHL_NFC_R_SILENT = 3,    /* a command no tag answers (halt) */
};

enum ahl_nfc_kind {
    AHL_NFC_ISO_DEP_A = 1,   /* ISO 14443-4 on type A: frames are APDUs */
    AHL_NFC_ISO_DEP_B = 2,
    AHL_NFC_T2T = 3,         /* NFC Forum type 2 (NTAG, MIFARE Ultralight): frames without their CRC */
    AHL_NFC_MIFARE = 4,      /* MIFARE Classic: frames as libnfc-nci's rw_mfc.cc has them */
    AHL_NFC_T5T = 5,         /* ISO 15693: frames without their CRC */
};

struct ahl_nfc_tag {
    uint8_t kind;
    uint8_t uid_len;
    uint8_t uid[10];        /* ISO 15693: the least significant byte first, as in its frames */
    uint8_t sens_res[2];    /* type A */
    uint8_t sel_res;
    uint8_t sensb[11];      /* type B: SENSB_RES without its first byte */
    uint8_t attrib;         /* type B: the first byte of the answer to ATTRIB */
    uint8_t hist_len;       /* ISO-DEP on type A: the historical bytes */
    uint8_t hist[15];
};

#define AHL_NFC_MAX_DATA 1024   /* short APDUs and their answers (261 bytes) */

struct ahl_nfc_msg {
    uint32_t type;
    uint32_t seq;
    uint32_t value;
    uint8_t data[AHL_NFC_MAX_DATA];
};
#define AHL_NFC_HDR 12
