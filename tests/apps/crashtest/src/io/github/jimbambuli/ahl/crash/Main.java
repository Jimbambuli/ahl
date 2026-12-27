package io.github.jimbambuli.ahl.crash;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Bundle;
import android.os.IBinder;

/** Ends as the extra mode says: plain, chain, restore (SIGSEGV, the last two behind a handler of the app's), java (an exception), iso (its isolated process, it stays), forge (a report in the name of the process with the extras pid and uid); with the extra finish only in onDestroy, after finish(). */
public class Main extends Activity {
    static { System.loadLibrary("crash"); }
    static native void handler(boolean chained);
    static native void fault();
    static native String forge(int pid, int uid);

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        System.err.println("CR start " + getIntent().getStringExtra("mode") + " " + System.getProperty("os.arch"));
        if (getIntent().hasExtra("finish")) getWindow().getDecorView().postDelayed(this::finish, 1000);
        else getWindow().getDecorView().postDelayed(this::end, 1000);
    }
    @Override protected void onDestroy() {
        super.onDestroy();
        if (getIntent().hasExtra("finish")) end();
    }

    private void end() {
        String m = getIntent().getStringExtra("mode");
        if (m.equals("iso")) {
            bindService(new Intent(this, Iso.class), new ServiceConnection() {
                @Override public void onServiceConnected(ComponentName n, IBinder s) { }
                @Override public void onServiceDisconnected(ComponentName n) { System.err.println("CR iso gone"); unbindService(this); }   // else Android starts it again
            }, Context.BIND_AUTO_CREATE);
            return;
        }
        if (m.equals("forge")) { System.err.println("CR forge " + forge(getIntent().getIntExtra("pid", 0), getIntent().getIntExtra("uid", 0))); return; }
        if (m.equals("java")) throw new IllegalStateException("crashtest");
        if (!m.equals("plain")) handler(m.equals("chain"));
        fault();
    }
}
