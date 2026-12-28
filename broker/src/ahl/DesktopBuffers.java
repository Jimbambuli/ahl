package ahl;

import android.os.SystemProperties;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

/** The layouts (DRM format modifiers) the desktop takes for each format of a window's buffers: the allocator (minigbm, vendor/ahl/gralloc) chooses among them. */
final class DesktopBuffers {
    private DesktopBuffers() {}

    /** Before the allocator */
    static void start() {
        try {   // ahl_seat's lines (device-world.sh): "dmabuf FOURCC MODIFIER..."
            for (String l : Files.readAllLines(Path.of(System.getenv("AHL_RUN"), "device", "seat"))) {
                String[] w = l.split(" ", 3);
                if (w.length == 3 && w[0].equals("dmabuf")) SystemProperties.set("ro.vendor.ahl.modifiers." + w[1], w[2]);
            }
        } catch (IOException e) { D.warn("desktop buffers: " + e); }
    }
}
