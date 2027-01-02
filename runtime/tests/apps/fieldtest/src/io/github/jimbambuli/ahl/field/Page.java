package io.github.jimbambuli.ahl.field;

import android.widget.EditText;
import android.widget.LinearLayout;

/** A search page: its text field has the focus as soon as it is there, and nothing saves its text (it has no id). Extra "leaves": after so many ms the focus goes; "takes": the field keeps Back for itself (onKeyPreIme). */
public class Page extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        System.err.println("PAGE onCreate");
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setFocusableInTouchMode(true);
        l.setPadding(0, 200, 0, 0);   // below the title, for a tap
        boolean takes = getIntent().getBooleanExtra("takes", false);
        EditText edit = new EditText(this) {
            @Override public boolean onKeyPreIme(int code, android.view.KeyEvent e) {
                if (code != android.view.KeyEvent.KEYCODE_BACK) return super.onKeyPreIme(code, e);
                if (e.getAction() == android.view.KeyEvent.ACTION_UP) System.err.println("PAGE Back before the input method");
                return takes || super.onKeyPreIme(code, e);
            }
        };
        edit.addTextChangedListener(new android.text.TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            public void onTextChanged(CharSequence s, int a, int b, int c) {}
            public void afterTextChanged(android.text.Editable e) { System.err.println("PAGE text \"" + e + "\""); }
        });
        l.addView(edit, new LinearLayout.LayoutParams(-1, -2));
        setContentView(l);
        edit.requestFocus();
        int leaves = getIntent().getIntExtra("leaves", 0);
        if (leaves > 0) edit.postDelayed(l::requestFocus, leaves);
    }

    @Override protected void onDestroy() {
        System.err.println("PAGE onDestroy");
        super.onDestroy();
    }
}
