package io.github.jimbambuli.ahl.isotest;

import android.os.IBinder;
import android.os.Parcel;

/**
 * Keystore2 as an app reaches it (AHL draft 8.3 §8, keystore2 namespaces): a key of its own in AndroidKeyStore, the aliases
 * the app sees, and keystore2's listEntries for its own namespace and for another one's (Domain SELINUX: on a device only
 * the domains SELinux names in keystore2_key_contexts). Lines "keys WHO ...".
 */
final class Keys {
    static final int DOMAIN_APP = 0, DOMAIN_SELINUX = 2, LIST_ENTRIES = IBinder.FIRST_CALL_TRANSACTION + 3;

    static String probe(String who) {
        StringBuilder r = new StringBuilder();
        String alias = "ns-key-" + who;
        try {
            javax.crypto.KeyGenerator g = javax.crypto.KeyGenerator.getInstance("AES", "AndroidKeyStore");
            g.init(new android.security.keystore.KeyGenParameterSpec.Builder(alias,
                    android.security.keystore.KeyProperties.PURPOSE_ENCRYPT | android.security.keystore.KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes("GCM").setEncryptionPaddings("NoPadding").build());
            g.generateKey();
            java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
            ks.load(null);
            r.append("keys ").append(who).append(" aliases ").append(java.util.Collections.list(ks.aliases())).append('\n');
        } catch (Exception e) { r.append("keys ").append(who).append(" own FAILED ").append(e).append('\n'); }
        r.append("keys ").append(who).append(" list app ").append(list(DOMAIN_APP, android.os.Process.myUid())).append('\n');
        for (long ns : new long[] {100, 102, 103}) r.append("keys ").append(who).append(" list selinux ").append(ns).append(' ').append(list(DOMAIN_SELINUX, ns)).append('\n');
        return r.toString();
    }

    /** IKeystoreService.listEntries(domain, nspace): the aliases, or the error */
    static String list(int domain, long nspace) {
        Parcel d = Parcel.obtain(), p = Parcel.obtain();
        try {
            IBinder b = (IBinder) Class.forName("android.os.ServiceManager").getMethod("checkService", String.class)
                    .invoke(null, "android.system.keystore2.IKeystoreService/default");
            if (b == null) return "no service";
            d.writeInterfaceToken("android.system.keystore2.IKeystoreService");
            d.writeInt(domain);
            d.writeLong(nspace);
            b.transact(LIST_ENTRIES, d, p, 0);
            p.readException();
            int n = p.readInt();
            StringBuilder s = new StringBuilder("ok " + Math.max(n, 0) + ":");
            for (int i = 0; i < n; i++) {   // KeyDescriptor: size, domain, nspace, alias, blob
                if (p.readInt() == 0) continue;
                int start = p.dataPosition(), size = p.readInt();
                p.readInt(); p.readLong();   // domain, nspace
                s.append(' ').append(p.readString());
                p.setDataPosition(start + size);
            }
            return s.toString();
        } catch (Exception e) {   // keystore2's ResponseCode as a ServiceSpecificException: "... (code N)"
            java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\(code (-?[0-9]+)\\)").matcher(String.valueOf(e));
            return m.find() ? "error " + m.group(1) : "error " + e;
        }
        finally { d.recycle(); p.recycle(); }
    }
}
