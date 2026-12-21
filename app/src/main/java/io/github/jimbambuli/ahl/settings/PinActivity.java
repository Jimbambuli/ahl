package io.github.jimbambuli.ahl.settings;

import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProviderInfo;
import android.content.pm.LauncherApps;
import android.content.pm.PackageManager;
import android.content.pm.ShortcutInfo;
import android.os.Bundle;

import androidx.appcompat.app.AppCompatActivity;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

/** The default launcher's confirmation of a pin request: «Add» accepts a shortcut (the system gives it a menu entry) or binds a widget to our host and opens its window. */
public final class PinActivity extends AppCompatActivity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        LauncherApps.PinItemRequest r = getSystemService(LauncherApps.class).getPinItemRequest(getIntent());
        if (r == null || !r.isValid() || state != null) {
            finish();
            return;
        }
        PackageManager pm = getPackageManager();
        String message;
        if (r.getRequestType() == LauncherApps.PinItemRequest.REQUEST_TYPE_SHORTCUT) {
            ShortcutInfo s = r.getShortcutInfo();
            message = getString(R.string.pin_shortcut_q, s.getShortLabel(), appLabel(s.getPackage()));
        } else {
            AppWidgetProviderInfo p = r.getAppWidgetProviderInfo(this);
            message = getString(R.string.pin_widget_q, p.loadLabel(pm), appLabel(p.provider.getPackageName()));
        }
        new MaterialAlertDialogBuilder(this)
                .setMessage(message)
                .setPositiveButton(R.string.pin_add, (d, w) -> {
                    accept(r);
                    finish();
                })
                .setNegativeButton(android.R.string.cancel, (d, w) -> finish())
                .setOnCancelListener(d -> finish()).show();
    }

    private void accept(LauncherApps.PinItemRequest r) {
        if (r.getRequestType() == LauncherApps.PinItemRequest.REQUEST_TYPE_SHORTCUT) {
            r.accept();
            return;
        }
        AppWidgetProviderInfo p = r.getAppWidgetProviderInfo(this);
        int id = Widgets.host(this).allocateAppWidgetId();
        if (!AppWidgetManager.getInstance(this).bindAppWidgetIdIfAllowed(id, p.getProfile(), p.provider, r.getExtras())) {
            Widgets.host(this).deleteAppWidgetId(id);
            return;
        }
        Bundle extras = new Bundle();
        extras.putInt(AppWidgetManager.EXTRA_APPWIDGET_ID, id);
        if (r.accept(extras)) Widgets.open(this, id);
        else Widgets.host(this).deleteAppWidgetId(id);
    }

    private CharSequence appLabel(String pkg) {
        try {
            return getPackageManager().getApplicationInfo(pkg, 0).loadLabel(getPackageManager());
        } catch (PackageManager.NameNotFoundException e) {
            return pkg;
        }
    }
}
