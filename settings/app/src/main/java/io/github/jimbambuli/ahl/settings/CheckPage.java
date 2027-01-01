package io.github.jimbambuli.ahl.settings;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.res.ColorStateList;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * What AHL cannot do on this computer, and why, a line each; a tap opens the rest. The runtime looks (`ahl check`), this has the user's language. A function that the desktop
 * or its portal lacks is a line of its own. What is well is in the report alone.
 */
final class CheckPage extends Page {
    /** A function of the desktop: what its lack is called (a protocol of the compositor, an interface of the portal), its name; for a protocol what does not work without. */
    private record Function(String protocol, int name, int without) {
    }

    private static final Function[] WINDOWS = {
            new Function("xdg_wm_base", R.string.pause_hidden, R.string.check_wayland_pause),
            new Function("xdg_activation", R.string.check_feature_focus, R.string.check_wayland_focus),
            new Function("zwp_text_input", R.string.check_feature_input, R.string.check_wayland_input),
            new Function("zwp_pointer_constraints", R.string.check_feature_mouse, R.string.check_wayland_mouse),
            new Function("zwp_relative_pointer", R.string.check_feature_mouse, R.string.check_wayland_mouse),
            new Function("wl_data_device", R.string.check_feature_drag, R.string.check_wayland_drag)};
    private static final Function[] PORTALS = {
            new Function("FileChooser", R.string.check_feature_files, 0),
            new Function("OpenURI", R.string.desktop_links, 0),
            new Function("ScreenCast", R.string.check_feature_screen, 0),
            new Function("Camera", R.string.devices_camera, 0),
            new Function("Location", R.string.location, 0),
            new Function("Print", R.string.check_feature_print, 0),
            new Function("Settings", R.string.display_dark_theme, 0),
            new Function("Usb", R.string.check_feature_usb, 0)};
    CheckPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_check;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.check_title);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        Ui.note(Ui.card(column), a.getString(R.string.check_running));
        PerformancePage.measure.execute(() -> {
            Bundle r = a.settings.check(a.getPackageName());
            String[] shown = r == null ? null : r.getStringArray("shown"), lines = r == null ? null : r.getStringArray("lines");
            a.ui.post(() -> {
                if (a.isDestroyed() || a.page() != this) return;
                column.removeAllViews();
                if (shown == null || lines == null || shown.length < 2) Ui.note(Ui.card(column), a.getString(R.string.check_none));
                else fill(column, shown, lines);
            });
        });
        return page;
    }

    /** Each a head, then STATE POINT CASE ARG SENTENCE (English) MEND NAME, tabs between; lines, without personal data, are for the report. */
    private void fill(LinearLayout column, String[] shown, String[] lines) {
        List<Limit> limits = new ArrayList<>();
        for (int i = 1; i < shown.length; i++) {
            String[] f = shown[i].split("\t", -1);
            if (f.length != 7 || f[0].equals("good")) continue;
            if (f[2].equals("less") && f[1].equals("portals")) portal(limits, f);
            else if (f[2].equals("less") && f[1].equals("wayland")) windows(limits, f);
            else limits.add(limit(f));
        }
        LinearLayout card = Ui.card(column);
        for (boolean mendable : new boolean[] {true, false})
            for (Limit l : limits) if (l.mendable == mendable) show(card, l);
        if (limits.isEmpty()) {
            ImageView sign = new ImageView(a);
            sign.setImageResource(R.drawable.ic_step_done);
            sign.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            Ui.row(card, a.getString(R.string.check_no_limits), null, sign, null).setId(R.id.check_no_limits);
        }
        String report = report(lines);
        MaterialButton copy = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        copy.setId(R.id.check_copy);
        copy.setText(R.string.check_copy);
        copy.setOnClickListener(v -> {
            a.getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("AHL", report));
            a.message(a.getString(R.string.trouble_log_copied));
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.topMargin = Ui.dp(a, 8);
        column.addView(copy, lp);
        Ui.note(column, a.getString(R.string.check_copy_text));
    }

    private static String report(String[] lines) {
        StringBuilder report = new StringBuilder(lines[0]);
        for (String state : new String[] {"missing", "limited", "good"})
            for (int i = 1; i < lines.length; i++) {
                String[] f = lines[i].split("\t", -1);
                if (f.length == 7 && f[0].equals(state)) report.append('\n').append(f[0]).append("  ").append(f[1]).append(": ").append(f[4]);
            }
        return report.toString();
    }

    /** mendable: the user can do something about it. */
    private record Limit(String title, String cause, String details, boolean mendable) {
    }

    /** One without a text of its own (what this version does not know): the runtime's. */
    private Limit limit(String[] f) {
        String cause = text("check_short_" + f[1] + "_" + f[5], text("check_short_" + f[1], f[6], f[6]), f[6]);
        String details = text("check_" + f[1] + "_" + f[5], text("check_" + f[1] + "_" + f[2], f[4], f[3]), f[3]);
        boolean none = f[1].equals("wayland") && f[2].equals("lacks") || f[1].equals("video") && (f[5].equals("card") || f[5].equals("driver"));
        return new Limit(text("check_" + f[1], f[1]), cause, details, !none);
    }

    /** NAME of the desktop's portal: PACKAGE and for each interface of ARG whether that can be had: absent (install it), idle (it is installed), no. */
    private void portal(List<Limit> limits, String[] f) {
        String[] lacks = f[3].split(", "), states = f[6].split(" ");
        for (int i = 0; i < lacks.length; i++)
            for (Function u : PORTALS) {
                if (!lacks[i].equals(u.protocol)) continue;
                String state = i + 1 < states.length ? states[i + 1] : "no", details = a.getString(R.string.check_portals_less, lacks[i]);
                switch (state) {
                    case "absent" -> limits.add(new Limit(a.getString(u.name), a.getString(R.string.check_absent, states[0]),
                            details + " " + a.getString(R.string.check_package, states[0]), true));
                    case "idle" -> limits.add(new Limit(a.getString(u.name), a.getString(R.string.check_idle, states[0]), a.getString(R.string.check_part_idle, states[0]), true));
                    default -> limits.add(new Limit(a.getString(u.name), a.getString(R.string.check_short_unsupported), details, false));
                }
            }
    }

    private void windows(List<Limit> limits, String[] f) {
        Map<Integer, List<String>> missing = new LinkedHashMap<>();   // (two protocols can be one function)
        Map<Integer, String> without = new HashMap<>();
        for (String protocol : f[3].split(" (?!v\\d)"))   // ("xdg_wm_base v6" is one)
            for (Function u : WINDOWS)
                if (protocol.startsWith(u.protocol)) {
                    missing.computeIfAbsent(u.name, n -> new ArrayList<>()).add(protocol);
                    without.put(u.name, a.getString(u.without));
                }
        // KWin and Mutter tell a window that it is hidden since these versions
        String since = f[6].equals("KDE") ? "Plasma 6" : f[6].equals("GNOME") ? "GNOME 45" : null;
        missing.forEach((name, protocols) -> {
            String details = without.get(name);
            if (protocols.contains("xdg_wm_base v6") && since != null) details += " " + a.getString(R.string.check_wayland_since, since);
            details += " " + a.getString(R.string.check_parts, String.join(", ", protocols));
            limits.add(new Limit(a.getString(name), a.getString(R.string.check_short_unsupported), details, false));
        });
    }

    private void show(LinearLayout card, Limit l) {
        TextView details = Ui.secondary(a, l.details);
        details.setId(R.id.check_details);
        details.setPadding(0, Ui.dp(a, 8), 0, 0);
        details.setVisibility(View.GONE);
        ImageView sign = new ImageView(a);
        sign.setImageResource(R.drawable.ic_expand);
        sign.setImageTintList(ColorStateList.valueOf(Ui.color(a, com.google.android.material.R.attr.colorOnSurfaceVariant)));
        sign.setContentDescription(a.getString(R.string.perf_details));
        LinearLayout row = Ui.row(card, l.title, l.cause, sign, v -> {
            boolean open = details.getVisibility() != View.VISIBLE;
            if (open) {   // the arrow stays where it is while the row grows
                LinearLayout.LayoutParams place = (LinearLayout.LayoutParams) sign.getLayoutParams();
                place.gravity = Gravity.TOP;
                place.topMargin = sign.getTop() - v.getPaddingTop();
                sign.setLayoutParams(place);
            }
            details.setVisibility(open ? View.VISIBLE : View.GONE);
            sign.setRotation(open ? 180 : 0);
        });
        row.setId(R.id.check_row);
        ((LinearLayout) row.getChildAt(0)).addView(details);
        row.setAccessibilityDelegate(new View.AccessibilityDelegate() {
            @Override
            public void onInitializeAccessibilityNodeInfo(View v, AccessibilityNodeInfo info) {
                super.onInitializeAccessibilityNodeInfo(v, info);
                info.addAction(details.getVisibility() == View.VISIBLE ? AccessibilityAction.ACTION_COLLAPSE : AccessibilityAction.ACTION_EXPAND);
            }

            @Override
            public boolean performAccessibilityAction(View v, int action, Bundle args) {
                boolean ours = action == AccessibilityNodeInfo.ACTION_EXPAND || action == AccessibilityNodeInfo.ACTION_COLLAPSE;
                return ours ? v.performClick() : super.performAccessibilityAction(v, action, args);
            }
        });
    }

    private String text(String name, String none, Object... args) {
        int id = a.getResources().getIdentifier(name, "string", a.getPackageName());
        return id == 0 ? none : a.getString(id, args);
    }
}
