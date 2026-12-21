package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Service;
import android.app.trust.TrustManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Bundle;
import android.os.IBinder;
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
 * start until its credential is confirmed, and then not again in this world (named limit: the desktop's lock does not lock
 * Android, an open question to the owner). Its bouncer is Android's credential prompt (DesktopKeyguardPrompt: Settings'
 * ConfirmDeviceCredentialActivity), shown when WindowManager asks to dismiss the keyguard (the shell's start of an app).
 * The state goes to WindowManager (IKeyguardStateCallback) and to TrustManagerService (isDeviceLocked, keystore's device
 * lock), as KeyguardViewMediator.setShowingLocked; ActivityTaskManager's lock screen is not set (the prompt is a window of
 * the desktop, not a lock screen over Android's tasks).
 */
public final class DesktopKeyguard extends Service {
    private static DesktopKeyguard instance;
    private final List<IKeyguardStateCallback> callbacks = new ArrayList<>();
    private final List<IKeyguardDismissCallback> dismisses = new ArrayList<>();
    private LockPatternUtils lpu;
    private boolean showing, externallyEnabled = true, prompting;
    private int user = UserHandle.USER_SYSTEM;

    static synchronized DesktopKeyguard get() { return instance; }

    @Override public void onCreate() {
        super.onCreate();
        lpu = new LockPatternUtils(this);
        synchronized (DesktopKeyguard.class) { instance = this; }
        registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { update("user unlocked"); }
        }, new IntentFilter(Intent.ACTION_USER_UNLOCKED), Context.RECEIVER_NOT_EXPORTED);
        update("created");
    }

    @Override public void onDestroy() {
        synchronized (DesktopKeyguard.class) { if (instance == this) instance = null; }
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent i) { return binder; }

    /** KeyguardViewMediator.isSecure */
    private boolean secure() { return lpu.isSecure(user); }

    /** shows while the secured user is locked (UserController: RUNNING_LOCKED until LockSettingsService unlocks it) */
    synchronized void update(String why) {
        boolean s = secure() && !getSystemService(UserManager.class).isUserUnlocked(UserHandle.of(user));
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
        if (cb != null) dismisses.add(cb);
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
        @Override public void setOccluded(boolean occluded, boolean animate) {}
        @Override public void onDreamingStarted() {}
        @Override public void onDreamingStopped() {}
        @Override public void onStartedGoingToSleep(int reason) {}
        @Override public void onFinishedGoingToSleep(int reason, boolean gesture) {}
        @Override public void onStartedWakingUp(int reason, boolean gesture) {}
        @Override public void onFinishedWakingUp() {}
        @Override public void onScreenTurnedOn() {}
        @Override public void onScreenTurningOff() {}
        @Override public void onScreenTurnedOff() {}
        @Override public void doKeyguardTimeout(Bundle options) {}
        @Override public void setSwitchingUser(boolean switching) {}
        @Override public void startKeyguardExitAnimation(long startTime, long fadeoutDuration) {}
        @Override public void onShortPowerPressedGoHome() {}
        @Override public void dismissKeyguardToLaunch(Intent intent) {}
        @Override public void onSystemKeyPressed(int keycode) {}
        @Override public void showDismissibleKeyguard() {}
    };

    /** dumpsys activity service DesktopKeyguard: the keyguard's state */
    @Override protected synchronized void dump(FileDescriptor fd, PrintWriter pw, String[] args) {
        pw.println("keyguard showing " + showing + " secure " + secure() + " prompting " + prompting + " user " + user
                + " externallyEnabled " + externallyEnabled + " monitors " + callbacks.size() + " dismisses " + dismisses.size());
    }
}
