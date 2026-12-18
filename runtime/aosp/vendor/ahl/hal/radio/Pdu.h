/*
 * The SMS PDUs of AHL's radio HAL (3GPP TS 23.040, alphabets of TS 23.038): Android's telephony sends an SMS as an SMS-SUBMIT
 * PDU and takes received ones as SMS-DELIVER and SMS-STATUS-REPORT PDUs (IRadioMessaging); ModemManager takes and gives a
 * message's number, text or data, SMSC and times (Modem.Messaging, Sms). This file converts between the two. Standard C++
 * only (no Android library): what it reads and writes is all in the PDU.
 */
#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace ahl::radio::pdu {

/** what an SMS-SUBMIT PDU (and the SMSC address Android gives with it) says */
struct Submit {
    std::string smsc;              // the SMSC's number, empty: the SIM's
    std::string number;            // the destination ("+" and digits, or the digits as given)
    bool text = true;              // text (GSM 7 bit or UCS-2), else 8 bit data
    std::string body;              // the text (UTF-8), or the data's bytes
    bool report = false;           // TP-SRR: a status report is asked for
    bool ports = false;            // an application port (a data SMS to an app's port)
    int32_t concatRef = -1;        // of a concatenated message's part: its reference, else -1
    int32_t parts = 1, part = 1;   // the number of parts and this one's (1..parts)
};

enum class Error { NONE, FORMAT, UNSUPPORTED };

/** the SMS-SUBMIT in hex (Android's GsmSmsMessage: smscPdu may be empty); on an error *error says which */
std::optional<Submit> parseSubmit(const std::string& smscHex, const std::string& pduHex, Error* error);

/** a time as ModemManager gives it (ISO 8601: YYYY-MM-DDTHH:MM:SS, optional fraction, Z or an offset +HH, +HHMM, +HH:MM) */
struct Time {
    int32_t year = 1970, month = 1, day = 1, hour = 0, minute = 0, second = 0;
    int32_t offsetMinutes = 0;
};
std::optional<Time> parseTime(const std::string& iso);

/** a received message as ModemManager has it */
struct Deliver {
    std::string number;            // the sender: digits (a leading "+": international) or a name
    std::string smsc;
    bool text = true;
    std::string body;              // UTF-8 text, or the data's bytes
    Time time;
    int32_t messageClass = -1;     // ModemManager's Class: -1 none, 0..3
};

/** the SMS-DELIVER PDUs of a message, each with the SMSC's address in front (as a modem gives it with +CMT): one, or the
 *  parts of a concatenated message with the reference given */
std::vector<std::vector<uint8_t>> encodeDeliver(const Deliver& d, uint8_t concatRef);

/** an SMS-STATUS-REPORT for the message of reference mr to number, its status TP-ST (TS 23.040 9.2.3.15), the times the
 *  SMSC took and discharged it; with an empty SMSC address in front */
std::vector<uint8_t> encodeStatusReport(uint8_t mr, const std::string& number, const Time& taken, const Time& discharged,
                                        uint8_t status);

std::string toHex(const std::vector<uint8_t>& bytes);
std::optional<std::vector<uint8_t>> fromHex(const std::string& hex);

}  // namespace ahl::radio::pdu
