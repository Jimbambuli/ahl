package io.github.jimbambuli.ahl.win;
import android.content.Intent;
import android.os.Handler;
/** CLEAR_TOP and CLEAR_TASK, started from Main's block "clear": Main -> StepB -> StepC; StepC starts StepB with CLEAR_TOP (a new StepB), that starts Main with CLEAR_TOP|SINGLE_TOP, Main then starts itself with NEW_TASK|CLEAR_TASK. */
public class Step extends Main {
    static int phase;
    @Override void content() { setContentView(column(0xffeeeeee, block(0xff444444, "step", () -> { }))); }
    @Override protected void onResume() {
        super.onResume();
        String me = getClass().getSimpleName();
        int p = phase;
        if (p == 0 && me.equals("StepB")) { phase = 1; later(new Intent(this, StepC.class)); }
        else if (p == 1 && me.equals("StepC")) { phase = 2; later(new Intent(this, StepB.class).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)); }
        else if (p == 2 && me.equals("StepB")) { phase = 3; later(new Intent(this, Main.class).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP).putExtra("clear", "task")); }
    }
    void later(Intent i) { new Handler(getMainLooper()).postDelayed(() -> { log("start " + i.getComponent().getShortClassName() + " flags 0x" + Integer.toHexString(i.getFlags())); startActivity(i); }, 1000); }
}
