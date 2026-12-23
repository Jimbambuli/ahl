package io.github.jimbambuli.ahl.settings;

import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProviderInfo;
import android.content.Intent;
import android.os.Bundle;

import androidx.appcompat.app.AppCompatActivity;

/** «Add widget»: allocates a host id, runs Android's widget picker, then the provider's configuration activity if any, then opens the window. Backed out anywhere: the id is deleted. */
public final class AddWidgetActivity extends AppCompatActivity {
    private static final int PICK = 1, CONFIGURE = 2;
    private int id = AppWidgetManager.INVALID_APPWIDGET_ID;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (state != null) {
            id = state.getInt("id", id);
            return;
        }
        id = Widgets.host(this).allocateAppWidgetId();
        try {
            startActivityForResult(new Intent(AppWidgetManager.ACTION_APPWIDGET_PICK)
                    .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id), PICK);
        } catch (android.content.ActivityNotFoundException e) {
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
        if (p == null) {  // backed out of the picker or configuration, or nothing bound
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
