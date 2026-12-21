package io.github.jimbambuli.ahl.isotest;

import java.io.File;

/** What a process inherited that it should not have (pidns.sh, NsProbe step fds): open directory descriptors (the zygote's AHL_STORE_FD is for its Landlock rule and closed before the fork) and the zygote's variables in its environment. Lines "fds WHO dirs N [TARGET ...]" and "fds WHO env AHL_STORE_FD=null AHL_SYS=null". */
final class Fds {
    static String report(String who) {
        String[] l = new File("/proc/self/fd").list();
        if (l == null) return "fds " + who + " FAILED not listed\n";
        StringBuilder d = new StringBuilder();
        int n = 0;
        for (String f : l) {
            File p = new File("/proc/self/fd/" + f);
            if (!p.isDirectory()) continue;
            String t;
            try { t = android.system.Os.readlink(p.getPath()); } catch (Exception e) { t = "?"; }
            n++;
            d.append(' ').append(t.replace(' ', '_'));
        }
        return "fds " + who + " dirs " + n + d + "\nfds " + who + " env AHL_STORE_FD=" + System.getenv("AHL_STORE_FD") + " AHL_SYS=" + System.getenv("AHL_SYS") + "\n";
    }
}
