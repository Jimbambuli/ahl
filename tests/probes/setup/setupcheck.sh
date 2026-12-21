# setupcheck.sh: «Get apps (Aurora Store)» and «Set up microG» of the real starter app on the device world, what
# tests/probes/setup/setup.sh (natively) and flatpak/devcase.sh's cases setup and setupneg (in the Flatpak) do alike. A
# probe, no smoke part: the starter app downloads from gitlab.com (Aurora Store) and microg.org, Aurora Store from Google Play.
# Sourced; the caller gives
#   sh SERVICE ARGS...  the shell's cmd in the world;  dsys ARGS...  its dumpsys;  cli ARGS...  ahl
#   chk TEXT TEST  a check into OUTDIR/summary.txt;  O  OUTDIR;  VD  viewdump.py;  A  the directory of gmstest.apk
#   alog PACKAGE  prints that app's log;  sshot NAME  a screenshot of the test's desktop (OUTDIR/shot-NAME.png)
#   SDATA  the starter app's data directory (its cache/setup-* is there while a setup runs);  BLOG  the broker's log
#   GAPP, GPKG  an app built with Google Play Services (its APK, its package), or empty
#   SETUP_AURORA_UI  1: also Aurora Store's own pages, an anonymous session, a search and an install through PackageInstaller's question
#               (taps at the places of one version of it, Google Play's answer: a probe of third parties, off by default)
# setup_steps, setup_neg_steps: in the running world;  setup_checks, setup_neg_checks: after it
# The views of the starter app and of AOSP's dialogs are named by their ids (WindowManager's view dump). Aurora Store's
# are Compose's and have none: its buttons are tapped at their places in its window of 412x732 (version 4.8.4), and
# what it shows next is waited for where the world tells (a window, a package), else for a fixed time.
ST=io.github.jimbambuli.ahl.settings AU=com.aurora.store GMS=com.google.android.gms VEN=com.android.vending
GT=io.github.jimbambuli.ahl.gmstest FOSS=org.fossify.math FAKE=android.permission.FAKE_PACKAGE_SIGNATURE
GOOGLE=f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83   # the certificate microG asks to be reported with
sv() { sh window dump-visible-window-views > $O/views.zip 2>/dev/null; python3 -I $VD $O/views.zip "${1:-.}" 2>> $O/drive.txt; }
stap() {   # SELECTOR [WINDOW-REGEX]: a tap in the middle of the view, waited for up to 10 s
  local v i; for i in $(seq 50); do v=$(sv "${2:-.}" | python3 -I $VD --pick "$1") && break; sleep 0.2; done
  [ -n "$v" ] || { echo "tap $1: no such view" >> $O/drive.txt; return 1; }
  echo "tap $1 at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1
}
swinpos() { dsys window windows | awk -v p="$1/" 'index($0, "Window #") {f = index($0, p) > 0} f && match($0, / frame=\[-?[0-9]+,-?[0-9]+\]/) {s = substr($0, RSTART + 8, RLENGTH - 9); sub(",", " ", s); print s; exit}'; }
swtap() { local p; p=$(swinpos $1); [ -n "$p" ] || { echo "tap in $1: no window" >> $O/drive.txt; return 1; }   # PACKAGE X Y: a tap at that place in its window
  set -- $p $2 $3; echo "tap in window at $1,$2: $3 $4" >> $O/drive.txt; sh input tap $(( $1 + $3 )) $(( $2 + $4 )) >> $O/drive.txt 2>&1; }
third() { sh package list packages -3 2> /dev/null | sed 's/^package://' | sort | tr '\n' ' '; }
has() { sh package list packages -3 2> /dev/null | grep -qx "package:$1"; }
waitpkg() { local i; for i in $(seq $(( $2 * 2 ))); do has $1 && return 0; sleep 0.5; done; echo "timeout: package $1" >> $O/drive.txt; return 1; }
waitwin() { local i; for i in $(seq $(( $3 * 2 ))); do sv "$1" | grep -q "$2" && return 0; sleep 0.5; done; echo "timeout: window $1 view $2" >> $O/drive.txt; return 1; }   # WINDOW-REGEX VIEW-REGEX S
# the starter's setup has ended: its directory of downloads (cache/setup-*) was there and is gone, or never came within 10 s
setup_end() { local i seen=; for i in $(seq $(( $1 * 2 ))); do if ls -d $SDATA/cache/setup-* > /dev/null 2>&1; then seen=1; elif [ -n "$seen" ] || [ $i -gt 20 ]; then return 0; fi; sleep 0.5; done
  echo "timeout: setup still running" >> $O/drive.txt; return 1; }
# aurora|microg: the setup's question, from the page of AHL Settings that has it (Apps: «Get apps», Google services: «Set up
# microG»); in a narrow window a page lies over the list of pages: Back first
covered() { sv "$ST/" | awk '$3 == "id/page_pane" {p = $4} $3 == "id/list_pane" {l = $4} END {exit !(p != "" && l != "" && p <= l + 8)}'; }
setupq() { local i; for i in 1 2 3 4 5; do covered || break; sh input keyevent 4 >> $O/drive.txt 2>&1; sleep 1.5; done   # the list is there again before its row is tapped (the covered views stay in the dump)
  case $1 in aurora) stap id/page_apps "$ST/" && sleep 1 && stap id/get_apps "$ST/";; microg) stap id/page_google "$ST/" && sleep 1 && stap id/microg_setup "$ST/";; esac
  waitwin "$ST/" id/alertTitle 10; }

setup_steps() {
  local i v
  sh package list packages > $O/packages-before.txt 2>&1; third > $O/third-before.txt
  waitwin "$ST/" id/page_apps 60
  # «Get apps (Aurora Store)»: the question, yes
  setupq aurora; sshot aurora-question; stap id/button1 "$ST/"; waitpkg $AU 180; setup_end 60
  sh package dump $AU > $O/package-aurora.txt 2>&1; sshot aurora-installed; third > $O/third-aurora.txt
  # «Set up microG…»: the question, yes; both packages, the companion first
  setupq microg; sshot microg-question; stap id/button1 "$ST/"; waitpkg $VEN 120; waitpkg $GMS 300; setup_end 60; third > $O/third-button.txt
  # ahl --setup-microg: what is missing, here the companion again
  sh package uninstall $VEN > $O/uninstall-vending.txt 2>&1; third > $O/third-uninstalled.txt
  cli --setup-microg > $O/cli-setup-microg.txt 2>&1; echo "rc $?" >> $O/cli-setup-microg.txt
  waitpkg $VEN 120; setup_end 60; third > $O/third-cli.txt
  sh package dump $GMS > $O/package-gms.txt 2>&1; sh package dump $VEN > $O/package-vending.txt 2>&1
  # microG's self-test: what an app with Play Services asks it for (gmstest, installed after microG), its self-check page
  sh package install -S $(stat -c %s $A/gmstest.apk) < $A/gmstest.apk > $O/install-gmstest.txt 2>&1
  for v in ACCESS_COARSE_LOCATION ACCESS_FINE_LOCATION; do sh package grant $GT android.permission.$v; done >> $O/drive.txt 2>&1   # the user's yes
  sh activity start-activity -W -n $GT/.Main > $O/start-gmstest.txt 2>&1
  for i in $(seq 600); do alog $GT | grep -q 'GT done microg' && break; sleep 0.2; done
  alog $GT | sed -n 's/^.* GT /GT /p' > $O/gt.txt; sh activity force-stop $GT >> $O/drive.txt 2>&1
  sh activity start-activity -W -n $GMS/org.microg.gms.ui.SettingsActivity > $O/start-settings.txt 2>&1
  for i in $(seq 50); do v=$(sv "$GMS/" | awk '$3 ~ /id\/title$/ { print int($4 + $6 / 2), int($5 + $7 / 2); exit }'); [ -n "$v" ] && break; sleep 0.2; done   # its first entry: the self-check
  echo "tap self-check at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1
  for i in $(seq 50); do sv "$GMS/" | grep -q 'id/self_check_result' && break; sleep 0.2; done; sleep 2
  sh window dump-visible-window-views > $O/views-selfcheck.zip 2> /dev/null
  python3 -I $VD --prop checked $O/views-selfcheck.zip "$GMS/" | grep 'id/self_check_result' > $O/selfcheck.txt
  sshot selfcheck; sh activity force-stop $GMS >> $O/drive.txt 2>&1
  # an app built with Google Play Services (Firebase): installed after microG, started; microG's log names its request
  if [ -n "$GAPP" ]; then
    sh package install -S $(stat -c %s $GAPP) < $GAPP > $O/install-gapp.txt 2>&1
    cli $GPKG > $O/start-gapp.txt 2>&1
    for i in $(seq 120); do alog $GMS | grep -aq "package=$GPKG\|$GPKG" && break; sleep 0.5; done; sleep 3
    alog $GMS | grep -a "$GPKG" | head -20 > $O/gapp-gms.txt; alog $GPKG | grep -ai 'firebase\|GoogleApi\|GooglePlayServices\|FATAL EXCEPTION' | head -30 > $O/gapp-log.txt
    sshot gapp
  fi
  # SETUP_AURORA_UI=1 only: Aurora Store's own pages and session, taps at the places of one version of it (4.8.4) and an answer of Google Play
  # that is not the world's (it refuses an anonymous session at times): a probe of third parties, not of AHL
  if [ -n "$SETUP_AURORA_UI" ]; then
  # Aurora Store (last): its first pages (welcome; the permissions «install unknown apps» and «all files access», each a page of
  # the system's settings in its task with one switch), the anonymous session, a search, the first result, Install,
  # then PackageInstaller's question (an installer without INSTALL_PACKAGES)
  cli $AU > $O/start-aurora.txt 2>&1; waitwin "$AU/" . 60; sleep 6
  swinpos $AU > $O/aurora-window.txt; sv "$AU/" | awk '$2 ~ /DecorView/ {print $6, $7}' >> $O/aurora-window.txt
  swtap $AU 305 696; sleep 3                                                   # Next
  swtap $AU 346 268; sleep 3; swtap $AU 354 316; sleep 1; swtap $AU 44 76; sleep 2   # install unknown apps: Allow, the switch, back
  swtap $AU 346 328; sleep 3; swtap $AU 354 316; sleep 1; swtap $AU 44 76; sleep 2   # all files access: the same
  sh appops get $AU REQUEST_INSTALL_PACKAGES > $O/aurora-appops.txt 2>&1
  swtap $AU 305 696; sleep 5                                                   # Finish
  swtap $AU 206 564; sleep 15; sshot aurora-anonymous                          # Anonymous
  swtap $AU 367 608; sleep 2; sh input text "fossify%scalculator" >> $O/drive.txt 2>&1; sleep 1; sh input keyevent 66 >> $O/drive.txt 2>&1; sleep 8
  sshot aurora-search; swtap $AU 179 204; sleep 6; sshot aurora-app            # the first result
  # Install; Google Play refuses an anonymous session at times («server busy», a sheet with OK): then once more, 3 times at most
  for i in 1 2 3; do swtap $AU 306 244; echo "install: try $i" >> $O/aurora-tries.txt
    waitwin "com.android.packageinstaller/" id/button1 60 && break; sshot aurora-refused-$i; swtap $AU 378 704; sleep 20; done
  sshot aurora-question-install; stap id/button1 "com.android.packageinstaller/"; waitpkg $FOSS 60
  sh package dump $FOSS > $O/package-foss.txt 2>&1; alog $AU | grep -a 'AuthWorker\|DownloadWorker' | tail -20 > $O/aurora-log.txt
  sshot aurora-end; sh activity force-stop $AU >> $O/drive.txt 2>&1; sleep 1
  fi
  grep -a "installed .* by \|uninstall " $BLOG > $O/broker-packages.txt 2> /dev/null
  grep -a 'desktop tasks: task [0-9]* .*started' $BLOG > $O/broker-tasks.txt 2> /dev/null
  third > $O/third-end.txt; alog $ST | grep -a 'FATAL EXCEPTION' > $O/starter-fatal.txt
}

setup_checks() {
  cat $O/third-*.txt 2> /dev/null
  chk "before: no package of the user, nothing of Aurora Store, microG or Google in the world" "[ ! -s $O/third-before.txt ] && grep -q '^package:$ST\$' $O/packages-before.txt && ! grep -qi 'aurora\|com.google.android.gms\|com.android.vending\|microg' $O/packages-before.txt"
  chk "«Get apps (Aurora Store)»: installed by the starter app after its check of the download" "grep -q '$AU' $O/third-aurora.txt && grep -q 'installed $AU uid .* by $ST' $O/broker-packages.txt && grep -q 'installerPackageName=$ST' $O/package-aurora.txt"
  [ -z "$SETUP_AURORA_UI" ] || chk "Aurora Store: «install unknown apps» allowed on the system's page it opens" "grep -q 'REQUEST_INSTALL_PACKAGES: allow' $O/aurora-appops.txt"
  [ -z "$SETUP_AURORA_UI" ] || chk "Aurora Store: an anonymous session, a search, the first result installed after PackageInstaller's question, try $(grep -c . $O/aurora-tries.txt 2> /dev/null) ($(sed -n 's/^ *versionName=//p' $O/package-foss.txt | head -1))" "grep -q 'installed $FOSS uid .* by $AU' $O/broker-packages.txt && grep -q 'installerPackageName=$AU' $O/package-foss.txt && grep -q 'AuthWorker' $O/aurora-log.txt"
  [ -z "$SETUP_AURORA_UI" ] || chk "... PackageInstaller's question is the user's start: its task keeps the focus Aurora Store's start gave it" "grep -q '(com.android.packageinstaller) started by uid' $O/broker-tasks.txt && ! awk '/\\(com.android.packageinstaller\\) started by uid/ {t[\$5] = 1} / started without the user/ && t[\$5] {bad = 1} END {exit !bad}' $O/broker-tasks.txt"
  chk "«Set up microG…»: the companion, then GmsCore, installed by the starter app" "grep -q '$VEN.*$GMS' $O/third-button.txt && [ \$(grep -c 'installed \\($VEN\\|$GMS\\) uid .* by $ST' $O/broker-packages.txt) -ge 2 ] && sed -n '/installed $VEN /,\$p' $O/broker-packages.txt | grep -q 'installed $GMS '"
  chk "ahl --setup-microg: rc 0, installs what is missing (the companion, uninstalled before), nothing else again" "grep -q '^Success' $O/uninstall-vending.txt && ! grep -q '$VEN' $O/third-uninstalled.txt && grep -q '^rc 0' $O/cli-setup-microg.txt && grep -q '$VEN' $O/third-cli.txt && [ \$(grep -c 'installed $VEN uid .* by $ST' $O/broker-packages.txt) = 2 ] && [ \$(grep -c 'installed $GMS uid ' $O/broker-packages.txt) = 1 ]"
  chk "microG holds the spoofing permission, both packages" "grep -q '$FAKE: granted=true' $O/package-gms.txt && grep -q '$FAKE: granted=true' $O/package-vending.txt"
  chk "... and is reported with Google's certificate, the package manager's own answer stays microG's" "[ \$(grep -c ' signature $GOOGLE signingInfo $GOOGLE spoofing GRANTED hasSigningCertificate google false microg true\$' $O/gt.txt) = 2 ]"
  chk "... the test app beside it gets nothing" "grep -q '^GT package $GT .* spoofing DENIED ' $O/gt.txt && grep -qx 'GT checkSelfPermission($FAKE) = DENIED' $O/gt.txt"
  chk "microG's services: account authenticator, sign-in screen, push registration, licensing, location" "grep -qx 'GT authenticator com.google $GMS' $O/gt.txt && grep -q '^GT addAccount intent $GMS/' $O/gt.txt && grep -q '^GT register service $GMS/' $O/gt.txt && grep -q '^GT register answer ' $O/gt.txt && ! grep -q '^GT register answer none' $O/gt.txt && grep -q '^GT licensing connected $VEN/' $O/gt.txt && grep -q '^GT location service connected $GMS/' $O/gt.txt"
  chk "the system's network location provider is AHL Settings' (decision F-R26), not microG" "grep -q '^GT location providers .* network true\$' $O/gt.txt"
  chk "microG's self-check page: signature spoofing and the installed packages ticked, the first 5 of its $(grep -c . $O/selfcheck.txt) boxes" "[ \"\$(head -5 $O/selfcheck.txt | awk '{print \$4}' | tr '\n' ' ')\" = 'True True True True True ' ]"
  [ -z "$GPKG" ] || chk "an app built with Google Play Services ($GPKG) reaches GmsCore: $(head -1 $O/gapp-gms.txt | sed 's/^.* [VDIWE] //' | cut -c1-90)" "grep -q '^Success' $O/install-gapp.txt && grep -q '$GPKG' $O/gapp-gms.txt && ! grep -q 'FATAL EXCEPTION' $O/gapp-log.txt"
  chk "the starter app did not crash" "[ ! -s $O/starter-fatal.txt ]"
}

# the starter app built with other signers expected (a test variant: the last digit of both certificates' hashes), so the
# real downloads are «signed by someone else»: each setup ends, nothing is installed
setup_neg_steps() {
  sh package list packages > $O/packages-before.txt 2>&1; third > $O/third-before.txt
  waitwin "$ST/" id/page_apps 60
  # screenshots while the setup runs and at its end (the starter's message stays for 2.75 s), then what is installed
  neg() { local i; for i in $(seq 40); do sshot $1-$i; ls -d $SDATA/cache/setup-* > /dev/null 2>&1 || [ $i -lt 3 ] || break; sleep 0.5; done; sshot $1-end
    setup_end 120; echo "$1: $(third)" >> $O/third-neg.txt; }
  setupq aurora; stap id/button1 "$ST/"; neg aurora
  setupq microg; stap id/button1 "$ST/"; neg microg
  cli --setup-microg > $O/cli-setup-microg.txt 2>&1; echo "rc $?" >> $O/cli-setup-microg.txt; neg cli
  alog $ST | grep -a 'FATAL EXCEPTION' > $O/starter-fatal.txt; ls -la $SDATA/cache > $O/starter-cache.txt 2>&1
}
setup_neg_checks() {
  cat $O/third-neg.txt
  chk "wrong signer: nothing installed by «Get apps», by «Set up microG…» or by --setup-microg" "[ \$(grep -c . $O/third-neg.txt) = 3 ] && [ \$(grep -c ': \$' $O/third-neg.txt) = 3 ] && [ ! -s $O/third-before.txt ]"
  chk "... the downloads are gone, the starter app did not crash" "! grep -q 'setup-' $O/starter-cache.txt && [ ! -s $O/starter-fatal.txt ]"
}
