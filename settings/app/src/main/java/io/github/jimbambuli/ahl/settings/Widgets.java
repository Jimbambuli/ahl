package io.github.jimbambuli.ahl.settings;

import android.app.ActivityOptions;
import android.appwidget.AppWidgetHost;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProviderInfo;
import android.content.Context;
import android.content.Intent;
import android.graphics.Rect;
import android.net.Uri;

/** The starter as the desktop's widget host: one window per widget, shown again after a session restart. */
final class Widgets {
    static final int HOST_ID = 1024;
    private static AppWidgetHost host;

    private Widgets() {
    }

    static synchronized AppWidgetHost host(Context c) {
        if (host == null) host = new AppWidgetHost(c.getApplicationContext(), HOST_ID);
        return host;
    }

    static void open(Context c, int id) {
        AppWidgetProviderInfo info = AppWidgetManager.getInstance(c).getAppWidgetInfo(id);
        if (info == null) {
            host(c).deleteAppWidgetId(id);
            return;
        }
        Intent i = new Intent(c, WidgetActivity.class).setData(Uri.parse("appwidget:" + id))
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NEW_DOCUMENT | Intent.FLAG_ACTIVITY_MULTIPLE_TASK);
        float dp = c.getResources().getDisplayMetrics().density;
        int w = info.targetCellWidth > 0 ? Math.max(info.minWidth, info.targetCellWidth * 80) : info.minWidth;  // 80 dp per cell, as a phone's grid
        int h = info.targetCellHeight > 0 ? Math.max(info.minHeight, info.targetCellHeight * 80) : info.minHeight;
        ActivityOptions o = ActivityOptions.makeBasic().setLaunchBounds(new Rect(0, 0, Math.round(Math.max(w, 40) * dp), Math.round(Math.max(h, 40) * dp)));
        c.startActivity(i, o.toBundle());
    }

    static void restore(Context c) {
        for (int id : host(c).getAppWidgetIds()) {
            if (!WidgetActivity.isOpen(id)) open(c, id);
        }
    }
}
