package ahl;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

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
        String[] ids = new String[all.size()], names = new String[ids.length];
        boolean[] processors = new boolean[ids.length];
        for (int i = 0; i < ids.length; i++) {
            String[] w = all.get(i).split(" ", 3);
            ids[i] = w[0]; processors[i] = w[1].equals("processor"); names[i] = w[2];
            NAMES.put(w[0], new Name(w[2], processors[i]));
        }
        r.putStringArray("ids", ids);
        r.putStringArray("names", names);
        r.putBooleanArray("processors", processors);   // the name is the processor's, which has the card in it
        r.putString("world", System.getenv(CARD));
        return r;
    }

    static final class Name {
        final String text; final boolean processor;
        Name(String text, boolean processor) { this.text = text; this.processor = processor; }
    }
    private static final Map<String, Name> NAMES = new ConcurrentHashMap<>();   // by id; "": the only card's
    private static final java.util.Set<String> ASKED = ConcurrentHashMap.newKeySet();

    /** The card's name, null while its driver is asked. Not of a card that sleeps: it would wake. */
    static Name name(String id) {
        Name n = NAMES.get(id);
        if (n == null && ASKED.add(id)) D.thread("card-name", () -> {
            List<String> said = ask(List.of("cardname"), id);
            String[] w = said.isEmpty() ? new String[0] : said.get(0).split(" ", 2);
            if (w.length == 2) NAMES.putIfAbsent(id, new Name(w[1], w[0].equals("processor")));
        });
        return n;
    }

    /** The id of the card uid's app draws with now, whatever is chosen for its next start; the world's for every other, "" on a machine with one */
    static String now(int uid) {
        String card = uid < 0 ? null : SystemZygote.AppZygote.cardOf(uid), world = System.getenv(CARD);
        return card != null ? card : world != null ? world : "";
    }

    private static List<String> ask(String... what) { return ask(List.of(what), null); }
    private static List<String> ask(List<String> what, String card) {
        List<String> cmd = new java.util.ArrayList<>(List.of(System.getenv("AHL_N") + "/bin/ahl", "sandbox"));
        cmd.addAll(what);
        try {
            ProcessBuilder pb = new ProcessBuilder(cmd).redirectError(ProcessBuilder.Redirect.appendTo(D.logFile("cards")));
            if (card != null) pb.environment().put(CARD, card);
            Process p = pb.start();
            p.getOutputStream().close();
            try (java.io.InputStream in = p.getInputStream()) { return new String(in.readAllBytes(), StandardCharsets.UTF_8).lines().collect(java.util.stream.Collectors.toList()); }
        } catch (IOException e) { D.warn("cards: " + e); return List.of(); }
    }
}
