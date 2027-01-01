package io.github.jimbambuli.ahl.field;

import android.widget.EditText;
import android.widget.LinearLayout;

/** A search page: its text field has the focus as soon as it is there, and nothing saves its text (it has no id). Extra "leaves": after so many ms the focus goes. */
public class Page extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        System.err.println("PAGE onCreate");
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setFocusableInTouchMode(true);
        EditText edit = new EditText(this);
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
}
