package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;
import android.text.InputType;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.FileDescriptor;
import java.io.PrintWriter;

/**
 * The keyguard's bouncer while the desktop's keyring lacks the secret of the desktop's key (DesktopKeyguard, the broker's
 * answer RECOVER): the recovery code AHL Settings showed, sent to the broker (ahl.DesktopKey ASK_RECOVER), which unlocks the
 * user with it and makes a new desktop's key. Cancel, Back or the desktop closing the window: not confirmed, the user stays
 * locked. Only the keyguard starts it (not exported); its window is a dialog of the desktop as the credential prompt's.
 */
public final class DesktopKeyguardRecovery extends Activity {
    private static final int ASK_RECOVER = 3;   // ahl.DesktopKey's
    private static final long LINGER_MS = 3000;   // as DesktopKeyguardPrompt: the start it held up comes from its window
    private Messenger desktopKey;
    private AlertDialog dialog;
    private EditText code;
    private TextView message;
    private boolean ended, asking;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setTaskDescription(new android.app.ActivityManager.TaskDescription(getString(R.string.recovery_title)));   // the desktop's window title (else the app's label)
        desktopKey = getIntent().getParcelableExtra("desktopKey", Messenger.class);
        if (desktopKey == null || !DesktopKeyguard.locked(this)) { end(false); return; }
        float dp = getResources().getDisplayMetrics().density;
        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setPadding((int) (24 * dp), (int) (8 * dp), (int) (24 * dp), 0);
        TextView text = new TextView(this);
        appearance(text, android.R.attr.textAppearanceSmall);
        text.setText(R.string.recovery_text);
        content.addView(text);
        code = new EditText(this);
        code.setId(android.R.id.edit);
        code.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
                | InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD);
        code.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_FULLSCREEN);
        code.setHint("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX");
        code.setTypeface(android.graphics.Typeface.MONOSPACE);
        code.setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 14);   // the whole code in the field
        code.setFilters(new android.text.InputFilter[] {new android.text.InputFilter.AllCaps()});
        code.addTextChangedListener(new android.text.TextWatcher() {   // a new try: the last answer goes
            @Override public void beforeTextChanged(CharSequence t, int a, int b, int c) {}
            @Override public void onTextChanged(CharSequence t, int a, int b, int c) { if (!asking && message != null) show("", false); }
            @Override public void afterTextChanged(android.text.Editable e) {}
        });
        code.setOnEditorActionListener((v, action, event) -> {
            boolean enter = event != null && event.getKeyCode() == KeyEvent.KEYCODE_ENTER && event.getAction() == KeyEvent.ACTION_DOWN;
            if (action != EditorInfo.IME_ACTION_DONE && !enter) return false;
            send();
            return true;
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = (int) (16 * dp);
        content.addView(code, lp);
        message = new TextView(this);
        appearance(message, android.R.attr.textAppearanceSmall);
        message.setGravity(Gravity.CENTER_HORIZONTAL);
        message.setMinLines(1);
        content.addView(message);
        dialog = new AlertDialog.Builder(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight)
                .setTitle(R.string.recovery_title)
                .setView(content)
                .setNegativeButton(android.R.string.cancel, (d, w) -> end(false))
                .setPositiveButton(R.string.recovery_unlock, null)
                .setOnCancelListener(d -> end(false))
                .create();
        dialog.setCanceledOnTouchOutside(false);
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE);
        dialog.setOnShowListener(d -> {
            dialog.getButton(DialogInterface.BUTTON_POSITIVE).setOnClickListener(v -> send());   // the dialog stays for a wrong code
            code.requestFocus();
        });
        dialog.show();
        Log.i(DesktopOpen.TAG, "keyguard recovery: the recovery code's window");
    }

    private void appearance(TextView t, int attr) {
        TypedValue v = new TypedValue();
        if (getTheme().resolveAttribute(attr, v, true)) t.setTextAppearance(v.resourceId);
    }

    private void send() {
        if (asking || ended || code.length() == 0) return;
        asking = true;
        code.setEnabled(false);
        show(getString(R.string.recovery_checking), false);
        Message m = Message.obtain(null, ASK_RECOVER);
        m.replyTo = new Messenger(new Handler(Looper.getMainLooper(), this::answered));
        m.getData().putString("code", code.getText().toString());
        try { desktopKey.send(m); }
        catch (RemoteException e) { Log.w(DesktopOpen.TAG, "keyguard recovery: " + e); end(false); }
    }

    /** the broker's answer: arg1 1 unlocked (the keyguard is told by the broker too), else a wrong code */
    private boolean answered(Message r) {
        asking = false;
        if (ended) return true;
        if (r.arg1 == 1) {
            Log.i(DesktopOpen.TAG, "keyguard recovery: unlocked with the recovery code");
            tell(true);
            dialog.dismiss();
            new Handler(Looper.getMainLooper()).postDelayed(this::finish, LINGER_MS);
            return true;
        }
        Log.i(DesktopOpen.TAG, "keyguard recovery: a wrong recovery code");
        code.setText("");
        code.setEnabled(true);
        code.requestFocus();
        show(getString(R.string.recovery_wrong), true);
        return true;
    }

    private void show(String s, boolean error) {
        message.setText(s);
        TypedValue v = new TypedValue();
        getTheme().resolveAttribute(error ? android.R.attr.colorError : android.R.attr.textColorSecondary, v, true);
        if (v.resourceId != 0) message.setTextColor(getColor(v.resourceId)); else message.setTextColor(v.data);
    }

    @Override protected void onDestroy() {
        tell(false);   // gone without an answer (the desktop closed its window)
        if (dialog != null) { dialog.setOnCancelListener(null); dialog.dismiss(); }
        super.onDestroy();
    }

    private void end(boolean ok) { tell(ok); finish(); }

    private void tell(boolean ok) {
        if (ended) return;
        ended = true;
        DesktopKeyguard k = DesktopKeyguard.get();
        if (k != null) k.prompted(ok);
    }

    /** what the window shows (dumpsys activity) */
    @Override public void dump(String prefix, FileDescriptor fd, PrintWriter pw, String[] args) {
        pw.println(prefix + "recovery ended " + ended + " asking " + asking + " message: " + (message == null ? "" : message.getText()));
        super.dump(prefix, fd, pw, args);
    }
}
