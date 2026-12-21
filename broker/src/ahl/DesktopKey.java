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
 * A world whose user set a lock of its own (no salt file, or LockSettingsService's protector changed since: the user chose
 * another lock in Settings) keeps Android's behaviour: its prompt. Without the portal (no keyring, its answer refused) the
 * world stays as it is: a world with the desktop's key then stays locked (named limit, hal/README).
 */
final class DesktopKey {
    static final ComponentName KEYGUARD = new ComponentName(AppConfig.DESKTOP_FILES, AppConfig.DESKTOP_FILES + ".DesktopKeyguard");
    static final String ACTION_KEY = AppConfig.DESKTOP_FILES + ".action.DESKTOP_KEY";   // the keyguard's binding of the broker
    static final int ASK_UNLOCK = 1, ASK_CONFIRM = 2;   // from the keyguard and the dialog
    static final int TELL_KEY = 1, TELL_UNLOCKED = 2;   // to the keyguard (its Messenger of the binding)
    static final String SECRET = "org.freedesktop.portal.Secret";
    private static final int USER = UserHandle.USER_SYSTEM;
    private static final long WAIT_S = 30;   // an answer waits this long for the keyring (it may ask the user to open it)

    private static DesktopKey instance;
    private final Context ctx;
    private final LockPatternUtils lpu;
    private final AtomicFile file = new AtomicFile(new File(android.os.Environment.getDataSystemDirectory(), "ahl_desktop_key"));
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

    private boolean active() { return salt() != null && lpu.isSecure(USER); }

    /** the salt file: "SALT PROTECTOR" (hex, LockSettingsService's LSKF protector when it was set); null without one */
    private String[] salt() {
        try { String[] f = new String(file.readFully(), StandardCharsets.UTF_8).trim().split(" "); return f.length == 2 ? f : null; }
        catch (IOException e) { return null; }
    }

    private long protector() {
        try {
            ILockSettings ls = ILockSettings.Stub.asInterface(android.os.ServiceManager.getService("lock_settings"));
            return ls.getLong(LockPatternUtils.CURRENT_LSKF_BASED_PROTECTOR_ID_KEY, 0, USER);
        } catch (android.os.RemoteException e) { return 0; }
    }

    private LockscreenCredential credential(String salt) throws java.security.GeneralSecurityException {
        byte[] s = secret.getNow(null);
        javax.crypto.Mac mac = javax.crypto.Mac.getInstance("HmacSHA256");
        mac.init(new javax.crypto.spec.SecretKeySpec(s, "HmacSHA256"));
        byte[] h = mac.doFinal(("AHL screen lock " + salt).getBytes(StandardCharsets.UTF_8));
        return LockscreenCredential.createPassword(com.android.internal.util.HexDump.toHexString(h));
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
                    } else handler.post(() -> { secret.complete(s); arrived(); });
                });
            } finally { p[1].close(); }   // the portal has its copy
        } catch (Dbus.Error | IOException | RuntimeException e) {
            D.log("broker: desktop key: no Secret portal of the desktop: " + e.getMessage());
            secret.completeExceptionally(e);
            bus.close();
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

    /** the secret is there (on handler): the lock set once, or the user unlocked with it */
    private void arrived() {
        String[] s = salt();
        boolean secure = lpu.isSecure(USER);
        try {
            if (!secure) {
                byte[] r = new byte[32];
                new java.security.SecureRandom().nextBytes(r);
                String salt = com.android.internal.util.HexDump.toHexString(r);
                LockscreenCredential c = credential(salt);
                if (!lpu.setLockCredential(c, LockscreenCredential.createNone(), USER)) { D.warn("broker: desktop key: LockSettingsService did not set it"); return; }
                write(salt + " " + protector());
                D.log("broker: desktop key: the screen lock of user 0 is the desktop's key now");
                tellKeyguard(TELL_KEY);
                if (!ctx.getSystemService(android.os.UserManager.class).isUserUnlocked(UserHandle.of(USER))) unlock("the world's start");
                return;
            }
            if (s == null) { D.log("broker: desktop key: the user's own screen lock: Android's prompt"); return; }
            if (Long.parseLong(s[1]) != protector()) {   // the user chose another lock in Settings
                file.delete();
                D.log("broker: desktop key: the user's own screen lock since: Android's prompt");
                return;
            }
            unlock("the world's start");
        } catch (java.security.GeneralSecurityException | NumberFormatException | IOException e) {
            D.warn("broker: desktop key: " + e);
        }
    }

    private void write(String s) throws IOException {
        FileOutputStream o = file.startWrite();
        try { o.write(s.getBytes(StandardCharsets.UTF_8)); file.finishWrite(o); }
        catch (IOException e) { file.failWrite(o); throw e; }
    }

    /** the credential verified (on handler): LockSettingsService unlocks the user (CE, keystore, gatekeeper's token); the keyguard told */
    private boolean unlock(String why) {
        String[] s = salt();
        if (locked || s == null || !secret.isDone() || secret.isCompletedExceptionally()) return false;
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
                handler.post(() -> { keyguard = new Messenger(b); if (active()) tellKeyguard(TELL_KEY); });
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
        new Thread(() -> {   // (waiting for the secret off the handler, which completes it)
            boolean have = waitSecret();
            CompletableFuture<Message> done = new CompletableFuture<>();
            handler.post(() -> done.complete(answer(what, in, have)));
            try { to.send(done.join()); } catch (android.os.RemoteException e) { /* gone */ }
        }, "desktop key ask").start();
        return true;
    }

    private Message answer(int what, Bundle in, boolean have) {
        Message r = Message.obtain(null, what);
        r.getData().putLong("requestId", in.getLong("requestId"));
        if (!active()) r.arg2 = 1;   // the user's own screen lock (or none): Android's prompt
        if (!have || locked || !active()) {
            D.log("broker: desktop key: ask " + what + " not answered: " + (!have ? "no secret" : locked ? "the desktop is locked" : "not the screen lock"));
            return r;
        }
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
