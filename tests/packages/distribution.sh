# distribution.sh: (sourced, in the VM) how this distribution installs and removes: SU, add, add_files, drop, installed; KIND
export LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive
SU=sudo; command -v sudo > /dev/null || SU=doas
case " $(. /etc/os-release; echo $ID $ID_LIKE) " in
  *" debian "*) KIND=deb; $SU apt-get -qq update
    add() { $SU env DEBIAN_FRONTEND=noninteractive apt-get -qq install -y "$@"; }; add_files() { add "${@/#/./}"; }; drop() { $SU apt-get -qq autopurge -y "$@"; }
    installed() { dpkg-query -W -f '${Package} ${Version}\n' | sort; }; TOOLS="build-essential debhelper dh-apparmor";;
  *" fedora "*) KIND=rpm
    add() { $SU dnf -q install -y "$@"; }; add_files() { add "${@/#/./}"; }; drop() { $SU dnf -q remove -y "$@"; }
    installed() { rpm -qa --qf '%{NAME} %{VERSION}-%{RELEASE}\n' | sort; }; TOOLS="rpm-build";;
  *" arch "*) KIND=pkg
    add() { $SU pacman -Sy --noconfirm --needed "$@"; }; add_files() { $SU pacman -U --noconfirm "$@"; }; drop() { $SU pacman -Rns --noconfirm "$@"; }
    installed() { pacman -Q; }; TOOLS="base-devel";;
  *" alpine "*) KIND=apk
    add() { $SU apk add -q -U "$@"; }; add_files() { $SU apk add -q --allow-untrusted "${@/#/./}"; }; drop() { $SU apk del -q "$@"; }
    installed() { apk info -v | sort; }; TOOLS="alpine-sdk pigz";;
esac
bad=0; chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=1; fi; }
