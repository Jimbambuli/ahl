package io.github.jimbambuli.ahl.settings;

import android.database.ContentObserver;
import android.net.Uri;
import android.os.Bundle;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.materialswitch.MaterialSwitch;

import java.util.ArrayList;
import java.util.List;
import java.util.stream.Collectors;

/** How any app's frames reach the desktop, and the overlay of measured values in its window (AppConfig vsync, overlay, overlayshows). The rows follow the setting, also when Shift+F12 changes it. */
final class DisplayChoices extends ContentObserver {
    private static final List<String> VALUES = List.of("fps", "time", "cpu", "gpu", "ram"), NAMES = List.of("FPS", "Frametime", "CPU", "GPU", "RAM");
    private final MainActivity a;
    private final String pkg;
    private final LinearLayout card;

    DisplayChoices(MainActivity a, String pkg, LinearLayout card) {
        super(a.ui);
        this.a = a;
        this.pkg = pkg;
        this.card = card;
        card.addOnAttachStateChangeListener(new View.OnAttachStateChangeListener() {
            @Override
            public void onViewAttachedToWindow(View v) {
                a.settings.watch(DisplayChoices.this);
                read();
            }

            @Override
            public void onViewDetachedFromWindow(View v) {
                a.settings.unwatch(DisplayChoices.this);
            }
        });
    }

    @Override
    public void onChange(boolean self, Uri uri) {
        if (uri == null || pkg.equals(uri.getLastPathSegment())) read();
    }

    private void read() {
        MainActivity.config.execute(() -> {
            Bundle b = a.settings.all(pkg);
            a.ui.post(() -> {
                if (!a.isDestroyed() && b != null) show(b);
            });
        });
    }

    private void put(String key, String value) {
        MainActivity.config.execute(() -> a.settings.put(pkg, key, value));   // (its change comes back: onChange)
    }

    private void show(Bundle b) {
        card.removeAllViews();
        boolean fast = "fast".equals(b.getString("vsync"));
        String[] names = {a.getString(R.string.perf_vsync_on), a.getString(R.string.perf_vsync_fast)};
        String hint = a.getString(R.string.perf_vsync_hint);
        if (fast && b.getString("fps") != null) hint = a.getString(R.string.perf_vsync_limited);
        Ui.row(card, "VSync", hint, value(names[fast ? 1 : 0]), v -> new MaterialAlertDialogBuilder(a).setTitle("VSync")
                .setSingleChoiceItems(names, fast ? 1 : 0, (d, i) -> {
                    d.dismiss();
                    if (i != (fast ? 1 : 0)) put("vsync", i == 1 ? "fast" : null);
                }).setNegativeButton(android.R.string.cancel, null).show()).setId(R.id.perf_vsync);

        MaterialSwitch overlay = Ui.toggle(card, "Overlay", a.getString(R.string.perf_overlay_hint), "1".equals(b.getString("overlay")), on -> put("overlay", on ? "1" : null));
        overlay.setId(R.id.perf_overlay);

        String shows = b.getString("overlayshows");
        List<String> chosen = shows == null ? VALUES : List.of(shows.split(","));
        String now = VALUES.stream().filter(chosen::contains).map(x -> NAMES.get(VALUES.indexOf(x))).collect(Collectors.joining(", "));
        Ui.row(card, a.getString(R.string.perf_overlay_shows), a.getString(R.string.perf_overlay_shows_hint), value(now), v -> {
            boolean[] on = new boolean[VALUES.size()];
            for (int i = 0; i < on.length; i++) on[i] = chosen.contains(VALUES.get(i));
            new MaterialAlertDialogBuilder(a).setTitle(R.string.perf_overlay_shows)
                    .setMultiChoiceItems(NAMES.toArray(new String[0]), on, (d, i, x) -> on[i] = x)
                    .setPositiveButton(android.R.string.ok, (d, w) -> {
                        List<String> l = new ArrayList<>();
                        for (int i = 0; i < on.length; i++) if (on[i]) l.add(VALUES.get(i));
                        if (l.isEmpty()) put("overlay", null);   // nothing to show
                        else put("overlayshows", l.size() == VALUES.size() ? null : String.join(",", l));
                    }).setNegativeButton(android.R.string.cancel, null).show();
        }).setId(R.id.perf_overlay_shows);
    }

    private TextView value(String s) {
        TextView t = Ui.text(a, s, com.google.android.material.R.attr.textAppearanceTitleSmall);
        t.setTextSize(15);
        t.setMaxWidth(Ui.dp(a, 170));
        t.setGravity(android.view.Gravity.END);
        return t;
    }
}
