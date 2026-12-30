package io.github.jimbambuli.ahl.nbnet;

import android.app.Activity;
import android.os.Bundle;

/** For each ADDRESS/PORT of the extra "to": what native code reaches there by udp and tcp, a line "NBNET ..." each */
public class Main extends Activity {
    private static native String reach(String address, int port);

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        String to = getIntent().getStringExtra("to");
        if (to == null) return;
        System.loadLibrary("nbnet");
        new Thread(() -> {
            for (String s : to.split(" ")) {
                String[] a = s.split("/");
                for (String l : reach(a[0], Integer.parseInt(a[1])).split("\n")) System.err.println("NBNET " + s + " " + l);
            }
            System.err.println("NBNET done");
        }).start();
    }
}
