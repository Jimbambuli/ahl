/*
 * The protocol between AHL's sensors sub-HAL (SubHal.cpp: libahl_sensors_subhal in the process of AOSP's sensors multi-HAL,
 * bionic) and its sensors helper (native/sensors.c, glibc: the desktop's sensors, which are those of iio-sensor-proxy on the
 * system bus).
 *
 * The helper starts the HAL (box.sh hal: `ahl_sensors FD BOOT PROGRAM ARG...`) and hands it one end of a socket pair at fd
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
    AHL_SENSOR_COUNT = 3,
};

enum ahl_sensors_type {
    /* helper: */
    AHL_SENSORS_BOOT = 1,       /* sensor is one the world started with; only before READY */
    AHL_SENSORS_READY = 2,      /* the sensors the world started with are complete */
    AHL_SENSORS_PRESENT = 3,    /* the desktop has the sensor (value 1) or has it no more (value 0); only after START */
    AHL_SENSORS_VALUE = 4,      /* a reading of an active sensor: value */
    AHL_SENSORS_ACTIVATED = 5,  /* the answer to ACTIVATE value 1: value 1, the sensor is active (claimed from the desktop, or
                                   silent until the desktop has it again); value 0, the desktop refused it (its claim
                                   failed, e.g. polkit outside an active session): the sensor is not active */
    /* HAL: */
    AHL_SENSORS_START = 16,     /* the sensor service (re)initialized the HAL: no sensor is active; the helper names every
                                   sensor the desktop has with PRESENT */
    AHL_SENSORS_ACTIVATE = 17,  /* readings of the sensor are wanted (value 1: the reading of now first, then every change;
                                   answered with ACTIVATED) or no more (value 0) */
};

struct ahl_sensors_msg {
    uint32_t type;
    uint32_t sensor;   /* enum ahl_sensor */
    double value;
};
