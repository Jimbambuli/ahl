if [ "$1" = purge ]; then
  rm -f /etc/apparmor.d/local/ahl-package /etc/apparmor.d/disable/ahl-package /etc/apparmor.d/force-complain/ahl-package /var/cache/apparmor/*/ahl-package
fi
