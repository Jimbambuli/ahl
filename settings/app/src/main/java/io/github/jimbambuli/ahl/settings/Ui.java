package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.content.Intent;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.card.MaterialCardView;
import com.google.android.material.divider.MaterialDivider;
import com.google.android.material.materialswitch.MaterialSwitch;

import java.util.function.Consumer;

/** Material 3 building blocks of the pages made in code: cards, rows, links to Android's pages. */
final class Ui {
    private Ui() {
    }

    static int dp(Context c, float v) {
        return Math.round(v * c.getResources().getDisplayMetrics().density);
    }

    static int size(Context c, int dimen) {
        return c.getResources().getDimensionPixelSize(dimen);
    }

    static int color(Context c, int attr) {
        TypedValue tv = new TypedValue();
        c.getTheme().resolveAttribute(attr, tv, true);
        return tv.data;
    }

    static TextView text(Context c, CharSequence s, int appearanceAttr) {
        TextView t = new TextView(c);
        t.setText(s);
        TypedValue tv = new TypedValue();
        c.getTheme().resolveAttribute(appearanceAttr, tv, true);
        t.setTextAppearance(tv.resourceId);
        return t;
    }

    static TextView secondary(Context c, CharSequence s) {
        TextView t = text(c, s, com.google.android.material.R.attr.textAppearanceBodyMedium);
        t.setTextColor(color(c, com.google.android.material.R.attr.colorOnSurfaceVariant));
        return t;
    }

    static NestedScrollView page(Context c) {
        NestedScrollView s = new NestedScrollView(c);
        LinearLayout column = new LinearLayout(c);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setPadding(dp(c, 16), 0, dp(c, 16), dp(c, 24));
        s.addView(column, new ViewGroup.LayoutParams(-1, -2));
        return s;
    }

    static LinearLayout column(NestedScrollView page) {
        return (LinearLayout) page.getChildAt(0);
    }

    static TextView heading(LinearLayout column, int title) {
        TextView t = heading(column.getContext());
        t.setText(title);
        column.addView(t);
        return t;
    }

    static TextView heading(Context c) {
        TextView t = text(c, "", com.google.android.material.R.attr.textAppearanceTitleSmall);
        t.setTextColor(color(c, androidx.appcompat.R.attr.colorPrimary));
        t.setPadding(dp(c, 16), size(c, R.dimen.heading_top), dp(c, 16), size(c, R.dimen.heading_bottom));
        return t;
    }

    static LinearLayout card(LinearLayout column) {
        Context c = column.getContext();
        MaterialCardView card = new MaterialCardView(c, null, com.google.android.material.R.attr.materialCardViewFilledStyle);
        card.setCardBackgroundColor(color(c, com.google.android.material.R.attr.colorSurfaceContainer));
        card.setRadius(size(c, R.dimen.card_corner));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.bottomMargin = size(c, R.dimen.card_gap);
        column.addView(card, lp);
        LinearLayout rows = new LinearLayout(c);
        rows.setOrientation(LinearLayout.VERTICAL);
        rows.setPadding(0, size(c, R.dimen.card_edge), 0, size(c, R.dimen.card_edge));
        card.addView(rows, new ViewGroup.LayoutParams(-1, -2));
        return rows;
    }

    private static void divide(LinearLayout card) {
        if (card.getChildCount() == 0) return;
        Context c = card.getContext();
        MaterialDivider d = new MaterialDivider(c);
        d.setDividerInsetStart(dp(c, 16));
        d.setDividerInsetEnd(dp(c, 16));
        card.addView(d, new LinearLayout.LayoutParams(-1, -2));
    }

    /** A thin line that sets the list's last rows apart. */
    static void line(LinearLayout nav) {
        Context c = nav.getContext();
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.setMargins(dp(c, 16), size(c, R.dimen.nav_line), dp(c, 16), size(c, R.dimen.nav_line));
        nav.addView(new MaterialDivider(c), lp);
    }

    /** A row: title, the line below it (or none), at the end the view end (or none); click null: only shows. */
    static LinearLayout row(LinearLayout card, CharSequence title, CharSequence summary, View end, View.OnClickListener click) {
        Context c = card.getContext();
        divide(card);
        LinearLayout r = new LinearLayout(c);
        r.setGravity(Gravity.CENTER_VERTICAL);
        r.setMinimumHeight(size(c, R.dimen.row));
        r.setPadding(dp(c, 16), size(c, R.dimen.row_pad), dp(c, 16), size(c, R.dimen.row_pad));
        LinearLayout texts = new LinearLayout(c);
        texts.setOrientation(LinearLayout.VERTICAL);
        TextView t = text(c, title, com.google.android.material.R.attr.textAppearanceBodyLarge);
        texts.addView(t);
        if (summary != null && summary.length() > 0) texts.addView(secondary(c, summary));
        r.addView(texts, new LinearLayout.LayoutParams(0, -2, 1));
        if (end != null) {
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
            lp.setMarginStart(dp(c, 16));
            r.addView(end, lp);
        }
        if (click != null) {
            TypedValue tv = new TypedValue();
            c.getTheme().resolveAttribute(android.R.attr.selectableItemBackground, tv, true);
            r.setBackgroundResource(tv.resourceId);
            r.setFocusable(true);
            r.setClickable(true);
            r.setOnClickListener(click);
        }
        card.addView(r, new LinearLayout.LayoutParams(-1, -2));
        return r;
    }

    static TextView fact(LinearLayout card, CharSequence name, CharSequence value) {
        Context c = card.getContext();
        divide(card);
        LinearLayout r = new LinearLayout(c);
        r.setOrientation(LinearLayout.VERTICAL);
        r.setPadding(dp(c, 16), size(c, R.dimen.row_pad), dp(c, 16), size(c, R.dimen.row_pad));
        r.addView(secondary(c, name));
        TextView v = text(c, value, com.google.android.material.R.attr.textAppearanceBodyLarge);
        v.setTextIsSelectable(true);
        r.addView(v);
        card.addView(r, new LinearLayout.LayoutParams(-1, -2));
        return v;
    }

    static TextView note(LinearLayout card, CharSequence s) {
        Context c = card.getContext();
        TextView t = secondary(c, s);
        t.setPadding(dp(c, 16), size(c, R.dimen.row_pad), dp(c, 16), size(c, R.dimen.row_pad));
        card.addView(t, new LinearLayout.LayoutParams(-1, -2));
        return t;
    }

    /** A row with a switch: a click on the row switches it; changed gets the new state. */
    static MaterialSwitch toggle(LinearLayout card, CharSequence title, CharSequence summary, boolean on, Consumer<Boolean> changed) {
        MaterialSwitch s = new MaterialSwitch(card.getContext());
        s.setChecked(on);
        s.setFocusable(false);
        s.setClickable(false);
        row(card, title, summary, s, v -> {  // the user's: setChecked by itself changes no setting
            s.setChecked(!s.isChecked());
            if (changed != null) changed.accept(s.isChecked());
        });
        s.setContentDescription(title);
        return s;
    }

    private static ImageView sign(Context c, int icon) {
        ImageView i = new ImageView(c);
        i.setImageResource(icon);
        i.setImageTintList(android.content.res.ColorStateList.valueOf(color(c, com.google.android.material.R.attr.colorOnSurfaceVariant)));
        i.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        return i;
    }

    static LinearLayout next(LinearLayout card, int id, CharSequence title, CharSequence summary, View.OnClickListener click) {
        LinearLayout r = row(card, title, summary, sign(card.getContext(), R.drawable.ic_chevron), click);
        if (id != 0) r.setId(id);
        return r;
    }

    /** A row that opens one of Android's own pages; null (no row) when the system lacks the page. */
    static LinearLayout android(MainActivity a, LinearLayout card, int id, CharSequence title, CharSequence summary, Intent page) {
        if (page.resolveActivity(a.getPackageManager()) == null) return null;
        LinearLayout r = row(card, title, summary, sign(a, R.drawable.ic_open_page), v -> a.openSystemPage(page));
        if (id != 0) r.setId(id);
        return r;
    }
}
