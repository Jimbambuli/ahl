package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.hardware.biometrics.BiometricAuthenticator;
import android.hardware.biometrics.BiometricConstants;
import android.hardware.biometrics.BiometricManager;
import android.hardware.biometrics.BiometricPrompt;
import android.hardware.biometrics.FallbackOption;
import android.hardware.biometrics.IBiometricSysuiCallback;
import android.hardware.biometrics.PromptContentItem;
import android.hardware.biometrics.PromptContentItemBulletedText;
import android.hardware.biometrics.PromptContentItemPlainText;
import android.hardware.biometrics.PromptContentView;
import android.hardware.biometrics.PromptContentViewWithMoreOptionsButton;
import android.hardware.biometrics.PromptInfo;
import android.hardware.biometrics.PromptVerticalListContentView;
import android.hardware.face.FaceManager;
import android.hardware.fingerprint.FingerprintManager;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;
import android.os.UserHandle;
import android.text.SpannableString;
import android.text.TextUtils;
import android.text.style.BulletSpan;
import android.util.Log;
import android.util.TypedValue;
import android.view.ContextThemeWrapper;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageButton;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import com.android.internal.widget.LockPatternUtils;
import com.android.internal.widget.LockPatternView;
import com.android.internal.widget.LockscreenCredential;
import com.android.internal.widget.VerifyCredentialResponse;
import java.io.FileDescriptor;
import java.io.PrintWriter;
import java.util.List;

/**
 * BiometricPrompt's dialog: what SystemUI's AuthController shows on a device
 * (AuthContainerView with BiometricViewBinder's prompt), as an Android dialog in a window of its own on the desktop, in AHL's
 * system package as Android's consent to a screen capture. The desktop has no Android status bar: StatusBarManagerService's
 * bar is the broker's DesktopStatusBar, which starts this activity for showAuthenticationDialog and hands on what AuthController
 * gets after it (onBiometricAuthenticated, onBiometricHelp, onBiometricError, hideAuthenticationDialog) as messages; this
 * dialog answers BiometricService on its IBiometricSysuiCallback as AuthController does. Only the system starts it (not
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
 * <li>The device credential, as AuthContainerView's credential view: the user's PIN, password or pattern, at
 *     once without a sensor, else after the button "Use PIN" (onDeviceCredentialPressed) or a lockout of the sensor; verified
 *     as CredentialInteractor does (LockSettingsService, then gatekeeper's token for the request's operation:
 *     DISMISSED_REASON_CREDENTIAL_CONFIRMED with it), a wrong one shown and counted, a timeout of gatekeeper counted down.</li>
 * <li>The device credential that is the desktop's key (ahl.DesktopKey): nobody types it; the
 *     user confirms with the desktop's fingerprint reader (FingerprintManager, fprintd), then the broker gives gatekeeper's
 *     token for the operation (ASK_CONFIRM). Without a reader or a finger the desktop user's own password confirms it
 *     (polkit's agent of the desktop asks, ahl.DesktopKey); without AHL's polkit action on
 *     the host the view says how to set it up (ahl --setup-auth) and only Cancel ends it; not confirmed: "Try again".</li>
 * <li>The app's logo and its name, or the logo and description it sets; its content view (a list, or a description with the
 *     button "More options") instead of the description. A credential alone with a list is asked in two steps.</li>
 * <li>The app's fallback options (PromptViewModel.negativeButtonState): one alone is the negative button; several, or one
 *     beside the credential, a page of their own ("Verify another way"), the sensor paused meanwhile; beside a credential
 *     alone they are a third button. DISMISSED_REASON_FALLBACK_OPTION_BASE + its number.</li>
 * </ul>
 * Not here (named limits): face (no face sensor), the animations, the count of attempts before a device admin's wipe, the
 * emergency call button (no calls), Identity Check's own entries (the credential is not offered then), two columns of a list.
 */
public final class DesktopBiometricPrompt extends Activity {
    // the broker's messages (DesktopStatusBar.PROMPT_*): CONNECT from here (replyTo: this dialog), the others to here
    static final int CONNECT = 1, AUTHENTICATED = 2, HELP = 3, ERROR = 4, HIDE = 5;
    private static final int AUTHENTICATED_DELAY = 500;   // BiometricViewBinder.onAuthenticationSucceeded: dismissAfterDelay

    private final Handler main = new Handler(Looper.getMainLooper());
    private IBiometricSysuiCallback receiver;
    private PromptInfo info;
    private long requestId;
    private boolean biometric, shown, authenticated, ended, credentialAllowed, credential;
    private int user, credentialType;
    private long operationId;
    private LockPatternUtils lpu;
    private ContextThemeWrapper ui;   // the dialog's theme for its views (light or dark)
    private EditText password;
    private LockPatternView pattern;
    private View biometricView, page, optionsPage, titleRow, optionsTitle, logo, body;
    private List<FallbackOption> options;
    private int pending = -1;   // a dismissal before the dialog was shown (AuthContainerView: STATE_PENDING_DISMISS)
    private AlertDialog dialog;
    private TextView indicator;
    private String help = "", message = "";
    private final Runnable backToHelp = () -> show(help, false);
    private Messenger desktopKey;   // the broker's (ahl.DesktopKey): the credential is the desktop's key
    private View keyView;
    private CancellationSignal fingerprint;
    private static final int ASK_CONFIRM = 2, ASK_CANCEL = 4, NO_PASSWORD = 3, NOT_CONFIRMED = 4;   // ahl.DesktopKey's
    private boolean byPassword, askingPassword;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Bundle x = getIntent().getExtras();
        IBinder r = x == null ? null : x.getBinder("receiver");
        Messenger bar = x == null ? null : x.getParcelable("statusbar", Messenger.class);
        info = x == null ? null : x.getParcelable("prompt", PromptInfo.class);
        if (r == null || bar == null || info == null) { Log.w(DesktopOpen.TAG, "biometric prompt: not started by the system's bar"); ended = true; finish(); return; }
        receiver = IBiometricSysuiCallback.Stub.asInterface(r);
        CharSequence title = info.getTitle();   // the desktop's window title: the app's, else AOSP's default (else the app's label)
        setTaskDescription(new android.app.ActivityManager.TaskDescription(title != null && !title.toString().isBlank() ? title.toString()
                : getString(com.android.internal.R.string.biometric_dialog_default_title)));
        requestId = x.getLong("requestId");
        int[] sensors = x.getIntArray("sensorIds");
        biometric = sensors != null && sensors.length > 0;
        help = biometric ? getString(R.string.fingerprint_dialog_touch_sensor) : "";
        user = x.getInt("userId");
        operationId = x.getLong("operationId");
        lpu = new LockPatternUtils(this);
        credentialType = lpu.getCredentialTypeForUser(user);
        desktopKey = x.getParcelable("desktopKey", Messenger.class);
        credentialAllowed = x.getBoolean("credentialAllowed") && credentialType != LockPatternUtils.CREDENTIAL_TYPE_NONE;

        float dp = getResources().getDisplayMetrics().density;
        ui = new ContextThemeWrapper(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight);
        options = info.getFallbackOptions();
        LinearLayout content = column();
        content.setPadding((int) (24 * dp), (int) (8 * dp), (int) (24 * dp), 0);
        page = content;
        // the text scrolls where the window is too low, the sensor's icon and the credential's view stay
        LinearLayout texts = column();
        ScrollView scroll = new ScrollView(ui);
        scroll.addView(texts);
        content.addView(scroll, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        scroll.setId(R.id.scrollView);
        body = scroll;
        TextView sub = text(texts, first(info.getDeviceCredentialSubtitle(), info.getSubtitle()), android.R.attr.textAppearanceMedium);
        sub.setGravity(Gravity.CENTER_HORIZONTAL);
        sub.setId(R.id.subtitle);
        if (info.getContentView() != null) contentView(texts, info.getContentView(), dp);
        else {
            TextView d = text(texts, first(info.getDeviceCredentialDescription(), info.getDescription()), android.R.attr.textAppearanceSmall);
            d.setPadding(0, (int) (12 * dp), 0, 0);
            d.setId(R.id.description);
        }
        if (biometric) {
            ImageView icon = new ImageView(ui);
            icon.setImageResource(R.drawable.ic_fingerprint);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams((int) (64 * dp), (int) (64 * dp));
            lp.gravity = Gravity.CENTER_HORIZONTAL;
            lp.topMargin = (int) (16 * dp);
            content.addView(icon, lp);
            biometricView = icon;
        }
        credentialView(content, dp);
        indicator = text(content, "", android.R.attr.textAppearanceSmall);
        indicator.setGravity(Gravity.CENTER_HORIZONTAL);
        indicator.setVisibility(View.VISIBLE);
        indicator.setMinLines(1);

        // the credential alone with a list of the app: the list first (PromptSelectorInteractor.setPrompt: showBpWithoutIconForCredential)
        boolean listFirst = !biometric && info.getContentView() != null && !info.isContentViewMoreOptionsButtonUsed();
        boolean credentialAlone = credentialAllowed && !biometric && !listFirst;
        // the app's negative button, else the page of fallback options, "Use PIN" (the credential allowed), the only option, Cancel (PromptViewModel.negativeButtonState)
        CharSequence negative = info.getNegativeButtonText();
        boolean appsButton = negative != null && !TextUtils.isEmpty(negative.toString().trim());
        boolean toOptions = !appsButton && !credentialAlone && options.size() + (credentialAllowed ? 1 : 0) >= 2;
        boolean useCredential = !appsButton && !toOptions && credentialAllowed && !credentialAlone;
        boolean onlyOption = !appsButton && !credentialAllowed && options.size() == 1;
        LinearLayout pages = column();
        pages.addView(content);
        optionsPage(pages, dp);
        dialog = new AlertDialog.Builder(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight)
                .setCustomTitle(title(x.getString("opPackageName"), dp))
                .setView(pages)
                .setNegativeButton(appsButton ? negative : toOptions ? getString(R.string.biometric_dialog_fallback_button)
                        : useCredential ? getString(useLabel()) : onlyOption ? options.get(0).getText() : getString(android.R.string.cancel), null)
                // beside a credential alone (CredentialViewBinder's fallback button)
                .setNeutralButton(!credentialAlone || options.isEmpty() ? null
                        : options.size() == 1 ? options.get(0).getText() : getString(R.string.biometric_dialog_fallback_button), null)
                .setPositiveButton(desktopKey != null && credentialAllowed ? getString(R.string.key_try_again) : null, null)
                .setOnCancelListener(d -> userCanceled())   // Back, a tap outside (BiometricViewBinder's background)
                .create();
        dialog.setCanceledOnTouchOutside(true);
        WindowManager.LayoutParams lp = dialog.getWindow().getAttributes();
        lp.setTitle("BiometricPrompt");   // AuthContainerView's window
        lp.accessibilityTitle = info.getTitle();
        dialog.getWindow().setAttributes(lp);
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        dialog.setOnShowListener(d -> {
            // the ids of SystemUI's views, which tests of BiometricPrompt look for in the package config_biometric_prompt_ui_package names
            dialog.getButton(DialogInterface.BUTTON_NEGATIVE).setId(credential ? R.id.button_cancel : toOptions ? R.id.button_fallback
                    : useCredential ? R.id.button_use_credential : appsButton || onlyOption ? R.id.button_negative : R.id.button_cancel);
            dialog.getButton(DialogInterface.BUTTON_NEUTRAL).setId(R.id.fallback_button);
            // (its own listener: "Use PIN" switches the view, the dialog stays)
            dialog.getButton(DialogInterface.BUTTON_NEGATIVE).setOnClickListener(v -> {
                if (appsButton && !credential) dismissed(BiometricPrompt.DISMISSED_REASON_NEGATIVE);
                else if (toOptions && !credential) showOptions(true);
                else if (useCredential && !credential) useCredential();
                else if (onlyOption) option(0);
                else userCanceled();
            });
            if (dialog.getButton(DialogInterface.BUTTON_NEUTRAL) != null)
                dialog.getButton(DialogInterface.BUTTON_NEUTRAL).setOnClickListener(v -> { if (options.size() == 1) option(0); else showOptions(true); });
            if (dialog.getButton(DialogInterface.BUTTON_POSITIVE) != null) {   // the desktop's password again
                dialog.getButton(DialogInterface.BUTTON_POSITIVE).setVisibility(View.GONE);
                dialog.getButton(DialogInterface.BUTTON_POSITIVE).setOnClickListener(v -> confirmByPassword());
            }
            animatedIn();
        });
        dialog.show();
        if (credentialAlone) showCredential();   // the credential alone: its view at once (AuthContainerView)

        Messenger mine = new Messenger(new Handler(Looper.getMainLooper(), this::onMessage));
        Message m = Message.obtain(null, CONNECT);
        m.replyTo = mine;
        m.getData().putLong("requestId", requestId);
        try { bar.send(m); } catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: the bar: " + e); }
        Log.i(DesktopOpen.TAG, "biometric prompt: dialog for " + x.getString("opPackageName") + " (request " + requestId + ")");
    }

    private LinearLayout column() {
        LinearLayout l = new LinearLayout(ui);
        l.setOrientation(LinearLayout.VERTICAL);
        return l;
    }

    /** the credential's own text where the caller set one and only the credential is asked (BiometricPromptRequest.Credential) */
    private CharSequence first(CharSequence credentials, CharSequence s) { return credentials != null && !biometric && credentialAllowed ? credentials : s; }

    private static LinearLayout.LayoutParams centered(int size) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(size, size);
        lp.gravity = Gravity.CENTER_HORIZONTAL;
        return lp;
    }

    /** the logo, its description and the title; in their place the way back and "Verify another way" of the options' page */
    private View title(String opPackage, float dp) {
        LinearLayout all = column();
        all.setPadding((int) (24 * dp), (int) (24 * dp), (int) (24 * dp), 0);
        LinearLayout head = column(), l = column();
        logo(l, opPackage, dp);
        head.addView(l);
        logo = l;
        TextView t = text(head, first(info.getDeviceCredentialTitle(), info.getTitle()), android.R.attr.textAppearanceLarge);
        t.setGravity(Gravity.CENTER_HORIZONTAL);
        t.setAccessibilityHeading(true);
        t.setId(R.id.title);
        all.addView(titleRow = head);
        LinearLayout row = new LinearLayout(ui);
        row.setGravity(Gravity.CENTER_VERTICAL);
        ImageButton back = new ImageButton(ui, null, android.R.attr.borderlessButtonStyle);
        back.setImageResource(R.drawable.ic_arrow_back);
        back.setImageTintList(color(android.R.attr.textColorPrimary));
        back.setContentDescription(getString(R.string.accessibility_back));
        back.setOnClickListener(v -> showOptions(false));
        row.addView(back, new LinearLayout.LayoutParams((int) (48 * dp), (int) (48 * dp)));
        TextView way = text(row, getString(R.string.biometric_dialog_fallback_title), android.R.attr.textAppearanceLarge);
        way.setPadding((int) (8 * dp), 0, 0, 0);
        way.setAccessibilityHeading(true);
        row.setVisibility(View.GONE);
        all.addView(optionsTitle = row);
        return all;
    }

    private ColorStateList color(int attr) {
        TypedValue v = new TypedValue();
        ui.getTheme().resolveAttribute(attr, v, true);
        return v.resourceId != 0 ? ui.getColorStateList(v.resourceId) : ColorStateList.valueOf(v.data);
    }

    /** PromptViewModel's getUserBadgedLogoInfo: what the app set, else its icon and label (of the real caller behind Android's credential confirmation) */
    private void logo(LinearLayout parent, String opPackage, float dp) {
        String pkg = info.getRealCallerForConfirmDeviceCredentialActivity() != null
                ? info.getRealCallerForConfirmDeviceCredentialActivity().getPackageName() : opPackage;
        Drawable icon = info.getLogo() != null ? new BitmapDrawable(getResources(), info.getLogo()) : null;
        CharSequence label = info.getLogoDescription();
        try {
            PackageManager pm = getPackageManager();
            ApplicationInfo a = pm.getApplicationInfoAsUser(pkg, PackageManager.MATCH_DISABLED_COMPONENTS, user);
            if (icon == null) icon = pm.getUserBadgedIcon(pm.getApplicationIcon(a), UserHandle.of(user));
            if (TextUtils.isEmpty(label)) label = pm.getApplicationLabel(a);
        } catch (PackageManager.NameNotFoundException e) { Log.w(DesktopOpen.TAG, "biometric prompt: no logo of " + pkg); }
        if (icon != null) {
            ImageView i = new ImageView(ui);
            i.setImageDrawable(icon);
            i.setContentDescription(getString(R.string.biometric_dialog_logo));
            i.setId(R.id.logo);
            parent.addView(i, centered((int) (32 * dp)));
        }
        TextView t = text(parent, label, android.R.attr.textAppearanceSmall);
        t.setGravity(Gravity.CENTER_HORIZONTAL);
        t.setId(R.id.logo_description);
        t.setSingleLine();
        t.setEllipsize(TextUtils.TruncateAt.END);
        t.setPadding(0, (int) (8 * dp), 0, (int) (16 * dp));
    }

    /** BiometricCustomizedViewBinder: the app's description and the list or the button "More options" */
    private void contentView(LinearLayout parent, PromptContentView c, float dp) {
        LinearLayout box = column();
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = (int) (16 * dp);
        parent.addView(box, lp);
        if (c instanceof PromptContentViewWithMoreOptionsButton m) {
            text(box, cut(m.getDescription(), 225), android.R.attr.textAppearanceSmall);
            Button more = new Button(ui, null, android.R.attr.borderlessButtonStyle);
            more.setId(R.id.customized_view_more_options_button);
            more.setText(R.string.biometric_dialog_content_view_more_options_button);
            more.setOnClickListener(v -> dismissed(BiometricPrompt.DISMISSED_REASON_CONTENT_VIEW_MORE_OPTIONS));
            LinearLayout.LayoutParams b = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
            b.setMarginStart((int) (-12 * dp));   // its text in line with the description
            box.addView(more, b);
        } else if (c instanceof PromptVerticalListContentView l) {
            box.setBackground(round(com.android.internal.R.color.materialColorSurfaceContainerHighest, 28 * dp, 28 * dp));
            box.setPadding((int) (24 * dp), (int) (16 * dp), (int) (24 * dp), (int) (16 * dp));
            text(box, cut(l.getDescription(), 225), android.R.attr.textAppearanceMedium);
            for (PromptContentItem i : l.getListItems()) {
                CharSequence s = "";
                if (i instanceof PromptContentItemPlainText p) s = cut(p.getText(), PromptVerticalListContentView.getMaxEachItemCharacterNumber());
                else if (i instanceof PromptContentItemBulletedText p) {
                    SpannableString b = new SpannableString(cut(p.getText(), PromptVerticalListContentView.getMaxEachItemCharacterNumber()));
                    b.setSpan(new BulletSpan((int) (8.5f * dp), ui.getColor(com.android.internal.R.color.materialColorOnSurface), (int) Math.ceil(1.5f * dp)), 0, b.length(), 0);
                    s = b;
                }
                text(box, s, android.R.attr.textAppearanceSmall).setPadding(0, (int) (box.getChildCount() > 2 || !TextUtils.isEmpty(l.getDescription()) ? 12 * dp : 0), 0, 0);
            }
        }
    }

    private static String cut(String s, int max) { return s != null && s.length() > max ? s.substring(0, max - 3) + "..." : s; }

    private Drawable round(int color, float top, float bottom) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(ui.getColor(color));
        g.setCornerRadii(new float[] {top, top, top, top, bottom, bottom, bottom, bottom});
        return g;
    }

    /** BiometricPromptFallbackView: the credential, then the app's options */
    private void optionsPage(LinearLayout parent, float dp) {
        LinearLayout list = column();
        list.setPadding((int) (24 * dp), (int) (16 * dp), (int) (24 * dp), (int) (24 * dp));
        ScrollView scroll = new ScrollView(ui);
        scroll.addView(list);
        scroll.setVisibility(View.GONE);
        parent.addView(optionsPage = scroll);
        boolean c = credentialAllowed && (biometric || info.getContentView() != null && !info.isContentViewMoreOptionsButtonUsed());
        int n = options.size() + (c ? 1 : 0);
        if (c) optionRow(list, R.drawable.ic_password, getString(useLabel()), 0, n, dp, v -> useCredential());
        for (int i = 0; i < options.size(); i++) {
            final int k = i;
            optionRow(list, optionIcon(options.get(i).getIconType()), options.get(i).getText(), i + (c ? 1 : 0), n, dp, v -> option(k));
        }
    }

    private static int optionIcon(int type) {
        switch (type) {
            case BiometricManager.ICON_TYPE_PASSWORD: return R.drawable.ic_password;
            case BiometricManager.ICON_TYPE_QR_CODE: return R.drawable.ic_qr_code;
            case BiometricManager.ICON_TYPE_ACCOUNT: return com.android.internal.R.drawable.ic_account_circle;
            case BiometricManager.ICON_TYPE_SETTING: return com.android.internal.R.drawable.ic_settings_24dp;
            default: return R.drawable.ic_view_stream;
        }
    }

    private void optionRow(LinearLayout list, int icon, CharSequence s, int i, int n, float dp, View.OnClickListener l) {
        Button t = new Button(ui, null, 0);
        t.setText(s);
        TypedValue v = new TypedValue();
        if (ui.getTheme().resolveAttribute(android.R.attr.textAppearanceMedium, v, true)) t.setTextAppearance(v.resourceId);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = i == 0 ? 0 : (int) (2 * dp);
        list.addView(t, lp);
        Drawable d = ui.getDrawable(icon).mutate();
        d.setTint(ui.getColor(com.android.internal.R.color.materialColorOnSurfaceVariant));
        d.setBounds(0, 0, (int) (24 * dp), (int) (24 * dp));
        t.setCompoundDrawablesRelative(d, null, null, null);
        t.setCompoundDrawablePadding((int) (16 * dp));
        t.setGravity(Gravity.CENTER_VERTICAL);
        t.setPadding((int) (16 * dp), (int) (16 * dp), (int) (16 * dp), (int) (16 * dp));
        Drawable shape = round(com.android.internal.R.color.materialColorSurfaceContainerHighest, (i == 0 ? 28 : 4) * dp, (i == n - 1 ? 28 : 4) * dp);
        t.setBackground(new RippleDrawable(color(android.R.attr.colorControlHighlight), shape, null));
        t.setFocusable(true);
        t.setClickable(true);
        t.setOnClickListener(l);
    }

    private void option(int i) { dismissed(BiometricPrompt.DISMISSED_REASON_FALLBACK_OPTION_BASE + i); }

    private void showOptions(boolean on) { showOptions(on, true); }

    /** the options' page or back; tell: the sensor pauses and starts again with it (onSwitchToFallback, onSwitchToAuth) */
    private void showOptions(boolean on, boolean tell) {
        if (ended || authenticated) return;
        page.setVisibility(on ? View.GONE : View.VISIBLE);
        titleRow.setVisibility(on ? View.GONE : View.VISIBLE);
        optionsPage.setVisibility(on ? View.VISIBLE : View.GONE);
        optionsTitle.setVisibility(on ? View.VISIBLE : View.GONE);
        for (int b : new int[] {DialogInterface.BUTTON_NEGATIVE, DialogInterface.BUTTON_NEUTRAL})
            if (!TextUtils.isEmpty(dialog.getButton(b).getText())) dialog.getButton(b).setVisibility(on ? View.GONE : View.VISIBLE);
        if (password != null) getSystemService(InputMethodManager.class).hideSoftInputFromWindow(page.getWindowToken(), 0);
        if (!tell || !biometric) return;
        main.removeCallbacks(backToHelp);
        show(on ? "" : help, false);
        try { if (on) receiver.onPauseAuthentication(); else receiver.onResumeAuthentication(); }
        catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
    }

    private TextView text(LinearLayout parent, CharSequence s, int appearance) {
        TextView t = new TextView(ui);
        TypedValue v = new TypedValue();
        if (ui.getTheme().resolveAttribute(appearance, v, true)) t.setTextAppearance(v.resourceId);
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
        if (authenticated || credential) return;
        if (credentialAllowed && (error == BiometricConstants.BIOMETRIC_ERROR_LOCKOUT || error == BiometricConstants.BIOMETRIC_ERROR_LOCKOUT_PERMANENT)) {
            showCredential();   // the sensor locked out: the credential's view (animateToCredentialUI)
            return;
        }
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
        ui.getTheme().resolveAttribute(error ? android.R.attr.colorError : android.R.attr.textColorSecondary, v, true);
        if (v.resourceId != 0) indicator.setTextColor(ui.getColor(v.resourceId)); else indicator.setTextColor(v.data);
    }

    /** the user cancelled: AuthContainerView.onBackInvoked (the early event, then the dismissal) */
    private void userCanceled() {
        if (ended) return;
        if (!shown) { pending = BiometricPrompt.DISMISSED_REASON_USER_CANCEL; return; }
        try { receiver.onSystemEvent(BiometricConstants.BIOMETRIC_SYSTEM_EVENT_EARLY_USER_CANCEL); }
        catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
        dismissed(BiometricPrompt.DISMISSED_REASON_USER_CANCEL);
    }

    private int useLabel() {
        return credentialType == LockPatternUtils.CREDENTIAL_TYPE_PATTERN ? R.string.biometric_dialog_use_pattern
                : credentialType == LockPatternUtils.CREDENTIAL_TYPE_PASSWORD ? R.string.biometric_dialog_use_password : R.string.biometric_dialog_use_pin;
    }

    private int wrongLabel() {
        return credentialType == LockPatternUtils.CREDENTIAL_TYPE_PATTERN ? R.string.biometric_dialog_wrong_pattern
                : credentialType == LockPatternUtils.CREDENTIAL_TYPE_PASSWORD ? R.string.biometric_dialog_wrong_password : R.string.biometric_dialog_wrong_pin;
    }

    /** the credential's view (AuthCredentialPasswordView, AuthCredentialPatternView): hidden until it is shown */
    private void credentialView(LinearLayout content, float dp) {
        if (!credentialAllowed) return;
        if (desktopKey != null) {   // the desktop's key: the fingerprint of the desktop's reader confirms it
            ImageView icon = new ImageView(ui);
            icon.setImageResource(R.drawable.ic_fingerprint);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams((int) (64 * dp), (int) (64 * dp));
            lp.gravity = Gravity.CENTER_HORIZONTAL;
            lp.topMargin = (int) (16 * dp);
            icon.setVisibility(View.GONE);
            content.addView(icon, lp);
            keyView = icon;
            return;
        }
        if (credentialType == LockPatternUtils.CREDENTIAL_TYPE_PATTERN) {
            pattern = new LockPatternView(ui);
            pattern.setId(R.id.lockPattern);
            pattern.setOnPatternListener(new LockPatternView.OnPatternListener() {
                @Override public void onPatternStart() { show("", false); }
                @Override public void onPatternCleared() {}
                @Override public void onPatternCellAdded(java.util.List<LockPatternView.Cell> p) {}
                @Override public void onPatternDetected(java.util.List<LockPatternView.Cell> p) {
                    if (p.size() < LockPatternUtils.MIN_PATTERN_REGISTER_FAIL) { pattern.setDisplayMode(LockPatternView.DisplayMode.Wrong); show(getString(wrongLabel()), true); return; }
                    verify(LockscreenCredential.createPattern(p));
                }
            });
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams((int) (240 * dp), (int) (240 * dp));
            lp.gravity = Gravity.CENTER_HORIZONTAL;
            lp.topMargin = (int) (16 * dp);
            pattern.setVisibility(View.GONE);
            content.addView(pattern, lp);
            return;
        }
        password = new EditText(ui);
        password.setId(R.id.lockPassword);
        boolean pin = credentialType != LockPatternUtils.CREDENTIAL_TYPE_PASSWORD;
        password.setInputType(pin ? InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_VARIATION_PASSWORD
                : InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        password.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_FULLSCREEN);
        password.setGravity(Gravity.CENTER_HORIZONTAL);
        password.setOnEditorActionListener((v, action, event) -> {
            boolean enter = event != null && event.getKeyCode() == KeyEvent.KEYCODE_ENTER && event.getAction() == KeyEvent.ACTION_DOWN;
            if (action != EditorInfo.IME_ACTION_DONE && action != EditorInfo.IME_ACTION_NEXT && !enter) return false;
            if (password.isEnabled() && password.length() > 0) {
                verify(pin ? LockscreenCredential.createPin(password.getText()) : LockscreenCredential.createPassword(password.getText()));
            }
            return true;
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams((int) (200 * dp), LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.gravity = Gravity.CENTER_HORIZONTAL;
        lp.topMargin = (int) (16 * dp);
        password.setVisibility(View.GONE);
        content.addView(password, lp);
    }

    /** "Use PIN": BiometricService ends the sensor (onDeviceCredentialPressed), the credential's view shows */
    private void useCredential() {
        try { receiver.onDeviceCredentialPressed(); } catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
        showCredential();
    }

    private void showCredential() {
        if (credential || ended) return;
        if (optionsPage.getVisibility() == View.VISIBLE) showOptions(false, false);
        credential = true;
        main.removeCallbacks(backToHelp);
        if (biometricView != null) biometricView.setVisibility(View.GONE);
        logo.setVisibility(View.GONE);   // the credential's view has the title alone, and no list it has shown before (showTitleOnly)
        if (info.getContentView() != null && !info.isContentViewMoreOptionsButtonUsed()) body.setVisibility(View.GONE);
        dialog.getButton(DialogInterface.BUTTON_NEGATIVE).setText(android.R.string.cancel);
        dialog.getButton(DialogInterface.BUTTON_NEGATIVE).setId(R.id.button_cancel);
        dialog.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM);
        show("", false);
        if (desktopKey != null) { keyView.setVisibility(View.VISIBLE); confirmByFingerprint(); return; }
        View v = pattern != null ? pattern : password;
        v.setVisibility(View.VISIBLE);
        v.requestFocus();
        long deadline = lpu.getLockoutEndTime(user).toMillis();
        if (deadline > 0) countdown(deadline);
        Log.i(DesktopOpen.TAG, "biometric prompt: the device credential's view (request " + requestId + ")");
    }

    /** the desktop's key: the desktop's reader (FingerprintManager: fprintd through the HAL), then the broker's token */
    private void confirmByFingerprint() {
        FingerprintManager fm = getSystemService(FingerprintManager.class);
        if (fm == null || !fm.isHardwareDetected() || !fm.hasEnrolledFingerprints()) {
            Log.i(DesktopOpen.TAG, "biometric prompt: the desktop's key: no fingerprint to confirm it, the desktop's password (request " + requestId + ")");
            keyView.setVisibility(View.GONE);
            confirmByPassword();
            return;
        }
        help = getString(R.string.fingerprint_dialog_touch_sensor);
        show(help, false);
        fingerprint = new CancellationSignal();
        fm.authenticate(null, fingerprint, 0, new FingerprintManager.AuthenticationCallback() {
            @Override public void onAuthenticationSucceeded(FingerprintManager.AuthenticationResult r) {
                fingerprint = null;
                Log.i(DesktopOpen.TAG, "biometric prompt: the desktop's key: fingerprint matched (request " + requestId + ")");
                askToken();
            }
            @Override public void onAuthenticationFailed() { temporary(getString(com.android.internal.R.string.biometric_not_recognized)); }
            @Override public void onAuthenticationHelp(int code, CharSequence s) { if (s != null) temporary(s.toString()); }
            @Override public void onAuthenticationError(int code, CharSequence s) {
                fingerprint = null;
                if (code == BiometricConstants.BIOMETRIC_ERROR_CANCELED) return;
                Log.i(DesktopOpen.TAG, "biometric prompt: the desktop's key: the reader ended (" + code + ", " + s + "), the desktop's password (request " + requestId + ")");
                main.removeCallbacks(backToHelp);
                keyView.setVisibility(View.GONE);
                confirmByPassword();
            }
        }, main);
        Log.i(DesktopOpen.TAG, "biometric prompt: the desktop's key: waits for a fingerprint (request " + requestId + ")");
    }

    /** the desktop's key confirmed by the desktop user's own password: polkit's agent of the desktop asks (through the broker) */
    private void confirmByPassword() {
        if (askingPassword || ended) return;
        byPassword = askingPassword = true;
        dialog.getButton(DialogInterface.BUTTON_POSITIVE).setVisibility(View.GONE);
        show(getString(R.string.key_password), false);
        Log.i(DesktopOpen.TAG, "biometric prompt: the desktop's key: the desktop's password asked (request " + requestId + ")");
        askToken();
    }

    /** gatekeeper's token for the operation from the broker (ahl.DesktopKey ASK_CONFIRM), as verify's for a typed one; with
     *  byPassword after polkit's check of the desktop's password */
    private void askToken() {
        Message m = Message.obtain(null, ASK_CONFIRM);
        m.replyTo = new Messenger(new Handler(Looper.getMainLooper(), r -> {
            if (ended) return true;
            askingPassword = false;
            byte[] hat = r.getData().getByteArray("hat");
            if (r.arg1 == 1 && hat != null) {
                Log.i(DesktopOpen.TAG, "biometric prompt: credential confirmed with the desktop's key (request " + requestId + ")");
                dismissed(BiometricPrompt.DISMISSED_REASON_CREDENTIAL_CONFIRMED, hat);
            } else if (byPassword && r.arg2 == NO_PASSWORD) {
                show(getString(R.string.key_password_none), true);
            } else if (byPassword && r.arg2 == NOT_CONFIRMED) {
                show(getString(R.string.key_password_not_confirmed), true);
                dialog.getButton(DialogInterface.BUTTON_POSITIVE).setVisibility(View.VISIBLE);
            } else {
                show(getString(com.android.internal.R.string.biometric_error_generic), true);
                main.postDelayed(() -> dismissed(BiometricPrompt.DISMISSED_REASON_ERROR), BiometricPrompt.HIDE_DIALOG_DELAY);
            }
            return true;
        }));
        Bundle d = m.getData();
        d.putLong("requestId", requestId);
        d.putInt("userId", user);
        d.putLong("operationId", operationId);
        d.putBoolean("password", byPassword);
        try { desktopKey.send(m); } catch (RemoteException e) { show(getString(com.android.internal.R.string.biometric_error_generic), true); }
    }

    /** CredentialInteractor.verifyCredential: LockSettingsService, then gatekeeper's token for the operation (off the main thread) */
    private void verify(LockscreenCredential c) {
        setCredentialEnabled(false);
        new Thread(() -> {
            VerifyCredentialResponse r = lpu.verifyCredential(c, user, LockPatternUtils.VERIFY_FLAG_REQUEST_GK_PW_HANDLE);
            c.zeroize();
            byte[] hat = null;
            if (r.isMatched()) {
                lpu.userPresent(user);
                long handle = r.getGatekeeperPasswordHandle();
                hat = lpu.verifyGatekeeperPasswordHandle(handle, operationId, user).getGatekeeperHAT();
                lpu.removeGatekeeperPasswordHandle(handle);
            } else if (!r.hasTimeout()) lpu.reportFailedPasswordAttempt(user);
            final byte[] token = hat;
            main.post(() -> verified(r, token));
        }, "credential").start();
    }

    private void verified(VerifyCredentialResponse r, byte[] hat) {
        if (ended) return;
        if (r.isMatched() && hat != null) {
            Log.i(DesktopOpen.TAG, "biometric prompt: credential confirmed (request " + requestId + ")");
            dismissed(BiometricPrompt.DISMISSED_REASON_CREDENTIAL_CONFIRMED, hat);
            return;
        }
        if (password != null) password.setText("");
        if (pattern != null) pattern.setDisplayMode(LockPatternView.DisplayMode.Wrong);
        if (r.hasTimeout()) { countdown(android.os.SystemClock.elapsedRealtime() + r.getTimeout().toMillis()); return; }
        setCredentialEnabled(true);
        show(getString(wrongLabel()), true);
    }

    /** gatekeeper's timeout: "Too many incorrect attempts. Try again in N seconds." each second, then the view again */
    private void countdown(long deadline) {
        long left = deadline - android.os.SystemClock.elapsedRealtime();
        if (left <= 0) { setCredentialEnabled(true); show("", false); return; }
        setCredentialEnabled(false);
        show(getString(R.string.biometric_dialog_credential_too_many_attempts, (int) ((left + 999) / 1000)), true);
        main.postDelayed(() -> countdown(deadline), LockPatternUtils.FAILED_ATTEMPT_COUNTDOWN_INTERVAL_MS);
    }

    private void setCredentialEnabled(boolean on) {
        if (password != null) { password.setEnabled(on); if (on) password.requestFocus(); }
        if (pattern != null) { pattern.setEnabled(on); if (on) pattern.clearPattern(); }
    }

    private void dismissed(int reason) { dismissed(reason, null); }

    /** the end with an answer to BiometricService (AuthController.sendResultAndCleanUp) */
    private void dismissed(int reason, byte[] credentialAttestation) {
        if (ended) return;
        if (fingerprint != null) { fingerprint.cancel(); fingerprint = null; }
        if (askingPassword) cancelPassword();
        if (!shown) { pending = reason; return; }
        ended = true;
        main.removeCallbacksAndMessages(null);
        Log.i(DesktopOpen.TAG, "biometric prompt: dismissed (" + reason + ", request " + requestId + ")");
        try { receiver.onDialogDismissed(reason, credentialAttestation); } catch (RemoteException e) { Log.w(DesktopOpen.TAG, "biometric prompt: " + e); }
        finish();
    }

    /** the dialog ends while polkit's agent asks: the broker cancels the check (the agent's dialog goes) */
    private void cancelPassword() {
        askingPassword = false;
        Message m = Message.obtain(null, ASK_CANCEL);
        m.replyTo = new Messenger(new Handler(Looper.getMainLooper()));
        m.getData().putLong("requestId", requestId);
        try { desktopKey.send(m); } catch (RemoteException e) { /* gone */ }
    }

    /** gone without an answer (the desktop closed its window: the task removed; the system's dialogs closed): cancelled */
    @Override protected void onDestroy() {
        if (fingerprint != null) fingerprint.cancel();
        if (askingPassword) cancelPassword();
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
            pw.println(prefix + "  options: " + (optionsPage != null && optionsPage.getVisibility() == View.VISIBLE ? "shown " : "") + options.stream().map(o -> o.getText().toString()).toList());
        }
        if (dialog != null && dialog.getButton(DialogInterface.BUTTON_NEGATIVE) != null)
            pw.println(prefix + "  negative button: " + dialog.getButton(DialogInterface.BUTTON_NEGATIVE).getText());
        pw.println(prefix + "  message: " + message);
        pw.println(prefix + "  credential: " + (credential ? "shown" : credentialAllowed ? "allowed" : "no"));
        super.dump(prefix, fd, pw, args);
    }
}
