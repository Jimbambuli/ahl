#!/bin/bash
# Smoke test "pim": contacts, call log and calendar through the unchanged AOSP providers with app pim (permissions granted) and pim2 (requested, not granted), on the device world with a test desktop session.
# api: contact add/read/change/delete, call log, calendar event with reminder, SecurityException without permissions; pick: ACTION_PICK in the Contacts app; picker: PICK_CONTACTS, the system's contacts picker.
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
PM=android.permission PIM=io.github.jimbambuli.ahl.pim
world_start
install_apks $B/pim.apk $B/pim2.apk
for p in READ_CONTACTS WRITE_CONTACTS READ_CALL_LOG READ_CALENDAR WRITE_CALENDAR; do sh package grant $PIM $PM.$p; done > $O/grant.txt 2>&1   # the user's decisions (pim2: none)
# api: in pim, then what pim2 without the permissions gets
start api $PIM/.Main --es url cadd,cread,cupd,cdel,calllog,calcal,calev,calread,calwait,caldel
waitfor 'PIM done caldel' 120
start deny ${PIM}2/$PIM.Main --es url deny; waitfor 'PIM done deny' 30
applog $PIM > $O/api.log; applog ${PIM}2 > $O/api2.log
# pick: ACTION_PICK in the Contacts app, the one contact tapped (first ContactListItemView)
sh activity force-stop $PIM   # a new instance takes the steps (a running one gets the intent as onNewIntent)
start pick $PIM/.Main --es url cadd,pick; waitfor 'PIM done cadd' 30; sleep 4
views com.android.contacts/ > $O/views-pick.txt 2>&1
tap ContactListItemView#1 com.android.contacts/; waitfor 'PIM picked' 15
# picker: PICK_CONTACTS (Android 17's contacts picker, Compose: no views to look up) for pim2, the one contact and "Done" tapped in its 412x732 window
sh activity force-stop ${PIM}2   # as pim above
start picker ${PIM}2/$PIM.Main --es url picker; waitfor 'Displayed com.android.contactspicker/' 15; sleep 3
read -r X Y < <(winpos com.android.contactspicker)   # beside the window of pim
sh input tap $((X + 207)) $((Y + 529)); sleep 2; screenshot $O/shot-picker.png; sh input tap $((X + 330)) $((Y + 700)); waitfor 'PIM done picker' 15
world_stop
applog ${PIM}2 > $O/picker.log
applog $PIM > $O/app.log
c() { if grep -qE -- "$2" $3 2>/dev/null; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
no() { if grep -qE -- "$2" $3 2>/dev/null; then echo "FAIL $1   ($(grep -E -- "$2" $3 | head -1 | cut -c1-200))"; ok=1; else echo "ok   $1"; fi >> $O/summary.txt; }
L=$O/api.log L2=$O/api2.log
c "contacts: a local contact in one batch (raw contact, name, phone)" 'PIM cadd raw [0-9]+ results 3' $L
c "... read: name, number, its lookup Uri, a phone lookup" 'PIM cread Anna Sample \+447700900001 lookup 1 phonelookup 1' $L
c "... changed" 'PIM cupd rows 1' $L; c "... read again" 'PIM cupd read Anna Example \+447700900001' $L
c "... deleted" 'PIM cdel rows 1' $L; c "... gone" 'PIM cdel read rows 0' $L
c "call log (ContactsProvider's CallLogProvider): empty" 'PIM calllog rows = 0' $L
c "calendar: a local calendar (its sync adapter)" 'PIM calcal [0-9]+ calendars 1' $L
c "... an event with a reminder" 'PIM calev event [0-9]+ reminder [0-9]+' $L
c "... its instance" 'PIM calread instances 1 AHL Appointment#mine' $L
c "... the reminder: EVENT_REMINDER of the provider's alarm" 'PIM reminder content://com.android.calendar/[0-9]+ alarmTime [0-9]+' $L
c "... and its CalendarAlerts row" 'PIM calwait alerts 1 AHL Appointment minutes 1' $L
c "... deleted" 'PIM caldel rows = 1' $L; c "... gone" 'PIM calread instances 0$' $L
for x in "contacts read" "contacts write" "calllog read" "calendar read" "calendar write"; do
  c "without the permission: $x refused" "PIM deny $x = SecurityException" $L2
done
no "no failure" 'FAILED' $L; no "... in the other app" 'FAILED' $L2
# installd's setAppQuota at every installation, not the providers'
grep -v 'stand-in: installd setAppQuota ' $O/broker.log > $O/broker-nq.log
no "the providers run without a stand-in's method missing" 'stand-in: (installd|vold|storaged|netstats) .*: refused' $O/broker-nq.log
c "ACTION_PICK: the Contacts app lists the contact, the pick comes back" 'PIM result 1 -1 content://com.android.contacts/contacts/lookup/' $O/app.log
c "... read through the returned Uri (its grant)" 'PIM picked content://com.android.contacts/[^ ]+ name Anna Sample' $O/app.log
c "PICK_CONTACTS: the picker lists the contact, its number is read without the permission" 'PIM picker gave 1 Anna Sample \+447700900001' $O/picker.log
world_end
