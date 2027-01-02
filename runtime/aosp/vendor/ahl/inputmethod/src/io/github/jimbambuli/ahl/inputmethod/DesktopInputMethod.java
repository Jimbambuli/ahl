package io.github.jimbambuli.ahl.inputmethod;

import android.inputmethodservice.InputMethodService;
import android.os.Binder;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Parcel;
import android.os.RemoteException;
import android.os.ServiceManager;
import android.text.InputType;
import android.util.Log;
import android.view.KeyEvent;
import android.view.inputmethod.CursorAnchorInfo;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.SurroundingText;
import android.window.CompatOnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;
import java.nio.charset.StandardCharsets;

/**
 * The world's input method: the desktop's text input for the focused editor. No
 * window of its own: the desktop's input method shows what it shows (its candidates, its panel, a virtual keyboard); keys
 * of the desktop's keyboard reach the app as they do without an input method (InputMethodService passes on what it does
 * not handle).
 * The broker's ahl.desktop_input (the system's uid only) is its side of the Wayland bridge's zwp_text_input_v3:
 *  - to the desktop: "on TYPE OPTIONS" when an editor starts input (EditorInfo's inputType and imeOptions), "off" when it
 *    ends, "text HEX CURSOR ANCHOR" the text around the cursor (UTF-8, hex; byte offsets; at most MAX_TEXT bytes; none for
 *    a password), "show" when the app asks for the keyboard, "hide" when Back closes it, "cursor X Y W H" the insertion marker on the display (CursorAnchorInfo, display pixels);
 *  - from the desktop: what the desktop's input method did, applied in text-input-v3's order (its done event): the preedit
 *    replaced, the bytes before and after the cursor deleted, the commit inserted, the new preedit as composing text with
 *    its cursor (APPLY);
 *  - whether the desktop's on-screen keyboard is open for the editor (KEYBOARD): Back closes it then, before the app gets one.
 * Nothing of the text is logged.
 */
public final class DesktopInputMethod extends InputMethodService {
    private static final String TAG = "AhlIme";
    private static final String SERVICE = "ahl.desktop_input";
    private static final int ATTACH = IBinder.FIRST_CALL_TRANSACTION, STATE = IBinder.FIRST_CALL_TRANSACTION + 1;
    static final int APPLY = IBinder.FIRST_CALL_TRANSACTION, KEYBOARD = IBinder.FIRST_CALL_TRANSACTION + 1;
    // the text around the cursor told to the desktop: text-input-v3 takes at most 4000 bytes in one message
    private static final int MAX_TEXT = 4000, AROUND = 1000;

    private Handler main;
    private boolean composing;   // a preedit of the desktop is the editor's composing text
    private boolean secret;      // the editor is a password's: its text is not told
    private boolean open;        // the desktop's on-screen keyboard is: Back is this input method's
    private String at = "";      // the editor's app and view
    private boolean closed;      // Back closed it: the editor has no input of the desktop's until the app asks for the keyboard
    private boolean registered;
    // Back of an app with OnBackInvokedCallback, before its own; one with KEYCODE_BACK has it after onKeyPreIme: onKeyDown
    private final CompatOnBackInvokedCallback back = this::close;

    private final Binder callback = new Binder() {
        @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code != APPLY && code != KEYBOARD) return super.onTransact(code, data, reply, flags);
            if (Binder.getCallingUid() != android.os.Process.SYSTEM_UID) throw new SecurityException("only the broker");
            if (code == KEYBOARD) {
                final boolean now = data.readBoolean(), callbacks = data.readBoolean();
                main.post(() -> open(now, callbacks));
                return true;
            }
            final int before = data.readInt(), after = data.readInt();
            final String commit = data.readString(), preedit = data.readString();
            final int begin = data.readInt(), end = data.readInt();
            main.post(() -> apply(before, after, commit, preedit, begin, end));
            return true;
        }
    };

    @Override public void onCreate() {
        super.onCreate();
        main = new Handler(Looper.getMainLooper());
        IBinder b = ServiceManager.getService(SERVICE);
        if (b == null) { Log.e(TAG, "no " + SERVICE + ": the desktop's text input does not reach the world"); return; }
        Parcel d = Parcel.obtain();
        try {
            d.writeStrongBinder(callback);
            b.transact(ATTACH, d, null, IBinder.FLAG_ONEWAY);
            Log.i(TAG, "attached to " + SERVICE);
        } catch (RemoteException e) {
            Log.e(TAG, "attach: " + e);
        } finally {
            d.recycle();
        }
    }

    private void tell(String line) {
        IBinder b = ServiceManager.getService(SERVICE);
        if (b == null) return;
        Parcel d = Parcel.obtain();
        try {
            d.writeString(line);
            b.transact(STATE, d, null, IBinder.FLAG_ONEWAY);
        } catch (RemoteException e) {
            Log.w(TAG, "state: " + e);
        } finally {
            d.recycle();
        }
    }

    // ---- no window: the desktop's input method has the user's view of the input

    @Override public boolean onEvaluateInputViewShown() { return false; }
    @Override public boolean onEvaluateFullscreenMode() { return false; }

    /** An app asks for the keyboard (the user tapped its field): the desktop is. Told to be hidden at once, which it is for
     *  Android (no window): else Android takes it for shown, and no later tap would get here. */
    @Override public boolean onShowInputRequested(int flags, boolean configChange) {
        if (!configChange) {
            if (closed) {
                closed = false;
                edit(getCurrentInputEditorInfo());
            } else tell("show");
            requestHideSelf(0);
        }
        return false;
    }

    // ---- Back closes the desktop's on-screen keyboard

    private void open(boolean now, boolean callbacks) {
        open = now && getCurrentInputStarted();
        if (registered == (open && callbacks)) return;
        registered = !registered;
        OnBackInvokedDispatcher d = getWindow().getOnBackInvokedDispatcher();
        if (registered) d.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, back);
        else d.unregisterOnBackInvokedCallback(back);
    }

    /** The app lets go of the callback when Android hides this input method, as onShowInputRequested asks for (InsetsController), and when an activity made again starts the input
     *  (InputMethodManager.finishInput): it gets it anew. */
    private void again() {
        if (!registered) return;
        open(true, false);
        open(true, true);
    }

    @Override public void hideWindow() {
        super.hideWindow();
        again();
    }

    @Override public boolean onKeyDown(int code, KeyEvent e) {
        if (code != KeyEvent.KEYCODE_BACK || !open) return super.onKeyDown(code, e);
        e.startTracking();
        return true;
    }

    @Override public boolean onKeyUp(int code, KeyEvent e) {
        if (code != KeyEvent.KEYCODE_BACK || !e.isTracking() || e.isCanceled()) return super.onKeyUp(code, e);
        close();
        return true;
    }

    private void close() {
        if (!open) return;
        Log.i(TAG, "Back closes the desktop's keyboard");
        open(false, false);
        closed = true;
        InputConnection ic = getCurrentInputConnection();
        if (composing && ic != null) ic.finishComposingText();
        composing = false;
        tell("hide");
    }

    // ---- the editor's state, to the desktop

    @Override public void onStartInput(EditorInfo a, boolean restarting) {
        super.onStartInput(a, restarting);
        composing = false;
        String field = a == null ? "" : a.packageName + " " + a.fieldId;
        closed &= restarting || field.equals(at);   // (the same one of an activity made again, whose keyboard stays closed)
        at = field;
        main.post(this::again);   // once the app to register it at is known
        if (a == null || a.inputType == InputType.TYPE_NULL) {   // no text editor (a view that takes keys only)
            Log.i(TAG, "input of " + (a == null ? "nothing" : a.packageName) + ": no text editor");
            tell("off");
            return;
        }
        secret = password(a.inputType);
        Log.i(TAG, "input of " + a.packageName + ": type 0x" + Integer.toHexString(a.inputType) + " options 0x"
                + Integer.toHexString(a.imeOptions) + (restarting ? " (restarted)" : ""));
        if (!closed) edit(a);
    }

    private void edit(EditorInfo a) {
        tell("on " + a.inputType + " " + a.imeOptions);
        InputConnection ic = getCurrentInputConnection();
        if (ic != null && !ic.requestCursorUpdates(InputConnection.CURSOR_UPDATE_IMMEDIATE | InputConnection.CURSOR_UPDATE_MONITOR))
            Log.i(TAG, "the editor gives no cursor position");
        around(ic);
    }

    @Override public void onFinishInput() {
        if (composing) Log.i(TAG, "input ends with a preedit");
        composing = false;
        open(false, false);   // here the app's window is still the one it was registered at
        tell("off");
        super.onFinishInput();
    }

    @Override public void onUpdateSelection(int oldStart, int oldEnd, int start, int end, int candidatesStart, int candidatesEnd) {
        super.onUpdateSelection(oldStart, oldEnd, start, end, candidatesStart, candidatesEnd);
        composing = candidatesStart >= 0 && candidatesEnd > candidatesStart;
        around(getCurrentInputConnection());
    }

    @Override public void onUpdateCursorAnchorInfo(CursorAnchorInfo i) {
        float x = i.getInsertionMarkerHorizontal(), top = i.getInsertionMarkerTop(), bottom = i.getInsertionMarkerBottom();
        if (Float.isNaN(x) || Float.isNaN(top) || Float.isNaN(bottom)) return;
        float[] p = {x, top, x, bottom};
        i.getMatrix().mapPoints(p);   // the editor's coordinates -> the screen's (the display's)
        tell("cursor " + Math.round(p[0]) + " " + Math.round(p[1]) + " 1 " + Math.max(1, Math.round(p[3] - p[1])));
    }

    /** the text around the cursor (none for a password, or when the editor does not give it) */
    private void around(InputConnection ic) {
        if (ic == null || secret) return;
        for (int n = AROUND; n > 0; n /= 2) {
            SurroundingText s = ic.getSurroundingText(n, n, 0);
            if (s == null) return;
            byte[] t = s.getText().toString().getBytes(StandardCharsets.UTF_8);
            if (t.length > MAX_TEXT) continue;
            int start = bytes(s.getText(), s.getSelectionStart()), end = bytes(s.getText(), s.getSelectionEnd());
            tell("text " + hex(t) + " " + end + " " + start);   // the cursor at the selection's end, the anchor at its start
            return;
        }
    }

    // ---- the desktop's input, to the editor

    /** text-input-v3's done: 1 the preedit replaced by the cursor, 2 the bytes before and after it deleted, 3 the commit
     *  inserted, 5 the new preedit as composing text, 6 its cursor */
    private void apply(int before, int after, String commit, String preedit, int begin, int end) {
        InputConnection ic = getCurrentInputConnection();
        if (ic == null) { Log.i(TAG, "the desktop's input: no editor"); return; }
        ic.beginBatchEdit();
        try {
            if (composing) ic.setComposingText("", 1);
            if (before > 0 || after > 0) {
                CharSequence b = before > 0 ? ic.getTextBeforeCursor(before, 0) : "", a = after > 0 ? ic.getTextAfterCursor(after, 0) : "";
                ic.deleteSurroundingText(chars(b, before, true), chars(a, after, false));
            }
            if (!commit.isEmpty()) ic.commitText(commit, 1);
            if (!preedit.isEmpty()) {
                ic.setComposingText(preedit, 1);
                int k = begin < 0 ? -1 : charsOf(preedit, begin), ke = end < 0 ? -1 : charsOf(preedit, end);
                if (k >= 0 && k < preedit.length()) {   // the preedit's cursor inside it: from the composing text's start
                    SurroundingText s = ic.getSurroundingText(0, 0, 0);
                    if (s != null) {
                        int at = s.getOffset() + s.getSelectionStart() - preedit.length();
                        ic.setSelection(at + k, at + Math.max(k, ke));
                    }
                }
            } else if (composing) {
                ic.finishComposingText();
            }
            composing = !preedit.isEmpty();
        } finally {
            ic.endBatchEdit();
        }
        Log.i(TAG, "the desktop's input: deleted " + before + "/" + after + " bytes, committed " + commit.length()
                + " chars, preedit " + preedit.length() + " chars");
    }

    // ---- UTF-8 lengths (text-input-v3 counts bytes, InputConnection chars)

    /** chars of t (the text before the cursor when before, else after it) that make the given number of UTF-8 bytes */
    static int chars(CharSequence t, int bytes, boolean before) {
        if (t == null) return 0;
        String s = t.toString();
        int n = 0, i = before ? s.length() : 0;
        while (n < bytes && (before ? i > 0 : i < s.length())) {
            int c = before ? s.codePointBefore(i) : s.codePointAt(i);
            n += utf8(c);
            i += before ? -Character.charCount(c) : Character.charCount(c);
        }
        return before ? s.length() - i : i;
    }

    /** chars of s's first UTF-8 bytes */
    static int charsOf(String s, int bytes) { return chars(s, bytes, false); }

    /** UTF-8 bytes of the first chars of t */
    static int bytes(CharSequence t, int chars) {
        return t.subSequence(0, Math.max(0, Math.min(chars, t.length()))).toString().getBytes(StandardCharsets.UTF_8).length;
    }

    static int utf8(int c) { return c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4; }

    static String hex(byte[] b) {
        StringBuilder s = new StringBuilder(b.length * 2);
        for (byte x : b) s.append(Character.forDigit((x >> 4) & 15, 16)).append(Character.forDigit(x & 15, 16));
        return s.toString();
    }

    /** a password's editor: its text is not told to the desktop */
    static boolean password(int t) {
        int c = t & InputType.TYPE_MASK_CLASS, v = t & InputType.TYPE_MASK_VARIATION;
        return c == InputType.TYPE_CLASS_TEXT && (v == InputType.TYPE_TEXT_VARIATION_PASSWORD || v == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
                || v == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD)
                || c == InputType.TYPE_CLASS_NUMBER && v == InputType.TYPE_NUMBER_VARIATION_PASSWORD;
    }
}
