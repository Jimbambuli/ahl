package ahl;

import android.os.ParcelFileDescriptor;
import com.android.server.usb.UsbHostManager;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Consumer;

/**
 * The desktop's USB devices for UsbService (AHL 8.3 §8 Hardware: USB portal; decision U1 of 18.12.2026): UsbHostManager's
 * Portal (frameworks-base-0038), on xdg-desktop-portal's org.freedesktop.portal.Usb over the desktop bridge. UsbService runs
 * with FEATURE_USB_HOST only, which device-world.sh declares when the portal had a device at the world's start.
 * <ul>
 * <li>a session of the portal while the portal is there (CreateSession): its DeviceEvents are UsbHostManager's devices, a
 *     device's address its usbfs path (device-file), its names the udev properties the portal passes (ID_VENDOR_ENC,
 *     ID_MODEL_ENC, ID_REVISION, ID_SERIAL_SHORT); the portal passes no class (decision U3: no descriptors before the user's
 *     yes). AOSP leaves hubs out: a device the portal names as another's parent is one, and so is a device without a parent
 *     (a root hub: the manifest's --usb=all makes every device of the machine enumerable, so every other one has its hub
 *     as parent); an empty external hub stays until its descriptors show it;
 * <li>acquire is the portal's AcquireDevices (the desktop's dialog, decision U2; writable where the portal says the user may
 *     write the device) and FinishAcquireDevices: the descriptor stays here until the device goes; ReleaseDevices for a
 *     device UsbHostManager refuses (its deny list);
 * <li>a question to the user (one per device; whoever asks while it is open waits for the same answer) ends with the user's
 *     answer, after {@link UsbHostManager.Portal#ACQUIRE_TIMEOUT_MS} without one, when the device goes, or when the portal
 *     goes: each waiter gets exactly one answer (null unless the user gave the device), the request is closed (its dialog
 *     goes) and forgotten; a descriptor that comes after the question ended is closed. When AHL ends the portal closes the
 *     open requests of the connection that went, as it does for every client;
 * <li>the portal gone: its devices are gone; back: a new session.
 * </ul>
 * The portal lets a program of the host (natively) enumerate every device, as the Flatpak with --usb=all (xdg-desktop-portal
 * 1.22.1, xdp-app-info-host.c), so the native world has USB too (decision U4 assumed none: the earlier finding was wrong).
 * Transfers need a device the desktop's user may write (uaccess); a read-only device gives its descriptors only.
 */
final class HostUsb implements UsbHostManager.Portal {
    private static final String USB = "org.freedesktop.portal.Usb";
    private Dbus bus;
    private UsbHostManager.PortalListener listener;
    private String session;   // the portal's session (null: none)
    private final Map<String, Map<String, Object>> devices = new HashMap<>();   // the portal's id: its properties
    private final Map<String, String> ids = new HashMap<>();                    // address: the portal's id (devices given to Android)
    private final Set<String> hubs = new HashSet<>();                           // the portal's ids of hubs
    private final Map<String, ParcelFileDescriptor> fds = new HashMap<>();      // address: the portal's descriptor
    private final Map<String, Ask> asked = new HashMap<>();                     // address: the open question to the user
    private final android.os.Handler timer = com.android.internal.os.BackgroundThread.getHandler();

    /** A question to the desktop's user for a device (AcquireDevices): the waiters for its answer, its request */
    private static final class Ask {
        final String address, id;
        final List<Consumer<ParcelFileDescriptor>> waiters = new ArrayList<>();
        String request;    // the portal's request (null: not made)
        boolean ended;
        Ask(String address, String id) { this.address = address; this.id = id; }
    }
    private int tokens;

    @Override public void start(UsbHostManager.PortalListener l) {
        listener = l;
        try {
            bus = Dbus.session();
            bus.subscribe(Portal.NAME, Portal.PATH, USB, "DeviceEvents", (path, itf, member, a) -> events((String) a[0], a[1]));
            bus.watch(Portal.NAME, false, present -> { synchronized (this) { if (present) open(); else gone(); } });
        } catch (Dbus.Error e) { D.warn("usb: no session bus: " + e); }
    }

    /** a session of the portal; its first DeviceEvents (the devices there now) may come before the call returns: its path is
     *  the one the portal makes of the token */
    private void open() {
        if (session != null) return;
        String token = "ahlusb" + ++tokens;
        session = Portal.PATH + "/session/" + bus.uniqueName().substring(1).replace('.', '_') + "/" + token;
        Map<String, Object> o = new HashMap<>();
        o.put("session_handle_token", new Dbus.Var("s", token));
        try { bus.call(Portal.NAME, Portal.PATH, USB, "CreateSession", "a{sv}", o); D.log("usb: a session of the USB portal"); }
        catch (Dbus.Error e) { D.warn("usb: CreateSession: " + e); session = null; }
    }

    private void gone() {
        if (session != null) D.log("usb: the USB portal went");
        session = null;
        for (Ask a : new ArrayList<>(asked.values())) { Portal.close(bus, a.request, false); end(a, null, "the portal went"); }
        for (String address : new ArrayList<>(ids.keySet())) removed(address);
        devices.clear(); hubs.clear();
    }

    @SuppressWarnings("unchecked")
    private synchronized void events(String s, Object list) {
        if (session == null || !session.equals(s)) return;
        List<Object[]> ev = (List<Object[]>) list;
        for (Object[] e : ev) {   // first what the portal has now (the hubs among it: the others' parents)
            if ("remove".equals(e[0])) continue;
            devices.put((String) e[1], (Map<String, Object>) e[2]);
            Object parent = ((Map<String, Object>) e[2]).get("parent");
            if (parent instanceof String) hubs.add((String) parent);
            else hubs.add((String) e[1]);   // no parent: a root hub
        }
        for (Object[] e : ev) {
            String id = (String) e[1];
            if ("remove".equals(e[0])) {
                devices.remove(id); hubs.remove(id);
                for (Map.Entry<String, String> a : new ArrayList<>(ids.entrySet())) if (a.getValue().equals(id)) removed(a.getKey());
            }
        }
        for (String h : hubs) for (Map.Entry<String, String> a : new ArrayList<>(ids.entrySet())) if (a.getValue().equals(h)) removed(a.getKey());   // a hub, known now
        for (Object[] e : ev) {
            String id = (String) e[1];
            if ("remove".equals(e[0]) || hubs.contains(id) || ids.containsValue(id)) continue;
            Map<String, Object> d = devices.get(id);
            Object file = d == null ? null : d.get("device-file");
            if (!(file instanceof String)) continue;
            Map<String, Object> p = d.get("properties") instanceof Map ? (Map<String, Object>) d.get("properties") : new HashMap<>();
            int vendor = hex(p.get("ID_VENDOR_ID")), product = hex(p.get("ID_MODEL_ID"));
            if (vendor < 0 || product < 0) { D.log("usb: the portal's device " + file + " has no vendor and product"); continue; }
            ids.put((String) file, id);
            D.log("usb: the portal's device " + file + String.format(" %04x:%04x", vendor, product));
            listener.added((String) file, vendor, product, name(p.get("ID_VENDOR_ENC"), p.get("ID_VENDOR_ID")),
                    name(p.get("ID_MODEL_ENC"), p.get("ID_MODEL_ID")), version(p.get("ID_REVISION")), (String) p.get("ID_SERIAL_SHORT"));
        }
    }

    private void removed(String address) {
        ids.remove(address);
        ParcelFileDescriptor fd = fds.remove(address);
        if (fd != null) try { fd.close(); } catch (java.io.IOException e) { }
        Ask a = asked.get(address);
        if (a != null) { Portal.close(bus, a.request, true); end(a, null, "the device went"); }
        listener.removed(address);
    }

    private static int hex(Object v) {
        try { return v instanceof String ? Integer.parseInt((String) v, 16) : -1; } catch (NumberFormatException e) { return -1; }
    }
    /** udev's encoding of the device's string (\xNN escapes); its id where the device has no string (udev puts it there) */
    private static String name(Object enc, Object id) {
        if (!(enc instanceof String) || enc.equals(id)) return null;
        String s = (String) enc;
        java.io.ByteArrayOutputStream b = new java.io.ByteArrayOutputStream();
        for (int i = 0; i < s.length(); i++) {
            if (s.startsWith("\\x", i) && i + 4 <= s.length()) { b.write(Integer.parseInt(s.substring(i + 2, i + 4), 16)); i += 3; }
            else b.write(s.charAt(i));
        }
        return new String(b.toByteArray(), java.nio.charset.StandardCharsets.UTF_8);
    }
    /** bcdDevice (udev's ID_REVISION, 4 hex digits) as UsbDeviceDescriptor.getDeviceReleaseString writes it */
    private static String version(Object rev) {
        int r = hex(rev); if (r < 0) r = 0;
        return String.format("%d.%d%d", ((r >> 12) & 0xf) * 10 + ((r >> 8) & 0xf), (r >> 4) & 0xf, r & 0xf);
    }

    @Override public synchronized void acquire(String address, Consumer<ParcelFileDescriptor> result) {
        ParcelFileDescriptor have = fds.get(address);
        if (have != null) { result.accept(dup(have)); return; }
        String id = ids.get(address);
        if (id == null || session == null) { result.accept(null); return; }
        Ask a = asked.get(address);
        if (a != null) { a.waiters.add(result); return; }   // the user is being asked already
        asked.put(address, a = new Ask(address, id)); a.waiters.add(result);
        Map<String, Object> opt = new HashMap<>();
        opt.put("writable", new Dbus.Var("b", Boolean.TRUE.equals(devices.get(id).get("writable"))));
        List<Object[]> want = new ArrayList<>();
        want.add(new Object[] {id, opt});
        final Ask ask = a;
        try {
            // the request's path: the answer may come before the call returns (the handler waits for this lock)
            ask.request = Portal.request(bus, USB, "AcquireDevices", "sa(sa{sv})a{sv}", new Object[] {"", want}, (response, results) -> {
                synchronized (this) { if (ask.ended) return; }
                if (response != 0) { synchronized (this) { end(ask, null, "the user said no"); } return; }
                finish(ask);
            });
            D.log("usb: " + address + ": the portal asks the user");
        } catch (Dbus.Error e) { D.warn("usb: AcquireDevices: " + e); end(ask, null, "no request"); return; }
        timer.postDelayed(() -> {
            synchronized (this) {
                if (ask.ended) return;
                Portal.close(bus, ask.request, true);
                end(ask, null, "no answer in " + ACQUIRE_TIMEOUT_MS / 1000 + " s");
            }
        }, ask, ACQUIRE_TIMEOUT_MS);
    }

    /** FinishAcquireDevices until the portal says it is finished: the device's descriptor */
    @SuppressWarnings("unchecked")
    private void finish(Ask ask) {
        String address = ask.address, id = ask.id, request = ask.request;
        ParcelFileDescriptor got = null;
        try {
            for (boolean finished = false; !finished;) {
                Object[] r = bus.call(Portal.NAME, Portal.PATH, USB, "FinishAcquireDevices", "oa{sv}", request, new HashMap<String, Object>());
                for (Object[] e : (List<Object[]>) r[0]) {
                    Map<String, Object> m = (Map<String, Object>) e[1];
                    if (!id.equals(e[0]) || !Boolean.TRUE.equals(m.get("success")) || !(m.get("fd") instanceof Integer)) {
                        D.warn("usb: " + address + ": not given: " + m.get("error")); continue;
                    }
                    int fd = (Integer) m.get("fd");
                    if (fd >= 0) got = ParcelFileDescriptor.adoptFd(fd);
                }
                finished = Boolean.TRUE.equals(r[1]);
            }
        } catch (Dbus.Error e) { D.warn("usb: FinishAcquireDevices: " + e); }
        synchronized (this) {
            if (got != null && !ask.ended && id.equals(ids.get(address))) {
                fds.put(address, got); end(ask, got, "the user gave it");
            } else {
                if (got != null) {
                    try { got.close(); } catch (java.io.IOException e) { }
                    if (ask.ended) D.log("usb: " + address + ": a descriptor that came after the question ended: closed");
                }
                end(ask, null, got == null ? "not given" : "the device went");
            }
        }
    }

    /** The question's end: each waiter its answer (a duplicate of the descriptor, or null), once */
    private void end(Ask ask, ParcelFileDescriptor fd, String why) {
        if (ask.ended) return;
        ask.ended = true;
        asked.remove(ask.address, ask);
        timer.removeCallbacksAndMessages(ask);
        D.log("usb: " + ask.address + ": " + why + " (" + ask.waiters.size() + " waiting)");
        for (Consumer<ParcelFileDescriptor> c : ask.waiters) {
            ParcelFileDescriptor d = fd == null ? null : dup(fd);
            new Thread(() -> c.accept(d), "usb-acquired").start();   // UsbHostManager takes its lock: not on the bus's thread with ours
        }
    }

    private static ParcelFileDescriptor dup(ParcelFileDescriptor fd) {
        try { return fd.dup(); } catch (java.io.IOException e) { D.warn("usb: dup: " + e); return null; }
    }

    @Override public synchronized void release(String address) {
        String id = ids.get(address);
        ParcelFileDescriptor fd = fds.remove(address);
        if (fd != null) try { fd.close(); } catch (java.io.IOException e) { }
        if (id == null) return;
        List<String> l = new ArrayList<>(); l.add(id);
        try { bus.call(Portal.NAME, Portal.PATH, USB, "ReleaseDevices", "asa{sv}", l, new HashMap<String, Object>()); D.log("usb: " + address + " released"); }
        catch (Dbus.Error e) { D.warn("usb: ReleaseDevices: " + e); }
    }
}
