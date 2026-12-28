package ahl;

import android.net.LocalSocket;
import android.os.Binder;
import android.os.Process;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;

/** The shell's commands that start an app (`ahl start`, `ahl shortcut`) and `ahl screenshot`, run here for the command line (jni/ask.c) as uid 2000: the shell client's sandbox and VM would cost more time than the app's process. The socket is in AHL_RUN, which no sandbox of the world shows. One packet with the arguments; the answers: o and text, r and the exit status. */
final class Commands {
    private static final java.util.Set<String> KNOWN = java.util.Set.of("start", "shortcut", "screenshot");
    private static Server server;

    private static java.io.File path() { return new java.io.File(Broker.sockDir, "ahl.sock"); }

    static synchronized void serve() throws IOException {
        server = new Server(path().getPath(), LocalSocket.SOCKET_SEQPACKET);
        server.serve("ahl-commands", Integer.MAX_VALUE, Commands::command);
    }

    static synchronized void stop() {
        if (server != null) server.close();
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
            try { SystemServices.awaitDisplay(); }   // apps start on a display that is on, as a device's user starts them
            catch (ReflectiveOperationException | InterruptedException e) { D.warn("broker: command: " + e); }
            long id = Binder.clearCallingIdentity();
            Shell.CALL.set(new Shell.Call(env, l -> answer(s, "o" + l + "\n"), () -> gone(s)));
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

    /** its caller has ended */
    private static boolean gone(LocalSocket s) {
        android.system.StructPollfd p = new android.system.StructPollfd();
        p.fd = s.getFileDescriptor();
        try { return android.system.Os.poll(new android.system.StructPollfd[] {p}, 0) > 0; }
        catch (android.system.ErrnoException e) { return false; }
    }

    private static void answer(LocalSocket s, String l) {
        try { s.getOutputStream().write(l.getBytes(StandardCharsets.UTF_8)); }
        catch (IOException e) { D.log("broker: command: its caller is gone: " + e); }
    }
}
