package io.github.jimbambuli.ahl.settings;

import android.content.pm.LauncherApps;
import android.content.pm.PackageManager;
import android.content.pm.ShortcutInfo;
import android.os.Bundle;

import androidx.appcompat.app.AppCompatActivity;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

/** The default launcher's confirmation of a pin request: «Add» accepts a shortcut (the system gives it a menu entry). */
public final class PinActivity extends AppCompatActivity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        LauncherApps.PinItemRequest r = getSystemService(LauncherApps.class).getPinItemRequest(getIntent());
        if (r == null || !r.isValid() || state != null) {
            finish();
            return;
        }
        ShortcutInfo s = r.getShortcutInfo();
        new MaterialAlertDialogBuilder(this)
                .setMessage(getString(R.string.pin_shortcut_q, s.getShortLabel(), appLabel(s.getPackage())))
                .setPositiveButton(R.string.pin_add, (d, w) -> {
                    r.accept();
                    finish();
                })
                .setNegativeButton(android.R.string.cancel, (d, w) -> finish())
                .setOnCancelListener(d -> finish()).show();
    }

    private CharSequence appLabel(String pkg) {
        try {
            return getPackageManager().getApplicationInfo(pkg, 0).loadLabel(getPackageManager());
        } catch (PackageManager.NameNotFoundException e) {
            return pkg;
        }
    }
}
