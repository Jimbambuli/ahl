package io.github.jimbambuli.ahl.background;

import android.widget.EditText;

/** A green page with a text field. Back moves the task to the back; the broadcast DIALOG opens a dialog, TO_BACK moves the task to the back. */
public class Main extends android.app.Activity {
    private final android.content.BroadcastReceiver asked = new android.content.BroadcastReceiver() {
        @Override public void onReceive(android.content.Context c, android.content.Intent i) {
            if (i.getAction().endsWith(".TO_BACK")) { log("toBack " + moveTaskToBack(true)); return; }
            android.app.AlertDialog d = new android.app.AlertDialog.Builder(Main.this).setTitle("Dialog").setMessage("open").create();
            d.setOnDismissListener(x -> log("dialog closed"));
            d.show();
            log("dialog open");
        }
    };
    EditText edit;

    void back() { log("back " + moveTaskToBack(true)); }

    void log(String s) { System.err.println("BGT " + getClass().getSimpleName() + " " + s + " task " + getTaskId()); }

    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        log("onCreate");
        edit = new EditText(this);
        edit.setSingleLine(true);
        edit.addTextChangedListener(new android.text.TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            public void onTextChanged(CharSequence s, int a, int b, int c) {}
            public void afterTextChanged(android.text.Editable e) { log("text \"" + e + "\""); }
        });
        android.widget.FrameLayout l = new android.widget.FrameLayout(this);
        l.setBackgroundColor(0xff20a040);
        l.addView(edit, new android.widget.FrameLayout.LayoutParams(-1, -2));
        setContentView(l);
        edit.requestFocus();
        getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::back);
        android.content.IntentFilter f = new android.content.IntentFilter(getPackageName() + ".DIALOG");
        f.addAction(getPackageName() + ".TO_BACK");
        registerReceiver(asked, f, RECEIVER_EXPORTED);
    }
    @Override protected void onStart() { super.onStart(); log("onStart"); }
    @Override protected void onStop() { super.onStop(); log("onStop"); }
    @Override protected void onDestroy() { unregisterReceiver(asked); super.onDestroy(); log("onDestroy"); }
}
