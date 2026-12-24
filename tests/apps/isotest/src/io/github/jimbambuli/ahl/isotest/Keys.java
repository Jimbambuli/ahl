package io.github.jimbambuli.ahl.isotest;

import android.os.IBinder;
import android.os.Parcel;

/** Keystore2 as an app reaches it (keystore2 namespaces): a key of its own, the visible aliases, and listEntries for its own and another namespace (Domain SELINUX: on a device only domains named in keystore2_key_contexts). Lines "keys WHO ...". As a program (tests/smoke/keyctx.sh): the shell's. */
final class Keys {
    static final int DOMAIN_APP = 0, DOMAIN_SELINUX = 2, LIST_ENTRIES = IBinder.FIRST_CALL_TRANSACTION + 3;

    public static void main(String[] a) { System.out.print(probe("shell") + calls("shell")); }

    /** Calls keystore2 leaves to the system server alone, none of which changes anything where it is let through: "ok" or "error CODE" (6: PERMISSION_DENIED). */
    static String calls(String who) {
        String p = "keys " + who + " call ";
        return p + "pullMetrics " + call("android.security.metrics", "android.security.metrics.IKeystoreMetrics", 1, d -> d.writeInt(10103)) + '\n'
                // the keys of a uid no package has
                + p + "clearNamespace " + call("android.security.maintenance", "android.security.maintenance.IKeystoreMaintenance", 5,
                        d -> { d.writeInt(DOMAIN_APP); d.writeLong(19999); }) + '\n'
                + p + "getLastAuthTime " + call("android.security.authorization", "android.security.authorization.IKeystoreAuthorization", 8,
                        d -> { d.writeLong(1); d.writeIntArray(new int[] {1}); }) + '\n';
    }

    /** The key "kept" of the app and a text encrypted with it, made at the first run and used at every later one (another start of the world, another version of it). */
    static String use(android.content.Context c) {
        String p = "keys " + c.getPackageName() + " kept ";
        try {
            java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
            ks.load(null);
            java.nio.file.Path f = c.getFilesDir().toPath().resolve("kept");
            javax.crypto.Cipher x = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
            if (!java.nio.file.Files.exists(f)) {
                x.init(javax.crypto.Cipher.ENCRYPT_MODE, key("kept"));
                byte[] iv = x.getIV(), t = x.doFinal("kept text".getBytes("UTF-8"));
                java.nio.file.Files.write(f, java.nio.ByteBuffer.allocate(iv.length + t.length).put(iv).put(t).array());
                return p + "made\n";
            }
            byte[] b = java.nio.file.Files.readAllBytes(f);
            x.init(javax.crypto.Cipher.DECRYPT_MODE, ks.getKey("kept", null), new javax.crypto.spec.GCMParameterSpec(128, b, 0, 12));
            return p + "read '" + new String(x.doFinal(b, 12, b.length - 12), "UTF-8") + "'\n";
        } catch (Exception e) { return p + "FAILED " + e + "\n"; }
    }

    private static javax.crypto.SecretKey key(String alias) throws java.security.GeneralSecurityException {
        javax.crypto.KeyGenerator g = javax.crypto.KeyGenerator.getInstance("AES", "AndroidKeyStore");
        g.init(new android.security.keystore.KeyGenParameterSpec.Builder(alias,
                android.security.keystore.KeyProperties.PURPOSE_ENCRYPT | android.security.keystore.KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes("GCM").setEncryptionPaddings("NoPadding").build());
        return g.generateKey();
    }

    private static String call(String service, String iface, int code, java.util.function.Consumer<Parcel> args) {
        Parcel d = Parcel.obtain(), p = Parcel.obtain();
        try {
            IBinder b = service(service);
            if (b == null) return "no service";
            d.writeInterfaceToken(iface);
            args.accept(d);
            b.transact(code, d, p, 0);
            p.readException();
            return "ok";
        } catch (Exception e) { return error(e); }
        finally { d.recycle(); p.recycle(); }
    }

    private static IBinder service(String name) throws ReflectiveOperationException {
        return (IBinder) Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, name);
    }

    private static String error(Exception e) {
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\(code (-?[0-9]+)\\)").matcher(String.valueOf(e));
        return m.find() ? "error " + m.group(1) : "error " + e;
    }

    static String probe(String who) {
        StringBuilder r = new StringBuilder();
        String alias = "ns-key-" + who;
        try {
            key(alias);
            java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
            ks.load(null);
            r.append("keys ").append(who).append(" aliases ").append(java.util.Collections.list(ks.aliases())).append('\n');
        } catch (Exception e) { r.append("keys ").append(who).append(" own FAILED ").append(e).append('\n'); }
        r.append("keys ").append(who).append(" list app ").append(list(DOMAIN_APP, android.os.Process.myUid())).append('\n');
        for (long ns : new long[] {1, 100, 102, 103, 120}) r.append("keys ").append(who).append(" list selinux ").append(ns).append(' ').append(list(DOMAIN_SELINUX, ns)).append('\n');
        return r.toString();
    }

    static String list(int domain, long nspace) {
        Parcel d = Parcel.obtain(), p = Parcel.obtain();
        try {
            IBinder b = service("android.system.keystore2.IKeystoreService/default");
            if (b == null) return "no service";
            d.writeInterfaceToken("android.system.keystore2.IKeystoreService");
            d.writeInt(domain);
            d.writeLong(nspace);
            b.transact(LIST_ENTRIES, d, p, 0);
            p.readException();
            int n = p.readInt();
            StringBuilder s = new StringBuilder("ok " + Math.max(n, 0) + ":");
            for (int i = 0; i < n; i++) {
                if (p.readInt() == 0) continue;
                int start = p.dataPosition(), size = p.readInt();
                p.readInt(); p.readLong();
                s.append(' ').append(p.readString());
                p.setDataPosition(start + size);
            }
            return s.toString();
        } catch (Exception e) { return error(e); }
        finally { d.recycle(); p.recycle(); }
    }
}
