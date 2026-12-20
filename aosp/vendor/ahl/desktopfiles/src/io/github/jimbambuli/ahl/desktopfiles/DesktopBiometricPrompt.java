package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.content.Intent;
import android.hardware.biometrics.BiometricAuthenticator;
import android.hardware.biometrics.BiometricConstants;
import android.hardware.biometrics.BiometricPrompt;
import android.hardware.biometrics.IBiometricSysuiReceiver;
import android.hardware.biometrics.PromptInfo;
import android.hardware.face.FaceManager;
import android.hardware.fingerprint.FingerprintManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;
import android.text.TextUtils;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.FileDescriptor;
import java.io.PrintWriter;

/**
 * BiometricPrompt's dialog (owner's decision 18.12.2026, F4 a): what SystemUI's AuthController shows on a device
 * (AuthContainerView with BiometricViewBinder's prompt), as an Android dialog in a window of its own on the desktop, in AHL's
 * system package as Android's consent to a screen capture (G15). The desktop has no Android status bar: StatusBarManagerService's
 * bar is the broker's DesktopStatusBar, which starts this activity for showAuthenticationDialog and hands on what AuthController
 * gets after it (onBiometricAuthenticated, onBiometricHelp, onBiometricError, hideAuthenticationDialog) as messages; this
 * dialog answers BiometricService on its IBiometricSysuiReceiver as AuthController does. Only the system starts it (not
 * exported): the receiver is BiometricService's for this request.
 * <ul>
 * <li>AOSP's text: the app's title, subtitle and description, the app's negative button, else Cancel; "Touch the fingerprint
 *     sensor" while it verifies, "Not recognized" for a finger that does not match, the fingerprint service's messages for
 *     help and errors (FingerprintManager.getErrorString, as AuthController).</li>
 * <li>Shown (AuthContainerView's onDialogAnimatedIn): BiometricService starts the fingerprint sensor now
 *     (onDialogAnimatedIn(true): no face sensor here to wait for).</li>
 * <li>A match: the prompt shows it and ends after 500 ms, confirmation not required (a fingerprint never asks for it); a soft
 *     error (not recognized, a timeout, unable to process) or a help shows for 2 s, then "Touch the fingerprint sensor"
 *     again; any other error shows for 2 s (BiometricPrompt.HIDE_DIALOG_DELAY), then the prompt ends with the error.</li>
 * <li>The negative button: DISMISSED_REASON_NEGATIVE; Cancel (no negative button of the app), Back, a tap outside, the
 *     desktop closing the dialog's window (the task removed) and the system's dialogs closed: the user cancelled
 *     (BIOMETRIC_SYSTEM_EVENT_EARLY_USER_CANCEL, then DISMISSED_REASON_USER_CANCEL), as AuthContainerView's onBackInvoked.</li>
 * <li>hideAuthenticationDialog (the app cancelled, BiometricService ended the request): the dialog goes without an answer.</li>
 * </ul>
 * Not here (named limits): the device credential's views (PIN, pattern, password: this world has no screen lock; with the
 * fallback options of bp4a AuthController shows them at a lockout, here the lockout ends the prompt as without that flag),
 * the app's logo and content view, face (no face sensor), the animations.
 */
public final class DesktopBiometricPrompt extends Activity {
    // the broker's messages (DesktopStatusBar.PROMPT_*): CONNECT from here (replyTo: this dialog), the others to here
    static final int CONNECT = 1, AUTHENTICATED = 2, HELP = 3, ERROR = 4, HIDE = 5;
    private static final int AUTHENTICATED_DELAY = 500;   // BiometricViewBinder.onAuthenticationSucceeded: dismissAfterDelay

    private final Handler main = new Handler(Looper.getMainLooper());
    private IBiometricSysuiReceiver receiver;
    private PromptInfo info;
    private long requestId;
    private boolean biometric, shown, authenticated, ended;
    private int pending = -1;   // a dismissal before the dialog was shown (AuthContainerView: STATE_PENDING_DISMISS)
    private AlertDialog dialog;
    private TextView indicator;
    private String help = "", message = "";
    private final Runnable backToHelp = () -> show(help, false);

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Bundle x = getIntent().getExtras();
        IBinder r = x == null ? null : x.getBinder("receiver");
        Messenger bar = x == null ? null : x.getParcelable("statusbar", Messenger.class);
        info = x == null ? null : x.getParcelable("prompt", PromptInfo.class);
        if (r == null || bar == null || info == null) { Log.w(DesktopOpen.TAG, "biometric prompt: not started by the system's bar"); ended = true; finish(); return; }
        receiver = IBiometricSysuiReceiver.Stub.asInterface(r);
        requestId = x.getLong("requestId");
        int[] sensors = x.getIntArray("sensorIds");
        biometric = sensors != null && sensors.length > 0;
        help = biometric ? getString(R.string.fingerprint_dialog_touch_sensor) : "";

        float dp = getResources().getDisplayMetrics().density;
        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setPadding((int) (24 * dp), (int) (8 * dp), (int) (24 * dp), 0);
        text(content, info.getSubtitle(), android.R.attr.textAppearanceMedium);
        text(content, info.getDescription(), android.R.attr.textAppearanceSmall);
        if (biometric) {
            ImageView icon = new ImageView(this);
            icon.setImageResource(R.drawable.ic_fingerprint);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams((int) (64 * dp), (int) (64 * dp));
            lp.gravity = Gravity.CENTER_HORIZONTAL;
            lp.topMargin = (int) (16 * dp);
            content.addView(icon, lp);
        }
        indicator = text(content, "", android.R.attr.textAppearanceSmall);
        indicator.setGravity(Gravity.CENTER_HORIZONTAL);
        indicator.setVisibility(View.VISIBLE);
        indicator.setMinLines(1);

        // the app's negative button, else Cancel (PromptViewModel.negativeButtonState)
        CharSequence negative = info.getNegativeButtonText();
        boolean appsButton = negative != null && !TextUtils.isEmpty(negative.toString().trim());
        dialog = new AlertDialog.Builder(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight)
                .setTitle(info.getTitle())
                .setView(content)
                .setNegativeButton(appsButton ? negative : getString(android.R.string.cancel),
                        (d, w) -> { if (appsButton) dismissed(BiometricPrompt.DISMISSED_REASON_NEGATIVE); else userCanceled(); })
                .setOnCancelListener(d -> userCanceled())   // Back, a tap outside (BiometricViewBinder's background)
                .create();
        dialog.setCanceledOnTouchOutside(true);
        WindowManager.LayoutParams lp = dialog.getWindow().getAttributes();
        lp.setTitle("BiometricPrompt");   // AuthContainerView's window
        lp.accessibilityTitle = info.getTitle();
        dialog.getWindow().setAttributes(lp);
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        dialog.setOnShowListener(d -> animatedIn());
        dialog.show();

        Messenger mine = new Messenger(new Handler(Looper.getMainLooper(), this::onMessage));
        Message m = Message.obtain(null, CONNECT);
        m.replyTo = mine;
        m.getData().putLong("requestId", requestId);
        try { bar.send(m); } catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: the bar: " + e); }
        Log.i(DesktopOpen.TAG, "biometric prompt: dialog for " + x.getString("opPackageName") + " (request " + requestId + ")");
    }

    private TextView text(LinearLayout parent, CharSequence s, int appearance) {
        TextView t = new TextView(this);
        TypedValue v = new TypedValue();
        if (getTheme().resolveAttribute(appearance, v, true)) t.setTextAppearance(v.resourceId);
        t.setText(s);
        t.setVisibility(TextUtils.isEmpty(s) ? View.GONE : View.VISIBLE);
        parent.addView(t, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        return t;
    }

    /** AuthContainerView.onDialogAnimatedIn: shown, the fingerprint sensor starts now; a dismissal meanwhile is the user's */
    private void animatedIn() {
        if (ended || shown) return;
        shown = true;
        if (pending != -1) { userCanceled(); return; }
        if (!biometric) return;
        try { receiver.onDialogAnimatedIn(true); } catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
        show(help, false);
    }

    /** the bar's messages (DesktopStatusBar): what AuthController gets from BiometricService */
    private boolean onMessage(Message m) {
        Bundle d = m.getData();
        if (ended || d.getLong("requestId") != requestId) return true;
        int modality = d.getInt("modality");
        switch (m.what) {
            case AUTHENTICATED:   // BiometricViewBinder.onAuthenticationSucceeded: shown, then the end (no confirmation for a fingerprint)
                authenticated = true;
                main.removeCallbacks(backToHelp);
                show("", false);
                dialog.setCanceledOnTouchOutside(false);
                dialog.getButton(DialogInterface.BUTTON_NEGATIVE).setVisibility(View.GONE);
                main.postDelayed(() -> dismissed(BiometricPrompt.DISMISSED_REASON_BIOMETRIC_CONFIRM_NOT_REQUIRED), AUTHENTICATED_DELAY);
                break;
            case HELP: temporary(d.getString("message")); break;
            case ERROR: error(modality, d.getInt("error"), d.getInt("vendorCode")); break;
            case HIDE: ended = true; finish(); break;   // hideAuthenticationDialog: BiometricService answered the app itself
        }
        return true;
    }

    /** AuthController.onBiometricError */
    private void error(int modality, int error, int vendorCode) {
        if (authenticated) return;
        boolean soft = error == BiometricConstants.BIOMETRIC_PAUSED_REJECTED || error == BiometricConstants.BIOMETRIC_ERROR_TIMEOUT
                || error == BiometricConstants.BIOMETRIC_ERROR_RE_ENROLL || error == BiometricConstants.BIOMETRIC_ERROR_UNABLE_TO_PROCESS;
        if (soft) {
            temporary(error == BiometricConstants.BIOMETRIC_ERROR_RE_ENROLL ? errorString(modality, error, vendorCode)
                    : getString(com.android.internal.R.string.biometric_not_recognized));
            return;
        }
        // a hard error (and the lockout, which AuthController with bp4a's fallback options turns into the credential's view):
        // shown, then the end with it (BiometricViewBinder.onError)
        main.removeCallbacks(backToHelp);
        show(errorString(modality, error, vendorCode), true);
        main.postDelayed(() -> dismissed(BiometricPrompt.DISMISSED_REASON_ERROR), BiometricPrompt.HIDE_DIALOG_DELAY);
    }

    private String errorString(int modality, int error, int vendorCode) {
        switch (modality) {
            case BiometricAuthenticator.TYPE_FINGERPRINT: return FingerprintManager.getErrorString(this, error, vendorCode);
            case BiometricAuthenticator.TYPE_FACE: return FaceManager.getErrorString(this, error, vendorCode);
            default: return "";
        }
    }

    /** PromptViewModel.showTemporaryError: the message for 2 s, then "Touch the fingerprint sensor" */
    private void temporary(String s) {
        if (authenticated) return;
        show(s, true);
        main.removeCallbacks(backToHelp);
        main.postDelayed(backToHelp, BiometricPrompt.HIDE_DIALOG_DELAY);
    }

    private void show(String s, boolean error) {
        message = s == null ? "" : s;
        indicator.setText(message);
        if (error) Log.i(DesktopOpen.TAG, "biometric prompt: error shown (request " + requestId + "): " + message);
        TypedValue v = new TypedValue();
        getTheme().resolveAttribute(error ? android.R.attr.colorError : android.R.attr.textColorSecondary, v, true);
        if (v.resourceId != 0) indicator.setTextColor(getColor(v.resourceId)); else indicator.setTextColor(v.data);
    }

    /** the user cancelled: AuthContainerView.onBackInvoked (the early event, then the dismissal) */
    private void userCanceled() {
        if (ended) return;
        if (!shown) { pending = BiometricPrompt.DISMISSED_REASON_USER_CANCEL; return; }
        try { receiver.onSystemEvent(BiometricConstants.BIOMETRIC_SYSTEM_EVENT_EARLY_USER_CANCEL); }
        catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
        dismissed(BiometricPrompt.DISMISSED_REASON_USER_CANCEL);
    }

    /** the end with an answer to BiometricService (AuthController.sendResultAndCleanUp) */
    private void dismissed(int reason) {
        if (ended) return;
        if (!shown) { pending = reason; return; }
        ended = true;
        main.removeCallbacksAndMessages(null);
        Log.i(DesktopOpen.TAG, "biometric prompt: dismissed (" + reason + ", request " + requestId + ")");
        try { receiver.onDialogDismissed(reason, null); } catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
        finish();
    }

    /** gone without an answer (the desktop closed its window: the task removed; the system's dialogs closed): cancelled */
    @Override protected void onDestroy() {
        if (!ended) { shown = true; userCanceled(); }
        main.removeCallbacksAndMessages(null);
        if (dialog != null) { dialog.setOnCancelListener(null); dialog.setOnDismissListener(null); dialog.dismiss(); }
        super.onDestroy();
    }

    /** what the dialog shows (dumpsys activity): AuthController's dump has its dialog's state */
    @Override public void dump(String prefix, FileDescriptor fd, PrintWriter pw, String[] args) {
        pw.println(prefix + "BiometricPrompt request " + requestId + " shown " + shown + " authenticated " + authenticated + " ended " + ended);
        if (info != null) {
            pw.println(prefix + "  title: " + info.getTitle());
            pw.println(prefix + "  subtitle: " + info.getSubtitle());
            pw.println(prefix + "  description: " + info.getDescription());
        }
        if (dialog != null && dialog.getButton(DialogInterface.BUTTON_NEGATIVE) != null)
            pw.println(prefix + "  negative button: " + dialog.getButton(DialogInterface.BUTTON_NEGATIVE).getText());
        pw.println(prefix + "  message: " + message);
        super.dump(prefix, fd, pw, args);
    }
}
