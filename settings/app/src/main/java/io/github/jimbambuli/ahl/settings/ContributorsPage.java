package io.github.jimbambuli.ahl.settings;

import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.button.MaterialButton;

/** The page Contributors, from About AHL: the people of CONTRIBUTORS.md by group, and how to help. */
final class ContributorsPage extends Page {
    ContributorsPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_contributors;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.contributors);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);
        for (Contributors.Group g : Contributors.GROUPS) {
            LinearLayout card = Ui.card(column);
            TextView title = Ui.note(card, a.getString(g.title()));
            title.setId(R.id.contributor_group);
            title.setAccessibilityHeading(true);
            LinearLayout people = new LinearLayout(a);
            people.setOrientation(LinearLayout.VERTICAL);
            card.addView(people);
            for (Contributors.Person p : g.people()) {
                Ui.row(people, p.name(), p.what(), null, v -> a.browse("https://github.com/" + p.name())).setId(R.id.contributor);
            }
        }
        MaterialButton help = new MaterialButton(a, null, com.google.android.material.R.attr.materialButtonOutlinedStyle);
        help.setId(R.id.contribute);
        help.setText(R.string.contribute);
        help.setOnClickListener(v -> a.browse(LicencePage.SOURCE + "/blob/main/CONTRIBUTING.md"));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.setMarginStart(Ui.dp(a, 16));
        column.addView(help, lp);
        return page;
    }
}
