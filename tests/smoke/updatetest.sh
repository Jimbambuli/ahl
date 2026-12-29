# Smoke test "update" (sourced by pkg.sh, AHL_TEST_CLI: the AppImage): AHL's update as a user has it, from AHL Settings. AHL_UPDATE_DIR: new.AppImage (another build, signed with the same key)
# foreign.AppImage (with another key) and older.AppImage (the same key, an older version), each with its .zsync; all look at http://127.0.0.1:8099/ahl.AppImage.zsync, where this serves them. The file, the signatures and what can go wrong: tests/updates.sh. The screen has room for two windows side by side (parts/update.part)
P=io.github.jimbambuli.ahl.settings Q=io.github.jimbambuli.ahl.hello B=$T/broker K=$AHL_HOME ok=0; : > $O/summary.txt; : > $O/steps.txt; : > $O/drive.txt
mkdir -p $O/app $O/www; cp --reflink=auto $CLI $O/app/ahl.AppImage; A=$O/app/ahl.AppImage CLI=$O/app/ahl.AppImage; V1=$($A --version) V2=$($AHL_UPDATE_DIR/new.AppImage --version); ln -sfn $A $K.AppImage   # (--version sets the link, too)
serve() { cp --reflink=auto $AHL_UPDATE_DIR/$1.AppImage $O/www/ahl.AppImage; cp $AHL_UPDATE_DIR/$1.AppImage.zsync $O/www/ahl.AppImage.zsync; }
rate() { [ -z "$WEB" ] || { kill $WEB; wait $WEB; } 2> /dev/null; python3 -I $B/updates-server.py $O/www $O/web.txt $1 & WEB=$!; }
sh() { timeout 120 $K.AppImage shell cmd "$@"; }; dumpsys() { timeout 60 $K.AppImage shell dumpsys "$@"; }
views() { sh window dump-visible-window-views > $O/views.zip 2>/dev/null; python3 -I $B/viewdump.py $O/views.zip "${1:-.}"; }
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
. $B/settingsdrive.sh
until_() { local i; for i in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; }
state() { sed -n "s/^$1 //p" $K.outside/updates 2> /dev/null; }
same() { cmp -s "$1" "$2"; }
page() { open_page updates && waitview update_state 10; }
serve new; rate
$A --size 1200x740 $P > $O/start.txt 2>&1 < /dev/null; waitview shown_first_steps 30; sleep 2; shot first
chk "First steps asks whether AHL may look for updates; nothing was asked before" "seen first_updates_yes && seen first_updates_no && [ ! -s $O/web.txt ]"
taprow first_updates_yes; until_ 30 '[ "$(state state)" = found ]'; sleep 1; shot answered
chk "Yes: once a week, and the first look finds the new version ($(state state))" "grep -qx '$P updates weekly' $K/broker/system/app-config && [ \"$(state state)\" = found ]"
taprow first_done; sleep 1; page; sleep 1; shot found; texts; cp $O/texts.txt $O/texts-found.txt
chk "the page Updates offers it" "seen update_go && seen update_often"
taprow update_often; sleep 1; shot often; tap_() { v=$(views . | python3 -I $B/viewdump.py --pick $1) && sh input tap $v; }; tap_ android:id/button2 || tap_ id/button2; sleep 1
$K.AppImage --install $B/hello.apk > $O/install.txt 2>&1; $K.AppImage $Q > /dev/null 2>&1; sleep 2; W0=$(cat $K.outside/version | sha256sum); pid=$(pgrep -f "ahl.D broker $K" | head -1)
serve foreign; waitview update_go 10; taprow update_go; until_ 120 '[[ "$(state state)" = failed ]]'; sleep 1; shot foreign
chk "one signed with another key is refused, and said ($(state why); $(txt update_state | head -1))" "[ \"$(state why)\" = signature ] && same $A $AHL_TEST_CLI && [ \"\$(ls -A $O/app)\" = ahl.AppImage ]"
serve older; : > $O/web.txt; taprow update_go; until_ 5 '[ "$(state state)" = loading ]'; until_ 120 '[[ "$(state state)" = failed ]]'; sleep 1; shot older
chk "an older AHL with the right signature is refused, and said ($(state why); $(txt update_state | head -1))" "[ \"$(state why)\" = older ] && same $A $AHL_TEST_CLI && [ \"\$(ls -A $O/app)\" = ahl.AppImage ]"
serve new; rate 40000; : > $O/web.txt; taprow update_go; until_ 60 '[ "$(state state)" = loading ] && [ "$(state loaded)" -gt 0 ] 2> /dev/null'; sleep 1; shot loading
chk "it shows how far it is ($(state loaded) of $(state size) bytes)" "[ \"$(state size)\" -gt 0 ] && [ -n \"\$(txt update_amount)\" ]"
taprow update_go; until_ 10 '[ "$(state state)" = found ]'; chk "cancelled: AHL's file is as it was" "[ \"$(state state)\" = found ] && same $A $AHL_TEST_CLI && [ \"\$(ls -A $O/app)\" = ahl.AppImage ]"
rate; : > $O/web.txt; sleep 1; taprow update_go; until_ 120 '[ "$(state state)" = ready ]'; sleep 1; shot ready
S=$(awk '$1 == "GET" && $2 == "ahl.AppImage" {n += $5} END {print n + 0}' $O/web.txt)
chk "loaded: $S of $(stat -c %s $A) bytes; the new file in place, the old one beside it" "[ \"$(state state)\" = ready ] && same $A $AHL_UPDATE_DIR/new.AppImage && same $O/app/ahl-old.AppImage $AHL_TEST_CLI"
chk "the world goes on, its app too" "[ \"\$(pgrep -f 'ahl.D broker $K' | head -1)\" = $pid ] && dumpsys activity processes | grep -q $Q && [ \"\$(sha256sum < $K.outside/version)\" = \"$W0\" ]"
sh activity force-stop $Q; $K.AppImage $Q > $O/again.txt 2>&1; chk "... and starts apps anew from the old file" "until_ 20 'dumpsys activity activities | grep ResumedActivity | grep -q $Q'"
$K.AppImage stop > /dev/null 2>&1; $K.AppImage > $O/start2.txt 2>&1 < /dev/null; waitview page_apps 30
chk "the next start is the new version ($V1 -> $V2)" "[ \"\$($K.AppImage --version)\" = \"$V2\" ] && [ \"$V1\" != \"$V2\" ] && $K.AppImage list | grep -q $Q"
page; taprow update_go; until_ 60 '[ "$(state state)" = current ]'; sleep 1; shot current; chk "which is the newest ($(txt update_state | head -1))" "[ \"$(state state)\" = current ]"
$K.AppImage stop > /dev/null 2>&1; $O/app/ahl-old.AppImage > $O/start3.txt 2>&1 < /dev/null; waitview page_apps 30
chk "back: the old file started, with the apps" "[ \"\$($K.AppImage --version)\" = \"$V1\" ] && $K.AppImage list | grep -q $Q"
kill $WEB; wait $WEB 2> /dev/null; WEB=; page; taprow update_go; until_ 60 '[ "$(state state)" = failed ]'; sleep 1; shot nonet; chk "no server: said ($(state why))" "[ \"$(state why)\" = net ]"
CLI=$K.AppImage; cat $O/summary.txt; [ $ok = 0 ]
