package io.github.jimbambuli.ahl.systest;

import android.app.Activity;
import android.app.AlarmManager;
import android.app.PendingIntent;
import android.app.job.JobInfo;
import android.app.job.JobScheduler;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaPlayer;
import android.media.MediaRecorder;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Bundle;
import android.os.SystemClock;

/**
 * System test app (broker smoke "sys"): network, audio, background work and AndroidKeyStore on the public SDK; every result is a "SYS ..." stderr line.
 * Steps come from the intent extra "io.github.jimbambuli.ahl.steps" (default: all, with "hold").
 */
public class Main extends Activity {
    static void log(String s) { System.err.println("SYS " + s); }
    static String devs(android.media.AudioDeviceInfo[] d) {
        StringBuilder b = new StringBuilder();
        for (android.media.AudioDeviceInfo i : d)
            b.append('[').append(i.getType()).append(' ').append(i.isSink() ? "sink" : "source").append(" '").append(i.getProductName())
             .append("' addr '").append(i.getAddress()).append("' ch ").append(java.util.Arrays.toString(i.getChannelCounts()))
             .append(" rates ").append(java.util.Arrays.toString(i.getSampleRates())).append(" enc ").append(java.util.Arrays.toString(i.getEncodings())).append(']');
        return b.toString();
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        String steps = getIntent().getStringExtra("io.github.jimbambuli.ahl.steps");
        final String st = steps == null ? "net,nsd,audio,jobs,keystore,hold" : steps;
        final Context app = getApplicationContext();
        log("start " + st);
        try { idle(app); } catch (Throwable e) { log("idle FAILED " + e); }
        try { links(app); } catch (Throwable e) { log("links FAILED " + e); }
        if (st.contains("hold")) Hold.start(app);
        if (st.contains("jobs")) jobs(app);  // they run while the other steps work
        new Thread(() -> {
            if (st.contains("keep")) try { keep(app); } catch (Throwable e) { log("keep FAILED " + e); e.printStackTrace(); }
            if (("," + st + ",").contains(",net,")) try { net(app); } catch (Throwable e) { log("net FAILED " + e); }
            if (st.contains("wifiloc")) try { wifiLocation(app); } catch (Throwable e) { log("wifiloc FAILED " + e); e.printStackTrace(); }
            if (st.contains("wifiold")) try { wifiOld(app); } catch (Throwable e) { log("wifiold FAILED " + e); e.printStackTrace(); }
            if (st.contains("wifioff")) try { wifiOff(app); } catch (Throwable e) { log("wifioff FAILED " + e); e.printStackTrace(); }
            if (st.contains("wifispec")) try { wifiSpecifier(app); } catch (Throwable e) { log("wifispec FAILED " + e); e.printStackTrace(); }
            if (st.contains("multinet")) try { multinet(app); } catch (Throwable e) { log("multinet FAILED " + e); e.printStackTrace(); }
            if (st.contains("vpn")) try { vpn(app); } catch (Throwable e) { log("vpn FAILED " + e); e.printStackTrace(); }
            if (st.contains("nsd")) try { nsd(app); } catch (Throwable e) { log("nsd FAILED " + e); e.printStackTrace(); }
            if (st.contains("audio")) try { audio(app); } catch (Throwable e) { log("audio FAILED " + e); }
            if (st.contains("nomic")) try { noMic(app); } catch (Throwable e) { log("nomic FAILED " + e); e.printStackTrace(); }
            if (st.contains("codec")) try { codec(); } catch (Throwable e) { log("codec FAILED " + e); e.printStackTrace(); }
            if (st.contains("clearkey")) try { clearKey(); } catch (Throwable e) { log("clearkey FAILED " + e); e.printStackTrace(); }
            if (st.contains("tenbit")) try { tenBit(); } catch (Throwable e) { log("tenbit FAILED " + e); e.printStackTrace(); }
            if (st.contains("mediasession")) try { mediaSession(app); } catch (Throwable e) { log("mediasession FAILED " + e); e.printStackTrace(); }
            try { localSocket(); } catch (Throwable e) { log("localsocket FAILED " + e); e.printStackTrace(); }
            if (st.contains("keystore")) try { keystore(); } catch (Throwable e) { log("keystore FAILED " + e); e.printStackTrace(); }
            // (not when Android brings the activity back after its process ended: the download goes on without it)
            if (st.contains("download") && b == null) try { download(app, getIntent().getStringExtra("io.github.jimbambuli.ahl.url")); }
            catch (Throwable e) { log("download FAILED " + e); e.printStackTrace(); }
            if (st.contains("audio")) try { ringtonePlayer(app); } catch (Throwable e) { log("ringtone FAILED " + e); e.printStackTrace(); }
            log("done");
        }, "systest").start();
    }

    @Override protected void onResume() {
        super.onResume();
        if (getIntent().getBooleanExtra("io.github.jimbambuli.ahl.headless", false)) finish();
    }

    @Override public boolean dispatchTouchEvent(android.view.MotionEvent e) {
        if (e.getActionMasked() != android.view.MotionEvent.ACTION_MOVE)
            log("touch " + android.view.MotionEvent.actionToString(e.getActionMasked()) + " task " + getTaskId());
        return super.dispatchTouchEvent(e);
    }

    @Override public boolean dispatchKeyEvent(android.view.KeyEvent e) {
        log("key " + (e.getAction() == android.view.KeyEvent.ACTION_DOWN ? "down " : "up ") + android.view.KeyEvent.keyCodeToString(e.getKeyCode()) + " task " + getTaskId());
        return super.dispatchKeyEvent(e);
    }

    /** Doze: the app is not exempt and cannot make itself so; methods the hidden API policy hides from its target SDK fail getMethod, as on a device. */
    static void idle(Context c) throws Exception {
        android.os.PowerManager pm = c.getSystemService(android.os.PowerManager.class);
        Object d = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "deviceidle");
        Object s = Class.forName("android.os.IDeviceIdleController$Stub").getMethod("asInterface", android.os.IBinder.class).invoke(null, d);
        Class<?> k = Class.forName("android.os.IDeviceIdleController");
        String r = "";
        for (String m : new String[] {"addPowerSaveWhitelistApp", "removePowerSaveWhitelistApp", "exitIdle"})
            r += " " + call(k, s, m, new Class<?>[] {String.class}, c.getPackageName());
        r += " " + call(k, s, "whitelistAppTemporarily", new Class<?>[] {String.class, int.class, int.class, String.class}, c.getPackageName(), 0, 0, "");
        String list;
        try { list = "" + ((String[]) k.getMethod("getFullPowerWhitelist").invoke(s)).length; }
        catch (NoSuchMethodException e) { list = "hidden"; }
        log("idle ignoring " + pm.isIgnoringBatteryOptimizations(c.getPackageName()) + " mode " + pm.isDeviceIdleMode() + " list " + list + r);
    }

    static String call(Class<?> k, Object s, String m, Class<?>[] types, Object... args) {
        try { k.getMethod(m, types).invoke(s, args); return "allowed"; }
        catch (NoSuchMethodException e) { return "hidden"; }
        catch (java.lang.reflect.InvocationTargetException e) { return e.getCause().getClass().getSimpleName(); }
        catch (IllegalAccessException e) { return "IllegalAccessException"; }
    }

    static void links(Context c) throws Exception {
        android.content.pm.verify.domain.DomainVerificationManager m = c.getSystemService(android.content.pm.verify.domain.DomainVerificationManager.class);
        android.content.pm.verify.domain.DomainVerificationUserState s = m.getDomainVerificationUserState(c.getPackageName());
        String none = "found";
        try { m.getDomainVerificationUserState("org.example.none"); } catch (android.content.pm.PackageManager.NameNotFoundException e) { none = "not found"; }
        log("links allowed " + s.isLinkHandlingAllowed() + " " + s.getHostToStateMap() + " " + s.getPackageName() + " other " + none);
    }

    static String caps(NetworkCapabilities nc) {
        if (nc == null) return "null";
        return "wifi=" + nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) + " ethernet=" + nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                + " internet=" + nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                + " validated=" + nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                + " notMetered=" + nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
                + " portal=" + nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL)
                + " capsSsid=" + nc.toString().contains(" SSID: ")   // getSsid is a system API
                + (nc.getTransportInfo() instanceof android.net.wifi.WifiInfo ? " " + wifi((android.net.wifi.WifiInfo) nc.getTransportInfo()) : "");
    }

    /** A media file in filesDir and in the shared storage's app directory: written on first start, found and played on every later one (smoke part keep). */
    static void keep(Context c) throws Exception {
        log("keep external storage " + android.os.Environment.getExternalStorageState() + " " + android.os.Environment.getExternalStorageDirectory());
        java.io.File[] dirs = {c.getFilesDir(), c.getExternalFilesDir(android.os.Environment.DIRECTORY_MOVIES)};
        String[] names = {"internal", "external"};
        for (int i = 0; i < dirs.length; i++) {
            if (dirs[i] == null) { log("keep " + names[i] + " no directory"); continue; }
            java.io.File f = new java.io.File(dirs[i], "keep.mp3");
            if (!f.exists()) {
                try (java.io.InputStream in = c.getAssets().open("tone880.mp3"); java.io.OutputStream out = new java.io.FileOutputStream(f)) {
                    byte[] b = new byte[8192]; int r;
                    while ((r = in.read(b)) > 0) out.write(b, 0, r);
                }
                log("keep " + names[i] + " wrote " + f + " " + f.length() + " bytes");
            }
            MediaPlayer mp = new MediaPlayer();
            try {
                mp.setDataSource(f.getPath());
                mp.prepare();
                log("keep " + names[i] + " opened " + f + " " + f.length() + " bytes duration " + mp.getDuration() + " ms");
            } catch (java.io.IOException e) {
                log("keep " + names[i] + " not opened " + f + " exists " + f.exists() + ": " + e);
            } finally { mp.release(); }
        }
    }

    static String wifi(android.net.wifi.WifiInfo w) {
        return "wifiinfo ssid=" + w.getSSID() + " bssid=" + w.getBSSID() + " rssi=" + w.getRssi() + " freq=" + w.getFrequency()
                + " speed=" + w.getLinkSpeed() + " security=" + w.getCurrentSecurityType();
    }

    static void wifiManager(Context c) {
        android.net.wifi.WifiManager wm = c.getSystemService(android.net.wifi.WifiManager.class);
        log("wifi manager " + (wm != null) + " feature " + c.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WIFI));
        if (wm == null) return;
        android.net.wifi.WifiManager.MulticastLock l = wm.createMulticastLock("ahl-systest");
        l.acquire();
        boolean held = l.isHeld();
        l.release();
        log("wifi multicast lock held " + held + " released " + !l.isHeld());
        log("wifi state " + wm.getWifiState() + " enabled " + wm.isWifiEnabled());
        wifiWatch(c, wm);
        wifiView(c, wm, "nolocation");
        // changes are refused as on a managed device; targeting Q or later setWifiEnabled returns false anyway
        android.os.UserManager um = c.getSystemService(android.os.UserManager.class);
        log("wifi restrictions change " + um.hasUserRestriction(android.os.UserManager.DISALLOW_CHANGE_WIFI_STATE)
                + " config " + um.hasUserRestriction(android.os.UserManager.DISALLOW_CONFIG_WIFI)
                + " add " + um.hasUserRestriction(android.os.UserManager.DISALLOW_ADD_WIFI_CONFIG) + " setWifiEnabled " + wm.setWifiEnabled(false));
        android.net.wifi.WifiNetworkSuggestion sug = new android.net.wifi.WifiNetworkSuggestion.Builder().setSsid("ahl-suggested")
                .setWpa2Passphrase("ahl-suggested-pass").build();
        log("wifi suggestion add " + wm.addNetworkSuggestions(java.util.List.of(sug)) + " state " + wm.getWifiState());
        wifiForged(wm);
    }

    /** An app cannot report Wi-Fi state or scan results itself: IWifiManager's calls need the network stack permission. Sent as a raw transaction with codes read from the Wi-Fi module's framework jar dex (not in the SDK). */
    static void wifiForged(android.net.wifi.WifiManager wm) {
        try {
            android.os.IBinder b = (android.os.IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "wifi");
            String jar = "/apex/com.android.wifi/javalib/framework-wifi.jar", stub = "Landroid/net/wifi/IWifiManager$Stub;";
            String state = forged(b, dexInt(jar, stub, "TRANSACTION_updateExternalWifiState"), true);
            String scans = forged(b, dexInt(jar, stub, "TRANSACTION_updateExternalScanResults"), false);
            log("wifi forged state " + state + " scans " + scans + " after: state " + wm.getWifiState());
        } catch (Throwable e) { log("wifi forged FAILED " + e); }
    }
    static int dexInt(String jar, String cls, String field) throws Exception {
        try (java.util.zip.ZipFile z = new java.util.zip.ZipFile(jar)) {
            for (java.util.Enumeration<? extends java.util.zip.ZipEntry> en = z.entries(); en.hasMoreElements(); ) {
                java.util.zip.ZipEntry e = en.nextElement();
                if (!e.getName().matches("classes[0-9]*\\.dex")) continue;
                java.nio.ByteBuffer d = java.nio.ByteBuffer.wrap(z.getInputStream(e).readAllBytes()).order(java.nio.ByteOrder.LITTLE_ENDIAN);
                int types = d.getInt(0x44), fields = d.getInt(0x54), ncls = d.getInt(0x60), classes = d.getInt(0x64);
                for (int k = 0; k < ncls; k++) {
                    int c = classes + 32 * k;
                    if (!dexString(d, d.getInt(types + 4 * d.getInt(c))).equals(cls)) continue;
                    int[] o = {d.getInt(c + 24)}, v = {d.getInt(c + 28)};
                    int nstatic = uleb(d, o); uleb(d, o); uleb(d, o); uleb(d, o);
                    int nvalues = uleb(d, v), idx = 0;
                    for (int i = 0; i < nstatic && i < nvalues; i++) {
                        idx += uleb(d, o); uleb(d, o);
                        int h = d.get(v[0]++) & 0xff, type = h & 0x1f, size = (h >> 5) + 1;
                        if (type == 0x1c || type == 0x1d) break;
                        long x = 0;
                        if (type != 0x1e && type != 0x1f) { for (int j = 0; j < size; j++) x |= (long) (d.get(v[0] + j) & 0xff) << (8 * j); v[0] += size; }
                        if (type == 0x04 && dexString(d, d.getInt(fields + 8 * idx + 4)).equals(field)) return (int) x;
                    }
                }
            }
        }
        throw new NoSuchFieldException(field);
    }
    static int uleb(java.nio.ByteBuffer d, int[] o) {
        int r = 0, s = 0, b;
        do { b = d.get(o[0]++) & 0xff; r |= (b & 0x7f) << s; s += 7; } while (b >= 0x80);
        return r;
    }
    static String dexString(java.nio.ByteBuffer d, int i) {
        int[] o = {d.getInt(d.getInt(0x3c) + 4 * i)};
        uleb(d, o);
        StringBuilder b = new StringBuilder();
        for (int x; (x = d.get(o[0]++)) != 0; ) b.append((char) (x & 0xff));
        return b.toString();
    }
    static String forged(android.os.IBinder b, int code, boolean state) throws android.os.RemoteException {
        android.os.Parcel d = android.os.Parcel.obtain(), r = android.os.Parcel.obtain();
        try {
            d.writeInterfaceToken("android.net.wifi.IWifiManager");
            if (state) { d.writeInt(android.net.wifi.WifiManager.WIFI_STATE_DISABLED); d.writeInt(0); d.writeInt(0); }
            else { d.writeInt(0); d.writeBoolean(false); }
            b.transact(code, d, r, 0);
            r.readException();
            return "accepted";
        } catch (SecurityException e) { return "SecurityException";
        } catch (RuntimeException e) { return e.getClass().getSimpleName();
        } finally { d.recycle(); r.recycle(); }
    }

    static void wifiWatch(Context c, android.net.wifi.WifiManager wm) {
        android.content.BroadcastReceiver r = new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context x, android.content.Intent i) {
                String a = i.getAction();
                if (android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION.equals(a))
                    log("wifi broadcast state " + i.getIntExtra(android.net.wifi.WifiManager.EXTRA_WIFI_STATE, -1) + " previous "
                            + i.getIntExtra(android.net.wifi.WifiManager.EXTRA_PREVIOUS_WIFI_STATE, -1) + " enabled " + wm.isWifiEnabled());
                else if (android.net.wifi.WifiManager.NETWORK_STATE_CHANGED_ACTION.equals(a)) {
                    android.net.NetworkInfo ni = i.getParcelableExtra(android.net.wifi.WifiManager.EXTRA_NETWORK_INFO, android.net.NetworkInfo.class);
                    log("wifi broadcast network " + (ni == null ? null : ni.getDetailedState()));
                } else if (android.net.wifi.WifiManager.RSSI_CHANGED_ACTION.equals(a))
                    log("wifi broadcast rssi " + i.getIntExtra(android.net.wifi.WifiManager.EXTRA_NEW_RSSI, 0));
                else if (android.net.wifi.WifiManager.SCAN_RESULTS_AVAILABLE_ACTION.equals(a))
                    log("wifi broadcast scan updated " + i.getBooleanExtra(android.net.wifi.WifiManager.EXTRA_RESULTS_UPDATED, false));
            }
        };
        android.content.IntentFilter f = new android.content.IntentFilter();
        for (String a : new String[] {android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION, android.net.wifi.WifiManager.NETWORK_STATE_CHANGED_ACTION,
                android.net.wifi.WifiManager.RSSI_CHANGED_ACTION, android.net.wifi.WifiManager.SCAN_RESULTS_AVAILABLE_ACTION}) f.addAction(a);
        c.registerReceiver(r, f, Context.RECEIVER_EXPORTED);
        // API 36 flagged API: not in every SDK this compiles against
        try {
            Class<?> l = Class.forName("android.net.wifi.WifiManager$WifiStateChangedListener");
            Object o = java.lang.reflect.Proxy.newProxyInstance(l.getClassLoader(), new Class<?>[] {l}, (p, m, a) -> {
                if (m.getName().equals("onWifiStateChanged")) log("wifi listener state " + wm.getWifiState());
                return null;
            });
            wm.getClass().getMethod("addWifiStateChangedListener", java.util.concurrent.Executor.class, l).invoke(wm, c.getMainExecutor(), o);
        } catch (ReflectiveOperationException e) { log("wifi listener none " + e); }
    }

    static void wifiView(Context c, android.net.wifi.WifiManager wm, String tag) {
        android.net.wifi.WifiInfo i = wm.getConnectionInfo();
        log("wifi " + tag + " info ssid " + i.getSSID() + " bssid " + i.getBSSID() + " rssi " + i.getRssi() + " freq " + i.getFrequency()
                + " speed " + i.getLinkSpeed() + " ip " + v4(i.getIpAddress()) + " id " + i.getNetworkId() + " supplicant " + i.getSupplicantState()
                + " mac " + i.getMacAddress());
        ConnectivityManager cm = c.getSystemService(ConnectivityManager.class);
        for (Network n : cm.getAllNetworks()) log("wifi " + tag + " caps " + caps(cm.getNetworkCapabilities(n)));
        android.net.DhcpInfo d = wm.getDhcpInfo();
        log("wifi " + tag + " dhcp ip " + v4(d.ipAddress) + " gw " + v4(d.gateway) + " dns " + v4(d.dns1) + " server " + v4(d.serverAddress)
                + " lease " + d.leaseDuration);
        StringBuilder b = new StringBuilder();
        try {
            java.util.List<android.net.wifi.ScanResult> rs = new java.util.ArrayList<>(wm.getScanResults());
            rs.sort((x, y) -> String.valueOf(x.BSSID).compareTo(String.valueOf(y.BSSID)));
            for (android.net.wifi.ScanResult r : rs)
                b.append(" [").append(r.getWifiSsid()).append(' ').append(r.BSSID).append(' ').append(r.level).append(' ').append(r.frequency)
                 .append(' ').append(r.capabilities).append(" width ").append(r.channelWidth).append(']');
        } catch (SecurityException e) { b.append(" denied"); }
        log("wifi " + tag + " results:" + b);
        log("wifi " + tag + " startScan " + wm.startScan());
    }

    /** An app of an old target SDK (systest28, target 28) may switch Wi-Fi and read saved networks with the location permission. */
    static void wifiOld(Context c) throws Exception {
        android.net.wifi.WifiManager wm = c.getSystemService(android.net.wifi.WifiManager.class);
        if (wm == null) { log("wifiold manager null"); return; }
        boolean off = wm.setWifiEnabled(false);
        Thread.sleep(500);
        int state = wm.getWifiState();
        boolean on = wm.setWifiEnabled(true);
        Thread.sleep(500);
        StringBuilder b = new StringBuilder();
        for (android.net.wifi.WifiConfiguration w : wm.getConfiguredNetworks()) b.append(' ').append(w.SSID).append('/').append(w.networkId);
        log("wifiold bands 2.4 " + wm.is24GHzBandSupported() + " 5 " + wm.is5GHzBandSupported() + " 6 " + wm.is6GHzBandSupported() + " 60 " + wm.is60GHzBandSupported());
        log("wifiold target " + c.getApplicationInfo().targetSdkVersion + " setWifiEnabled " + off + " state " + state + " enable " + on
                + " state " + wm.getWifiState() + " enabled " + wm.isWifiEnabled() + " saved" + b);
    }

    /** A local Wi-Fi network request by SSID (WifiNetworkSpecifier): available, unavailable or nothing within 10 s. */
    static void wifiSpecifier(Context c) throws Exception {
        ConnectivityManager cm = c.getSystemService(ConnectivityManager.class);
        android.net.wifi.WifiManager wm = c.getSystemService(android.net.wifi.WifiManager.class);
        if (wm == null) { log("wifispec manager null"); return; }
        java.util.concurrent.LinkedBlockingQueue<String> got = new java.util.concurrent.LinkedBlockingQueue<>();
        ConnectivityManager.NetworkCallback cb = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network n) { got.add("available"); }
            @Override public void onUnavailable() { got.add("unavailable"); }
        };
        android.net.NetworkRequest r = new android.net.NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(new android.net.wifi.WifiNetworkSpecifier.Builder().setSsid("ahl-device").setWpa2Passphrase("ahl-test-1234").build())
                .build();
        long t0 = System.currentTimeMillis();
        try { cm.requestNetwork(r, cb, 10000); } catch (RuntimeException e) { log("wifispec request " + e); return; }
        String a = got.poll(12, java.util.concurrent.TimeUnit.SECONDS);
        log("wifispec result " + a + " after " + ((System.currentTimeMillis() - t0) / 1000) + " s state " + wm.getWifiState());
        try { cm.unregisterNetworkCallback(cb); } catch (RuntimeException e) { }
    }

    /** A desktop without a Wi-Fi device behaves like a device with Wi-Fi off; switching on is refused (target Q+: false). */
    static void wifiOff(Context c) throws Exception {
        android.net.wifi.WifiManager wm = c.getSystemService(android.net.wifi.WifiManager.class);
        log("wifioff manager " + (wm != null) + " feature " + c.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WIFI));
        if (wm == null) return;
        log("wifioff state " + wm.getWifiState() + " enabled " + wm.isWifiEnabled());
        wifiView(c, wm, "off");
        boolean on = wm.setWifiEnabled(true);
        Thread.sleep(1000);
        log("wifioff enable " + on + " state " + wm.getWifiState() + " enabled " + wm.isWifiEnabled());
    }

    static void wifiLocation(Context c) throws Exception {
        android.net.wifi.WifiManager wm = c.getSystemService(android.net.wifi.WifiManager.class);
        if (wm == null) { log("wifiloc manager null"); return; }
        wifiWatch(c, wm);
        log("wifiloc location " + c.getSystemService(android.location.LocationManager.class).isLocationEnabled() + " permission "
                + (c.checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED));
        wifiView(c, wm, "location");
    }

    static void net(Context c) throws Exception {
        try { wifiManager(c); } catch (Throwable e) { log("wifi FAILED " + e); }
        ConnectivityManager cm = c.getSystemService(ConnectivityManager.class);
        Network n = cm.getActiveNetwork();
        log("net active " + n + " " + caps(cm.getNetworkCapabilities(n)));
        android.net.NetworkInfo ni = cm.getActiveNetworkInfo();
        log("net info " + (ni == null ? "null" : ni.getTypeName() + " connected=" + ni.isConnected()) + " metered=" + cm.isActiveNetworkMetered());
        LinkProperties lp = cm.getLinkProperties(n);
        log("net link " + (lp == null ? "null" : "iface=" + lp.getInterfaceName() + " addrs=" + lp.getLinkAddresses().size()
                + " dns=" + lp.getDnsServers().size() + " routes=" + lp.getRoutes().size()));
        final java.util.concurrent.CountDownLatch avail = new java.util.concurrent.CountDownLatch(1);
        cm.registerDefaultNetworkCallback(new ConnectivityManager.NetworkCallback() {
            boolean lost;
            @Override public void onAvailable(Network net) { log("net callback onAvailable " + net); avail.countDown(); if (lost) Hold.release("network back"); }
            @Override public void onCapabilitiesChanged(Network net, NetworkCapabilities nc) { log("net callback onCapabilitiesChanged " + caps(nc)); }
            @Override public void onLinkPropertiesChanged(Network net, LinkProperties l) { log("net callback onLinkPropertiesChanged iface=" + l.getInterfaceName()); }
            @Override public void onLost(Network net) { log("net callback onLost " + net); lost = true; }
        });
        log("net callback registered, available " + avail.await(5, java.util.concurrent.TimeUnit.SECONDS));
        // a Wi-Fi network beside the default is up only while a request needs it
        cm.requestNetwork(new android.net.NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), new ConnectivityManager.NetworkCallback() { });
        cm.registerNetworkCallback(new android.net.NetworkRequest.Builder().build(), new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network net) { log("net listen onAvailable " + net + " " + caps(cm.getNetworkCapabilities(net)) + " all=" + cm.getAllNetworks().length); }
            // ConnectivityService tells of the loss before it takes the network off its list: counted a little later
            @Override public void onLost(Network net) {
                log("net listen onLost " + net);
                new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(
                        () -> log("net after onLost " + net + " all=" + cm.getAllNetworks().length + " active=" + cm.getActiveNetwork()), 500);
            }
        });
        String host = System.getProperty("ahl.systest.host", "example.org");
        long t = SystemClock.elapsedRealtime();
        java.net.InetAddress[] a = java.net.InetAddress.getAllByName(host);
        log("net dns " + host + " -> " + a.length + " addresses in " + (SystemClock.elapsedRealtime() - t) + " ms");
        if (n != null) log("net dns via network " + n.getAllByName(host).length + " addresses");
        java.util.concurrent.CountDownLatch dq = new java.util.concurrent.CountDownLatch(2);
        android.net.DnsResolver.Callback<byte[]> raw = new android.net.DnsResolver.Callback<byte[]>() {
            @Override public void onAnswer(byte[] answer, int rcode) { log("net dnsresolver raw rcode " + rcode + " answer " + (answer.length > 12) + " " + ((answer[6] << 8) | (answer[7] & 0xff)) + " records"); dq.countDown(); }
            @Override public void onError(android.net.DnsResolver.DnsException e) { log("net dnsresolver raw error " + e.code + " " + e); dq.countDown(); }
        };
        android.net.DnsResolver.getInstance().rawQuery(n, host, android.net.DnsResolver.CLASS_IN, android.net.DnsResolver.TYPE_A, android.net.DnsResolver.FLAG_EMPTY, Runnable::run, null, raw);
        android.net.DnsResolver.getInstance().query(n, host, android.net.DnsResolver.FLAG_EMPTY, Runnable::run, null, new android.net.DnsResolver.Callback<java.util.List<java.net.InetAddress>>() {
            @Override public void onAnswer(java.util.List<java.net.InetAddress> answer, int rcode) { log("net dnsresolver query rcode " + rcode + " " + answer.size() + " addresses"); dq.countDown(); }
            @Override public void onError(android.net.DnsResolver.DnsException e) { log("net dnsresolver query error " + e.code + " " + e); dq.countDown(); }
        });
        log("net dnsresolver answered " + dq.await(10, java.util.concurrent.TimeUnit.SECONDS));
        java.net.URL u = new java.net.URL("https://" + host + "/");
        javax.net.ssl.HttpsURLConnection h = (javax.net.ssl.HttpsURLConnection) (n != null ? n.openConnection(u) : u.openConnection());
        h.setConnectTimeout(10000); h.setReadTimeout(10000);
        int code = h.getResponseCode();
        byte[] buf = new byte[65536]; int len = 0, r;
        java.io.InputStream in = h.getInputStream();
        while ((r = in.read(buf)) > 0) len += r;
        log("net https " + u + " -> " + code + " " + len + " bytes cipher " + h.getCipherSuite());
        h.disconnect();
    }

    static short[] sine(int rate, double freq, double secs) {
        short[] s = new short[(int) (rate * secs)];
        for (int i = 0; i < s.length; i++) s[i] = (short) (12000 * Math.sin(2 * Math.PI * freq * i / rate));
        return s;
    }

    /** SystemUI's ringtone player: another process; stopAsync is oneway, so the player refuses it and the caller sees no exception. */
    static void ringtonePlayer(Context c) throws Exception {
        Object p = AudioManager.class.getMethod("getRingtonePlayer").invoke(c.getSystemService(AudioManager.class));
        if (p == null) { log("ringtone player null"); return; }
        Class<?> k = Class.forName("android.media.IRingtonePlayer");
        android.os.IBinder b = (android.os.IBinder) k.getMethod("asBinder").invoke(p);
        String title = (String) k.getMethod("getTitle", android.net.Uri.class).invoke(p, android.net.Uri.parse("file:///ahl/ringtones/tone660.ogg"));
        boolean playing = (Boolean) k.getMethod("isPlaying", android.os.IBinder.class).invoke(p, new android.os.Binder());
        String async;
        try { k.getMethod("stopAsync").invoke(p); async = "allowed"; }
        catch (java.lang.reflect.InvocationTargetException e) { async = e.getCause().getClass().getSimpleName(); }
        log("ringtone player remote " + (b.queryLocalInterface("android.media.IRingtonePlayer") == null) + " title " + title + " playing " + playing + " async " + async);
    }

    /** MediaDrm on AOSP's ClearKey plugin (a lazy HAL). */
    static void clearKey() throws Exception {
        java.util.UUID id = new java.util.UUID(0xe2719d58a985b3c9L, 0x781ab030af78d30eL);
        boolean supported = android.media.MediaDrm.isCryptoSchemeSupported(id);
        try (android.media.MediaDrm d = new android.media.MediaDrm(id)) {
            byte[] s = d.openSession();
            log("clearkey supported " + supported + " session " + s.length);
            d.closeSession(s);
        }
    }

    /** A picture of 10 bits (P010, BT.2020 HLG, as an HDR video's) on a SurfaceView for 1 s, its left half darker: read back by the app's renderer (PixelCopy); SurfaceFlinger converts it for the screen. */
    void tenBit() throws Exception {
        final int w = 320, h = 240;
        final android.view.SurfaceView v = new android.view.SurfaceView(this);
        final java.util.concurrent.CountDownLatch made = new java.util.concurrent.CountDownLatch(1), read = new java.util.concurrent.CountDownLatch(1);
        v.getHolder().setFixedSize(w, h);
        v.getHolder().addCallback(new android.view.SurfaceHolder.Callback() {
            @Override public void surfaceCreated(android.view.SurfaceHolder s) { made.countDown(); }
            @Override public void surfaceChanged(android.view.SurfaceHolder s, int f, int x, int y) { }
            @Override public void surfaceDestroyed(android.view.SurfaceHolder s) { }
        });
        runOnUiThread(() -> setContentView(v));
        if (!made.await(20, java.util.concurrent.TimeUnit.SECONDS)) throw new IllegalStateException("no surface");
        try (android.media.ImageWriter iw = new android.media.ImageWriter.Builder(v.getHolder().getSurface()).setMaxImages(2)
                .setHardwareBufferFormat(android.hardware.HardwareBuffer.YCBCR_P010).setDataSpace(android.hardware.DataSpace.DATASPACE_BT2020_HLG).build()) {
            for (int n = 0; n < 10; n++) {
                android.media.Image im = iw.dequeueInputImage();
                for (int k = 0; k < 3; k++) {
                    android.media.Image.Plane p = im.getPlanes()[k];
                    java.nio.ByteBuffer b = p.getBuffer().order(java.nio.ByteOrder.LITTLE_ENDIAN);
                    int pw = k == 0 ? w : w / 2, ph = k == 0 ? h : h / 2;
                    for (int y = 0; y < ph; y++) for (int x = 0; x < pw; x++)
                        b.putShort(y * p.getRowStride() + x * p.getPixelStride(), (short) ((k > 0 ? 512 : x < pw / 2 ? 300 : 700) << 6));
                }
                iw.queueInputImage(im);
                SystemClock.sleep(100);
            }
            android.graphics.Bitmap m = android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.ARGB_8888);
            int[] result = {-1};
            android.view.PixelCopy.request(v, m, c -> { result[0] = c; read.countDown(); }, new android.os.Handler(android.os.Looper.getMainLooper()));
            read.await(10, java.util.concurrent.TimeUnit.SECONDS);
            log("tenbit copy " + result[0] + " left " + Integer.toHexString(m.getPixel(w / 4, h / 2)) + " right " + Integer.toHexString(m.getPixel(3 * w / 4, h / 2)));
        }
    }

    /** The first H.264 encoder and decoder (GPU's c2.ahl.* where VA-API has them): 10 flat 320x240 pictures through the encoder into the decoder, mean luma of the output. */
    static void codec() throws Exception {
        String enc = null, dec = null;
        for (android.media.MediaCodecInfo i : new android.media.MediaCodecList(android.media.MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (i.isAlias() || !java.util.Arrays.asList(i.getSupportedTypes()).contains("video/avc")) continue;
            if (i.isEncoder() && enc == null) enc = i.getName();
            if (!i.isEncoder() && dec == null) dec = i.getName();
        }
        log("codec avc encoder " + enc + " decoder " + dec);
        final int w = 320, h = 240, n = 10;
        android.media.MediaFormat f = android.media.MediaFormat.createVideoFormat("video/avc", w, h);
        f.setInteger(android.media.MediaFormat.KEY_COLOR_FORMAT, android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible);
        f.setInteger(android.media.MediaFormat.KEY_BIT_RATE, 2000000);
        f.setInteger(android.media.MediaFormat.KEY_FRAME_RATE, 30);
        f.setInteger(android.media.MediaFormat.KEY_I_FRAME_INTERVAL, 1);
        android.media.MediaCodec e = android.media.MediaCodec.createByCodecName(enc), d = android.media.MediaCodec.createByCodecName(dec);
        e.configure(f, null, null, android.media.MediaCodec.CONFIGURE_FLAG_ENCODE);
        e.start();
        boolean dStarted = false;
        int in = 0, packets = 0, frames = 0;
        StringBuilder luma = new StringBuilder();
        android.media.MediaCodec.BufferInfo bi = new android.media.MediaCodec.BufferInfo();
        java.util.ArrayDeque<Object[]> stream = new java.util.ArrayDeque<>();
        boolean eEos = false, dEos = false, dInEos = false;
        long t0 = SystemClock.elapsedRealtime();
        while (!dEos && SystemClock.elapsedRealtime() - t0 < 20000) {
            if (in <= n) {
                int i = e.dequeueInputBuffer(1000);
                if (i >= 0) {
                    if (in == n) e.queueInputBuffer(i, 0, 0, in * 33333L, android.media.MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                    else {
                        android.media.Image im = e.getInputImage(i);
                        android.media.Image.Plane[] pl = im.getPlanes();
                        for (int k = 0; k < 3; k++) {
                            java.nio.ByteBuffer b = pl[k].getBuffer();
                            int pw = k == 0 ? w : w / 2, ph = k == 0 ? h : h / 2;
                            for (int y = 0; y < ph; y++) for (int x = 0; x < pw; x++)
                                b.put(y * pl[k].getRowStride() + x * pl[k].getPixelStride(), (byte) (k == 0 ? 16 * (in + 1) : 128));
                        }
                        e.queueInputBuffer(i, 0, w * h * 3 / 2, in * 33333L, 0);
                    }
                    in++;
                }
            }
            if (!eEos) {
                int o = e.dequeueOutputBuffer(bi, 1000);
                if (o >= 0) {
                    java.nio.ByteBuffer ob = e.getOutputBuffer(o);
                    byte[] data = new byte[bi.size];
                    ob.position(bi.offset); ob.get(data);
                    if ((bi.flags & android.media.MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) {
                        f.setByteBuffer("csd-0", java.nio.ByteBuffer.wrap(data));
                    } else if (bi.size > 0) {
                        stream.add(new Object[] {data, bi.presentationTimeUs});
                        packets++;
                    }
                    if ((bi.flags & android.media.MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) eEos = true;
                    e.releaseOutputBuffer(o, false);
                }
            }
            if (!dStarted && f.containsKey("csd-0")) {
                d.configure(withCsd(w, h, f), null, null, 0);
                d.start();
                dStarted = true;
            }
            if (dStarted && !dInEos && (!stream.isEmpty() || eEos)) {
                int i = d.dequeueInputBuffer(1000);
                if (i >= 0) {
                    if (stream.isEmpty()) { d.queueInputBuffer(i, 0, 0, 0, android.media.MediaCodec.BUFFER_FLAG_END_OF_STREAM); dInEos = true; }
                    else {
                        Object[] p = stream.poll();
                        byte[] data = (byte[]) p[0];
                        d.getInputBuffer(i).put(data);
                        d.queueInputBuffer(i, 0, data.length, (Long) p[1], 0);
                    }
                }
            }
            if (dStarted) {
                int o = d.dequeueOutputBuffer(bi, 1000);
                if (o >= 0) {
                    if (bi.size > 0) {
                        android.media.Image im = d.getOutputImage(o);
                        android.media.Image.Plane y = im.getPlanes()[0];
                        long sum = 0;
                        for (int r = h / 4; r < 3 * h / 4; r++) for (int x = w / 4; x < 3 * w / 4; x++) sum += y.getBuffer().get(r * y.getRowStride() + x * y.getPixelStride()) & 0xff;
                        luma.append(' ').append(sum / (w / 2 * h / 2));
                        frames++;
                    }
                    if ((bi.flags & android.media.MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) dEos = true;
                    d.releaseOutputBuffer(o, false);
                }
            }
        }
        e.stop(); e.release();
        if (dStarted) d.stop();
        d.release();
        log("codec packets " + packets + " frames " + frames + " luma" + luma);
        codecRates(enc);
    }

    /** A media session as a player app has one (the desktop's media widget shows it): metadata, state and transport controls. */
    static android.media.session.MediaSession session;
    static void mediaSession(Context c) {
        final android.media.session.MediaSession s = new android.media.session.MediaSession(c, "systest");
        session = s;
        s.setCallback(new android.media.session.MediaSession.Callback() {
            @Override public void onPlay() { log("mediasession onPlay"); sessionState(android.media.session.PlaybackState.STATE_PLAYING, 2000); }
            @Override public void onPause() { log("mediasession onPause"); sessionState(android.media.session.PlaybackState.STATE_PAUSED, 3000); }
            @Override public void onSkipToNext() { log("mediasession onSkipToNext"); }
            @Override public void onSeekTo(long p) { log("mediasession onSeekTo " + p); sessionState(android.media.session.PlaybackState.STATE_PAUSED, p); }
            @Override public void onStop() { log("mediasession onStop"); s.setActive(false); s.release(); log("mediasession released"); }
        }, new android.os.Handler(android.os.Looper.getMainLooper()));
        s.setMetadata(new android.media.MediaMetadata.Builder().putString(android.media.MediaMetadata.METADATA_KEY_TITLE, "Title ä")
                .putString(android.media.MediaMetadata.METADATA_KEY_ARTIST, "Künstlerin").putString(android.media.MediaMetadata.METADATA_KEY_ALBUM, "Album")
                .putString(android.media.MediaMetadata.METADATA_KEY_MEDIA_ID, "track-1")
                .putLong(android.media.MediaMetadata.METADATA_KEY_DURATION, 90000).build());
        sessionState(android.media.session.PlaybackState.STATE_PAUSED, 1000);
        s.setSessionActivity(PendingIntent.getActivity(c, 1, new Intent(c, Main.class), PendingIntent.FLAG_IMMUTABLE));
        s.setActive(true);
        log("mediasession active");
    }

    /** The bit rate raised while encoding noise (200, then 1000 kbit/s, 2 s each): kbit/s of the last second of each. */
    static void codecRates(String enc) throws Exception {
        final int w = 320, h = 240, n = 120;
        android.media.MediaFormat f = android.media.MediaFormat.createVideoFormat("video/avc", w, h);
        f.setInteger(android.media.MediaFormat.KEY_COLOR_FORMAT, android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible);
        f.setInteger(android.media.MediaFormat.KEY_BIT_RATE, 200000);
        f.setInteger(android.media.MediaFormat.KEY_FRAME_RATE, 30);
        f.setInteger(android.media.MediaFormat.KEY_I_FRAME_INTERVAL, -1);
        android.media.MediaCodec e = android.media.MediaCodec.createByCodecName(enc);
        e.configure(f, null, null, android.media.MediaCodec.CONFIGURE_FLAG_ENCODE);
        e.start();
        java.util.Random random = new java.util.Random(1);
        byte[] row = new byte[w];
        android.media.MediaCodec.BufferInfo bi = new android.media.MediaCodec.BufferInfo();
        long[] bytes = new long[2];
        int in = 0, out = 0;
        long end = SystemClock.elapsedRealtime() + 20000;
        while (out < n && SystemClock.elapsedRealtime() < end) {
            int i = in == out && in < n ? e.dequeueInputBuffer(100000) : -1;   // one at a time: the change applies to the next picture
            if (i >= 0) {
                if (in == n / 2) { Bundle b = new Bundle(); b.putInt(android.media.MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, 1000000); e.setParameters(b); }
                android.media.Image.Plane y = e.getInputImage(i).getPlanes()[0];
                for (int l = 0; l < h; l++) {
                    random.nextBytes(row);
                    for (int x = 0; x < w; x++) row[x] = (byte) (128 + row[x] / 8);
                    y.getBuffer().position(l * y.getRowStride()); y.getBuffer().put(row);
                }
                e.queueInputBuffer(i, 0, w * h * 3 / 2, in++ * 33333L, 0);
            }
            int o = e.dequeueOutputBuffer(bi, 100000);
            if (o < 0) continue;
            if ((bi.flags & android.media.MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) { if (out % (n / 2) >= 30) bytes[out / (n / 2)] += bi.size; out++; }
            e.releaseOutputBuffer(o, false);
        }
        e.stop(); e.release();
        log("codec rates " + bytes[0] / 125 + " " + bytes[1] / 125);
    }
    static void sessionState(int state, long position) {
        session.setPlaybackState(new android.media.session.PlaybackState.Builder().setState(state, position, 1f)
                .setActions(android.media.session.PlaybackState.ACTION_PLAY | android.media.session.PlaybackState.ACTION_PAUSE
                        | android.media.session.PlaybackState.ACTION_PLAY_PAUSE | android.media.session.PlaybackState.ACTION_STOP
                        | android.media.session.PlaybackState.ACTION_SKIP_TO_NEXT | android.media.session.PlaybackState.ACTION_SEEK_TO).build());
    }

    static android.media.MediaFormat withCsd(int w, int h, android.media.MediaFormat from) {
        android.media.MediaFormat f = android.media.MediaFormat.createVideoFormat("video/avc", w, h);
        f.setByteBuffer("csd-0", from.getByteBuffer("csd-0"));
        return f;
    }

    static void audio(Context c) throws Exception {
        AudioManager am = c.getSystemService(AudioManager.class);
        int max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
        am.setStreamVolume(AudioManager.STREAM_MUSIC, max / 2, 0);
        log("audio volume music " + am.getStreamVolume(AudioManager.STREAM_MUSIC) + "/" + max);
        AudioAttributes attrs = new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();
        android.media.AudioFocusRequest fr = new android.media.AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN).setAudioAttributes(attrs)
                .setOnAudioFocusChangeListener(f -> log("audio focus change " + f)).build();
        log("audio focus request " + am.requestAudioFocus(fr));

        log("audio devices out " + devs(am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) + " in " + devs(am.getDevices(AudioManager.GET_DEVICES_INPUTS)));
        log("audio devices for media " + devs(am.getAudioDevicesForAttributes(attrs).toArray(new android.media.AudioDeviceInfo[0])));
        final java.util.concurrent.CountDownLatch there = new java.util.concurrent.CountDownLatch(1), plugged = new java.util.concurrent.CountDownLatch(1),
                unplugged = new java.util.concurrent.CountDownLatch(1);
        android.os.HandlerThread cbt = new android.os.HandlerThread("devcb"); cbt.start();
        android.media.AudioDeviceCallback cb = new android.media.AudioDeviceCallback() {
            @Override public void onAudioDevicesAdded(android.media.AudioDeviceInfo[] d) {
                log("audio devcb added " + devs(d));
                if (there.getCount() == 1) there.countDown();
                else if (plugged.getCount() == 1 && unplugged.getCount() == 1 && d.length == 1) plugged.countDown();
            }
            @Override public void onAudioDevicesRemoved(android.media.AudioDeviceInfo[] d) { log("audio devcb removed " + devs(d)); unplugged.countDown(); }
        };
        am.registerAudioDeviceCallback(cb, new android.os.Handler(cbt.getLooper()));
        there.await(10, java.util.concurrent.TimeUnit.SECONDS);
        log("audio devcb registered");
        log("audio devcb plug " + plugged.await(10, java.util.concurrent.TimeUnit.SECONDS) + " unplug " + unplugged.await(10, java.util.concurrent.TimeUnit.SECONDS));
        am.unregisterAudioDeviceCallback(cb); cbt.quitSafely();

        // communication route (AudioDeviceBroker): outputs for a call, choosing and clearing one; Bluetooth SCO without a headset
        java.util.List<android.media.AudioDeviceInfo> comm = am.getAvailableCommunicationDevices();
        StringBuilder ct = new StringBuilder();
        for (android.media.AudioDeviceInfo d : comm) ct.append(ct.length() == 0 ? "" : ",").append(d.getType());
        android.media.AudioDeviceInfo cd0 = am.getCommunicationDevice();
        boolean cset = !comm.isEmpty() && am.setCommunicationDevice(comm.get(0));
        android.media.AudioDeviceInfo cd1 = am.getCommunicationDevice();
        boolean speaker = am.isSpeakerphoneOn();
        am.clearCommunicationDevice();
        log("audio comm types [" + ct + "] current " + (cd0 == null ? 0 : cd0.getType()) + " set " + cset + " now " + (cd1 == null ? 0 : cd1.getType())
                + " speaker " + speaker + " cleared " + am.isSpeakerphoneOn());
        // sticky broadcast: the pre-start state arrives at once on registering
        java.util.List<Integer> sco = new java.util.concurrent.CopyOnWriteArrayList<>(), scoSticky = new java.util.concurrent.CopyOnWriteArrayList<>();
        java.util.concurrent.CountDownLatch scoEnd = new java.util.concurrent.CountDownLatch(1);
        android.os.HandlerThread rt = new android.os.HandlerThread("sco"); rt.start();
        android.content.BroadcastReceiver scoRcv = new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context x, Intent i) {
                int v = i.getIntExtra(AudioManager.EXTRA_SCO_AUDIO_STATE, -2);
                if (isInitialStickyBroadcast()) { scoSticky.add(v); return; }
                sco.add(v);
                if (v == AudioManager.SCO_AUDIO_STATE_DISCONNECTED) scoEnd.countDown();
            }
        };
        c.registerReceiver(scoRcv, new android.content.IntentFilter(AudioManager.ACTION_SCO_AUDIO_STATE_UPDATED), null, new android.os.Handler(rt.getLooper()), Context.RECEIVER_EXPORTED);
        am.startBluetoothSco();
        boolean scoDone = scoEnd.await(10, java.util.concurrent.TimeUnit.SECONDS);
        am.stopBluetoothSco();
        // AudioDeviceBroker retries after a failure (CONNECTING anew), so DISCONNECTED comes too
        for (int i = 0; i < 100 && !sco.isEmpty() && sco.get(sco.size() - 1) != AudioManager.SCO_AUDIO_STATE_DISCONNECTED; i++) SystemClock.sleep(100);
        c.unregisterReceiver(scoRcv); rt.quitSafely();
        log("audio sco states " + sco + " done " + scoDone + " on " + am.isBluetoothScoOn() + " before " + scoSticky);
        log("audio vibrate ringer " + am.getVibrateSetting(AudioManager.VIBRATE_TYPE_RINGER) + " should " + am.shouldVibrate(AudioManager.VIBRATE_TYPE_RINGER)
                + " surround ac3 " + am.isSurroundFormatEnabled(AudioFormat.ENCODING_AC3));

        // 1. AudioTrack, streaming mode: 440 Hz, 1.5 s
        int rate = 48000;
        int min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT);
        AudioTrack t = new AudioTrack.Builder().setAudioAttributes(attrs)
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setBufferSizeInBytes(Math.max(min, 9600)).setTransferMode(AudioTrack.MODE_STREAM).build();
        log("audio track state " + t.getState() + " min " + min + " rate " + t.getSampleRate());
        t.play();
        short[] s = sine(rate, 440, 1.5);
        int w = t.write(s, 0, s.length);
        SystemClock.sleep(300);
        log("audio track wrote " + w + " head " + t.getPlaybackHeadPosition());
        t.stop(); t.release();

        // 2. MediaPlayer: ogg (660 Hz) and mp3 (880 Hz) from the APK's assets
        for (String f : new String[] {"tone660.ogg", "tone880.mp3"}) {
            final java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
            MediaPlayer mp = new MediaPlayer();
            mp.setAudioAttributes(attrs);
            android.content.res.AssetFileDescriptor afd = c.getAssets().openFd(f);
            mp.setDataSource(afd.getFileDescriptor(), afd.getStartOffset(), afd.getLength());
            mp.setOnCompletionListener(p -> done.countDown());
            mp.setOnErrorListener((p, what, extra) -> { log("audio player error " + what + " " + extra); done.countDown(); return true; });
            mp.prepare();
            log("audio player " + f + " duration " + mp.getDuration() + " ms");
            mp.start();
            boolean ok = done.await(5, java.util.concurrent.TimeUnit.SECONDS);
            log("audio player " + f + " completed " + ok + " position " + mp.getCurrentPosition());
            mp.release();
        }

        // 2b. SoundPool: the 660 Hz ogg at rate 2 (1320 Hz, 0.75 s), loaded asynchronously (OnLoadComplete)
        android.media.SoundPool sp = new android.media.SoundPool.Builder().setMaxStreams(4).setAudioAttributes(attrs).build();
        final java.util.concurrent.CountDownLatch loaded = new java.util.concurrent.CountDownLatch(1);
        final int[] st = {-1};
        sp.setOnLoadCompleteListener((pool, id, status) -> { st[0] = status; loaded.countDown(); });
        int sid = sp.load(c.getAssets().openFd("tone660.ogg"), 1);
        boolean lok = loaded.await(5, java.util.concurrent.TimeUnit.SECONDS);
        int stream = sp.play(sid, 1f, 1f, 1, 0, 2f);
        log("audio soundpool sample " + sid + " loaded " + lok + " status " + st[0] + " stream " + stream
                + " unloaded-play " + sp.play(sid + 99, 1f, 1f, 1, 0, 1f));
        SystemClock.sleep(1000);
        sp.release();

        // 2c. ToneGenerator: the dial tone of the default table (425 Hz), 0.6 s
        android.media.ToneGenerator tg = new android.media.ToneGenerator(AudioManager.STREAM_MUSIC, 100);
        log("audio tone started " + tg.startTone(android.media.ToneGenerator.TONE_SUP_DIAL, 600) + " session " + (tg.getAudioSessionId() != 0));
        SystemClock.sleep(900);
        tg.release();

        // audio effects as on a device; measured: an Equalizer on a track's session as the Visualizer after it sees it, and a record session's pre-processing
        android.media.audiofx.AudioEffect.Descriptor[] fx = android.media.audiofx.AudioEffect.queryEffects();
        String vis;
        try { new android.media.audiofx.Visualizer(0).release(); vis = "created"; } catch (Throwable e) { vis = e.getClass().getSimpleName(); }
        log("audio effects " + (fx == null ? "null" : fx.length) + " ns " + android.media.audiofx.NoiseSuppressor.isAvailable()
                + " aec " + android.media.audiofx.AcousticEchoCanceler.isAvailable() + " agc " + android.media.audiofx.AutomaticGainControl.isAvailable()
                + " visualizer " + vis);
        AudioFormat mono = new AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build();
        AudioTrack et = new AudioTrack.Builder().setAudioAttributes(attrs).setAudioFormat(mono).setBufferSizeInBytes(Math.max(min, 9600))
                .setTransferMode(AudioTrack.MODE_STREAM).build();
        android.media.audiofx.Equalizer eq = new android.media.audiofx.Equalizer(0, et.getAudioSessionId());
        android.media.audiofx.Visualizer v = new android.media.audiofx.Visualizer(et.getAudioSessionId());
        v.setMeasurementMode(android.media.audiofx.Visualizer.MEASUREMENT_MODE_PEAK_RMS);
        v.setEnabled(true);
        android.media.audiofx.Visualizer.MeasurementPeakRms peakRms = new android.media.audiofx.Visualizer.MeasurementPeakRms();
        short[] k = sine(rate, 1000, 0.5);
        et.play();  // each measurement after 1.5 s of tone: the Visualizer window holds only the tone
        for (int i = 0; i < 3; i++) et.write(k, 0, k.length);
        v.getMeasurementPeakRms(peakRms);
        int before = peakRms.mRms;
        // bands set while the Equalizer is off did not take effect when it was switched on (only a ~4 dB level change)
        eq.setEnabled(true);
        for (int i = 0; i < 3; i++) et.write(k, 0, k.length);
        v.getMeasurementPeakRms(peakRms);
        int flat = peakRms.mRms;
        short low = eq.getBandLevelRange()[0], high = eq.getBandLevelRange()[1];
        for (short b = 0; b < eq.getNumberOfBands(); b++) eq.setBandLevel(b, low);
        for (int i = 0; i < 3; i++) et.write(k, 0, k.length);
        v.getMeasurementPeakRms(peakRms);
        int lowest = peakRms.mRms;
        for (short b = 0; b < eq.getNumberOfBands(); b++) eq.setBandLevel(b, high);
        for (int i = 0; i < 3; i++) et.write(k, 0, k.length);
        v.getMeasurementPeakRms(peakRms);
        StringBuilder centers = new StringBuilder();
        for (short b = 0; b < eq.getNumberOfBands(); b++) centers.append(b == 0 ? "" : ",").append(eq.getCenterFreq(b) / 1000);
        log("audio effects equalizer bands " + eq.getNumberOfBands() + " level " + low + " rms " + before + " -> " + lowest + " mB flat "
                + flat + " max " + peakRms.mRms + " (level " + high + ", band 2 at " + eq.getBandLevel((short) 2) + ") centers " + centers);
        et.stop(); v.release(); eq.release(); et.release();
        if (c.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED) {
            // VOICE_COMMUNICATION record session from a 330 Hz source: echo canceller and noise suppressor (none where the world offers none), noise suppressor off and on 4 s each, the last second counts
            AudioRecord er = new AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, rate, AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT, 9600);
            android.media.audiofx.AcousticEchoCanceler aec = android.media.audiofx.AcousticEchoCanceler.create(er.getAudioSessionId());
            android.media.audiofx.NoiseSuppressor ns = android.media.audiofx.NoiseSuppressor.create(er.getAudioSessionId());
            short[] got = new short[rate / 10];
            String[] pass = new String[2];
            for (int p = 0; p < 2 && ns != null; p++) {
                ns.setEnabled(p == 1);
                er.startRecording();
                double sum = 0; int n = 0, zc = 0; short last = 0;
                for (int i = 0; i < 40; i++) {
                    int r = er.read(got, 0, got.length);
                    if (i >= 30) for (int j = 0; j < r; j++) {
                        sum += (double) got[j] * got[j]; n++;
                        if ((got[j] >= 0) != (last >= 0)) zc++;
                        last = got[j];
                    }
                }
                er.stop();
                pass[p] = Math.round(Math.sqrt(sum / Math.max(1, n))) + " zc " + zc;
            }
            log("audio effects echo canceller " + (aec == null ? "none" : "made") + " noise suppressor "
                    + (ns == null ? "none" : "off rms " + pass[0] + " on rms " + pass[1] + " enabled " + ns.getEnabled()));
            if (aec != null) aec.release();
            if (ns != null) ns.release();
            er.release();
        }

        // 3. AudioRecord: 1 s from the default source, RMS of the samples (without RECORD_AUDIO: not initialized, as on Android)
        int rmin = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
        AudioRecord rec = new AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, Math.max(rmin, 9600));
        log("audio record state " + rec.getState() + " min " + rmin + " permission "
                + (c.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED));
        if (rec.getState() != AudioRecord.STATE_INITIALIZED) { rec.release(); am.abandonAudioFocusRequest(fr); return; }
        java.util.List<Integer> recCb = new java.util.concurrent.CopyOnWriteArrayList<>();
        android.os.HandlerThread rct = new android.os.HandlerThread("rec"); rct.start();
        AudioManager.AudioRecordingCallback rcb = new AudioManager.AudioRecordingCallback() {
            @Override public void onRecordingConfigChanged(java.util.List<android.media.AudioRecordingConfiguration> l) { recCb.add(l.size()); }
        };
        am.registerAudioRecordingCallback(rcb, new android.os.Handler(rct.getLooper()));
        rec.startRecording();
        for (int i = 0; i < 50 && am.getActiveRecordingConfigurations().isEmpty(); i++) SystemClock.sleep(10);  // a oneway report
        android.media.AudioRecordingConfiguration mine = rec.getActiveRecordingConfiguration();
        log("audio recording configs " + am.getActiveRecordingConfigurations().size() + " mine " + (mine == null ? "null" : mine.getClientAudioSource()
                + " " + mine.getClientFormat().getSampleRate() + " session " + (mine.getClientAudioSessionId() == rec.getAudioSessionId())));
        // analysed: 1 s from the first sound (PipeWire gives 4096 zero frames before the first, also to parec)
        short[] in = new short[rate * 3 / 2];
        int got = 0;
        while (got < in.length) { int r = rec.read(in, got, in.length - got); if (r <= 0) { log("audio record read " + r); break; } got += r; }
        rec.stop();
        for (int i = 0; i < 50 && (!am.getActiveRecordingConfigurations().isEmpty() || recCb.size() < 2); i++) SystemClock.sleep(10);
        log("audio recording configs after stop " + am.getActiveRecordingConfigurations().size() + " callbacks " + recCb);
        am.unregisterAudioRecordingCallback(rcb); rct.quitSafely();
        am.setMicrophoneMute(true);
        boolean muted = am.isMicrophoneMute();
        rec.startRecording();
        short[] mute = new short[rate / 2];
        int mg = 0;
        while (mg < mute.length) { int r = rec.read(mute, mg, mute.length - mg); if (r <= 0) break; mg += r; }
        rec.stop(); rec.release();
        am.setMicrophoneMute(false);
        double ms = 0; for (int i = mg / 2; i < mg; i++) ms += (double) mute[i] * mute[i];
        log("audio mic muted " + muted + " then " + am.isMicrophoneMute() + " rms " + Math.round(Math.sqrt(ms / Math.max(1, mg - mg / 2))));
        int lead = 0;
        while (lead < got && in[lead] == 0) lead++;
        int end = Math.min(got, lead + rate);
        double sum = 0; int zc = 0;
        for (int i = lead; i < end; i++) { sum += (double) in[i] * in[i]; if (i > lead && (in[i - 1] < 0) != (in[i] < 0)) zc++; }
        log("audio record lead silence " + lead + " frames");
        log("audio record got " + (end - lead) + " rms " + Math.round(Math.sqrt(sum / Math.max(1, end - lead))) + " zero-crossings " + zc);
        am.abandonAudioFocusRequest(fr);
    }

    /** A desktop without a microphone: AudioRecord from MIC records 1 s of silence, no error; the microphone feature is there all the same. */
    static void noMic(Context c) {
        int rate = 48000;
        int rmin = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
        AudioRecord rec = new AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, Math.max(rmin, 9600));
        log("audio nomic feature " + c.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_MICROPHONE) + " state " + rec.getState());
        if (rec.getState() != AudioRecord.STATE_INITIALIZED) { rec.release(); return; }
        rec.startRecording();
        short[] in = new short[rate];
        int got = 0, err = 0;
        long t0 = SystemClock.elapsedRealtime();
        while (got < in.length) { int r = rec.read(in, got, in.length - got); if (r <= 0) { err = r; break; } got += r; }
        long ms = SystemClock.elapsedRealtime() - t0;
        android.media.AudioTimestamp ts = new android.media.AudioTimestamp();
        int tsr = rec.getTimestamp(ts, android.media.AudioTimestamp.TIMEBASE_MONOTONIC);
        rec.stop(); rec.release();
        double sum = 0; for (int i = 0; i < got; i++) sum += (double) in[i] * in[i];
        log("audio nomic got " + got + " error " + err + " rms " + Math.round(Math.sqrt(sum / Math.max(1, got))) + " ms " + ms
                + " timestamp " + tsr + " frames " + (tsr == 0 ? ts.framePosition : -1));
    }

    /** DownloadManager: a URL into the shared Download folder; its end as the provider reports it. */
    static void download(Context c, String url) throws Exception {
        android.app.DownloadManager dm = c.getSystemService(android.app.DownloadManager.class);
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        c.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context x, Intent i) {
                log("download complete id " + i.getLongExtra(android.app.DownloadManager.EXTRA_DOWNLOAD_ID, -1));
                done.countDown();
            }
        }, new android.content.IntentFilter(android.app.DownloadManager.ACTION_DOWNLOAD_COMPLETE), Context.RECEIVER_EXPORTED);
        long id = dm.enqueue(new android.app.DownloadManager.Request(android.net.Uri.parse(url))
                .setDestinationInExternalPublicDir(android.os.Environment.DIRECTORY_DOWNLOADS, "ahl-download.txt"));
        log("download enqueued id " + id);
        boolean ended = done.await(90, java.util.concurrent.TimeUnit.SECONDS);
        try (android.database.Cursor q = dm.query(new android.app.DownloadManager.Query().setFilterById(id))) {
            if (!q.moveToFirst()) { log("download row none"); return; }
            log("download status " + q.getInt(q.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_STATUS))
                    + " reason " + q.getInt(q.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_REASON))
                    + " bytes " + q.getLong(q.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
                    + " uri " + q.getString(q.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_LOCAL_URI)) + " broadcast " + ended);
        }
        android.net.Uri file = dm.getUriForDownloadedFile(id);
        if (file == null) { log("download content none"); return; }
        try (java.io.InputStream in = c.getContentResolver().openInputStream(file)) {
            log("download content " + new String(in.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8).trim());
        }
        StringBuilder ro = new StringBuilder();   // DownloadProvider's descriptor stays read only (RoFd)
        try (android.os.ParcelFileDescriptor p = io.github.jimbambuli.ahl.rofd.RoFd.timed(ro, "download", () -> dm.openDownloadedFile(id), 5)) {
            io.github.jimbambuli.ahl.rofd.RoFd.check(ro, "download", p);
        } catch (Exception e) { ro.append("RO download refused ").append(e.getClass().getSimpleName()); }
        for (String l : ro.toString().split("\n")) if (!l.isEmpty()) log(l);
    }

    static void jobs(Context c) {
        JobScheduler js = c.getSystemService(JobScheduler.class);
        int r = js.schedule(new JobInfo.Builder(7, new ComponentName(c, Job.class)).setMinimumLatency(1000)
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).build());
        log("jobs schedule " + r + " pending " + js.getAllPendingJobs().size());
        AlarmManager am = c.getSystemService(AlarmManager.class);
        PendingIntent pi = PendingIntent.getBroadcast(c, 0, new Intent(c, AlarmRcv.class), PendingIntent.FLAG_MUTABLE);
        am.set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + 1500, pi);
        log("jobs alarm set");
    }

    static String who(java.io.InputStream in) throws Exception {
        String r = new String(in.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
        return r.substring(r.lastIndexOf('\n') + 1);
    }
    /** TrafficStats over a transfer of 4 MB in the default network (eth0) and one of 8 MB within the app (lo), in KB */
    static void traffic() throws Exception {
        String[] ifs = {"eth0", "wlan0", "lo", "no0"};
        long[][] at = new long[3][];
        for (int i = 0; i < 3; i++) {
            if (i == 1) try (java.net.Socket s = new java.net.Socket("203.0.113.1", 7000)) {
                s.getOutputStream().write(("GET /bytes/" + (4 << 20) + " HTTP/1.0\r\n\r\n").getBytes());
                s.getInputStream().readAllBytes();
            }
            if (i == 2) try (java.net.ServerSocket l = new java.net.ServerSocket(0, 1, java.net.InetAddress.getLoopbackAddress());
                    java.net.Socket s = new java.net.Socket(l.getInetAddress(), l.getLocalPort()); java.net.Socket r = l.accept()) {
                Thread t = new Thread(() -> { try { s.getOutputStream().write(new byte[8 << 20]); s.shutdownOutput(); } catch (java.io.IOException e) { } });
                t.start();
                r.getInputStream().readAllBytes();
                t.join();
            }
            at[i] = new long[] {android.net.TrafficStats.getTotalRxBytes(), android.net.TrafficStats.getTotalTxBytes(), android.net.TrafficStats.getTotalRxPackets(),
                    0, 0, 0, 0};
            for (int k = 0; k < ifs.length; k++) at[i][3 + k] = android.net.TrafficStats.getRxBytes(ifs[k]);
        }
        for (int i = 1; i < 3; i++) {
            StringBuilder b = new StringBuilder("traffic " + (i == 1 ? "network" : "loopback") + " total rx " + (at[i][0] - at[i - 1][0] >> 10) + " tx "
                    + (at[i][1] - at[i - 1][1] >> 10) + " packets " + (at[i][2] - at[i - 1][2]));
            for (int k = 0; k < ifs.length; k++) b.append(' ').append(ifs[k]).append(' ').append(at[i][3 + k] - at[i - 1][3 + k] >> 10);
            log(b.toString());
        }
    }

    static String who(java.net.Socket s) throws Exception {
        if (!s.isConnected()) s.connect(new java.net.InetSocketAddress("203.0.113.1", 7000), 5000);
        s.setSoTimeout(5000);
        s.getOutputStream().write("GET / HTTP/1.0\r\n\r\n".getBytes());
        String r = who(s.getInputStream());
        s.close();
        return r;
    }

    /** A VPN of the host (vpn.sh): each network "iface transports [notvpn] [internet]", sorted; the default network's interface and legacy type. */
    static void vpn(Context c) throws Exception {
        ConnectivityManager cm = c.getSystemService(ConnectivityManager.class);
        java.util.List<String> all = new java.util.ArrayList<>();
        for (int i = 0; i < 50 && all.size() < 2; i++) {
            all.clear();
            for (Network n : cm.getAllNetworks()) {
                NetworkCapabilities nc = cm.getNetworkCapabilities(n);
                StringBuilder t = new StringBuilder(cm.getLinkProperties(n).getInterfaceName());
                for (int x = 0; x <= 10; x++) if (nc.hasTransport(x)) t.append(' ').append(x == NetworkCapabilities.TRANSPORT_VPN ? "vpn" : x == NetworkCapabilities.TRANSPORT_ETHERNET ? "ethernet" : String.valueOf(x));
                if (nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) t.append(" notvpn");
                if (nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) t.append(" internet");
                if (nc.getTransportInfo() != null) t.append(" info=").append(nc.getTransportInfo().getClass().getSimpleName());
                all.add(t.toString());
            }
            if (all.size() < 2) Thread.sleep(100);
        }
        java.util.Collections.sort(all);
        log("vpn networks " + all);
        Network d = cm.getActiveNetwork();
        log("vpn default " + (d == null ? null : cm.getLinkProperties(d).getInterfaceName()) + " info " + cm.getActiveNetworkInfo().getTypeName());
    }

    /** One network of several (net2.sh: ethernet default, Wi-Fi beside it with its own DNS): the Wi-Fi network is up while the app's request (without INTERNET) holds; released it goes, a new request brings it as a new network. */
    static void multinet(Context c) throws Exception {
        ConnectivityManager cm = c.getSystemService(ConnectivityManager.class);
        Network e = null;
        for (int i = 0; i < 50 && e == null; i++) { e = cm.getActiveNetwork(); if (e == null) Thread.sleep(100); }
        log("multinet before request: networks " + kinds(cm));
        java.util.concurrent.LinkedBlockingQueue<Network> lost = new java.util.concurrent.LinkedBlockingQueue<>();
        ConnectivityManager.NetworkCallback listen = new ConnectivityManager.NetworkCallback() {
            @Override public void onLost(Network n) { lost.add(n); }
        };
        cm.registerNetworkCallback(new android.net.NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), listen);
        java.util.concurrent.LinkedBlockingQueue<Network> got = new java.util.concurrent.LinkedBlockingQueue<>();
        ConnectivityManager.NetworkCallback cb = wifiRequest(cm, got);
        Network w = got.poll(10, java.util.concurrent.TimeUnit.SECONDS);
        log("multinet request wifi " + (w != null && cm.getNetworkCapabilities(w).hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) + " peer " + who(w.getSocketFactory().createSocket("203.0.113.1", 7000)));
        log("multinet networks wifi " + w + " ethernet " + e + " default " + cm.getActiveNetwork() + " all " + kinds(cm));
        log("multinet dns wifi " + w.getAllByName("who.test")[0].getHostAddress() + " ethernet " + e.getAllByName("who.test")[0].getHostAddress());
        log("multinet default peer " + who(new java.net.Socket()));
        traffic();
        log("multinet socket wifi peer " + who(w.getSocketFactory().createSocket("203.0.113.1", 7000)));
        java.net.Socket x = new java.net.Socket();
        w.bindSocket(x);
        try { e.bindSocket(x); log("multinet rebind allowed peer " + who(x)); } catch (java.io.IOException ex) { log("multinet rebind " + ex.getMessage()); }
        try (java.net.ServerSocket lo = new java.net.ServerSocket(0, 1, java.net.InetAddress.getLoopbackAddress()); java.net.Socket y = new java.net.Socket()) {
            w.bindSocket(y);
            y.connect(lo.getLocalSocketAddress(), 5000);
            log("multinet loopback from wifi " + y.isConnected());
        } catch (java.io.IOException ex) { log("multinet loopback from wifi " + ex); }
        java.net.HttpURLConnection h = (java.net.HttpURLConnection) w.openConnection(new java.net.URL("http://who.test:7000/"));
        log("multinet connection wifi peer " + who(h.getInputStream()));
        log("multinet process bound " + cm.bindProcessToNetwork(w) + " " + cm.getBoundNetworkForProcess());
        log("multinet process wifi peer " + who(new java.net.Socket()) + " lookup " + java.net.InetAddress.getByName("who.test").getHostAddress());
        cm.bindProcessToNetwork(null);
        log("multinet process none peer " + who(new java.net.Socket()));
        log("multinet nsd all " + nsdFind(c, null) + " ethernet " + nsdFind(c, e) + " wifi " + nsdFind(c, w));
        // WifiManager's view is the Wi-Fi network's; without FEATURE_WIFI there is no WifiService
        android.net.wifi.WifiManager wm = c.getSystemService(android.net.wifi.WifiManager.class);
        boolean feature = c.getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_WIFI);
        if (wm == null) log("multinet wifi manager none feature " + feature);
        else {
            android.net.wifi.WifiInfo wi = (android.net.wifi.WifiInfo) cm.getNetworkCapabilities(w).getTransportInfo();
            log("multinet wifi dhcp " + v4(wm.getDhcpInfo().ipAddress) + " info " + v4(wm.getConnectionInfo().getIpAddress()) + " ssid " + wi.getSSID()
                    + " transport " + wi.getClass().getSimpleName() + " ethernet " + cm.getNetworkCapabilities(e).getTransportInfo());
        }
        cm.unregisterNetworkCallback(cb);
        Network gone = lost.poll(10, java.util.concurrent.TimeUnit.SECONDS);
        for (int i = 0; i < 100 && gone != null && java.util.Arrays.asList(cm.getAllNetworks()).contains(gone); i++) Thread.sleep(100);
        log("multinet released wifi lost " + w.equals(gone) + " networks " + kinds(cm));
        cb = wifiRequest(cm, got);
        Network w2 = got.poll(10, java.util.concurrent.TimeUnit.SECONDS);
        log("multinet again wifi " + (w2 != null) + " new " + (w2 != null && !w2.equals(w)) + " peer " + (w2 == null ? null : who(w2.getSocketFactory().createSocket("203.0.113.1", 7000)))
                + " nsd " + (w2 == null ? null : nsdFind(c, w2)));
        cm.unregisterNetworkCallback(cb);
        cm.unregisterNetworkCallback(listen);
        try { c.getSystemService("test_network"); log("multinet testnet allowed"); } catch (SecurityException se) { log("multinet testnet denied " + se.getMessage()); }
        log("multinet wifi " + (wm == null ? "none" : "saved " + wm.getConfiguredNetworks().size() + " enable " + wm.setWifiEnabled(false))
                + " vpn " + android.net.VpnService.prepare(c).getComponent().flattenToShortString());
    }
    static ConnectivityManager.NetworkCallback wifiRequest(ConnectivityManager cm, java.util.concurrent.BlockingQueue<Network> got) {
        ConnectivityManager.NetworkCallback cb = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network n) { got.add(n); }
        };
        cm.requestNetwork(new android.net.NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), cb);
        return cb;
    }
    static String kinds(ConnectivityManager cm) {
        java.util.List<String> l = new java.util.ArrayList<>();
        for (Network n : cm.getAllNetworks()) {
            NetworkCapabilities nc = cm.getNetworkCapabilities(n);
            l.add(nc == null ? "gone" : nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ? "wifi" : nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ? "ethernet" : "other");
        }
        java.util.Collections.sort(l);
        return l.toString();
    }
    static String v4(int a) { return (a & 255) + "." + (a >> 8 & 255) + "." + (a >> 16 & 255) + "." + (a >>> 24); }
    static String nsdFind(Context c, Network on) throws Exception {
        android.net.nsd.NsdManager nm = c.getSystemService(android.net.nsd.NsdManager.class);
        java.util.List<android.net.nsd.NsdServiceInfo> found = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
        android.net.nsd.NsdManager.DiscoveryListener dl = new android.net.nsd.NsdManager.DiscoveryListener() {
            @Override public void onStartDiscoveryFailed(String t, int e) { log("multinet nsd start failed " + e); }
            @Override public void onStopDiscoveryFailed(String t, int e) { }
            @Override public void onDiscoveryStarted(String t) { }
            @Override public void onDiscoveryStopped(String t) { }
            @Override public void onServiceFound(android.net.nsd.NsdServiceInfo s) { found.add(s); }
            @Override public void onServiceLost(android.net.nsd.NsdServiceInfo s) { }
        };
        nm.discoverServices("_ahltest._tcp", android.net.nsd.NsdManager.PROTOCOL_DNS_SD, on, Runnable::run, dl);
        Thread.sleep(4000);
        nm.stopServiceDiscovery(dl);
        StringBuilder b = new StringBuilder("[");
        for (android.net.nsd.NsdServiceInfo s : new java.util.ArrayList<>(found)) b.append(s.getServiceName()).append('@').append(s.getNetwork()).append(' ');
        if (found.isEmpty()) return b.append(']').toString();
        java.util.concurrent.LinkedBlockingQueue<String> res = new java.util.concurrent.LinkedBlockingQueue<>();
        nm.resolveService(found.get(0), new android.net.nsd.NsdManager.ResolveListener() {
            @Override public void onResolveFailed(android.net.nsd.NsdServiceInfo s, int e) { res.add("failed " + e); }
            @Override public void onServiceResolved(android.net.nsd.NsdServiceInfo s) { res.add(s.getHostAddresses() + ":" + s.getPort()); }
        });
        String rs = res.poll(5, java.util.concurrent.TimeUnit.SECONDS);
        return b.toString().trim() + "] resolved " + rs;
    }

    static void nsd(Context c) throws Exception {
        android.net.nsd.NsdManager nm = c.getSystemService(android.net.nsd.NsdManager.class);
        log("nsd manager " + (nm != null));
        final java.util.concurrent.LinkedBlockingQueue<String> ev = new java.util.concurrent.LinkedBlockingQueue<>();
        android.net.nsd.NsdManager.DiscoveryListener dl = new android.net.nsd.NsdManager.DiscoveryListener() {
            @Override public void onDiscoveryStarted(String t) { ev.add("discovery started " + t); }
            @Override public void onDiscoveryStopped(String t) { ev.add("discovery stopped " + t); }
            @Override public void onStartDiscoveryFailed(String t, int e) { ev.add("discovery start failed " + e); }
            @Override public void onStopDiscoveryFailed(String t, int e) { ev.add("discovery stop failed " + e); }
            @Override public void onServiceFound(android.net.nsd.NsdServiceInfo i) { ev.add("found " + i.getServiceName()); }
            @Override public void onServiceLost(android.net.nsd.NsdServiceInfo i) { ev.add("lost " + i.getServiceName()); }
        };
        nm.discoverServices("_ahltest._tcp", android.net.nsd.NsdManager.PROTOCOL_DNS_SD, dl);
        log("nsd " + ev.poll(10, java.util.concurrent.TimeUnit.SECONDS));
        nm.stopServiceDiscovery(dl);
        log("nsd " + ev.poll(10, java.util.concurrent.TimeUnit.SECONDS));
        android.net.nsd.NsdServiceInfo si = new android.net.nsd.NsdServiceInfo();
        si.setServiceName("ahl-systest"); si.setServiceType("_ahltest._tcp"); si.setPort(4242);
        android.net.nsd.NsdManager.RegistrationListener rl = new android.net.nsd.NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(android.net.nsd.NsdServiceInfo i) { ev.add("registered " + i.getServiceName()); }
            @Override public void onRegistrationFailed(android.net.nsd.NsdServiceInfo i, int e) { ev.add("registration failed " + e); }
            @Override public void onServiceUnregistered(android.net.nsd.NsdServiceInfo i) { ev.add("unregistered " + i.getServiceName()); }
            @Override public void onUnregistrationFailed(android.net.nsd.NsdServiceInfo i, int e) { ev.add("unregistration failed " + e); }
        };
        nm.registerService(si, android.net.nsd.NsdManager.PROTOCOL_DNS_SD, rl);
        String r = ev.poll(3, java.util.concurrent.TimeUnit.SECONDS);
        log("nsd register " + (r != null ? r : "pending"));
        nm.unregisterService(rl);
        log("nsd " + ev.poll(10, java.util.concurrent.TimeUnit.SECONDS));
    }

    static void localSocket() throws Exception {
        android.net.LocalServerSocket ss = new android.net.LocalServerSocket("io.github.jimbambuli.ahl.systest.ls");
        Thread t = new Thread(() -> {
            try (android.net.LocalSocket c = new android.net.LocalSocket()) {
                c.connect(new android.net.LocalSocketAddress("io.github.jimbambuli.ahl.systest.ls"));
                android.os.ParcelFileDescriptor[] p = android.os.ParcelFileDescriptor.createPipe();
                p[1].close();
                c.setFileDescriptorsForSend(new java.io.FileDescriptor[] {p[0].getFileDescriptor()});
                c.getOutputStream().write("ahl local".getBytes());
                p[0].close();
            } catch (Exception e) { log("localsocket client " + e); }
        });
        t.start();
        android.net.LocalSocket a = ss.accept();
        byte[] b = new byte[64];
        int n = a.getInputStream().read(b);
        java.io.FileDescriptor[] f = a.getAncillaryFileDescriptors();
        log("localsocket got '" + new String(b, 0, n) + "' fds " + (f == null ? 0 : f.length) + " uid ok " + (a.getPeerCredentials().getUid() == android.os.Process.myUid())
                + " eof " + a.getInputStream().read());
        a.close(); ss.close(); t.join();
    }
    static void keystore() throws Exception {
        java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        log("keystore aliases before " + java.util.Collections.list(ks.aliases()));
        javax.crypto.KeyGenerator kg = javax.crypto.KeyGenerator.getInstance("AES", "AndroidKeyStore");
        kg.init(new android.security.keystore.KeyGenParameterSpec.Builder("aes", android.security.keystore.KeyProperties.PURPOSE_ENCRYPT
                | android.security.keystore.KeyProperties.PURPOSE_DECRYPT).setBlockModes("GCM").setEncryptionPaddings("NoPadding").setKeySize(256).build());
        javax.crypto.SecretKey k = kg.generateKey();
        javax.crypto.Cipher c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
        c.init(javax.crypto.Cipher.ENCRYPT_MODE, k);
        byte[] ct = c.doFinal("ahl keystore".getBytes());
        javax.crypto.Cipher d = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
        d.init(javax.crypto.Cipher.DECRYPT_MODE, ks.getKey("aes", null), new javax.crypto.spec.GCMParameterSpec(128, c.getIV()));
        String pt = new String(d.doFinal(ct));
        boolean tamper = false;
        ct[0] ^= 1;
        try { d.init(javax.crypto.Cipher.DECRYPT_MODE, k, new javax.crypto.spec.GCMParameterSpec(128, c.getIV())); d.doFinal(ct); }
        catch (javax.crypto.AEADBadTagException e) { tamper = true; }
        log("keystore aes-gcm iv " + c.getIV().length + " ct " + ct.length + " decrypted '" + pt + "' tamper-detected " + tamper
                + " provider " + c.getProvider().getName());
        javax.crypto.KeyGenerator hg = javax.crypto.KeyGenerator.getInstance("HmacSHA256", "AndroidKeyStore");
        hg.init(new android.security.keystore.KeyGenParameterSpec.Builder("hmac", android.security.keystore.KeyProperties.PURPOSE_SIGN).build());
        javax.crypto.Mac m = javax.crypto.Mac.getInstance("HmacSHA256"); m.init(hg.generateKey());
        log("keystore hmac " + m.doFinal("x".getBytes()).length);
        java.security.KeyPairGenerator eg = java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
        eg.initialize(new android.security.keystore.KeyGenParameterSpec.Builder("ec", android.security.keystore.KeyProperties.PURPOSE_SIGN
                | android.security.keystore.KeyProperties.PURPOSE_VERIFY).setDigests("SHA-256").build());
        java.security.KeyPair kp = eg.generateKeyPair();
        java.security.Signature sg = java.security.Signature.getInstance("SHA256withECDSA"); sg.initSign(kp.getPrivate()); sg.update("y".getBytes());
        byte[] sig = sg.sign();
        java.security.Signature v = java.security.Signature.getInstance("SHA256withECDSA"); v.initVerify(ks.getCertificate("ec").getPublicKey()); v.update("y".getBytes());
        log("keystore ec sign " + sig.length + " verify " + v.verify(sig));
        java.security.KeyPairGenerator rg = java.security.KeyPairGenerator.getInstance("RSA", "AndroidKeyStore");
        rg.initialize(new android.security.keystore.KeyGenParameterSpec.Builder("rsa", android.security.keystore.KeyProperties.PURPOSE_DECRYPT
                | android.security.keystore.KeyProperties.PURPOSE_ENCRYPT).setKeySize(2048).setEncryptionPaddings("PKCS1Padding").build());
        java.security.KeyPair rp = rg.generateKeyPair();
        javax.crypto.Cipher re = javax.crypto.Cipher.getInstance("RSA/ECB/PKCS1Padding"); re.init(javax.crypto.Cipher.ENCRYPT_MODE, rp.getPublic());
        byte[] rct = re.doFinal("z".getBytes());
        javax.crypto.Cipher rd = javax.crypto.Cipher.getInstance("RSA/ECB/PKCS1Padding"); rd.init(javax.crypto.Cipher.DECRYPT_MODE, rp.getPrivate());
        log("keystore rsa decrypted '" + new String(rd.doFinal(rct)) + "'");
        android.security.keystore.KeyInfo ki = (android.security.keystore.KeyInfo) javax.crypto.SecretKeyFactory.getInstance(k.getAlgorithm(), "AndroidKeyStore").getKeySpec(k, android.security.keystore.KeyInfo.class);
        log("keystore keyinfo size " + ki.getKeySize() + " securityLevel " + ki.getSecurityLevel() + " aliases " + java.util.Collections.list(ks.aliases()));
        boolean att = false;
        try {
            java.security.KeyPairGenerator ag = java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
            ag.initialize(new android.security.keystore.KeyGenParameterSpec.Builder("att", android.security.keystore.KeyProperties.PURPOSE_SIGN)
                    .setDigests("SHA-256").setAttestationChallenge(new byte[16]).build());
            ag.generateKeyPair();
        } catch (Exception e) { att = true; log("keystore attestation refused: " + e.getClass().getSimpleName() + ": " + e.getMessage()); }
        log("keystore attestation refused " + att + " done");
    }
}
