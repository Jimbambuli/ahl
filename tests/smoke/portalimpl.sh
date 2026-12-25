#!/bin/bash
# portalimpl.sh DIR [documents]: in a test's private session a real xdg-desktop-portal with the fake backend portalimpl.py (FileChooser, AppChooser, Email, ScreenCast) chosen by the test's portals.conf; never the machine's system bus (AHL_IMPL_SYSTEM_BUS: the test's own). "documents": also the permission store and document portal (FUSE at $XDG_RUNTIME_DIR/doc, unmounted at the end). Ends on TERM. Logs in DIR.
D=$(mkdir -p $1 && readlink -f $1); B=$(dirname $(readlink -f $0)); DOCS=$2
export DBUS_SYSTEM_BUS_ADDRESS=${AHL_IMPL_SYSTEM_BUS:-unix:path=/nonexistent/system_bus} XDG_DESKTOP_PORTAL_DIR=$D/portals XDG_CURRENT_DESKTOP=ahl
mkdir -p $D/portals $XDG_CONFIG_HOME/xdg-desktop-portal
# only test programs as targets: XDP sees only the test's XDG_DATA_HOME desktop entries; the machine's MIME database and GSettings schemas stay
mkdir -p $D/share; ln -sfn /usr/share/mime $D/share/mime; ln -sfn /usr/share/glib-2.0 $D/share/glib-2.0; export XDG_DATA_DIRS=$D/share
printf '[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahl\nInterfaces=org.freedesktop.impl.portal.FileChooser;org.freedesktop.impl.portal.AppChooser;org.freedesktop.impl.portal.Email;org.freedesktop.impl.portal.ScreenCast;\nUseIn=ahl\n' > $D/portals/ahl.portal
printf '[preferred]\ndefault=ahl\n' > $XDG_CONFIG_HOME/xdg-desktop-portal/ahl-portals.conf
P=()
# AHL_IMPL_OPENED=FILE: the test desktop's default program for links, mail and files writes its arguments to FILE
if [ -n "$AHL_IMPL_OPENED" ]; then
  mkdir -p $XDG_DATA_HOME/applications
  printf '#!/bin/sh\necho "OPENED $*" >> %s\n' "$AHL_IMPL_OPENED" > $D/opener.sh
  printf '[Desktop Entry]\nType=Application\nName=Opener\nExec=sh %s %%u\nMimeType=x-scheme-handler/https;x-scheme-handler/mailto;image/png;text/plain;\n' $D/opener.sh > $XDG_DATA_HOME/applications/ahl-opener.desktop
  printf '[Default Applications]\nx-scheme-handler/https=ahl-opener.desktop\nx-scheme-handler/mailto=ahl-opener.desktop\nimage/png=ahl-opener.desktop\ntext/plain=ahl-opener.desktop\n' > $XDG_CONFIG_HOME/mimeapps.list
fi
python3 -I $B/portalimpl.py > $D/impl.log 2>&1 & P+=($!)
if [ "$DOCS" = documents ]; then
  . $B/docguard.sh; doc_guard || { kill ${P[@]}; exit 2; }
  /usr/libexec/xdg-permission-store > $D/permission-store.log 2>&1 & P+=($!)
  /usr/libexec/xdg-document-portal > $D/document-portal.log 2>&1 & P+=($!)
  for i in $(seq 50); do findmnt -rn $XDG_RUNTIME_DIR/doc > /dev/null && break; sleep 0.1; done
fi
{ echo "XDG_DATA_DIRS=$XDG_DATA_DIRS"; ls -d $XDG_DATA_HOME/applications/*.desktop $D/share/applications/*.desktop 2> /dev/null; } > $D/targets.txt   # what XDP can start
/usr/libexec/xdg-desktop-portal --verbose > $D/portal.log 2>&1 & P+=($!)
end() {
  kill ${P[@]} 2> /dev/null; wait
  [ "$DOCS" = documents ] && findmnt -rn $XDG_RUNTIME_DIR/doc > /dev/null && fusermount3 -u $XDG_RUNTIME_DIR/doc
  exit 0
}
trap end TERM INT
wait
