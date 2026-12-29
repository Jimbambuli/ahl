package io.github.jimbambuli.ahl.isotest;

/** A service of the app's Private Compute Core: what it reaches of the app it belongs to; lines "PCC ..." */
public class PccSvc extends android.app.Service {
    @Override public android.os.IBinder onBind(android.content.Intent i) {
        System.loadLibrary("iso");
        int app = i.getIntExtra("app", 0);
        long file = Try.call(257, -100, i.getStringExtra("file"), 0, 0), environ = Try.call(257, -100, "/proc/" + app + "/environ", 0, 0);
        long net = Try.call(41, 2, 1, 0);
        String links;
        try { links = java.util.Collections.list(java.net.NetworkInterface.getNetworkInterfaces()).toString(); } catch (Exception e) { links = "" + e; }
        System.err.println("PCC service uid " + android.os.Process.myUid() + " pid " + android.os.Process.myPid() + " app-file " + r(file) + " app-environ " + r(environ)
                + " socket " + r(net) + " interfaces " + links.replace(' ', '_') + " data " + getDataDir());
        return new android.os.Binder();
    }
    private static String r(long v) { return v >= 0 ? "OPEN" : "e" + -v; }
}
