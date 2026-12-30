package ahl;

import java.io.IOException;

/** The program that makes the apps' sockets of the internet (rust/appnet), where the world has it (AHL_APPNET): started here, and anew when it ended. The sandboxes
 *  that had it end then: their system call filters have no other listener, and an app without one gets no socket, never one past the program. */
final class AppNet {
    private static final String SOCKET = System.getenv("AHL_APPNET");

    private AppNet() { }

    static void start() { if (SOCKET != null) D.thread("apps' network", AppNet::run); }

    private static void run() {
        for (long wait = 100; SessionEnd.mayStart(); wait = Math.min(2 * wait, 10_000)) {
            final long t0 = System.nanoTime();
            try {
                Process p = new ProcessBuilder(System.getenv("AHL_N") + "/bin/appnet", SOCKET).redirectErrorStream(true)
                        .redirectOutput(ProcessBuilder.Redirect.appendTo(D.logFile("appnet"))).start();
                D.log("apps' network: started, pid " + SystemZygote.pid(p));
                int status = p.waitFor();
                if (!SessionEnd.mayStart()) return;
                D.warn("apps' network: ended (" + status + "): started anew, the sandboxes that had it end");
                final long lost = System.nanoTime();
                D.thread("network lost", () -> SystemZygote.networkLost(lost));
            } catch (IOException | ReflectiveOperationException e) {
                D.warn("apps' network: " + e);
            } catch (InterruptedException e) { return; }
            if (System.nanoTime() - t0 > 60_000_000_000L) wait = 100;
            try { Thread.sleep(wait); } catch (InterruptedException e) { return; }
        }
    }
}
