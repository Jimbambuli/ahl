/*
 * AHL's radio HAL (AHL 8.3 §8 Hardware: ModemManager): AOSP's radio HAL interfaces (android.hardware.radio, AIDL V4) for one
 * SIM slot, on AOSP's minimal radio HAL library (hardware/interfaces/radio/aidl/minradio/libminradio: the HAL of a modem
 * that is not the device's own, its SIM's files and the requests AOSP answers itself), whose modem is the desktop's: what
 * ModemManager has of it, from the modem helper (native/modem.c) over the socket at fd 9 (ahl_modem.h).
 *
 * This first step has the SIM, the network and the signal: IRadioConfig (the slot), IRadioModem (the modem, its IMEI and
 * its radio as Android switches it), IRadioSim (the card's state, ICCID, IMSI, the SIM's own number and its service
 * provider's name as the SIM's files), IRadioNetwork (registration, operator, radio technology, signal strength). No calls
 * (IRadioVoice), no messages (IRadioMessaging) and no mobile data (IRadioData: the desktop's NetworkManager has the
 * modem's data connection, which reaches the world as a network of NetworkManager's) yet: their services are not declared,
 * and the framework leaves them out (RIL.isRadioServiceSupported).
 *
 * The desktop's modem stays the desktop's: Android's radio power (airplane mode) is the state Android sees, ModemManager's
 * modem is never switched by it; a SIM's PIN is entered at the desktop (Android's PIN entry is not supported).
 */
#include <libminradio/RadioSlotBase.h>
#include <libminradio/SlotContext.h>
#include <libminradio/config/RadioConfig.h>
#include <libminradio/debug.h>
#include <libminradio/modem/RadioModem.h>
#include <libminradio/network/RadioNetwork.h>
#include <libminradio/network/structs.h>
#include <libminradio/response.h>
#include <libminradio/sim/IccConstants.h>
#include <libminradio/sim/IccUtils.h>
#include <libminradio/sim/RadioSim.h>

#include <aidl/android/hardware/radio/RadioConst.h>
#include <android-base/logging.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>

#include <errno.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdlib>
#include <map>
#include <mutex>
#include <sstream>
#include <thread>

#include "ahl_modem.h"

#define RADIO_MODULE "Ahl"

namespace ahl::radio {

namespace minimal = ::android::hardware::radio::minimal;
namespace aidlRadio = ::aidl::android::hardware::radio;
namespace aidlConfig = ::aidl::android::hardware::radio::config;
namespace aidlModem = ::aidl::android::hardware::radio::modem;
namespace aidlNetwork = ::aidl::android::hardware::radio::network;
namespace aidlSim = ::aidl::android::hardware::radio::sim;
using aidlRadio::RadioConst;
using aidlRadio::RadioIndicationType;
using aidlRadio::RadioTechnology;
using minimal::noError;
using minimal::notSupported;
using ::ndk::ScopedAStatus;
constexpr auto ok = &ScopedAStatus::ok;
constexpr int32_t UNAVAILABLE = RadioConst::VALUE_UNAVAILABLE;

/** What ModemManager has now, as the helper sent it last (ahl_modem.h) */
class State {
    mutable std::mutex mLock;
    std::map<std::string, std::string> mValues;
    bool mReceived = false;
    std::condition_variable mFirst;

  public:
    void set(std::map<std::string, std::string> values) {
        std::lock_guard<std::mutex> l(mLock);
        mValues = std::move(values);
        mReceived = true;
        mFirst.notify_all();
    }
    /** waits for the helper's first state (at most the time given) */
    void awaitFirst(std::chrono::milliseconds limit) {
        std::unique_lock<std::mutex> l(mLock);
        mFirst.wait_for(l, limit, [this] { return mReceived; });
    }
    std::optional<std::string> str(const std::string& key) const {
        std::lock_guard<std::mutex> l(mLock);
        auto i = mValues.find(key);
        if (i == mValues.end()) return std::nullopt;
        return i->second;
    }
    std::string str(const std::string& key, const std::string& otherwise) const { return str(key).value_or(otherwise); }
    int64_t num(const std::string& key, int64_t otherwise) const {
        auto s = str(key);
        if (!s || s->empty()) return otherwise;
        char* end;
        long long v = strtoll(s->c_str(), &end, 0);
        return *end == '\0' ? v : otherwise;
    }
    std::optional<double> dbl(const std::string& key) const {
        auto s = str(key);
        if (!s || s->empty()) return std::nullopt;
        char* end;
        double v = strtod(s->c_str(), &end);
        if (*end != '\0') return std::nullopt;
        return v;
    }
};
static State gState;

static bool hasModem() { return gState.num("modem", 0) == 1; }
static bool hasSim() { return hasModem() && gState.num("sim", 0) == 1; }

// ModemManager's MMModemAccessTechnology bits (ModemManager-enums.h)
constexpr uint32_t MM_GSM = 1u << 1, MM_GSM_COMPACT = 1u << 2, MM_GPRS = 1u << 3, MM_EDGE = 1u << 4, MM_UMTS = 1u << 5,
                   MM_HSDPA = 1u << 6, MM_HSUPA = 1u << 7, MM_HSPA = 1u << 8, MM_HSPA_PLUS = 1u << 9, MM_LTE = 1u << 14,
                   MM_5GNR = 1u << 15, MM_LTE_CAT_M = 1u << 16, MM_LTE_NB_IOT = 1u << 17;
// MMModemCapability bits
constexpr uint32_t MM_CAP_GSM_UMTS = 1u << 2, MM_CAP_LTE = 1u << 3, MM_CAP_5GNR = 1u << 6;

/** the radio technology now: the newest of ModemManager's access technologies */
static RadioTechnology technology() {
    const uint32_t t = gState.num("tech", 0);
    if (t & MM_5GNR) return RadioTechnology::NR;
    if (t & (MM_LTE | MM_LTE_CAT_M | MM_LTE_NB_IOT)) return RadioTechnology::LTE;
    if (t & MM_HSPA_PLUS) return RadioTechnology::HSPAP;
    if (t & MM_HSPA) return RadioTechnology::HSPA;
    if (t & MM_HSUPA) return RadioTechnology::HSUPA;
    if (t & MM_HSDPA) return RadioTechnology::HSDPA;
    if (t & MM_UMTS) return RadioTechnology::UMTS;
    if (t & MM_EDGE) return RadioTechnology::EDGE;
    if (t & MM_GPRS) return RadioTechnology::GPRS;
    if (t & (MM_GSM | MM_GSM_COMPACT)) return RadioTechnology::GSM;
    return RadioTechnology::UNKNOWN;
}

/** the technologies of the modem's capabilities (Modem.CurrentCapabilities) */
static std::vector<RadioTechnology> capabilities() {
    const uint32_t c = gState.num("caps", 0);
    std::vector<RadioTechnology> r;
    if (c & MM_CAP_GSM_UMTS)
        r.insert(r.end(), {RadioTechnology::GPRS, RadioTechnology::EDGE, RadioTechnology::UMTS, RadioTechnology::HSDPA,
                           RadioTechnology::HSUPA, RadioTechnology::HSPA, RadioTechnology::HSPAP, RadioTechnology::GSM});
    if (c & MM_CAP_LTE) r.push_back(RadioTechnology::LTE);
    if (c & MM_CAP_5GNR) r.push_back(RadioTechnology::NR);
    if (r.empty()) r.push_back(RadioTechnology::LTE);   // a modem that names none: libminradio needs one; its registration says the rest
    return r;
}

// ---- IRadioConfig: one slot
class RadioConfig : public minimal::RadioConfig {
  public:
    void changed() { indicate()->simSlotsStatusChanged(RadioIndicationType::UNSOLICITED, {slot()}); }

  protected:
    static aidlConfig::SimSlotStatus slot() {
        return {
                .cardState = hasSim() ? aidlSim::CardStatus::STATE_PRESENT : aidlSim::CardStatus::STATE_ABSENT,
                .atr = "",
                .eid = "",
                .portInfo = {{
                        .iccId = hasSim() ? gState.str("iccid", "") : "",
                        .logicalSlotId = 0,
                        .portActive = true,
                }},
        };
    }
    ScopedAStatus getSimSlotsStatus(int32_t serial) override {
        LOG_CALL;
        respond()->getSimSlotsStatusResponse(noError(serial), {slot()});
        return ok();
    }
};

// ---- IRadioModem: the desktop's modem; Android's radio power is Android's own
class RadioModem : public minimal::RadioModem {
    std::mutex mLock;
    bool mPowerOn = true;   // libminradio's: the radio is on once the framework connects
    bool mAvailable = true;

  public:
    RadioModem(std::shared_ptr<minimal::SlotContext> context) : minimal::RadioModem(context, capabilities()) {}

    void changed() {
        std::lock_guard<std::mutex> l(mLock);
        if (hasModem() == mAvailable) return;
        mAvailable = hasModem();
        indicate()->radioStateChanged(RadioIndicationType::UNSOLICITED, radioState());
    }

  protected:
    aidlModem::RadioState radioState() {
        if (!mAvailable) return aidlModem::RadioState::UNAVAILABLE;
        return mPowerOn ? aidlModem::RadioState::ON : aidlModem::RadioState::OFF;
    }
    ScopedAStatus getImei(int32_t serial) override {
        LOG_CALL;
        auto imei = gState.str("imei");
        if (!imei) {
            respond()->getImeiResponse(minimal::errorResponse(serial, aidlRadio::RadioError::RADIO_NOT_AVAILABLE), {});
            return ok();
        }
        aidlModem::ImeiInfo info{.type = aidlModem::ImeiInfo::ImeiType::PRIMARY, .imei = *imei, .svn = ""};
        respond()->getImeiResponse(noError(serial), info);
        return ok();
    }
    ScopedAStatus getBasebandVersion(int32_t serial) override {
        LOG_CALL;
        respond()->getBasebandVersionResponse(noError(serial), gState.str("revision", ""));
        return ok();
    }
    ScopedAStatus setRadioPower(int32_t serial, bool on, bool forEmergencyCall, bool preferredForEmergencyCall) override {
        LOG_CALL << on << ' ' << forEmergencyCall << ' ' << preferredForEmergencyCall;
        aidlModem::RadioState s;
        {
            std::lock_guard<std::mutex> l(mLock);
            mPowerOn = on;
            s = radioState();
        }
        respond()->setRadioPowerResponse(noError(serial));
        indicate()->radioStateChanged(RadioIndicationType::UNSOLICITED, s);
        return ok();
    }
    void onUpdatedResponseFunctions() override {
        aidlModem::RadioState s;
        {
            std::lock_guard<std::mutex> l(mLock);
            mAvailable = hasModem();
            s = radioState();
        }
        indicate()->rilConnected(RadioIndicationType::UNSOLICITED);
        indicate()->radioStateChanged(RadioIndicationType::UNSOLICITED, s);
    }
};

/** a text as the SIM's EF_SPN keeps it (3GPP TS 31.102 4.2.12, TS 51.011 Annex B): its display condition 0, then 16 bytes of
 *  the GSM default alphabet where every character is one of it of ASCII, else UCS2 (0x80, big endian), padded with 0xFF */
static std::vector<uint8_t> encodeSpn(const std::string& name) {
    std::vector<uint8_t> r(17, 0xFF);
    r[0] = 0;
    bool ascii = true;
    for (unsigned char c : name)
        if (c < 0x20 || c > 0x7E || c == '@' || c == '$' || c == '_' || c == '`' || c == '[' || c == ']' || c == '\\' ||
            c == '^' || c == '{' || c == '}' || c == '|' || c == '~')
            ascii = false;   // the characters whose GSM codes differ from ASCII's (or are an escape)
    if (ascii) {
        for (size_t i = 0; i < name.size() && i < 16; i++) r[1 + i] = name[i];
        return r;
    }
    std::u16string u;
    for (size_t i = 0; i < name.size();) {   // UTF-8 to UTF-16 (the BMP; others are left out)
        unsigned char c = name[i];
        char32_t cp;
        size_t n = c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : 4;
        cp = n == 1 ? c : n == 2 ? (c & 0x1F) : n == 3 ? (c & 0x0F) : (c & 0x07);
        for (size_t k = 1; k < n && i + k < name.size(); k++) cp = (cp << 6) | (name[i + k] & 0x3F);
        i += n;
        if (cp < 0x10000) u.push_back(static_cast<char16_t>(cp));
    }
    r[1] = 0x80;
    for (size_t i = 0; i < u.size() && 2 + 2 * i + 1 < r.size(); i++) {
        r[2 + 2 * i] = u[i] >> 8;
        r[2 + 2 * i + 1] = u[i] & 0xFF;
    }
    return r;
}

// ---- IRadioSim: the SIM as ModemManager has it; its files from what ModemManager reads of it
class RadioSim : public minimal::RadioSim {
    std::mutex mLock;
    std::string mLast;   // what the SIM's files were made of last

  public:
    RadioSim(std::shared_ptr<minimal::SlotContext> context) : minimal::RadioSim(context) { files(); }

    void changed() {
        if (files()) indicate()->simStatusChanged(RadioIndicationType::UNSOLICITED);
    }

  protected:
    /** the SIM's files from the state; true if something of the SIM changed */
    bool files() {
        std::lock_guard<std::mutex> l(mLock);
        const std::string now = std::to_string(hasSim()) + '/' + gState.str("unlock", "") + '/' + gState.str("iccid", "") + '/' +
                                gState.str("imsi", "") + '/' + gState.str("simop", "") + '/' + gState.str("simopname", "") +
                                '/' + gState.str("own", "");
        if (now == mLast) return false;
        mLast = now;
        if (!hasSim()) return true;
        namespace sim = minimal::sim;
        if (auto iccid = gState.str("iccid")) setIccid(*iccid);
        if (auto own = gState.str("own")) mFilesystem->write(sim::paths::msisdn, sim::encodeMsisdn(*own));
        auto op = gState.str("simop");
        if (op && (op->size() == 5 || op->size() == 6)) mFilesystem->write(sim::paths::ad, sim::encodeAd(op->size() - 3));
        if (auto name = gState.str("simopname"); name && !name->empty())
            mFilesystem->write({sim::constants::EF_SPN, sim::constants::MF_SIM + sim::constants::DF_ADF}, encodeSpn(*name));
        return true;
    }
    ScopedAStatus getIccCardStatus(int32_t serial) override {
        LOG_CALL;
        aidlSim::CardStatus status{
                .cardState = aidlSim::CardStatus::STATE_ABSENT,
                .universalPinState = aidlSim::PinState::DISABLED,
                .gsmUmtsSubscriptionAppIndex = -1,
                .cdmaSubscriptionAppIndex = -1,
                .imsSubscriptionAppIndex = -1,
                .applications = {},
                .atr = "",
                .iccid = "",
                .eid = "",
                .slotMap = {.physicalSlotId = 0, .portId = 0},
                .supportedMepMode = aidlConfig::MultipleEnabledProfilesMode::NONE,
        };
        if (hasSim()) {
            // ModemManager's lock of the SIM (MMModemLock): 2 sim-pin, 4 sim-puk; the modem's state 2 is locked
            const int64_t unlock = gState.num("state", 0) == 2 ? gState.num("unlock", 1) : 1;
            aidlSim::AppStatus app{
                    .appType = aidlSim::AppStatus::APP_TYPE_USIM,
                    .appState = unlock == 2   ? aidlSim::AppStatus::APP_STATE_PIN
                                : unlock == 4 ? aidlSim::AppStatus::APP_STATE_PUK
                                              : aidlSim::AppStatus::APP_STATE_READY,
                    .persoSubstate = aidlSim::PersoSubstate::READY,
                    .pin1 = unlock == 2   ? aidlSim::PinState::ENABLED_NOT_VERIFIED
                            : unlock == 4 ? aidlSim::PinState::ENABLED_BLOCKED
                                          : aidlSim::PinState::UNKNOWN,
            };
            status.cardState = aidlSim::CardStatus::STATE_PRESENT;
            status.gsmUmtsSubscriptionAppIndex = 0;
            status.applications = {app};
            status.iccid = gState.str("iccid", "");
        }
        respond()->getIccCardStatusResponse(noError(serial), status);
        return ok();
    }
    ScopedAStatus getImsiForApp(int32_t serial, const std::string& aid) override {
        LOG_CALL << aid;
        auto imsi = gState.str("imsi");
        if (!hasSim() || !imsi) {
            respond()->getImsiForAppResponse(minimal::errorResponse(serial, aidlRadio::RadioError::SIM_ABSENT), "");
            return ok();
        }
        respond()->getImsiForAppResponse(noError(serial), *imsi);
        return ok();
    }
};

/** ModemManager's 3GPP registration as Android's (MMModem3gppRegistrationState -> RegState) */
static aidlNetwork::RegState regState() {
    if (!hasModem() || gState.num("state", 0) < 6) return aidlNetwork::RegState::NOT_REG_MT_NOT_SEARCHING_OP;   // not enabled
    switch (gState.num("reg", 4)) {
        case 0: return aidlNetwork::RegState::NOT_REG_MT_NOT_SEARCHING_OP;
        case 1: case 6: case 9: return aidlNetwork::RegState::REG_HOME;
        case 2: return aidlNetwork::RegState::NOT_REG_MT_SEARCHING_OP;
        case 3: return aidlNetwork::RegState::REG_DENIED;
        case 5: case 7: case 10: return aidlNetwork::RegState::REG_ROAMING;
        case 8: return aidlNetwork::RegState::NOT_REG_MT_NOT_SEARCHING_OP_EM;
        default: return aidlNetwork::RegState::UNKNOWN;
    }
}

/** the cell's identity as far as ModemManager names it: the network's MCC, MNC and names, no cell (ci, tac ...) */
static aidlNetwork::CellIdentity cellIdentity(RadioTechnology rat) {
    const std::string code = regState() == aidlNetwork::RegState::REG_HOME || regState() == aidlNetwork::RegState::REG_ROAMING
            ? gState.str("opcode", "") : "";
    const std::string mcc = code.size() >= 5 ? code.substr(0, 3) : "", mnc = code.size() >= 5 ? code.substr(3) : "";
    const std::string name = gState.str("opname", "");
    aidlNetwork::OperatorInfo names{.alphaLong = name, .alphaShort = name, .operatorNumeric = code,
                                    .status = aidlNetwork::OperatorInfo::STATUS_CURRENT};
    switch (rat) {
        case RadioTechnology::NR:
            return aidlNetwork::CellIdentityNr{.mcc = mcc, .mnc = mnc, .nci = RadioConst::VALUE_UNAVAILABLE_LONG,
                                               .pci = UNAVAILABLE, .tac = UNAVAILABLE, .nrarfcn = UNAVAILABLE,
                                               .operatorNames = names, .additionalPlmns = {}, .bands = {}};
        case RadioTechnology::LTE:
            return aidlNetwork::CellIdentityLte{.mcc = mcc, .mnc = mnc, .ci = UNAVAILABLE, .pci = UNAVAILABLE,
                                                .tac = UNAVAILABLE, .earfcn = UNAVAILABLE, .operatorNames = names,
                                                .bandwidth = UNAVAILABLE, .additionalPlmns = {}, .csgInfo = std::nullopt,
                                                .bands = {}};
        case RadioTechnology::UMTS: case RadioTechnology::HSDPA: case RadioTechnology::HSUPA: case RadioTechnology::HSPA:
        case RadioTechnology::HSPAP:
            return aidlNetwork::CellIdentityWcdma{.mcc = mcc, .mnc = mnc, .lac = UNAVAILABLE, .cid = UNAVAILABLE,
                                                  .psc = UNAVAILABLE, .uarfcn = UNAVAILABLE, .operatorNames = names,
                                                  .additionalPlmns = {}, .csgInfo = std::nullopt};
        case RadioTechnology::GSM: case RadioTechnology::GPRS: case RadioTechnology::EDGE:
            return aidlNetwork::CellIdentityGsm{.mcc = mcc, .mnc = mnc, .lac = UNAVAILABLE, .cid = UNAVAILABLE,
                                                .arfcn = UNAVAILABLE, .bsic = static_cast<int8_t>(0xFF),
                                                .operatorNames = names, .additionalPlmns = {}};
        default:   // never an empty one (registration, below): a technology ModemManager does not name, as LTE's
            return cellIdentity(RadioTechnology::LTE);
    }
}

static int32_t nearest(double v) { return static_cast<int32_t>(v < 0 ? v - 0.5 : v + 0.5); }
static int32_t asu(double rssi) { return minimal::structs::rssiToSignalStrength(nearest(rssi)); }
/** a positive value of a range (3GPP TS 27.007: RSRP 44..140, RSRQ 3..20 as minus dB) or unavailable */
static int32_t negated(std::optional<double> v, int32_t lo, int32_t hi) {
    if (!v) return UNAVAILABLE;
    const int32_t n = -nearest(*v);
    return n >= lo && n <= hi ? n : UNAVAILABLE;
}

/** the signal: what ModemManager measures (Modem.Signal); where it measures nothing, its signal quality, which is its
 *  percentage of the RSSI ASU, as the ASU of the GSM part (a named deviation: the technology's own values are not known) */
static aidlNetwork::SignalStrength signalStrength() {
    auto s = minimal::structs::makeSignalStrength();
    bool measured = false;
    if (auto rssi = gState.dbl("gsm.rssi")) { s.gsm.signalStrength = asu(*rssi); s.gsm.bitErrorRate = 99; measured = true; }
    if (auto rssi = gState.dbl("umts.rssi")) {
        s.wcdma.signalStrength = asu(*rssi);
        s.wcdma.bitErrorRate = 99;
        if (auto rscp = gState.dbl("umts.rscp")) s.wcdma.rscp = std::clamp(nearest(*rscp) + 120, 0, 96);   // TS 27.007 8.69
        if (auto ecio = gState.dbl("umts.ecio")) s.wcdma.ecno = std::clamp(nearest(*ecio * 2) + 49, 0, 49);
        measured = true;
    }
    if (auto rsrp = gState.dbl("lte.rsrp")) {
        auto rssi = gState.dbl("lte.rssi");
        auto snr = gState.dbl("lte.snr");
        s.lte.signalStrength = rssi ? asu(*rssi) : 99;
        s.lte.rsrp = negated(rsrp, 44, 140);
        s.lte.rsrq = negated(gState.dbl("lte.rsrq"), 3, 20);
        s.lte.rssnr = snr ? std::clamp(nearest(*snr * 10), -200, 300) : UNAVAILABLE;   // 0.1 dB
        measured = true;
    }
    if (auto rsrp = gState.dbl("nr.rsrp")) {
        auto snr = gState.dbl("nr.snr");
        s.nr.ssRsrp = negated(rsrp, 44, 140);
        s.nr.ssRsrq = negated(gState.dbl("nr.rsrq"), 3, 20);
        s.nr.ssSinr = snr ? std::clamp(nearest(*snr), -23, 40) : UNAVAILABLE;
        measured = true;
    }
    if (!measured && gState.str("quality") && regState() != aidlNetwork::RegState::NOT_REG_MT_NOT_SEARCHING_OP) {
        s.gsm.signalStrength = static_cast<int32_t>(gState.num("quality", 0) * 31 / 100);
        s.gsm.bitErrorRate = 99;
    }
    return s;
}

// ---- IRadioNetwork: registration, operator and signal as ModemManager has them
class RadioNetwork : public minimal::RadioNetwork {
  public:
    RadioNetwork(std::shared_ptr<minimal::SlotContext> context) : minimal::RadioNetwork(context) {}

    void changed() {
        indicate()->networkStateChanged(RadioIndicationType::UNSOLICITED);
        indicate()->currentSignalStrength(RadioIndicationType::UNSOLICITED, signalStrength());
    }

  protected:
    aidlNetwork::RegStateResult registration() {
        const auto reg = regState();
        const bool on = reg == aidlNetwork::RegState::REG_HOME || reg == aidlNetwork::RegState::REG_ROAMING;
        const RadioTechnology rat = on ? technology() : RadioTechnology::UNKNOWN;
        // libminradio's cell info (RadioNetwork::getCellInfoListBase, also at the framework's connection) is made of this
        // registration's cell identity and aborts on an empty one (structs::makeCellInfo: CHECK, run R12D b4: a modem out of
        // service, without a SIM): out of service the cell of the modem's newest technology, unregistered, without a network
        aidlNetwork::RegStateResult r{
                .regState = reg,
                .rat = rat,
                .reasonForDenial = aidlNetwork::RegistrationFailCause::NONE,
                .cellIdentity = cellIdentity(on ? rat : capabilities().back()),
                .registeredPlmn = on ? gState.str("opcode", "") : "",
        };
        if (rat == RadioTechnology::LTE) r.accessTechnologySpecificInfo = aidlNetwork::EutranRegistrationInfo{};
        return r;
    }
    ScopedAStatus getDataRegistrationState(int32_t serial) override {
        LOG_CALL;
        respond()->getDataRegistrationStateResponse(noError(serial), registration());
        return ok();
    }
    ScopedAStatus getVoiceRegistrationState(int32_t serial) override {
        LOG_CALL;
        respond()->getVoiceRegistrationStateResponse(noError(serial), registration());
        return ok();
    }
    ScopedAStatus getVoiceRadioTechnology(int32_t serial) override {
        LOG_CALL;
        respond()->getVoiceRadioTechnologyResponse(noError(serial), registration().rat);
        return ok();
    }
    ScopedAStatus getSignalStrength(int32_t serial) override {
        LOG_CALL;
        respond()->getSignalStrengthResponse(noError(serial), signalStrength());
        return ok();
    }
};

static std::shared_ptr<RadioConfig> gConfig;
static std::shared_ptr<RadioModem> gModem;
static std::shared_ptr<RadioSim> gSim;
static std::shared_ptr<RadioNetwork> gNetwork;
static std::atomic<bool> gReady;   // the HALs are there (main)

/** the helper's messages: each state replaces the one before; the HAL ends with the helper (its socket closed) */
static void serve() {
    std::vector<char> buf(AHL_MODEM_MAX + 1);
    for (;;) {
        const ssize_t n = recv(AHL_MODEM_FD, buf.data(), AHL_MODEM_MAX, 0);
        if (n < 0 && errno == EBADF) {   // started without the helper (AHL built without it): no modem
            LOG(WARNING) << "ahl_radio: no modem helper";
            gState.set({});
            return;
        }
        if (n <= 0) {
            LOG(ERROR) << "ahl_radio: the modem helper ended";
            _exit(1);
        }
        std::istringstream in(std::string(buf.data(), n));
        std::string line;
        if (!std::getline(in, line) || line != "state") continue;
        std::map<std::string, std::string> values;
        while (std::getline(in, line)) {
            auto eq = line.find('=');
            if (eq != std::string::npos) values[line.substr(0, eq)] = line.substr(eq + 1);
        }
        LOG(INFO) << "ahl_radio: state: modem " << values["modem"] << " sim " << values["sim"] << " registration "
                  << values["reg"];   // never the numbers or names themselves
        gState.set(std::move(values));
        if (!gReady) continue;   // the first, before the HALs are there
        gModem->changed();
        gConfig->changed();
        gSim->changed();
        gNetwork->changed();
    }
}

template <typename T>
static std::shared_ptr<T> publish(const std::string& instance, std::shared_ptr<T> hal) {
    const auto name = T::descriptor + std::string("/") + instance;
    const auto status = AServiceManager_addService(hal->asBinder().get(), name.c_str());
    CHECK_EQ(status, STATUS_OK) << name;
    return hal;
}

static void main() {
    android::base::InitLogging(nullptr, android::base::LogdLogger(android::base::RADIO));
    android::base::SetDefaultTag("ahl_radio");
    ABinderProcess_setThreadPoolMaxThreadCount(1);
    ABinderProcess_startThreadPool();
    std::thread(serve).detach();
    gState.awaitFirst(std::chrono::seconds(10));   // the modem's capabilities are those of its first state

    auto slot1 = std::make_shared<minimal::SlotContext>(1);
    gConfig = publish("default", ndk::SharedRefBase::make<RadioConfig>());
    gModem = ndk::SharedRefBase::make<RadioModem>(slot1);
    gSim = ndk::SharedRefBase::make<RadioSim>(slot1);
    gNetwork = ndk::SharedRefBase::make<RadioNetwork>(slot1);
    for (std::shared_ptr<minimal::RadioSlotBase> hal : std::initializer_list<std::shared_ptr<minimal::RadioSlotBase>>{
                 gModem, gSim, gNetwork})
        slot1->addHal(hal);
    publish("slot1", gModem);
    publish("slot1", gSim);
    publish("slot1", gNetwork);
    slot1->setConnected();
    gReady = true;
    LOG(INFO) << "ahl_radio: serving";
    ABinderProcess_joinThreadPool();
}

}  // namespace ahl::radio

int main() {
    ahl::radio::main();
    return EXIT_FAILURE;
}
