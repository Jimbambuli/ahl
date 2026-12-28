package ahl;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;

/** The host's networks as the broker sees them (the network-agent side of ConnectivityService): every interface with an address is a network of its own, as each NetworkAgent is on a device. From NetworkManager on the system bus, else from the kernel. */
final class HostNetwork {
    /** One network. transport: "wifi", "ethernet", "cellular", "bluetooth", "vpn". path: its identity (NetworkManager's active connection, or "netlink IFACE"); dflt: the default network. */
    static final class State {
        String transport, path, iface, gateway4, gateway6;
        boolean internet, validated, portal, metered, dflt;
        int mtu;
        int connectivity = -1;
        String checkUri;
        // Wi-Fi: the access point NetworkManager's device is on: SSID (bytes), BSSID, signal strength (percent), frequency (MHz), bit rate (kbit/s), security flags; else null / -1
        byte[] ssid;
        String bssid;
        int strength = -1, frequency = -1, bitrate = -1;
        int flags, wpaFlags, rsnFlags;
        int savedId = -1, lease = -1;
        String dhcpServer;
        long metric = Long.MAX_VALUE;
        final List<String[]> addrs = new ArrayList<>();
        final List<String> dns = new ArrayList<>(), domains = new ArrayList<>();
        boolean same(State o) { return o != null && String.valueOf(transport).equals(String.valueOf(o.transport)) && String.valueOf(path).equals(String.valueOf(o.path)); }
        @Override public String toString() {
            StringBuilder a = new StringBuilder();
            for (String[] x : addrs) a.append(x[0]).append('/').append(x[1]).append(' ');
            return transport + " " + iface + (ssid != null ? " ssid=" + new String(ssid, java.nio.charset.StandardCharsets.UTF_8) + " bssid=" + bssid : "") + (dflt ? " default" : "") + " internet=" + internet + " validated=" + validated + " portal=" + portal
                    + " metered=" + metered + " addrs=" + a.toString().trim() + " gw=" + gateway4 + "," + gateway6 + " dns=" + dns + " mtu=" + mtu;
        }
    }
    interface Listener { void changed(List<State> nets); }

    static final String NM = "org.freedesktop.NetworkManager", NMP = "/org/freedesktop/NetworkManager";
    boolean netlink;
    volatile List<State> nets;   // null: not read yet

    static String gdbus(String... a) {
        List<String> cmd = new ArrayList<>(List.of("gdbus", "call"));
        cmd.addAll(List.of(a));
        try {
            Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            String out = new String(p.getInputStream().readAllBytes());
            if (!p.waitFor(5, TimeUnit.SECONDS) || p.exitValue() != 0) return null;
            return out;
        } catch (Exception e) { return null; }
    }
    static String prop(String all, String name) {
        if (all == null) return null;
        int i = all.indexOf("'" + name + "': <");
        if (i < 0) return null;
        i += name.length() + 5;
        int depth = 1;
        for (int j = i; j < all.length(); j++) {
            char c = all.charAt(j);
            if (c == '<') depth++;
            else if (c == '>' && --depth == 0) return all.substring(i, j);
        }
        return null;
    }
    @SuppressWarnings("unchecked") static List<Map<String, Object>> maps(Object v) { return v == null ? List.of() : (List<Map<String, Object>>) v; }
    @SuppressWarnings("unchecked") static List<Object> list(Object v) { return v == null ? List.of() : (List<Object>) v; }
    static int num(Object v) { return v instanceof Number ? ((Number) v).intValue() : -1; }
    static String str(Object v) { return v instanceof String && !((String) v).isEmpty() ? (String) v : null; }

    /** The networks now. What does not answer keeps the state known of it, and is read again soon: only a network that has gone may end the apps' connections over it, as a device's Wi-Fi keeps its agent until it is disconnected. */
    List<State> read() {
        List<State> r = new ArrayList<>();
        Map<String, Object> nm;
        try {
            if (bus == null) bus = Dbus.system();
            nm = bus.getAll(NM, NMP, NM);
        } catch (Dbus.Error e) {
            netlink = e.name.endsWith(".AccessDenied") || !running();   // (refused to AHL: as without it)
            if (netlink) return readKernel();
            D.warn("broker: net: NetworkManager does not answer, the networks stay as they are: " + e);
            again();
            return nets != null ? nets : readKernel();
        }
        netlink = false;
        int st = num(nm.get("State")), conn = num(nm.get("Connectivity"));
        if (st < 50) return r;
        String primary = str(nm.get("PrimaryConnection"));
        List<Object> active = new ArrayList<>(list(nm.get("ActiveConnections")));
        if (primary != null && !primary.equals("/") && !active.contains(primary)) active.add(0, primary);
        for (Object ac : active) {
            State s;
            try { s = readActive((String) ac, ac.equals(primary), st, conn, num(nm.get("Metered"))); }
            catch (Dbus.Error | java.net.UnknownHostException e) {
                if (!active((String) ac)) continue;   // it ended since the list was made
                D.warn("broker: net: " + ac + " not read, stays as it is: " + e);
                s = known((String) ac);
                again();
            }
            if (s != null) { s.checkUri = str(nm.get("ConnectivityCheckUri")); r.add(s); }
        }
        return r;
    }

    private State known(String path) {
        if (nets != null) for (State s : nets) if (path.equals(s.path)) return s;
        return null;
    }

    /** NetworkManager is on the bus */
    private boolean running() {
        try { return bus != null && Boolean.TRUE.equals(bus.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner", "s", NM)[0]); }
        catch (Dbus.Error e) { return false; }
    }

    /** NetworkManager has the active connection, also one that does not answer */
    private boolean active(String path) {
        try {
            int st = num(bus.getAll(NM, path, NM + ".Connection.Active").get("State"));
            return st < 0 || st == 2;
        } catch (Dbus.Error e) { return !e.name.matches(".*\\.Unknown(Object|Method|Interface)"); }
    }

    private static final int AGAIN_S = 5;
    private static final java.util.concurrent.ScheduledExecutorService AGAIN = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "networks again"); t.setDaemon(true); return t; });
    private boolean waits;
    private synchronized void again() {
        if (waits) return;
        waits = true;
        AGAIN.schedule(() -> {
            synchronized (this) { waits = false; }
            try { check(); } catch (RuntimeException e) { D.warn("broker: net: " + e); }
        }, AGAIN_S, TimeUnit.SECONDS);
    }
    State readActive(String path, boolean primary, int st, int conn, int managerMetered) throws Dbus.Error, java.net.UnknownHostException {
        Map<String, Object> ac = bus.getAll(NM, path, NM + ".Connection.Active");
        int acState = num(ac.get("State"));
        if (acState >= 0 && acState != 2) return null;
        String type = str(ac.get("Type"));
        State s = new State();
        s.path = path; s.dflt = primary;
        s.transport = type == null ? "ethernet" : type.equals("802-11-wireless") ? "wifi" : type.equals("gsm") || type.equals("cdma") ? "cellular"
                : type.equals("bluetooth") ? "bluetooth" : type.equals("vpn") || type.equals("wireguard") || type.equals("tun") ? "vpn" : "ethernet";
        int met = -1, dc = -1;
        List<Object> devs = list(ac.get("Devices"));
        if (!devs.isEmpty()) {
            Map<String, Object> dev = bus.getAll(NM, (String) devs.get(0), NM + ".Device");
            s.iface = str(dev.get("IpInterface"));
            if (s.iface == null) s.iface = str(dev.get("Interface"));
            s.mtu = num(dev.get("Mtu"));
            met = num(dev.get("Metered"));
            dc = Math.max(num(dev.get("Ip4Connectivity")), num(dev.get("Ip6Connectivity")));
            if (s.transport.equals("wifi")) wireless(s, (String) devs.get(0));
        }
        if (s.iface == null || s.iface.equals("lo") || "loopback".equals(type)) return null;
        for (String v : new String[] {"4", "6"}) {
            String cp = str(ac.get("Ip" + v + "Config"));
            if (cp == null || cp.equals("/")) continue;
            Map<String, Object> ip = bus.getAll(NM, cp, NM + ".IP" + v + "Config");
            for (Map<String, Object> a : maps(ip.get("AddressData"))) s.addrs.add(new String[] {(String) a.get("address"), String.valueOf(a.get("prefix"))});
            String gw = str(ip.get("Gateway"));
            if (v.equals("4")) {
                s.gateway4 = gw;
                for (Map<String, Object> a : maps(ip.get("NameserverData"))) s.dns.add((String) a.get("address"));
            } else {
                s.gateway6 = gw;
                for (Object a : list(ip.get("Nameservers"))) s.dns.add(java.net.InetAddress.getByAddress((byte[]) a).getHostAddress());
            }
            for (String k : new String[] {"Searches", "Domains"}) for (Object dom : list(ip.get(k))) if (!s.domains.contains(dom)) s.domains.add((String) dom);
        }
        if (s.addrs.isEmpty()) return null;
        String saved = str(ac.get("Connection")), dhcp = str(ac.get("Dhcp4Config"));
        if (saved != null && saved.matches(".*/Settings/[0-9]+")) s.savedId = Integer.parseInt(saved.substring(saved.lastIndexOf('/') + 1));
        if (dhcp != null && !dhcp.equals("/")) try {
            @SuppressWarnings("unchecked") Map<String, Object> o = (Map<String, Object>) bus.getAll(NM, dhcp, NM + ".DHCP4Config").get("Options");
            if (o != null) {
                s.dhcpServer = str(o.get("dhcp_server_identifier"));
                try { s.lease = Integer.parseInt(String.valueOf(o.get("dhcp_lease_time"))); } catch (NumberFormatException e) {}
            }
        } catch (Dbus.Error e) {}
        if (met < 0 && primary) met = managerMetered;
        s.metered = met == 1 || met == 3;
        // internet: a gateway while NetworkManager is CONNECTED_SITE or CONNECTED_GLOBAL. Validated: NM_CONNECTIVITY_FULL of the device (else of the host); UNKNOWN (checking disabled) with CONNECTED_GLOBAL counts as validated
        s.internet = st >= 60 && (primary || s.gateway4 != null || s.gateway6 != null);
        int c = dc > 0 && !primary ? dc : conn;
        s.validated = s.internet && (c == 4 || (c <= 0 && st == 70));
        s.portal = c == 2;
        s.connectivity = c;
        return s;
    }

    private void wireless(State s, String dev) throws Dbus.Error {
        Map<String, Object> w = bus.getAll(NM, dev, NM + ".Device.Wireless");
        s.bitrate = num(w.get("Bitrate"));
        String ap = str(w.get("ActiveAccessPoint"));
        if (ap == null || ap.equals("/")) return;
        Map<String, Object> a = bus.getAll(NM, ap, NM + ".AccessPoint");
        if (a.get("Ssid") instanceof byte[]) s.ssid = (byte[]) a.get("Ssid");
        s.bssid = str(a.get("HwAddress"));
        s.strength = num(a.get("Strength"));
        s.frequency = num(a.get("Frequency"));
        s.flags = Math.max(num(a.get("Flags")), 0); s.wpaFlags = Math.max(num(a.get("WpaFlags")), 0); s.rsnFlags = Math.max(num(a.get("RsnFlags")), 0);
    }

    static Map<String, String[]> defaultRoutes(boolean v6) {
        Map<String, String[]> r = new java.util.HashMap<>();
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Path.of(v6 ? "/proc/net/ipv6_route" : "/proc/net/route"))) {
                String[] f = l.trim().split("\\s+");
                String iface, gw; long m; int flags;
                if (v6) {
                    if (f.length < 10 || !f[0].matches("0{32}") || !f[1].equals("00")) continue;
                    iface = f[9]; m = Long.parseLong(f[5], 16); flags = Integer.parseInt(f[8], 16);
                    gw = f[4].matches("0{32}") ? null : java.net.InetAddress.getByAddress(hex(f[4])).getHostAddress();
                } else {
                    if (f.length < 8 || !f[1].equals("00000000") || !f[7].equals("00000000")) continue;
                    iface = f[0]; m = Long.parseLong(f[6]); flags = Integer.parseInt(f[3], 16);
                    byte[] g = hex(f[2]);
                    gw = java.net.InetAddress.getByAddress(new byte[] {g[3], g[2], g[1], g[0]}).getHostAddress();
                    if (gw.equals("0.0.0.0")) gw = null;
                }
                if ((flags & 1) == 0 || (flags & 0x200) != 0 || iface.equals("lo")) continue;
                String[] old = r.get(iface);
                if (old == null || m < Long.parseLong(old[1])) r.put(iface, new String[] {gw, String.valueOf(m)});
            }
        } catch (Exception e) { return r; }
        return r;
    }
    static byte[] hex(String h) {
        byte[] b = new byte[h.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(h.substring(2 * i, 2 * i + 2), 16);
        return b;
    }
    static String lowest(Map<String, String[]> routes) {
        String best = null;
        long m = Long.MAX_VALUE;
        for (Map.Entry<String, String[]> e : routes.entrySet()) {
            long x = Long.parseLong(e.getValue()[1]);
            if (best == null || x < m || (x == m && e.getKey().compareTo(best) < 0)) { m = x; best = e.getKey(); }
        }
        return best;
    }

    /** The interface the kernel routes an unbound socket to the internet through, rules included (a VPN routing everything in a table of its own): a connected UDP socket's source address (no packet is sent). */
    static String routed(String probe) {
        try (java.net.DatagramSocket d = new java.net.DatagramSocket(0, java.net.InetAddress.getByName(probe.contains(":") ? "::" : "0.0.0.0"))) {
            d.connect(java.net.InetAddress.getByName(probe), 53);
            java.net.InetAddress a = d.getLocalAddress();
            if (a == null || a.isAnyLocalAddress()) return null;
            java.net.NetworkInterface ni = java.net.NetworkInterface.getByInetAddress(a);
            return ni == null || ni.isLoopback() ? null : ni.getName();
        } catch (Exception e) { return null; }
    }

    static List<State> readKernel() {
        List<State> r = new ArrayList<>();
        Map<String, String[]> r4 = defaultRoutes(false), r6 = defaultRoutes(true);
        String def = routed("198.18.0.1");
        if (def == null) def = routed("2001:2::1");
        if (def == null) def = lowest(r4);
        if (def == null) def = lowest(r6);
        java.util.Enumeration<java.net.NetworkInterface> all;
        try { all = java.net.NetworkInterface.getNetworkInterfaces(); }
        catch (java.net.SocketException e) { D.warn("broker: net: " + e); return r; }
        while (all != null && all.hasMoreElements()) {
            java.net.NetworkInterface ni = all.nextElement();
            State s = new State();
            try {
                if (!ni.isUp() || ni.isLoopback()) continue;
                s.mtu = ni.getMTU();
            } catch (java.net.SocketException e) { continue; }
            boolean global = false;
            for (java.net.InterfaceAddress a : ni.getInterfaceAddresses()) {
                java.net.InetAddress x = a.getAddress();
                global |= !x.isLinkLocalAddress();
                String h = x.getHostAddress();
                int pct = h.indexOf('%');
                s.addrs.add(new String[] {pct < 0 ? h : h.substring(0, pct), String.valueOf(a.getNetworkPrefixLength())});
            }
            if (!global) continue;
            String name = ni.getName();
            s.iface = name;
            s.path = "netlink " + name;
            java.io.File sys = new java.io.File("/sys/class/net", name);
            String devtype = "";
            try { for (String l : java.nio.file.Files.readAllLines(new java.io.File(sys, "uevent").toPath())) if (l.startsWith("DEVTYPE=")) devtype = l.substring(8); }
            catch (Exception e) {}
            s.transport = new java.io.File(sys, "wireless").exists() || devtype.equals("wlan") ? "wifi" : devtype.equals("wwan") ? "cellular"
                    : devtype.equals("wireguard") || tun(sys) || name.startsWith("tun") || name.startsWith("wg") ? "vpn" : "ethernet";
            if (r4.containsKey(name)) s.gateway4 = r4.get(name)[0];
            if (r6.containsKey(name)) s.gateway6 = r6.get(name)[0];
            s.internet = s.validated = r4.containsKey(name) || r6.containsKey(name) || name.equals(def);
            for (Map<String, String[]> m : List.of(r4, r6)) if (m.containsKey(name)) s.metric = Math.min(s.metric, Long.parseLong(m.get(name)[1]));
            s.dflt = name.equals(def);
            if (s.dflt) resolvConf(s);
            r.add(s);
        }
        r.sort((a, b) -> a.dflt != b.dflt ? (a.dflt ? -1 : 1) : a.metric != b.metric ? Long.compare(a.metric, b.metric) : a.iface.compareTo(b.iface));
        return r;
    }
    static boolean tun(java.io.File sys) {
        try { return (Integer.decode(java.nio.file.Files.readString(new java.io.File(sys, "tun_flags").toPath()).trim()) & 0x0001) != 0; }
        catch (Exception e) { return false; }
    }
    static void resolvConf(State s) {
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Path.of("/etc/resolv.conf"))) {
                String[] f = l.trim().split("\\s+");
                if (f.length >= 2 && f[0].equals("nameserver")) s.dns.add(f[1]);
                else if (f[0].equals("search") || f[0].equals("domain"))
                    for (int i = 1; i < f.length; i++) if (!s.domains.contains(f[i])) s.domains.add(f[i]);
            }
        } catch (Exception e) {}
    }

    /** Changes of links, addresses and routes: a Netlink socket of the route groups; every message reads the state again. */
    private java.io.FileDescriptor nl;
    private void watchKernel() {
        try {
            nl = android.system.Os.socket(android.system.OsConstants.AF_NETLINK, android.system.OsConstants.SOCK_DGRAM | android.system.OsConstants.SOCK_CLOEXEC,
                    android.system.OsConstants.NETLINK_ROUTE);
            android.system.Os.bind(nl, (java.net.SocketAddress) Class.forName("android.system.NetlinkSocketAddress")
                    .getConstructor(int.class, int.class).newInstance(0, 0x1 | 0x10 | 0x40 | 0x100 | 0x400));
        } catch (Exception e) { D.warn("broker: net: no netlink: " + e); return; }
        java.io.FileDescriptor fd = nl;
        Thread t = new Thread(() -> {
            byte[] buf = new byte[16384];
            android.system.StructPollfd p = new android.system.StructPollfd();
            p.fd = fd; p.events = (short) android.system.OsConstants.POLLIN;
            while (true) {
                synchronized (this) { if (nl != fd) break; }
                try {
                    if (android.system.Os.poll(new android.system.StructPollfd[] {p}, 1000) <= 0) continue;
                    android.system.Os.read(fd, buf, 0, buf.length);
                    while (android.system.Os.poll(new android.system.StructPollfd[] {p}, 200) > 0) android.system.Os.read(fd, buf, 0, buf.length);
                } catch (Exception e) { D.warn("broker: net: netlink ended: " + e); break; }
                check();
            }
            try { android.system.Os.close(fd); } catch (Exception e) {}
        }, "netlink");
        t.setDaemon(true);
        t.start();
    }

    private Dbus bus;
    private Listener listener;
    /** First state now; then (until stop) every signal that changes it is handed to l. */
    synchronized void start(Listener l) {
        listener = l;
        nets = read();
        D.log("broker: net host networks (" + (netlink ? "netlink" : "NetworkManager") + "): " + nets);
        if (netlink) {
            if (bus != null) { bus.close(); bus = null; }
            watchKernel();
        } else {
            bus.subscribe(NM, null, Dbus.PROPS, "PropertiesChanged", (p, i, m, a) -> {
                if (!((String) a[0]).endsWith(".AccessPoint") && !((String) a[0]).endsWith(".Statistics")) check();
            });
            Dbus.EXEC.execute(this::check);
        }
    }
    private void check() {
        List<State> s;
        Listener l;
        synchronized (this) {
            if (listener == null) return;
            s = read();
            if (s.toString().equals(nets.toString())) return;
            nets = s; l = listener;
        }
        D.log("broker: net changed: " + s);
        l.changed(s);
    }
    synchronized void stop() {
        listener = null;
        if (bus != null) bus.close();
        bus = null;
        nl = null;
    }
}
