package io.github.jimbambuli.ahl.settings;

import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProviderInfo;
import android.content.Intent;
import android.os.Bundle;

import androidx.appcompat.app.AppCompatActivity;

/**
 * «Add widget» of the starter's menu, as a launcher adds one to its host: a new id of the starter's host, Android's widget
 * picker (AppWidgetManager.ACTION_APPWIDGET_PICK: Settings' AppWidgetPickActivity lists the providers and binds the
 * chosen one to that id), then the provider's configuration activity if it has one, then the widget's window. Backed out
 * anywhere: the id is deleted.
 */
public final class AddWidgetActivity extends AppCompatActivity {
    private static final int PICK = 1, CONFIGURE = 2;
    private int id = AppWidgetManager.INVALID_APPWIDGET_ID;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (state != null) {   // recreated while the picker or the configuration activity is open
            id = state.getInt("id", id);
            return;
        }
        id = Widgets.host(this).allocateAppWidgetId();
        try {
            startActivityForResult(new Intent(AppWidgetManager.ACTION_APPWIDGET_PICK)
                    .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id), PICK);
        } catch (android.content.ActivityNotFoundException e) {   // no widget picker in the system
            Widgets.host(this).deleteAppWidgetId(id);
            finish();
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        out.putInt("id", id);
    }

    @Override
    protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        AppWidgetProviderInfo p = result == RESULT_OK ? AppWidgetManager.getInstance(this).getAppWidgetInfo(id) : null;
        if (p == null) {        // backed out of the picker or the configuration, or nothing bound
            Widgets.host(this).deleteAppWidgetId(id);
        } else if (request == PICK && p.configure != null
                && (p.widgetFeatures & AppWidgetProviderInfo.WIDGET_FEATURE_CONFIGURATION_OPTIONAL) == 0) {
            Widgets.host(this).startAppWidgetConfigureActivityForResult(this, id, 0, CONFIGURE, null);
            return;
        } else {
            Widgets.open(this, id);
        }
        finish();
    }
}
