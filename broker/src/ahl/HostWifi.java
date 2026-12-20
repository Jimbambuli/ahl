package ahl;

import android.net.DhcpInfo;
import android.net.wifi.IExternalWifiController;
import android.net.wifi.IWifiManager;
import android.net.wifi.ScanResult;
import android.net.wifi.WifiConfiguration;
import android.net.wifi.WifiManager;
import android.net.wifi.WifiSsid;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The desktop's Wi-Fi as WifiService reports it (AHL 8.3 §8, §9; the Wi-Fi module's config_wifiExternallyManaged,
 * packages-modules-Wifi-0001): NetworkManager runs the radio, WifiService has no interface of its own. To WifiService goes
 * what NetworkManager has: the Wi-Fi state (enabled while its radio switch is on and it runs a Wi-Fi device), the connection
 * (the Wi-Fi network of NetworkAgents, the same WifiInfo as its TransportInfo) with its DHCP info, and the access points of
 * its Wi-Fi devices as scan results whenever a scan of NetworkManager's ends (LastScan); an app's scan request is a
 * RequestScan of NetworkManager; its saved Wi-Fi connections are WifiService's saved networks (getConfiguredNetworks of a
 * privileged caller, `cmd netpolicy list wifi-networks`). Without NetworkManager (the kernel's interfaces, HostNetwork): enabled while a Wi-Fi
 * interface is up, no scans. A desktop without a Wi-Fi device (none of NetworkManager's, no wireless interface) is a device
 * whose Wi-Fi is off: disabled, no scan results, no saved networks (NetworkManager may keep saved Wi-Fi connections without
 * a device; they are no networks of this one). The world reports Wi-Fi on every desktop (android.hardware.wifi, a named
 * deviation of AHL 8.3 §8: vendor/ahl/hal/README.md). Changes from Android are refused as on a managed device: the user restrictions
 * DISALLOW_CHANGE_WIFI_STATE, DISALLOW_CONFIG_WIFI and DISALLOW_ADD_WIFI_CONFIG of the system user (persistent restrictions
 * of UserManagerService: set at every start while the module takes the desktop's Wi-Fi, cleared at a start without it).
 */
final class HostWifi {
    static final String NM = HostNetwork.NM, NMP = HostNetwork.NMP, WIRELESS = NM + ".Device.Wireless", SETTINGS = NM + ".Settings";
    private final IWifiManager wifi;
    private final ExecutorService exec = Executors.newSingleThreadExecutor(r -> new Thread(r, "HostWifi"));
    private Dbus bus;                       // NetworkManager's; null: the kernel's interfaces
    private HostNetwork.State connection;   // the Wi-Fi network (NetworkAgents), or null
    private String sent = "", sentScan = "", sentSaved;
    private boolean device;                 // the desktop has a Wi-Fi device (NetworkManager's, else a wireless interface)

    /** null: no WifiService (a product without FEATURE_WIFI), or one that does not take the desktop's
     *  Wi-Fi (config_wifiExternallyManaged off). The user restrictions follow the switch: set while it is on, cleared
     *  when it is off (the restrictions of the system user's own, UserManager's base restrictions; a device policy's
     *  are its own and stay). */
    static HostWifi start(android.content.Context ctx) {
        IWifiManager w = IWifiManager.Stub.asInterface(android.os.ServiceManager.getService(android.content.Context.WIFI_SERVICE));
        if (w == null) return null;
        HostWifi h = new HostWifi(w);
        boolean managed;
        try {
            w.setExternalWifiController(new IExternalWifiController.Stub() {
                @Override public void startScan() { h.exec.execute(h::requestScan); }
            });
            managed = true;
        } catch (android.os.RemoteException | UnsupportedOperationException e) {   // the module's switch is off
            D.warn("broker: wifi: WifiService does not take the desktop's Wi-Fi: " + e);
            managed = false;
        }
        android.os.UserManager um = ctx.getSystemService(android.os.UserManager.class);
        for (String r : new String[] {android.os.UserManager.DISALLOW_CHANGE_WIFI_STATE, android.os.UserManager.DISALLOW_CONFIG_WIFI,
                android.os.UserManager.DISALLOW_ADD_WIFI_CONFIG})
            um.setUserRestriction(r, managed, android.os.UserHandle.SYSTEM);
        if (!managed) return null;
        h.exec.execute(h::open);
        return h;
    }

    private HostWifi(IWifiManager w) { wifi = w; }

    private void open() {
        try {
            bus = Dbus.system();
            bus.getAll(NM, NMP, NM);
        } catch (Dbus.Error e) {
            D.warn("broker: wifi: no NetworkManager (" + e + "): the kernel's Wi-Fi interfaces, no scans");
            if (bus != null) bus.close();
            bus = null;
        }
        if (bus != null) bus.subscribe(NM, null, Dbus.PROPS, "PropertiesChanged", (p, i, m, a) -> {
            String itf = (String) a[0];
            if (itf.equals(NM) || itf.equals(NM + ".Device") || itf.equals(WIRELESS)) exec.execute(this::report);
        });
        if (bus != null) bus.subscribe(NM, null, SETTINGS, null, (p, i, m, a) -> {
            if (m.equals("NewConnection") || m.equals("ConnectionRemoved")) exec.execute(this::saved);
        });
        if (bus != null) bus.subscribe(NM, null, SETTINGS + ".Connection", "Updated", (p, i, m, a) -> exec.execute(this::saved));
        report();   // the device first: the saved networks are its
        if (sentSaved == null) saved();
    }

    /** The Wi-Fi network NetworkAgents has (null: none); from its thread. */
    void connection(HostNetwork.State s) {
        exec.execute(() -> { connection = s; report(); });
    }

    /** NetworkManager's Wi-Fi devices (Device.Wireless, DeviceType 2) with their State; empty without NetworkManager. */
    private List<Map<String, Object>> devices() throws Dbus.Error {
        List<Map<String, Object>> r = new ArrayList<>();
        for (Object d : (Object[]) toArray(bus.call(NM, NMP, NM, "GetDevices", "")[0])) {
            Map<String, Object> dev = bus.getAll(NM, (String) d, NM + ".Device");
            if (HostNetwork.num(dev.get("DeviceType")) != 2) continue;
            dev.put("path", d);
            r.add(dev);
        }
        return r;
    }
    private static Object toArray(Object v) { return v instanceof List ? ((List<?>) v).toArray() : v; }

    /** The state now to WifiService, if it changed: state, connection, DHCP info; and the scan results, if they changed. */
    private void report() {
        int state = WifiManager.WIFI_STATE_DISABLED;
        List<ScanResult> scan = new ArrayList<>();
        StringBuilder scanKey = new StringBuilder();
        boolean any = false;
        try {
            if (bus != null) {
                Map<String, Object> nm = bus.getAll(NM, NMP, NM);
                boolean radio = !Boolean.FALSE.equals(nm.get("WirelessEnabled")) && !Boolean.FALSE.equals(nm.get("WirelessHardwareEnabled"));
                List<Map<String, Object>> devs = devices();
                any = !devs.isEmpty();
                for (Map<String, Object> dev : devs) {
                    if (!radio || HostNetwork.num(dev.get("State")) < 30) continue;   // NM_DEVICE_STATE_DISCONNECTED and above: run by it
                    state = WifiManager.WIFI_STATE_ENABLED;
                    Map<String, Object> w = bus.getAll(NM, (String) dev.get("path"), WIRELESS);
                    scanKey.append(dev.get("path")).append(' ').append(w.get("LastScan")).append(' ');
                    for (Object ap : (Object[]) toArray(w.get("AccessPoints"))) {
                        try { scan.add(scanResult(bus.getAll(NM, (String) ap, NM + ".AccessPoint"))); }
                        catch (Dbus.Error e) {}   // gone just now
                    }
                }
            } else {
                for (java.io.File n : listNet()) if (wireless(n)) { any = true; if (up(n)) state = WifiManager.WIFI_STATE_ENABLED; }
            }
        } catch (Dbus.Error e) { D.warn("broker: wifi: " + e); return; }   // it changes just now: a signal follows
        if (any != device) {   // a Wi-Fi device came or went: the saved networks are its or none
            device = any;
            D.log("broker: wifi: device " + any);
            saved();
        }
        HostNetwork.State c = state == WifiManager.WIFI_STATE_ENABLED ? connection : null;
        String key = state + " " + c;
        try {
            if (!key.equals(sent)) {
                wifi.updateExternalWifiState(state, c == null ? null : NetworkAgents.wifiInfo(c), c == null ? null : dhcpInfo(c));
                D.log("broker: wifi: state " + state + " connection " + (c == null ? null : c.iface));
                sent = key;
            }
            String sk = scanKey.toString();
            if (state == WifiManager.WIFI_STATE_ENABLED && !sk.equals(sentScan)) {   // a scan of NetworkManager's ended
                wifi.updateExternalScanResults(scan, true);
                D.log("broker: wifi: scan results " + scan.size());
                sentScan = sk;
            } else if (state != WifiManager.WIFI_STATE_ENABLED) sentScan = "";
        } catch (android.os.RemoteException e) { D.warn("broker: wifi: " + e); }
    }

    /** NetworkManager's saved Wi-Fi connections (Settings, type 802-11-wireless) to WifiService as its saved networks, if
     *  they changed: none without NetworkManager or without a Wi-Fi device (Wi-Fi off). */
    private void saved() {
        List<WifiConfiguration> r = new ArrayList<>();
        StringBuilder key = new StringBuilder();
        if (bus != null && device) try {
            for (Object c : (Object[]) toArray(bus.call(NM, NMP + "/Settings", SETTINGS, "ListConnections", "")[0])) {
                @SuppressWarnings("unchecked") Map<String, Map<String, Object>> s =
                        (Map<String, Map<String, Object>>) bus.call(NM, (String) c, SETTINGS + ".Connection", "GetSettings", "")[0];
                WifiConfiguration w = configuration((String) c, s);
                if (w == null) continue;
                r.add(w);
                key.append(c).append(' ').append(w.SSID).append(' ').append(s.get("802-11-wireless-security") == null ? null : s.get("802-11-wireless-security").get("key-mgmt"))
                        .append(' ').append(w.meteredOverride).append(' ').append(w.hiddenSSID).append('\n');
            }
        } catch (Dbus.Error | RuntimeException e) { D.warn("broker: wifi: saved networks: " + e); }   // changes just now: a signal follows
        if (key.toString().equals(sentSaved)) return;
        try {
            wifi.updateExternalSavedNetworks(r);
            D.log("broker: wifi: saved networks " + r.size());
            sentSaved = key.toString();
        } catch (android.os.RemoteException e) { D.warn("broker: wifi: " + e); }
    }

    /** A saved connection of NetworkManager (GetSettings, no secrets) as WifiService's saved network, or null if it is no
     *  Wi-Fi connection of a station (802-11-wireless mode infrastructure): the SSID, the network id its number in
     *  NetworkManager's settings (.../Settings/N, as the connection's WifiInfo has it: NetworkAgents), the security type from
     *  its key management (802-11-wireless-security key-mgmt: none WEP, wpa-psk PSK, sae SAE, owe OWE, wpa-eap and ieee8021x
     *  EAP, wpa-eap-suite-b-192 EAP Suite B; no section: open), hidden, metered (connection.metered 1 yes, 2 no, else none). */
    static WifiConfiguration configuration(String path, Map<String, Map<String, Object>> s) {
        Map<String, Object> con = s.get("connection"), wl = s.get("802-11-wireless"), sec = s.get("802-11-wireless-security");
        if (con == null || wl == null || !"802-11-wireless".equals(HostNetwork.str(con.get("type")))) return null;
        String mode = HostNetwork.str(wl.get("mode"));
        if (mode != null && !mode.equals("infrastructure")) return null;   // an access point or ad hoc network of the desktop's own
        if (!(wl.get("ssid") instanceof byte[])) return null;
        WifiConfiguration w = new WifiConfiguration();
        w.SSID = WifiSsid.fromBytes((byte[]) wl.get("ssid")).toString();
        if (path.matches(".*/Settings/[0-9]+")) w.networkId = Integer.parseInt(path.substring(path.lastIndexOf('/') + 1));
        String km = sec == null ? null : HostNetwork.str(sec.get("key-mgmt"));
        w.setSecurityParams(km == null ? WifiConfiguration.SECURITY_TYPE_OPEN
                : km.equals("none") ? WifiConfiguration.SECURITY_TYPE_WEP
                : km.equals("wpa-psk") ? WifiConfiguration.SECURITY_TYPE_PSK
                : km.equals("sae") ? WifiConfiguration.SECURITY_TYPE_SAE
                : km.equals("owe") ? WifiConfiguration.SECURITY_TYPE_OWE
                : km.equals("wpa-eap-suite-b-192") ? WifiConfiguration.SECURITY_TYPE_EAP_WPA3_ENTERPRISE_192_BIT
                : WifiConfiguration.SECURITY_TYPE_EAP);
        w.hiddenSSID = Boolean.TRUE.equals(wl.get("hidden"));
        int metered = HostNetwork.num(con.get("metered"));
        w.meteredOverride = metered == 1 ? WifiConfiguration.METERED_OVERRIDE_METERED
                : metered == 2 ? WifiConfiguration.METERED_OVERRIDE_NOT_METERED : WifiConfiguration.METERED_OVERRIDE_NONE;
        return w;
    }

    /** An app's startScan (WifiService's throttling and permission checks passed): NetworkManager's RequestScan on its Wi-Fi
     *  devices. Its results come with the next LastScan; a refused request (NetworkManager scans just now or did shortly
     *  before, polkit) is a failed scan, as a scan the driver refuses on a device. */
    private void requestScan() {
        boolean asked = false;
        if (bus != null) try {
            for (Map<String, Object> dev : devices()) {
                if (HostNetwork.num(dev.get("State")) < 30) continue;
                try { bus.call(NM, (String) dev.get("path"), WIRELESS, "RequestScan", "a{sv}", new java.util.HashMap<String, Object>()); asked = true; }
                catch (Dbus.Error e) { D.warn("broker: wifi: RequestScan " + dev.get("path") + ": " + e); }
            }
        } catch (Dbus.Error e) { D.warn("broker: wifi: " + e); }
        D.log("broker: wifi: scan requested: " + asked);
        if (!asked) try { wifi.updateExternalScanResults(null, false); } catch (android.os.RemoteException e) { D.warn("broker: wifi: " + e); }
    }

    /** An access point of NetworkManager as WifiScanner's result would be: SSID, BSSID, RSSI (from its strength, as
     *  NetworkAgents), frequency, channel width (its Bandwidth), last seen (CLOCK_BOOTTIME, µs), and the capabilities string
     *  as the Wi-Fi module builds it from the access point's information elements (InformationElementUtil.Capabilities). */
    static ScanResult scanResult(Map<String, Object> a) {
        ScanResult r = new ScanResult();
        if (a.get("Ssid") instanceof byte[]) r.setWifiSsid(WifiSsid.fromBytes((byte[]) a.get("Ssid")));
        String bssid = HostNetwork.str(a.get("HwAddress"));
        r.BSSID = bssid == null ? null : bssid.toLowerCase(java.util.Locale.ROOT);
        int strength = HostNetwork.num(a.get("Strength"));
        r.level = -100 + Math.min(Math.max(strength, 0), 100) * 60 / 100;
        r.frequency = Math.max(HostNetwork.num(a.get("Frequency")), 0);
        int bw = HostNetwork.num(a.get("Bandwidth"));   // MHz, NetworkManager 1.46 and later
        r.channelWidth = bw >= 320 ? ScanResult.CHANNEL_WIDTH_320MHZ : bw >= 160 ? ScanResult.CHANNEL_WIDTH_160MHZ
                : bw >= 80 ? ScanResult.CHANNEL_WIDTH_80MHZ : bw >= 40 ? ScanResult.CHANNEL_WIDTH_40MHZ : ScanResult.CHANNEL_WIDTH_20MHZ;
        int seen = HostNetwork.num(a.get("LastSeen"));
        if (seen >= 0) r.timestamp = seen * 1_000_000L;
        r.capabilities = capabilities(Math.max(HostNetwork.num(a.get("Flags")), 0), Math.max(HostNetwork.num(a.get("WpaFlags")), 0),
                Math.max(HostNetwork.num(a.get("RsnFlags")), 0), HostNetwork.num(a.get("Mode")));
        return r;
    }

    /** InformationElementUtil.Capabilities.generateCapabilitiesString from NetworkManager's flags: NM80211ApFlags (PRIVACY 0x1),
     *  NM80211ApSecurityFlags of the WPA and the RSN element (pairwise WEP40 0x1, WEP104 0x2, TKIP 0x4, CCMP 0x8; key
     *  management PSK 0x100, 802.1X 0x200, SAE 0x400, OWE 0x800, OWE_TM 0x1000, EAP_SUITE_B_192 0x2000), NM80211Mode (1 adhoc,
     *  2 infrastructure). */
    static String capabilities(int flags, int wpa, int rsn, int mode) {
        StringBuilder b = new StringBuilder();
        if (wpa == 0 && rsn == 0 && (flags & 1) != 0) b.append("[WEP]");
        if (wpa != 0) b.append(protocol("WPA", wpa));
        if (rsn != 0) {
            String cap = protocol("RSN", rsn);
            // the duplicate "WPA2" entry of RSN with PSK or EAP (not Suite B); with SAE only its first key management
            if (!cap.contains("EAP_SUITE_B_192") && (cap.contains("RSN-EAP") || cap.contains("RSN-PSK"))) {
                String km = keyManagement(rsn);
                if (cap.contains("SAE")) km = km.split("\\+")[0];
                b.append("[WPA2-").append(km).append(ciphers(rsn)).append(']');
            }
            b.append(cap);
        }
        if (mode == 2) b.append("[ESS]");
        if (mode == 1) b.append("[IBSS]");
        return b.toString();
    }
    private static String protocol(String name, int f) {
        String km = keyManagement(f);
        return "[" + name + (km.isEmpty() ? "" : "-" + km) + ciphers(f) + "]";
    }
    private static String keyManagement(int f) {
        List<String> k = new ArrayList<>();
        if ((f & 0x100) != 0) k.add("PSK");
        if ((f & 0x200) != 0) k.add("EAP/SHA1");
        if ((f & 0x400) != 0) k.add("SAE");
        if ((f & 0x800) != 0) k.add("OWE");
        if ((f & 0x1000) != 0) k.add("OWE_TRANSITION");
        if ((f & 0x2000) != 0) k.add("EAP_SUITE_B_192");
        return String.join("+", k);
    }
    private static String ciphers(int f) {
        List<String> c = new ArrayList<>();
        if ((f & 0x8) != 0) c.add("CCMP-128");
        if ((f & 0x4) != 0) c.add("TKIP");
        return c.isEmpty() ? "" : "-" + String.join("+", c);
    }

    /** WifiService's DhcpInfo of a connection (WifiServiceImpl.getDhcpInfo): IPv4 address, gateway, the first two IPv4 DNS
     *  servers, the DHCP server and the lease in seconds, each address as an int in the network's byte order
     *  (Inet4AddressUtils.inet4AddressToIntHTL). */
    static DhcpInfo dhcpInfo(HostNetwork.State s) {
        DhcpInfo d = new DhcpInfo();
        for (String[] a : s.addrs) if (!a[0].contains(":")) { d.ipAddress = v4(a[0]); break; }
        if (s.gateway4 != null) d.gateway = v4(s.gateway4);
        int n = 0;
        for (String dns : s.dns) {
            if (dns.contains(":")) continue;
            if (n == 0) d.dns1 = v4(dns); else d.dns2 = v4(dns);
            if (++n > 1) break;
        }
        if (s.dhcpServer != null) d.serverAddress = v4(s.dhcpServer);
        if (s.lease >= 0) d.leaseDuration = s.lease;
        return d;
    }
    private static int v4(String a) {
        InetAddress x = android.net.InetAddresses.parseNumericAddress(a);
        if (!(x instanceof Inet4Address)) return 0;
        byte[] b = x.getAddress();
        return (b[0] & 0xff) | (b[1] & 0xff) << 8 | (b[2] & 0xff) << 16 | (b[3] & 0xff) << 24;
    }

    private static java.io.File[] listNet() {
        java.io.File[] f = new java.io.File("/sys/class/net").listFiles();
        return f == null ? new java.io.File[0] : f;
    }
    /** A Wi-Fi interface, as HostNetwork and device-world.sh tell one: /sys/class/net/NAME/wireless or DEVTYPE=wlan. */
    private static boolean wireless(java.io.File n) {
        if (new java.io.File(n, "wireless").exists()) return true;
        try { return java.nio.file.Files.readAllLines(new java.io.File(n, "uevent").toPath()).contains("DEVTYPE=wlan"); }
        catch (java.io.IOException e) { return false; }
    }
    /** IFF_UP of the interface's flags. */
    private static boolean up(java.io.File n) {
        try { return (Integer.decode(java.nio.file.Files.readString(new java.io.File(n, "flags").toPath()).trim()) & 1) != 0; }
        catch (Exception e) { return false; }
    }
}
