package ahl;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.InetAddresses;
import android.net.IpPrefix;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkAgent;
import android.net.NetworkAgentConfig;
import android.net.NetworkCapabilities;
import android.net.NetworkProvider;
import android.net.NetworkRequest;
import android.net.NetworkScore;
import android.net.RouteInfo;
import android.os.Handler;
import android.os.HandlerThread;
import java.io.File;
import java.net.InetAddress;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The desktop's networks as NetworkAgents of a NetworkProvider (AHL 8.3 §9: ConnectivityService unchanged, a NetworkAgent maps
 * NetworkManager), as a device's Wi-Fi or Ethernet service registers its networks with the unchanged ConnectivityService; a
 * Wi-Fi network with its WifiInfo as TransportInfo (WifiService runs without a Wi-Fi interface of its own: the desktop's
 * NetworkManager runs the device). The state comes from the desktop side: NetworkManager over the system bus through the desktop bridge,
 * else the kernel's interfaces (HostNetwork). Each network of the host (an active connection of NetworkManager) is an agent
 * of its own: a new one appears -> a new agent (ConnectivityService gives it a new netId), one goes -> its agent
 * unregisters, a change -> the agent sends its LinkProperties, capabilities and score and its monitor reports
 * NetworkManager's result again (NetworkStack). Every agent declines clat: AHL runs no clatd, the host does NAT64 itself.
 * A VPN of the host (a TUN device, WireGuard; NetworkManager's vpn and wireguard connections) is a network of its own over
 * its underlying network, as a VPN app's network is (Vpn.java's agent): TRANSPORT_VPN without NOT_VPN, VpnTransportInfo
 * TYPE_VPN_PLATFORM, for every uid, its underlying network the first network that is no VPN and reaches the internet
 * (ConnectivityService adds its transports and metered state). The host routes an app's sockets through it, as the host's
 * rules say; ConnectivityService reports it as each app's default network.
 * What netd learns from ConnectivityService (the networks, their interface and DNS servers, the default network) goes to
 * the host of the DnsResolver module (ahl_resolv: a lookup without a network goes to the default one): /data/misc/net/networks
 * in the device world, netd's directory there.
 */
final class NetworkAgents {
    private final Context ctx;
    private final Handler handler;
    private final NetworkProvider provider;
    private final HostNetwork host = new HostNetwork();
    private final HostWifi wifi;   // null: no WifiService
    private final Map<String, Net> nets = new HashMap<>();   // by HostNetwork.State.path, on the handler's thread

    private static final class Net { NetworkAgent agent; String state; }

    NetworkAgents(Context ctx) {
        this.ctx = ctx;
        HandlerThread t = new HandlerThread("NetworkAgents");
        t.start();
        handler = new Handler(t.getLooper());
        ConnectivityManager cm = ctx.getSystemService(ConnectivityManager.class);
        provider = new NetworkProvider(ctx, t.getLooper(), "AHL-NetworkManager");
        cm.registerNetworkProvider(provider);
        cm.registerNetworkCallback(new NetworkRequest.Builder().clearCapabilities().build(), new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network n) { publish(cm); }
            @Override public void onLinkPropertiesChanged(Network n, LinkProperties lp) { publish(cm); }
            @Override public void onLost(Network n) { publish(cm); }
        }, handler);
        wifi = HostWifi.start(ctx);
        host.start(s -> handler.post(() -> apply(s)));
        List<HostNetwork.State> first = host.nets;
        handler.post(() -> apply(first));
    }

    private void apply(List<HostNetwork.State> states) {
        Map<String, HostNetwork.State> now = new HashMap<>();
        HostNetwork.State w = null;
        for (HostNetwork.State s : states) {
            now.put(s.path, s);
            if (w == null && s.transport.equals("wifi")) w = s;
        }
        if (wifi != null) wifi.connection(w);   // WifiService's connection: the (first) Wi-Fi network
        for (String path : new ArrayList<>(nets.keySet())) if (!now.containsKey(path)) {
            Net n = nets.remove(path);
            D.log("broker: net: agent gone: " + n.agent.getNetwork() + " " + path);
            n.agent.unregister();
        }
        // the networks that are no VPN first: a VPN names its underlying network
        List<HostNetwork.State> order = new ArrayList<>();
        for (HostNetwork.State s : states) if (!s.transport.equals("vpn")) order.add(s);
        for (HostNetwork.State s : states) if (s.transport.equals("vpn")) order.add(s);
        for (HostNetwork.State s : order) {
            Net n = nets.get(s.path);
            String text = s.toString() + " " + s.connectivity;
            Network under = null;
            if (s.transport.equals("vpn")) for (HostNetwork.State u : order)
                if (!u.transport.equals("vpn") && u.internet && nets.containsKey(u.path)) { under = nets.get(u.path).agent.getNetwork(); break; }
            text += " over " + under;
            if (n != null && text.equals(n.state)) continue;
            NetworkCapabilities nc = capabilities(s);
            LinkProperties lp = linkProperties(s);
            NetworkScore score = new NetworkScore.Builder().setLegacyInt(s.dflt ? 60 : 50).setTransportPrimary(s.dflt).build();
            if (n == null) {
                n = new Net();
                NetworkAgentConfig cfg = new NetworkAgentConfig.Builder().setNat64DetectionEnabled(false)
                        .setLegacyType(legacyType(s)).setLegacyTypeName(s.transport.toUpperCase(java.util.Locale.ROOT)).build();
                n.agent = new NetworkAgent(ctx, handler.getLooper(), "AHL-" + s.iface, nc, lp, score, cfg, provider) { };
                Network network = n.agent.register();
                NetworkStack.STATES.put(network.getNetId(), s);
                if (s.transport.equals("vpn")) n.agent.setUnderlyingNetworks(under == null ? List.of() : List.of(under));
                n.agent.markConnected();
                nets.put(s.path, n);
                D.log("broker: net: agent up: " + network + " " + s);
            } else {
                NetworkStack.STATES.put(n.agent.getNetwork().getNetId(), s);
                if (s.transport.equals("vpn")) n.agent.setUnderlyingNetworks(under == null ? List.of() : List.of(under));
                n.agent.sendNetworkCapabilities(nc);
                n.agent.sendLinkProperties(lp);
                n.agent.sendNetworkScore(score);
                NetworkStack.reevaluate(n.agent.getNetwork().getNetId());
                D.log("broker: net: agent changed: " + n.agent.getNetwork() + " " + s);
            }
            n.state = text;
        }
    }

    private static int legacyType(HostNetwork.State s) {
        switch (s.transport) {
            case "wifi": return ConnectivityManager.TYPE_WIFI;
            case "cellular": return ConnectivityManager.TYPE_MOBILE;
            case "bluetooth": return ConnectivityManager.TYPE_BLUETOOTH;
            case "vpn": return ConnectivityManager.TYPE_VPN;
            default: return ConnectivityManager.TYPE_ETHERNET;
        }
    }

    static NetworkCapabilities capabilities(HostNetwork.State s) {
        if (s.transport.equals("vpn")) {   // as Vpn.java's agent: its underlying networks' transports come from ConnectivityService
            NetworkCapabilities.Builder b = new NetworkCapabilities.Builder().addTransportType(NetworkCapabilities.TRANSPORT_VPN)
                    .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VCN_MANAGED)
                    .setTransportInfo(new android.net.VpnTransportInfo(android.net.VpnManager.TYPE_VPN_PLATFORM, null, false, false));
            if (s.internet) b.addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET);
            return b.build();
        }
        int transport = s.transport.equals("wifi") ? NetworkCapabilities.TRANSPORT_WIFI
                : s.transport.equals("cellular") ? NetworkCapabilities.TRANSPORT_CELLULAR
                : s.transport.equals("bluetooth") ? NetworkCapabilities.TRANSPORT_BLUETOOTH : NetworkCapabilities.TRANSPORT_ETHERNET;
        NetworkCapabilities.Builder b = new NetworkCapabilities.Builder().addTransportType(transport);
        for (int c : new int[] {NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED, NetworkCapabilities.NET_CAPABILITY_TRUSTED,
                NetworkCapabilities.NET_CAPABILITY_NOT_VPN, NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING,
                NetworkCapabilities.NET_CAPABILITY_NOT_CONGESTED, NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED,
                NetworkCapabilities.NET_CAPABILITY_NOT_VCN_MANAGED})
            b.addCapability(c);
        if (s.internet) b.addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET);
        if (!s.metered) b.addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
        if (transport == NetworkCapabilities.TRANSPORT_WIFI) b.setTransportInfo(wifiInfo(s));
        return b.build();
    }

    /** A Wi-Fi network's WifiInfo, as a device's Wi-Fi agent gives it as the network's TransportInfo (ClientModeImpl) and
     *  WifiService as the connection info (HostWifi), from NetworkManager's access point: SSID, BSSID, RSSI, frequency, link
     *  speed, security type; the supplicant state COMPLETED, the IPv4 address, the network id the saved connection's number in
     *  NetworkManager's settings. ConnectivityService and WifiService redact it for each app as on a device (location: SSID,
     *  BSSID, network id). RSSI from NetworkManager's strength (percent; its nm_wifi_utils_level_to_quality maps -100..-40 dBm
     *  linearly to 0..100). The setters beyond the builder's are the Wi-Fi service's (@hide, in framework-wifi). */
    static android.net.wifi.WifiInfo wifiInfo(HostNetwork.State s) {
        android.net.wifi.WifiInfo.Builder b = new android.net.wifi.WifiInfo.Builder();
        if (s.ssid != null) b.setSsid(s.ssid);
        if (s.bssid != null) b.setBssid(s.bssid.toLowerCase(java.util.Locale.ROOT));
        if (s.strength >= 0) b.setRssi(-100 + Math.min(s.strength, 100) * 60 / 100);
        int km = s.wpaFlags | s.rsnFlags;   // NM_802_11_AP_SEC_KEY_MGMT_PSK 0x100, _802_1X 0x200, _SAE 0x400, _OWE 0x800
        b.setCurrentSecurityType((km & 0x400) != 0 ? android.net.wifi.WifiInfo.SECURITY_TYPE_SAE
                : (km & 0x200) != 0 ? android.net.wifi.WifiInfo.SECURITY_TYPE_EAP
                : (km & 0x100) != 0 ? android.net.wifi.WifiInfo.SECURITY_TYPE_PSK
                : (km & 0x800) != 0 ? android.net.wifi.WifiInfo.SECURITY_TYPE_OWE
                : (s.flags & 1) != 0 ? android.net.wifi.WifiInfo.SECURITY_TYPE_WEP : android.net.wifi.WifiInfo.SECURITY_TYPE_OPEN);
        if (s.savedId >= 0) b.setNetworkId(s.savedId);
        android.net.wifi.WifiInfo w = b.build();
        if (s.frequency > 0) w.setFrequency(s.frequency);
        if (s.bitrate > 0) w.setLinkSpeed(s.bitrate / 1000);
        w.setSupplicantState(android.net.wifi.SupplicantState.COMPLETED);
        for (String[] a : s.addrs) if (!a[0].contains(":")) { w.setInetAddress(InetAddresses.parseNumericAddress(a[0])); break; }
        return w;
    }

    static LinkProperties linkProperties(HostNetwork.State s) {
        LinkProperties lp = new LinkProperties();
        lp.setInterfaceName(s.iface);
        if (s.mtu > 0) lp.setMtu(s.mtu);
        for (String[] a : s.addrs) lp.addLinkAddress(new LinkAddress(InetAddresses.parseNumericAddress(a[0]), Integer.parseInt(a[1])));
        for (String g : new String[] {s.gateway4, s.gateway6}) if (g != null && !g.isEmpty())
            lp.addRoute(new RouteInfo(new IpPrefix(g.contains(":") ? "::/0" : "0.0.0.0/0"), InetAddresses.parseNumericAddress(g), s.iface));
        for (String d : s.dns) lp.addDnsServer(InetAddresses.parseNumericAddress(d));
        if (!s.domains.isEmpty()) lp.setDomains(String.join(" ", s.domains));
        return lp;
    }

    /** The networks as netd knows them from ConnectivityService (networkCreate, networkAddInterface, networkSetDefault,
     *  setResolverConfiguration), for ahl_resolv (broker/jni/resolv_device.c): /data/misc/net/networks, first "default NETID"
     *  if there is a default network, then "NETID IFINDEX [DNS SERVER...]" per network, replaced as a whole. IFINDEX 0: no
     *  interface of this namespace. */
    private static void publish(ConnectivityManager cm) {
        StringBuilder b = new StringBuilder();
        Network d = cm.getActiveNetwork();
        if (d != null) b.append("default ").append(d.getNetId()).append('\n');
        for (Network n : cm.getAllNetworks()) {
            LinkProperties lp = cm.getLinkProperties(n);
            if (lp == null) continue;
            int i;
            try { i = android.system.Os.if_nametoindex(lp.getInterfaceName()); } catch (Throwable e) { i = 0; }
            b.append(n.getNetId()).append(' ').append(Math.max(i, 0));
            for (InetAddress a : lp.getDnsServers()) b.append(' ').append(a.getHostAddress());
            b.append('\n');
        }
        File dir = new File("/data/misc/net"), t = new File(dir, "networks.new");
        try {
            dir.mkdirs();
            Files.write(t.toPath(), b.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
            Files.move(t.toPath(), new File(dir, "networks").toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (java.io.IOException e) { D.log("broker: net: networks for apps: " + e); }
    }
}
