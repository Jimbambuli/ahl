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

/** The graphics card any app draws with, where the machine has several, how its frames reach the desktop, and the overlay of measured values in its window (AppConfig card, vsync, overlay, overlayshows). The rows follow the setting, also when Shift+F12 changes it. */
final class DisplayChoices extends ContentObserver {
    private static final List<String> VALUES = List.of("fps", "time", "cpu", "gpu", "ram"), NAMES = List.of("FPS", "Frametime", "CPU", "GPU", "RAM");
    private final MainActivity a;
    private final String pkg;
    private final LinearLayout card;
    private Bundle cards;   // the machine's (AppSettingsStore.cards), asked once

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
            if (cards == null) cards = a.settings.cards(pkg);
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
        graphicsCard(b.getString("card"));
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

    /** chosen: the id; null: the desktop's. One that is not there stays chosen. */
    private void graphicsCard(String chosen) {
        String[] ids = cards == null ? null : cards.getStringArray("ids"), names = cards == null ? null : cards.getStringArray("names");
        if (ids == null || names == null || ids.length < 2) return;
        names = names.clone();   // (made readable below)
        boolean[] processors = cards.getBooleanArray("processors");
        for (int i = 0; i < names.length; i++) if (processors != null) names[i] = cardName(a, names[i], processors[i]);
        String desktop = cards.getString("world");
        List<String> values = new ArrayList<>(), texts = new ArrayList<>();
        for (int i = 0; i < ids.length; i++) {
            // two of the same model: with their slots
            String name = names[i];
            for (int j = 0; j < ids.length; j++) if (j != i && names[j].equals(name)) { name += " (" + ids[i].substring(ids[i].indexOf('@') + 1) + ")"; break; }
            boolean its = ids[i].equals(desktop);
            values.add(its ? 0 : values.size(), its ? null : ids[i]);
            texts.add(its ? 0 : texts.size(), its ? a.getString(R.string.perf_card_desktop, name) : name);
        }
        int at = chosen == null || chosen.equals(desktop) ? 0 : values.indexOf(chosen);
        Ui.row(card, a.getString(R.string.perf_card), a.getString(at < 0 ? R.string.perf_card_gone : R.string.perf_card_hint), value(texts.get(Math.max(at, 0))),
                v -> new MaterialAlertDialogBuilder(a).setTitle(R.string.perf_card).setSingleChoiceItems(texts.toArray(new String[0]), at, (d, i) -> {
                    d.dismiss();
                    if (i != at) put("card", values.get(i));
                }).setNegativeButton(android.R.string.cancel, null).show()).setId(R.id.perf_card);
    }

    /** processor: the name is that of the processor, whose graphics has none of its own */
    static String cardName(android.content.Context c, String name, boolean processor) {
        return processor ? c.getString(R.string.perf_card_integrated, name) : name;
    }

    private TextView value(String s) {
        TextView t = Ui.text(a, s, com.google.android.material.R.attr.textAppearanceTitleSmall);
        t.setTextSize(15);
        t.setMaxWidth(Ui.dp(a, 170));
        t.setGravity(android.view.Gravity.END);
        return t;
    }
}
