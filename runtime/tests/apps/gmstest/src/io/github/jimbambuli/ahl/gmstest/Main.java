package io.github.jimbambuli.ahl.gmstest;

import android.accounts.AccountManager;
import android.accounts.AuthenticatorDescription;
import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.ServiceConnection;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.location.LocationManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Message;
import android.os.Messenger;
import java.security.MessageDigest;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** Test app (public SDK): what an app using Google Play Services gets from microG: the gms signature, the "com.google" authenticator, push registration, Play licensing and the location service. It asks for signature spoofing as microG does and reports what it got. Extra "microg" false: signatures only. Results are "GT ..." lines; without a Google account only up to the honest answer. */
public class Main extends Activity {
    static final String GMS = "com.google.android.gms", VENDING = "com.android.vending";
    static final String FAKE = "android.permission.FAKE_PACKAGE_SIGNATURE";
    static final String GOOGLE = "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83";
    static final String MICROG = "9bd06727e62796c0130eb6dab39b73157451582cbd138e86c468acc395d14165";
    static void log(String s) { System.err.println("GT " + s); }

    static String sha256(byte[] b) {
        try {
            StringBuilder sb = new StringBuilder();
            for (byte x : MessageDigest.getInstance("SHA-256").digest(b)) sb.append(String.format("%02x", x));
            return sb.toString();
        } catch (java.security.NoSuchAlgorithmException e) { throw new RuntimeException(e); }
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        HandlerThread t = new HandlerThread("gt"); t.start();
        new Handler(t.getLooper()).post(() -> {
            try { run(); } catch (Throwable e) { log("error " + e); }
            log("done " + (getIntent().getBooleanExtra("microg", true) ? "microg" : "signatures"));
        });
    }

    /** A package as its signer is reported (GET_SIGNATURES, GET_SIGNING_CERTIFICATES), whether it holds the spoofing permission, and what the package manager answers for Google's and microG's certificates. */
    void signer(String p) throws Exception {
        PackageManager pm = getPackageManager();
        try {
            PackageInfo pi = pm.getPackageInfo(p, PackageManager.GET_SIGNATURES | PackageManager.GET_SIGNING_CERTIFICATES);
            Signature[] s = pi.signatures, c = pi.signingInfo != null ? pi.signingInfo.getApkContentsSigners() : null;
            log("package " + p + " version " + pi.getLongVersionCode()
                    + " signature " + (s != null && s.length == 1 ? sha256(s[0].toByteArray()) : "count " + (s == null ? 0 : s.length))
                    + " signingInfo " + (c != null && c.length == 1 ? sha256(c[0].toByteArray()) : "count " + (c == null ? 0 : c.length))
                    + " spoofing " + (pm.checkPermission(FAKE, p) == PackageManager.PERMISSION_GRANTED ? "GRANTED" : "DENIED")
                    + " hasSigningCertificate google " + pm.hasSigningCertificate(p, hex(GOOGLE), PackageManager.CERT_INPUT_SHA256)
                    + " microg " + pm.hasSigningCertificate(p, hex(MICROG), PackageManager.CERT_INPUT_SHA256));
        } catch (PackageManager.NameNotFoundException e) { log("package " + p + " missing"); }
    }

    static byte[] hex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(s.substring(2 * i, 2 * i + 2), 16);
        return b;
    }

    void run() throws Exception {
        signer(getPackageName()); signer(GMS); signer(VENDING);
        log("checkSelfPermission(" + FAKE + ") = " + (checkSelfPermission(FAKE) == PackageManager.PERMISSION_GRANTED ? "GRANTED" : "DENIED"));
        if (!getIntent().getBooleanExtra("microg", true)) return;
        AccountManager am = AccountManager.get(this);
        for (AuthenticatorDescription d : am.getAuthenticatorTypes())
            if (d.type.equals("com.google")) log("authenticator com.google " + d.packageName);
        log("accounts com.google " + am.getAccountsByType("com.google").length);
        try {
            Bundle r = am.addAccount("com.google", null, null, null, null, null, null).getResult(30, TimeUnit.SECONDS);
            Intent i = r.getParcelable(AccountManager.KEY_INTENT, Intent.class);
            log("addAccount " + (i != null ? "intent " + (i.getComponent() != null ? i.getComponent().flattenToShortString() : i.getAction()) : r.keySet()));
        } catch (Exception e) { log("addAccount " + e); }

        // push as GCM/FCM clients send it (c2dm REGISTER); the answer comes to the messenger or as REGISTRATION broadcast
        CountDownLatch got = new CountDownLatch(1);
        String[] answer = new String[1];
        HandlerThread ht = new HandlerThread("reply"); ht.start();
        Handler h = new Handler(ht.getLooper()) {
            @Override public void handleMessage(Message m) {
                Intent i = m.obj instanceof Intent ? (Intent) m.obj : null;
                answer[0] = "messenger " + describe(i != null ? i.getExtras() : m.getData()); got.countDown();
            }
        };
        registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { answer[0] = "broadcast " + describe(i.getExtras()); got.countDown(); }
        }, new IntentFilter("com.google.android.c2dm.intent.REGISTRATION"), "com.google.android.c2dm.permission.SEND", h, Context.RECEIVER_EXPORTED);
        Intent reg = new Intent("com.google.android.c2dm.intent.REGISTER").setPackage(GMS)
                .putExtra("app", PendingIntent.getBroadcast(this, 0, new Intent(), PendingIntent.FLAG_IMMUTABLE))
                .putExtra("sender", "1234567890").putExtra("google.messenger", new Messenger(h));
        try {
            ComponentName c = startService(reg);
            log("register service " + (c != null ? c.flattenToShortString() : "none"));
            log("register answer " + (got.await(60, TimeUnit.SECONDS) ? answer[0] : "none in 60 s"));
        } catch (Exception e) { log("register " + e); }

        CountDownLatch bound = new CountDownLatch(1);  // Play licensing (LVL)
        ServiceConnection sc = new ServiceConnection() {
            public void onServiceConnected(ComponentName n, IBinder s) { log("licensing connected " + n.flattenToShortString()); bound.countDown(); }
            public void onServiceDisconnected(ComponentName n) {}
        };
        try {
            boolean ok = bindService(new Intent("com.android.vending.licensing.ILicensingService").setPackage(VENDING), sc, BIND_AUTO_CREATE);
            if (!ok || !bound.await(30, TimeUnit.SECONDS)) log("licensing " + (ok ? "no connection in 30 s" : "no service"));
            if (ok) unbindService(sc);
        } catch (SecurityException e) { log("licensing " + e); }

        // location as FusedLocationProviderClient asks (binds the gms service); a fix needs the user's settings in microG
        CountDownLatch loc = new CountDownLatch(1);
        ServiceConnection lc = new ServiceConnection() {
            public void onServiceConnected(ComponentName n, IBinder s) {
                String d; try { d = s.getInterfaceDescriptor(); } catch (android.os.RemoteException e) { d = e.toString(); }
                log("location service connected " + n.flattenToShortString() + " " + d); loc.countDown();
            }
            public void onServiceDisconnected(ComponentName n) {}
        };
        try {
            boolean ok = bindService(new Intent("com.google.android.location.internal.GoogleLocationManagerService.START").setPackage(GMS), lc, BIND_AUTO_CREATE);
            if (!ok || !loc.await(30, TimeUnit.SECONDS)) log("location service " + (ok ? "no connection in 30 s" : "none"));
            if (ok) unbindService(lc);
        } catch (SecurityException e) { log("location service " + e); }
        // microG installed by the user is no system package, so not the system's network provider; neither is this app's NotAProvider
        LocationManager lm = getSystemService(LocationManager.class);
        log("location providers " + lm.getAllProviders() + " network " + lm.hasProvider(LocationManager.NETWORK_PROVIDER));
    }

    static String describe(Bundle e) {
        if (e == null) return "empty";
        StringBuilder sb = new StringBuilder();
        for (String k : new java.util.TreeSet<>(e.keySet())) {
            Object v = e.get(k);
            String s = String.valueOf(v);
            sb.append(k).append('=').append(k.equals("registration_id") && s.length() > 12 ? "token(" + s.length() + ")" : s).append(' ');
        }
        return sb.toString().trim();
    }
}
