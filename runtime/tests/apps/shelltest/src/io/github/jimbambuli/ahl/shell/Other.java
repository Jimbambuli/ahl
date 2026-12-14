package io.github.jimbambuli.ahl.shell;

import android.app.Service;
import android.content.Intent;
import android.os.Binder;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;

/** Another app's service (io.github.jimbambuli.ahl.shell2): calls the shell connection an instrumentation hands it */
public class Other extends Service {
    @Override public IBinder onBind(Intent intent) {
        return new Binder() {
            @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
                if (code != FIRST_CALL_TRANSACTION) return super.onTransact(code, data, reply, flags);
                String s;
                try { s = Shell.call(data.readStrongBinder(), "id"); } catch (Exception e) { s = e.toString(); }
                reply.writeString(s);
                return true;
            }
        };
    }
}
