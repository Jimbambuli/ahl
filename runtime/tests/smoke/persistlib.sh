# persistlib.sh: sourced by the smoke part persist and the Flatpak case session: changes of the services' persisted state and what the world has of them. The caller has sh (cmd SERVICE ARGS) and dumpsys.
P=io.github.jimbambuli.ahl.hello M=io.github.jimbambuli.ahl.mod
# change 1|2: two sets of values, all at once, so that each is a moment old when it returns
change() {
  local u j=
  u=$(sh package list packages -U $P | sed -n "s/^package:$P uid:\([0-9]*\)$/\1/p")
  if [ $1 = 1 ]; then set -- com.android.shell suspend grant ignore 1 priority + de-CH add
  else set -- "" unsuspend revoke allow 2 off - fr-CH remove; fi
  [ -z "$1" ] || sh package set-installer $P $1 & j="$j $!"
  sh package $2 --user 0 $P & j="$j $!"
  sh package $3 $P android.permission.CAMERA & j="$j $!"
  sh appops set $P RUN_ANY_IN_BACKGROUND $4 & j="$j $!"
  sh settings put global ahl_persist $5 & j="$j $!"
  sh notification set_dnd $6 & j="$j $!"
  sh deviceidle whitelist $7$P & j="$j $!"
  sh locale set-app-locales $P --locales $8 & j="$j $!"
  sh netpolicy $9 restrict-background-whitelist $u & j="$j $!"
  wait $j
}
state() {   # one line each
  local u; u=$(sh package list packages -U $P | sed -n "s/^package:$P uid:\([0-9]*\)$/\1/p")
  echo "installer $(sh package list packages -i $P | sed -n 's/.*installer=//p')"
  dumpsys package $P > $O/dump-p.txt
  echo "$(grep -m1 -o 'suspended=[a-z]*' $O/dump-p.txt)"
  echo "camera $(grep -m1 -o 'CAMERA: granted=[a-z]*' $O/dump-p.txt | sed 's/.*=//')"
  echo "background $(sh appops get $P RUN_ANY_IN_BACKGROUND | sed -n 's/^RUN_ANY_IN_BACKGROUND: \([a-z]*\).*/\1/p')"
  echo "setting $(sh settings get global ahl_persist)"
  echo "dnd $(dumpsys notification | grep -m1 -o 'mInterruptionFilter=[0-9]*' | sed 's/.*=//')"
  echo "power $(sh deviceidle whitelist | grep -c "^user,$P,")"
  echo "locale $(sh locale get-app-locales $P | sed -n 's/.*\[\(.*\)\]$/\1/p')"
  echo "data $(sh netpolicy list restrict-background-whitelist | grep -cw "$u")"
  echo "job $(dumpsys jobscheduler | grep -c "JOB #.*/7: .*$M/.Job")"
}
# expected 1|2: state's lines after change 1 (and 2: the shell may not set the installer to none again) (the job: set once by the caller, mod's persisted job 7)
expected() {
  if [ $1 = 1 ]; then printf '%s\n' "installer com.android.shell" suspended=true "camera true" "background ignore" "setting 1" "dnd 2" "power 1" "locale de-CH" "data 1"
  else printf '%s\n' "installer com.android.shell" suspended=false "camera false" "background allow" "setting 2" "dnd 1" "power 0" "locale fr-CH" "data 0"; fi
}
# lost FILE 1|2: the lines of FILE that are not what was set
lost() { grep -v '^job ' $1 | diff - <(expected $2) | sed -n 's/^< //p' | tr '\n' ';'; }
