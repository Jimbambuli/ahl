package ahl;

import android.os.PowerManager;

/** AHL's app ID on the session bus (a Flatpak may own its own, no further right): Plasma's «Quit» of a background app calls
 *  org.freedesktop.Application.ActivateAction("quit"), without an owner it kills every instance (flatpak kill). Quit is `ahl stop`. */
final class DesktopApp {
    static final String NAME = DesktopEntries.PRODUCT, PATH = "/" + NAME.replace('.', '/'), APP = "org.freedesktop.Application";
    private static final String XML = "<node><interface name='" + APP + "'>"
            + "<method name='ActivateAction'><arg type='s' direction='in'/><arg type='av' direction='in'/><arg type='a{sv}' direction='in'/></method>"
            + "</interface></node>";
    private static Dbus bus;   // the name is the connection's: held while the broker runs

    static void start(android.content.Context ctx) {
        PowerManager power = ctx.getSystemService(PowerManager.class);
        try {
            bus = Dbus.session();
            bus.export(PATH, XML, (path, itf, method, a) -> {
                if (!"quit".equals(a[0])) throw new Dbus.Error("org.freedesktop.DBus.Error.InvalidArgs", "no action " + a[0]);
                D.log("broker: the desktop asks AHL to quit (" + APP + ".ActivateAction): Android shuts down");
                power.shutdown(false, "userrequested", false);
                return new Object[] {""};
            });
            D.log("broker: " + NAME + (bus.own(NAME) ? " owned on the session bus" : " has another owner on the session bus: not owned"));
        } catch (Dbus.Error e) { D.log("broker: " + NAME + " not owned: " + e.getMessage()); }
    }
}
