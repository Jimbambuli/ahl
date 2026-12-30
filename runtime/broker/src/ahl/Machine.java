package ahl;

import android.os.Bundle;
import java.io.File;
import java.io.FileInputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The machine's load for AHL Settings' page Performance, read from what the kernel shows this sandbox anyway: /sys (graphics card, sensors), /proc/stat and the
 * render servers' fdinfo. Only numbers go out, one that the kernel does not have is left out. Nothing is read but on a call.
 */
final class Machine {
    private static final long RESCAN_MS = 5000;

    /** A graphics card: its device in /sys and its sensors'. */
    private static final class Card {
        String device, hwmon, freq;
    }
    /** A DRM descriptor of a render server: /proc/PID/fdinfo/N, and the uid of the app it draws for (-1: of the system). */
    private static final class Client {
        String info; int uid;
    }

    private static List<Client> clients = new ArrayList<>();
    private static long scanned;
    private static final Map<String, Card> CARDS = new HashMap<>();   // by PCI slot; "": the one without
    private static String cpuTemp;

    /** Everything of the machine, and of the app with that uid what the graphics driver counts; the graphics card is the one it draws with (draws false: it has no window, so none). */
    static synchronized Bundle read(int uid, boolean draws) {
        Bundle r = new Bundle();
        String[] cpu = words(line("/proc/stat"));
        if (cpu.length > 8) {
            long total = 0;
            for (int i = 1; i <= 8; i++) total += Long.parseLong(cpu[i]);
            r.putLong("cpu_total", total);
            r.putLong("cpu_busy", total - Long.parseLong(cpu[4]) - Long.parseLong(cpu[5]));   // (idle, iowait)
        }
        if (cpuTemp == null) cpuTemp = cpuSensor();
        put(r, "cpu_temp", cpuTemp.isEmpty() ? -1 : number(cpuTemp));
        if (!draws) return r;
        String id = Cards.now(uid), slot = drm(r, uid, slot(id));
        Card c = CARDS.computeIfAbsent(slot, Machine::card);
        if (c.device != null) card(r, c);
        Cards.Name name = r.getBoolean("gpu_asleep") ? null : Cards.name(id);
        if (name != null) { r.putString("gpu_name", name.text); r.putBoolean("gpu_processor", name.processor); }
        return r;
    }

    /** The PCI slot in a card's id (Cards); "": it has none, or there is one card */
    private static String slot(String id) { int at = id.indexOf('@'); return at < 0 ? "" : id.substring(at + 1); }

    /** For the overlay (Meter), twice a second: the processors' busy and all ticks */
    static long[] load() {
        String[] cpu = words(line("/proc/stat"));
        long[] r = {0, 0};
        if (cpu.length > 8) {
            for (int i = 1; i <= 8; i++) r[1] += Long.parseLong(cpu[i]);
            r[0] = r[1] - Long.parseLong(cpu[4]) - Long.parseLong(cpu[5]);
        }
        return r;
    }

    private static String drawn;   // the slot of the only card, once an app drew
    /** The load in % of a card (its id), -1 where its driver does not tell it or it sleeps */
    static synchronized long load(String id) {
        String slot = slot(id);
        if (slot.isEmpty()) slot = drawn == null || drawn.isEmpty() ? drawn = drm(new Bundle(), -1, "") : drawn;
        Card c = CARDS.computeIfAbsent(slot, Machine::card);
        return c.device == null || asleep(c) ? -1 : number(c.device + "/gpu_busy_percent");
    }

    private static boolean asleep(Card c) { return "suspended".equals(line(c.device + "/power/runtime_status")); }

    private static void card(Bundle r, Card c) {
        // asleep (a laptop's second card): reading its sensors would wake it
        if (asleep(c)) { r.putBoolean("gpu_asleep", true); return; }
        put(r, "gpu_busy", number(c.device + "/gpu_busy_percent"));
        put(r, "vram_total", number(c.device + "/mem_info_vram_total"));
        put(r, "vram_used", number(c.device + "/mem_info_vram_used"));
        if (c.freq != null) put(r, "gpu_hz", number(c.freq));
        if (c.hwmon == null) return;
        String h = c.hwmon + "/";
        for (int i = 1; i <= 4; i++) {   // the chip's own sensor is the first there is (amdgpu: edge; xe begins with the 2nd)
            long t = number(h + "temp" + i + "_input");
            if (t < 0) continue;
            r.putLong("gpu_temp", t);
            put(r, "gpu_temp_max", number(h + "temp" + i + "_crit"));
            break;
        }
        long w = number(h + "power1_average");
        put(r, "gpu_power", w >= 0 ? w : number(h + "power1_input"));
        if (w < 0) put(r, "gpu_energy", number(h + "energy1_input"));
        put(r, "gpu_power_max", number(h + "power1_cap"));
        put(r, "gpu_fan", number(h + "fan1_input"));
        if (c.freq == null) put(r, "gpu_hz", number(h + "freq1_input"));
    }

    /** The driver's count per render server (Documentation/gpu/drm-usage-stats.rst) on the card in a slot into r; the slot, which for "" (one card) is the one it draws on ("": none, or not known yet). */
    private static String drm(Bundle r, int uid, String card) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (now - scanned > RESCAN_MS) { clients = scan(); scanned = now; }
        Map<String, long[]> engines = new HashMap<>();   // name: the app's busy time, that of all Android apps, the time that passed
        Set<String> seen = new HashSet<>();
        long memory = -1, lent = 0;
        String slot = "", its = null;
        for (Client c : clients) {
            Map<String, String> f = fields(c.info);
            String id = f.get("drm-client-id"), at = f.getOrDefault("drm-pdev", "");
            if (id == null || !card.isEmpty() && !at.equals(card) || !seen.add(at + " " + id)) continue;   // (one client, many descriptors)
            boolean app = uid >= 0 && c.uid == uid;
            if (app) its = at; else if (slot.isEmpty()) slot = at;
            boolean resident = f.keySet().stream().anyMatch(k -> k.startsWith("drm-resident-"));   // (else its older name)
            if (app) memory = Math.max(0, memory);
            for (Map.Entry<String, String> e : f.entrySet()) {
                String k = e.getKey(), kind = resident ? "drm-resident-" : "drm-memory-";
                if (k.startsWith("drm-engine-capacity-")) continue;
                if (k.startsWith("drm-engine-")) add(engines, k.substring(11), app, amount(e.getValue()), System.nanoTime());
                else if (k.startsWith("drm-cycles-")) add(engines, k.substring(11), app, amount(e.getValue()), amount(f.getOrDefault("drm-total-cycles-" + k.substring(11), "0")));
                else if (app && k.startsWith(kind)) { if (own(k.substring(kind.length()))) memory += amount(e.getValue()); else lent += amount(e.getValue()); }
            }
        }
        put(r, "vram_app", memory);
        if (memory >= 0) r.putLong("lent_app", lent);
        String[] names = engines.keySet().toArray(new String[0]);
        long[] app = new long[names.length], all = new long[names.length], total = new long[names.length];
        for (int i = 0; i < names.length; i++) { long[] v = engines.get(names[i]); app[i] = v[0]; all[i] = v[1]; total[i] = v[2]; }
        r.putStringArray("engines", names);
        r.putLongArray("engines_app", app);
        r.putLongArray("engines_all", all);
        r.putLongArray("engines_total", total);
        return !card.isEmpty() ? card : its != null ? its : slot;
    }

    private static void add(Map<String, long[]> m, String name, boolean app, long busy, long total) {
        long[] v = m.computeIfAbsent(name, k -> new long[3]);
        if (app) v[0] += busy;
        v[1] += busy;
        v[2] = Math.max(v[2], total);
    }

    /** The card's own memory (vram, i915's local0); else main memory the driver lent it, all there is on an integrated chip. */
    private static boolean own(String region) { return region.startsWith("vram") || region.startsWith("local"); }

    /** The DRM descriptors of the render servers (rust/sandbox/src/render.rs: each works in its directory, venus or venus-app-nNUMBER, the number its sandbox has. */
    private static List<Client> scan() {
        List<Client> l = new ArrayList<>();
        String[] pids = new File("/proc").list();
        if (pids != null) for (String p : pids) {
            if (p.charAt(0) > '9' || !line("/proc/" + p + "/comm").startsWith("virgl-")) continue;   // (one per context, "virgl-ID-NAME")
            String dir = link("/proc/" + p + "/cwd");
            int uid = -1, at = dir.lastIndexOf("venus-app-");
            if (at >= 0) uid = SystemZygote.AppZygote.uidOf(dir.substring(at + 10));
            String[] fds = new File("/proc/" + p + "/fd").list();
            if (fds != null) for (String n : fds) {
                if (!link("/proc/" + p + "/fd/" + n).startsWith("/dev/dri/")) continue;
                Client c = new Client();
                c.info = "/proc/" + p + "/fdinfo/" + n;
                c.uid = uid;
                l.add(c);
            }
        }
        return l;
    }

    /** The card at a PCI slot; "": the first with a render node. */
    private static Card card(String slot) {
        Card c = new Card();
        for (File d : files("/sys/class/drm"))
            if (d.getName().startsWith("renderD") && new File(d, "device").exists() && (slot.isEmpty() || link(d + "/device").endsWith("/" + slot))) { c.device = d + "/device"; break; }
        if (c.device == null && !slot.isEmpty()) c.device = "/sys/bus/pci/devices/" + slot;
        if (c.device == null) return c;
        for (File h : files(c.device + "/hwmon")) c.hwmon = h.getPath();
        if (c.hwmon == null && slot.isEmpty()) c.hwmon = sensor("gpu");   // (a phone's: the thermal zone gpu...)
        if (slot.isEmpty()) for (File d : files("/sys/class/devfreq")) if (d.getName().contains("gpu")) c.freq = d + "/cur_freq";
        return c;
    }

    private static String cpuSensor() {
        for (String n : new String[] {"k10temp", "zenpower", "coretemp", "cpu"}) {
            String h = sensor(n);
            if (h != null) return h + "/temp1_input";
        }
        return "";
    }
    private static String sensor(String name) {
        for (File h : files("/sys/class/hwmon")) if (line(h + "/name").startsWith(name)) return h.getPath();
        return null;
    }

    private static File[] files(String dir) {
        File[] f = new File(dir).listFiles();
        if (f == null) return new File[0];
        java.util.Arrays.sort(f);
        return f;
    }
    private static String link(String path) {
        try { return android.system.Os.readlink(path); } catch (android.system.ErrnoException e) { return ""; }
    }
    private static void put(Bundle r, String key, long v) { if (v >= 0) r.putLong(key, v); }

    private static String text(String path) {
        try (FileInputStream in = new FileInputStream(path)) {
            byte[] b = new byte[4096];
            int n = in.read(b);
            return n <= 0 ? "" : new String(b, 0, n, java.nio.charset.StandardCharsets.UTF_8);
        } catch (java.io.IOException e) { return ""; }
    }
    private static String line(String path) { String s = text(path); int n = s.indexOf('\n'); return n < 0 ? s : s.substring(0, n); }
    private static String[] words(String s) { return s.trim().split("\\s+"); }
    private static long number(String path) {
        try { return Long.parseLong(line(path).trim()); } catch (NumberFormatException e) { return -1; }
    }
    private static Map<String, String> fields(String path) {
        Map<String, String> m = new HashMap<>();
        for (String l : text(path).split("\n")) { int c = l.indexOf(':'); if (c > 0 && l.startsWith("drm-")) m.put(l.substring(0, c), l.substring(c + 1).trim()); }
        return m;
    }
    /** "123 KiB", "123 MiB", "123 ns", "123" */
    private static long amount(String s) {
        String[] w = s.split("\\s+");
        try {
            long v = Long.parseLong(w[0]);
            return w.length < 2 ? v : w[1].equals("KiB") ? v << 10 : w[1].equals("MiB") ? v << 20 : v;
        } catch (NumberFormatException e) { return 0; }
    }
}
