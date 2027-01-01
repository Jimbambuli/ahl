# AppArmor's profile holds at once, as dh_apparmor has it: Ubuntu lets only programs with one make sandboxes; elsewhere it changes nothing
if [ "$1" = configure ]; then
  mkdir -p /etc/apparmor.d/local; [ -e /etc/apparmor.d/local/ahl-package ] || : > /etc/apparmor.d/local/ahl-package
  ! aa-enabled --quiet 2> /dev/null || apparmor_parser -r -T -W /etc/apparmor.d/ahl-package || true
fi
