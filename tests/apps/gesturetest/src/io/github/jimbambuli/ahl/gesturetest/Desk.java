package io.github.jimbambuli.ahl.gesturetest;

import android.app.Activity;
import android.content.Context;
import android.os.Bundle;
import android.view.ContextMenu;
import android.view.Menu;
import android.view.MenuItem;
import android.view.MotionEvent;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;

/**
 * An app's page used with keyboard and mouse (touch.sh; the key D in Main opens it): an action bar with one item, two buttons and a text field.
 * Logs the focus (focus NAME touchmode B; the bar's item is "bar"), the hover over a button, its context menu, the text selected and each view's place.
 */
public final class Desk extends Activity {
    static final class Words extends EditText {
        Words(Context c) { super(c); }
        @Override protected void onSelectionChanged(int start, int end) {
            super.onSelectionChanged(start, end);
            if (start != end) Main.log("selection " + start + " " + end + " of " + length());
        }
    }

    static void place(View v, String name) {
        int[] at = new int[2];
        v.getLocationInWindow(at);
        Main.log("place " + name + " " + at[0] + " " + at[1] + " " + v.getWidth() + " " + v.getHeight());
    }

    private Button button(LinearLayout l, String name) {
        Button b = new Button(this);
        b.setText(name);
        b.setTag(name);
        l.addView(b);
        return b;
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setFitsSystemWindows(true);   // below the action bar (edge to edge from target SDK 35 on)
        Button first = button(l, "first"), second = button(l, "second");
        first.setOnHoverListener((v, e) -> {
            if (e.getActionMasked() != MotionEvent.ACTION_HOVER_MOVE) Main.log("hover first " + MotionEvent.actionToString(e.getActionMasked()));
            return false;
        });
        registerForContextMenu(second);
        Words words = new Words(this);
        words.setSingleLine();
        words.setText("alpha beta gamma");
        words.setTag("words");
        l.addView(words, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        setContentView(l);
        l.getViewTreeObserver().addOnGlobalFocusChangeListener((old, now) -> {
            if (now != null) Main.log("focus " + (now.getTag() instanceof String ? now.getTag() : now.getClass().getSimpleName().equals("ActionMenuItemView") ? "bar" : now.getClass().getSimpleName()) + " touchmode " + now.isInTouchMode());
        });
        l.post(() -> {
            place(first, "first");
            place(second, "second");
            place(words, "words");
            Main.log("desk ready");
        });
    }

    @Override public boolean onCreateOptionsMenu(Menu m) {
        m.add("Act").setShowAsAction(MenuItem.SHOW_AS_ACTION_ALWAYS);
        return true;
    }

    @Override public void onCreateContextMenu(ContextMenu m, View v, ContextMenu.ContextMenuInfo i) {
        Main.log("context menu of " + v.getTag());
        m.add("One");
    }
}
