package io.github.jimbambuli.ahl.dev;

import android.app.Activity;
import android.app.KeyguardManager;
import android.hardware.biometrics.BiometricManager.Authenticators;
import android.hardware.biometrics.BiometricPrompt;
import android.os.CancellationSignal;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/** AndroidKeyStore keys bound to the screen lock, as apps use them (public SDK only); "DEV key ..." lines */
class Keys implements Main.Cmd {
    final Activity a;
    Keys(Activity a) { this.a = a; }
    static void log(String s) { Main.log("key " + s); }

    public void run(String c) throws Exception {
        KeyguardManager km = a.getSystemService(KeyguardManager.class);
        switch (c) {
            case "state":
                log("state secure " + km.isDeviceSecure() + " locked " + km.isDeviceLocked() + " keyguard " + km.isKeyguardLocked());
                break;
            case "make":   // the user's authentication within 30 s; the device unlocked; the user's authentication for each use
                Main.try_("key make auth", () -> make("auth", b -> b.setUserAuthenticationRequired(true)
                        .setUserAuthenticationParameters(30, KeyProperties.AUTH_DEVICE_CREDENTIAL)));
                Main.try_("key make udr", () -> make("udr", b -> b.setUnlockedDeviceRequired(true)));
                Main.try_("key make op", () -> make("op", b -> b.setUserAuthenticationRequired(true)
                        .setUserAuthenticationParameters(0, KeyProperties.AUTH_DEVICE_CREDENTIAL)));
                break;
            case "use":
                for (String k : new String[] {"auth", "udr"}) Main.try_("key use " + k, () -> use(k));
                Main.try_("key use op", () -> { if (!has("op")) return "absent"; cipher("op"); return "initialized"; });
                break;
            case "prompt":   // the key "op" through BiometricPrompt with the device credential (its CryptoObject)
                Cipher ci;
                try { ci = cipher("op"); }
                catch (Exception e) { log("prompt " + e.getClass().getSimpleName() + " " + e.getMessage()); break; }
                BiometricPrompt p = new BiometricPrompt.Builder(a).setTitle("Key").setAllowedAuthenticators(Authenticators.DEVICE_CREDENTIAL).build();
                p.authenticate(new BiometricPrompt.CryptoObject(ci), new CancellationSignal(), a.getMainExecutor(), new BiometricPrompt.AuthenticationCallback() {
                    @Override public void onAuthenticationError(int e, CharSequence s) { log("prompt error " + e + " " + s); }
                    @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult r) {
                        log("prompt succeeded " + r.getAuthenticationType());
                        Main.try_("key prompt op", () -> r.getCryptoObject().getCipher().doFinal(new byte[16]).length);
                    }
                    @Override public void onAuthenticationFailed() { log("prompt failed"); }
                });
                log("prompt shown");
                break;
            default: throw new IllegalArgumentException(c);
        }
    }

    interface Spec { KeyGenParameterSpec.Builder with(KeyGenParameterSpec.Builder b); }
    static String make(String alias, Spec s) throws Exception {
        KeyGenerator g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        g.init(s.with(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)).build());
        g.generateKey();
        return "made";
    }
    static Cipher cipher(String alias) throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        Cipher ci = Cipher.getInstance("AES/GCM/NoPadding");
        ci.init(Cipher.ENCRYPT_MODE, (SecretKey) ks.getKey(alias, null));
        return ci;
    }
    static boolean has(String alias) throws Exception { KeyStore ks = KeyStore.getInstance("AndroidKeyStore"); ks.load(null); return ks.containsAlias(alias); }
    static String use(String alias) throws Exception { return !has(alias) ? "absent" : "ok " + cipher(alias).doFinal(new byte[16]).length; }
}
