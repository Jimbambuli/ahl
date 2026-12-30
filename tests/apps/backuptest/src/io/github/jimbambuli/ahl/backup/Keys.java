package io.github.jimbambuli.ahl.backup;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyInfo;
import android.security.keystore.KeyProperties;
import android.security.keystore.KeyProtection;
import android.util.Base64;
import java.security.Key;
import java.security.KeyFactory;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.cert.Certificate;
import java.security.spec.ECGenParameterSpec;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.Mac;
import javax.crypto.SecretKey;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** A key of every kind in AndroidKeyStore (smoke part keylevel). Made once with something only that key can answer later; a look says of each whether it still can, and the
    security level Android states for it: "KEYS NAME ok LEVEL". The key "auth" needs the screen lock's credential within the last AUTH_S seconds, "unlocked" an unlocked device. */
final class Keys {
    static final String[] KINDS = {"aes", "rsa", "ec", "hmac", "imported-aes", "imported-hmac", "attested", "unlocked", "auth"};
    static final int AUTH_S = 15;
    static final byte[] TEXT = "kept".getBytes();

    private final SharedPreferences mPrefs;
    private final KeyStore mStore;

    Keys(Context c) throws Exception {
        mPrefs = c.getSharedPreferences("keys", Context.MODE_PRIVATE);
        mStore = KeyStore.getInstance("AndroidKeyStore");
        mStore.load(null);
    }

    static void log(String s) { android.util.Log.i("backuptest", "KEYS " + s.replace('\n', ' ')); }

    void make(String name) {
        try {
            String text = "";
            switch (name) {
                case "rsa": pair("RSA", new KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN).setKeySize(2048).setDigests("SHA-256").setSignaturePaddings("PKCS1")); break;
                case "ec": pair("EC", new KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1")).setDigests("SHA-256")); break;
                case "attested": pair("EC", new KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN).setDigests("SHA-256").setAttestationChallenge(TEXT)); break;
                case "hmac": secret("HmacSHA256", new KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN)); break;
                case "auth": secret("HmacSHA256", new KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN).setUserAuthenticationRequired(true)
                        .setUserAuthenticationParameters(AUTH_S, KeyProperties.AUTH_DEVICE_CREDENTIAL)); break;
                case "imported-aes": mStore.setEntry(name, new KeyStore.SecretKeyEntry(new SecretKeySpec(new byte[32], "AES")),
                        new KeyProtection.Builder(KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT).setBlockModes("GCM").setEncryptionPaddings("NoPadding").build()); break;
                case "imported-hmac": mStore.setEntry(name, new KeyStore.SecretKeyEntry(new SecretKeySpec(new byte[32], "HmacSHA256")), new KeyProtection.Builder(KeyProperties.PURPOSE_SIGN).build()); break;
                default: secret("AES", new KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT).setBlockModes("GCM").setEncryptionPaddings("NoPadding")
                        .setUnlockedDeviceRequired(name.equals("unlocked")));
            }
            Key k = mStore.getKey(name, null);
            if (k instanceof PrivateKey) text = b64(mStore.getCertificate(name).getEncoded());
            else if (k.getAlgorithm().startsWith("Hmac")) text = b64(mac(k));
            else {
                Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
                c.init(Cipher.ENCRYPT_MODE, k);
                byte[] e = c.doFinal(TEXT);
                text = b64(c.getIV()) + " " + b64(e);
            }
            log(name + " made " + mPrefs.edit().putString(name, text).commit());
        } catch (Exception e) { log(name + " not made " + e); }
    }

    void look(String name) {
        String r;
        try { r = answers(name) ? "ok" : "wrong"; } catch (Exception e) { r = e.getClass().getSimpleName(); }
        try { r += " " + level(name); } catch (Exception e) { r += " " + e; }
        log(name + " " + r);
    }

    private boolean answers(String name) throws Exception {
        Key k = mStore.getKey(name, null);
        String text = mPrefs.getString(name, "");
        if (k instanceof PrivateKey) {
            Certificate[] chain = mStore.getCertificateChain(name);
            String how = k.getAlgorithm().equals("RSA") ? "SHA256withRSA" : "SHA256withECDSA";
            Signature s = Signature.getInstance(how);
            s.initSign((PrivateKey) k);
            s.update(TEXT);
            byte[] sig = s.sign();
            Signature v = Signature.getInstance(how);
            v.initVerify(chain[0]);
            v.update(TEXT);
            for (int i = 0; name.equals("attested") && i < chain.length; i++) chain[i].verify(chain[Math.min(i + 1, chain.length - 1)].getPublicKey());
            return v.verify(sig) && b64(chain[0].getEncoded()).equals(text) && (chain.length > 1) == name.equals("attested");
        }
        if (k.getAlgorithm().startsWith("Hmac")) return b64(mac(k)).equals(text);
        String[] t = text.split(" ");
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE, k, new GCMParameterSpec(128, Base64.decode(t[0], 0)));
        return Arrays.equals(c.doFinal(Base64.decode(t[1], 0)), TEXT);
    }

    private int level(String name) throws Exception {
        Key k = mStore.getKey(name, null);
        KeyInfo i = k instanceof PrivateKey ? KeyFactory.getInstance(k.getAlgorithm(), "AndroidKeyStore").getKeySpec(k, KeyInfo.class)
                : (KeyInfo) SecretKeyFactory.getInstance(k.getAlgorithm(), "AndroidKeyStore").getKeySpec((SecretKey) k, KeyInfo.class);
        return i.getSecurityLevel();
    }

    private static void pair(String algorithm, KeyGenParameterSpec.Builder b) throws Exception {
        KeyPairGenerator g = KeyPairGenerator.getInstance(algorithm, "AndroidKeyStore");
        g.initialize(b.build());
        g.generateKeyPair();
    }

    private static void secret(String algorithm, KeyGenParameterSpec.Builder b) throws Exception {
        KeyGenerator g = KeyGenerator.getInstance(algorithm, "AndroidKeyStore");
        g.init(b.build());
        g.generateKey();
    }

    private static byte[] mac(Key k) throws Exception {
        Mac m = Mac.getInstance("HmacSHA256");
        m.init(k);
        return m.doFinal(TEXT);
    }

    private static String b64(byte[] b) { return Base64.encodeToString(b, Base64.NO_WRAP); }
}
