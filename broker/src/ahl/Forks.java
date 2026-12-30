package ahl;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** The processes the zygotes of a sandbox forked for ActivityManager, by their numbers there. One may end, and its zygote report that, before the answer about its start was taken here: such a report is kept until no request is under way. */
final class Forks {
    private final Map<Integer, int[]> there = new HashMap<>();
    private final Map<Integer, byte[]> early = new HashMap<>();
    private int asked;

    /** A request to a zygote begins; then answered(), however it went */
    synchronized void asks() { asked++; }
    synchronized void answered() { if (--asked == 0) early.clear(); }

    /** The process inner is pid here; the report of its end if that came already, else null */
    synchronized byte[] add(int inner, int pid, int uid) {
        byte[] report = early.remove(inner);
        if (report == null) there.put(inner, new int[] {pid, uid});
        return report;
    }

    /** inner has ended: its pid here and uid, null: none that is known (yet) */
    synchronized int[] ended(int inner, byte[] report) {
        int[] p = there.remove(inner);
        if (p == null && asked > 0) early.put(inner, report.clone());
        return p;
    }

    synchronized List<int[]> all() { return new ArrayList<>(there.values()); }
}
