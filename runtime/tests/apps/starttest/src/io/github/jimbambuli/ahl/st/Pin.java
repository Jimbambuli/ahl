package io.github.jimbambuli.ahl.st;

import android.app.Activity;
import android.content.pm.LauncherApps;
import android.os.Bundle;

/** In the starter app's place: the default launcher's pin confirmation (CONFIRM_PIN_SHORTCUT), accepted at once as a user would. */
public class Pin extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        LauncherApps.PinItemRequest r = getSystemService(LauncherApps.class).getPinItemRequest(getIntent());
        if (r == null) { Starter.log("pin no request"); finish(); return; }
        Starter.log("pin shortcut " + r.getShortcutInfo().getId() + " " + r.getShortcutInfo().getShortLabel() + " valid " + r.isValid() + " accepted " + r.accept());
        finish();
    }
}
