package io.github.jimbambuli.ahl.settings;

import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Typeface;
import android.net.Uri;
import android.text.format.DateUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.content.FileProvider;
import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.List;

/** One recording as a card that can be saved or shared as a picture; without one, all of them. */
final class RecordingPage extends Page {
    private final Recording r;

    RecordingPage(MainActivity activity, Recording recording) {
        super(activity);
        r = recording;
    }

    @Override
    int id() {
        return R.id.shown_recording;
    }

    @Override
    CharSequence title() {
        return a.getString(r == null ? R.string.perf_history : R.string.perf_recording);
    }

    /** A line of the history: when and how long, average and 1 % low. */
    static void row(MainActivity a, LinearLayout rows, Recording r, boolean app) {
        TextView v = Ui.text(a, number(r.average) + " · " + number(r.low), com.google.android.material.R.attr.textAppearanceTitleSmall);
        v.setTextSize(15);
        v.setContentDescription(a.getString(R.string.perf_average) + " " + number(r.average) + ", " + a.getString(R.string.perf_low) + " " + number(r.low));
        String day = DateUtils.getRelativeTimeSpanString(r.begun, System.currentTimeMillis(), DateUtils.DAY_IN_MILLIS, DateUtils.FORMAT_SHOW_DATE).toString();
        String when = day + ", " + PerformancePage.time(r.seconds);
        Ui.row(rows, app ? PerformancePage.label(a, r.pkg) : when, app ? when : null, v, x -> a.push(new RecordingPage(a, r)));
    }

    private static String number(float v) {
        return Float.isNaN(v) ? "–" : PerformancePage.number(v, 0);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        if (r == null) {
            List<Recording> l = Recording.all(a);
            LinearLayout card = Ui.card(column);
            for (Recording x : l) row(a, card, x, true);
            if (l.isEmpty()) Ui.note(card, a.getString(R.string.perf_no_history));
            return page;
        }
        column.addView(card(), new LinearLayout.LayoutParams(-1, -2));
        LinearLayout buttons = new LinearLayout(a);
        buttons.setPadding(0, Ui.dp(a, 12), 0, 0);
        button(buttons, R.id.recording_save, R.string.perf_save, com.google.android.material.R.attr.materialButtonStyle, v -> a.saveFile(picture(), name(), R.string.perf_save, R.string.perf_saved, R.string.perf_not_saved));
        button(buttons, R.id.recording_share, R.string.perf_share, com.google.android.material.R.attr.materialButtonOutlinedStyle, v -> share());
        button(buttons, R.id.recording_delete, R.string.perf_delete, com.google.android.material.R.attr.borderlessButtonStyle, v -> {
            Recording.delete(a, r);
            a.close(this);
        });
        column.addView(buttons);
        return page;
    }

    private void button(LinearLayout row, int id, int text, int style, View.OnClickListener click) {
        MaterialButton b = new MaterialButton(a, null, style);
        b.setId(id);
        b.setText(text);
        b.setOnClickListener(click);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.setMarginEnd(Ui.dp(a, 8));
        row.addView(b, lp);
    }

    private View card() {
        LinearLayout holder = new LinearLayout(a);
        holder.setOrientation(LinearLayout.VERTICAL);
        LinearLayout c = Ui.card(holder);
        View card = holder.getChildAt(0);
        holder.removeView(card);
        c.setPadding(Ui.dp(a, 24), Ui.dp(a, 20), Ui.dp(a, 24), Ui.dp(a, 20));

        LinearLayout head = new LinearLayout(a);
        head.setGravity(Gravity.CENTER_VERTICAL);
        ImageView icon = new ImageView(a);
        try {
            icon.setImageDrawable(a.getPackageManager().getApplicationIcon(r.pkg));
        } catch (android.content.pm.PackageManager.NameNotFoundException e) {
            icon.setImageDrawable(a.getPackageManager().getDefaultActivityIcon());
        }
        head.addView(icon, new LinearLayout.LayoutParams(Ui.dp(a, 48), Ui.dp(a, 48)));
        LinearLayout names = new LinearLayout(a);
        names.setOrientation(LinearLayout.VERTICAL);
        names.setPadding(Ui.dp(a, 14), 0, 0, 0);
        TextView name = Ui.text(a, PerformancePage.label(a, r.pkg), com.google.android.material.R.attr.textAppearanceHeadlineSmall);
        name.setTextSize(24);
        name.setTypeface(Typeface.create(name.getTypeface(), 700, false));
        names.addView(name);
        names.addView(Ui.secondary(a, DateUtils.formatDateTime(a, r.begun, DateUtils.FORMAT_SHOW_DATE | DateUtils.FORMAT_SHOW_TIME | DateUtils.FORMAT_SHOW_YEAR)
                + " · " + PerformancePage.time(r.seconds)));
        head.addView(names);
        c.addView(head);

        Tiles t = new Tiles(a, 8, w -> w >= 640 ? 7 : w >= 420 ? 4 : 2);
        figure(t, R.string.perf_average, r.average, "FPS", 0, true);
        figure(t, R.string.perf_low, r.low, "FPS", 0, true);
        figure(t, R.string.perf_latency, r.latency, "ms", 0, false);
        figure(t, R.string.perf_gpu, r.gpu, "%", 0, false);
        figure(t, R.string.perf_cpu, r.cpu, "%", 0, false);
        figure(t, R.string.perf_temperature, r.temp, "°C", 0, false);
        figure(t, R.string.perf_power, r.power, "W", 0, false);
        LinearLayout.LayoutParams tl = new LinearLayout.LayoutParams(-1, -2);
        tl.setMargins(0, Ui.dp(a, 20), 0, Ui.dp(a, 12));
        c.addView(t, tl);

        Curve curve = new Curve(a, "FPS", 220, PerformancePage.first(a));
        float[] v = new float[r.fps.length * 2];
        float most = 0;
        for (int i = 0; i < r.fps.length; i++) {
            v[2 * i] = r.fps.length < 2 ? 1 : i / (r.fps.length - 1f);
            v[2 * i + 1] = r.fps[i];
            most = Math.max(most, r.fps[i]);
        }
        float top = Curve.round(Math.max(1, most * 0.98f));
        curve.set(top, new float[]{top / 4, top / 2, top * 3 / 4, top}, v);
        c.addView(curve, new LinearLayout.LayoutParams(-1, Ui.dp(a, 220)));
        TextView by = Ui.secondary(a, "AHL " + a.ahlVersion());
        by.setTextSize(12);
        by.setPadding(0, Ui.dp(a, 10), 0, 0);
        c.addView(by);
        return card;
    }

    private void figure(Tiles t, int name, float v, String unit, int digits, boolean strong) {
        if (Float.isNaN(v)) return;
        LinearLayout f = new LinearLayout(a);
        f.setOrientation(LinearLayout.VERTICAL);
        TextView n = Ui.text(a, PerformancePage.number(v, digits) + " " + unit, com.google.android.material.R.attr.textAppearanceHeadlineSmall);
        n.setTextSize(22);
        n.setTypeface(Typeface.create(n.getTypeface(), 700, false));
        if (strong) n.setTextColor(PerformancePage.first(a));
        f.addView(n);
        TextView l = Ui.secondary(a, a.getString(name));
        l.setTextSize(13);
        f.addView(l);
        t.add(f, 1);
    }

    /** The card as a PNG, always as wide, on the page's ground. */
    private byte[] picture() {
        View v = card();
        int w = Ui.dp(a, 900), edge = Ui.dp(a, 24);
        v.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
        v.layout(0, 0, w, v.getMeasuredHeight());
        Bitmap b = Bitmap.createBitmap(w + 2 * edge, v.getHeight() + 2 * edge, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(b);
        c.drawColor(Ui.color(a, com.google.android.material.R.attr.colorSurface));
        c.translate(edge, edge);
        v.draw(c);
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        b.compress(Bitmap.CompressFormat.PNG, 100, o);
        return o.toByteArray();
    }

    private String name() {
        return PerformancePage.label(a, r.pkg) + " " + new java.text.SimpleDateFormat("yyyy-MM-dd HH.mm", java.util.Locale.ROOT).format(r.begun) + ".png";
    }

    private void share() {
        File f = new File(a.getCacheDir(), "shared/" + name().replace('/', '_'));
        f.getParentFile().mkdirs();
        try (FileOutputStream o = new FileOutputStream(f)) {
            o.write(picture());
        } catch (IOException e) {
            a.message(a.getString(R.string.perf_not_saved, f.getName()));
            return;
        }
        Uri u = FileProvider.getUriForFile(a, a.getPackageName() + ".files", f);
        Intent i = new Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, u).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        i.setClipData(android.content.ClipData.newRawUri(null, u));
        a.startActivity(Intent.createChooser(i, null));
    }
}
