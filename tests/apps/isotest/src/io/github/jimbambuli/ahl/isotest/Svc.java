package io.github.jimbambuli.ahl.isotest;

/** What the service manager lets this process find (servicemanager's service_contexts check). One line per name: "service WHO NAME found|none", then "services WHO listed N, system-only: NAMES". */
final class Svc {
    /** Found by an app on a device (untrusted_app): app_api_service, explicit allows, hal_codec2_service, keystore_service; AHL's thread priority and shared storage services. */
    static final String[] APP = {"activity", "package", "window", "audio", "media.audio_flinger", "media.player",
            "android.hardware.media.c2.IComponentStore/software", "android.system.keystore2.IKeystoreService/default",
            "ahl.thread_priority", "ahl.storage"};
    /** Found by an isolated process (isolated_app_all.te): activity, display, package (handed over at start); AHL's thread priority service. */
    static final String[] ISOLATED = {"activity", "display", "ahl.thread_priority"};
    /** Not found by an app (the system's alone): artd, apex, keymint, authorization, dnsresolver, audio HAL, network_watchlist; AHL's audio devices and window bar service. */
    static final String[] SYSTEM = {"artd", "apexservice", "android.hardware.security.keymint.IKeyMintDevice/default",
            "android.security.authorization", "dnsresolver", "android.hardware.audio.core.IModule/default", "network_watchlist",
            "ahl.audio_devices", "ahl.desktop_tasks"};

    static String probe(String who, String... names) {
        StringBuilder r = new StringBuilder();
        for (String n : names) {
            Object b;
            try { b = Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, n); }
            catch (ReflectiveOperationException e) { b = e; }
            r.append("service ").append(who).append(' ').append(n).append(' ')
                    .append(b == null ? "none" : b instanceof Throwable ? "error " + b : "found").append('\n');
        }
        return r.toString();
    }

    static String list(String who) {
        try {
            String[] l = (String[]) Class.forName("android.os.ServiceManager").getMethod("listServices").invoke(null);
            StringBuilder s = new StringBuilder();
            for (String n : l) for (String x : SYSTEM) if (n.equals(x)) s.append(' ').append(n);
            return "services " + who + " listed " + l.length + ", system-only:" + (s.length() == 0 ? " none" : s) + "\n";
        } catch (ReflectiveOperationException e) { return "services " + who + " listed error " + e + "\n"; }
    }
}
