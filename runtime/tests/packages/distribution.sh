# distribution.sh: (sourced, in the VM) how this distribution installs and removes: SU, add, add_files, drop, installed; KIND
format_files() { case " $* " in *" debian "*) echo 'ahl*_amd64.deb';; *" fedora "*|*suse*) echo 'ahl*.x86_64.rpm';; *" arch "*) echo 'ahl*-x86_64.pkg.tar.zst';; *" alpine "*) echo 'ahl*.x86_64.apk';; esac; }   # ID ID_LIKE...: the packages for it
[ "${1:-}" != names ] || return 0
export LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive
SU=sudo; command -v sudo > /dev/null || SU=doas
case " $(. /etc/os-release; echo $ID $ID_LIKE) " in
  *" debian "*) KIND=deb; $SU apt-get -qq update
    add() { $SU env DEBIAN_FRONTEND=noninteractive apt-get -qq install -y "$@"; }; add_files() { add "${@/#/./}"; }; drop() { $SU apt-get -qq autopurge -y "$@"; }
    installed() { dpkg-query -W -f '${Package} ${Version}\n' | sort; };;
  *" fedora "*) KIND=rpm
    add() { $SU dnf -q install -y "$@"; }; add_files() { add "${@/#/./}"; }; drop() { $SU dnf -q remove -y "$@"; }
    installed() { rpm -qa --qf '%{NAME} %{VERSION}-%{RELEASE}\n' | sort; };;
  *" suse "*) KIND=zyp
    add() { $SU zypper -n -q install -y --allow-unsigned-rpm "$@"; }; add_files() { add --oldpackage "${@/#/./}"; }; drop() { $SU zypper -n -q remove -u "$@"; }
    installed() { rpm -qa --qf '%{NAME} %{VERSION}-%{RELEASE}\n' | sort; };;
  *" arch "*) KIND=pkg; $SU pacman -Sy > /dev/null
    add() { $SU pacman -Sy --noconfirm --needed "$@"; }; add_files() { $SU pacman -U --noconfirm "$@"; }; drop() { $SU pacman -Rns --noconfirm "$@"; }
    installed() { pacman -Q; };;
  *" alpine "*) KIND=apk
    add() { $SU apk add -q -U "$@"; }; add_files() { $SU apk add -q --allow-untrusted "${@/#/./}"; }; drop() { $SU apk del -q "$@"; }
    installed() { apk info -v | sort; };;
esac
bad=0; chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=1; fi; }
# beside the packages only for the test: a compositor, a session at the seat (a login at tty1), a Vulkan driver where the package only names it
gear() {
  case $KIND in deb) g="weston dbus-user-session fonts-dejavu-core";; rpm) g="weston dbus-daemon dejavu-sans-fonts";; zyp) g="weston dbus-1-daemon dejavu-fonts Mesa-vulkan-device-select libvulkan_lvp";; pkg) g="weston ttf-dejavu vulkan-swrast";; apk) g="weston weston-backend-headless weston-shell-desktop dbus font-dejavu mesa-vulkan-swrast";; esac
  add $g > $O/gear 2>&1 || { echo "FAIL the compositor"; tail -5 $O/gear; return 1; }
  if command -v systemctl > /dev/null; then
    $SU mkdir -p /etc/systemd/system/getty@tty1.service.d; printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin %s --noclear tty1 linux\n' $(id -un) | $SU tee /etc/systemd/system/getty@tty1.service.d/a.conf > /dev/null
    $SU systemctl daemon-reload; $SU systemctl restart getty@tty1; sleep 4
  fi
}
