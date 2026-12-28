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
state() { views > $O/views-$1.txt 2>&1; python3 -I $B/viewdump.py --prop text:mText $O/views.zip $A | grep EditText | head -1 > $O/text-$1.txt; screenshot $O/shot-$1.png; }
state selected
read -r X Y < <(awk '$3 ~ /floating_toolbar_menu_item_text$/ {print int($4 + $6 / 2), int($5 + $7 / 2); exit}' $O/views-selected.txt)
[ -z "$Y" ] || sh input tap $X $Y; sleep 1.5; state cut
sh input tap 100 69; sleep 0.5; key PASTE; sleep 1; state pasted
world_stop
chk "a long press on the text shows its toolbar, drawn by the app ($(grep -c 'floating_toolbar_menu_item_text ' $O/views-selected.txt) items)" "[ -n '$Y' ] && grep -q Moin $O/text-selected.txt"
chk "... its first item, Cut, takes the text out of the field, and the toolbar goes" "[ -s $O/text-cut.txt ] && ! grep -q Moin $O/text-cut.txt && ! grep -q floating_toolbar_menu_item_text $O/views-cut.txt"
chk "... into the clipboard: Paste brings it back" "grep -q Moin $O/text-pasted.txt"
world_end
