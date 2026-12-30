package io.github.jimbambuli.ahl.contract;

import android.app.Activity;
import android.app.SearchManager;
import android.content.Intent;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.os.Bundle;
import android.os.DropBoxManager;
import android.provider.Settings;

/**
 * What apps expect of the system beside their window, public SDK only (contract.sh), "CONTRACT ..." lines: SearchManager, DropBoxManager, ClipboardManager (a set clip is there once focused),
 * the app's details page, services of a device without hardware (Location, Camera, Biometric, TextServices), AppWidgetManager providers, and the aconfig flag storage.
 */
public class Main extends Activity {
    private boolean clipped;
    static void log(String s) { System.err.println("CONTRACT " + s); }

    @Override public void onCreate(Bundle s) {
        super.onCreate(s);
        getSplashScreen().setOnExitAnimationListener(view -> { log("splash exit"); view.remove(); });
        android.widget.TextView v = new android.widget.TextView(this); v.setText("Contract"); setContentView(v);
        try {
            SearchManager search = (SearchManager) getSystemService(SEARCH_SERVICE);
            log("search " + (search != null) + " searchable " + (search != null ? search.getSearchableInfo(getComponentName()) : null));
        } catch (RuntimeException e) {
            log("search failed " + e);
        }
        try {
            DropBoxManager dropbox = getSystemService(DropBoxManager.class);
            log("dropbox " + (dropbox != null) + " tag " + (dropbox != null && dropbox.isTagEnabled("contract_test")));
        } catch (RuntimeException e) {
            log("dropbox failed " + e);
        }
        try {
            android.location.LocationManager location = getSystemService(android.location.LocationManager.class);
            log("location " + (location != null) + " providers " + (location != null ? location.getAllProviders() : null));
        } catch (RuntimeException e) {
            log("location failed " + e);
        }
        try {
            android.hardware.camera2.CameraManager camera = getSystemService(android.hardware.camera2.CameraManager.class);
            log("camera " + (camera != null) + " ids " + (camera != null ? camera.getCameraIdList().length : -1));
        } catch (RuntimeException | android.hardware.camera2.CameraAccessException e) {
            log("camera failed " + e);
        }
        try {
            android.hardware.biometrics.BiometricManager biometric = getSystemService(android.hardware.biometrics.BiometricManager.class);
            log("biometric " + (biometric != null) + " canAuthenticate " + (biometric != null
                    ? biometric.canAuthenticate(android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_WEAK) : -1));
        } catch (RuntimeException e) {
            log("biometric failed " + e);
        }
        log("textservices " + (getSystemService(TEXT_SERVICES_MANAGER_SERVICE) != null));
        try {
            android.appwidget.AppWidgetManager widgets = android.appwidget.AppWidgetManager.getInstance(this);
            log("appwidget feature " + getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_APP_WIDGETS)
                    + " manager " + (widgets != null) + " providers " + (widgets != null ? widgets.getInstalledProviders().size() : -1)
                    + " pin " + (widgets != null && widgets.isRequestPinAppWidgetSupported()));
        } catch (RuntimeException e) {
            log("appwidget failed " + e);
        }
        files();
        sizes();
        new Thread(this::tethering).start();
        traffic();
        log("verity " + getSystemService(android.security.FileIntegrityManager.class).isApkVeritySupported());
        new Thread(Main::agreement).start();
        new Thread(Main::attestation).start();
        StringBuilder vk = new StringBuilder();
        for (String f : new String[] {"level", "version", "compute"}) {
            String name = "android.hardware.vulkan." + f, value = "none";
            for (android.content.pm.FeatureInfo i : getPackageManager().getSystemAvailableFeatures())
                if (name.equals(i.name)) value = String.valueOf(i.version);
            vk.append(" ").append(f).append(" ").append(value);
        }
        log("vulkan" + vk);
        for (String flags : new String[] {"android.permission.flags", "com.android.org.conscrypt.net.flags"}) {
            try {  // android.os.flagging.AconfigPackage (SDK 36) by reflection: the compile SDK may be older
                Class.forName("android.os.flagging.AconfigPackage").getMethod("load", String.class).invoke(null, flags);
                log("aconfig " + flags + " true");
            } catch (ReflectiveOperationException | RuntimeException e) {
                log("aconfig " + flags + " failed " + (e.getCause() != null ? e.getCause() : e));
            }
        }
    }

    /** What /system's files give an app: the resolver's hosts, the root certificates, fonts.xml's families, the hyphenation patterns. */
    private void files() {
        new Thread(() -> {
            try { log("localhost " + java.util.Arrays.toString(java.net.InetAddress.getAllByName("localhost"))); }
            catch (java.io.IOException e) { log("localhost failed " + e); }
        }).start();
        int certs = 0;
        try {
            java.security.cert.CertificateFactory x509 = java.security.cert.CertificateFactory.getInstance("X.509");
            java.io.File[] all = new java.io.File("/system/etc/security/cacerts").listFiles();
            for (java.io.File f : all != null ? all : new java.io.File[0])
                try (java.io.InputStream in = new java.io.FileInputStream(f)) { if (x509.generateCertificate(in) != null) certs++; }
        } catch (java.io.IOException | java.security.GeneralSecurityException e) { log("certificates failed " + e); }
        log("certificates " + certs);
        StringBuilder own = new StringBuilder();
        for (String f : new String[] {"cursive", "casual", "serif-monospace", "sans-serif-smallcaps", "source-sans-pro", "no-such-family"})
            own.append(' ').append(f).append(' ').append(!android.graphics.Typeface.DEFAULT.equals(android.graphics.Typeface.create(f, android.graphics.Typeface.NORMAL)));
        log("fonts" + own);
        android.text.TextPaint paint = new android.text.TextPaint();
        paint.setTextSize(20);
        for (String[] w : new String[][] {{"de", "Donaudampfschifffahrtsgesellschaft"}, {"en-US", "internationalization"}}) {
            paint.setTextLocale(java.util.Locale.forLanguageTag(w[0]));
            android.graphics.text.LineBreaker.ParagraphConstraints c = new android.graphics.text.LineBreaker.ParagraphConstraints();
            c.setWidth(paint.measureText(w[1]) * 0.7f);
            android.graphics.text.LineBreaker.Result r = new android.graphics.text.LineBreaker.Builder()
                    .setBreakStrategy(android.graphics.text.LineBreaker.BREAK_STRATEGY_HIGH_QUALITY)
                    .setHyphenationFrequency(android.graphics.text.LineBreaker.HYPHENATION_FREQUENCY_FULL).build()
                    .computeLineBreaks(new android.graphics.text.MeasuredText.Builder(w[1].toCharArray()).appendStyleRun(paint, w[1].length(), false)
                            .setComputeHyphenation(true).build(), c, 0);
            log("hyphens " + w[0] + " " + w[1].substring(0, r.getLineBreakOffset(0))
                    + (r.getEndLineHyphenEdit(0) != android.graphics.Paint.END_HYPHEN_EDIT_NO_EDIT ? "-" : ""));
        }
        StringBuilder capture = new StringBuilder();
        for (String a : new String[] {android.provider.MediaStore.ACTION_IMAGE_CAPTURE, android.provider.MediaStore.ACTION_VIDEO_CAPTURE,
                android.provider.MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA, android.provider.MediaStore.INTENT_ACTION_VIDEO_CAMERA})
            capture.append(' ').append(new Intent(a).resolveActivity(getPackageManager()) != null);
        log("capture" + capture);
        android.media.RingtoneManager tones = new android.media.RingtoneManager((android.content.Context) this);
        tones.setType(android.media.RingtoneManager.TYPE_NOTIFICATION);
        android.net.Uri tone = android.media.RingtoneManager.getActualDefaultRingtoneUri(this, android.media.RingtoneManager.TYPE_NOTIFICATION);
        log("tones " + tones.getCursor().getCount() + " default " + tone + " "
                + (tone != null && android.media.RingtoneManager.getRingtone(this, tone) != null));
        log("tone picker " + new Intent(android.media.RingtoneManager.ACTION_RINGTONE_PICKER).resolveActivity(getPackageManager()));
    }

    /** The canonical paths of the partitions' files; what StorageStatsManager counts of files this app writes. */
    private void sizes() {
        StringBuilder paths = new StringBuilder();
        for (String f : new String[] {"/system/etc/hosts", "/product/media/audio/alarms", "/product/etc/build.prop", "/system_ext/etc/build.prop", "/vendor/build.prop",
                "/apex/com.android.art/apex_manifest.pb", "/odm", getFilesDir().getPath(), getExternalFilesDir(null).getPath()})
            try { paths.append(' ').append(f).append('=').append(new java.io.File(f).getCanonicalPath()); } catch (java.io.IOException e) { paths.append(' ').append(e); }
        log("canonical" + paths);
        android.app.usage.StorageStatsManager st = getSystemService(android.app.usage.StorageStatsManager.class);
        try {
            android.app.usage.StorageStats a = st.queryStatsForUid(android.os.storage.StorageManager.UUID_DEFAULT, android.os.Process.myUid());
            java.io.File[] dirs = {getFilesDir(), getCacheDir(), getExternalFilesDir(null), getExternalCacheDir(), getObbDir()};
            for (int i = 0; i < dirs.length; i++)
                try (java.io.FileOutputStream o = new java.io.FileOutputStream(new java.io.File(dirs[i], "size"))) { o.write(new byte[(1 << i) << 20]); o.getFD().sync(); }
            android.app.usage.StorageStats b = st.queryStatsForUid(android.os.storage.StorageManager.UUID_DEFAULT, android.os.Process.myUid());
            log("sizes app " + (b.getAppBytes() - a.getAppBytes() + (1 << 19) >> 20) + " data " + (b.getDataBytes() - a.getDataBytes() + (1 << 19) >> 20)
                    + " cache " + (b.getCacheBytes() - a.getCacheBytes() + (1 << 19) >> 20) + " external cache " + (b.getExternalCacheBytes() - a.getExternalCacheBytes() + (1 << 19) >> 20));
        } catch (java.io.IOException | RuntimeException e) { log("sizes failed " + e); }
        // the user's words: an insert is an input method's alone, a query of any other app is empty, never an unknown provider
        android.content.ContentProviderClient words = getContentResolver().acquireContentProviderClient(android.provider.UserDictionary.AUTHORITY);
        log("words " + (words != null));
        if (words != null) words.close();
        log("install certificate " + android.security.KeyChain.createInstallIntent().resolveActivity(getPackageManager()));
    }

    /** Traffic counters, which need no permission: a device without mobile data has 0 there; a usage callback registers and unregisters. */
    private void traffic() {
        try {
            log("traffic mobile " + android.net.TrafficStats.getMobileRxBytes() + " " + android.net.TrafficStats.getMobileTxBytes()
                    + " " + android.net.TrafficStats.getMobileRxPackets() + " " + android.net.TrafficStats.getMobileTxPackets());
            log("traffic total " + android.net.TrafficStats.getTotalRxBytes() + " uid " + android.net.TrafficStats.getUidRxBytes(android.os.Process.myUid()));
            android.app.usage.NetworkStatsManager m = getSystemService(android.app.usage.NetworkStatsManager.class);
            android.app.usage.NetworkStatsManager.UsageCallback c = new android.app.usage.NetworkStatsManager.UsageCallback() {
                @Override public void onThresholdReached(int type, String subscriber) { }
            };
            m.registerUsageCallback(android.net.ConnectivityManager.TYPE_WIFI, null, 1 << 30, c, new android.os.Handler(getMainLooper()));
            m.unregisterUsageCallback(c);
            log("traffic callback true");
        } catch (RuntimeException e) { log("traffic failed " + e); }
    }

    /** A key with an attestation challenge: its chain, and what the attestation says of itself (KeyDescription: version, level, KeyMint's version and level, challenge, unique id, software-, hardware-enforced). */
    private static void attestation() {
        try {
            byte[] challenge = "ahl challenge".getBytes("UTF-8");
            java.security.KeyPairGenerator g = java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
            g.initialize(new android.security.keystore.KeyGenParameterSpec.Builder("attested", android.security.keystore.KeyProperties.PURPOSE_SIGN)
                    .setDigests("SHA-256").setAttestationChallenge(challenge).build());
            g.generateKeyPair();
            java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
            ks.load(null);
            java.security.cert.Certificate[] chain = ks.getCertificateChain("attested");
            for (int i = 0; i < chain.length; i++) chain[i].verify(chain[Math.min(i + 1, chain.length - 1)].getPublicKey());
            byte[] ext = ((java.security.cert.X509Certificate) chain[0]).getExtensionValue("1.3.6.1.4.1.11129.2.1.17");
            java.util.List<byte[]> d = der(der(der(ext).get(0)).get(0));
            log("attestation chain " + chain.length + " levels " + d.get(1)[0] + " " + d.get(3)[0] + " challenge " + java.util.Arrays.equals(d.get(4), challenge)
                    + " software " + (d.get(6).length > 0) + " hardware " + (d.get(7).length > 0)
                    + " root " + ((java.security.cert.X509Certificate) chain[chain.length - 1]).getSubjectX500Principal());
        } catch (Exception e) { log("attestation failed " + e + (e.getCause() != null ? " " + e.getCause() : "").replace('\n', ' ')); }
    }

    /** the contents of the DER values in b, one after the other (tags of one byte) */
    private static java.util.List<byte[]> der(byte[] b) {
        java.util.List<byte[]> r = new java.util.ArrayList<>();
        for (int i = 0; i < b.length; ) {
            int n = b[i + 1] & 0xff;
            i += 2;
            if (n > 0x7f) { int more = n & 0x7f; n = 0; while (more-- > 0) n = n << 8 | b[i++] & 0xff; }
            r.add(java.util.Arrays.copyOfRange(b, i, i += n));
        }
        return r;
    }

    /** ECDH with a private key of the keystore, the other side in the app: both have the same secret. */
    private static void agreement() {
        try {
            java.security.KeyPairGenerator g = java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
            g.initialize(new android.security.keystore.KeyGenParameterSpec.Builder("agree", 1 << 6 /* PURPOSE_AGREE_KEY, SDK 31 */)
                    .setAlgorithmParameterSpec(new java.security.spec.ECGenParameterSpec("secp256r1")).build());
            java.security.KeyPair ours = g.generateKeyPair();
            java.security.KeyPairGenerator t = java.security.KeyPairGenerator.getInstance("EC");
            t.initialize(256);
            java.security.KeyPair theirs = t.generateKeyPair();
            javax.crypto.KeyAgreement a = javax.crypto.KeyAgreement.getInstance("ECDH", "AndroidKeyStore"), b = javax.crypto.KeyAgreement.getInstance("ECDH");
            a.init(ours.getPrivate()); a.doPhase(theirs.getPublic(), true);
            b.init(theirs.getPrivate()); b.doPhase(ours.getPublic(), true);
            log("agreement " + java.util.Arrays.equals(a.generateSecret(), b.generateSecret()));
            android.security.keystore.KeyInfo info = java.security.KeyFactory.getInstance("EC", "AndroidKeyStore").getKeySpec(ours.getPrivate(), android.security.keystore.KeyInfo.class);
            log("key level " + info.getSecurityLevel() + " secure hardware " + info.isInsideSecureHardware());
        } catch (java.security.GeneralSecurityException | RuntimeException e) { log("agreement failed " + e); }
    }

    /** TetheringManager (SDK 36, by reflection as above): the callback's first answer, startTethering's result, the old question of ConnectivityManager. */
    private void tethering() {
        try {
            Object tm = getSystemService("tethering");
            Class<?> manager = Class.forName("android.net.TetheringManager"), event = Class.forName("android.net.TetheringManager$TetheringEventCallback"),
                    start = Class.forName("android.net.TetheringManager$StartTetheringCallback"), request = Class.forName("android.net.TetheringManager$TetheringRequest"),
                    builder = Class.forName("android.net.TetheringManager$TetheringRequest$Builder");
            java.util.concurrent.Executor direct = Runnable::run;
            for (Class<?> c : new Class<?>[] {event, start}) {
                Object callback = java.lang.reflect.Proxy.newProxyInstance(c.getClassLoader(), new Class<?>[] {c}, (self, m, args) -> {
                    if (m.getDeclaringClass() == Object.class) return m.getName().equals("equals") ? self == args[0] : m.getName().equals("hashCode") ? System.identityHashCode(self) : c.getName();
                    log("tethering " + m.getName() + " " + java.util.Arrays.toString(args));
                    return null;
                });
                if (c == event) manager.getMethod("registerTetheringEventCallback", java.util.concurrent.Executor.class, c).invoke(tm, direct, callback);
                else manager.getMethod("startTethering", request, java.util.concurrent.Executor.class, c).invoke(tm,
                        builder.getMethod("build").invoke(builder.getConstructor(int.class).newInstance(0 /* TETHERING_WIFI */)), direct, callback);
            }
            log("tethering asked");
        } catch (ReflectiveOperationException | RuntimeException e) { log("tethering failed " + (e.getCause() != null ? e.getCause() : e)); }
        try {
            android.net.ConnectivityManager cm = getSystemService(android.net.ConnectivityManager.class);
            log("tethering supported " + cm.getClass().getMethod("isTetheringSupported").invoke(cm));
        } catch (ReflectiveOperationException | RuntimeException e) { log("tethering supported failed " + (e.getCause() != null ? e.getCause() : e)); }
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        if (!focused || clipped) return;
        clipped = true;
        try {
            android.content.ClipboardManager clipboard = getSystemService(android.content.ClipboardManager.class);
            clipboard.setPrimaryClip(android.content.ClipData.newPlainText("contract", "contract clip"));
            CharSequence back = clipboard.hasPrimaryClip() ? clipboard.getPrimaryClip().getItemAt(0).getText() : null;
            log("clipboard " + "contract clip".equals(String.valueOf(back)));
        } catch (RuntimeException e) {
            log("clipboard failed " + e);
        }
        Intent details = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", getPackageName(), null));
        ResolveInfo page = getPackageManager().resolveActivity(details, 0);
        log("details page " + (page != null ? page.activityInfo.packageName + "/" + page.activityInfo.name : "none"));
        try {
            startActivity(details);
            log("details started");
        } catch (android.content.ActivityNotFoundException e) {
            log("details failed " + e);
        }
    }
}
