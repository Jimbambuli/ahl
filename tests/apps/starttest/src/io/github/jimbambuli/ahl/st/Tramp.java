package io.github.jimbambuli.ahl.st;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** An activity without a window that goes on to Main in its task and ends, as PackageInstaller's InstallStart goes on to
 *  its question (window.sh: the app another app's start brings up starts its next activity before its window is active). */
public class Tramp extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        startActivity(new Intent(this, Main.class));
        finish();
    }
}
