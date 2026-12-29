package ahl;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/** The socket of AOSP's native zygote (init's zygote_next), which starts the isolated services of native code alone (android:nativeService) and their app zygotes for ActivityManagerService. Served here as /dev/socket/zygote is (SystemZygote): each request goes on, unchanged, to the native zygote of the app's own sandbox, and the answer has the pid AMS knows. The messages are FlatBuffers of one packet each (system/zygote/zygote-messages/schemas/messages.fbs). */
final class NativeZygote {
    static final int MAX = 2048;   // the zygote's own (MESSAGE_BUFFER_SIZE)
    // the schema's union members and fields
    private static final int SPAWN = 5, SPAWN_SUBSPECIES = 6, SPAWN_RESPONSE = 7, ANDROID_NATIVE = 3, ANDROID_NATIVE_SUBSPECIES = 4;

    static void serve() throws java.io.IOException {
        new Server("/dev/socket/zygote_next", android.net.LocalSocket.SOCKET_SEQPACKET).serve("native-zygote", Integer.MAX_VALUE, c -> connection(c, null));
        // NativeZygoteProcess has init start the service unless it is ready
        android.os.SystemProperties.set("zygote.zygote_next.server_ready", "true");
    }

    /** child: of a child zygote (null: of /dev/socket/zygote_next) */
    static void connection(android.net.LocalSocket c, SystemZygote.Child child) {
        try (android.net.LocalSocket s = c; java.io.InputStream in = c.getInputStream(); java.io.OutputStream out = c.getOutputStream()) {
            byte[] b = new byte[MAX];
            for (int n; (n = in.read(b)) > 0; ) out.write(response(start(java.util.Arrays.copyOf(b, n), child)));
        } catch (java.io.IOException e) { D.warn("native zygote: connection: " + e); }
    }

    /** the pid here of the process or child zygote the message asks for, or -1 */
    private static int start(byte[] message, SystemZygote.Child child) {
        try {
            Table parcel = Table.root(message);
            int type = parcel.octet(0);
            Table m = parcel.table(1), common = m.table(0);
            int uid = common.number(0);
            // a WebView renderer comes from the WebView zygote of its app's sandbox
            SystemZygote.Fork ask = z -> pid(z.askNative(message, child != null && child.z == null ? z.webView(child) : child));
            if (type == SPAWN && m.octet(1) == ANDROID_NATIVE) {
                // the zygote confines an isolated process alone (jni/appzygote_device.c); AMS asks it for no other
                if (!android.os.Process.isIsolated(uid)) throw new IllegalArgumentException("uid " + uid + " is not isolated");
                Table app = m.table(2);
                return SystemZygote.start(ask, child, uid, app.wide(1), common.string(2), app.string(0), false);
            }
            if (type == SPAWN_SUBSPECIES && m.octet(2) == ANDROID_NATIVE_SUBSPECIES && child == null) {
                SystemZygote.Child c = new SystemZygote.Child();
                c.name = m.string(1);
                c.nativeOnly = true;
                if (uid == android.os.Process.WEBVIEW_ZYGOTE_UID) { c.message = message; return SystemZygote.startChild(c); }
                return SystemZygote.startAppChild(ask, c, uid);
            }
            throw new IllegalArgumentException("message " + type + (child != null ? " to a child zygote" : ""));
        } catch (Throwable e) {
            D.warn("native zygote: " + android.util.Log.getStackTraceString(e));
            return -1;
        }
    }

    /** the pid in the zygote's answer: in the app's pid namespace */
    static int pid(byte[] answer) throws java.io.IOException {
        try {
            Table parcel = Table.root(answer);
            if (parcel.octet(0) == SPAWN_RESPONSE) return parcel.table(1).number(0);
        } catch (RuntimeException e) { }
        throw new java.io.IOException("no answer of the native zygote (" + answer.length + " bytes)");
    }

    /** Parcel { message: SpawnResponse { pid } } */
    private static byte[] response(int pid) {
        ByteBuffer b = ByteBuffer.allocate(40).order(ByteOrder.LITTLE_ENDIAN);
        b.putInt(12);                                                              // the root table, at 12
        b.putShort((short) 8).putShort((short) 12).putShort((short) 4).putShort((short) 8);   // its vtable: size, table's size, message's type and message
        b.putInt(8).putInt(SPAWN_RESPONSE).putInt(12);                             // the table: back to its vtable, the type, the message at 32
        b.putShort((short) 6).putShort((short) 8).putShort((short) 4).putShort((short) 0);
        b.putInt(8).putInt(pid);
        return b.array();
    }

    /** a table of a FlatBuffer; what is out of its bounds throws */
    private static final class Table {
        private final ByteBuffer b;
        private final int at;
        private Table(ByteBuffer b, int at) { this.b = b; this.at = at; }

        static Table root(byte[] m) {
            ByteBuffer b = ByteBuffer.wrap(m).order(ByteOrder.LITTLE_ENDIAN);
            return new Table(b, b.getInt(0));
        }

        /** where the field of a slot is, 0: not there */
        private int field(int slot) {
            int vtable = at - b.getInt(at), o = 4 + 2 * slot;
            int f = o < (b.getShort(vtable) & 0xffff) ? b.getShort(vtable + o) & 0xffff : 0;
            return f == 0 ? 0 : at + f;
        }
        int octet(int slot) { int f = field(slot); return f == 0 ? 0 : b.get(f) & 0xff; }
        int number(int slot) { int f = field(slot); return f == 0 ? 0 : b.getInt(f); }
        long wide(int slot) { int f = field(slot); return f == 0 ? 0 : b.getLong(f); }
        Table table(int slot) {
            int f = field(slot);
            if (f == 0) throw new IllegalArgumentException("no field " + slot);
            return new Table(b, f + b.getInt(f));
        }
        String string(int slot) {
            int f = field(slot);
            if (f == 0) return null;
            int s = f + b.getInt(f);
            byte[] c = new byte[Math.min(b.getInt(s), MAX)];
            for (int i = 0; i < c.length; i++) c[i] = b.get(s + 4 + i);
            return new String(c, java.nio.charset.StandardCharsets.UTF_8);
        }
    }
}
