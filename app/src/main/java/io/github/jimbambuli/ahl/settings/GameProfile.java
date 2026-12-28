package io.github.jimbambuli.ahl.settings;

import android.app.GameManager;
import android.os.Bundle;
import android.view.View;
import android.widget.LinearLayout;

import com.google.android.material.button.MaterialButton;
import com.google.android.material.button.MaterialButtonToggleGroup;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.text.NumberFormat;
import java.util.ArrayList;
import java.util.List;
import java.util.function.IntConsumer;

/** A game's profile (ahl.GameModes): Android's game modes, and the user's own with a limit in whole parts of the desktop's frame rate and a smaller picture. */
final class GameProfile {
    private static final int CUSTOM = 4;   // GameManager.GAME_MODE_CUSTOM (system API)
    private final MainActivity a;
    private final String pkg;
    private final LinearLayout card;

    GameProfile(MainActivity a, String pkg, LinearLayout card) {
        this.a = a;
        this.pkg = pkg;
        this.card = card;
        set(null);
    }

    private void set(Bundle change) {
        MainActivity.config.execute(() -> {
            Bundle b = a.settings.game(pkg, change);
            a.ui.post(() -> {
                if (!a.isDestroyed()) show(b);
            });
        });
    }

    private void set(int mode, int every, float scale) {
        Bundle b = new Bundle();
        b.putInt("mode", mode);
        b.putInt("every", every);
        b.putFloat("scale", scale);
        set(b);
    }

    private void show(Bundle b) {
        card.removeAllViews();
        if (b == null || !b.containsKey("mode")) {
            Ui.note(card, b == null ? a.getString(R.string.perf_no_modes) : a.getString(R.string.perf_no_game, PerformancePage.label(a, pkg)));
            return;
        }
        int mode = b.getInt("mode"), every = b.getInt("every");
        float scale = b.getFloat("scale"), rate = b.getFloat("rate");
        MaterialButtonToggleGroup g = new MaterialButtonToggleGroup(a);
        g.setId(R.id.perf_modes);
        g.setSingleSelection(true);
        g.setSelectionRequired(true);
        for (int m : new int[]{GameManager.GAME_MODE_BATTERY, GameManager.GAME_MODE_STANDARD, GameManager.GAME_MODE_PERFORMANCE, CUSTOM}) {
            MaterialButton x = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
            x.setId(View.generateViewId());
            x.setText(m == GameManager.GAME_MODE_BATTERY ? R.string.perf_mode_battery : m == GameManager.GAME_MODE_STANDARD ? R.string.perf_mode_standard
                    : m == CUSTOM ? R.string.perf_mode_own : R.string.page_performance);
            x.setMaxLines(1);
            x.setTextSize(13);
            x.setPadding(0, 0, 0, 0);
            g.addView(x, new LinearLayout.LayoutParams(0, -2, 1));
            if (m == mode) g.check(x.getId());
            x.setOnClickListener(v -> {
                if (m != mode) set(m, every, scale);
            });
        }
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.setMargins(Ui.dp(a, 16), 0, Ui.dp(a, 16), Ui.dp(a, 4));
        card.addView(g, lp);

        int[] parts = b.getIntArray("parts");
        String[] rates = new String[parts.length];
        int now = 0;
        for (int i = 0; i < parts.length; i++) {
            String fps = Math.round(rate / parts[i]) + " FPS";
            rates[i] = parts[i] == 1 ? a.getString(R.string.perf_rate_desktop, fps) : fps;
            if (parts[i] == every) now = i;
        }
        choice(R.id.perf_rate, R.string.perf_rate, null, rates, now, i -> set(CUSTOM, parts[i], scale));
        List<Float> scales = new ArrayList<>(List.of(1f, 0.9f, 0.8f, 0.7f, 0.6f, 0.5f));
        if (!scales.contains(scale)) scales.add(scale);
        choice(R.id.perf_scale, R.string.perf_scale, a.getString(R.string.perf_scale_hint), scales.stream().map(x -> NumberFormat.getPercentInstance().format(x)).toArray(String[]::new),
                scales.indexOf(scale), i -> set(CUSTOM, every, scales.get(i)));
    }

    private void choice(int id, int name, String hint, String[] names, int now, IntConsumer chosen) {
        android.widget.TextView value = Ui.text(a, names[now], com.google.android.material.R.attr.textAppearanceTitleSmall);
        value.setTextSize(15);
        Ui.row(card, a.getString(name), hint, value, v -> new MaterialAlertDialogBuilder(a).setTitle(name)
                .setSingleChoiceItems(names, now, (d, i) -> {
                    d.dismiss();
                    if (i != now) chosen.accept(i);
                }).setNegativeButton(android.R.string.cancel, null).show()).setId(id);
    }
}
