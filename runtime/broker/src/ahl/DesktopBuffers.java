package ahl;

import android.os.SystemProperties;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** What the allocator (minigbm, vendor/ahl/gralloc) hears of the desktop: the layouts (DRM format modifiers) it takes for each format of a window's buffers, and whether an app is open. */
final class DesktopBuffers {
    private DesktopBuffers() {}

    private static final String APPS = "ahl.apps.open";
    private static boolean apps;   // SETS' thread only
    /** off the callers' threads: they may hold ActivityTaskManagerService's lock */
    private static final ExecutorService SETS = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop buffers"); t.setDaemon(true); return t;
    });

    /** An app opens or is open, also a minimized one: the allocator and SurfaceFlinger open their Vulkan devices and keep them, else the app's next buffer waited for both (ahl.DeviceLife) */
    static void apps(boolean open) {
        SETS.execute(() -> { if (open != apps) SystemProperties.set(APPS, (apps = open) ? "1" : "0"); });
    }

    /** Before the allocator */
    static void start() {
        SystemProperties.set(APPS, "0");
        try {   // ahl_seat's lines (ahl world): "dmabuf FOURCC MODIFIER..."
            for (String l : Files.readAllLines(Path.of(System.getenv("AHL_RUN"), "device", "seat"))) {
                String[] w = l.split(" ", 3);
                if (w.length == 3 && w[0].equals("dmabuf")) SystemProperties.set("ro.vendor.ahl.modifiers." + w[1], w[2]);
            }
        } catch (IOException e) { D.warn("desktop buffers: " + e); }
    }
}
