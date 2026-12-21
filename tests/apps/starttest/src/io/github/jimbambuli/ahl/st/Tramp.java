package io.github.jimbambuli.ahl.st;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** A window-less activity that goes on to Main in its task and ends, as PackageInstaller's InstallStart does (window.sh: a start brought up by another app starts its next activity before its window is active). */
public class Tramp extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        startActivity(new Intent(this, Main.class));
        finish();
    }
}
