/*
 * The protocol between AHL's GNSS HAL (Gnss.cpp: ahl_gnss, bionic, a sandbox of its own) and its location helper
 * (rust/location, glibc: the place set by hand in AHL Settings with the switch "also as GPS", or the desktop's satellite
 * receiver through GeoClue's location portal).
 *
 * The helper starts the HAL (ahl sandbox hal: `ahl_location FD PROGRAM ARG...`) and hands it one end of a socket pair at fd
 * AHL_LOCATION_FD; it ends with the HAL. The socket is SOCK_SEQPACKET: one ahl_location_msg per message.
 */
#pragma once
#include <stdint.h>

#define AHL_LOCATION_FD 9   /* the HAL's end of the socket */

enum ahl_location_type {
    /* HAL: */
    AHL_LOCATION_START = 1,   /* locations are wanted: the portal's session starts (interval: the shortest time between two
                                 locations, ms; 0: as they come); a START while started changes the interval */
    AHL_LOCATION_STOP = 2,    /* no more: the portal's session ends (the desktop's location service is no longer used) */
    /* helper: */
    AHL_LOCATION_FIX = 16,    /* a location of the desktop's */
    AHL_LOCATION_STATE = 17,  /* the session's state: interval 1 started, 0 refused by the desktop (the user's no, location
                                 services off), 2 failed (no location service, no portal) */
};

/* the accuracy of the place set by hand as the GPS's (m): a receiver's with a fix under open sky */
#define AHL_LOCATION_GPS_ACCURACY 5.0

/* what a fix has, beside latitude, longitude and accuracy (GeoClue's unknown values are left out) */
#define AHL_LOCATION_HAS_ALTITUDE 1u
#define AHL_LOCATION_HAS_SPEED 2u
#define AHL_LOCATION_HAS_BEARING 4u

struct ahl_location_msg {
    uint32_t type;
    uint32_t has;               /* AHL_LOCATION_HAS_* */
    uint32_t interval;          /* START: ms; STATE: the state */
    uint32_t reserved;
    double latitude;            /* degrees */
    double longitude;
    double accuracy;            /* horizontal, m */
    double altitude;            /* m above the WGS84 ellipsoid's sea level, as GeoClue gives it */
    double speed;               /* m/s */
    double bearing;             /* degrees, 0 north, clockwise */
    int64_t time_ms;            /* when the desktop determined it: ms since the epoch (UTC) */
};
