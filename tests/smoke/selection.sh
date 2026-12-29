#!/bin/bash
# Smoke test "selection": a long press on a text selects it and the app draws the floating toolbar beside it (Cut, Copy, ...) itself; Cut takes the text out of
# the field and into the clipboard.
# usage: selection.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
A=io.github.jimbambuli.ahl.af
world_start
install_apks $B/af.apk
start login $A/.Login; waitfor "Displayed $A/" 20; sleep 1
sh input tap 100 69; sleep 1; text Moin; sleep 1; sh input swipe 30 69 30 69 900; sleep 2
state() {   # NAME: the views, the field's selection (the dump leaves the user's text out), its text as the app logs each change of it
  views > $O/views-$1.txt 2>&1; screenshot $O/shot-$1.png; grep -a 'AF text ' $L | tail -1 > $O/text-$1.txt
  for p in Start End; do python3 -I $B/viewdump.py --prop text:selection$p $O/views.zip $A | awk '$2 == "android.widget.EditText" {print $4; exit}'; done | tr '\n' ' ' > $O/range-$1.txt
}
state selected
read -r X Y < <(awk '$3 ~ /floating_toolbar_menu_item_text$/ {print int($4 + $6 / 2), int($5 + $7 / 2); exit}' $O/views-selected.txt)
[ -z "$Y" ] || sh input tap $X $Y; sleep 1.5; state cut
sh input tap 100 69; sleep 0.5; key PASTE; sleep 1; state pasted
world_stop
chk "a long press on the text shows its toolbar, drawn by the app ($(grep -c 'floating_toolbar_menu_item_text ' $O/views-selected.txt) items, selected $(cat $O/range-selected.txt))" "[ -n '$Y' ] && grep -q 'AF text Moin' $O/text-selected.txt && [ '$(cat $O/range-selected.txt)' = '0 4 ' ]"
chk "... its first item, Cut, takes the text out of the field, and the toolbar goes" "grep -q 'AF text ' $O/text-cut.txt && ! grep -q Moin $O/text-cut.txt && ! grep -q floating_toolbar_menu_item_text $O/views-cut.txt"
chk "... into the clipboard: Paste brings it back" "grep -q 'AF text Moin ' $O/text-pasted.txt"
world_end
