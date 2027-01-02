package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;
import android.text.InputType;
import android.view.inputmethod.EditorInfo;
import java.nio.charset.StandardCharsets;

/** The desktop's text input (text-input-v3: Android's IME replaced by the desktop's input). The world's only input method is AhlInputMethod's DesktopInputMethod, which this class feeds with the Wayland bridge's text and editor state. */
final class DesktopInput {
    private DesktopInput() {}

    static final String NAME = "ahl.desktop_input";
    private static final int ATTACH = IBinder.FIRST_CALL_TRANSACTION, STATE = IBinder.FIRST_CALL_TRANSACTION + 1;
    private static final int APPLY = IBinder.FIRST_CALL_TRANSACTION, KEYBOARD = IBinder.FIRST_CALL_TRANSACTION + 1;
    // text-input-v3's content hints and purposes (text-input-unstable-v3.xml)
    static final int COMPLETION = 0x1, SPELLCHECK = 0x2, AUTO_CAPITALIZATION = 0x4, UPPERCASE = 0x10, TITLECASE = 0x20,
            HIDDEN_TEXT = 0x40, SENSITIVE_DATA = 0x80, MULTILINE = 0x200;
    static final int NORMAL = 0, DIGITS = 2, NUMBER = 3, PHONE = 4, URL = 5, EMAIL = 6, PERSON = 7, PASSWORD = 8, PIN = 9,
            DATE = 10, TIME = 11, DATETIME = 12;

    private static volatile IBinder ime;
    private static volatile boolean editor;
    private static volatile int editors;

    /** A text field of an app has the input: the desktop may show its on-screen keyboard for it */
    static boolean editor() { return editor; }

    /** How often a text field got the input: whether one had it since */
    static int editors() { return editors; }

    private static boolean open;   // what the input method was told last

    /** The input method takes Back while the desktop's on-screen keyboard is open for its editor, as on a device */
    static synchronized void keyboard() {
        boolean now = editor && DesktopTasks.keyboardOpen();
        IBinder b = ime;
        if (now == open || b == null) return;
        open = now;
        D.log("desktop input: the desktop's on-screen keyboard " + (now ? "open" : "closed"));
        Parcel d = Parcel.obtain();
        try {
            d.writeBoolean(now);
            d.writeBoolean(now && DesktopTasks.backCallbacks());
            b.transact(KEYBOARD, d, null, IBinder.FLAG_ONEWAY);
        } catch (RemoteException e) {
            D.warn("desktop input: " + e);
        } finally {
            d.recycle();
        }
    }

    static void start() {
        Broker.own(NAME, new Service());
        D.log("desktop input: the world's input method (AhlInputMethod) and the desktop's text input (the Wayland bridge)");
    }

    /** ahl.desktop_input: the input method's attach and its editor's state; the system's uid only */
    static final class Service extends Binder {
        @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code != ATTACH && code != STATE) return super.onTransact(code, data, reply, flags);
            if (Binder.getCallingUid() != android.os.Process.SYSTEM_UID) throw new SecurityException("uid " + Binder.getCallingUid() + ": not the input method");
            if (code == ATTACH) {
                synchronized (DesktopInput.class) { ime = data.readStrongBinder(); open = false; }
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
            editor = true;
            editors++;   // (one binder thread at a time: the input method's calls are oneway)
            int[] c = content(Integer.parseInt(w[1]), Integer.parseInt(w[2]));
            D.log("desktop input: an editor: hint 0x" + Integer.toHexString(c[0]) + " purpose " + c[1]);
            DesktopTasks.imeLine("ime on " + c[0] + " " + c[1]);
            keyboard();
        } else if (w[0].equals("off") || l.equals("hide")) {
            editor = false;
            D.log("desktop input: " + (l.equals("hide") ? "Back closes the desktop's on-screen keyboard" : "no editor"));
            if (l.equals("hide")) DesktopTasks.keyboardClosed();
            DesktopTasks.imeLine("ime off");
            keyboard();
        } else if (l.equals("show") || (w[0].equals("text") && w.length == 4) || (w[0].equals("cursor") && w.length == 5)) {
            DesktopTasks.imeLine("ime " + l);
        }
    }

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

    static String logged(String[] w) {
        if (w.length == 8 && w[1].equals("apply"))
            return "ime apply delete " + w[2] + "/" + w[3] + " bytes, commit " + bytes(w[4]) + " bytes, preedit " + bytes(w[5]) + " bytes";
        return "ime " + (w.length > 1 ? w[1] : "");
    }

    private static int bytes(String hex) { return hex.equals("-") ? 0 : hex.length() / 2; }

    static String text(String hex) {
        if (hex.equals("-")) return "";
        byte[] b = new byte[hex.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(hex.substring(2 * i, 2 * i + 2), 16);
        return new String(b, StandardCharsets.UTF_8);
    }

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
        if ((options & EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING) != 0) hint |= SENSITIVE_DATA;
        return new int[] {hint, purpose};
    }
}
