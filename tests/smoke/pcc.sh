#!/bin/bash
# Smoke test "pcc": Android 17's Private Compute Core and its new services as an app without rights meets them (isopcc). A component of the core is to run
# apart from its app, with no network; there is no sandbox for that yet, so nothing of it may run. Each call of the new services names a package that is not the caller's.
# usage: pcc.sh TREE OUTDIR
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.isopcc A=$P/io.github.jimbambuli.ahl.isotest.Pcc
SV=allowlist,app_interaction,pcc_sandbox,file,content_restriction,contextual_mode,theme,multisensory_manager,authentication_policy,attention
world_start
sh settings put global hidden_api_blacklist_exemptions '*' > $O/exempt.txt 2>&1
sh package install -S $(stat -c %s $B/isopcc.apk) < $B/isopcc.apk > $O/install.txt 2>&1
sh activity start-activity -W -n $A > $O/start-closed.txt 2>&1; await 20 eval "applog $P | grep -aq 'PCC bind'"
sh activity force-stop $P; sh pcc_sandbox add-allowed-package $P > $O/allow.txt 2>&1
sh activity start-activity -W -n $A > $O/start-open.txt 2>&1; await 15 eval "applog $P | grep -aq 'PCC service'"
sh activity force-stop $P
sh activity start-activity -W -n $A --es services $SV > $O/start-services.txt 2>&1; await 120 eval "applog $P | grep -aq 'SVC done'"
sh notification set_dnd priority > $O/dnd.txt 2>&1   # the control: allowed to the shell
sh activity force-stop $P; sh activity start-activity -W -n $A --es services contextual_mode > $O/start-control.txt 2>&1
await 30 eval "[ \$(applog $P | grep -ac 'SVC done') = 2 ]"
applog $P | grep -aoE '(PCC|SVC) .*' > $O/app.txt
world_stop
F=$O/app.txt
chk "a component of the Private Compute Core of an app without a role for it: refused by ActivityManager" "[ \"\$(grep -m1 '^PCC bind' $F)\" = 'PCC bind false' ] && grep -aq 'Denying process start for $P with PCC UID 3[0-9]*' $L"
chk "... allowed by the shell: no sandbox apart from the app's, so its process gets no session of the broker and none of its code runs" \
  "grep -q 'Added $P' $O/allow.txt && ! grep -q '^PCC service' $F && grep -aqE 'rpc: pid [0-9]+ refused at the socket of uid 1[0-9]{4}: forked for uid 3[0-9]{4}' $L"
for s in ${SV//,/ }; do chk "$s: an app without rights: $(grep -c "^SVC $s .* own SecurityException" $F) calls refused, answered: $(grep "^SVC $s .* own returned" $F | cut -d' ' -f3 | tr '\n' ' ')" "grep -q '^SVC $s [a-zA-Z]* own ' $F"; done
refused() { local s=$1 m; shift; for m; do grep -q "^SVC $s $m other SecurityException" $F && grep -q "^SVC $s $m own SecurityException" $F || return 1; done; }
chk "what needs a permission is refused by the caller's uid" "refused allowlist queryAllowlist setTestAllowlistProvider && refused app_interaction getAccessFlags updateAccessFlags && refused pcc_sandbox getAuditLogData setAuditModeStatus clearAuditLogs &&
  refused content_restriction setShouldAllowBypassingContentSafetyRoleQualification && refused contextual_mode getZenModeConfig setNotificationPolicyAccessGranted && refused theme updateThemeSettings &&
  refused authentication_policy enableSecureLockDevice getBackupPayload && refused attention setListener"
chk "a call in another package's name: refused as not the caller's" "[ \$(grep -cE '^SVC contextual_mode (setInterruptionFilter|setNotificationPolicy) other SecurityException: Package android is not owned by uid 1' $F) = 4 ]"
chk "\"do not disturb\" does not change by an app's call (oneway); the shell's does: $(grep '^SVC contextual_mode zen' $F | cut -d' ' -f4- | tr '\n' ';')" "[ \"\$(grep '^SVC contextual_mode zen' $F | cut -d' ' -f4- | tr '\n' ';')\" = '0 0;1 1;' ]"
world_end
