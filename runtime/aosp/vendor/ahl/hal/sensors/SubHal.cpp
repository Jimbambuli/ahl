/*
 * AHL's sensors sub-HAL (AHL 8.3 §8 Hardware): the sensors of AOSP's sensors multi-HAL (hardware/interfaces/sensors/aidl/
 * multihal, unchanged: ISensors/default, the event and wake lock queues, the handles) are the desktop's.
 *
 * The desktop's sensors are those of iio-sensor-proxy; the sensors helper (native/sensors.c, glibc, outside the HAL's
 * sandbox) reads them and talks to this library over a socket (ahl_sensors.h). What the desktop gives is what the sensors
 * here are, nothing made up from it:
 *   ambient light in lux             -> a light sensor
 *   near or not                      -> a proximity sensor with the two distances 0 and its maximum range, as Android has
 *                                       binary proximity sensors (the wake-up one, which is an app's default sensor)
 *   the device's orientation by side -> the device orientation sensor (WindowManager's source of the display's rotation)
 * No accelerometer: the desktop gives the orientation, not the acceleration. All three report on change.
 *
 * The sensors the world started with are the HAL's list; one the desktop gets later is a dynamic sensor (the list of a
 * running sensor service cannot grow), announced through the meta sensor as AOSP's own dynamic sensors sub-HAL does it.
 * A dynamic sensor that goes is disconnected; a sensor of the list that goes stays and is silent until it is back.
 * Activating a sensor waits for the helper's claim at the desktop: a claim the desktop refuses fails the activation, as a
 * device's sensor that cannot be enabled (SensorService does not enable it, the app's registerListener is false).
 * Without the helper (AHL built without GIO) the list is empty, as on a device without sensors.
 */
#define LOG_TAG "ahl_sensors"

#include <sys/socket.h>
#include <unistd.h>

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <V2_1/SubHal.h>
#include <android-base/file.h>
#include <android-base/stringprintf.h>
#include <log/log.h>
#include <utils/SystemClock.h>

#include "ahl_sensors.h"

namespace {

using ::android::sp;
using ::android::hardware::hidl_handle;
using ::android::hardware::hidl_string;
using ::android::hardware::hidl_vec;
using ::android::hardware::Return;
using ::android::hardware::Void;
using ::android::hardware::sensors::V1_0::MetaDataEventType;
using ::android::hardware::sensors::V1_0::OperationMode;
using ::android::hardware::sensors::V1_0::RateLevel;
using ::android::hardware::sensors::V1_0::Result;
using ::android::hardware::sensors::V1_0::SensorFlagBits;
using ::android::hardware::sensors::V1_0::SharedMemInfo;
using ::android::hardware::sensors::V2_1::Event;
using ::android::hardware::sensors::V2_1::SensorInfo;
using ::android::hardware::sensors::V2_1::SensorType;
using ::android::hardware::sensors::V2_1::implementation::IHalProxyCallback;
using ::android::hardware::sensors::V2_1::implementation::ISensorsSubHal;

constexpr uint32_t kOnChange = static_cast<uint32_t>(SensorFlagBits::ON_CHANGE_MODE);
constexpr uint32_t kSpecial = static_cast<uint32_t>(SensorFlagBits::SPECIAL_REPORTING_MODE);
constexpr uint32_t kWakeUp = static_cast<uint32_t>(SensorFlagBits::WAKE_UP);

// The desktop names no range, resolution or power of a sensor. Range and resolution are the widest a reading has: daylight
// for the light, the two distances for the proximity, the four sides for the orientation; the power is not known (0).
struct Kind {
    const char* name;
    SensorType type;
    const char* stringType;
    float maxRange;
    float resolution;
    uint32_t flags;
};
const Kind kKinds[AHL_SENSOR_COUNT] = {
        {"Desktop ambient light sensor", SensorType::LIGHT, "android.sensor.light", 100000.0f, 1.0f, kOnChange},
        {"Desktop proximity sensor", SensorType::PROXIMITY, "android.sensor.proximity", 5.0f, 5.0f, kOnChange | kWakeUp},
        {"Desktop device orientation sensor", SensorType::DEVICE_ORIENTATION, "android.sensor.device_orientation", 3.0f, 1.0f,
         kOnChange},
};
const char kVendor[] = "iio-sensor-proxy";

// Handles (the multi-HAL keeps their top byte): a sensor of the list has its kind's, a dynamic sensor a new one each time it
// is connected (the sensor service takes a handle once until it starts anew).
constexpr int32_t kMetaHandle = AHL_SENSOR_COUNT + 1;
constexpr int32_t kFirstDynamicHandle = 0x100;

SensorInfo infoOf(uint32_t kind, int32_t handle) {
    const Kind& k = kKinds[kind];
    SensorInfo s;
    s.sensorHandle = handle;
    s.name = k.name;
    s.vendor = kVendor;
    s.version = 1;
    s.type = k.type;
    s.typeAsString = k.stringType;
    s.maxRange = k.maxRange;
    s.resolution = k.resolution;
    s.power = 0.0f;
    s.minDelay = 0;
    s.fifoReservedEventCount = 0;
    s.fifoMaxEventCount = 0;
    s.requiredPermission = "";
    s.maxDelay = 0;
    s.flags = k.flags;
    return s;
}

SensorInfo metaInfo() {
    SensorInfo s;
    s.sensorHandle = kMetaHandle;
    s.name = "Desktop dynamic sensors";
    s.vendor = kVendor;
    s.version = 1;
    s.type = SensorType::DYNAMIC_SENSOR_META;
    s.typeAsString = "android.sensor.dynamic_sensor_meta";
    s.maxRange = 1.0f;
    s.resolution = 1.0f;
    s.power = 0.0f;
    s.minDelay = 0;
    s.fifoReservedEventCount = 0;
    s.fifoMaxEventCount = 0;
    s.requiredPermission = "";
    s.maxDelay = 0;
    s.flags = kSpecial | kWakeUp;
    return s;
}

class SubHal : public ISensorsSubHal {
  public:
    SubHal();

    Return<void> getSensorsList_2_1(getSensorsList_2_1_cb callback) override;
    Return<Result> setOperationMode(OperationMode mode) override;
    Return<Result> activate(int32_t handle, bool enabled) override;
    Return<Result> batch(int32_t handle, int64_t samplingPeriodNs, int64_t maxReportLatencyNs) override;
    Return<Result> flush(int32_t handle) override;
    Return<Result> injectSensorData_2_1(const Event& event) override;
    Return<void> registerDirectChannel(const SharedMemInfo& mem, registerDirectChannel_cb callback) override;
    Return<Result> unregisterDirectChannel(int32_t channelHandle) override;
    Return<void> configDirectReport(int32_t handle, int32_t channelHandle, RateLevel rate,
                                    configDirectReport_cb callback) override;
    Return<void> debug(const hidl_handle& fd, const hidl_vec<hidl_string>& args) override;
    const std::string getName() override { return "ahl_sensors"; }
    Return<Result> initialize(const sp<IHalProxyCallback>& callback) override;

  private:
    struct State {
        bool boot = false;     // one of the list
        bool present = false;  // the desktop has it now
        bool active = false;
        int32_t handle = -1;   // its handle while it is a sensor of the service, else -1
        int32_t answer = -1;   // the helper's answer to an activation (ACTIVATED), -1 while none has come
    };

    void read();
    void onPresent(uint32_t kind, bool present);
    void onValue(uint32_t kind, double value);
    void post(const sp<IHalProxyCallback>& callback, Event event, bool wakeUp);
    void postMeta(const sp<IHalProxyCallback>& callback, int32_t handle, bool connected);
    void tell(uint32_t type, uint32_t kind, double value);
    int32_t kindOf(int32_t handle) const;   // with mLock

    bool mHelper = false;
    std::mutex mLock;
    std::condition_variable mAnswered;   // with mLock: an answer to an activation has come, or the helper ended
    bool mHelperEnded = false;
    State mStates[AHL_SENSOR_COUNT];
    int32_t mNextDynamicHandle = kFirstDynamicHandle;
    sp<IHalProxyCallback> mCallback;
};

SubHal::SubHal() {
    // the sensors the world started with; no socket: no helper
    ahl_sensors_msg m;
    while (TEMP_FAILURE_RETRY(recv(AHL_SENSORS_FD, &m, sizeof(m), 0)) == static_cast<ssize_t>(sizeof(m))) {
        if (m.type == AHL_SENSORS_READY) {
            mHelper = true;
            break;
        }
        if (m.type == AHL_SENSORS_BOOT && m.sensor < AHL_SENSOR_COUNT) {
            mStates[m.sensor].boot = true;
            mStates[m.sensor].handle = static_cast<int32_t>(m.sensor) + 1;
        }
    }
    if (!mHelper) {
        ALOGW("no sensors helper: no sensors");
        return;
    }
    std::thread([this] { read(); }).detach();
}

void SubHal::tell(uint32_t type, uint32_t kind, double value) {
    const ahl_sensors_msg m = {type, kind, value};
    if (TEMP_FAILURE_RETRY(send(AHL_SENSORS_FD, &m, sizeof(m), MSG_NOSIGNAL)) != static_cast<ssize_t>(sizeof(m))) {
        ALOGE("the sensors helper does not take message %u: %s", type, strerror(errno));
    }
}

void SubHal::read() {
    ahl_sensors_msg m;
    while (TEMP_FAILURE_RETRY(recv(AHL_SENSORS_FD, &m, sizeof(m), 0)) == static_cast<ssize_t>(sizeof(m))) {
        if (m.sensor >= AHL_SENSOR_COUNT) continue;
        if (m.type == AHL_SENSORS_PRESENT) onPresent(m.sensor, m.value != 0);
        else if (m.type == AHL_SENSORS_VALUE) onValue(m.sensor, m.value);
        else if (m.type == AHL_SENSORS_ACTIVATED) {
            std::lock_guard<std::mutex> lock(mLock);
            mStates[m.sensor].answer = m.value != 0 ? 1 : 0;
            mAnswered.notify_all();
        }
    }
    ALOGE("the sensors helper ended: no more readings");
    std::lock_guard<std::mutex> lock(mLock);
    mHelperEnded = true;
    mAnswered.notify_all();
}

int32_t SubHal::kindOf(int32_t handle) const {
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
        if (handle >= 0 && mStates[k].handle == handle) return static_cast<int32_t>(k);
    }
    return -1;
}

void SubHal::post(const sp<IHalProxyCallback>& callback, Event event, bool wakeUp) {
    event.timestamp = ::android::elapsedRealtimeNano();
    callback->postEvents({event}, callback->createScopedWakelock(wakeUp));
}

void SubHal::postMeta(const sp<IHalProxyCallback>& callback, int32_t handle, bool connected) {
    Event e = {};
    e.sensorHandle = kMetaHandle;
    e.sensorType = SensorType::DYNAMIC_SENSOR_META;
    e.u.dynamic.connected = connected;
    e.u.dynamic.sensorHandle = handle;
    post(callback, e, true);
}

void SubHal::onPresent(uint32_t kind, bool present) {
    sp<IHalProxyCallback> callback;
    int32_t handle;
    {
        std::lock_guard<std::mutex> lock(mLock);
        State& s = mStates[kind];
        if (s.present == present) return;
        s.present = present;
        ALOGI("%s: %s%s", kKinds[kind].name, present ? "there" : "gone", s.boot ? "" : " (a dynamic sensor)");
        if (s.boot || mCallback == nullptr) return;
        callback = mCallback;
        if (present) {
            handle = s.handle = mNextDynamicHandle++;
        } else {
            handle = s.handle;
            s.handle = -1;
            if (s.active) {   // the service does not deactivate a sensor that is gone
                s.active = false;
                tell(AHL_SENSORS_ACTIVATE, kind, 0);
            }
        }
    }
    // the service knows the sensor from the callback before its meta event names it (SensorDevice waits for it)
    if (present) {
        callback->onDynamicSensorsConnected_2_1({infoOf(kind, handle)});
    } else {
        callback->onDynamicSensorsDisconnected({handle});
    }
    postMeta(callback, handle, present);
}

void SubHal::onValue(uint32_t kind, double value) {
    sp<IHalProxyCallback> callback;
    Event e = {};
    {
        std::lock_guard<std::mutex> lock(mLock);
        const State& s = mStates[kind];
        if (!s.active || s.handle < 0 || mCallback == nullptr) return;
        callback = mCallback;
        e.sensorHandle = s.handle;
    }
    e.sensorType = kKinds[kind].type;
    e.u.scalar = kind == AHL_SENSOR_PROXIMITY ? (value != 0 ? 0.0f : kKinds[kind].maxRange) : static_cast<float>(value);
    post(callback, e, (kKinds[kind].flags & kWakeUp) != 0);
}

Return<void> SubHal::getSensorsList_2_1(getSensorsList_2_1_cb callback) {
    std::vector<SensorInfo> sensors;
    if (mHelper) {
        for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
            if (mStates[k].boot) sensors.push_back(infoOf(k, static_cast<int32_t>(k) + 1));
        }
        sensors.push_back(metaInfo());
    }
    callback(sensors);
    return Void();
}

Return<Result> SubHal::setOperationMode(OperationMode mode) {
    return mode == OperationMode::NORMAL ? Result::OK : Result::BAD_VALUE;
}

Return<Result> SubHal::activate(int32_t handle, bool enabled) {
    if (handle == kMetaHandle) return Result::OK;
    std::unique_lock<std::mutex> lock(mLock);
    const int32_t kind = kindOf(handle);
    if (kind < 0) return Result::BAD_VALUE;
    State& s = mStates[kind];
    if (s.active == enabled) return Result::OK;
    s.active = enabled;
    s.answer = -1;
    tell(AHL_SENSORS_ACTIVATE, static_cast<uint32_t>(kind), enabled ? 1 : 0);
    if (!enabled) return Result::OK;
    // the claim at the desktop (a D-Bus call and polkit's decision); no answer in time: active, silent until a reading comes
    if (!mAnswered.wait_for(lock, std::chrono::seconds(5), [&] { return s.answer >= 0 || mHelperEnded; })) {
        ALOGW("%s: no answer of the sensors helper to its activation", kKinds[kind].name);
    }
    if (s.answer == 0) {
        s.active = false;
        ALOGW("%s: the desktop refused the sensor: not activated", kKinds[kind].name);
        return Result::PERMISSION_DENIED;
    }
    return Result::OK;
}

Return<Result> SubHal::batch(int32_t handle, int64_t /* samplingPeriodNs */, int64_t /* maxReportLatencyNs */) {
    // on change: no period, no batching
    std::lock_guard<std::mutex> lock(mLock);
    return handle == kMetaHandle || kindOf(handle) >= 0 ? Result::OK : Result::BAD_VALUE;
}

Return<Result> SubHal::flush(int32_t handle) {
    sp<IHalProxyCallback> callback;
    bool wakeUp = true;
    {
        std::lock_guard<std::mutex> lock(mLock);
        if (handle != kMetaHandle) {
            const int32_t kind = kindOf(handle);
            if (kind < 0 || !mStates[kind].active) return Result::BAD_VALUE;
            wakeUp = (kKinds[kind].flags & kWakeUp) != 0;
        }
        callback = mCallback;
    }
    if (callback == nullptr) return Result::BAD_VALUE;
    Event e = {};
    e.sensorHandle = handle;
    e.sensorType = SensorType::META_DATA;
    e.u.meta.what = MetaDataEventType::META_DATA_FLUSH_COMPLETE;
    post(callback, e, wakeUp);
    return Result::OK;
}

Return<Result> SubHal::injectSensorData_2_1(const Event& /* event */) {
    return Result::INVALID_OPERATION;
}

Return<void> SubHal::registerDirectChannel(const SharedMemInfo& /* mem */, registerDirectChannel_cb callback) {
    callback(Result::INVALID_OPERATION, -1);
    return Void();
}

Return<Result> SubHal::unregisterDirectChannel(int32_t /* channelHandle */) {
    return Result::INVALID_OPERATION;
}

Return<void> SubHal::configDirectReport(int32_t /* handle */, int32_t /* channelHandle */, RateLevel /* rate */,
                                        configDirectReport_cb callback) {
    callback(Result::INVALID_OPERATION, 0);
    return Void();
}

Return<void> SubHal::debug(const hidl_handle& fd, const hidl_vec<hidl_string>& /* args */) {
    if (fd.getNativeHandle() == nullptr || fd->numFds < 1) return Void();
    std::string out = ::android::base::StringPrintf("ahl_sensors: helper %s\n", mHelper ? "yes" : "no");
    std::lock_guard<std::mutex> lock(mLock);
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
        const State& s = mStates[k];
        out += ::android::base::StringPrintf("  %s: %s, %s, handle %d, %s\n", kKinds[k].name, s.boot ? "in the list" : "dynamic",
                                             s.present ? "there" : "not there", s.handle, s.active ? "active" : "not active");
    }
    ::android::base::WriteStringToFd(out, fd->data[0]);
    return Void();
}

Return<Result> SubHal::initialize(const sp<IHalProxyCallback>& callback) {
    // the sensor service starts anew: nothing is active, it knows no dynamic sensor (the helper names them again)
    std::lock_guard<std::mutex> lock(mLock);
    mCallback = callback;
    for (State& s : mStates) {
        s.active = false;
        s.present = false;
        if (!s.boot) s.handle = -1;
    }
    if (mHelper) tell(AHL_SENSORS_START, 0, 0);
    return Result::OK;
}

}  // namespace

ISensorsSubHal* sensorsHalGetSubHal_2_1(uint32_t* version) {
    static SubHal subHal;
    *version = SUB_HAL_2_1_VERSION;
    return &subHal;
}
