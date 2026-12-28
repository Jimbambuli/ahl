package ahl;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.os.ParcelFileDescriptor;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import android.util.proto.ProtoInputStream;
import android.util.proto.ProtoStream;
import java.io.ByteArrayOutputStream;
import java.io.FileDescriptor;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

/**
 * The apps' /dev/socket/tombstoned_crash. An app's crash is dumped by AOSP's crash_dump, which bionic's handler runs in the app's sandbox; a process with no_new_privs (an isolated one,
 * an app that set it) writes its tombstone itself (debuggerd_fallback.cpp). What neither reaches from there is done here: ActivityManagerService is told
 * (/data/system/ndebugsocket) while the process still waits, and tombstoned files the report. Whose it is says the kernel (SO_PEERCRED): a process speaks for itself alone,
 * crash_dump for a process of its own sandbox.
 */
final class Crashes {
    private static final String APPS = "/dev/socket/tombstoned_crash_apps", TOMBSTONED = "/dev/socket/tombstoned_crash", ACTIVITY_MANAGER = "/data/system/ndebugsocket",
            CRASH_DUMP = "/apex/com.android.runtime/bin/crash_dump64";
    // debuggerd's protocol.h: TombstonedCrashPacket {type, -, -, -, dump type, -, -, -, pid}
    private static final int PACKET = 12, DUMP_REQUEST = 0, COMPLETED_DUMP = 1, PERFORM_DUMP = 128, TOMBSTONE_PROTO = 4;
    private static final int LIMIT_MS = 10000, LIMIT_BYTES = 8 << 20, F_SETPIPE_SZ = 1031;
    /** what follows the crashed thread's part of the text, which is all ActivityManagerService gets */
    private static final String[] REST = {"\nmemory near ", "\nmemory map (", "\nNo memory maps found", "\n--- --- ---"};

    static void serve() throws IOException {
        new Server(APPS, LocalSocket.SOCKET_SEQPACKET).serve("crashes", 8, Crashes::report);
    }

    private static void report(LocalSocket app) {
        int pid = 0;
        ParcelFileDescriptor[] text = null, proto = null;
        try {
            pid = app.getPeerCredentials().getPid();
            app.setSoTimeout(1000);
            byte[] p = new byte[PACKET];
            if (app.getInputStream().read(p) != PACKET || p[0] != DUMP_REQUEST || p[4] != TOMBSTONE_PROTO) return;
            pid = dumped(pid, ByteBuffer.wrap(p, 8, 4).order(ByteOrder.LITTLE_ENDIAN).getInt());
            int uid = Rpc.uidOf(pid);
            if (uid < 0 || Broker.context(uid) == null) return;
            text = ParcelFileDescriptor.createPipe(); proto = ParcelFileDescriptor.createPipe();
            // the process waits in its handler as long as its text, whose memory map alone is longer, is not read
            Os.fcntlInt(text[0].getFileDescriptor(), F_SETPIPE_SZ, 4096);
            app.setFileDescriptorsForSend(new FileDescriptor[] {text[1].getFileDescriptor(), proto[1].getFileDescriptor()});
            app.getOutputStream().write(packet(PERFORM_DUMP, 0));
            app.setFileDescriptorsForSend(null);
            text[1].close(); proto[1].close();
            ByteArrayOutputStream t = new ByteArrayOutputStream(), b = new ByteArrayOutputStream();
            if (!read(app, text[0], proto[0], t, b, pid)) { D.warn("broker: crash of pid " + pid + ": its report is incomplete"); return; }
            file(pid, uid, t.toByteArray(), b.toByteArray());
        } catch (IOException | ErrnoException | RuntimeException e) { D.warn("broker: crash of pid " + pid + ": " + e); }
        finally { close(text); close(proto); }
    }

    /** The process crash_dump (peer) names by its number in their sandbox, -1: none; any other peer is the one that crashed. (By its program, not Rpc.uidOf: that
     *  gives crash_dump the app's uid too until the process between them has ended.) An isolated process runs no program (jni/seal.h), so none stands behind a crash_dump. */
    private static int dumped(int peer, int inner) throws ErrnoException {
        android.system.StructStat is = Os.stat("/proc/" + peer + "/exe"), dump = Os.stat(CRASH_DUMP);
        if (is.st_dev != dump.st_dev || is.st_ino != dump.st_ino) return peer;
        final int sandbox = first(peer);
        String[] all = new java.io.File("/proc").list();
        for (String d : all == null ? new String[0] : all) {
            if (!d.matches("[0-9]+")) continue;
            int p = Integer.parseInt(d);
            if (Rpc.uidOf(p) >= 0 && status(p)[1] == inner && first(p) == sandbox) return p;
        }
        return -1;
    }

    /** the first process (number 1) of a process' pid namespace */
    private static int first(int pid) {
        int[] s = status(pid);
        while (s[1] > 1) { pid = s[0]; s = status(pid); }
        return s[1] == 1 ? pid : -1;
    }

    /** {its parent, its number in its own pid namespace} */
    private static int[] status(int pid) {
        int[] r = {-1, -1};
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Path.of("/proc/" + pid + "/status"))) {
                if (l.startsWith("PPid:")) r[0] = Integer.parseInt(l.substring(5).trim());
                else if (l.startsWith("NSpid:")) { String[] n = l.substring(6).trim().split("\\s+"); r[1] = Integer.parseInt(n[n.length - 1]); }
            }
        } catch (IOException | RuntimeException e) { return new int[] {-1, -1}; }
        return r;
    }

    /** The report until the process has completed it. It writes the protobuf first, then the text: with the text's first part ActivityManagerService is told, then the rest is read. */
    private static boolean read(LocalSocket app, ParcelFileDescriptor text, ParcelFileDescriptor proto, ByteArrayOutputStream t, ByteArrayOutputStream b, int pid)
            throws IOException, ErrnoException {
        final long end = android.os.SystemClock.uptimeMillis() + LIMIT_MS;
        final StructPollfd fp = poll(proto.getFileDescriptor()), ft = poll(text.getFileDescriptor()), fa = poll(app.getFileDescriptor());
        final byte[] buf = new byte[65536];
        boolean told = false;
        for (long left; (left = end - android.os.SystemClock.uptimeMillis()) > 0; ) {
            Os.poll(new StructPollfd[] {fp, ft, fa}, (int) left);
            if ((fp.revents & OsConstants.POLLIN) != 0) {
                b.write(buf, 0, Os.read(fp.fd, buf, 0, buf.length));
            } else if ((ft.revents & OsConstants.POLLIN) != 0) {
                t.write(buf, 0, Os.read(ft.fd, buf, 0, buf.length));
                int n = told ? -1 : firstPart(t.toString(StandardCharsets.ISO_8859_1));
                if (n >= 0) { told = true; tell(pid, b.toByteArray(), t.toByteArray(), n); }
            } else if (fa.revents != 0) {
                byte[] p = new byte[PACKET];
                if (app.getInputStream().read(p) != PACKET || p[0] != COMPLETED_DUMP) return false;
                if (!told) tell(pid, b.toByteArray(), t.toByteArray(), t.size());
                return true;
            } else if ((fp.revents | ft.revents) != 0) {   // closed by the process: nothing more comes there
                if (fp.revents != 0) fp.fd = new FileDescriptor();
                if (ft.revents != 0) ft.fd = new FileDescriptor();
            }
            if (b.size() > LIMIT_BYTES || t.size() > LIMIT_BYTES) return false;
        }
        return false;
    }

    private static StructPollfd poll(FileDescriptor fd) {
        StructPollfd p = new StructPollfd();
        p.fd = fd; p.events = (short) OsConstants.POLLIN;
        return p;
    }

    private static int firstPart(String text) {
        int first = -1;
        for (String r : REST) { int i = text.indexOf(r); if (i >= 0 && (first < 0 || i < first)) first = i + 1; }
        return first;
    }

    /** as crash_dump's activity_manager_notify: pid, signal, whether the process goes on, the text; ActivityManagerService has noted the crash when it answers */
    private static void tell(int pid, byte[] proto, byte[] text, int length) throws IOException {
        Fault f = new Fault(proto);   // a report without a signal is none
        try (LocalSocket s = new LocalSocket(LocalSocket.SOCKET_STREAM)) {
            s.connect(new LocalSocketAddress(ACTIVITY_MANAGER, LocalSocketAddress.Namespace.FILESYSTEM));
            s.setSoTimeout(LIMIT_MS);
            ByteBuffer m = ByteBuffer.allocate(9 + length + 1);
            m.putInt(pid).putInt(f.signal).put((byte) (f.recoverable(Rpc.uidOf(pid)) ? 1 : 0)).put(text, 0, length).put((byte) 0);
            s.getOutputStream().write(m.array());
            s.getInputStream().read();
        } catch (IOException e) { D.warn("broker: crash of pid " + pid + " not told to ActivityManagerService: " + e); return; }
        D.log("broker: crash of pid " + pid + ": signal " + f.signal + " told to ActivityManagerService");
    }

    /** The signal of a tombstone (tombstone.proto), and whether GWP-ASan's memory was touched. */
    private static final class Fault {
        private static final long SIGNAL = id(10, ProtoStream.FIELD_TYPE_MESSAGE), NUMBER = id(1, ProtoStream.FIELD_TYPE_INT32), ADDRESS = id(9, ProtoStream.FIELD_TYPE_UINT64),
                MAPPING = ProtoStream.makeFieldId(17, ProtoStream.FIELD_TYPE_MESSAGE | ProtoStream.FIELD_COUNT_REPEATED), BEGIN = id(1, ProtoStream.FIELD_TYPE_UINT64),
                END = id(2, ProtoStream.FIELD_TYPE_UINT64), NAME = id(7, ProtoStream.FIELD_TYPE_STRING);
        int signal;
        boolean gwpAsan;

        private static long id(int field, long type) { return ProtoStream.makeFieldId(field, type | ProtoStream.FIELD_COUNT_SINGLE); }

        Fault(byte[] proto) throws IOException {
            long address = 0;
            ProtoInputStream in = new ProtoInputStream(proto);
            while (in.nextField() != ProtoInputStream.NO_MORE_FIELDS) {
                if (in.getFieldNumber() == 10) {
                    long m = in.start(SIGNAL);
                    while (in.nextField() != ProtoInputStream.NO_MORE_FIELDS) {
                        if (in.getFieldNumber() == 1) signal = in.readInt(NUMBER);
                        else if (in.getFieldNumber() == 9) address = in.readLong(ADDRESS);
                    }
                    in.end(m);
                } else if (in.getFieldNumber() == 17) {
                    long m = in.start(MAPPING), begin = 0, end = 0;
                    String name = "";
                    while (in.nextField() != ProtoInputStream.NO_MORE_FIELDS) {
                        if (in.getFieldNumber() == 1) begin = in.readLong(BEGIN);
                        else if (in.getFieldNumber() == 2) end = in.readLong(END);
                        else if (in.getFieldNumber() == 7) name = in.readString(NAME);
                    }
                    in.end(m);
                    // serialized in the order of the field numbers: the signal is known
                    if (address >= begin && address < end && name.contains("GWP-ASan")) gwpAsan = true;
                }
            }
            if (signal < 1 || signal > 64) throw new IOException("a tombstone without a signal");
        }

        /** GWP-ASan reports and lets the process go on, unless its manifest asks for GWP-ASan always (gwpAsanMode). */
        boolean recoverable(int uid) {
            if (!gwpAsan) return false;
            android.content.pm.PackageManager pm = SystemServices.ctx.getPackageManager();
            String[] names = pm.getPackagesForUid(uid);
            if (names != null) for (String n : names) {
                try { if (pm.getApplicationInfo(n, 0).getGwpAsanMode() == android.content.pm.ApplicationInfo.GWP_ASAN_ALWAYS) return false; }
                catch (android.content.pm.PackageManager.NameNotFoundException e) { }
            }
            return true;
        }
    }

    /** To tombstoned, with the pid, uid and SELinux context the system knows the process by: the last value of a protobuf's field counts. */
    private static void file(int pid, int uid, byte[] text, byte[] proto) throws IOException {
        try (LocalSocket s = new LocalSocket(LocalSocket.SOCKET_SEQPACKET)) {
            s.connect(new LocalSocketAddress(TOMBSTONED, LocalSocketAddress.Namespace.FILESYSTEM));
            s.setSoTimeout(LIMIT_MS);
            s.getOutputStream().write(packet(DUMP_REQUEST, pid));
            byte[] p = new byte[PACKET];
            int n = s.getInputStream().read(p);
            FileDescriptor[] f = s.getAncillaryFileDescriptors();
            if (n != PACKET || p[0] != (byte) PERFORM_DUMP || f == null || f.length != 2) throw new IOException("tombstoned gave no files");
            try (ParcelFileDescriptor.AutoCloseOutputStream t = new ParcelFileDescriptor.AutoCloseOutputStream(new ParcelFileDescriptor(f[0]));
                    ParcelFileDescriptor.AutoCloseOutputStream b = new ParcelFileDescriptor.AutoCloseOutputStream(new ParcelFileDescriptor(f[1]))) {
                t.write(text);
                b.write(proto);
                b.write(5 << 3); varint(b, pid);
                b.write(7 << 3); varint(b, uid);
                byte[] context = Broker.context(uid).getBytes(StandardCharsets.US_ASCII);   // NativeTombstoneManager keeps an untrusted_app's
                b.write(8 << 3 | 2); varint(b, context.length); b.write(context);
            }
            s.getOutputStream().write(packet(COMPLETED_DUMP, 0));
        }
    }

    private static void varint(java.io.OutputStream o, int v) throws IOException {
        for (; (v & ~0x7f) != 0; v >>>= 7) o.write(v & 0x7f | 0x80);
        o.write(v);
    }

    private static byte[] packet(int type, int pid) {
        return ByteBuffer.allocate(PACKET).order(ByteOrder.nativeOrder()).put(0, (byte) type).put(4, (byte) TOMBSTONE_PROTO).putInt(8, pid).array();
    }

    private static void close(ParcelFileDescriptor[] pipe) {
        if (pipe != null) for (ParcelFileDescriptor f : pipe) android.os.FileUtils.closeQuietly(f);
    }
}
