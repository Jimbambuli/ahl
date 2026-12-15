# campid.sh: the pids of cameraserver's clients (AHL 8.3 §5), sourced by tests/smoke/cam.sh and by the Flatpak case camera
# (flatpak/devcase-in.sh the steps, flatpak/devcase.sh the checks). cameraserver runs in a pid namespace of its own; the
# broker gives it each caller's pid as the system sees it (aosp/vendor/ahl/rpc/RpcLoader.cpp forwardedPid), the one
# ActivityManagerService has for the process. Read from cameraserver's own event log (dumpsys media.camera) and from
# ActivityManagerService (dumpsys activity processes), with the apps camtest and camtest2 (the same code, another uid):
#  - a client's pid in cameraserver is ActivityManagerService's pid of its process, not the app's own (Process.myPid(), a
#    number of the app's pid namespace);
#  - AOSP's rule between two clients, by their processes' priorities: camtest holds the back camera, camtest2 starts in
#    front of it and opens the front camera (the same camera of the desktop: conflicting devices); the app in front gets
#    its camera, the holder hears of the changed priorities (onCameraAccessPrioritiesChanged) and is evicted;
#  - an app that names another process' pid as its own (camtest, mode spoof: the AttributionSource its CameraManager sends
#    names camtest2's pid) is to cameraserver the process it is.
# campid_steps OUT: in a world with a camera, camtest and camtest2 installed with the permission CAMERA; needs B (the
#   broker directory) and sh (the shell's cmd). Files OUT/campid-*.
# campid_checks OUT: the checks (chk) on those files and OUT/campid-app.txt, the two apps' log lines "CAM ...".
CP=io.github.jimbambuli.ahl.camtest; CP2=${CP}2
cpd() { timeout 60 bash $B/box.sh am cmd dumpsys "$@" 2> /dev/null; }
cp_pid() { cpd activity processes | sed -n "s/.*ProcessRecord{[0-9a-f]* \([0-9]*\):$1\/.*/\1/p" | head -1; }   # PACKAGE: its main process' pid
cp_count() { cpd media.camera | grep -c "$1"; }   # cameraserver's events with TEXT
cp_more() { local i; for i in $(seq $(( $3 * 2 ))); do [ "$(cp_count "$1")" -gt $2 ] && return 0; sleep 0.5; done; return 1; }   # TEXT N S: more than N of them within S s
campid_steps() {
  local o=$1 n
  sh activity force-stop $CP > $o/campid-start.txt 2>&1; sh activity force-stop $CP2 >> $o/campid-start.txt 2>&1
  n=$(cp_count "CONNECT device 0 client for package $CP ")
  sh activity start-activity -W -n $CP/.Main --es mode gone >> $o/campid-start.txt 2>&1
  cp_more "CONNECT device 0 client for package $CP " $n 20; sleep 2   # its stream runs
  cp_pid $CP > $o/campid-a.pid
  n=$(cp_count "CONNECT device 1 client for package $CP2 ")
  sh activity start-activity -W -n $CP2/$CP.Main --es mode gone --es camera 1 >> $o/campid-start.txt 2>&1
  cp_more "CONNECT device 1 client for package $CP2 " $n 20; sleep 2
  cp_pid $CP2 > $o/campid-b.pid
  cpd media.camera > $o/campid-side.txt
  # camtest anew, in front of camtest2, which holds the front camera: it opens that camera under camtest2's pid
  sh settings put global hidden_api_policy 1 >> $o/campid-start.txt 2>&1   # as for AOSP's tests: the app reaches CameraManager's hidden constructor
  sh activity force-stop $CP >> $o/campid-start.txt 2>&1
  n=$(cp_count "CONNECT device 1 client for package $CP ")
  sh activity start-activity -W -n $CP/.Main --es mode spoof --es camera 1 --es pid "$(cat $o/campid-b.pid)" >> $o/campid-start.txt 2>&1
  cp_more "CONNECT device 1 client for package $CP " $n 20
  cp_pid $CP > $o/campid-s.pid
  cpd media.camera > $o/campid-spoof.txt
  sh settings delete global hidden_api_policy >> $o/campid-start.txt 2>&1
  sleep 4   # the app's own lines of the run
  sh activity force-stop $CP >> $o/campid-start.txt 2>&1; sh activity force-stop $CP2 >> $o/campid-start.txt 2>&1
}
campid_checks() {
  local o=$1 a b s
  a=$(cat $o/campid-a.pid 2> /dev/null); b=$(cat $o/campid-b.pid 2> /dev/null); s=$(cat $o/campid-s.pid 2> /dev/null)
  chk "cameraserver has each client by the pid the system has for its process (ActivityManagerService's: camtest ${a:-none}, camtest2 ${b:-none}), not by the app's own pid of its pid namespace" "[ -n '$a' ] && [ -n '$b' ] && [ '$a' != '$b' ] && grep -q 'CONNECT device 0 client for package $CP (PID $a)' $o/campid-side.txt && grep -q 'CONNECT device 1 client for package $CP2 (PID $b)' $o/campid-side.txt && grep -q 'CAM own pid [0-9]* of $CP\$' $o/campid-app.txt && ! grep -q 'CAM own pid $a of $CP\$' $o/campid-app.txt"
  chk "two apps on the camera's two sides: the app in front has the higher priority (AOSP's rule by its clients' processes) and gets its camera, the holder behind it is told that the priorities changed and is evicted" "grep -q 'EVICT device 0 client held by package $CP (PID $a,' $o/campid-side.txt && grep -q 'CAM priorities changed' $o/campid-app.txt && grep -q 'CAM held disconnected' $o/campid-app.txt"
  chk "an app that names another process' pid as its own (camtest2's, $b) is to cameraserver the process it is (${s:-none})" "[ -n '$s' ] && [ '$s' != '$b' ] && grep -q 'CAM spoof named pid $b: opened 1' $o/campid-app.txt && grep -q 'CONNECT device 1 client for package $CP (PID $s)' $o/campid-spoof.txt && ! grep -q 'package $CP (PID $b[,)]' $o/campid-spoof.txt"
}
