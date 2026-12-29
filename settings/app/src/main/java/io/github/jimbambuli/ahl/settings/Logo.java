package io.github.jimbambuli.ahl.settings;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Shader;
import android.view.View;
import android.view.animation.LinearInterpolator;

import androidx.core.graphics.PathParser;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.UncheckedIOException;
import java.util.HashMap;
import java.util.Map;

/** AHL's logo in motion, as the window at AHL's start draws it (res/raw/logo.txt is the runtime's data/logo.txt): a few seconds when it is first shown and at a tap, else still. */
final class Logo extends View {
    private static final int ROUNDS = 2;
    private static final float EASE = 0.15f;   // of a round: the sway begins and ends at rest

    private final Map<String, String> lines = new HashMap<>();
    private final Map<String, Path> paths = new HashMap<>();
    private final float[] view, waves, blink, footLeft, footRight, fromLeft, fromRight;
    private final float sway, still;
    private final Paint green, orange, white, eye, line, wave;
    private final ValueAnimator motion;
    private boolean shown;

    Logo(Context c) {
        super(c);
        try (BufferedReader r = new BufferedReader(new InputStreamReader(getResources().openRawResource(R.raw.logo)))) {
            for (String l; (l = r.readLine()) != null; ) {
                int space = l.indexOf(' ');
                if (space > 0 && l.charAt(0) != '#') lines.put(l.substring(0, space), l.substring(space + 1));
            }
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        view = numbers("view");
        waves = numbers("waves");
        blink = numbers("blink");
        footLeft = numbers("foot-left");
        footRight = numbers("foot-right");
        fromLeft = numbers("waves-left");
        fromRight = numbers("waves-right");
        sway = numbers("sway")[0];
        still = numbers("still")[0];
        green = fill("green");
        orange = fill("orange");
        white = fill("white");
        eye = fill("eye");
        line = stroke("line");
        wave = stroke("wave");
        motion = ValueAnimator.ofFloat(0, ROUNDS);
        motion.setDuration(ROUNDS * (long) numbers("round")[0]);
        motion.setInterpolator(new LinearInterpolator());
        motion.addUpdateListener(m -> invalidate());
        setId(R.id.about_logo);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        setOnClickListener(v -> move());
        setFocusable(false);
    }

    /** Not where animations are off. */
    private void move() {
        if (ValueAnimator.areAnimatorsEnabled() && !motion.isStarted()) motion.start();
    }

    @Override
    public void onVisibilityAggregated(boolean visible) {
        super.onVisibilityAggregated(visible);
        if (!visible) {
            motion.cancel();
            invalidate();
        } else if (!shown) {
            shown = true;
            move();
        }
    }

    @Override
    protected void onDetachedFromWindow() {
        motion.cancel();
        super.onDetachedFromWindow();
    }

    @Override
    protected void onDraw(Canvas c) {
        float time = motion.isStarted() ? (float) motion.getAnimatedValue() : 0, place = (still + time) % 1, open = 1, degrees = 0;
        if (motion.isStarted()) {   // from the logo that stands still, and back to it
            float ease = Math.min(1, Math.min(time, ROUNDS - time) / EASE);
            degrees = ease * sway * (float) Math.sin(place * 4 * Math.PI);
            open = Math.max(blink[2], Math.min(1, Math.abs(place - blink[0]) / blink[1]));
        }
        float scale = Math.min(getWidth(), getHeight()) / view[2];
        c.scale(scale, scale);
        c.translate(-view[0], -view[1]);
        waves(c, fromLeft, place);
        waves(c, fromRight, place);
        antenna(c, "left", footLeft, degrees);
        antenna(c, "right", footRight, -degrees);
        draw(c, "head", green);
        draw(c, "mask", white);
        c.save();
        c.scale(1, open, 0, blink[3]);
        draw(c, "eye-left", eye);
        draw(c, "eye-right", eye);
        draw(c, "shine-left", white);
        draw(c, "shine-right", white);
        c.restore();
        draw(c, "beak", orange);
        draw(c, "mouth", line);
    }

    private void waves(Canvas c, float[] ball, float place) {
        for (float start = 0; start < 1; start += 0.5f) {
            float out = (place * 2 + start) % 1, r = waves[0] + out * waves[1];
            wave.setAlpha(Math.round(255 * (1 - out) * waves[2]));
            c.drawArc(ball[0] - r, ball[1] - r, ball[0] + r, ball[1] + r, ball[2], ball[3] - ball[2], false, wave);
        }
    }

    private void antenna(Canvas c, String side, float[] foot, float degrees) {
        c.save();
        c.rotate(degrees, foot[0], foot[1]);
        draw(c, "antenna-" + side, green);
        draw(c, "ball-" + side, green);
        c.restore();
    }

    private void draw(Canvas c, String shape, Paint p) {
        c.drawPath(paths.computeIfAbsent(shape, s -> PathParser.createPathFromPathData(lines.get(s))), p);
    }

    private float[] numbers(String name) {
        String[] words = lines.get(name).split(" ");
        float[] n = new float[words.length];
        for (int i = 0; i < n.length; i++) n[i] = Float.parseFloat(words[i]);
        return n;
    }

    /** One colour, or Y COLOUR Y COLOUR down the plane. */
    private Paint fill(String name) {
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        String[] w = lines.get(name).split(" ");
        if (w.length == 1) p.setColor(Color.parseColor(w[0]));
        else p.setShader(new LinearGradient(0, Float.parseFloat(w[0]), 0, Float.parseFloat(w[2]), Color.parseColor(w[1]), Color.parseColor(w[3]), Shader.TileMode.CLAMP));
        return p;
    }

    private Paint stroke(String name) {
        Paint p = fill(name);
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeCap(Paint.Cap.ROUND);
        p.setStrokeWidth(numbers("stroke")[0]);
        return p;
    }
}
