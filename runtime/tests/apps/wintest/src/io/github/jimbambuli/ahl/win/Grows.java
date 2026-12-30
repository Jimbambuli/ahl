package io.github.jimbambuli.ahl.win;
/** Dialog-themed, 200x120 dp; 260x300 dp from 3 s after its start. */
public class Grows extends Main {
    @Override void content() {
        var v = column(android.graphics.Color.WHITE, block(0xff00ff88, "in grows", this::finish));
        setContentView(v, new android.view.ViewGroup.LayoutParams(dp(200), dp(120)));
        v.postDelayed(() -> { var p = v.getLayoutParams(); p.width = dp(260); p.height = dp(300); v.setLayoutParams(p); }, 3000);
    }
}
