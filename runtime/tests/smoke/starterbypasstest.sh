# Smoke test "starterbypass" (sourced by pkg.sh): an app giving its own installer session the low-target-SDK bypass flag does not get it. The check reads the removed broker's line.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st S=io.github.jimbambuli.ahl.settings B=$T/broker BL=$AHL_HOME.outside/log/broker.log L=$APPSLOG/io.github.jimbambuli.ahl.st.log SL=$APPSLOG/io.github.jimbambuli.ahl.settings.log
rc() { "$@" > $O/last.txt 2>&1 < /dev/null; echo $?; }
new() { wc -l < $1 2> /dev/null || echo 0; }
since() { tail -n +$(($2 + 1)) $1 2> /dev/null; }
swait() { for i in $(seq $(($4 * 10))); do since $1 $2 | grep -qaE "$3" && return 0; sleep 0.1; done; echo "timeout: $3"; return 1; }
$CLI $B/st.apk > $O/install.txt 2>&1; swait $L 0 "ST create" 20
# --- an installer without INSTALL_PACKAGES (its sessions: startertest.sh)
D=$APPS/$P/ce/files; mkdir -p $D
cp $B/st_old.apk $D/
n=$(new $L); BN=$(new $BL); $CLI $P -- --es cmd install --es apk st_old.apk --ez bypass true > /dev/null
chk "an app cannot give itself the bypass of the low target SDK block" 'swait $BL $BN "io.github.jimbambuli.ahl.st uid [0-9]+ may not bypass the low target SDK block: dropped" 20 && swait $L $n "ST session (3|7) " 20 && ! $CLI list | grep -q io.github.jimbambuli.ahl.stold'
cat $O/summary.txt
[ $ok = 0 ]
