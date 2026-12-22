# ctstest.sh (for pkg.sh, from cts.sh): the CTS packages of data/cts.txt through `am instrument`, every result into O/results.txt
# (RESULT package class#method; RESULT: ok, FAIL, skip, crash incl. hang: O/hangs.txt; "skip PACKAGE module:REASON", "FAIL PACKAGE install").
# Camera and microphone: a private PipeWire with a test picture and tone; CTS_CAMERA=libcamera: libcamera's virtual pipeline instead
# (as tests/smoke/world.sh world_pipewire libcamera): the first at the CDD's 2 MP camera sizes, the second, external, at 640x480 and 320x240.
PWC=$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d; mkdir -p $PWC; LC=disabled; BW=
if [ "$CTS_CAMERA" = libcamera ]; then
  LC="required, monitor.camera.seat-monitoring = disabled, support.logind = disabled"; mkdir -p $O/lcvirt
  ffmpeg -v error -y -f lavfi -i smptebars=size=1920x1080 -frames:v 1 $O/lcvirt/bars.jpg
  vcam() {   # NAME LOCATION SIZE...: a camera of libcamera's virtual.yaml
    printf '"%s":\n  supported_formats:\n' $1; local l=$2; shift 2
    for z in "$@"; do printf '  - width: %s\n    height: %s\n    frame_rates:\n    - 30\n' ${z%x*} ${z#*x}; done
    printf '  frames:\n    path: "%s"\n  location: "%s"\n  model: "AHL test camera"\n' $O/lcvirt/bars.jpg $l
  }
  { printf '%%YAML 1.1\n---\n'; vcam AHLVirtual0 CameraLocationBack 1920x1080 1280x720 640x480 320x240
    vcam AHLVirtual1 CameraLocationExternal 640x480 320x240; } > $O/lcvirt/virtual.yaml
  BW="bwrap --dev-bind / / --dev /dev --bind /dev/shm /dev/shm --dev-bind-try /dev/dma_heap /dev/dma_heap --ro-bind $O/lcvirt /usr/share/libcamera/pipeline/virtual --die-with-parent --"
fi
echo "wireplumber.profiles = { main = { monitor.alsa = disabled, monitor.alsa-midi = disabled, monitor.bluez = disabled,
  monitor.bluez-midi = disabled, monitor.v4l2 = disabled, monitor.libcamera = $LC } }" > $PWC/90-ahl.conf
export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SYSTEM_BUS_ADDRESS=$AHL_SYSTEM_BUS; unset PIPEWIRE_REMOTE PULSE_SERVER   # never the machine's system bus (Avahi)
pipewire > $O/pipewire.log 2>&1 & DEV=$!
for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
LIBCAMERA_PIPELINES_MATCH_LIST=virtual $BW wireplumber > $O/wireplumber.log 2>&1 & DEV="$DEV $!"; pipewire-pulse > $O/pipewire-pulse.log 2>&1 & DEV="$DEV $!"
for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pulse/native ] && pactl info > /dev/null 2>&1 && break; sleep 0.1; done
# the test tone into a sink; its monitor is the microphone (a sink's monitor is no AudioManager device)
pactl load-module module-null-sink sink_name=ahl-testmic > /dev/null; pactl set-default-sink ahl-testmic
pactl load-module module-remap-source master=ahl-testmic.monitor source_name=ahl-mic > /dev/null; pactl set-default-source ahl-mic
# The first is the device's back and front camera, the second an external one (hal/camera). With pipewiresink's pool the live source makes all missed frames at once after a pause; own buffers and a leaky queue never wait, frames nobody takes are dropped.
if [ "$CTS_CAMERA" = libcamera ]; then   # both there; the first is the desktop's default camera (the device's back and front)
  for i in $(seq 100); do [ $(pw-cli ls Node 2>/dev/null | grep -c libcamera_input) = 2 ] && break; sleep 0.1; done
  wpctl set-default $(pw-dump 2>/dev/null | python3 -I -c "import json, sys; print(next(o['id'] for o in json.load(sys.stdin) if o.get('info', {}).get('props', {}).get('node.name') == 'libcamera_input.AHLVirtual0'))") > $O/wpctl.log 2>&1
fi
for c in $([ "$CTS_CAMERA" = libcamera ] || echo 1 2); do
gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! \
  queue leaky=downstream max-size-buffers=1 max-size-bytes=0 max-size-time=0 ! pipewiresink mode=provide use-bufferpool=false client-name=ahl-testcam$c \
  stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-testcam$c,node.description=AHL-Testcamera$c >> $O/gst.log 2>&1 & DEV="$DEV $!"
done
gst-launch-1.0 -q audiotestsrc is-live=true wave=sine freq=660 volume=0.5 ! audio/x-raw,format=S16LE,rate=48000,channels=1 ! pulsesink device=ahl-testmic > $O/gst-mic.log 2>&1 & DEV="$DEV $!"
for i in $(seq 50); do pw-cli ls Node 2>/dev/null | grep -q ahl-testcam2 && break; sleep 0.1; done
export AHL_PIPEWIRE=$XDG_RUNTIME_DIR/pipewire-0 PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
# A mouse as a desktop has one (headless KWin has a pointer only while a fake-input client is connected), resting in the corner: a window appearing under it gets a hover, and a hovering mouse makes the dispatcher refuse an app's injected pointer events.
FAKEIN=$(readlink -f $T/own)/bin/fakein
$FAKEIN abs $(( ${AHL_W:-1280} - 1 )) $(( ${AHL_H:-800} - 1 )) hold > $O/fakein.log 2>&1 & DEV="$DEV $!"
CTS=${AHL_CTS:?directory with the CTS APKs}
# CTS_RESUME: a run that goes on in its OUTDIR (ctsfull.sh): results stay, lines in OUTDIR/done are not run again, one under way goes on behind its last test
# a new run: no attempt of an earlier one in OUTDIR is read as this one's
[ -n "$CTS_RESUME" ] || { : > $O/results.txt; [ ! -d $O/done ] || rmtree $O/done > /dev/null; find $O -maxdepth 1 -name '*.txt.[0-9]*' -delete; rm -f $O/hangs.txt; }
touch $O/results.txt; mkdir -p $O/done; rm -f $O/partial
# tradefed starts only on a booted device with the default roles granted: the starter holds HOME before a test package can become the home screen
for i in $(seq 60); do [ -n "$(< /dev/null timeout 10 $CLI shell cmd role get-role-holders android.app.role.HOME 2>/dev/null)" ] && break; sleep 1; done
# installed as tradefed does: bypass of the low target SDK block, -t (testOnly packages), -g (every runtime and development permission, e.g. PACKAGE_USAGE_STATS)
# CTS_ABI (e.g. arm64-v8a): the ABI the packages are installed with (pm install --abi), their native code runs through the native bridge
# A world whose broker crashed leaves later commands without one ("ended unexpectedly"): what is left is stopped and the install starts the next world
install() { local k
  for k in 1 2; do
    < $CTS/$1.apk timeout 300 $CLI shell cmd package install -r -t -g --bypass-low-target-sdk-block ${CTS_ABI:+--abi $CTS_ABI} -S $(stat -c %s $CTS/$1.apk) > $O/$1-install.txt 2>&1 \
      && grep -q '^Success' $O/$1-install.txt && return 0
    grep -q 'the Android services \(ended unexpectedly\|did not start\)' $O/$1-install.txt || return 1
    echo "cts: the world ended, the next one starts ($1)" >&3; cp $AHL_HOME/log/broker.log $O/$1-install.broker 2>/dev/null
    $CLI stop > /dev/null 2>&1
  done; return 1; }
# progress for the caller's log (cts.sh: descriptor 3; a watchdog sees each test start): "cts: PACKAGE CLASS#METHOD"
progress() { awk -v p="$1" '/^INSTRUMENTATION_STATUS: (class|test)=/ { sub(/^INSTRUMENTATION_STATUS: /, ""); if ($0 ~ /^class=/) c = substr($0, 7); else if (c != "") { l = c "#" substr($0, 6); if (l != last) { print "cts: " p " " l; fflush() }; last = l; c = "" } }' >&3 2> /dev/null || cat > /dev/null; }
# a shell command of a module's AndroidTest.xml (RunCommandTargetPreparer): binder commands, scripts over cmd, directories, pauses; log-level and ABI-dialog properties and svc have no effect here; anything else is not run (ctsplan.py keeps such modules out)
adbsh() { local w=$1 a; shift
  case $w in mkdir|rm) for a in "$@"; do [[ $a == -* ]] || { a=$AHL_HOME/shell${a#/data}; [[ $a == */shell/local/tmp/* ]] && { [ $w = mkdir ] && mkdir -p $a || rmtree $a > /dev/null 2>&1; }; }; done;;
    sleep) sleep "$1";; setprop|svc) ;;
    cmd|dumpsys) < /dev/null timeout 60 $CLI shell $w "$@";; settings|device_config|appops|locksettings|input) < /dev/null timeout 60 $CLI shell cmd $w "$@";;
    pm) < /dev/null timeout 60 $CLI shell cmd package "$@";; am) < /dev/null timeout 60 $CLI shell cmd activity "$@";; wm) < /dev/null timeout 60 $CLI shell cmd window "$@";;
    ime) < /dev/null timeout 60 $CLI shell cmd input_method "$@";; *) echo "cts: not a command of this shell: $w $*";; esac; }
# instrument FILE LIMIT PACKAGE ARGS...: one `am instrument -w -r` into FILE, at most LIMIT s. A test silent for TEST_STALL s (default 300) hangs: its threads are dumped to the world's log and the package stopped, so the run ends as a crash in that test (OUTDIR/hangs.txt); a line every 60 s keeps the caller's watchdog quiet
instrument() { local f=$1 lim=$2 p=$3 ip t0 age pid; shift 3
  ( < /dev/null timeout $lim $CLI shell instrument -w -r "$@" 2>&1 | tee $f | progress $p ) & ip=$!
  t0=$(date +%s)
  while kill -0 $ip 2> /dev/null; do sleep 5; [ -e $f ] || continue
    age=$(( $(date +%s) - $(stat -c %Y $f) ))
    [ $(( ($(date +%s) - t0) % 60 )) -ge 5 ] || [ $age -lt 30 ] || echo "cts: $p waits $age s" >&3
    if [ $age -ge ${TEST_STALL:-300} ]; then
      echo "$p $(tac $f | sed -n 's/^INSTRUMENTATION_STATUS: class=//p' | head -1)#$(tac $f | sed -n 's/^INSTRUMENTATION_STATUS: test=//p' | head -1) no output for $age s" >> $O/hangs.txt
      for pid in /proc/[0-9]*; do [ "$(tr '\0' ' ' < $pid/cmdline 2> /dev/null | cut -d' ' -f1)" = "$p" ] && kill -QUIT ${pid#/proc/} 2> /dev/null; done
      sleep 3; < /dev/null timeout 60 $CLI shell cmd activity force-stop $p > /dev/null 2>&1
      for i in $(seq 30); do kill -0 $ip 2> /dev/null || break; sleep 1; done; kill $ip 2> /dev/null
    fi
  done; wait $ip 2> /dev/null; }
declare -A SETUP TEARDOWN
mapfile -t LIST < ${CTSLIST:-$CTSD/../../data/cts.txt}
for line in "${LIST[@]}"; do read -r apk runner tests <<< "$line"
  case $apk in ''|\#*) continue;; esac
  # "netns APK ...": only in the session with test networks (cts.sh)
  if [ "$apk" = netns ]; then [ -n "$AHL_TEST_TAPS" ] || continue; read -r apk runner tests <<< "$runner $tests"
  # "btfake APK ...": only in the session with the fake BlueZ (cts.sh)
  elif [ "$apk" = btfake ]; then [ -n "$AHL_CTS_BTFAKE" ] || continue; read -r apk runner tests <<< "$runner $tests"
  elif [ -n "$AHL_TEST_TAPS$AHL_CTS_BTFAKE" ]; then continue; fi
  # "setup APK COMMAND...", "teardown APK COMMAND...": shell commands before and after the package's tests (RunCommandTargetPreparer)
  [ "$apk" = setup ] && { SETUP[$runner]+="$tests"$'\n'; continue; }
  [ "$apk" = teardown ] && { TEARDOWN[$runner]+="$tests"$'\n'; continue; }
  [ -n "$ONLY" ] && [[ " $ONLY " != *" $apk "* ]] && continue
  key=$(md5sum <<< "$line" | cut -c1-16); [ -n "$CTS_RESUME" ] && [ -e $O/done/$key ] && continue
  # CTS_BUDGET: no further line starts after that many seconds; the run ends there (OUTDIR/partial) and goes on with CTS_RESUME
  if [ -n "$CTS_BUDGET" ] && [ $SECONDS -ge $CTS_BUDGET ]; then echo "cts: $CTS_BUDGET s used, the rest in the next run" >&3; : > $O/partial; break; fi
  # push DIR APK...: helper APKs the module pushes, for the shell's `pm install DIR/APK.apk`; a test's shell command runs in the instrumentation's `am`, the shell's sandbox, where cmd opens the file it names
  [ "$apk" = push ] && { d=$AHL_HOME/shell${runner#/data}; mkdir -p $d; for a in $tests; do cp $CTS/$a.apk $d/; done; continue; }
  # only an APK: what the next one's tests are about
  [ -z "$runner" ] && { install $apk || echo "FAIL $apk install" >> $O/results.txt; continue; }
  # behind the runner, before the classes, the module's AndroidTest.xml options (written by ctsplan.py):
  #   @apk:NAME helper APK installed before the package and removed after; @push:PATH=FILE file of the APK directory as the shell's PATH
  #   @feature:NAME, @nofeature:NAME  runs only with (without) the feature;  @e:KEY=VALUE instrumentation argument;  @OPTION: am instrument --OPTION
  # No class: the whole package ("*", "*:SECONDS").
  p=${runner%%/*}; helpers=(); eargs=(); flags=(); cls=(); why=
  for t in $tests; do case $t in
    @apk:*) helpers+=(${t#@apk:});;
    @push:*) t=${t#@push:}; d=${t%%=*}; d=$AHL_HOME/shell${d#/data}; mkdir -p $(dirname $d); cp -r $CTS/${t#*=} $d;;
    @feature:*) [ -n "$why" ] || [ "$(< /dev/null timeout 20 $CLI shell cmd package has-feature ${t#@feature:} 2> /dev/null)" = true ] || why="no-feature:${t#@feature:}";;
    @nofeature:*) [ -n "$why" ] || [ "$(< /dev/null timeout 20 $CLI shell cmd package has-feature ${t#@nofeature:} 2> /dev/null)" != true ] || why="feature:${t#@nofeature:}";;
    @e:*) t=${t#@e:}; eargs+=(-e "${t%%=*}" "${t#*=}");;
    @*) flags+=(--${t#@});;
    *) cls+=($t);; esac; done
  [ ${#cls[@]} -gt 0 ] || cls=('*')
  # as tradefed's module controller: not on this device, nothing of the package runs
  [ -z "$why" ] || { echo "skip $p module:$why" >> $O/results.txt; : > $O/done/$key; continue; }
  # what is installed before the package's helpers: afterwards everything beyond that goes (tradefed's cleanup-apks)
  pkgs() { < /dev/null timeout 30 $CLI shell cmd package list packages 2> /dev/null | sed -n 's/^package://p' | sort; }
  before=; [ ${#helpers[@]} = 0 ] || before=$(pkgs)
  ok=1; for a in "${helpers[@]}"; do install $a || { echo "FAIL $p install:$a" >> $O/results.txt; ok=; }; done
  [ -n "$ok" ] && install $apk || { echo "FAIL $p install" >> $O/results.txt; : > $O/done/$key
    [ -z "$before" ] || for h in $(comm -13 <(echo "$before") <(pkgs)); do $CLI uninstall $h > /dev/null 2>&1; done; continue; }
  # the window bar "from the system" (A3): no app header over the test's window, as the CTS reads window pixels at fixed places
  < /dev/null timeout 10 $CLI shell config put $p bar system > /dev/null 2>&1
  # "all files access" (MANAGE_EXTERNAL_STORAGE) for modules that declare it, as the user allows it in the settings
  < /dev/null timeout 10 $CLI shell cmd appops set $p MANAGE_EXTERNAL_STORAGE allow > /dev/null 2>&1
  # The package's media files (pushed to /sdcard/test by MediaPreparer; build --cts fetches them): an app sees only its own shared-storage directories, so they go there and the tests get the place via the CTS media-path argument
  for d in ${AHL_CTS_MEDIA:+$AHL_CTS_MEDIA/$apk-*/}; do [ -d $d ] || continue
    m=$AHL_HOME/storage/0/Android/data/$p/files/test; mkdir -p $m && cp -r --reflink=auto $d $m/
    eargs+=(-e media-path /storage/emulated/0/Android/data/$p/files/test/$(basename $d)); done
  while IFS= read -r c; do [ -z "$c" ] || adbsh $c > $O/$apk-setup.txt 2>&1; done <<< "${SETUP[$apk]}"
  n=0
  for t in "${cls[@]}"; do n=$((n + 1)); f=$O/$apk-$key-$n.txt
    # CLASS:SECONDS: a class that takes longer than LIMIT as a whole (data/cts.txt)
    lim=${LIMIT:-600}; [ "${t##*:}" != "$t" ] && { lim=${t##*:}; t=${t%:*}; }
    # a crash ends a run: the rest runs again without what has been, named in a file of the package's own shared-storage directory (the runner's notTestFile; no command-line limit); CTS_RESUME first takes the results of the ended attempts
    nt=$AHL_HOME/storage/0/Android/data/$p/files; mkdir -p $nt; again=0; skip=
    for g in $f.[0-9]*; do [[ $g =~ \.[0-9]+$ ]] && [ -e $g ] || continue; again=$(( again + 1 ))
      [ -e $g.state ] || python3 -I $CTSD/ctsresult.py $p $g $O/results.txt > $g.state; skip=1; done
    while [ $again -lt ${CTS_ATTEMPTS:-25} ]; do again=$(( again + 1 ))
      sel=(); [ "$t" = '*' ] || sel=(-e class "$t")
      if [ -n "$skip" ]; then awk -v p=$p '$2 == p && $3 ~ /#/ { print $3 }' $O/results.txt | sed 's/\[.*//' | sort -u > $nt/cts-done.txt
        sel+=(-e notTestFile /storage/emulated/0/Android/data/$p/files/cts-done.txt); fi
      instrument $f.$again $lim $p "${flags[@]}" "${sel[@]}" "${eargs[@]}" $runner
      # the command met the broker as it ended (nothing came): again
      [ -s $f.$again ] || instrument $f.$again $lim $p "${flags[@]}" "${sel[@]}" "${eargs[@]}" $runner
      cp $AHL_HOME/log/broker.log $f.$again.broker 2>/dev/null   # the next command may start another broker
      # the world ended before this attempt (in the test before: that one counts as crashed): the next one, the rest in it
      if grep -q 'the Android services \(ended unexpectedly\|did not start\)' $f.$again; then
        echo "cts: the world ended, the next one starts ($p)" >&3; echo world > $f.$again.state; $CLI stop > /dev/null 2>&1; skip=1; continue; fi
      cp $AHL_HOME/log/shell-instrument.log $f.$again.shell 2>/dev/null   # the shell commands of the test (UiAutomation)
      python3 -I $CTSD/ctsresult.py $p $f.$again $O/results.txt > $f.$again.state; grep -q crashed $f.$again.state || break
      skip=1
    done
  done
  # a test network that could not be made: every later test on one fails for this reason only, the stage ends
  [ -z "$AHL_TEST_TAPS" ] || NOTAP=$(grep -hs -B12 'TestNetworkManager\.create' $O/$apk-$key-*.txt.*[0-9] | sed -n 's/^INSTRUMENTATION_STATUS: stack=//p' | head -1)
  while IFS= read -r c; do [ -z "$c" ] || adbsh $c >> $O/$apk-setup.txt 2>&1; done <<< "${TEARDOWN[$apk]}"
  $CLI uninstall $p > /dev/null 2>&1
  [ -z "$before" ] || for h in $(comm -13 <(echo "$before") <(pkgs)); do $CLI uninstall $h > /dev/null 2>&1; done
  [ -z "$NOTAP" ] || break
  : > $O/done/$key
done
$CLI stop > /dev/null 2>&1
kill $DEV
if [ -n "$NOTAP" ]; then echo "cts: no test network, the stage ended in $p: $NOTAP"; false
else python3 -I $CTSD/ctsresult.py compare $O/results.txt $CTSD/../../data/cts-exceptions.txt; fi
