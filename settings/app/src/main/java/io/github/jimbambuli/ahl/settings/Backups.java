package io.github.jimbambuli.ahl.settings;

import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Messenger;
import android.text.format.DateFormat;
import android.text.format.Formatter;
import android.widget.FrameLayout;
import android.widget.LinearLayout;

import com.google.android.material.checkbox.MaterialCheckBox;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.util.Date;
import java.util.List;
import java.util.function.Consumer;

/** Everything in one file, and back. AHL ends for it: the desktop's dialog picks the file first, the outcome is told once AHL is back. */
final class Backups {
    private Backups() {
    }

    /** The rows of the page Storage; again: shows them anew. */
    static void rows(MainActivity a, LinearLayout card, Bundle state, Runnable again) {
        if (state == null) return;   // not here (an older runtime)
        Ui.next(card, R.id.backup_all, a.getString(R.string.backup_all), a.getString(R.string.backup_all_text), v -> back(a));
        Ui.next(card, R.id.restore_all, a.getString(R.string.restore_all), a.getString(R.string.restore_all_text), v -> pick(a, true, true));
        List<String> kept = state.getStringArrayList("earliers");
        long[] sizes = state.getLongArray("sizes");
        for (int i = 0; kept != null && i < kept.size(); i++) {
            String name = kept.get(i);
            Ui.next(card, i == 0 ? R.id.restore_kept : 0, a.getString(R.string.restore_kept),
                    Formatter.formatShortFileSize(a, sizes != null && i < sizes.length ? sizes[i] : 0), v -> delete(a, name, again));
        }
    }

    private static void back(MainActivity a) {
        MainActivity.config.execute(() -> {
            Bundle key = a.settings.desktopKey(a.getPackageName());
            String code = key == null || !"desktop".equals(key.getString("state")) ? null : key.getString("code");
            a.ui.post(() -> {
                if (a.isDestroyed()) return;
                MaterialCheckBox data = new MaterialCheckBox(a);
                data.setId(R.id.backup_data);
                data.setText(R.string.backup_data);
                data.setChecked(true);
                FrameLayout room = new FrameLayout(a);
                room.setPadding(Ui.dp(a, 20), Ui.dp(a, 8), Ui.dp(a, 20), 0);
                room.addView(data);
                String text = a.getString(R.string.backup_text) + "\n\n" + a.getString(R.string.backup_without);
                if (code != null) text += "\n\n" + a.getString(R.string.backup_code, code);
                new MaterialAlertDialogBuilder(a).setTitle(R.string.backup_all).setMessage(text).setView(room)
                        .setNegativeButton(android.R.string.cancel, null)
                        .setPositiveButton(R.string.backup_file, (d, w) -> pick(a, false, data.isChecked())).show();
            });
        });
    }

    private static void pick(MainActivity a, boolean restore, boolean data) {
        Messenger answer = new Messenger(new Handler(Looper.getMainLooper(), m -> {
            Bundle f = m.getData();
            if (a.isDestroyed()) return true;
            if (m.what == 2) a.message(a.getString(R.string.backup_no_dialog));
            else if (m.what == 0 && restore) confirm(a, f);
            else if (m.what == 0) start(a, false, data, f.getString("path"));
            return true;
        }));
        String name = "AHL-" + DateFormat.format("yyyy-MM-dd", new Date()) + ".tar";
        MainActivity.config.execute(() -> {
            if (!a.settings.backupPick(a.getPackageName(), restore, name, a.getString(restore ? R.string.restore_all : R.string.backup_all), answer))
                a.ui.post(() -> a.message(a.getString(R.string.backup_no_dialog)));
        });
    }

    private static void confirm(MainActivity a, Bundle f) {
        MaterialAlertDialogBuilder d = new MaterialAlertDialogBuilder(a).setTitle(R.string.restore_all);
        if (f.getString("format") == null) {
            d.setMessage(R.string.backup_why_file).setPositiveButton(android.R.string.ok, null).show();
            return;
        }
        long date = number(f.getString("date"));
        String text = a.getString(R.string.restore_text, DateFormat.getLongDateFormat(a).format(new Date(date * 1000)),
                Formatter.formatShortFileSize(a, number(f.getString("size"))), f.getString("ahl"));
        if ("no".equals(f.getString("data"))) text += "\n\n" + a.getString(R.string.restore_no_data);
        d.setMessage(text + "\n\n" + a.getString(R.string.restore_own) + "\n\n" + a.getString(R.string.restore_code)).setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.restore_do, (x, w) -> start(a, true, true, f.getString("path"))).show();
    }

    private static void start(MainActivity a, boolean restore, boolean data, String path) {
        MainActivity.config.execute(() -> {
            if (!a.settings.backupStart(a.getPackageName(), restore, data, path))
                a.ui.post(() -> a.message(a.getString(R.string.trouble_restart_failed)));
        });
    }

    private static void delete(MainActivity a, String name, Runnable again) {
        new MaterialAlertDialogBuilder(a).setTitle(R.string.restore_kept).setMessage(R.string.restore_kept_text)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.restore_kept_delete, (d, w) -> MainActivity.config.execute(() -> {
                    a.settings.backupDelete(a.getPackageName(), name);
                    a.ui.post(again);
                })).show();
    }

    /** How the last one ended, once: after AHL's restart (work thread). */
    static void ended(MainActivity a, Consumer<String> seen, String last) {
        Bundle b = a.settings.backup(a.getPackageName());
        String time = b == null ? null : b.getString("time");
        if (time == null || time.equals(last)) return;
        boolean restore = "restore".equals(b.getString("what"));
        int title;
        String text;
        switch (String.valueOf(b.getString("state"))) {
            case "done":
                title = restore ? R.string.restore_done : R.string.backup_done;
                text = restore ? a.getString(R.string.restore_done_text)
                        : b.getString("file") + "\n" + Formatter.formatShortFileSize(a, number(b.getString("size"))) + "\n\n" + a.getString(R.string.backup_done_text);
                break;
            case "cancelled":
                title = restore ? R.string.restore_all : R.string.backup_all;
                text = a.getString(R.string.backup_cancelled);
                break;
            default:
                title = restore ? R.string.restore_failed : R.string.backup_failed;
                text = a.getString(switch (String.valueOf(b.getString("why"))) {
                    case "space" -> R.string.backup_why_space;
                    case "fat" -> R.string.backup_why_fat;
                    case "newer", "format" -> R.string.backup_why_newer;
                    case "arch" -> R.string.backup_why_arch;
                    case "file" -> R.string.backup_why_file;
                    default -> R.string.backup_why_write;
                });
        }
        a.ui.post(() -> {
            if (a.isDestroyed()) return;
            new MaterialAlertDialogBuilder(a).setTitle(title).setMessage(text).setPositiveButton(android.R.string.ok, null).show();
            seen.accept(time);
        });
    }

    private static long number(String s) {
        try {
            return s == null ? 0 : Long.parseLong(s);
        } catch (NumberFormatException e) {
            return 0;
        }
    }
}
