package io.github.jimbambuli.ahl.settings;

import android.content.pm.PackageInfo;
import android.os.Build;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import java.time.DateTimeException;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.time.format.FormatStyle;
import java.util.Arrays;

final class AboutPage extends Page {
    AboutPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_about;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.about);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);

        LinearLayout head = new LinearLayout(a);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.setPadding(Ui.dp(a, 8), Ui.dp(a, 4), Ui.dp(a, 8), Ui.dp(a, 16));
        head.addView(new Logo(a), new LinearLayout.LayoutParams(Ui.dp(a, 112), Ui.dp(a, 112)));
        LinearLayout names = new LinearLayout(a);
        names.setOrientation(LinearLayout.VERTICAL);
        names.setPadding(Ui.dp(a, 12), 0, 0, 0);
        names.addView(Ui.text(a, "AHL", com.google.android.material.R.attr.textAppearanceHeadlineSmall));
        names.addView(Ui.secondary(a, "AOSP Host Layer"));
        names.addView(Ui.secondary(a, a.getString(R.string.about_what)));
        head.addView(names, new LinearLayout.LayoutParams(0, -2, 1));
        column.addView(head);
        Ui.next(Ui.card(column), R.id.about_first_steps, a.getString(R.string.first_steps), a.getString(R.string.first_steps_hint),
                v -> a.push(new FirstStepsPage(a)));

        Ui.heading(column, R.string.about_versions_title);
        LinearLayout versions = Ui.card(column);
        Ui.fact(versions, "AHL", a.ahlVersion());
        Ui.fact(versions, "Android", Build.VERSION.RELEASE);
        Ui.fact(versions, a.getString(R.string.about_security_update), securityUpdate());
        PackageInfo webView = WebView.getCurrentWebViewPackage();
        Ui.fact(versions, "WebView", webView == null ? a.getString(R.string.unknown) : webView.versionName);

        LinearLayout more = Ui.card(column);
        int people = (int) Arrays.stream(Contributors.GROUPS).flatMap(g -> Arrays.stream(g.people())).map(Contributors.Person::name).distinct().count();
        Ui.next(more, R.id.about_contributors, a.getString(R.string.contributors), a.getResources().getQuantityString(R.plurals.contributors_count, people, people),
                v -> a.push(new ContributorsPage(a)));
        Ui.next(more, R.id.about_licence, a.getString(R.string.about_licence_sources), null, v -> a.push(new LicencePage(a)));

        return page;
    }

    /** The day of Android's patch level, in the user's language. */
    private static String securityUpdate() {
        try {
            return DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG).format(LocalDate.parse(Build.VERSION.SECURITY_PATCH));
        } catch (DateTimeException e) {
            return Build.VERSION.SECURITY_PATCH;
        }
    }
}
