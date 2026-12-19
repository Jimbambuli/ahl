# microgcheck.sh: microG on the device world, what tests/smoke/microg.sh (natively) and flatpak/devcase.sh's case microg (in
# the Flatpak) do alike. Sourced; the caller gives
#   sh SERVICE ARGS...  the shell's cmd in the world;  chk TEXT TEST  a check into OUTDIR/summary.txt
#   O  OUTDIR;  A  the directory of the test apps (gmstest.apk, fakegms.apk);  MG  the directory of microG's two APKs
#   VD  viewdump.py;  mglog  prints the test app's log;  mgshot NAME  a screenshot of the test's desktop (OUTDIR/shot-NAME.png)
# microg_apks: the APKs are the repository's;  microg_steps: in the running world;  microg_checks LOGCAT: after it
P=io.github.jimbambuli.ahl.gmstest GMS=com.google.android.gms VEN=com.android.vending FAKE=android.permission.FAKE_PACKAGE_SIGNATURE
GOOGLE=f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83   # the certificate microG asks to be reported with
MICROG=9bd06727e62796c0130eb6dab39b73157451582cbd138e86c468acc395d14165   # microG's own (the overlay's known signer)
microg_apks() {
  # microG 0.3.18 (microg.org/fdroid/repo, index-v1.json of 14.12.2026)
  cat > $O/apks.sha256 <<SUMS
1094fa60ace2367ac52bd08d1bd4f33fa8144ba930e355121b28234b8ebbf382  com.google.android.gms-252432036.apk
3f1bde2f72bca746fbb53b61a32c2a85fcb026f886ee96d6fe9a05de9a6c6d5b  com.android.vending-84022636.apk
SUMS
  (cd "$MG" && sha256sum -c --quiet $O/apks.sha256) > $O/apks.txt 2>&1
}
gt() { mglog | sed -n 's/^.* GT /GT /p'; }   # the test app's lines; its run without microG ends with "GT done signatures", its full run with "GT done microg"
# what the shell can try to give a package the permission; the answers in OUTDIR/grant-NAME.txt
grants() { local n=$1 p; shift; for p; do sh package grant $p $FAKE; echo "grant $p: rc $?"; sh appops set $p $FAKE allow; echo "appops $p: rc $?"; done > $O/grant-$n.txt 2>&1; }
mginstall() { local a; for a; do sh package install -S $(stat -c %s $a) < $a; done >> $O/mg-install.txt 2>&1; }
mgstart() { local n=$1; shift; sh activity start-activity -W -n "$@" > $O/start-$n.txt 2>&1; }
mgviews() { sh window dump-visible-window-views > $O/views.zip 2>/dev/null; python3 -I $VD $O/views.zip "$GMS/"; }   # the views of microG's windows

microg_steps() {
  local i p m v
  mginstall $A/gmstest.apk $A/fakegms.apk
  grants before $P $GMS
  mgstart before $P/.Main --ez microg false
  for i in $(seq 300); do gt | grep -q 'GT done signatures' && break; sleep 0.1; done
  gt | sed '/GT done signatures/q' > $O/gt-before.txt
  # microG, then the app that uses it: a normal permission microG defines (push, licensing) goes to an app installed after it,
  # not to one that was there before (AOSP: AppIdPermissionPolicy.evaluatePermissionState, INSTALL_REVOKED)
  for p in $GMS $P; do sh package uninstall $p; done > $O/uninstall.txt 2>&1
  mginstall $MG/com.android.vending-84022636.apk $MG/com.google.android.gms-252432036.apk $A/gmstest.apk
  for m in ACCESS_COARSE_LOCATION ACCESS_FINE_LOCATION; do sh package grant $P android.permission.$m; done >> $O/drive.txt 2>&1   # the user's yes
  grants microg $P
  mgstart microg $P/.Main
  for i in $(seq 1500); do gt | grep -q 'GT done microg' && break; sleep 0.1; done
  gt | sed '1,/GT done signatures/d' > $O/gt.txt; grep -q 'GT done microg' $O/gt.txt || gt > $O/gt.txt   # a log begun anew at the app's second installation
  sh package dump $GMS > $O/package-gms.txt 2>&1; sh package dump $VEN > $O/package-vending.txt 2>&1

  # microG's self-check: its settings (the launcher activity), there the entry of the self-check page
  mgstart settings $GMS/org.microg.gms.ui.SettingsActivity
  for i in $(seq 50); do v=$(mgviews | awk '$3 ~ /id\/title$/ { print int($4 + $6 / 2), int($5 + $7 / 2); exit }'); [ -n "$v" ] && break; sleep 0.2; done   # its first entry
  echo "tap self-check at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1
  # its checks in the page's order, each a box (id/self_check_result): signature spoofing (1), GmsCore installed and with the
  # right signature (2, 3), the companion (4, 5); after them what the user sets up (a services framework package, permissions)
  for i in $(seq 50); do mgviews | grep -q 'id/self_check_result' && break; sleep 0.2; done; sleep 2
  sh window dump-visible-window-views > $O/views-selfcheck.zip 2>/dev/null
  python3 -I $VD --prop checked $O/views-selfcheck.zip "$GMS/" | grep 'id/self_check_result' > $O/selfcheck.txt
  mgshot selfcheck
}

microg_checks() {   # LOGCAT: the world's log
  cat $O/gt-before.txt $O/gt.txt
  own() { sed -n "s/^GT package $P version .* signature \([0-9a-f]*\) signingInfo \([0-9a-f]*\) spoofing DENIED .*/\1 \2/p" $1; }
  chk "the test apps are installed, microG's two packages too" "[ \$(grep -c '^Success' $O/mg-install.txt) = 5 ] && [ \$(grep -c '^Success' $O/uninstall.txt) = 2 ]"
  chk "before microG: a package named as GmsCore of another signer is reported with its own certificate, without the permission" \
    "[ -n \"\$(own $O/gt-before.txt)\" ] && grep -qx \"GT package $GMS version 1 signature \$(own $O/gt-before.txt | sed 's/ / signingInfo /') spoofing DENIED hasSigningCertificate google false microg false\" $O/gt-before.txt"
  chk "... the test app, which asks as microG does, too" "[ \"\$(own $O/gt-before.txt)\" != '$GOOGLE $GOOGLE' ] && grep -qx 'GT checkSelfPermission($FAKE) = DENIED' $O/gt-before.txt"
  chk "... no grant by the shell (pm grant) and no app op gives it" "[ \$(grep -c ': rc 0' $O/grant-before.txt) = 0 ] && [ \$(grep -c ': rc' $O/grant-before.txt) = 4 ]"
  chk "microG: GmsCore holds the permission and is reported with Google's certificate (signatures, signingInfo)" \
    "grep -q '^GT package $GMS version 252432036 signature $GOOGLE signingInfo $GOOGLE spoofing GRANTED ' $O/gt.txt && grep -q '$FAKE: granted=true' $O/package-gms.txt"
  chk "... its companion too" "grep -q '^GT package $VEN version 84022636 signature $GOOGLE signingInfo $GOOGLE spoofing GRANTED ' $O/gt.txt && grep -q '$FAKE: granted=true' $O/package-vending.txt"
  chk "... the package manager's own answer stays microG's certificate (hasSigningCertificate)" "[ \$(grep -c 'spoofing GRANTED hasSigningCertificate google false microg true\$' $O/gt.txt) = 2 ]"
  chk "... the test app beside microG still gets nothing, by the shell neither" \
    "[ \"\$(own $O/gt.txt)\" = \"\$(own $O/gt-before.txt)\" ] && [ -n \"\$(own $O/gt.txt)\" ] && grep -qx 'GT checkSelfPermission($FAKE) = DENIED' $O/gt.txt && [ \$(grep -c ': rc 0' $O/grant-microg.txt) = 0 ] && [ \$(grep -c ': rc' $O/grant-microg.txt) = 2 ]"
  chk "account authenticator com.google of GmsCore" "grep -qx 'GT authenticator com.google $GMS' $O/gt.txt"
  chk "addAccount: microG's sign-in screen" "grep -q '^GT addAccount intent $GMS/' $O/gt.txt"
  chk "push registration reaches GmsCore, which answers" "grep -q '^GT register service $GMS/' $O/gt.txt && grep -q '^GT register answer ' $O/gt.txt && ! grep -q '^GT register answer none' $O/gt.txt"
  chk "licensing service of the companion" "grep -q '^GT licensing connected $VEN/' $O/gt.txt"
  chk "location service of Play Services: microG's, with the broker's interface" "grep -q '^GT location service connected $GMS/.* com.google.android.gms.common.internal.IGmsServiceBroker\$' $O/gt.txt"
  chk "the system's network provider is AHL Settings' (the overlay's package, decision F-R26; none with the starter's stand-in: MG_NET false), neither microG (a user's app) nor an app's own" "grep -q '^GT location providers .* network ${MG_NET:-true}\$' $O/gt.txt && ! grep -aq 'NotAProvider' $1"
  chk "microG's self-check page: signature spoofing and the installed packages (GmsCore, companion) ticked, the first 5 of its $(grep -c . $O/selfcheck.txt) boxes" \
    "[ \"\$(head -5 $O/selfcheck.txt | awk '{print \$4}' | tr '\n' ' ')\" = 'True True True True True ' ]"
}
