package ahl;

import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import java.io.IOException;
import java.util.HashSet;
import java.util.Set;
import java.util.function.Consumer;

/** A listening socket of the broker's in the file system. It serves until it is closed: a moment without a free descriptor or thread does not end it. */
final class Server implements AutoCloseable {
    private final String path;
    private final LocalSocket bound;   // kept: a collected socket's finalizer closes the descriptor the listening one uses
    private final LocalServerSocket listening;
    private final Set<LocalSocket> open = new HashSet<>();
    private boolean closed;

    Server(String path, int type) throws IOException {
        this.path = path;
        new java.io.File(path).delete();
        bound = new LocalSocket(type);
        try {
            bound.bind(new LocalSocketAddress(path, LocalSocketAddress.Namespace.FILESYSTEM));
            listening = new LocalServerSocket(bound.getFileDescriptor());
        } catch (IOException e) { bound.close(); throw e; }
    }

    /** the next connection; null once closed */
    LocalSocket accept() {
        for (long wait = 100; ; wait = Math.min(2 * wait, 5000)) {
            try { return listening.accept(); }
            catch (IOException e) {
                synchronized (this) { if (closed) return null; }
                if (wait == 100) D.warn("broker: " + path + ": accept: " + e + ", tried again");
            }
            android.os.SystemClock.sleep(wait);
        }
    }

    /** Each connection on a thread of its own, at most most at a time: one more is closed at once. */
    void serve(String name, int most, Consumer<LocalSocket> on) {
        D.thread(name, () -> { for (LocalSocket c; (c = accept()) != null; ) connection(name, c, most, on); });
    }

    private void connection(String name, LocalSocket c, int most, Consumer<LocalSocket> on) {
        boolean full;
        synchronized (this) {
            full = closed || open.size() >= most;
            if (!full) open.add(c);
        }
        if (full) { D.log("broker: " + path + ": a connection more than " + most + ": closed"); ended(c); return; }
        try {
            D.thread(name + "-connection", () -> {
                try { on.accept(c); }
                catch (Throwable e) { D.warn("broker: " + path + ": " + android.util.Log.getStackTraceString(e)); }
                finally { ended(c); }
            });
        } catch (OutOfMemoryError e) { D.warn("broker: " + path + ": no thread for a connection: " + e); ended(c); }
    }

    private synchronized void ended(LocalSocket c) {
        open.remove(c);
        try { c.close(); } catch (IOException e) { }
    }

    /** No more connections; those there are go on. */
    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        end(bound);
        new java.io.File(path).delete();
    }

    /** ... and those there are end too */
    synchronized void closeAll() {
        close();
        for (LocalSocket c : open) shutdown(c);   // (its thread closes it)
    }

    /** Closes s and wakes the thread that waits on it, which closing a descriptor alone does not. */
    static void end(LocalSocket s) {
        shutdown(s);
        try { s.close(); } catch (IOException e) { }
    }
    private static void shutdown(LocalSocket s) {
        java.io.FileDescriptor f = s.getFileDescriptor();
        if (f != null) try { android.system.Os.shutdown(f, android.system.OsConstants.SHUT_RDWR); } catch (android.system.ErrnoException e) { }
    }
}
