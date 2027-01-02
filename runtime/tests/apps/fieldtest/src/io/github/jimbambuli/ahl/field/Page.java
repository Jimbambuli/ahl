package io.github.jimbambuli.ahl.field;

import android.widget.EditText;
import android.widget.LinearLayout;

/** A search page: its text field has the focus as soon as it is there, and nothing saves its text (it has no id). Extra "leaves": after so many ms the focus goes; a second field is below it; "takes": the fields keep Back for themselves (onKeyPreIme). */
public class Page extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        System.err.println("PAGE onCreate");
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setFocusableInTouchMode(true);
        l.setPadding(0, 200, 0, 0);   // below the title, for a tap
        EditText edit = field(), second = field();
        l.addView(edit, new LinearLayout.LayoutParams(-1, -2));
        l.addView(second, new LinearLayout.LayoutParams(-1, -2));
        setContentView(l);
        edit.requestFocus();
        registerReceiver(again, new android.content.IntentFilter(getPackageName() + ".RECREATE"), RECEIVER_EXPORTED);
        int leaves = getIntent().getIntExtra("leaves", 0);
        if (leaves > 0) edit.postDelayed(l::requestFocus, leaves);
    }

    private final android.content.BroadcastReceiver again = new android.content.BroadcastReceiver() {
        @Override public void onReceive(android.content.Context c, android.content.Intent i) { recreate(); }
    };

    private final class Field extends EditText {
        final boolean takes = getIntent().getBooleanExtra("takes", false);

        Field() { super(Page.this); }

        @Override public boolean onKeyPreIme(int code, android.view.KeyEvent e) {
            if (code != android.view.KeyEvent.KEYCODE_BACK) return super.onKeyPreIme(code, e);
            if (e.getAction() == android.view.KeyEvent.ACTION_UP) System.err.println("PAGE Back before the input method");
            return takes || super.onKeyPreIme(code, e);
        }
    }

    private EditText field() {
        EditText edit = new Field();
        edit.addTextChangedListener(new android.text.TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            public void onTextChanged(CharSequence s, int a, int b, int c) {}
            public void afterTextChanged(android.text.Editable e) { System.err.println("PAGE text \"" + e + "\""); }
        });
        return edit;
    }

    @Override protected void onDestroy() {
        if (isFinishing()) System.err.println("PAGE onDestroy");
        unregisterReceiver(again);
        super.onDestroy();
    }
}
