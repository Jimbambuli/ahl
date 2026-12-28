package io.github.jimbambuli.ahl.settings;

/** Average and 1 % low of a stretch of frames, counted by their time in steps of 0.1 ms: as small for hours as for a minute. */
final class FrameStats {
    /** A longer wait is no frame but a pause: an app that draws only when something changes. */
    static final long PAUSE_US = 1_000_000;
    private static final int STEP_US = 100;
    private final int[] times = new int[(int) (PAUSE_US / STEP_US) + 1];
    private long count, sum;

    void add(long us) {
        if (us <= 0 || us >= PAUSE_US) return;
        times[(int) (us / STEP_US)]++;
        sum += us;
        count++;
    }

    long count() {
        return count;
    }

    float average() {
        return count == 0 ? Float.NaN : count * 1e6f / sum;
    }

    /** The rate of the slowest hundredth of the frames. */
    float low() {
        if (count == 0) return Float.NaN;
        long want = Math.max(1, count / 100), left = want;
        double worst = 0;
        for (int i = times.length - 1; i >= 0 && left > 0; i--) {
            long n = Math.min(left, times[i]);
            worst += n * (i + 0.5) * STEP_US;
            left -= n;
        }
        return (float) (want * 1e6 / worst);
    }
}
