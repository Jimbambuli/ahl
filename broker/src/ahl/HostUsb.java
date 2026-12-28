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

/** The desktop's USB devices for UsbService (USB portal): UsbHostManager's Portal (frameworks/base usb-devices-of-a-portal) on xdg-desktop-portal's org.freedesktop.portal.Usb over the desktop bridge. UsbService runs with FEATURE_USB_HOST only, which device-world.sh declares when the portal had a device at the start. */
final class HostUsb implements UsbHostManager.Portal {
    private static final String USB = "org.freedesktop.portal.Usb";
    private Dbus bus;
    private UsbHostManager.PortalListener listener;
    private String session;
    private final Map<String, Map<String, Object>> devices = new HashMap<>();
    private final Map<String, String> ids = new HashMap<>();
    private final Set<String> hubs = new HashSet<>();
    private final Map<String, ParcelFileDescriptor> fds = new HashMap<>();
    private final Map<String, Ask> asked = new HashMap<>();
    private final android.os.Handler timer = com.android.internal.os.BackgroundThread.getHandler();

    private static final class Ask {
        final String address, id;
        final List<Consumer<ParcelFileDescriptor>> waiters = new ArrayList<>();
        String request;
        boolean ended;
        Ask(String address, String id) { this.address = address; this.id = id; }
    }
    private int tokens;
    // not on the bus' thread, which serves all of the desktop: a portal that hangs would hold it
    private final java.util.concurrent.ExecutorService portal = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "usb-portal"); t.setDaemon(true); return t; });

    @Override public void start(UsbHostManager.PortalListener l) {
        listener = l;
        try {
            bus = Dbus.session();
            bus.subscribe(Portal.NAME, Portal.PATH, USB, "DeviceEvents", (path, itf, member, a) -> events((String) a[0], a[1]));
            bus.watch(Portal.NAME, false, present -> portal.execute(() -> { synchronized (this) { gone(); if (present) open(); } }));   // each time another portal or another connection to it
        } catch (Dbus.Error e) { D.warn("usb: no session bus: " + e); }
    }

    /** a portal session; its first DeviceEvents may come before the call returns: its path is the one the portal makes of the token */
    private void open() {
        if (session != null) return;
        String token = "ahlusb" + ++tokens;
        session = Portal.PATH + "/session/" + bus.uniqueName().substring(1).replace('.', '_') + "/" + token;
        Map<String, Object> o = new HashMap<>();
        o.put("session_handle_token", new Dbus.Var("s", token));
        try { bus.call(Portal.NAME, Portal.PATH, USB, "CreateSession", "a{sv}", o); D.log("usb: a session of the USB portal"); }
        catch (Dbus.Error e) {
            D.warn("usb: CreateSession: " + e);
            session = null;
            if (e.passing()) D.thread("usb-again", () -> {
                android.os.SystemClock.sleep(AGAIN_MS);
                synchronized (this) { if (session == null) open(); }
            });
        }
    }
    private static final long AGAIN_MS = 10_000;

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
        for (Object[] e : ev) {
            if ("remove".equals(e[0])) continue;
            devices.put((String) e[1], (Map<String, Object>) e[2]);
            Object parent = ((Map<String, Object>) e[2]).get("parent");
            if (parent instanceof String) hubs.add((String) parent);
            else hubs.add((String) e[1]);
        }
        for (Object[] e : ev) {
            String id = (String) e[1];
            if ("remove".equals(e[0])) {
                devices.remove(id); hubs.remove(id);
                for (Map.Entry<String, String> a : new ArrayList<>(ids.entrySet())) if (a.getValue().equals(id)) removed(a.getKey());
            }
        }
        for (String h : hubs) for (Map.Entry<String, String> a : new ArrayList<>(ids.entrySet())) if (a.getValue().equals(h)) removed(a.getKey());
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
        if (a != null) { a.waiters.add(result); return; }
        asked.put(address, a = new Ask(address, id)); a.waiters.add(result);
        Map<String, Object> opt = new HashMap<>();
        opt.put("writable", new Dbus.Var("b", Boolean.TRUE.equals(devices.get(id).get("writable"))));
        List<Object[]> want = new ArrayList<>();
        want.add(new Object[] {id, opt});
        final Ask ask = a;
        try {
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

    private void end(Ask ask, ParcelFileDescriptor fd, String why) {
        if (ask.ended) return;
        ask.ended = true;
        asked.remove(ask.address, ask);
        timer.removeCallbacksAndMessages(ask);
        D.log("usb: " + ask.address + ": " + why + " (" + ask.waiters.size() + " waiting)");
        for (Consumer<ParcelFileDescriptor> c : ask.waiters) {
            ParcelFileDescriptor d = fd == null ? null : dup(fd);
            new Thread(() -> c.accept(d), "usb-acquired").start();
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
