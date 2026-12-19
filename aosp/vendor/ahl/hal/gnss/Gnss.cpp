// AHL's GNSS HAL (AHL 8.3 §8 Hardware: GeoClue; decision F-R26): AOSP's GNSS HAL interface (android.hardware.gnss,
// IGnss/default), the world's GPS where it has one (ahl.Hals declares it with the feature android.hardware.location.gps
// alone). LocationManagerService's GNSS provider (GnssLocationProvider, unchanged) starts and stops it as on a device; its
// locations come from the location helper (native/location.c: the place set by hand in AHL Settings with the switch "also as
// GPS", else the desktop's satellite receiver through GeoClue's location portal), which starts this HAL with a socket at
// AHL_LOCATION_FD (ahl_location.h).
//
// The helper tells a location, its accuracy and its time, nothing of satellites: the HAL has no capabilities and no
// extension (no measurements, navigation messages, satellite status, NMEA, batching, geofences, assistance data or power
// statistics: the calls for them fail as unsupported), and reports no satellites. A location the desktop has not given is
// never made up.

#define LOG_TAG "ahl_gnss"

#include <aidl/android/hardware/gnss/BnGnss.h>
#include <android-base/logging.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <sys/socket.h>
#include <time.h>

#include <mutex>
#include <thread>

#include "ahl_location.h"

namespace {

using namespace aidl::android::hardware::gnss;
using ndk::ScopedAStatus;

ScopedAStatus unsupported() { return ScopedAStatus::fromExceptionCode(EX_UNSUPPORTED_OPERATION); }

int64_t clockNs(clockid_t c) {
    timespec t;
    clock_gettime(c, &t);
    return int64_t(t.tv_sec) * 1000000000 + t.tv_nsec;
}

class Gnss : public BnGnss {
  public:
    ScopedAStatus setCallback(const std::shared_ptr<IGnssCallback>& callback) override {
        if (callback == nullptr) return ScopedAStatus::fromExceptionCode(EX_NULL_POINTER);
        {
            std::lock_guard<std::mutex> lock(mMutex);
            mCallback = callback;
        }
        callback->gnssSetCapabilitiesCb(0);
        callback->gnssSetSystemInfoCb({.yearOfHw = 0, .name = "AHL: the place set by hand or the desktop's receiver"});
        callback->gnssSetSignalTypeCapabilitiesCb({});
        return ScopedAStatus::ok();
    }
    ScopedAStatus close() override {
        stop();
        std::lock_guard<std::mutex> lock(mMutex);
        mCallback = nullptr;
        return ScopedAStatus::ok();
    }
    ScopedAStatus setPositionMode(const PositionModeOptions& options) override {
        std::lock_guard<std::mutex> lock(mMutex);
        mInterval = options.minIntervalMs > 0 ? uint32_t(options.minIntervalMs) : 0;
        if (mActive) send(AHL_LOCATION_START);   // a session that runs takes the new interval
        return ScopedAStatus::ok();
    }
    ScopedAStatus start() override {
        std::shared_ptr<IGnssCallback> cb;
        {
            std::lock_guard<std::mutex> lock(mMutex);
            mActive = true;
            send(AHL_LOCATION_START);
            cb = mCallback;
        }
        LOG(INFO) << "start";
        if (cb != nullptr) cb->gnssStatusCb(IGnssCallback::GnssStatusValue::SESSION_BEGIN);
        return ScopedAStatus::ok();
    }
    ScopedAStatus stop() override {
        std::shared_ptr<IGnssCallback> cb;
        {
            std::lock_guard<std::mutex> lock(mMutex);
            if (!mActive) return ScopedAStatus::ok();
            mActive = false;
            send(AHL_LOCATION_STOP);
            cb = mCallback;
        }
        LOG(INFO) << "stop";
        if (cb != nullptr) cb->gnssStatusCb(IGnssCallback::GnssStatusValue::SESSION_END);
        return ScopedAStatus::ok();
    }
    // No assistance: a receiver's time and position aids mean nothing to the desktop's location service
    ScopedAStatus injectTime(int64_t, int64_t, int32_t) override { return ScopedAStatus::ok(); }
    ScopedAStatus injectLocation(const GnssLocation&) override { return ScopedAStatus::ok(); }
    ScopedAStatus injectBestLocation(const GnssLocation&) override { return ScopedAStatus::ok(); }
    ScopedAStatus deleteAidingData(GnssAidingData) override { return ScopedAStatus::ok(); }
    // No satellites and no NMEA sentences: there are none to report
    ScopedAStatus startSvStatus() override { return ScopedAStatus::ok(); }
    ScopedAStatus stopSvStatus() override { return ScopedAStatus::ok(); }
    ScopedAStatus startNmea() override { return ScopedAStatus::ok(); }
    ScopedAStatus stopNmea() override { return ScopedAStatus::ok(); }

    ScopedAStatus getExtensionPsds(std::shared_ptr<IGnssPsds>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssConfiguration(std::shared_ptr<IGnssConfiguration>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssMeasurement(std::shared_ptr<IGnssMeasurementInterface>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssPowerIndication(std::shared_ptr<IGnssPowerIndication>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssBatching(std::shared_ptr<IGnssBatching>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssGeofence(std::shared_ptr<IGnssGeofence>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssNavigationMessage(std::shared_ptr<IGnssNavigationMessageInterface>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionAGnss(std::shared_ptr<IAGnss>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionAGnssRil(std::shared_ptr<IAGnssRil>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssDebug(std::shared_ptr<IGnssDebug>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssVisibilityControl(std::shared_ptr<visibility_control::IGnssVisibilityControl>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssAntennaInfo(std::shared_ptr<IGnssAntennaInfo>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionMeasurementCorrections(std::shared_ptr<measurement_corrections::IMeasurementCorrectionsInterface>* r) override { *r = nullptr; return unsupported(); }
    ScopedAStatus getExtensionGnssAssistanceInterface(std::shared_ptr<gnss_assistance::IGnssAssistanceInterface>* r) override { *r = nullptr; return unsupported(); }

    // The helper's messages, until it ends
    void read() {
        ahl_location_msg m;
        while (recv(AHL_LOCATION_FD, &m, sizeof m, 0) == ssize_t(sizeof m)) {
            if (m.type == AHL_LOCATION_STATE) {
                LOG(INFO) << "the location " << (m.interval == 1 ? "started" : m.interval == 0 ? "refused" : "failed");
                continue;
            }
            if (m.type != AHL_LOCATION_FIX) continue;
            std::shared_ptr<IGnssCallback> cb;
            {
                std::lock_guard<std::mutex> lock(mMutex);
                if (!mActive) continue;   // one on its way when it stopped
                cb = mCallback;
            }
            if (cb == nullptr) continue;
            GnssLocation l;
            l.gnssLocationFlags = GnssLocation::HAS_LAT_LONG | (m.accuracy > 0 ? GnssLocation::HAS_HORIZONTAL_ACCURACY : 0) |
                                  (m.has & AHL_LOCATION_HAS_ALTITUDE ? GnssLocation::HAS_ALTITUDE : 0) |
                                  (m.has & AHL_LOCATION_HAS_SPEED ? GnssLocation::HAS_SPEED : 0) |
                                  (m.has & AHL_LOCATION_HAS_BEARING ? GnssLocation::HAS_BEARING : 0);
            l.latitudeDegrees = m.latitude;
            l.longitudeDegrees = m.longitude;
            l.altitudeMeters = m.altitude;
            l.speedMetersPerSec = m.speed;
            l.bearingDegrees = m.bearing;
            l.horizontalAccuracyMeters = m.accuracy;
            l.timestampMillis = m.time_ms;
            // when the desktop determined it, on the clock of elapsedRealtime: its age by the wall clock, back from now
            const int64_t age = clockNs(CLOCK_REALTIME) - m.time_ms * 1000000;
            l.elapsedRealtime.flags = ElapsedRealtime::HAS_TIMESTAMP_NS | ElapsedRealtime::HAS_TIME_UNCERTAINTY_NS;
            l.elapsedRealtime.timestampNs = clockNs(CLOCK_BOOTTIME) - (age > 0 ? age : 0);
            l.elapsedRealtime.timeUncertaintyNs = 1000000;   // the helper's ms
            LOG(INFO) << "location (accuracy " << int(m.accuracy) << " m)";   // never the place itself in a log
            cb->gnssLocationCb(l);
        }
        LOG(ERROR) << "the location helper ended";
        exit(1);
    }

  private:
    void send(uint32_t type) {   // with mMutex
        const ahl_location_msg m = {.type = type, .interval = mInterval};
        if (::send(AHL_LOCATION_FD, &m, sizeof m, MSG_NOSIGNAL) != ssize_t(sizeof m)) PLOG(ERROR) << "send";
    }
    std::mutex mMutex;
    std::shared_ptr<IGnssCallback> mCallback;
    bool mActive = false;
    uint32_t mInterval = 1000;
};

}  // namespace

int main() {
    ABinderProcess_setThreadPoolMaxThreadCount(1);
    ABinderProcess_startThreadPool();
    auto gnss = ndk::SharedRefBase::make<Gnss>();
    const std::string instance = std::string(Gnss::descriptor) + "/default";
    CHECK_EQ(AServiceManager_addService(gnss->asBinder().get(), instance.c_str()), STATUS_OK);
    std::thread(&Gnss::read, gnss.get()).detach();
    ABinderProcess_joinThreadPool();
    return 1;
}
