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
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** The desktop's networks as NetworkAgents of a NetworkProvider: a NetworkAgent maps each NetworkManager network, as a device's Wi-Fi or Ethernet service registers its networks with the unchanged ConnectivityService. */
final class NetworkAgents {
    private final Context ctx;
    private final Handler handler;
    private final ConnectivityManager cm;
    private final HostNetwork host = new HostNetwork();
    private final HostWifi wifi;
    private final Map<String, Net> nets = new HashMap<>();

    private final class Net implements NetworkProvider.NetworkOfferCallback {
        final String path;
        final NetworkProvider provider;
        final Set<Integer> needed = new HashSet<>();
        HostNetwork.State s;
        String state;
        Network under;
        NetworkAgent agent;

        Net(HostNetwork.State s) {
            path = s.path;
            this.s = s;
            provider = new NetworkProvider(ctx, handler.getLooper(), "AHL-" + s.iface);
            cm.registerNetworkProvider(provider);
        }
        boolean vpn() { return s.transport.equals("vpn"); }
        boolean current() { return nets.get(path) == this; }

        @Override public void onNetworkNeeded(NetworkRequest r) {
            if (!current()) return;
            needed.add(r.requestId);
            if (agent == null) { up(this, "needed for request " + r.requestId); vpns(); }
        }
        @Override public void onNetworkUnneeded(NetworkRequest r) {
            if (!current()) return;
            needed.remove(r.requestId);
            if (needed.isEmpty() && agent != null) { down(this, "no request needs it"); vpns(); }
        }
    }

    NetworkAgents(Context ctx) {
        this.ctx = ctx;
        HandlerThread t = new HandlerThread("NetworkAgents");
        t.start();
        handler = new Handler(t.getLooper());
        cm = ctx.getSystemService(ConnectivityManager.class);
        wifi = HostWifi.start(ctx);
        host.start(s -> handler.post(() -> apply(s)));
        List<HostNetwork.State> first = host.nets;
        handler.post(() -> apply(first));
    }

    private void apply(List<HostNetwork.State> states) {
        HostTraffic.networks(states);
        Map<String, HostNetwork.State> now = new HashMap<>();
        HostNetwork.State w = null;
        for (HostNetwork.State s : states) {
            now.put(s.path, s);
            if (w == null && s.transport.equals("wifi")) w = s;
        }
        if (wifi != null) wifi.connection(w);
        for (String path : new ArrayList<>(nets.keySet())) if (!now.containsKey(path)) {
            Net n = nets.remove(path);
            D.log("broker: net: gone from the desktop: " + path);
            if (!n.vpn()) n.provider.unregisterNetworkOffer(n);
            if (n.agent != null) down(n, "gone");
            cm.unregisterNetworkProvider(n.provider);
        }
        // the networks that are no VPN first: a VPN names its underlying network
        for (boolean vpn : new boolean[] {false, true})
            for (HostNetwork.State s : states) if (s.transport.equals("vpn") == vpn) try { offer(s); } catch (RuntimeException e) {
                D.warn("broker: net: " + s + " left out: " + android.util.Log.getStackTraceString(e));
            }
        vpns();
    }

    private void offer(HostNetwork.State s) {
        Net n = nets.get(s.path);
        String text = s.toString() + " " + s.connectivity;
        if (n != null && text.equals(n.state)) return;
        if (n == null) { n = new Net(s); nets.put(s.path, n); }
        n.s = s;
        n.state = text;
        if (n.vpn()) {
            if (n.agent == null) up(n, "a VPN of the desktop"); else update(n);
            return;
        }
        if (n.agent != null) update(n);
        // the offer: as the agent would be, without what only a network that is up has (its WifiInfo)
        n.provider.registerNetworkOffer(score(s), capabilities(s, false), handler::post, n);
        D.log("broker: net: offer: " + s);
    }

    private static NetworkScore score(HostNetwork.State s) {
        return new NetworkScore.Builder().setLegacyInt(s.dflt ? 60 : 50).setTransportPrimary(s.dflt).build();
    }

    private Network underlying() {
        for (Net u : nets.values()) if (!u.vpn() && u.s.internet && u.agent != null) return u.agent.getNetwork();
        return null;
    }

    private void vpns() {
        Network under = underlying();
        for (Net n : nets.values()) if (n.vpn() && n.agent != null && !java.util.Objects.equals(under, n.under)) {
            n.under = under;
            n.agent.setUnderlyingNetworks(under == null ? List.of() : List.of(under));
            D.log("broker: net: " + n.agent.getNetwork() + " over " + under);
        }
    }

    private void up(Net n, String why) {
        HostNetwork.State s = n.s;
        NetworkAgentConfig cfg = new NetworkAgentConfig.Builder().setNat64DetectionEnabled(false)
                .setLegacyType(legacyType(s)).setLegacyTypeName(s.transport.toUpperCase(java.util.Locale.ROOT)).build();
        NetworkAgent[] self = new NetworkAgent[1];
        self[0] = n.agent = new NetworkAgent(ctx, handler.getLooper(), "AHL-" + s.iface, capabilities(s, true), linkProperties(s), score(s), cfg, n.provider) {
            @Override public void onNetworkUnwanted() {   // ConnectivityService tears it down: as EthernetNetworkFactory, the agent goes, the offer stays
                if (n.agent == self[0]) { down(n, "unwanted"); vpns(); }
            }
        };
        Network network = n.agent.register();
        NetworkStack.STATES.put(network.getNetId(), s);
        if (n.vpn()) { n.under = underlying(); n.agent.setUnderlyingNetworks(n.under == null ? List.of() : List.of(n.under)); }
        n.agent.markConnected();
        D.log("broker: net: agent up: " + network + " " + s + " (" + why + ")");
    }

    private void update(Net n) {
        HostNetwork.State s = n.s;
        NetworkStack.STATES.put(n.agent.getNetwork().getNetId(), s);
        n.agent.sendNetworkCapabilities(capabilities(s, true));
        n.agent.sendLinkProperties(linkProperties(s));
        n.agent.sendNetworkScore(score(s));
        NetworkStack.reevaluate(n.agent.getNetwork().getNetId());
        D.log("broker: net: agent changed: " + n.agent.getNetwork() + " " + s);
    }

    private static void down(Net n, String why) {
        NetworkAgent a = n.agent;
        n.agent = null;
        n.under = null;
        D.log("broker: net: agent down: " + a.getNetwork() + " " + n.s + " (" + why + ")");
        a.unregister();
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

    static NetworkCapabilities capabilities(HostNetwork.State s, boolean withInfo) {
        if (s.transport.equals("vpn")) {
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
        if (transport == NetworkCapabilities.TRANSPORT_WIFI && withInfo) {
            android.net.wifi.WifiInfo w = wifiInfo(s);
            b.setTransportInfo(w);
            // as ClientModeImpl.getCapabilities; ConnectivityService removes it for callers without NETWORK_SETTINGS
            if (!android.net.wifi.WifiManager.UNKNOWN_SSID.equals(w.getSSID())) b.setSsid(w.getSSID());
        }
        return b.build();
    }

    /** A Wi-Fi network's WifiInfo as a device's Wi-Fi agent gives it (TransportInfo, ClientModeImpl) and WifiService as connection info (HostWifi), from NetworkManager's access point: SSID, BSSID, RSSI, frequency, link speed, security type. */
    static android.net.wifi.WifiInfo wifiInfo(HostNetwork.State s) {
        android.net.wifi.WifiInfo.Builder b = new android.net.wifi.WifiInfo.Builder();
        if (s.ssid != null) b.setSsid(s.ssid);
        if (s.bssid != null) b.setBssid(s.bssid.toLowerCase(java.util.Locale.ROOT));
        if (s.strength >= 0) b.setRssi(-100 + Math.min(s.strength, 100) * 60 / 100);
        int km = s.wpaFlags | s.rsnFlags;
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
        for (String[] a : s.addrs) if (!a[0].contains(":")) {
            java.net.InetAddress x = address(a[0]);
            if (x != null) { w.setInetAddress(x); break; }
        }
        return w;
    }

    /** The host's configuration may hold what Android takes for no address (resolv.conf has any text): null, the network goes without it */
    static java.net.InetAddress address(String a) {
        try { return InetAddresses.parseNumericAddress(a); }
        catch (IllegalArgumentException e) { D.warn("broker: net: no address, left out: " + a); return null; }
    }

    static LinkProperties linkProperties(HostNetwork.State s) {
        LinkProperties lp = new LinkProperties();
        lp.setInterfaceName(s.iface);
        if (s.mtu > 0) lp.setMtu(s.mtu);
        for (String[] a : s.addrs) {
            java.net.InetAddress x = address(a[0]);
            if (x != null) lp.addLinkAddress(new LinkAddress(x, Integer.parseInt(a[1])));
        }
        for (String g : new String[] {s.gateway4, s.gateway6}) {
            java.net.InetAddress x = g == null || g.isEmpty() ? null : address(g);
            if (x != null) lp.addRoute(new RouteInfo(new IpPrefix(g.contains(":") ? "::/0" : "0.0.0.0/0"), x, s.iface));
        }
        for (String d : s.dns) {
            java.net.InetAddress x = address(d);
            if (x != null) lp.addDnsServer(x);
        }
        if (!s.domains.isEmpty()) lp.setDomains(String.join(" ", s.domains));
        return lp;
    }
}
