#!/bin/sh
# ahl in the Flatpak: the command line of the tree in /app/ahl
AHL_TREE=/app/ahl exec bash /app/ahl/broker/ahl "$@"
