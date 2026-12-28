package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.util.AttributeSet;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.slidingpanelayout.widget.SlidingPaneLayout;

/**
 * The page list and the page. Before its first layout SlidingPaneLayout does not know its panes and takes any focus for one in the list, also the one an activity made
 * anew gets back (another theme): in a narrow window that closed the page. Here what openPane and closePane said counts until then.
 */
public final class Panes extends SlidingPaneLayout {
    private boolean open;
    private boolean placed;

    public Panes(@NonNull Context context, @Nullable AttributeSet attrs) {
        super(context, attrs);
    }

    @Override
    public boolean openPane() {
        open = true;
        return super.openPane();
    }

    @Override
    public boolean closePane() {
        open = false;
        return super.closePane();
    }

    @Override
    protected void onMeasure(int width, int height) {
        if (!placed && open) super.openPane();
        super.onMeasure(width, height);
    }

    @Override
    protected void onLayout(boolean changed, int l, int t, int r, int b) {
        super.onLayout(changed, l, t, r, b);
        placed = true;
    }
}
