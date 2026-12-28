package io.github.jimbambuli.ahl.fix;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** A game's first activity, which starts the game in its task in its own place. */
public class Boot extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        startActivity(new Intent(this, Game.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TASK));
    }
}
