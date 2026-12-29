/*
 * The protocol between AHL's sensors sub-HAL (SubHal.cpp: libahl_sensors_subhal in the process of AOSP's sensors multi-HAL,
 * bionic) and its sensors helper (rust/sensors, glibc: the desktop's sensors, which are those of iio-sensor-proxy on the
 * system bus, and SensorFW's magnetometer where SensorFW runs).
 *
 * The helper starts the HAL (ahl sandbox hal: `ahl_sensors FD BOOT PROGRAM ARG...`) and hands it one end of a socket pair at fd
 * AHL_SENSORS_FD; it ends with the HAL. The socket is SOCK_SEQPACKET: one ahl_sensors_msg per message.
 *
 * A sensor the world started with (BOOT: what the desktop had when the world's hardware features were written) is a sensor
 * of the HAL's list for the life of the world. One that the desktop gets later is a dynamic sensor, as Android has a
 * sensor that is connected at run time; one of the list that goes stays in it and is silent until it is back.
 */
#pragma once
#include <stdint.h>

#define AHL_SENSORS_FD 9   /* the HAL's end of the socket */

enum ahl_sensor {
    AHL_SENSOR_LIGHT = 0,         /* ambient light in lux */
    AHL_SENSOR_PROXIMITY = 1,     /* something is near (1) or not (0) */
    AHL_SENSOR_ORIENTATION = 2,   /* the device's orientation: 0 as it is built, 1 its right side up, 2 its bottom up, 3 its
                                     left side up (Android's device orientation sensor, Surface.ROTATION_*) */
    AHL_SENSOR_MAGNETIC_FIELD = 3,   /* the magnetic field on the device's three axes in µT, calibrated (vec x, y, z) with the
                                        accuracy of the calibration (SENSOR_STATUS_*); continuous */
    AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED = 4,   /* the same field raw (vec x, y, z) and the bias the calibration takes off
                                                     (vec 3..5); one source with the calibrated one, continuous */
    AHL_SENSOR_COUNT = 5,
};

enum ahl_sensors_type {
    /* helper: */
    AHL_SENSORS_BOOT = 1,       /* sensor is one the world started with; only before READY (a continuous one with its info) */
    AHL_SENSORS_READY = 2,      /* the sensors the world started with are complete */
    AHL_SENSORS_PRESENT = 3,    /* the desktop has the sensor (value 1, a continuous one with its info) or has it no more (value
                                   0); only after START */
    AHL_SENSORS_VALUE = 4,      /* a reading of an active sensor: value (on change), or vec, accuracy and time (continuous) */
    AHL_SENSORS_ACTIVATED = 5,  /* the answer to ACTIVATE value 1: value 1, the sensor is active (claimed from the desktop, or
                                   silent until the desktop has it again); value 0, the desktop refused it (its claim
                                   failed, e.g. polkit outside an active session): the sensor is not active */
    /* HAL: */
    AHL_SENSORS_START = 16,     /* the sensor service (re)initialized the HAL: no sensor is active; the helper names every
                                   sensor the desktop has with PRESENT */
    AHL_SENSORS_ACTIVATE = 17,  /* readings of the sensor are wanted (value 1: the reading of now first, then every change;
                                   answered with ACTIVATED) or no more (value 0) */
    AHL_SENSORS_RATE = 18,      /* a continuous sensor's readings are wanted every value microseconds */
};

struct ahl_sensors_msg {
    uint32_t type;
    uint32_t sensor;    /* enum ahl_sensor */
    double value;
    /* a continuous sensor's */
    int64_t time;       /* VALUE: when it was measured, in Android's elapsedRealtimeNanos (CLOCK_BOOTTIME, ns) */
    float vec[6];       /* VALUE */
    int32_t accuracy;   /* VALUE: SENSOR_STATUS_UNRELIABLE (0) .. SENSOR_STATUS_ACCURACY_HIGH (3) */
    /* BOOT, PRESENT value 1: a continuous sensor's info, as its source names it */
    int32_t min_delay_us, max_delay_us;   /* its fastest and its slowest period */
    float max_range, resolution;
};
