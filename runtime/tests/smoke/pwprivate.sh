# pwprivate.sh (sourced): the only way a test starts a PipeWire of its own. It has no way to the network or to real hardware, whatever
# the machine's configuration names (Fedora's 50-raop.conf finds AirPlay speakers): PipeWire's modules and SPA plugins are the ones linked
# into a directory of the test's (no raop, zeroconf, rtp, roc, pulse-tunnel, avb, alsa, bluez5), its configuration is the
# distribution's main files without their conf.d, and there is no system bus (Avahi, rtkit, BlueZ). Checked before any sound: pw_check ends the test.

PW_MODULES="access adapter client-device client-node fallback-sink link-factory loopback metadata pipe-tunnel portal profiler protocol-native protocol-pulse rt session-manager spa-device spa-device-factory spa-node spa-node-factory"
PW_SPA="support audioconvert audiomixer control filter-graph videoconvert"

# pw_private LOGDIR [pulse] [nosession] [libcamera|v4l2]: pipewire, wireplumber (not with nosession) and pipewire-pulse (with pulse) in XDG_RUNTIME_DIR; their pids in PW_D, PW_W, PW_U, all in PW_PIDS.
# PW_PREFIX (array): a command before each; PW_WP_PREFIX: one before wireplumber alone. libcamera, v4l2: WirePlumber's monitor of these cameras
pw_private() {
  local o=$1 d=$XDG_RUNTIME_DIR/pwprivate pulse= wp=1 cam= lc=disabled v4=disabled lib= m i; shift
  for i; do case $i in pulse) pulse=1;; nosession) wp=;; libcamera|v4l2) cam=$i;; *) echo "pw_private: $i?" >&2; exit 3;; esac; done
  for i in /usr/lib64 /usr/lib/$(uname -m)-linux-gnu /usr/lib; do [ -d $i/pipewire-0.3 ] && [ -d $i/spa-0.2 ] && { lib=$i; break; }; done
  [ -n "$lib" ] || { echo "pw_private: no PipeWire modules" >&2; exit 3; }
  rm -rf $d; mkdir -p $d/modules $d/spa $d/conf $d/wp/wireplumber.conf.d $d/state
  for m in $PW_MODULES; do ln -s $lib/pipewire-0.3/libpipewire-module-$m.so $d/modules/; done
  for m in $PW_SPA $cam; do ln -s $lib/spa-0.2/$m $d/spa/; done
  cp /usr/share/pipewire/pipewire.conf /usr/share/pipewire/client.conf /usr/share/pipewire/pipewire-pulse.conf $d/conf/ && cp /usr/share/wireplumber/wireplumber.conf $d/wp/ || exit 3
  [ "$cam" = v4l2 ] && v4=optional
  [ "$cam" = libcamera ] && lc="required, monitor.camera.seat-monitoring = disabled, support.logind = disabled"
  echo "wireplumber.profiles = { main = { monitor.alsa = disabled, monitor.alsa-midi = disabled, monitor.bluez = disabled,
  monitor.bluez-midi = disabled, monitor.v4l2 = $v4, monitor.libcamera = $lc } }" > $d/wp/wireplumber.conf.d/90-ahl.conf
  local e=(env -u PIPEWIRE_REMOTE PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR PIPEWIRE_CONFIG_DIR=$d/conf PIPEWIRE_MODULE_DIR=$d/modules SPA_PLUGIN_DIR=$d/spa WIREPLUMBER_CONFIG_DIR=$d/wp XDG_STATE_HOME=$d/state
    DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus LIBCAMERA_PIPELINES_MATCH_LIST=virtual)
  PW_W= PW_U=
  "${PW_PREFIX[@]}" "${e[@]}" pipewire > $o/pipewire.log 2>&1 & PW_D=$!; PW_PIDS=$PW_D
  for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
  [ -z "$wp" ] || { "${PW_PREFIX[@]}" "${e[@]}" $PW_WP_PREFIX wireplumber > $o/wireplumber.log 2>&1 & PW_W=$!; PW_PIDS="$PW_PIDS $PW_W"; }
  if [ -n "$pulse" ]; then "${PW_PREFIX[@]}" "${e[@]}" pipewire-pulse > $o/pipewire-pulse.log 2>&1 & PW_U=$!; PW_PIDS="$PW_PIDS $PW_U"
    for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pulse/native ] && pw_pactl info > /dev/null 2>&1 && break; sleep 0.1; done; fi
  [ -z "$wp" ] || for i in $(seq 100); do pw_dump | grep -q '"WirePlumber"' && break; sleep 0.1; done
  pw_check
}

# pw_null_sink NAME [PACTL-ARGS]: a null sink, the default one; checked: nothing else can take the sound
pw_null_sink() {
  local n=$1 i; shift
  pw_pactl load-module module-null-sink sink_name=$n "$@" > /dev/null; pw_pactl set-default-sink $n
  for i in $(seq 50); do [ "$(pw_pactl get-default-sink 2>/dev/null)" = $n ] && break; sleep 0.1; done
  [ "$(pw_pactl get-default-sink 2>/dev/null)" = $n ] || pw_end "the default sink is not $n"
  pw_check $n
}

# pw_check [NODE...]: the modules loaded are the allowed ones, no internet socket, no sound device, no audio node but NODEs and PipeWire's own dummy
pw_check() {
  local p m f bad= all=$PW_PIDS new=$PW_PIDS s nodes ok=" auto_null $* "
  while [ -n "$new" ]; do new=$(for p in $new; do pgrep -P $p; done | tr '\n' ' '); new=${new% }; all="$all $new"; done   # behind a bwrap
  s=$(cat /proc/net/tcp /proc/net/tcp6 /proc/net/udp /proc/net/udp6 /proc/net/raw /proc/net/raw6 2>/dev/null | awk '$10 ~ /^[1-9][0-9]*$/ {print $10}')
  for p in $all; do
    [ -r /proc/$p/maps ] || pw_end "process $p is gone"
    for m in $(grep -oE '[^ ]*/(pipewire-0.3|spa-0.2)/[^ ]*' /proc/$p/maps | sort -u); do
      case $m in */pipewire-0.3/*) m=${m##*/libpipewire-module-}; m=${m%.so}; [[ " $PW_MODULES " = *" $m "* ]] || bad="$bad module:$m";;
        *) m=${m#*/spa-0.2/}; m=${m%%/*}; [[ " $PW_SPA libcamera v4l2 " = *" $m "* ]] || bad="$bad plugin:$m";; esac; done
    for f in $(find /proc/$p/fd -mindepth 1 -printf '%l\n' 2>/dev/null); do
      case $f in /dev/snd/*) bad="$bad $f";; socket:*) f=${f#socket:[}; grep -qx "${f%]}" <<< "$s" && bad="$bad network-socket";; esac; done
  done
  nodes=$(pw_dump | python3 -I -c '
import json, sys
for o in json.load(sys.stdin):
    p = (o.get("info") or {}).get("props") or {}
    if str(p.get("media.class", "")) in ("Audio/Sink", "Audio/Source", "Audio/Duplex", "Audio/Device"): print(p.get("node.name") or p.get("device.name"))') || bad="$bad no-node-list"
  for m in $nodes; do [[ "$ok" = *" $m "* ]] || bad="$bad node:$m"; done
  [ -z "$bad" ] || pw_end "not private:$bad"
}
pw_end() { echo "pwprivate: $1: the test ends before any sound" >&2; kill $PW_PIDS 2>/dev/null; exit 3; }
pw_dump() { env -u PIPEWIRE_REMOTE PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR pw-dump 2>/dev/null; }
pw_pactl() { env PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native pactl "$@"; }
