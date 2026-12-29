/*
 * The protocol between AHL's radio HAL (aosp/vendor/ahl/hal/radio: ahl_radio, bionic, a sandbox of its own) and its modem
 * helper (rust/modem, glibc: the desktop's ModemManager, org.freedesktop.ModemManager1 on the system bus).
 *
 * The helper starts the HAL (ahl sandbox hal: `ahl_modem FD PROGRAM ARG...`) and hands it one end of a socket pair at fd
 * AHL_MODEM_FD; it ends with the HAL. The socket is SOCK_SEQPACKET: one message per packet, text, at most AHL_MODEM_MAX bytes.
 *
 * helper -> HAL: "state\n" and one line "KEY=VALUE\n" per value ModemManager has now (a key that is missing: ModemManager has
 * no value). Sent at the start and whenever one of them changes. The keys (ModemManager's names in parentheses):
 *   modem        1: ModemManager has a modem (the first of its objects), 0: none (no modem, no ModemManager)
 *   state        the modem's state (Modem.State, MMModemState: -1 failed ... 8 registered ... 11 connected)
 *   unlock       what the SIM waits for (Modem.UnlockRequired, MMModemLock: 1 none, 2 sim-pin, 4 sim-puk ...)
 *   sim          1: a SIM (Modem.Sim is an object), 0: none
 *   manufacturer, model, revision    (Modem.Manufacturer, .Model, .Revision)
 *   caps         the modem's capabilities now (Modem.CurrentCapabilities, MMModemCapability bits)
 *   imei         (Modem3gpp.Imei)
 *   own          the SIM's own number (Modem.OwnNumbers, the first)
 *   iccid, imsi, simop, simopname    (Sim.SimIdentifier, .Imsi, .OperatorIdentifier: MCC and MNC, .OperatorName: the
 *                                    service provider's name)
 *   emergency    the SIM's emergency numbers, separated by "," (Sim.EmergencyNumbers)
 *   reg          the 3GPP registration (Modem3gpp.RegistrationState, MMModem3gppRegistrationState: 0 idle, 1 home,
 *                2 searching, 3 denied, 4 unknown, 5 roaming, 6/7 home/roaming SMS only, 8 emergency only, 9/10 home/roaming
 *                CSFB not preferred, 11 attached RLOS)
 *   opcode, opname    the network's MCC and MNC and its name (Modem3gpp.OperatorCode, .OperatorName)
 *   tech         the access technologies now (Modem.AccessTechnologies, MMModemAccessTechnology bits)
 *   quality      the signal quality in percent (Modem.SignalQuality); ModemManager's percentage of the RSSI ASU (0..31)
 *   gsm.rssi, umts.rssi, umts.rscp, umts.ecio, lte.rssi, lte.rsrp, lte.rsrq, lte.snr, nr.rsrp, nr.rsrq, nr.snr
 *                the measured values in dBm and dB (Modem.Signal's dictionaries, as far as ModemManager measures them)
 *
 * Messages (SMS) of ModemManager's Modem.Messaging, one packet each in the same form (first line the kind); a text and data
 * as hex of their bytes (a text's UTF-8), so that a packet's lines stay lines:
 *   HAL -> helper "send": one SMS to send (Messaging.Create, Sms.Send; the SMS object is deleted when it is sent, or once its
 *                 status report is final): id (the HAL's), number, text or data, smsc (if Android names one), report=1 (a
 *                 status report asked for: Create's delivery-report-request)
 *   helper -> HAL "sent": id, result (0 sent, 1 not: ModemManager's error name in error)
 *   helper -> HAL "report": a status report of a sent one (the SMS's DeliveryState as it changes, MMSmsDeliveryState: the
 *                 TP-Status of 3GPP TS 23.040 9.2.3.15): id, status, number, time (Timestamp: the SMSC took it), discharge
 *                 (DischargeTimestamp)
 *   helper -> HAL "sms": a message received while the HAL runs (Messaging's signal Added, complete: Sms.State received; one
 *                 object for all parts of a long one): number (the sender), smsc, time (Timestamp), class (Class: -1 none,
 *                 0..3), text or data. The message stays ModemManager's (the desktop's: its SMS app keeps or deletes it).
 * Times are ModemManager's ISO 8601 strings.
 */
#pragma once

#define AHL_MODEM_FD 9        /* the HAL's end of the socket */
#define AHL_MODEM_MAX 65536   /* the longest message (a long SMS's text as hex) */
