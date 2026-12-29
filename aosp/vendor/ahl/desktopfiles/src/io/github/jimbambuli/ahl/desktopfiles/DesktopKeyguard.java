package io.github.jimbambuli.ahl.desktopfiles;

import android.app.ActivityTaskManager;
import android.app.Service;
import android.app.trust.TrustManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.PowerManager;
import android.os.RemoteException;
import android.os.UserHandle;
import android.os.UserManager;
import android.util.Log;
import com.android.internal.policy.IKeyguardDismissCallback;
import com.android.internal.policy.IKeyguardDrawnCallback;
import com.android.internal.policy.IKeyguardExitCallback;
import com.android.internal.policy.IKeyguardService;
import com.android.internal.policy.IKeyguardStateCallback;
import com.android.internal.widget.LockPatternUtils;
import java.io.FileDescriptor;
import java.io.PrintWriter;
import java.util.ArrayList;
import java.util.List;

/**
 * The keyguard WindowManager binds (config_keyguardComponent; SystemUI's KeyguardService with KeyguardViewMediator on a
 * device). The desktop has no lock screen of Android: the keyguard shows while a secured user is locked, from the world's
 * start until its credential is confirmed, and again from the display's sleep (the desktop locked or idle: ahl.DesktopIdle;
 * KeyguardViewMediator's lock as the device sleeps, lockNow) until it is confirmed again.
 * Where the screen lock is the desktop's key (ahl.DesktopKey, which binds this service with
 * DESKTOP_KEY and tells its Messenger), the broker confirms it: at the world's start and when the desktop unlocks
 * (TELL_UNLOCKED), and when the
 * keyguard is to go (ASK_UNLOCK) before any prompt; no prompt of Android shows then. Where the desktop's keyring lost the
 * key's secret, the broker answers that its recovery code is needed: the bouncer is then DesktopKeyguardRecovery. Otherwise its bouncer is Android's
 * credential prompt (DesktopKeyguardPrompt: Settings' ConfirmDeviceCredentialActivity), shown when WindowManager asks to
 * dismiss the keyguard (the shell's start of an app), when the display wakes locked and at lockNow with the display awake, as a device shows its bouncer.
 * The state goes to WindowManager (IKeyguardStateCallback) and to TrustManagerService (isDeviceLocked, keystore's device
 * lock), as KeyguardViewMediator.setShowingLocked; ActivityTaskManager's lock screen is never shown (the prompt is a window of
 * the desktop, not a lock screen over Android's tasks). When this process ends, WindowManager assumes a showing lock screen
 * (KeyguardServiceDelegate.onServiceDisconnected) and binds the service again, which then takes that back; a keyguard that
 * showed since the display's sleep shows again, and one whose display fell asleep meanwhile locks, also where it is awake again
 * (the broker tells: SLEPT).
 */
public final class DesktopKeyguard extends Service {
    private static DesktopKeyguard instance;
    private final List<IKeyguardStateCallback> callbacks = new ArrayList<>();
    private final List<IKeyguardDismissCallback> dismisses = new ArrayList<>();
    private LockPatternUtils lpu;
    private boolean showing, externallyEnabled = true, prompting, relocked, asking;
    private SharedPreferences state;   // relocked, for the service's next process
    private Messenger desktopKey;   // the broker's (ahl.DesktopKey), while the screen lock is the desktop's key
    static final String ACTION_KEY = "io.github.jimbambuli.ahl.desktopfiles.action.DESKTOP_KEY";   // the broker's binding
    static final int ASK_UNLOCK = 1, TELL_KEY = 1, TELL_UNLOCKED = 2, TELL_OWN = 3, SLEPT = 1, OWN = 1, RECOVER = 2;   // ahl.DesktopKey's
    private static final long UNTOLD_MS = 10000;   // a dismissal waits this long for the broker's word on the lock
    private boolean told;   // the broker said whether the lock is the desktop's key (its binding's first message)
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable untold = () -> {
        synchronized (DesktopKeyguard.this) {
            if (told) return;
            told = true;
            Log.w(DesktopOpen.TAG, "keyguard: no word of the broker on the lock, Android's prompt");
            if (showing && !dismisses.isEmpty()) dismiss(null);
        }
    };
    private final Messenger answers = new Messenger(new Handler(Looper.getMainLooper(), this::answered));
    private int user = UserHandle.USER_SYSTEM;

    static synchronized DesktopKeyguard get() { return instance; }

    /** the user is locked, asked without the service: a prompt Android starts again after this process ended is not wanted once its answer was there */
    static boolean locked(Context c) {
        return c.createDeviceProtectedStorageContext().getSharedPreferences("keyguard", MODE_PRIVATE).getBoolean("relocked", false)
                || !c.getSystemService(UserManager.class).isUserUnlocked();
    }

    @Override public void onCreate() {
        super.onCreate();
        lpu = new LockPatternUtils(this);
        state = createDeviceProtectedStorageContext().getSharedPreferences("keyguard", MODE_PRIVATE);
        relocked = state.getBoolean("relocked", false);   // (left from an earlier world: the user is locked then anyway)
        synchronized (DesktopKeyguard.class) { instance = this; }
        registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { synchronized (DesktopKeyguard.this) { relocked(false); update("user unlocked"); } }
        }, new IntentFilter(Intent.ACTION_USER_UNLOCKED), Context.RECEIVER_NOT_EXPORTED);
        // the display went to sleep while no process of the keyguard was there to hear it
        if (!getSystemService(PowerManager.class).isInteractive()) lock("created, the display asleep");
        update("created");
    }

    @Override public void onDestroy() {
        synchronized (DesktopKeyguard.class) { if (instance == this) instance = null; }
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent i) { return ACTION_KEY.equals(i.getAction()) ? broker.getBinder() : binder; }

    /** the broker's messages (its binding DESKTOP_KEY; only the system binds this service, not exported): TELL_KEY its
     *  Messenger (the lock is the desktop's key), TELL_OWN (it is not), TELL_UNLOCKED the desktop's key unlocked Android; a
     *  dismissal that waited for the first goes on. arg1 SLEPT: the display went to sleep and woke while no process of the
     *  keyguard was there to hear it, so it locks now and its bouncer shows, as at the wake */
    private boolean told(Message m) {
        if (m.sendingUid != android.os.Process.SYSTEM_UID) return true;
        synchronized (this) {
            boolean first = !told;
            told = true;
            main.removeCallbacks(untold);
            desktopKey = m.what == TELL_OWN ? null : m.replyTo;
            if (m.what == TELL_UNLOCKED) { relocked(false); update("unlocked with the desktop's key"); }
            if (m.arg1 == SLEPT) lock("the display slept meanwhile");
            if (first && showing && (!dismisses.isEmpty() || m.arg1 == SLEPT && relocked)) dismiss(null);
        }
        return true;
    }
    private final Messenger broker = new Messenger(new Handler(Looper.getMainLooper(), this::told));

    /** KeyguardViewMediator.doKeyguardLocked: the display sleeps (or lockNow), a secured user is locked again */
    private synchronized void lock(String why) {
        if (!secure() || relocked) return;
        relocked(true);
        update(why);
    }

    private void relocked(boolean on) {
        if (relocked == on) return;
        relocked = on;
        state.edit().putBoolean("relocked", on).commit();
    }

    /** the broker's answer to ASK_UNLOCK: unlocked with the desktop's key; not (the desktop locked, no secret): the keyguard
     *  stays, no prompt (nobody knows the key); the recovery code needed (arg2 RECOVER): its window; the screen lock is the
     *  user's own (arg2 OWN): Android's prompt */
    private boolean answered(Message m) {
        synchronized (this) {
            asking = false;
            if (m.arg1 == 1) { relocked(false); update("unlocked with the desktop's key"); return true; }
            if (m.arg2 == OWN) { desktopKey = null; if (showing) prompt(); return true; }
            if (m.arg2 == RECOVER && showing) { recovery(); return true; }
            Log.i(DesktopOpen.TAG, "keyguard: the desktop's key did not unlock, the user stays locked");
            for (IKeyguardDismissCallback cb : dismisses) try { cb.onDismissCancelled(); } catch (RemoteException e) { /* gone */ }
            dismisses.clear();
        }
        return true;
    }

    /** KeyguardViewMediator.isSecure */
    private boolean secure() { return lpu.isSecure(user); }

    /** shows while the secured user is locked (UserController: RUNNING_LOCKED until LockSettingsService unlocks it) */
    synchronized void update(String why) {
        boolean s = secure() && (relocked || !getSystemService(UserManager.class).isUserUnlocked(UserHandle.of(user)));
        if (!secure()) relocked(false);
        if (s != showing) {
            showing = s;
            Log.i(DesktopOpen.TAG, "keyguard: " + (s ? "showing" : "gone") + " (" + why + ")");
            for (IKeyguardStateCallback cb : new ArrayList<>(callbacks)) tell(cb);
            try { getSystemService(TrustManager.class).reportKeyguardShowingChanged(); }
            catch (RuntimeException e) { Log.w(DesktopOpen.TAG, "keyguard: trust: " + e); }
        }
        if (!showing) { for (IKeyguardDismissCallback cb : dismisses) succeeded(cb); dismisses.clear(); }
    }

    private void tell(IKeyguardStateCallback cb) {
        try {
            cb.onShowingStateChanged(showing, user);
            cb.onInputRestrictedStateChanged(showing);
            cb.onTrustedChanged(false);
            cb.onSimSecureStateChanged(false);
        } catch (RemoteException e) { callbacks.remove(cb); }
    }

    /** the prompt ended: confirmed (the user unlocks) or not */
    synchronized void prompted(boolean confirmed) {
        prompting = false;
        if (confirmed) relocked(false);
        update(confirmed ? "credential confirmed" : "prompt ended");
        if (!showing) return;
        Log.i(DesktopOpen.TAG, "keyguard: credential not confirmed, the user stays locked");
        for (IKeyguardDismissCallback cb : dismisses) try { cb.onDismissCancelled(); } catch (RemoteException e) { /* gone */ }
        dismisses.clear();
    }

    private static void succeeded(IKeyguardDismissCallback cb) {
        try { cb.onDismissSucceeded(); } catch (RemoteException e) { /* gone */ }
    }

    private synchronized void dismiss(IKeyguardDismissCallback cb) {
        update("dismiss");
        if (!showing) { if (cb != null) succeeded(cb); return; }
        if (cb != null && dismisses.stream().noneMatch(d -> d.asBinder() == cb.asBinder())) dismisses.add(cb);   // (the shell asks again while it waits)
        if (prompting || asking) return;
        if (!told) { main.removeCallbacks(untold); main.postDelayed(untold, UNTOLD_MS); return; }   // the broker's word first (world's start)
        if (desktopKey != null) {   // the broker first: the desktop's key (it answers on the main thread, answered)
            Message m = Message.obtain(null, ASK_UNLOCK);
            m.replyTo = answers;
            try { desktopKey.send(m); asking = true; return; }
            catch (RemoteException e) { desktopKey = null; }
        }
        prompt();
    }

    /** the recovery code's window (the keyguard's bouncer while the keyring lacks the key's secret); its end: prompted */
    private synchronized void recovery() {
        if (prompting) return;
        prompting = true;
        try {
            startActivityAsUser(new Intent(this, DesktopKeyguardRecovery.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("desktopKey", desktopKey), UserHandle.of(user));
        } catch (RuntimeException e) {
            Log.w(DesktopOpen.TAG, "keyguard: no recovery window: " + e);
            prompted(false);
        }
    }

    /** Android's prompt (the keyguard's bouncer) */
    private synchronized void prompt() {
        if (prompting) return;
        prompting = true;
        try {
            startActivityAsUser(new Intent(this, DesktopKeyguardPrompt.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), UserHandle.of(user));
        } catch (RuntimeException e) {
            Log.w(DesktopOpen.TAG, "keyguard: no prompt: " + e);
            prompting = false;
            for (IKeyguardDismissCallback d : dismisses) try { d.onDismissError(); } catch (RemoteException x) { /* gone */ }
            dismisses.clear();
        }
    }

    private final IKeyguardService.Stub binder = new IKeyguardService.Stub() {
        @Override public void addStateMonitorCallback(IKeyguardStateCallback cb) {
            synchronized (DesktopKeyguard.this) { callbacks.add(cb); update("monitor"); tell(cb); }
            // bound anew: what WindowManager and TrustManagerService assumed without the service
            try { ActivityTaskManager.getService().setLockScreenShown(false, false); } catch (RemoteException e) { /* the system ends */ }
            getSystemService(TrustManager.class).reportKeyguardShowingChanged();
        }
        /** KeyguardViewMediator.verifyUnlock (KeyguardManager.exitKeyguardSecurely) */
        @Override public void verifyUnlock(IKeyguardExitCallback cb) {
            boolean ok;
            synchronized (DesktopKeyguard.this) { ok = !externallyEnabled && !secure(); if (ok) externallyEnabled = true; }
            try { cb.onKeyguardExitResult(ok); } catch (RemoteException e) { /* gone */ }
        }
        @Override public void dismiss(IKeyguardDismissCallback cb, CharSequence message) { DesktopKeyguard.this.dismiss(cb); }
        @Override public void setKeyguardEnabled(boolean enabled) { synchronized (DesktopKeyguard.this) { externallyEnabled = enabled; } }
        @Override public void setCurrentUser(int userId) { synchronized (DesktopKeyguard.this) { user = userId; update("user " + userId); } }
        @Override public void onSystemReady() { update("system ready"); }
        @Override public void onBootCompleted() { update("boot completed"); }
        @Override public void onScreenTurningOn(int reason, IKeyguardDrawnCallback cb) {
            try { cb.onDrawn(); } catch (RemoteException e) { /* gone */ }   // nothing of its own to draw
        }
        @Override public void setOccluded(boolean occluded) {}
        @Override public void onDreamingStarted(int reason) {}
        @Override public void onDreamingStopped() {}
        @Override public void onStartedGoingToSleep(int reason) { lock("going to sleep"); }
        @Override public void onFinishedGoingToSleep(int reason, boolean gesture) {}
        @Override public void onStartedWakingUp(int reason, boolean gesture) {}
        @Override public void onFinishedWakingUp() {   // locked, the bouncer shows (unless the desktop's key unlocks)
            synchronized (DesktopKeyguard.this) { if (showing && relocked) DesktopKeyguard.this.dismiss(null); }
        }
        @Override public void onScreenTurnedOn() {}
        @Override public void onScreenTurningOff() {}
        @Override public void onScreenTurnedOff() {}
        @Override public void doKeyguardTimeout(Bundle options) {   // the display awake (five wrong PINs): the bouncer at once, as a device's lock screen
            lock("lock now");
            boolean awake = getSystemService(PowerManager.class).isInteractive();
            synchronized (DesktopKeyguard.this) { if (awake && showing && relocked) DesktopKeyguard.this.dismiss(null); }
        }
        @Override public void startKeyguardExitAnimation(long startTime, long fadeoutDuration) {}
        @Override public void onShortPowerPressedGoHome() {}
        @Override public void dismissKeyguardToLaunch(Intent intent) {}
        @Override public void onSystemKeyPressed(int keycode) {}
        @Override public void showDismissibleKeyguard() {}
        /** what the system knew, for a service that is bound anew: this one asks for it itself */
        @Override public void restoreKeyguardState(com.android.internal.policy.KeyguardState state, IKeyguardStateCallback cb,
                IKeyguardDrawnCallback drawn, boolean timeoutRequested, Bundle timeoutOptions) {
            addStateMonitorCallback(cb);
            if (drawn != null) onScreenTurningOn(0, drawn);
            if (timeoutRequested) doKeyguardTimeout(timeoutOptions);
        }
    };

    /** dumpsys activity service DesktopKeyguard: the keyguard's state */
    @Override protected synchronized void dump(FileDescriptor fd, PrintWriter pw, String[] args) {
        pw.println("keyguard showing " + showing + " secure " + secure() + " prompting " + prompting + " relocked " + relocked
                + " desktopKey " + (desktopKey != null) + " user " + user
                + " externallyEnabled " + externallyEnabled + " monitors " + callbacks.size() + " dismisses " + dismisses.size());
    }
}
