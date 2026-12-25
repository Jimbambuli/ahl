# hostboxdoc.py FILE APP: (hostbox.sh, in the test's session) gives FILE to APP through the document portal, as the desktop's file dialog does; prints "path PATH".
import os
import sys

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib

bus = Gio.bus_get_sync(Gio.BusType.SESSION)
NAME, PATH = "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents"
fds = Gio.UnixFDList.new()
i = fds.append(os.open(sys.argv[1], os.O_PATH))
ids, _ = bus.call_with_unix_fd_list_sync(NAME, PATH, NAME, "AddFull", GLib.Variant("(ahusas)", ([i], 0, sys.argv[2], ["read"])), None, 0, 10000, fds)
mount = bytes(bus.call_sync(NAME, PATH, NAME, "GetMountPoint", None, None, 0, 10000)[0]).rstrip(b"\0").decode()
print("path %s/%s/%s" % (mount, ids[0][0], os.path.basename(sys.argv[1])))
