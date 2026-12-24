package com.android.printspooler.desktop;

import android.os.Bundle;
import android.os.IBinder;
import android.os.Message;
import android.os.Messenger;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.ServiceManager;
import java.util.function.BiConsumer;

/** The broker's side of printing (ahl.DesktopPrint, through its service ahl.app_config): the desktop's Print portal. */
final class Desktop {
    static final String TAG = "AhlPrint";
    /** the job's advanced option with the portal's token for its Print call */
    static final String TOKEN = "io.github.jimbambuli.ahl.token";
    static final int DONE = 0, CANCELLED = 1, FAILED = 2;

    /** The desktop's print dialog over the window of task: DONE with the bundles settings and page and the token, CANCELLED or FAILED */
    static void dialog(String job, int task, String title, Bundle settings, Bundle page, BiConsumer<Integer, Bundle> answer) {
        Bundle x = new Bundle();
        x.putInt("task", task);
        x.putString("title", title);
        x.putBundle("settings", settings);
        x.putBundle("page", page);
        call("dialog", job, x, answer);
    }

    /** The document to the printer the dialog with this token chose */
    static void print(String job, String title, long token, ParcelFileDescriptor document, BiConsumer<Integer, Bundle> answer) {
        Bundle x = new Bundle();
        x.putString("title", title);
        x.putLong("token", token);
        x.putParcelable("fd", document);
        call("document", job, x, answer);
    }

    /** What the desktop still has open for the job goes: no answer comes any more */
    static void close(String job) {
        try { call("close", job, new Bundle(), null); }
        catch (RuntimeException e) { android.util.Log.w(TAG, "close: " + e); }
    }

    private static void call(String what, String job, Bundle x, BiConsumer<Integer, Bundle> answer) {
        x.putString("job", job);
        if (answer != null) x.putParcelable("messenger", new Messenger(new android.os.Handler(android.os.Looper.getMainLooper()) {
            @Override public void handleMessage(Message m) { answer.accept(m.what, m.getData()); }
        }));
        IBinder b = ServiceManager.getService("ahl.app_config");
        if (b == null) throw new IllegalStateException("no service ahl.app_config");
        Parcel data = Parcel.obtain(), reply = Parcel.obtain();
        try {
            data.writeString("print");
            data.writeString(what);
            data.writeBundle(x);
            b.transact(IBinder.FIRST_CALL_TRANSACTION, data, reply, 0);
            reply.readException();
        } catch (RemoteException e) {
            throw e.rethrowAsRuntimeException();
        } finally {
            data.recycle();
            reply.recycle();
        }
    }
}
