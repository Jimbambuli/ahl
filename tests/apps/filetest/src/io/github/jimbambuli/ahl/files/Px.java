package io.github.jimbambuli.ahl.files;

import android.content.Context;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.ParcelFileDescriptor;
import android.os.ProxyFileDescriptorCallback;
import android.os.storage.StorageManager;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import java.io.FileDescriptor;
import java.util.Arrays;

/** StorageManager.openProxyFileDescriptor in each mode, content of this app's own: lines "px MODE STEP RESULT" (a value, =eN or an exception). */
final class Px {
    private interface Step { Object run() throws Exception; }
    private static final int SIZE = 1 << 20;

    static String run(Context c) {
        HandlerThread t = new HandlerThread("proxy");
        t.start();
        StringBuilder out = new StringBuilder();
        int[] modes = {ParcelFileDescriptor.MODE_READ_ONLY, ParcelFileDescriptor.MODE_WRITE_ONLY, ParcelFileDescriptor.MODE_READ_WRITE};
        for (int m = 0; m < 3; m++) {
            String pre = "px " + new String[] {"r", "w", "rw"}[m] + " ";
            byte[] data = new byte[SIZE];
            Arrays.fill(data, (byte) 'A');
            int[] n = new int[4];   // reads, writes, fsyncs, releases
            ParcelFileDescriptor[] p = new ParcelFileDescriptor[1];
            final int mode = modes[m];
            step(out, pre + "open", () -> { p[0] = c.getSystemService(StorageManager.class).openProxyFileDescriptor(mode, callback(data, n), new Handler(t.getLooper())); return "ok"; });
            if (p[0] == null) continue;
            FileDescriptor fd = p[0].getFileDescriptor();
            step(out, pre + "size", () -> Os.fstat(fd).st_size);
            step(out, pre + "pread", () -> { byte[] b = new byte[100]; return Os.pread(fd, b, 0, 100, SIZE - 50) + " " + (char) b[0]; });
            step(out, pre + "lseek", () -> Os.lseek(fd, 500, OsConstants.SEEK_SET));
            step(out, pre + "write", () -> Os.write(fd, new byte[] {'B'}, 0, 1) + " callback has " + (char) data[500]);
            step(out, pre + "fsync", () -> { Os.fsync(fd); return "ok"; });
            for (int s : new int[] {OsConstants.MAP_PRIVATE, OsConstants.MAP_SHARED})
                step(out, pre + (s == OsConstants.MAP_SHARED ? "mmap-shared" : "mmap-private"), () -> { Os.munmap(Os.mmap(0, 4096, OsConstants.PROT_READ, s, fd, 0), 4096); return "ok"; });
            step(out, pre + "close", () -> { p[0].close(); Thread.sleep(500); return "reads " + n[0] + " writes " + n[1] + " fsyncs " + n[2] + " releases " + n[3]; });
        }
        t.quitSafely();
        return out.toString().trim().replace("\n", "\nFILES ");
    }

    /** N calls, one after the other: what each threw, and the threads and descriptors of this app before and 2 s after them. */
    static String many(Context c, int n) throws Exception {
        HandlerThread t = new HandlerThread("proxy");
        t.start();
        java.util.Map<String, Integer> r = new java.util.TreeMap<>();
        Thread.sleep(3000);   // the app's own start is over
        String before = held();
        long s = System.nanoTime();
        for (int i = 0; i < n; i++) {
            String k = "ok";
            try { c.getSystemService(StorageManager.class).openProxyFileDescriptor(ParcelFileDescriptor.MODE_READ_ONLY, callback(new byte[SIZE], new int[4]), new Handler(t.getLooper())).close(); }
            catch (Exception e) { k = e.getClass().getName(); }
            r.merge(k, 1, Integer::sum);
        }
        long ms = (System.nanoTime() - s) / 1000000;
        Thread.sleep(2000);
        String res = "px many " + n + " " + r + " ms " + ms + " before " + before + " after " + held();
        t.quitSafely();
        return res;
    }
    private static String held() { return "threads " + new java.io.File("/proc/self/task").list().length + " fds " + new java.io.File("/proc/self/fd").list().length; }

    private static void step(StringBuilder out, String name, Step s) {
        String r;
        try { r = String.valueOf(s.run()); }
        catch (ErrnoException e) { r = "=e" + e.errno; }
        catch (Exception e) { r = e + (e.getCause() == null ? "" : " cause " + e.getCause()); }
        out.append(name).append(' ').append(r.replace('\n', ' ')).append('\n');
    }

    private static ProxyFileDescriptorCallback callback(byte[] data, int[] n) {
        return new ProxyFileDescriptorCallback() {
            @Override public long onGetSize() { return SIZE; }
            @Override public int onRead(long off, int size, byte[] b) {
                n[0]++;
                int l = (int) Math.max(0, Math.min(size, SIZE - off));
                System.arraycopy(data, (int) off, b, 0, l);
                return l;
            }
            @Override public int onWrite(long off, int size, byte[] b) { n[1]++; System.arraycopy(b, 0, data, (int) off, size); return size; }
            @Override public void onFsync() { n[2]++; }
            @Override public void onRelease() { n[3]++; }
        };
    }
}
