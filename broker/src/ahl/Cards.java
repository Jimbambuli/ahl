package ahl;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.List;

/**
 * The graphics card of an app. The world's is the desktop's (rust/world/src/graphics.rs); on a machine with several an app may have another (AppConfig card). Then its sandbox' render server
 * has that card alone, and its buffers come from an allocator of that card (Hals.allocator): a window's lie in memory both cards reach. Which cards there are says ahl sandbox (rust/sandbox/src/gpu.rs).
 */
final class Cards {
    private Cards() {}

    static final String CARD = "AHL_GPU_CARD", SHOWN_ELSEWHERE = "AHL_GPU_SHOWN_ELSEWHERE";

    /** The card packages' processes draw with, those of one uid; null: the world's, also when the one chosen is not there now. */
    static String of(String packages) {
        if (packages != null) for (String p : packages.split(" ")) {
            String chosen = AppConfig.get(p, "card");
            if (chosen == null) continue;
            List<String> now = ask("card", chosen);
            return now.isEmpty() ? null : now.get(0);
        }
        return null;
    }

    /** What AHL Settings offers: the cards' ids and names, and the world's id; empty where there is no choice, as for the packages of the system's partitions, which share a sandbox. The drivers are asked, which takes a while and wakes a card that sleeps. */
    static android.os.Bundle all(android.content.pm.ApplicationInfo a) {
        List<String> all = a.sourceDir != null && a.sourceDir.startsWith("/data/app/") ? ask("cards") : List.of();
        android.os.Bundle r = new android.os.Bundle();
        r.putStringArray("ids", all.stream().map(l -> l.substring(0, l.indexOf(' '))).toArray(String[]::new));
        r.putStringArray("names", all.stream().map(l -> l.substring(l.indexOf(' ') + 1)).toArray(String[]::new));
        r.putString("world", System.getenv(CARD));
        return r;
    }

    private static List<String> ask(String... what) {
        List<String> cmd = new java.util.ArrayList<>(List.of(System.getenv("AHL_N") + "/bin/ahl", "sandbox"));
        cmd.addAll(List.of(what));
        try {
            Process p = new ProcessBuilder(cmd).redirectError(ProcessBuilder.Redirect.appendTo(D.logFile("cards"))).start();
            p.getOutputStream().close();
            try (java.io.InputStream in = p.getInputStream()) { return new String(in.readAllBytes(), StandardCharsets.UTF_8).lines().collect(java.util.stream.Collectors.toList()); }
        } catch (IOException e) { D.warn("cards: " + e); return List.of(); }
    }
}
