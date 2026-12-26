package ahl;

import android.os.PowerManager;

/** AHL's app ID on the session bus (a Flatpak may own its own): Plasma's «Quit» of a background app asks here, and without an answer it kills every instance. The specification's call is ActivateAction("quit"), Plasma's (6.8) a method quit. */
final class DesktopApp {
    static final String NAME = DesktopEntries.PRODUCT, PATH = "/" + NAME.replace('.', '/'), APP = "org.freedesktop.Application";
    private static final String XML = "<node><interface name='" + APP + "'>"
            + "<method name='ActivateAction'><arg type='s' direction='in'/><arg type='av' direction='in'/><arg type='a{sv}' direction='in'/></method>"
            + "<method name='quit'><arg type='av' direction='in'/><arg type='a{sv}' direction='in'/></method>"
            + "</interface></node>";
    private static Dbus bus;

    static void start(android.content.Context ctx) {
        PowerManager power = ctx.getSystemService(PowerManager.class);
        try {
            bus = Dbus.session();
            bus.export(PATH, XML, (path, itf, method, a) -> {
                if (!method.equals("quit") && !"quit".equals(a[0])) throw new Dbus.Error("org.freedesktop.DBus.Error.InvalidArgs", "no action " + a[0]);
                D.log("broker: the desktop asks AHL to quit (" + APP + "." + method + "): Android shuts down");
                power.shutdown(false, "userrequested", false);
                return new Object[] {""};
            });
            D.log("broker: " + NAME + (bus.own(NAME) ? " owned on the session bus" : " has another owner on the session bus: not owned"));
        } catch (Dbus.Error e) { D.log("broker: " + NAME + " not owned: " + e.getMessage()); }
    }
}
