package io.github.jimbambuli.ahl.shell;

import android.app.Activity;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/**
 * Started by `am instrument` (tests/smoke/shell.sh): shell commands through the UiAutomation the system gave this
 * instrumentation, as a CTS test runs them; then its connection to the shell, called by this process (its owner) and by
 * another app (io.github.jimbambuli.ahl.shell2, Other). Each result as INSTRUMENTATION_RESULT: KEY=VALUE.
 */
public class Shell extends Instrumentation {
    static final String OTHER = "io.github.jimbambuli.ahl.shell2";
    /** IUiAutomationConnection.executeShellCommand(String command, in ParcelFileDescriptor sink, in ParcelFileDescriptor source) */
    static final int EXECUTE_SHELL_COMMAND = IBinder.FIRST_CALL_TRANSACTION + 12;

    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        start();
    }

    @Override public void onStart() {
        Bundle r = new Bundle();
        try { run(r); } catch (Throwable t) { r.putString("error", t.toString()); }
        finish(Activity.RESULT_OK, r);
    }

    static String read(ParcelFileDescriptor p) throws IOException {
        try (InputStream in = new ParcelFileDescriptor.AutoCloseInputStream(p)) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8).trim().replace('\n', ' ');
        }
    }

    void run(Bundle r) throws Exception {
        UiAutomation ua = getUiAutomation();
        r.putString("id", read(ua.executeShellCommand("id")));
        r.putString("cmd", read(ua.executeShellCommand("cmd alarm get-config-version")));
        read(ua.executeShellCommand("settings put global ahl_shell_test 1"));
        r.putString("settings", read(ua.executeShellCommand("settings get global ahl_shell_test")));
        // standard input, output and error (executeShellCommandRwe)
        ParcelFileDescriptor[] p = ua.executeShellCommandRwe("cat");
        try (OutputStream o = new ParcelFileDescriptor.AutoCloseOutputStream(p[1])) { o.write("from stdin\n".getBytes(StandardCharsets.UTF_8)); }
        r.putString("rwe_stdout", read(p[0]));
        read(p[2]);
        p = ua.executeShellCommandRwe("ls /nonexistent-ahl");
        p[1].close();
        r.putString("rwe_stdout2", read(p[0]));
        r.putString("rwe_stderr", read(p[2]));
        // the connection as the system handed it to this process: called by its owner, then by another app
        IBinder conn = ((android.os.IInterface) field(ua, "mUiAutomationConnection")).asBinder();
        r.putString("owner", call(conn, "id"));
        r.putString("other", otherApp(conn));
    }

    static Object field(Object o, String name) throws ReflectiveOperationException {
        java.lang.reflect.Field f = o.getClass().getDeclaredField(name);
        f.setAccessible(true);
        return f.get(o);
    }

    /** executeShellCommand on the connection, as UiAutomation calls it: "output: ..." or the exception the shell answered */
    static String call(IBinder conn, String command) throws Exception {
        ParcelFileDescriptor[] pipe = ParcelFileDescriptor.createPipe();
        Parcel d = Parcel.obtain(), reply = Parcel.obtain();
        try {
            d.writeInterfaceToken("android.app.IUiAutomationConnection");
            d.writeString(command);
            d.writeInt(1);
            pipe[1].writeToParcel(d, 0);
            d.writeInt(0);   // no source
            conn.transact(EXECUTE_SHELL_COMMAND, d, reply, 0);
            reply.readException();
        } catch (RuntimeException e) {
            pipe[0].close();
            return e.getClass().getSimpleName() + ": " + e.getMessage();
        } finally {
            pipe[1].close();
            d.recycle();
            reply.recycle();
        }
        return "output: " + read(pipe[0]);
    }

    /** the connection handed to another app's service (Other), which calls it */
    String otherApp(IBinder conn) throws Exception {
        LinkedBlockingQueue<IBinder> q = new LinkedBlockingQueue<>();
        ServiceConnection sc = new ServiceConnection() {
            @Override public void onServiceConnected(ComponentName n, IBinder b) { q.offer(b); }
            @Override public void onServiceDisconnected(ComponentName n) {}
        };
        Context c = getContext();
        if (!c.bindService(new Intent().setClassName(OTHER, Other.class.getName()), sc, Context.BIND_AUTO_CREATE)) return "not bound";
        try {
            IBinder b = q.poll(60, TimeUnit.SECONDS);
            if (b == null) return "no connection";
            Parcel d = Parcel.obtain(), reply = Parcel.obtain();
            try {
                d.writeStrongBinder(conn);
                b.transact(IBinder.FIRST_CALL_TRANSACTION, d, reply, 0);
                return reply.readString();
            } finally {
                d.recycle();
                reply.recycle();
            }
        } finally {
            c.unbindService(sc);
        }
    }
}
