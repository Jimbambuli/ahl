package ahl;

import java.io.File;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The computer's traffic since its start from the kernel's counters (/proc/net/dev), for TrafficStats. The total has what went
 * over hardware (/sys/class/net/NAME/device) and over a modem's interface (ppp has no device): bridges, veth, containers and
 * VPNs carry the same bytes again. Without any hardware (a network namespace) it has the networks AHL knows. A named deviation:
 * AOSP's total has every interface, loopback too, which on a desktop is mostly its programs among themselves.
 */
final class HostTraffic {
    /** the counters of an interface: received bytes and packets, sent bytes and packets */
    private static final class Count {
        long[] last = new long[4];                                   // the kernel's, 0 while the interface is gone
        final long[] all = new long[4], inTotal = new long[4];      // never go back
    }
    private static final Map<String, Count> COUNTS = new HashMap<>();
    /** interfaces of the networks ConnectivityService was told of, name -> transport; one that is gone keeps its count */
    private static final Map<String, String> KNOWN = new HashMap<>();
    private static final long[] NONE = new long[4];

    static synchronized void networks(List<HostNetwork.State> nets) {
        for (HostNetwork.State s : nets) if (s.iface != null) KNOWN.put(s.iface, s.transport);
    }

    static synchronized long[] total() {
        update();
        long[] sum = new long[4];
        for (Count c : COUNTS.values()) for (int i = 0; i < 4; i++) sum[i] += c.inTotal[i];
        return sum;
    }

    /** NAME's counters; 0 for a name no app was told of, as AOSP's for an unknown interface */
    static synchronized long[] of(String name) {
        if (!name.equals("lo") && !KNOWN.containsKey(name)) return NONE;
        update();
        Count c = COUNTS.get(name);
        return c == null ? NONE : c.all.clone();
    }

    static synchronized String[] mobile() {
        List<String> r = new ArrayList<>();
        for (Map.Entry<String, String> e : KNOWN.entrySet()) if (e.getValue().equals("cellular")) r.add(e.getKey());
        return r.toArray(new String[0]);
    }

    private static void update() {
        Map<String, long[]> now = new HashMap<>();
        try {
            for (String l : java.nio.file.Files.readAllLines(new File("/proc/net/dev").toPath())) {
                int colon = l.lastIndexOf(':');
                if (colon < 0) continue;
                String[] f = l.substring(colon + 1).trim().split("\\s+");
                now.put(l.substring(0, colon).trim(), new long[] {Long.parseLong(f[0]), Long.parseLong(f[1]), Long.parseLong(f[8]), Long.parseLong(f[9])});
            }
        } catch (java.io.IOException | RuntimeException e) { D.warn("host traffic: " + e); return; }
        Set<String> counted = new java.util.HashSet<>();
        for (String n : now.keySet()) if (new File("/sys/class/net/" + n + "/device").exists() || "cellular".equals(KNOWN.get(n))) counted.add(n);
        if (counted.isEmpty()) for (Map.Entry<String, String> e : KNOWN.entrySet()) if (!e.getValue().equals("vpn")) counted.add(e.getKey());
        for (Map.Entry<String, long[]> e : now.entrySet()) {
            String n = e.getKey();
            if (!n.equals("lo") && !counted.contains(n) && !KNOWN.containsKey(n)) continue;
            Count c = COUNTS.computeIfAbsent(n, k -> new Count());
            long[] raw = e.getValue();
            boolean anew = false;   // a driver loaded again counts from 0
            for (int i = 0; i < 4; i++) anew |= raw[i] < c.last[i];
            for (int i = 0; i < 4; i++) c.all[i] += anew ? raw[i] : raw[i] - c.last[i];
            c.last = raw;
        }
        for (Map.Entry<String, Count> e : COUNTS.entrySet()) {
            if (!now.containsKey(e.getKey())) e.getValue().last = new long[4];
            if (counted.contains(e.getKey())) System.arraycopy(e.getValue().all, 0, e.getValue().inTotal, 0, 4);
        }
    }
}
