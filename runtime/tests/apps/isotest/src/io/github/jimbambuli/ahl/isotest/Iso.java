package io.github.jimbambuli.ahl.isotest;

import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;

/** An isolated service: "pid" and "tid" answer its pid and its main thread's tid, "try" (1) the results of Try.all, 2 those of Fds.report; 3 writes Inside to the descriptor it is given. */
public class Iso extends android.app.Service {
    @Override public IBinder onBind(Intent i) {
        return new Messenger(new Handler(Looper.getMainLooper()) {
            @Override public void handleMessage(Message m) {
                Bundle r = new Bundle();
                r.putInt("pid", android.os.Process.myPid());
                r.putInt("tid", android.os.Process.myTid());
                r.putString("preload", Preload.done);
                if (m.what == 1) {
                    Bundle b = m.getData();
                    System.loadLibrary("iso");
                    System.loadLibrary("isosh");
                    String w = "isolated" + android.os.Process.myUid();
                    String svc = Svc.probe(w, Svc.ISOLATED) + Svc.probe(w, Svc.APP) + Svc.probe(w, Svc.SYSTEM) + Svc.list(w);
                    try { r.putString("out", Try.all(b) + svc + Props.isolated(b) + Try.missing().replaceAll("(?m)^(?=.)", "missing ")); } catch (Throwable t) { r.putString("out", "FAILED " + t + "\n"); }
                }
                if (m.what == 2) r.putString("out", Fds.report("isolated"));
                if (m.what == 3) {
                    System.loadLibrary("iso");
                    Bundle b = m.getData(); b.setClassLoader(android.os.ParcelFileDescriptor.class.getClassLoader());
                    try { Inside.write(b.getParcelable("to", android.os.ParcelFileDescriptor.class), b.getString("apk")); } catch (Exception e) { NsProbe.log("FAILED " + e); }
                    return;
                }
                Message a = Message.obtain(null, m.what); a.setData(r);
                try { m.replyTo.send(a); } catch (android.os.RemoteException e) { }
            }
        }).getBinder();
    }
}
