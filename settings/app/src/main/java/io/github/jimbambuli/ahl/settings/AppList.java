package io.github.jimbambuli.ahl.settings;

import android.text.Editable;
import android.text.TextWatcher;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;

import java.text.Collator;
import java.text.Normalizer;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.function.Consumer;

/** The list of apps with its search field, of the page Apps and of the dialog that chooses one (AppPicker): rows of apps, headings between them. */
final class AppList extends RecyclerView.Adapter<AppList.Row> {
    private static final int HEADING = 0, APP = 1;
    private final MainActivity a;
    private final boolean page;   // with the versions, its rows can be dragged
    private final String chosen;  // marked, or null
    private final Consumer<Apps.App> click;
    private List<?> rows = List.of();

    AppList(MainActivity a, boolean page, String chosen, Consumer<Apps.App> click) {
        this.a = a;
        this.page = page;
        this.chosen = chosen;
        this.click = click;
    }

    void in(RecyclerView list) {
        list.setLayoutManager(new LinearLayoutManager(a));
        list.setAdapter(this);
    }

    /** Each an Apps.App, or a String: a heading. */
    void set(List<?> rows) {
        this.rows = rows;
        notifyDataSetChanged();
    }

    /** By name, as the user's language sorts. */
    static Comparator<Apps.App> byName() {
        Collator names = Collator.getInstance();
        return (x, y) -> names.compare(x.label(), y.label());
    }

    /** What a search compares: without case and accents. */
    static String plain(String s) {
        return Normalizer.normalize(s.trim(), Normalizer.Form.NFD).replaceAll("\\p{M}+", "").toLowerCase(Locale.ROOT);
    }

    /** Whether the app's name or package has the text (plain). */
    static boolean matches(Apps.App x, String query) {
        return plain(x.label()).contains(query) || x.pkg().toLowerCase(Locale.ROOT).contains(query);
    }

    /** Tells each new text of the search field. */
    static void watch(EditText search, Consumer<String> changed) {
        search.addTextChangedListener(new TextWatcher() {
            @Override
            public void beforeTextChanged(CharSequence s, int x, int y, int z) {
            }

            @Override
            public void onTextChanged(CharSequence s, int x, int y, int z) {
            }

            @Override
            public void afterTextChanged(Editable s) {
                changed.accept(s.toString());
            }
        });
    }

    @Override
    public int getItemViewType(int pos) {
        return rows.get(pos) instanceof Apps.App ? APP : HEADING;
    }

    @NonNull
    @Override
    public Row onCreateViewHolder(@NonNull ViewGroup parent, int type) {
        return new Row(type == APP ? LayoutInflater.from(parent.getContext()).inflate(R.layout.item_app, parent, false) : Ui.heading(a));
    }

    @Override
    public void onBindViewHolder(@NonNull Row r, int pos) {
        if (!(rows.get(pos) instanceof Apps.App x)) {
            ((TextView) r.itemView).setText((String) rows.get(pos));
            return;
        }
        r.icon.setImageDrawable(x.icon());
        r.label.setText(x.label());
        r.sub.setVisibility(page ? View.VISIBLE : View.GONE);
        if (page) r.sub.setText(x.info().versionName == null ? x.pkg() : x.info().versionName);
        r.itemView.setSelected(x.pkg().equals(chosen));   // (a screen reader says it)
        r.chosen.setVisibility(x.pkg().equals(chosen) ? View.VISIBLE : View.GONE);
        r.itemView.setOnClickListener(v -> click.accept(x));
        if (page) AppDrag.from(r.itemView, a, x, r.icon);
    }

    @Override
    public int getItemCount() {
        return rows.size();
    }

    static final class Row extends RecyclerView.ViewHolder {
        final ImageView icon;
        final View chosen;
        final TextView label, sub;

        Row(View v) {
            super(v);
            icon = v.findViewById(R.id.icon);
            chosen = v.findViewById(R.id.chosen);
            label = v.findViewById(R.id.label);
            sub = v.findViewById(R.id.sub);
        }
    }
}
