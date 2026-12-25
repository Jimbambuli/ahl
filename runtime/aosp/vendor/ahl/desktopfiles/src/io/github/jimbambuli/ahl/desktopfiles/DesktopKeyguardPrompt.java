package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.app.ActivityManager;
import android.app.KeyguardManager;
import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

/**
 * The keyguard's bouncer (DesktopKeyguard): Android's credential prompt, Settings' ConfirmDeviceCredentialActivity
 * (KeyguardManager.createConfirmDeviceCredentialIntent: PIN, pattern or password as the user set it, its attempts and
 * timeouts), in this activity's task, a window of the desktop. LockSettingsService unlocks the user when the credential
 * matches. Back, Cancel or the desktop closing the window: not confirmed. Only the keyguard starts it (not exported).
 */
public final class DesktopKeyguardPrompt extends Activity {
    private static final int CONFIRM = 1;
    // after a confirmation this task stays a moment: the start the prompt held up comes from its window (DesktopTasks)
    private static final long LINGER_MS = 3000;
    private boolean ended;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setTaskDescription(new ActivityManager.TaskDescription(getString(getResources().getIdentifier("screen_lock", "string", "android"))));   // the desktop's window title (else the app's label); the framework's private string
        if (b != null) return;   // recreated: the prompt in it is still there
        if (!DesktopKeyguard.locked(this)) { end(false); return; }
        Intent i = getSystemService(KeyguardManager.class).createConfirmDeviceCredentialIntent(null, null);
        if (i == null) { end(false); return; }   // no credential (any more)
        try { startActivityForResult(i, CONFIRM); }
        catch (RuntimeException e) { Log.w(DesktopOpen.TAG, "keyguard prompt: " + e); end(false); }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        if (request != CONFIRM) return;
        boolean ok = result == RESULT_OK;
        Log.i(DesktopOpen.TAG, "keyguard prompt: " + (ok ? "credential confirmed" : "cancelled"));
        tell(ok);
        if (ok) new Handler(Looper.getMainLooper()).postDelayed(this::finish, LINGER_MS); else finish();
    }

    @Override protected void onDestroy() {
        tell(false);   // gone without an answer (the desktop closed its window)
        super.onDestroy();
    }

    private void end(boolean ok) { tell(ok); finish(); }

    private void tell(boolean ok) {
        if (ended) return;
        ended = true;
        DesktopKeyguard k = DesktopKeyguard.get();
        if (k != null) k.prompted(ok);
    }
}
