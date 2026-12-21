package ahl;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Message;
import android.os.Messenger;
import android.os.ParcelFileDescriptor;
import android.os.UserHandle;
import android.util.AtomicFile;
import com.android.internal.widget.ILockSettings;
import com.android.internal.widget.LockPatternUtils;
import com.android.internal.widget.LockscreenCredential;
import com.android.internal.widget.VerifyCredentialResponse;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

/**
 * The desktop is the key of Android's screen lock (owner's decision of 21.12.2026): no PIN of Android, no login of its own,
 * and still keys bound to the lock and passkeys. The screen lock of user 0 is a long random password that nobody types: the
 * HMAC-SHA256 of a random salt of the world (/data/system/ahl_desktop_key) under the secret the desktop's keyring keeps for
 * AHL, which xdg-desktop-portal's Secret portal hands out (RetrieveSecret; KDE: ksecretd, GNOME: gnome-keyring; no Flatpak
 * permission). Set once, when user 0 has no screen lock at a world's start (LockSettingsService.setLockCredential).
 *  - the world's start: the secret fetched without a prompt of Android, the credential verified (LockSettingsService: CE
 *    unlocked, keystore's keys, gatekeeper's token for keys with a time of validity);
 *  - the desktop locked (logind's LockedHint, the screen saver, the machine's sleep: DesktopIdle): Android's display sleeps and
 *    its keyguard locks (DesktopKeyguard); nothing is verified while it is so; the desktop unlocked: verified again, the
 *    keyguard told (TELL_UNLOCKED, through the broker's binding of it: DESKTOP_KEY, its Messenger; a binding, as a started
 *    service of an app in the background is not allowed);
 *  - the keyguard asks before it would show Android's prompt (ASK_UNLOCK, a start of an app while locked), BiometricPrompt's
 *    view of the device credential asks for gatekeeper's token of an operation (ASK_CONFIRM, after the user's fingerprint):
 *    through the Messenger the keyguard and the dialog get from here, answered only to AhlDesktopFiles' uid.
 * The lock is always the desktop's key (owner's decision of 21.12.2026, R65: Settings has no screen lock page, its overlay
 * config_show_unlock_set_or_change). A world whose user set a lock of its own before (no salt file, or LockSettingsService's
 * protector changed since) keeps Android's behaviour: its prompt (changing it needs its credential).
 * Confirming a use without the desktop's fingerprint reader (BiometricPrompt's device credential): polkit asks the desktop
 * user's own password (its agent, action ACTION: auth_self each time; the action file on the host, ahl --setup-auth).
 * A recovery code (24 characters of Crockford's base32: 120 bits), made with the desktop's key: the credential encrypted under
 * a key of the code (PBKDF2) in the world's data, the code itself under a key of the keyring's secret (shown in AHL Settings
 * only with it). A world whose keyring lost the secret (none, or another one: CHECK differs) asks for the code
 * (AhlDesktopFiles' DesktopKeyguardRecovery, ASK_RECOVER); with it the user unlocks, and with the keyring's new secret the
 * lock becomes a new desktop's key (the same code).
 */
final class DesktopKey {
    static final ComponentName KEYGUARD = new ComponentName(AppConfig.DESKTOP_FILES, AppConfig.DESKTOP_FILES + ".DesktopKeyguard");
    static final String ACTION_KEY = AppConfig.DESKTOP_FILES + ".action.DESKTOP_KEY";   // the keyguard's binding of the broker
    static final int ASK_UNLOCK = 1, ASK_CONFIRM = 2, ASK_RECOVER = 3, ASK_CANCEL = 4;   // from the keyguard, the dialog, the recovery window
    static final int TELL_KEY = 1, TELL_UNLOCKED = 2, TELL_OWN = 3;   // to the keyguard (its Messenger of the binding; the first says whether the lock is the desktop's key)
    // an answer's arg2: 1 the user's own lock (Android's prompt), 2 the code is needed (recovery), 3 no password of the desktop
    // here (polkit without AHL's action), 4 the desktop's password not confirmed
    static final int OWN = 1, RECOVER = 2, NO_PASSWORD = 3, NOT_CONFIRMED = 4;
    static final String POLKIT = "org.freedesktop.PolicyKit1", ACTION = "io.github.jimbambuli.ahl.confirm-credential";
    static final String SECRET = "org.freedesktop.portal.Secret";
    private static final int USER = UserHandle.USER_SYSTEM;
    private static final long WAIT_S = 30;   // an answer waits this long for the keyring (it may ask the user to open it)

    private static DesktopKey instance;
    private final Context ctx;
    private final LockPatternUtils lpu;
    private final AtomicFile file = new AtomicFile(new File(android.os.Environment.getDataSystemDirectory(), "ahl_desktop_key"));
    private final AtomicFile recovery = new AtomicFile(new File(android.os.Environment.getDataSystemDirectory(), "ahl_desktop_key_recovery"));
    private static final String CODE_CHARS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";   // Crockford's base32
    private static final int KDF_ROUNDS = 200000;
    private volatile boolean recover;   // the keyring has not the key's secret (none, or another): the code is needed
    private final java.util.Map<Long, Dbus> checks = new java.util.concurrent.ConcurrentHashMap<>();   // polkit's checks waiting, by request
    private final CompletableFuture<byte[]> secret = new CompletableFuture<>();
    private final Handler handler;
    private final Messenger messenger;
    private Messenger keyguard;   // the keyguard's (the binding), on handler
    private static volatile boolean locked;   // the desktop's lock, its screen saver or the machine's sleep (DesktopIdle's last)

    private DesktopKey(Context ctx) {
        this.ctx = ctx;
        lpu = new LockPatternUtils(ctx);
        HandlerThread t = new HandlerThread("desktop key");
        t.start();
        handler = new Handler(t.getLooper(), this::asked);
        messenger = new Messenger(handler);
    }

    static void start(Context ctx) {
        DesktopKey k = new DesktopKey(ctx);
        synchronized (DesktopKey.class) { instance = k; }
        k.handler.post(k::bindKeyguard);   // before the secret: the keyguard's asks wait for it
        k.handler.post(k::fetch);
    }

    /** the Messenger for BiometricPrompt's dialog, while user's lock is the desktop's key; else null */
    static Messenger forPrompt(int user) {
        DesktopKey k;
        synchronized (DesktopKey.class) { k = instance; }
        return k != null && user == USER && k.active() ? k.messenger : null;
    }

    /** DesktopIdle's state: locked (the desktop's lock, screen saver or sleep); awake: Android's display woke now */
    static void desktop(boolean locked, boolean awake) {
        DesktopKey.locked = locked;
        DesktopKey k;
        synchronized (DesktopKey.class) { k = instance; }
        if (k != null && awake && !locked) k.handler.post(() -> { if (k.active()) k.unlock("the desktop is unlocked"); });
    }

    private boolean active() {
        String[] s = salt();
        return s != null && lpu.isSecure(USER) && Long.parseLong(s[1]) == protector();
    }

    /** the salt file: "SALT PROTECTOR [CHECK]" (hex; LockSettingsService's LSKF protector when it was set; CHECK: the
     *  keyring's secret's mark, check()); null without one */
    private String[] salt() {
        try {
            String[] f = new String(file.readFully(), StandardCharsets.UTF_8).trim().split(" ");
            if (f.length < 2 || f.length > 3) return null;
            Long.parseLong(f[1]);
            return f;
        } catch (IOException | NumberFormatException e) { return null; }
    }

    /** the desktop's state for AHL Settings (AppConfig "desktopkey"): state desktop (the lock is the desktop's key), recover
     *  (its code needed), own (the user's own lock), none (no lock yet), waiting (no answer of the keyring yet); code: the
     *  recovery code, only while the desktop is unlocked and its keyring has the key's secret */
    static Bundle state() {
        DesktopKey k;
        synchronized (DesktopKey.class) { k = instance; }
        Bundle b = new Bundle();
        if (k == null) return b;
        CompletableFuture<Bundle> r = new CompletableFuture<>();
        k.handler.post(() -> {
            Bundle o = new Bundle();
            boolean active = k.active();
            o.putString("state", k.recover ? "recover" : active ? "desktop" : k.lpu.isSecure(USER) ? "own" : !k.secret.isDone() ? "waiting" : "none");
            String[] s = k.salt();
            if (active && !k.recover && !locked && k.secret.isDone() && !k.secret.isCompletedExceptionally()) {
                String c = k.code(s[0]);
                if (c != null) o.putString("code", c);
            }
            r.complete(o);
        });
        try { return r.get(10, TimeUnit.SECONDS); } catch (Exception e) { return b; }
    }

    private long protector() {
        try {
            ILockSettings ls = ILockSettings.Stub.asInterface(android.os.ServiceManager.getService("lock_settings"));
            return ls.getLong(LockPatternUtils.CURRENT_LSKF_BASED_PROTECTOR_ID_KEY, 0, USER);
        } catch (android.os.RemoteException e) { return 0; }
    }

    private LockscreenCredential credential(String salt) throws java.security.GeneralSecurityException {
        return LockscreenCredential.createPassword(com.android.internal.util.HexDump.toHexString(hmac("AHL screen lock " + salt)));
    }

    /** HMAC-SHA256 of text under the keyring's secret */
    private byte[] hmac(String text) throws java.security.GeneralSecurityException {
        javax.crypto.Mac mac = javax.crypto.Mac.getInstance("HmacSHA256");
        mac.init(new javax.crypto.spec.SecretKeySpec(secret.getNow(null), "HmacSHA256"));
        return mac.doFinal(text.getBytes(StandardCharsets.UTF_8));
    }

    /** the mark of the keyring's secret in the salt file: whether it is the key's, without a failed attempt at gatekeeper */
    private String check(String salt) throws java.security.GeneralSecurityException {
        return com.android.internal.util.HexDump.toHexString(java.util.Arrays.copyOf(hmac("AHL key check " + salt), 16));
    }

    // ---- the recovery code: the file "v1 KDFSALT ROUNDS IV CREDENTIAL IV2 CODE" (hex): the credential AES-GCM under PBKDF2 of
    // the code, the code AES-GCM under the HMAC of the keyring's secret

    static String newCode() {
        java.security.SecureRandom r = new java.security.SecureRandom();
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < 24; i++) { if (i > 0 && i % 4 == 0) b.append('-'); b.append(CODE_CHARS.charAt(r.nextInt(32))); }
        return b.toString();
    }

    /** the code as typed: its 24 characters (case, spaces and dashes ignored; O as 0, I and L as 1: Crockford's); null if not one */
    static String normalize(String typed) {
        StringBuilder b = new StringBuilder();
        for (char c : typed.toUpperCase(java.util.Locale.ROOT).toCharArray()) {
            if (c == '-' || Character.isWhitespace(c)) continue;
            if (c == 'O') c = '0'; else if (c == 'I' || c == 'L') c = '1';
            if (CODE_CHARS.indexOf(c) < 0) return null;
            b.append(c);
        }
        return b.length() == 24 ? b.toString() : null;
    }

    private static byte[] gcm(int mode, byte[] key, byte[] iv, byte[] in) throws java.security.GeneralSecurityException {
        javax.crypto.Cipher c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
        c.init(mode, new javax.crypto.spec.SecretKeySpec(key, "AES"), new javax.crypto.spec.GCMParameterSpec(128, iv));
        c.updateAAD("AHL recovery".getBytes(StandardCharsets.UTF_8));
        return c.doFinal(in);
    }

    private static byte[] codeKey(String code, byte[] salt, int rounds) throws java.security.GeneralSecurityException {
        javax.crypto.SecretKeyFactory f = javax.crypto.SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256");
        return f.generateSecret(new javax.crypto.spec.PBEKeySpec(normalize(code).toCharArray(), salt, rounds, 256)).getEncoded();
    }

    private static byte[] random(int n) { byte[] b = new byte[n]; new java.security.SecureRandom().nextBytes(b); return b; }
    private static String hex(byte[] b) { return com.android.internal.util.HexDump.toHexString(b); }
    private static byte[] unhex(String s) { return com.android.internal.util.HexDump.hexStringToByteArray(s); }

    /** the recovery file for code and the key of salt (the keyring's secret there) */
    private void writeRecovery(String code, String salt) throws java.security.GeneralSecurityException, IOException {
        byte[] ks = random(16), iv = random(12), iv2 = random(12);
        byte[] cred = gcm(javax.crypto.Cipher.ENCRYPT_MODE, codeKey(code, ks, KDF_ROUNDS), iv,
                hex(hmac("AHL screen lock " + salt)).getBytes(StandardCharsets.UTF_8));
        byte[] c = gcm(javax.crypto.Cipher.ENCRYPT_MODE, hmac("AHL recovery code " + salt), iv2, code.getBytes(StandardCharsets.UTF_8));
        write(recovery, "v1 " + hex(ks) + " " + KDF_ROUNDS + " " + hex(iv) + " " + hex(cred) + " " + hex(iv2) + " " + hex(c));
    }

    private String[] recoveryFile() {
        try { String[] f = new String(recovery.readFully(), StandardCharsets.UTF_8).trim().split(" "); return f.length == 7 && f[0].equals("v1") ? f : null; }
        catch (IOException e) { return null; }
    }

    /** the code, under the keyring's secret (on handler); null without */
    private String code(String salt) {
        String[] f = recoveryFile();
        if (f == null) return null;
        try { return new String(gcm(javax.crypto.Cipher.DECRYPT_MODE, hmac("AHL recovery code " + salt), unhex(f[5]), unhex(f[6])), StandardCharsets.UTF_8); }
        catch (java.security.GeneralSecurityException | RuntimeException e) { return null; }
    }

    /** the credential the code opens; null for a wrong code (off handler: PBKDF2 takes a while) */
    private LockscreenCredential opened(String code) {
        String[] f = recoveryFile();
        if (f == null || normalize(code) == null) return null;
        try {
            byte[] cred = gcm(javax.crypto.Cipher.DECRYPT_MODE, codeKey(code, unhex(f[1]), Integer.parseInt(f[2])), unhex(f[3]), unhex(f[4]));
            return LockscreenCredential.createPassword(new String(cred, StandardCharsets.UTF_8));
        } catch (java.security.GeneralSecurityException | RuntimeException e) { return null; }
    }

    /** the keyring's secret is the key's (on handler; for a salt file without its mark: verified once, the mark then written) */
    private boolean secretMatches(String[] s) throws java.security.GeneralSecurityException, IOException {
        if (s.length == 3) return s[2].equals(check(s[0]));
        try (LockscreenCredential c = credential(s[0])) {
            if (!lpu.verifyCredential(c, USER, 0).isMatched()) return false;
        }
        write(file, s[0] + " " + s[1] + " " + check(s[0]));
        return true;
    }

    /** the keyring's secret for AHL (the Secret portal: written to a pipe, then the request's Response) */
    private void fetch() {
        Dbus bus;
        try { bus = Dbus.session(); }
        catch (Dbus.Error e) { D.log("broker: desktop key: no session bus: " + e.getMessage()); secret.completeExceptionally(e); return; }
        try {
            ParcelFileDescriptor[] p = ParcelFileDescriptor.createPipe();
            try {
                Portal.request(bus, SECRET, "RetrieveSecret", "ha{sv}", new Object[] {p[1].getFd()}, (response, results) -> {
                    byte[] s = response == 0 ? read(p[0]) : null;
                    try { p[0].close(); } catch (IOException e) { /* closed */ }
                    handler.post(bus::close);   // (not on the bus' own thread)
                    if (s == null || s.length == 0) {
                        D.warn("broker: desktop key: the desktop's keyring gave no secret (response " + response + ")");
                        secret.completeExceptionally(new IOException("no secret"));
                        handler.post(this::noSecret);
                    } else handler.post(() -> { secret.complete(s); arrived(); });
                });
            } finally { p[1].close(); }   // the portal has its copy
        } catch (Dbus.Error | IOException | RuntimeException e) {
            D.log("broker: desktop key: no Secret portal of the desktop: " + e.getMessage());
            secret.completeExceptionally(e);
            bus.close();
            handler.post(this::noSecret);
        }
    }

    /** what the portal wrote (before its Response): up to the end, or what is there when nothing more comes within 2 s (a
     *  copy of the pipe's other end may live on elsewhere); never blocks the bus' thread longer */
    private static byte[] read(ParcelFileDescriptor r) {
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        try {
            android.system.StructPollfd pf = new android.system.StructPollfd();
            pf.fd = r.getFileDescriptor();
            pf.events = (short) android.system.OsConstants.POLLIN;
            byte[] b = new byte[256];
            while (out.size() < 64 * 1024 && android.system.Os.poll(new android.system.StructPollfd[] {pf}, 2000) > 0) {
                int n = android.system.Os.read(pf.fd, b, 0, b.length);
                if (n <= 0) break;
                out.write(b, 0, n);
            }
        } catch (android.system.ErrnoException | java.io.InterruptedIOException e) { /* what came */ }
        return out.toByteArray();
    }

    /** no secret of the keyring (on handler): a world with the desktop's key needs its code */
    private void noSecret() {
        if (!active()) return;
        if (recoveryFile() == null) { D.log("broker: desktop key: no secret and no recovery code: the world stays locked"); return; }
        recover = true;
        D.log("broker: desktop key: the keyring has no secret: the recovery code unlocks");
    }

    /** the secret is there (on handler): the lock set once, or the user unlocked with it */
    private void arrived() {
        String[] s = salt();
        boolean secure = lpu.isSecure(USER);
        try {
            if (!secure) {
                String salt = hex(random(32)), code = newCode();
                LockscreenCredential c = credential(salt);
                if (!lpu.setLockCredential(c, LockscreenCredential.createNone(), USER)) { D.warn("broker: desktop key: LockSettingsService did not set it"); return; }
                write(file, salt + " " + protector() + " " + check(salt));
                writeRecovery(code, salt);
                D.log("broker: desktop key: the screen lock of user 0 is the desktop's key now, with a recovery code");
                tellKeyguard(TELL_KEY);
                if (!ctx.getSystemService(android.os.UserManager.class).isUserUnlocked(UserHandle.of(USER))) unlock("the world's start");
                return;
            }
            if (s == null) { D.log("broker: desktop key: the user's own screen lock: Android's prompt"); return; }
            if (Long.parseLong(s[1]) != protector()) {   // the user chose another lock (before R65, or the shell's lock_settings)
                file.delete();
                recovery.delete();
                D.log("broker: desktop key: the user's own screen lock since: Android's prompt");
                return;
            }
            if (!secretMatches(s)) {
                if (recoveryFile() == null) { D.warn("broker: desktop key: the keyring's secret is not the key's, no recovery code: the world stays locked"); return; }
                recover = true;
                D.log("broker: desktop key: the keyring's secret is not the key's: the recovery code unlocks");
                return;
            }
            if (recoveryFile() == null) {   // a world of the desktop's key before its code (R63)
                writeRecovery(newCode(), s[0]);
                D.log("broker: desktop key: a recovery code made");
            }
            unlock("the world's start");
        } catch (java.security.GeneralSecurityException | NumberFormatException | IOException e) {
            D.warn("broker: desktop key: " + e);
        }
    }

    private static void write(AtomicFile f, String s) throws IOException {
        FileOutputStream o = f.startWrite();
        try { o.write(s.getBytes(StandardCharsets.UTF_8)); f.finishWrite(o); }
        catch (IOException e) { f.failWrite(o); throw e; }
    }

    /** the credential verified (on handler): LockSettingsService unlocks the user (CE, keystore, gatekeeper's token); the keyguard told */
    private boolean unlock(String why) {
        String[] s = salt();
        if (locked || recover || s == null || !secret.isDone() || secret.isCompletedExceptionally()) return false;
        try (LockscreenCredential c = credential(s[0])) {
            VerifyCredentialResponse r = lpu.verifyCredential(c, USER, 0);
            if (!r.isMatched()) { D.warn("broker: desktop key: " + why + ": the desktop's key does not match the screen lock"); return false; }
        } catch (java.security.GeneralSecurityException e) { D.warn("broker: desktop key: " + e); return false; }
        lpu.userPresent(USER);
        D.log("broker: desktop key: " + why + ": Android unlocked with the desktop's key");
        tellKeyguard(TELL_UNLOCKED);
        return true;
    }

    /** the keyguard's Messenger for the broker (DesktopKeyguard.onBind of DESKTOP_KEY); bound again when its process came back */
    private void bindKeyguard() {
        android.content.ServiceConnection c = new android.content.ServiceConnection() {
            @Override public void onServiceConnected(ComponentName n, android.os.IBinder b) {
                handler.post(() -> { keyguard = new Messenger(b); tellKeyguard(active() ? TELL_KEY : TELL_OWN); });
            }
            @Override public void onServiceDisconnected(ComponentName n) { handler.post(() -> keyguard = null); }
        };
        if (!ctx.bindServiceAsUser(new Intent(ACTION_KEY).setComponent(KEYGUARD), c, Context.BIND_AUTO_CREATE, UserHandle.of(USER)))
            D.warn("broker: desktop key: no keyguard to bind");
    }

    /** to the keyguard (on handler): TELL_KEY (this Messenger: the lock is the desktop's key), TELL_UNLOCKED; dropped
     *  while it is not bound (it asks when it is) */
    private void tellKeyguard(int what) {
        if (keyguard == null) return;
        Message m = Message.obtain(null, what);
        m.replyTo = messenger;
        try { keyguard.send(m); }
        catch (android.os.RemoteException e) { D.warn("broker: desktop key: the keyguard: " + e); }
    }

    /** the secret, waited for (WAIT_S at most) on handler's thread's caller; false without */
    private boolean waitSecret() {
        try { secret.get(WAIT_S, TimeUnit.SECONDS); return true; }
        catch (Exception e) { return false; }
    }

    /** the keyguard's and the dialog's asks (on handler): only from AhlDesktopFiles; the answer to replyTo (arg1 1: done) */
    private boolean asked(Message m) {
        int uid;
        try { uid = ctx.getPackageManager().getPackageUidAsUser(AppConfig.DESKTOP_FILES, USER); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return true; }
        if (m.sendingUid != uid || m.replyTo == null) { D.warn("broker: desktop key: ask " + m.what + " of uid " + m.sendingUid + " refused"); return true; }
        Messenger to = m.replyTo;
        Bundle in = new Bundle(m.getData());   // (the message is recycled when this returns)
        int what = m.what;
        if (what == ASK_CANCEL) { cancelCheck(in.getLong("requestId")); return true; }
        new Thread(() -> {   // (waiting for the secret off the handler, which completes it; polkit's agent and PBKDF2 take a while)
            boolean have = waitSecret();
            int asked = what == ASK_CONFIRM && in.getBoolean("password") && have && !locked && !recover && active() ? polkit(in.getLong("requestId")) : 0;
            LockscreenCredential opened = what == ASK_RECOVER ? opened(in.getString("code", "")) : null;
            CompletableFuture<Message> done = new CompletableFuture<>();
            handler.post(() -> done.complete(what == ASK_RECOVER ? recovered(what, in, opened) : answer(what, in, have, asked)));
            try { to.send(done.join()); } catch (android.os.RemoteException e) { /* gone */ }
        }, "desktop key ask").start();
        return true;
    }

    /** polkit's check of the desktop user's own password for ACTION (its agent asks; each time: auth_self): 0 confirmed,
     *  NOT_CONFIRMED, NO_PASSWORD (no polkit, or AHL's action not on the host: ahl --setup-auth) */
    private int polkit(long request) {
        Dbus bus;
        try { bus = Dbus.system(); }
        catch (Dbus.Error e) { D.log("broker: desktop key: no system bus for polkit: " + e.getMessage()); return NO_PASSWORD; }
        checks.put(request, bus);
        try {
            java.util.Map<String, Object> name = new java.util.HashMap<>();
            name.put("name", new Dbus.Var("s", bus.uniqueName()));
            Object[] r = bus.callLong(POLKIT, "/org/freedesktop/PolicyKit1/Authority", POLKIT + ".Authority", "CheckAuthorization",
                    "(sa{sv})sa{ss}us", new Object[] {"system-bus-name", name}, ACTION, new java.util.HashMap<String, String>(), 1 /* AllowUserInteraction */,
                    "ahl" + request);
            Object[] result = (Object[]) r[0];
            boolean ok = Boolean.TRUE.equals(result[0]);
            D.log("broker: desktop key: polkit: the desktop's password " + (ok ? "confirmed" : "not confirmed") + " for request " + request);
            return ok ? 0 : NOT_CONFIRMED;
        } catch (Dbus.Error e) {
            if (e.name.equals("org.freedesktop.PolicyKit1.Error.Cancelled")) { D.log("broker: desktop key: polkit: cancelled for request " + request); return NOT_CONFIRMED; }
            D.log("broker: desktop key: polkit: no password of the desktop here (" + e.getMessage() + "): ahl --setup-auth");
            return NO_PASSWORD;
        } catch (RuntimeException e) {
            D.warn("broker: desktop key: polkit: " + e);
            return NO_PASSWORD;
        } finally {
            checks.remove(request);
            bus.close();
        }
    }

    /** the dialog ended while polkit's agent asks: the check cancelled (its agent's dialog goes) */
    private void cancelCheck(long request) {
        Dbus bus = checks.get(request);
        if (bus == null) return;
        new Thread(() -> {
            try { bus.call(POLKIT, "/org/freedesktop/PolicyKit1/Authority", POLKIT + ".Authority", "CancelCheckAuthorization", "s", "ahl" + request); }
            catch (Dbus.Error | RuntimeException e) { D.log("broker: desktop key: polkit: cancel: " + e.getMessage()); }
        }, "desktop key cancel").start();
    }

    /** the recovery window's code (on handler): the old credential verified (the user unlocked); with the keyring's secret the
     *  lock becomes a new desktop's key (the same code); arg1 1 unlocked */
    private Message recovered(int what, Bundle in, LockscreenCredential old) {
        Message r = Message.obtain(null, what);
        if (!recover || old == null) {
            D.log("broker: desktop key: recovery: " + (!recover ? "not needed" : "a wrong code"));
            return r;
        }
        try (LockscreenCredential c = old) {
            if (!lpu.verifyCredential(c, USER, 0).isMatched()) { D.warn("broker: desktop key: recovery: the code's credential does not match the screen lock"); return r; }
            lpu.userPresent(USER);
            recover = false;
            r.arg1 = 1;
            D.log("broker: desktop key: recovery: Android unlocked with the recovery code");
            if (secret.isDone() && !secret.isCompletedExceptionally()) {
                String salt = hex(random(32)), code = normalize(in.getString("code"));
                StringBuilder b = new StringBuilder();
                for (int i = 0; i < 24; i += 4) b.append(i > 0 ? "-" : "").append(code, i, i + 4);
                LockscreenCredential n = credential(salt);
                if (lpu.setLockCredential(n, c, USER)) {
                    write(file, salt + " " + protector() + " " + check(salt));
                    writeRecovery(b.toString(), salt);
                    D.log("broker: desktop key: recovery: the screen lock is a new desktop's key now (the same recovery code)");
                } else D.warn("broker: desktop key: recovery: LockSettingsService did not set the new key");
            } else {
                recover = true;   // no keyring: the old key stays, the code is asked again after the desktop's lock
                D.log("broker: desktop key: recovery: no keyring's secret: the key stays until the keyring is back");
            }
        } catch (java.security.GeneralSecurityException | IOException e) { D.warn("broker: desktop key: recovery: " + e); }
        tellKeyguard(TELL_UNLOCKED);
        return r;
    }

    private Message answer(int what, Bundle in, boolean have, int asked) {
        Message r = Message.obtain(null, what);
        r.getData().putLong("requestId", in.getLong("requestId"));
        if (!active()) r.arg2 = OWN;   // the user's own screen lock (or none): Android's prompt
        else if (recover && what == ASK_UNLOCK && !locked) { r.arg2 = RECOVER; return r; }
        if (!have || locked || !active() || recover) {
            D.log("broker: desktop key: ask " + what + " not answered: " + (recover ? "the recovery code is needed" : !have ? "no secret" : locked ? "the desktop is locked" : "not the screen lock"));
            return r;
        }
        if (asked != 0) { r.arg2 = asked; return r; }   // the desktop's password: not confirmed, or none here
        if (what == ASK_UNLOCK) { r.arg1 = unlock("the keyguard asked") ? 1 : 0; return r; }
        // ASK_CONFIRM: gatekeeper's token for the operation, as CredentialInteractor (LockSettingsService's handle, then its token)
        int user = in.getInt("userId");
        try (LockscreenCredential c = credential(salt()[0])) {
            VerifyCredentialResponse v = lpu.verifyCredential(c, user, LockPatternUtils.VERIFY_FLAG_REQUEST_GK_PW_HANDLE);
            if (!v.isMatched()) { D.warn("broker: desktop key: confirm: the desktop's key does not match the screen lock"); return r; }
            long handle = v.getGatekeeperPasswordHandle();
            byte[] hat = lpu.verifyGatekeeperPasswordHandle(handle, in.getLong("operationId"), user).getGatekeeperHAT();
            lpu.removeGatekeeperPasswordHandle(handle);
            if (hat == null) return r;
            r.arg1 = 1;
            r.getData().putByteArray("hat", hat);
            D.log("broker: desktop key: the device credential confirmed for request " + in.getLong("requestId"));
        } catch (java.security.GeneralSecurityException e) { D.warn("broker: desktop key: " + e); }
        return r;
    }
}
