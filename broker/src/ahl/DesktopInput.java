package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;
import android.text.InputType;
import android.view.inputmethod.EditorInfo;
import java.nio.charset.StandardCharsets;

/**
 * The desktop's text input (owner's decision 18.12.2026, G6 way A; AHL 8.3 §7: text-input-v3, §9: Android's IME replaced by
 * the desktop's input). The world's only input method is AhlInputMethod's DesktopInputMethod (aosp/vendor/ahl/inputmethod,
 * a process of its own with the system's uid); InputMethodManagerService is unchanged and gives it the focused editor's InputConnection as to any IME.
 * This class joins it to the Wayland bridge's zwp_text_input_v3 (composer3), on the socket of the desktop's tasks
 * (DesktopTasks):
 *  - the input method attaches to ahl.desktop_input (apps do not find it: Broker.Sm.canFind "ahl."; only the system's uid
 *    may call it, the input method's) and tells the editor's state: "on TYPE OPTIONS" becomes the bridge's "ime on HINT PURPOSE" (text-input-v3's
 *    content type from the editor's inputType and imeOptions: content()), "off", "text HEX CURSOR ANCHOR" (the text around
 *    the cursor, UTF-8 in hex, byte offsets) and "cursor X Y W H" (the insertion marker, display pixels) go on as "ime ...";
 *    the bridge enables text input while an editor is on and a window of the world has the keyboard;
 *  - the bridge's "ime apply BEFORE AFTER COMMIT PREEDIT BEGIN END" (a done event: bytes to delete around the cursor, the
 *    commit and the preedit as UTF-8 in hex or "-", the preedit's cursor in bytes) goes to the input method, which applies
 *    it to the editor in text-input-v3's order.
 * Stylus and tablet input (zwp_tablet_v2): a named limit (owner's decision 18.12.2026), not here. Nothing of the text is logged.
 */
final class DesktopInput {
    private DesktopInput() {}

    static final String NAME = "ahl.desktop_input";
    private static final int ATTACH = IBinder.FIRST_CALL_TRANSACTION, STATE = IBinder.FIRST_CALL_TRANSACTION + 1;
    private static final int APPLY = IBinder.FIRST_CALL_TRANSACTION;   // DesktopInputMethod's callback
    // text-input-v3's content hints and purposes (text-input-unstable-v3.xml)
    static final int COMPLETION = 0x1, SPELLCHECK = 0x2, AUTO_CAPITALIZATION = 0x4, UPPERCASE = 0x10, TITLECASE = 0x20,
            HIDDEN_TEXT = 0x40, SENSITIVE_DATA = 0x80, MULTILINE = 0x200;
    static final int NORMAL = 0, DIGITS = 2, NUMBER = 3, PHONE = 4, URL = 5, EMAIL = 6, PERSON = 7, PASSWORD = 8, PIN = 9,
            DATE = 10, TIME = 11, DATETIME = 12;

    private static volatile IBinder ime;   // the input method's callback

    static void start() {
        Broker.SERVICES.put(NAME, new Service());
        D.log("desktop input: the world's input method (AhlInputMethod) and the desktop's text input (the Wayland bridge)");
    }

    /** ahl.desktop_input: the input method's attach and its editor's state; the system's uid only (the input method's) */
    static final class Service extends Binder {
        @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code != ATTACH && code != STATE) return super.onTransact(code, data, reply, flags);
            if (Binder.getCallingUid() != android.os.Process.SYSTEM_UID) throw new SecurityException("uid " + Binder.getCallingUid() + ": not the input method");
            if (code == ATTACH) {
                ime = data.readStrongBinder();
                D.log("desktop input: the input method attached");
            } else {
                state(data.readString());
            }
            return true;
        }
    }

    private static void state(String l) {
        if (l == null) return;
        String[] w = l.split(" ");
        if (w[0].equals("on") && w.length > 2) {
            int[] c = content(Integer.parseInt(w[1]), Integer.parseInt(w[2]));
            D.log("desktop input: an editor: hint 0x" + Integer.toHexString(c[0]) + " purpose " + c[1]);
            DesktopTasks.imeLine("ime on " + c[0] + " " + c[1]);
        } else if (w[0].equals("off")) {
            D.log("desktop input: no editor");
            DesktopTasks.imeLine("ime off");
        } else if ((w[0].equals("text") && w.length == 4) || (w[0].equals("cursor") && w.length == 5)) {
            DesktopTasks.imeLine("ime " + l);
        }
    }

    /** the bridge's line "ime apply ..." (DesktopTasks' connection) */
    static void line(String[] w) {
        if (!w[1].equals("apply") || w.length != 8) return;
        IBinder b = ime;
        if (b == null) { D.log("desktop input: the desktop's input, but no input method attached"); return; }
        Parcel d = Parcel.obtain();
        try {
            d.writeInt(Integer.parseInt(w[2]));
            d.writeInt(Integer.parseInt(w[3]));
            d.writeString(text(w[4]));
            d.writeString(text(w[5]));
            d.writeInt(Integer.parseInt(w[6]));
            d.writeInt(Integer.parseInt(w[7]));
            b.transact(APPLY, d, null, IBinder.FLAG_ONEWAY);
        } catch (RemoteException e) {
            D.warn("desktop input: " + e);
        } finally {
            d.recycle();
        }
    }

    /** a line of the bridge as it is logged: without the text */
    static String logged(String[] w) {
        if (w.length == 8 && w[1].equals("apply"))
            return "ime apply delete " + w[2] + "/" + w[3] + " bytes, commit " + bytes(w[4]) + " bytes, preedit " + bytes(w[5]) + " bytes";
        return "ime " + (w.length > 1 ? w[1] : "");
    }

    private static int bytes(String hex) { return hex.equals("-") ? 0 : hex.length() / 2; }

    /** UTF-8 in hex ("-": empty) */
    static String text(String hex) {
        if (hex.equals("-")) return "";
        byte[] b = new byte[hex.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(hex.substring(2 * i, 2 * i + 2), 16);
        return new String(b, StandardCharsets.UTF_8);
    }

    /** text-input-v3's content type {hint, purpose} of an editor's inputType and imeOptions */
    static int[] content(int type, int options) {
        int c = type & InputType.TYPE_MASK_CLASS, v = type & InputType.TYPE_MASK_VARIATION, hint = 0, purpose = NORMAL;
        if (c == InputType.TYPE_CLASS_TEXT) {
            switch (v) {
                case InputType.TYPE_TEXT_VARIATION_URI: purpose = URL; break;
                case InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS: case InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS: purpose = EMAIL; break;
                case InputType.TYPE_TEXT_VARIATION_PERSON_NAME: purpose = PERSON; break;
                case InputType.TYPE_TEXT_VARIATION_PASSWORD: case InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD:
                    purpose = PASSWORD; hint |= HIDDEN_TEXT | SENSITIVE_DATA; break;
                case InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD: purpose = PASSWORD; hint |= SENSITIVE_DATA; break;
                default: break;
            }
            if ((type & InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS) != 0) hint |= UPPERCASE;
            if ((type & InputType.TYPE_TEXT_FLAG_CAP_WORDS) != 0) hint |= TITLECASE;
            if ((type & InputType.TYPE_TEXT_FLAG_CAP_SENTENCES) != 0) hint |= AUTO_CAPITALIZATION;
            if ((type & InputType.TYPE_TEXT_FLAG_AUTO_CORRECT) != 0) hint |= SPELLCHECK;
            if ((type & InputType.TYPE_TEXT_FLAG_AUTO_COMPLETE) != 0) hint |= COMPLETION;
            if ((type & (InputType.TYPE_TEXT_FLAG_MULTI_LINE | InputType.TYPE_TEXT_FLAG_IME_MULTI_LINE)) != 0) hint |= MULTILINE;
            if ((type & InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS) != 0) hint &= ~(COMPLETION | SPELLCHECK);
        } else if (c == InputType.TYPE_CLASS_NUMBER) {
            if (v == InputType.TYPE_NUMBER_VARIATION_PASSWORD) { purpose = PIN; hint |= HIDDEN_TEXT | SENSITIVE_DATA; }
            else purpose = (type & (InputType.TYPE_NUMBER_FLAG_SIGNED | InputType.TYPE_NUMBER_FLAG_DECIMAL)) != 0 ? NUMBER : DIGITS;
        } else if (c == InputType.TYPE_CLASS_PHONE) {
            purpose = PHONE;
        } else if (c == InputType.TYPE_CLASS_DATETIME) {
            purpose = v == InputType.TYPE_DATETIME_VARIATION_DATE ? DATE : v == InputType.TYPE_DATETIME_VARIATION_TIME ? TIME : DATETIME;
        }
        if ((options & EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING) != 0) hint |= SENSITIVE_DATA;   // not to be learned
        return new int[] {hint, purpose};
    }
}
