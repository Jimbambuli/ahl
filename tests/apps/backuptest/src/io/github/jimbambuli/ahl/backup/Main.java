package io.github.jimbambuli.ahl.backup;

import android.app.Activity;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.provider.MediaStore;
import android.provider.Settings;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import java.io.File;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.Signature;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** What an app has that a backup must bring back (smoke part backup): the extra "do" is make (once) or look (keys-make, keys-look: Keys), a line "BACKUP NAME VALUE" for each. The keys are made in AndroidKeyStore and never leave it. */
public class Main extends Activity {
    static final String TEXT = "kept";

    interface Step { Object run() throws Exception; }
    static void step(String name, Step s) {
        Object r;
        try { r = s.run(); } catch (Throwable e) { r = "failed " + e; }
        android.util.Log.i("backuptest", "BACKUP " + name + " " + r);
    }

    @Override protected void onCreate(Bundle b) { super.onCreate(b); handle(getIntent()); }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); handle(i); }

    private void handle(Intent i) {
        String what = i.getStringExtra("do");
        if (what == null) return;
        new Thread(() -> {
            if (what.startsWith("keys-")) keys(what.equals("keys-make"), i.getStringExtra("names"));
            else if (what.equals("make")) make(); else look();
            android.util.Log.i("backuptest", "BACKUP done " + what);
        }).start();
    }

    /** NAMES: "all" the kinds of Keys, or "many:FROM:TO": plain AES keys of these numbers. */
    private void keys(boolean make, String names) {
        String[] n = names.split(":");
        String[] all = !n[0].equals("many") ? Keys.KINDS
                : java.util.stream.IntStream.rangeClosed(Integer.parseInt(n[1]), Integer.parseInt(n[2])).mapToObj(x -> "many" + x).toArray(String[]::new);
        try {
            Keys k = new Keys(this);
            for (String name : all) { if (make) k.make(name); else k.look(name); }
        } catch (Exception e) { Keys.log("failed " + e); }
    }

    private SharedPreferences prefs() { return getSharedPreferences("p", MODE_PRIVATE); }
    private File closed() { return new File(getFilesDir(), "closed"); }

    private void make() {
        step("make-file", () -> { Files.write(closed().toPath(), TEXT.getBytes()); return closed().setReadable(false, false) && closed().setWritable(false, false); });
        step("make-de", () -> Files.write(new File(createDeviceProtectedStorageContext().getFilesDir(), "f").toPath(), TEXT.getBytes()).getFileName());
        step("make-cache", () -> Files.write(new File(getCacheDir(), "f").toPath(), TEXT.getBytes()).getFileName());
        step("make-external", () -> Files.write(new File(getExternalFilesDir(null), "f").toPath(), TEXT.getBytes()).getFileName());
        step("make-shared", () -> {
            ContentValues v = new ContentValues();
            v.put(MediaStore.MediaColumns.DISPLAY_NAME, "backuptest.txt");
            v.put(MediaStore.MediaColumns.RELATIVE_PATH, "Documents/");
            Uri u = getContentResolver().insert(MediaStore.Files.getContentUri("external"), v);
            try (OutputStream o = getContentResolver().openOutputStream(u)) { o.write(TEXT.getBytes()); }
            prefs().edit().putString("shared", u.toString()).commit();
            return u;
        });
        step("make-channel", () -> {
            getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel("c", "C", NotificationManager.IMPORTANCE_LOW));
            return true;
        });
        for (String k : new String[] {"aes", "unlocked"}) step("make-" + k, () -> {
            KeyGenerator g = KeyGenerator.getInstance("AES", "AndroidKeyStore");
            g.init(new KeyGenParameterSpec.Builder(k, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT).setBlockModes("GCM")
                    .setEncryptionPaddings("NoPadding").setUnlockedDeviceRequired(k.equals("unlocked")).build());
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(Cipher.ENCRYPT_MODE, g.generateKey());
            byte[] e = c.doFinal(TEXT.getBytes());
            return prefs().edit().putString(k, Base64.encodeToString(e, 0)).putString(k + "-iv", Base64.encodeToString(c.getIV(), 0)).commit();
        });
        step("make-ec", () -> {
            KeyPairGenerator g = KeyPairGenerator.getInstance("EC", "AndroidKeyStore");
            g.initialize(new KeyGenParameterSpec.Builder("ec", KeyProperties.PURPOSE_SIGN).setDigests("SHA-256").build());
            return prefs().edit().putString("ec", Base64.encodeToString(g.generateKeyPair().getPublic().getEncoded(), Base64.NO_WRAP)).commit();
        });
        look();
    }

    private void look() {
        step("file", () -> closed().setReadable(true, true) ? new String(Files.readAllBytes(closed().toPath())) + " " + closed().setReadable(false, false) : "none");
        step("de", () -> new String(Files.readAllBytes(new File(createDeviceProtectedStorageContext().getFilesDir(), "f").toPath())));
        step("cache", () -> new File(getCacheDir(), "f").exists());
        step("external", () -> new String(Files.readAllBytes(new File(getExternalFilesDir(null), "f").toPath())));
        step("shared", () -> {
            try (InputStream s = getContentResolver().openInputStream(Uri.parse(prefs().getString("shared", "content://none")))) { return new String(s.readAllBytes()); }
        });
        // a program that would run as the user, by each way to make one (tests/smoke/restoretest.sh)
        step("suid", () -> {
            File d = new File(getFilesDir(), "suid"); d.mkdir();
            String r = "";
            for (String how : new String[] {"open", "chmod", "fchmod", "plain"}) {
                String f = new File(d, how).getPath(); java.io.FileDescriptor fd = null;
                try {
                    fd = android.system.Os.open(f, android.system.OsConstants.O_CREAT | android.system.OsConstants.O_WRONLY, how.equals("open") ? 04755 : 0755);
                    if (how.equals("chmod")) android.system.Os.chmod(f, 04755);
                    if (how.equals("fchmod")) android.system.Os.fchmod(fd, 04755);
                    if (how.equals("plain")) { android.system.Os.chmod(f, 0750); android.system.Os.fchmod(fd, 02755); }
                    r += how + "=" + Integer.toOctalString(android.system.Os.stat(f).st_mode & 07777) + " ";
                } catch (android.system.ErrnoException e) { r += how + "=e" + e.errno + " "; }
                finally { if (fd != null) android.system.Os.close(fd); }
            }
            return r.trim();
        });
        step("android-id", () -> Settings.Secure.getString(getContentResolver(), Settings.Secure.ANDROID_ID));
        step("camera", () -> checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED);
        step("contacts", () -> checkSelfPermission(android.Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED);
        step("channel", () -> getSystemService(NotificationManager.class).getNotificationChannel("c") != null);
        for (String k : new String[] {"aes", "unlocked"}) step(k, () -> {
            KeyStore ks = KeyStore.getInstance("AndroidKeyStore"); ks.load(null);
            SecretKey key = (SecretKey) ks.getKey(k, null);
            if (key == null) return "no key";
            if (!prefs().contains(k)) return "key, no text";
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, Base64.decode(prefs().getString(k + "-iv", ""), 0)));
            return new String(c.doFinal(Base64.decode(prefs().getString(k, ""), 0)));
        });
        step("ec", () -> {
            KeyStore ks = KeyStore.getInstance("AndroidKeyStore"); ks.load(null);
            KeyStore.Entry e = ks.getEntry("ec", null);
            if (e == null) return "no key";
            Signature s = Signature.getInstance("SHA256withECDSA");
            s.initSign(((KeyStore.PrivateKeyEntry) e).getPrivateKey()); s.update(TEXT.getBytes());
            byte[] sig = s.sign();
            Signature v = Signature.getInstance("SHA256withECDSA");
            v.initVerify(((KeyStore.PrivateKeyEntry) e).getCertificate()); v.update(TEXT.getBytes());
            if (!v.verify(sig)) return "signature wrong";
            return Base64.encodeToString(((KeyStore.PrivateKeyEntry) e).getCertificate().getPublicKey().getEncoded(), Base64.NO_WRAP).equals(prefs().getString("ec", "")) ? TEXT : "another key";
        });
    }
}
