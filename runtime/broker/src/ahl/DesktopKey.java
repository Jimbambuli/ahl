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

/** The desktop is the key of Android's screen lock: no PIN of Android, no login of its own, and still keys bound to the lock and passkeys. User 0's screen lock is a long random password nobody types, the HMAC-SHA256 of a random salt of the world under the desktop keyring's secret (Secret portal); with a recovery code as fallback. */
final class DesktopKey {
    static final ComponentName KEYGUARD = new ComponentName(AppConfig.DESKTOP_FILES, AppConfig.DESKTOP_FILES + ".DesktopKeyguard");
    static final String ACTION_KEY = AppConfig.DESKTOP_FILES + ".action.DESKTOP_KEY";
    static final int ASK_UNLOCK = 1, ASK_CONFIRM = 2, ASK_RECOVER = 3, ASK_CANCEL = 4;
    static final int TELL_KEY = 1, TELL_UNLOCKED = 2, TELL_OWN = 3;
    static final int SLEPT = 1;   // arg1 of what it is told as it comes back: the display went to sleep and woke without it
    // an answer's arg2: 1 the user's own lock (Android's prompt), 2 the code is needed (recovery), 3 no desktop password here (polkit without AHL's action), 4 the desktop's password not confirmed
    static final int OWN = 1, RECOVER = 2, NO_PASSWORD = 3, NOT_CONFIRMED = 4;
    static final String POLKIT = "org.freedesktop.PolicyKit1", ACTION = "io.github.jimbambuli.ahl.confirm-credential";
    static final String SECRET = "org.freedesktop.portal.Secret";
    private static final int USER = UserHandle.USER_SYSTEM;
    private static final long WAIT_S = 30;

    private static DesktopKey instance;
    private final Context ctx;
    private final LockPatternUtils lpu;
    private final AtomicFile file = new AtomicFile(new File(android.os.Environment.getDataSystemDirectory(), "ahl_desktop_key"));
    private final AtomicFile recovery = new AtomicFile(new File(android.os.Environment.getDataSystemDirectory(), "ahl_desktop_key_recovery"));
    // written before the lock is set, gone once the two above tell of it: "SALT CHECK", then the recovery file's line
    private final AtomicFile next = new AtomicFile(new File(android.os.Environment.getDataSystemDirectory(), "ahl_desktop_key_next"));
    private static final String CODE_CHARS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    private static final int KDF_ROUNDS = 200000;
    private volatile boolean recover;
    private final java.util.Map<Long, Dbus> checks = new java.util.concurrent.ConcurrentHashMap<>();
    private final CompletableFuture<byte[]> secret = new CompletableFuture<>();
    private final Handler handler;
    private final Messenger messenger;
    private Messenger keyguard;
    private long keyguardGone = Long.MAX_VALUE;   // when its process last ended (uptime)
    private static volatile boolean locked;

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
        k.handler.post(k::bindKeyguard);
        k.handler.post(k::fetch);
    }

    static Messenger forPrompt(int user) {
        DesktopKey k;
        synchronized (DesktopKey.class) { k = instance; }
        return k != null && user == USER && k.active() ? k.messenger : null;
    }

    static void desktop(boolean locked, boolean awake) {
        boolean locks = locked && !DesktopKey.locked;
        DesktopKey.locked = locked;
        DesktopKey k;
        synchronized (DesktopKey.class) { k = instance; }
        if (k != null && locks && !k.lpu.isSecure(USER)) DesktopScreenCast.locked();   // no keyguard of Android then, which ends it on a device
        if (k != null && awake && !locked) k.handler.post(() -> { if (k.active()) k.unlock("the desktop is unlocked"); });
    }

    private static final long UNLOCK_MS = 1_000, GONE_MS = 500;

    /** The desktop is unlocked and Android's display about to wake: Android's lock goes first, so that the apps behind it, stopped in its sleep, go on in an unlocked Android as on a
     *  device. Not with a lock of the user's own or a lost key: their prompt needs the display. Waits UNLOCK_MS at most. */
    static void beforeWake() {
        locked = false;
        final DesktopKey k;
        synchronized (DesktopKey.class) { k = instance; }
        if (k == null) return;
        java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);
        k.handler.post(() -> { if (k.active() && k.unlock("the desktop is unlocked")) k.awaitGone(); done.countDown(); });
        try { if (!done.await(UNLOCK_MS, TimeUnit.MILLISECONDS)) D.warn("broker: desktop key: Android's display wakes locked: not verified within " + UNLOCK_MS + " ms"); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    /** the keyguard has told WindowManager that it is gone (its process may be ending: then it is told once it is back) */
    private void awaitGone() {
        android.app.KeyguardManager m = ctx.getSystemService(android.app.KeyguardManager.class);
        for (long end = android.os.SystemClock.uptimeMillis() + GONE_MS; keyguard != null && m.isKeyguardLocked() && android.os.SystemClock.uptimeMillis() < end; ) android.os.SystemClock.sleep(2);
    }

    private boolean active() {
        String[] s = salt();
        return s != null && lpu.isSecure(USER) && Long.parseLong(s[1]) == protector();
    }

    /** the salt file: "SALT PROTECTOR [CHECK]" (hex; LockSettingsService's LSKF protector; CHECK: the keyring secret's mark); null without one */
    private String[] salt() {
        try {
            String[] f = new String(file.readFully(), StandardCharsets.UTF_8).trim().split(" ");
            if (f.length < 2 || f.length > 3) return null;
            Long.parseLong(f[1]);
            return f;
        } catch (IOException | NumberFormatException e) { return null; }
    }

    /** the state for AHL Settings: desktop (lock is the desktop's key), recover (code needed), own (user's own lock), none, waiting (keyring has not answered); code: the recovery code, only while unlocked and the keyring has the key */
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

    private byte[] hmac(String text) throws java.security.GeneralSecurityException {
        javax.crypto.Mac mac = javax.crypto.Mac.getInstance("HmacSHA256");
        mac.init(new javax.crypto.spec.SecretKeySpec(secret.getNow(null), "HmacSHA256"));
        return mac.doFinal(text.getBytes(StandardCharsets.UTF_8));
    }

    /** the mark of the keyring's secret in the salt file: tells whether it is the key's without a failed attempt at gatekeeper */
    private String check(String salt) throws java.security.GeneralSecurityException {
        return com.android.internal.util.HexDump.toHexString(java.util.Arrays.copyOf(hmac("AHL key check " + salt), 16));
    }


    static String newCode() {
        java.security.SecureRandom r = new java.security.SecureRandom();
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < 24; i++) { if (i > 0 && i % 4 == 0) b.append('-'); b.append(CODE_CHARS.charAt(r.nextInt(32))); }
        return b.toString();
    }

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

    private String recoveryLine(String code, String salt) throws java.security.GeneralSecurityException {
        byte[] ks = random(16), iv = random(12), iv2 = random(12);
        byte[] cred = gcm(javax.crypto.Cipher.ENCRYPT_MODE, codeKey(code, ks, KDF_ROUNDS), iv,
                hex(hmac("AHL screen lock " + salt)).getBytes(StandardCharsets.UTF_8));
        byte[] c = gcm(javax.crypto.Cipher.ENCRYPT_MODE, hmac("AHL recovery code " + salt), iv2, code.getBytes(StandardCharsets.UTF_8));
        return "v1 " + hex(ks) + " " + KDF_ROUNDS + " " + hex(iv) + " " + hex(cred) + " " + hex(iv2) + " " + hex(c);
    }

    /** Sets a new desktop key as the screen lock. An end at any point leaves what the next start needs (settle). */
    private boolean set(LockscreenCredential old, String code) throws java.security.GeneralSecurityException, IOException {
        String salt = hex(random(32));
        write(next, salt + " " + check(salt) + "\n" + recoveryLine(code, salt));
        try (LockscreenCredential c = credential(salt)) {
            if (!lpu.setLockCredential(c, old, USER)) { next.delete(); return false; }
        }
        keep();
        return true;
    }
    /** next is the screen lock: the files tell so */
    private void keep() throws IOException {
        String[] n = nextFile();
        write(recovery, n[2]);
        write(file, n[0] + " " + protector() + " " + n[1]);
        next.delete();
    }
    /** salt, check, recovery line; null without one */
    private String[] nextFile() {
        try { String[] n = new String(next.readFully(), StandardCharsets.UTF_8).trim().split("[ \n]", 3); return n.length == 3 ? n : null; }
        catch (IOException e) { return null; }
    }
    /** What an end while a key was set left. False: not told yet whether the lock is that key; nothing is deleted then */
    private boolean settle(boolean secure) throws java.security.GeneralSecurityException, IOException {
        String[] n = nextFile(), s = salt();
        if (n != null && secure && (s == null || Long.parseLong(s[1]) != protector())) {
            Boolean is = isLock(n[0], n[1]);
            if (is == null) { D.warn("broker: desktop key: not told yet whether the screen lock is the desktop's key"); return false; }
            if (is) { keep(); D.log("broker: desktop key: the screen lock set before the last end is the desktop's key"); return true; }
        }
        next.delete();   // not set, or the files tell of it
        return true;
    }
    /** Whether the desktop's key of this salt is the screen lock; null: another secret than its own, or gatekeeper does not say */
    private Boolean isLock(String salt, String check) throws java.security.GeneralSecurityException {
        if (!check.equals(check(salt))) return null;
        try (LockscreenCredential c = credential(salt)) {
            VerifyCredentialResponse v = lpu.verifyCredential(c, USER, 0);
            return v.isMatched() ? Boolean.TRUE : v.isCredCertainlyIncorrect() ? Boolean.FALSE : null;
        }
    }

    private String[] recoveryFile() {
        try { String[] f = new String(recovery.readFully(), StandardCharsets.UTF_8).trim().split(" "); return f.length == 7 && f[0].equals("v1") ? f : null; }
        catch (IOException e) { return null; }
    }

    private String code(String salt) {
        String[] f = recoveryFile();
        if (f == null) return null;
        try { return new String(gcm(javax.crypto.Cipher.DECRYPT_MODE, hmac("AHL recovery code " + salt), unhex(f[5]), unhex(f[6])), StandardCharsets.UTF_8); }
        catch (java.security.GeneralSecurityException | RuntimeException e) { return null; }
    }

    private LockscreenCredential opened(String code) {
        String[] f = recoveryFile();
        if (f == null || normalize(code) == null) return null;
        try {
            byte[] cred = gcm(javax.crypto.Cipher.DECRYPT_MODE, codeKey(code, unhex(f[1]), Integer.parseInt(f[2])), unhex(f[3]), unhex(f[4]));
            return LockscreenCredential.createPassword(new String(cred, StandardCharsets.UTF_8));
        } catch (java.security.GeneralSecurityException | RuntimeException e) { return null; }
    }

    private boolean secretMatches(String[] s) throws java.security.GeneralSecurityException, IOException {
        if (s.length == 3) return s[2].equals(check(s[0]));
        try (LockscreenCredential c = credential(s[0])) {
            if (!lpu.verifyCredential(c, USER, 0).isMatched()) return false;
        }
        write(file, s[0] + " " + s[1] + " " + check(s[0]));
        return true;
    }

    private void fetch() {
        Dbus bus;
        try { bus = Dbus.session(); }
        catch (Dbus.Error e) { D.log("broker: desktop key: no session bus: " + e.getMessage()); secret.completeExceptionally(e); return; }
        try {
            ParcelFileDescriptor[] p = ParcelFileDescriptor.createPipe();
            try {
                Portal.request(bus, SECRET, "RetrieveSecret", "ha{sv}", new Object[] {p[1].getFd()}, (response, results) -> {
                    byte[] s = response == 0 ? read(p[0]) : null;
                    try { p[0].close(); } catch (IOException e) { }
                    handler.post(bus::close);
                    if (s == null || s.length == 0) {
                        D.warn("broker: desktop key: the desktop's keyring gave no secret (response " + response + ")");
                        secret.completeExceptionally(new IOException("no secret"));
                        handler.post(this::noSecret);
                    } else handler.post(() -> { secret.complete(s); arrived(); });
                });
            } finally { p[1].close(); }
        } catch (Dbus.Error | IOException | RuntimeException e) {
            D.log("broker: desktop key: no Secret portal of the desktop: " + e.getMessage());
            secret.completeExceptionally(e);
            bus.close();
            handler.post(this::noSecret);
        }
    }

    /** what the portal wrote before its Response: up to the end, or what is there when nothing more comes within 2 s (another copy of the pipe's end may live on); never blocks the bus' thread longer */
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
        } catch (android.system.ErrnoException | java.io.InterruptedIOException e) { }
        return out.toByteArray();
    }

    private void noSecret() {
        if (!active()) return;
        if (recoveryFile() == null) { D.log("broker: desktop key: no secret and no recovery code: the world stays locked"); return; }
        recover = true;
        D.log("broker: desktop key: the keyring has no secret: the recovery code unlocks");
    }

    private void arrived() {
        boolean secure = lpu.isSecure(USER);
        try {
            if (!settle(secure)) return;
            String[] s = salt();
            if (!secure) {
                if (!set(LockscreenCredential.createNone(), newCode())) { D.warn("broker: desktop key: LockSettingsService did not set it"); return; }
                D.log("broker: desktop key: the screen lock of user 0 is the desktop's key now, with a recovery code");
                tellKeyguard(TELL_KEY);
                if (!ctx.getSystemService(android.os.UserManager.class).isUserUnlocked(UserHandle.of(USER))) unlock("the world's start");
                return;
            }
            if (s == null) { D.log("broker: desktop key: the user's own screen lock: Android's prompt"); return; }
            if (Long.parseLong(s[1]) != protector()) {
                Boolean is = s.length == 3 ? isLock(s[0], s[2]) : null;
                if (is == null) { D.log("broker: desktop key: another screen lock than the desktop's key was, its files stay: Android's prompt"); return; }
                if (is) { write(file, s[0] + " " + protector() + " " + s[2]); unlock("the world's start"); return; }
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
            if (recoveryFile() == null) {
                write(recovery, recoveryLine(newCode(), s[0]));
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
        // its name too is on the disk before what follows
        java.io.FileDescriptor d = null;
        try { d = android.system.Os.open(f.getBaseFile().getParent(), android.system.OsConstants.O_RDONLY, 0); android.system.Os.fsync(d); }
        catch (android.system.ErrnoException e) { throw new IOException(e); }
        finally { if (d != null) try { android.system.Os.close(d); } catch (android.system.ErrnoException e) { } }
    }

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

    private void bindKeyguard() {
        android.content.ServiceConnection c = new android.content.ServiceConnection() {
            @Override public void onServiceConnected(ComponentName n, android.os.IBinder b) {
                handler.post(() -> { keyguard = new Messenger(b); tellKeyguard(active() ? TELL_KEY : TELL_OWN, wokeSince(keyguardGone) ? SLEPT : 0); });
            }
            @Override public void onServiceDisconnected(ComponentName n) {
                long now = android.os.SystemClock.uptimeMillis();
                handler.post(() -> { keyguard = null; keyguardGone = now; });
            }
        };
        if (!ctx.bindServiceAsUser(new Intent(ACTION_KEY).setComponent(KEYGUARD), c, Context.BIND_AUTO_CREATE, UserHandle.of(USER)))
            D.warn("broker: desktop key: no keyguard to bind");
    }

    private static boolean wokeSince(long uptime) {
        return com.android.server.LocalServices.getService(android.os.PowerManagerInternal.class).getLastWakeup().wakeTime >= uptime;
    }

    private void tellKeyguard(int what) { tellKeyguard(what, 0); }

    private void tellKeyguard(int what, int arg1) {
        if (keyguard == null) return;
        Message m = Message.obtain(null, what, arg1, 0);
        m.replyTo = messenger;
        try { keyguard.send(m); }
        catch (android.os.RemoteException e) { D.warn("broker: desktop key: the keyguard: " + e); }
    }

    private boolean waitSecret() {
        try { secret.get(WAIT_S, TimeUnit.SECONDS); return true; }
        catch (Exception e) { return false; }
    }

    private boolean asked(Message m) {
        int uid;
        try { uid = ctx.getPackageManager().getPackageUidAsUser(AppConfig.DESKTOP_FILES, USER); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return true; }
        if (m.sendingUid != uid || m.replyTo == null) { D.warn("broker: desktop key: ask " + m.what + " of uid " + m.sendingUid + " refused"); return true; }
        Messenger to = m.replyTo;
        Bundle in = new Bundle(m.getData());
        int what = m.what;
        if (what == ASK_CANCEL) { cancelCheck(in.getLong("requestId")); return true; }
        new Thread(() -> {
            boolean have = waitSecret();
            int asked = what == ASK_CONFIRM && in.getBoolean("password") && have && !locked && !recover && active() ? polkit(in.getLong("requestId")) : 0;
            LockscreenCredential opened = what == ASK_RECOVER ? opened(in.getString("code", "")) : null;
            CompletableFuture<Message> done = new CompletableFuture<>();
            handler.post(() -> done.complete(what == ASK_RECOVER ? recovered(what, in, opened) : answer(what, in, have, asked)));
            try { to.send(done.join()); } catch (android.os.RemoteException e) { }
        }, "desktop key ask").start();
        return true;
    }

    /** polkit's check of the desktop user's own password (each time: auth_self): 0 confirmed, NOT_CONFIRMED, NO_PASSWORD (no polkit, or AHL's action missing: ahl --setup-auth) */
    private int polkit(long request) {
        Dbus bus;
        try { bus = Dbus.system(); }
        catch (Dbus.Error e) { D.log("broker: desktop key: no system bus for polkit: " + e.getMessage()); return NO_PASSWORD; }
        checks.put(request, bus);
        try {
            java.util.Map<String, Object> name = new java.util.HashMap<>();
            name.put("name", new Dbus.Var("s", bus.uniqueName()));
            Object[] r = bus.callLong(POLKIT, "/org/freedesktop/PolicyKit1/Authority", POLKIT + ".Authority", "CheckAuthorization",
                    "(sa{sv})sa{ss}us", new Object[] {"system-bus-name", name}, ACTION, new java.util.HashMap<String, String>(), 1 ,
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

    private void cancelCheck(long request) {
        Dbus bus = checks.get(request);
        if (bus == null) return;
        new Thread(() -> {
            try { bus.call(POLKIT, "/org/freedesktop/PolicyKit1/Authority", POLKIT + ".Authority", "CancelCheckAuthorization", "s", "ahl" + request); }
            catch (Dbus.Error | RuntimeException e) { D.log("broker: desktop key: polkit: cancel: " + e.getMessage()); }
        }, "desktop key cancel").start();
    }

    /** the recovery window's code (on handler): the old credential verified; with the keyring's secret the lock becomes a new desktop key (the same code) */
    private Message recovered(int what, Bundle in, LockscreenCredential old) {
        Message r = Message.obtain(null, what);
        if (!recover || old == null) {
            D.log("broker: desktop key: recovery: " + (!recover ? "not needed" : "a wrong code"));
            return r;
        }
        try (LockscreenCredential c = old) {
            if (!lpu.verifyCredential(c, USER, 0).isMatched()) { D.warn("broker: desktop key: recovery: the code's credential does not match the screen lock"); return r; }
            lpu.userPresent(USER);
            r.arg1 = 1;
            D.log("broker: desktop key: recovery: Android unlocked with the recovery code");
            if (secret.isDone() && !secret.isCompletedExceptionally()) {
                String code = normalize(in.getString("code"));
                StringBuilder b = new StringBuilder();
                for (int i = 0; i < 24; i += 4) b.append(i > 0 ? "-" : "").append(code, i, i + 4);
                if (set(c, b.toString())) {
                    recover = false;
                    D.log("broker: desktop key: recovery: the screen lock is a new desktop's key now (the same recovery code)");
                } else D.warn("broker: desktop key: recovery: LockSettingsService did not set the new key");
            } else D.log("broker: desktop key: recovery: no keyring's secret: the key stays until the keyring is back");
        } catch (java.security.GeneralSecurityException | IOException e) {
            D.warn("broker: desktop key: recovery: " + e);
            recover = active();   // the old key is the lock still: the code is needed the next time too
        }
        tellKeyguard(TELL_UNLOCKED);
        return r;
    }

    private Message answer(int what, Bundle in, boolean have, int asked) {
        Message r = Message.obtain(null, what);
        r.getData().putLong("requestId", in.getLong("requestId"));
        if (!active()) r.arg2 = OWN;
        else if (recover && what == ASK_UNLOCK && !locked) { r.arg2 = RECOVER; return r; }
        if (!have || locked || !active() || recover) {
            D.log("broker: desktop key: ask " + what + " not answered: " + (recover ? "the recovery code is needed" : !have ? "no secret" : locked ? "the desktop is locked" : "not the screen lock"));
            return r;
        }
        if (asked != 0) { r.arg2 = asked; return r; }
        if (what == ASK_UNLOCK) { r.arg1 = unlock("the keyguard asked") ? 1 : 0; return r; }
        // ASK_CONFIRM: gatekeeper's token for the operation, as CredentialInteractor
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
