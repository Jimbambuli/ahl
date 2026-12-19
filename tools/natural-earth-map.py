#!/usr/bin/env python3
"""Converts Natural Earth's 1:110m land (public domain) into the world map of the location page.

    curl -L -o ne_110m_land.geojson \\
        https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_110m_land.geojson
    python3 -I tools/natural-earth-map.py ne_110m_land.geojson app/src/main/assets/world-land.bin

The output (read by WorldMapView), all big-endian as java.io.DataInputStream reads it:
    int32 number of rings
    per ring: int32 number of points, then per point float32 longitude, float32 latitude (degrees, WGS 84)
Every ring of every polygon is written, outer rings and holes alike; the map fills them with the even-odd rule.
"""
import json
import struct
import sys


def rings(geometry):
    if geometry["type"] == "Polygon":
        yield from geometry["coordinates"]
    elif geometry["type"] == "MultiPolygon":
        for polygon in geometry["coordinates"]:
            yield from polygon
    else:
        raise ValueError("unexpected geometry " + geometry["type"])


def main(source, target):
    with open(source, encoding="utf-8") as f:
        features = json.load(f)["features"]
    out = []
    for feature in features:
        for ring in rings(feature["geometry"]):
            if ring[0] == ring[-1]:
                ring = ring[:-1]        # the path closes itself
            out.append(ring)
    with open(target, "wb") as f:
        f.write(struct.pack(">i", len(out)))
        for ring in out:
            f.write(struct.pack(">i", len(ring)))
            for lon, lat in ring:
                f.write(struct.pack(">ff", lon, lat))
    print(f"{target}: {len(out)} rings, {sum(len(r) for r in out)} points")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: natural-earth-map.py NE_110M_LAND.GEOJSON OUTPUT.BIN")
    main(sys.argv[1], sys.argv[2])
