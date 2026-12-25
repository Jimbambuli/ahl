package ahl;

import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.os.Binder;
import android.os.Process;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;

/** The shell's commands that start an app (`ahl start`, `ahl shortcut`), run here for the command line (jni/ask.c) as uid 2000: the shell client's sandbox and VM would cost more time than the app's process. The socket is in AHL_RUN, which no sandbox of the world shows. One packet with the arguments; the answers: o and text, r and the exit status. */
final class Commands {
    private static final java.util.Set<String> KNOWN = java.util.Set.of("start", "shortcut");
    private static LocalSocket listening;
    private static LocalServerSocket server;

    private static java.io.File path() { return new java.io.File(Broker.sockDir, "ahl.sock"); }

    static synchronized void serve() throws IOException {
        path().delete();
        listening = new LocalSocket(LocalSocket.SOCKET_SEQPACKET);
        listening.bind(new LocalSocketAddress(path().getPath(), LocalSocketAddress.Namespace.FILESYSTEM));
        LocalServerSocket s = server = new LocalServerSocket(listening.getFileDescriptor());
        daemon("ahl-commands", () -> {
            for (;;) try {
                LocalSocket c = s.accept();
                daemon("ahl-command", () -> command(c));
            } catch (IOException e) { return; }
        });
    }

    static synchronized void stop() {
        path().delete();
        try { if (server != null) server.close(); if (listening != null) listening.close(); } catch (IOException e) { }
    }

    private static void daemon(String name, Runnable r) {
        Thread t = new Thread(r, name);
        t.setDaemon(true);
        t.start();
    }

    private static void command(LocalSocket c) {
        try (LocalSocket s = c) {
            byte[] b = new byte[1 << 17];
            int n = s.getInputStream().read(b);
            if (n <= 0) return;
            String[] a = new String(b, 0, n, StandardCharsets.UTF_8).split("\0", -1);   // each argument ends with a 0
            Map<String, String> env = new java.util.HashMap<>();
            int i = 0;
            for (; i < a.length && a[i].startsWith("AHL_START_"); i++) env.put(a[i].substring(0, a[i].indexOf('=')), a[i].substring(a[i].indexOf('=') + 1));
            a = java.util.Arrays.copyOfRange(a, i, a.length - 1);
            int rc = 1;
            long id = Binder.clearCallingIdentity();
            Shell.CALL.set(new Shell.Call(env, l -> answer(s, "o" + l + "\n")));
            try {
                // the caller's pid as seen here (0: of another pid namespace), never this process', whose calls every permission check lets pass
                int pid = s.getPeerCredentials().getPid();
                Binder.restoreCallingIdentity((long) Process.SHELL_UID << 32 | (pid == Process.myPid() ? 0 : pid));
                if (a.length > 0 && KNOWN.contains(a[0])) rc = Shell.run(SystemServices.ctx, a);
            } catch (Throwable t) {
                answer(s, "o" + android.util.Log.getStackTraceString(t));
            } finally {
                Binder.restoreCallingIdentity(id);
                Shell.CALL.remove();
            }
            answer(s, "r" + rc);
        } catch (IOException e) { D.log("broker: command: " + e); }
    }

    private static void answer(LocalSocket s, String l) {
        try { s.getOutputStream().write(l.getBytes(StandardCharsets.UTF_8)); }
        catch (IOException e) { D.log("broker: command: its caller is gone: " + e); }
    }
}
