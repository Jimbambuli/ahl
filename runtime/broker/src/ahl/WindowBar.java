package ahl;

import android.app.ActivityManager;
import android.content.Context;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.graphics.Insets;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.InsetDrawable;
import android.graphics.drawable.ShapeDrawable;
import android.graphics.drawable.shapes.PathShape;
import android.hardware.input.InputManager;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.Gravity;
import android.view.InputDevice;
import android.view.InsetsSource;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.SurfaceControl;
import android.view.SurfaceControlViewHost;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager.LayoutParams;
import android.view.WindowlessWindowManager;
import android.widget.FrameLayout;
import android.widget.ImageButton;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.window.WindowContainerTransaction;

/** The world's bars of a task's window: a caption and a navigation bar as views in a SurfaceControlViewHost, shown as a trusted overlay of the task (so the Wayland bridge shows them in its window) plus insets sources, as WMShell's window decoration does in desktop mode. */
final class WindowBar {
    private WindowBar() {}

    private static final android.os.IBinder OWNER = new android.os.Binder();
    private static Handler handler;
    private static Context context;
    private static final java.util.Map<Integer, Bars> TASKS = new java.util.HashMap<>();
    // caption and navigation bar heights of a task in px, for others (DesktopBack: no swipe on the bars)
    private static final java.util.Map<Integer, int[]> HEIGHTS = new java.util.concurrent.ConcurrentHashMap<>();
    static final Object FIT = new Object();

    static int[] heights(int task) { int[] h = HEIGHTS.get(task); return h != null ? h : new int[2]; }

    static synchronized void start(Context ctx) {
        if (handler != null) return;
        context = ctx;
        final Looper[] looper = new Looper[1];
        Thread t = new Thread(() -> {
            Looper.prepare();
            synchronized (looper) { looper[0] = Looper.myLooper(); looper.notifyAll(); }
            for (;;) try {
                Looper.loop();
                return;
            } catch (RuntimeException e) {
                D.warn("window bar: " + android.util.Log.getStackTraceString(e));
                handler.post(WindowBar::again);
            }
        }, "window-bar");
        t.setDaemon(true);
        t.start();
        synchronized (looper) {
            while (looper[0] == null) try { looper.wait(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
        }
        handler = new Handler(looper[0]);
        DesktopLook.listen(() -> {   // the portal changes several keys together: the bars again, once
            Handler h = handler;
            if (h != null) { h.removeCallbacks(RESTYLE); h.postDelayed(RESTYLE, 100); }
        }, 0);
    }

    private static void on(int task, java.util.function.Consumer<Bars> what) { on(task, true, what); }

    /** fresh: also for a task without an entry; a word on its state may come after it went */
    private static void on(int task, boolean fresh, java.util.function.Consumer<Bars> what) {
        Handler h = handler;
        if (h == null) return;
        h.post(() -> {
            Bars b = fresh ? TASKS.computeIfAbsent(task, Bars::new) : TASKS.get(task);
            if (b == null) return;
            what.accept(b);
            update(b);
        });
    }

    static void bar(int task, String bar) {
        on(task, b -> {
            if (b.bar != null && b.bar.equals("back") != bar.equals("back")) b.client = null;
            b.bar = bar;
        });
    }
    static void decoration(int task, boolean client) { on(task, false, b -> b.client = client); }
    static void state(int task, boolean maximized, boolean fullscreen) { on(task, false, b -> { b.maximized = maximized; b.fullscreen = fullscreen; }); }
    static void focus(int task, boolean focused) { on(task, false, b -> b.focused = focused); }
    static void title(int task, String title) { on(task, b -> b.title = title); }

    static void pip(int task, boolean on, android.app.PictureInPictureParams params) {
        on(task, b -> { b.pip = on; b.params = params; if (b.pipBar != null) b.pipBar.actions(params); });
    }

    /** A system dialog's window (id < 0, "dialog ID W H"): width in px and title (the system's; for an app's window of no task: the app's). */
    static void dialog(int id, int width, String title) {
        on(id, b -> { if (b.bar == null) b.focused = true; b.bar = "dialog"; b.title = title; b.width = width; });
    }

    static void removed(int task) {
        Handler h = handler;
        if (h != null) h.post(() -> { Bars b = TASKS.remove(task); if (b != null) b.drop(null); HEIGHTS.remove(task); });
    }

    private static final Runnable RESTYLE = WindowBar::again;

    /** the captions anew: the desktop told what it can do of a window */
    static void restyle() { Handler h = handler; if (h != null) { h.removeCallbacks(RESTYLE); h.post(RESTYLE); } }

    private static void again() {
        for (Bars b : TASKS.values()) { b.drop(null); update(b); }
    }

    private static void update(Bars b) {
        if (b.bar == null) return;
        if (b.task < 0) { dialog(b); return; }
        ActivityManager.RunningTaskInfo i = DesktopTasks.task(b.task);
        if (i == null) return;
        boolean caption = !b.pip && !b.fullscreen && (b.bar.equals("back") || Boolean.TRUE.equals(b.client));
        boolean back = b.bar.equals("back"), nav = !b.pip && !b.fullscreen && b.bar.equals("nav");
        int dpi = DesktopDensity.logical(i.configuration.densityDpi);
        if (b.caption != null && (!caption || b.caption.back != back || b.caption.dpi != dpi)) { b.caption.remove(i); b.caption = null; }
        if (b.nav != null && (!nav || b.nav.dpi != dpi)) { b.nav.remove(i); b.nav = null; }
        try {
            if (caption && b.caption == null) b.caption = new Caption(b, back, i);
            if (nav && b.nav == null) b.nav = new Nav(b, i);
            if (b.pipBar != null && (!b.pip || b.pipBar.dpi != dpi)) { b.pipBar.remove(i); b.pipBar = null; }
            if (b.pip && b.pipBar == null) b.pipBar = new Pip(b, i);
        } catch (RuntimeException e) {
            D.warn("window bar: task " + b.task + ": " + e);
        }
        if (b.caption != null) b.caption.colors();
        if (b.nav != null) b.nav.colors(i);
        int[] hs = {b.caption != null ? b.caption.height : 0, b.nav != null ? b.nav.height : 0};
        HEIGHTS.put(b.task, hs);
        if (!b.fullscreen) DesktopTasks.aspectBars(i, hs[0] + hs[1]);
        b.fit();
        String shown = (b.caption != null ? "caption " + b.caption.height + " px" + (b.caption.back ? " with Back" : " without Back") + b.caption.style() : "no caption")
                + (b.nav != null ? ", navigation bar " + b.nav.height + " px" : "");
        if (b.pipBar != null) shown = "picture-in-picture controls";
        shown = "(bar " + b.bar + ", decoration " + (b.client == null ? "?" : b.client ? "client" : "server") + (b.fullscreen ? ", fullscreen" : "") + "): " + shown;
        if (!shown.equals(b.shown)) {
            b.shown = shown;
            D.log("window bar: task " + b.task + " " + shown);
        }
    }

    private static void captionInsets(WindowContainerTransaction wct, android.window.WindowContainerToken t, int h) {
        for (int type : new int[] {WindowInsets.Type.captionBar(), WindowInsets.Type.mandatorySystemGestures()}) {
            if (h == 0) { wct.removeInsetsSource(t, OWNER, 0, type); continue; }
            // an app's content below the caption, as WMShell's for an app that does not ask for a transparent caption
            int flags = type == WindowInsets.Type.captionBar() ? InsetsSource.FLAG_FORCE_CONSUMING | InsetsSource.FLAG_FORCE_CONSUMING_OPAQUE_CAPTION_BAR : 0;
            wct.addInsetsSource(t, OWNER, 0, type, Insets.of(0, h, 0, 0), (Rect[]) null, flags);
        }
    }
    private static void navInsets(WindowContainerTransaction wct, android.window.WindowContainerToken t, int h) {
        // as NavigationBar.getInsetsFrameProvider for button navigation (no gesture handler: no systemGestures at the sides)
        for (int type : new int[] {WindowInsets.Type.navigationBars(), WindowInsets.Type.tappableElement(), WindowInsets.Type.mandatorySystemGestures()}) {
            if (h == 0) wct.removeInsetsSource(t, OWNER, 1, type);
            else wct.addInsetsSource(t, OWNER, 1, type, Insets.of(0, 0, 0, h), (Rect[]) null, 0);
        }
    }

    /** The bars' insets of a task at bounds b and, for a non-resizable app, its app bounds, into wct. WindowManager scales such an app into its task (size compatibility) and gives it insets in its own pixels, so the app bounds lie between caption and navigation bar (as DesktopModeCompatPolicy.shouldExcludeCaptionFromAppBounds) and the bars' insets are not the app's. */
    static String fit(WindowContainerTransaction wct, int task, android.window.WindowContainerToken t, Rect b) {
        // under FIT with the transaction's apply: the bars' thread and DesktopTasks.resize each fit with the bounds of then
        int[] h = heights(task);
        Rect ab = DesktopTasks.appBounds(task, b, h);
        boolean scaled = ab != null && !ab.isEmpty();
        if (ab != null) wct.setAppBounds(t, ab);
        captionInsets(wct, t, scaled ? 0 : h[0]);
        navInsets(wct, t, scaled ? 0 : h[1]);
        return scaled ? "the app scaled between the bars, app bounds " + ab.toShortString() + ", not the bars' insets"
                : "the app at its own size, app bounds the task's, the bars' insets " + h[0] + " and " + h[1] + " px";
    }

    /** a system dialog's caption: the desktop leaves the decoration to the dialog (client side) */
    private static void dialog(Bars b) {
        boolean caption = Boolean.TRUE.equals(b.client) && b.width > 0;
        if (b.caption != null && (!caption || b.caption.dpi != dpi())) { b.caption.remove(null); b.caption = null; }
        try {
            if (caption && b.caption == null) b.caption = new Caption(b, false, null);
            else if (b.caption != null) b.caption.width(b.width - b.caption.insetsWidth);
        } catch (RuntimeException e) {
            D.warn("window bar: dialog " + b.task + ": " + e);
        }
        if (b.caption != null) b.caption.colors();
        String shown = "(decoration " + (b.client == null ? "?" : b.client ? "client" : "server") + "): "
                + (b.caption != null ? "caption " + b.caption.width + "x" + b.caption.height + " px above the dialog" + b.caption.style() : "no caption");
        if (!shown.equals(b.shown)) {
            b.shown = shown;
            D.log("window bar: dialog " + b.task + " " + shown);
        }
    }
    private static int dpi() { return DesktopDensity.logical(context.getResources().getConfiguration().densityDpi); }

    private static final class Bars {
        final int task;
        String bar, title = "", shown;
        Boolean client;
        boolean maximized, fullscreen, focused;
        int width;
        Caption caption;
        Nav nav;
        boolean pip;
        android.app.PictureInPictureParams params;
        Pip pipBar;
        Bars(int task) { this.task = task; }
        String fitted;
        void fit() {
            if (task < 0) return;
            synchronized (FIT) {
                ActivityManager.RunningTaskInfo i = DesktopTasks.task(task);
                if (i == null) return;
                Rect b = i.configuration.windowConfiguration.getBounds();
                int[] h = heights(task);
                Rect ab = i.isResizeable ? null : DesktopTasks.appBounds(task, b, h);
                String k = h[0] + " " + h[1] + " " + ab;
                if (k.equals(fitted)) return;
                WindowContainerTransaction wct = new WindowContainerTransaction();
                String what = WindowBar.fit(wct, task, i.token, b);
                try { Bar.apply(wct); }
                catch (RuntimeException e) { D.warn("window bar: task " + task + ": " + e); return; }
                fitted = k;
                if (ab != null) D.log("window bar: task " + task + ": " + what);
            }
            OverlayArea.follow(task);
        }
        void drop(ActivityManager.RunningTaskInfo i) {
            if (caption != null) caption.remove(i);
            if (nav != null) nav.remove(i);
            if (pipBar != null) pipBar.remove(i);
            caption = null; nav = null; pipBar = null; shown = null; fitted = null;
        }
    }

    /** A bar: a SurfaceControlViewHost whose root the task's overlay host takes; its windowless window manager hears the task's configuration, whose bounds lay it out again. */
    private abstract static class Bar {
        final Bars bars;
        final int dpi, height, index;
        final Context ctx;
        final SurfaceControl root;
        final SurfaceControlViewHost host;
        View view;
        SurfaceControlViewHost.SurfacePackage pkg;
        LayoutParams lp;
        int width, taskHeight;

        /** i: the task's, null: a system dialog's (default display, the dialog's width) */
        Bar(Bars bars, ActivityManager.RunningTaskInfo i, int index, float heightDp, String name) {
            this.bars = bars;
            this.index = index;
            Configuration c = new Configuration(i != null ? i.configuration : context.getResources().getConfiguration());
            dpi = c.densityDpi = DesktopDensity.logical(c.densityDpi);   // as large as the desktop's
            height = Math.round(heightDp * dpi / 160f);
            if (i != null) {
                Rect r = i.configuration.windowConfiguration.getBounds();
                width = r.width(); taskHeight = r.height();
            } else {
                width = bars.width;
            }
            android.view.Display d = context.getSystemService(android.hardware.display.DisplayManager.class)
                    .getDisplay(i != null ? i.displayId : android.view.Display.DEFAULT_DISPLAY);
            ctx = new android.view.ContextThemeWrapper(context.createDisplayContext(d).createConfigurationContext(c),
                    android.R.style.Theme_DeviceDefault_DayNight);
            root = new SurfaceControl.Builder().setName(name + " of " + of()).setContainerLayer().setCallsite("ahl.WindowBar").build();
            WindowlessWindowManager wwm = new WindowlessWindowManager(c, root, null) {
                @Override public void setConfiguration(Configuration n) {
                    Configuration own = new Configuration(n);
                    own.densityDpi = DesktopDensity.logical(n.densityDpi);
                    super.setConfiguration(own);
                    bounds(own);
                }
            };
            host = new SurfaceControlViewHost(ctx, d, wwm, "ahl.WindowBar");
        }

        void show(View v, ActivityManager.RunningTaskInfo i, String title) {
            view = v;
            lp = new LayoutParams(width, height, LayoutParams.TYPE_APPLICATION, LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT);
            lp.setTitle(title + " of " + of());
            lp.setTrustedOverlay();
            try {
                host.setView(v, lp);
                place();
                pkg = host.getSurfacePackage();
                if (bars.task < 0) {
                    // the dialog's frame lies over the surface's insets (its shadow), as wide as the frame
                    frame = com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class).addTrustedWindowOverlay(-bars.task, new SurfaceControlViewHost.SurfacePackage(pkg));
                    insetsWidth = width - frame.width();
                    place();
                    width(frame.width());
                    return;
                }
                // WindowManager's own copy, as it unparcels one from another process: TrustedOverlayHost releases what it holds, so the given one hit an NPE in removeOverlay's loop
                com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class).addTrustedTaskOverlay(bars.task, new SurfaceControlViewHost.SurfacePackage(pkg));
            } catch (RuntimeException e) {
                host.release();
                throw e;
            }
        }

        abstract void insets(WindowContainerTransaction wct, android.window.WindowContainerToken t, int h);
        void place() {}
        String of() { return bars.task < 0 ? "dialog " + bars.task : "Task=" + bars.task; }

        Rect frame;
        int insetsWidth;
        private int shownWidth;

        void width(int w) {
            if (view == null) return;
            if (w != width) {
                width = w;
                lp.width = width;
                host.relayout(lp);
            } else if (frame == null || shownWidth == w) {
                return;
            }
            shownWidth = w;
            D.log("window bar: dialog " + bars.task + ": caption " + width + "x" + height + " above the dialog's frame"
                    + (frame != null ? " at " + frame.left + "," + (frame.top - height) + " of its surface" : ""));
        }

        private void bounds(Configuration c) {
            if (view == null) return;
            if (bars.task < 0) {
                if (c.densityDpi != dpi) handler.post(() -> { Bars b = TASKS.get(bars.task); if (b != null) update(b); });
                return;
            }
            if (c.densityDpi != dpi) { handler.post(() -> { Bars b = TASKS.get(bars.task); if (b != null) update(b); }); return; }
            bars.fit();
            Rect r = c.windowConfiguration.getBounds();
            if (r.width() == width && r.height() == taskHeight) return;
            width = r.width(); taskHeight = r.height();
            lp.width = width;   // relayout(W, H) would make it a focusable window: a tap on it took the app's focus
            if (this instanceof Pip) lp.height = taskHeight;
            host.relayout(lp);
            place();
            D.log("window bar: task " + bars.task + ": " + getClass().getSimpleName().toLowerCase() + " " + width + "x" + height + " at the task's "
                    + (index == 0 ? "top" : "bottom") + " (task " + width + "x" + taskHeight + ")");
        }

        void remove(ActivityManager.RunningTaskInfo i) {
            if (bars.task < 0) {
                if (pkg != null) {
                    try { com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class).removeTrustedWindowOverlay(-bars.task, pkg); }
                    catch (RuntimeException e) { D.warn("window bar: dialog " + bars.task + ": " + e); }
                    pkg.release();
                }
                host.release();
                view = null; pkg = null;
                return;
            }
            ActivityManager.RunningTaskInfo t = i != null ? i : DesktopTasks.task(bars.task);
            if (pkg != null && t != null) {
                try {   // not again on the next try: no loop of again()
                    com.android.server.LocalServices.getService(com.android.server.wm.WindowManagerInternal.class).removeTrustedTaskOverlay(bars.task, pkg);
                    WindowContainerTransaction wct = new WindowContainerTransaction();
                    insets(wct, t.token, 0);
                    apply(wct);
                } catch (RuntimeException e) { D.warn("window bar: task " + bars.task + ": " + e); }
                bars.fitted = null;
            }
            if (pkg != null) pkg.release();
            host.release();
            view = null; pkg = null;
        }

        private static void apply(WindowContainerTransaction wct) {
            try { DesktopTasks.served().getWindowOrganizerController().applyTransaction(wct); }
            catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        }

        /** KEYCODE_BACK as SystemUI's KeyButtonView injects it (canceled: FLAG_CANCELED) */
        private long downTime;
        boolean back(View v, MotionEvent e, String where) {
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downTime = SystemClock.uptimeMillis();
                    v.setPressed(true);
                    key(KeyEvent.ACTION_DOWN, 0);
                    break;
                case MotionEvent.ACTION_UP:
                    v.setPressed(false);
                    D.log("window bar: task " + bars.task + ": Back (" + where + ")");
                    key(KeyEvent.ACTION_UP, 0);
                    break;
                case MotionEvent.ACTION_CANCEL:
                    v.setPressed(false);
                    key(KeyEvent.ACTION_UP, KeyEvent.FLAG_CANCELED);
                    break;
                default:
            }
            return true;
        }
        private void key(int action, int flags) { DesktopBack.inject(ctx.getDisplayId(), downTime, action, flags); }
        void backClick(String where) {
            downTime = SystemClock.uptimeMillis();
            D.log("window bar: task " + bars.task + ": Back (" + where + ")");
            key(KeyEvent.ACTION_DOWN, 0);
            key(KeyEvent.ACTION_UP, 0);
        }

        int px(float dp) { return Math.round(dp * dpi / 160f); }

        /** The starter app's text of that name, formatted with args, for bars texts the framework lacks: in the starter's language, English if the starter app is absent. */
        String starterText(String name, String english, Object... args) {
            return AppConfig.text(name, english, args);
        }

        String text(String name, String english) {
            int id = ctx.getResources().getIdentifier(name, "string", "android");
            return id != 0 ? ctx.getResources().getString(id) : english;
        }

        Drawable icon(String path, float v, int sizeDp) {
            ShapeDrawable d = new ShapeDrawable(new PathShape(android.util.PathParser.createPathFromPathData(path), v, v));
            d.setIntrinsicWidth(px(sizeDp));
            d.setIntrinsicHeight(px(sizeDp));
            return d;
        }

        ImageButton button(Drawable icon, String description) {
            ImageButton b = new ImageButton(ctx);
            b.setImageDrawable(icon);
            b.setScaleType(android.widget.ImageView.ScaleType.CENTER);
            b.setContentDescription(description);
            b.setFocusable(false);
            return b;
        }
    }

    /** Android's controls of a window in picture-in-picture, as WMShell's PiP menu: over the task, hidden until a click, then dimmed with Close, the full window and the app's actions; the app's window gets no pointer input. */
    private static final class Pip extends Bar {
        private final FrameLayout menu;
        private final LinearLayout actions;
        private final Runnable hide;

        Pip(Bars bars, ActivityManager.RunningTaskInfo i) {
            super(bars, i, 2, i.configuration.windowConfiguration.getBounds().height() * 160f / DesktopDensity.logical(i.configuration.densityDpi), "PiP controls");
            FrameLayout all = new FrameLayout(ctx);
            menu = new FrameLayout(ctx);
            menu.setBackgroundColor(0x99000000);
            menu.setVisibility(View.GONE);
            ImageButton close = button(strokes(dpi / 160f, 16, 2f, 24, false, new float[] {4, 4, 12, 12}, new float[] {12, 4, 4, 12}),
                    starterText("pip_close", "Close"));
            close.setOnClickListener(v -> { D.log("window bar: task " + bars.task + ": picture-in-picture close"); DesktopTasks.pipControl(bars.task, false); });
            ImageButton full = button(square(dpi / 160f, 2, 14, 2), starterText("pip_expand", "Full window"));
            full.setOnClickListener(v -> { D.log("window bar: task " + bars.task + ": picture-in-picture back to the full window"); DesktopTasks.pipControl(bars.task, true); });
            for (ImageButton b : new ImageButton[] {close, full}) {
                b.setImageTintList(ColorStateList.valueOf(0xffffffff));
                b.setBackground(null);
            }
            int touch = px(48);
            menu.addView(close, new FrameLayout.LayoutParams(touch, touch, Gravity.TOP | Gravity.END));
            menu.addView(full, new FrameLayout.LayoutParams(touch, touch, Gravity.CENTER));
            actions = new LinearLayout(ctx);
            actions.setGravity(Gravity.CENTER);
            menu.addView(actions, new FrameLayout.LayoutParams(-1, touch, Gravity.BOTTOM));
            all.addView(menu, new FrameLayout.LayoutParams(-1, -1));
            hide = () -> menu.setVisibility(View.GONE);
            all.setOnTouchListener((v, e) -> {
                if (e.getActionMasked() != MotionEvent.ACTION_UP) return true;
                boolean show = menu.getVisibility() != View.VISIBLE;
                menu.setVisibility(show ? View.VISIBLE : View.GONE);
                D.log("window bar: task " + bars.task + ": picture-in-picture controls " + (show ? "shown" : "hidden"));
                handler.removeCallbacks(hide);
                if (show) handler.postDelayed(hide, 3500);
                return true;
            });
            menu.setOnTouchListener((v, e) -> {
                if (e.getActionMasked() == MotionEvent.ACTION_UP) { menu.setVisibility(View.GONE); handler.removeCallbacks(hide); }
                return true;
            });
            actions(bars.params);
            taskHeight = height;
            show(all, i, "PiP controls");
            D.log("window bar: task " + bars.task + ": picture-in-picture controls " + width + "x" + height);
        }

        void actions(android.app.PictureInPictureParams params) {
            actions.removeAllViews();
            if (params == null || params.getActions() == null) return;
            for (android.app.RemoteAction a : params.getActions()) {
                android.graphics.Bitmap d = Icons.bitmap(a.getIcon(), ctx, px(24));
                if (d != null) d.setDensity(android.graphics.Bitmap.DENSITY_NONE);   // its size is in pixels here
                ImageButton b = button(d != null ? new android.graphics.drawable.BitmapDrawable(ctx.getResources(), d) : square(dpi / 160f, 4, 12, 0), a.getContentDescription() != null ? a.getContentDescription().toString() : a.getTitle().toString());
                b.setImageTintList(ColorStateList.valueOf(0xffffffff));
                b.setBackground(null);
                b.setEnabled(a.isEnabled());
                b.setOnClickListener(v -> {
                    D.log("window bar: task " + bars.task + ": picture-in-picture action " + a.getTitle());
                    try {
                        android.app.ActivityOptions o = android.app.ActivityOptions.makeBasic();
                        o.setPendingIntentBackgroundActivityStartMode(android.app.ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED);
                        a.getActionIntent().send(ctx, 0, null, null, null, null, o.toBundle());
                    } catch (android.app.PendingIntent.CanceledException e) { D.warn("window bar: task " + bars.task + ": " + e); }
                });
                actions.addView(b, new LinearLayout.LayoutParams(px(48), px(48)));
            }
        }

        @Override void insets(WindowContainerTransaction wct, android.window.WindowContainerToken t, int h) {}
    }

    /** The caption at the top of the task: app icon and Back (bar "back"), title, window buttons, in the desktop's style where it gives one (DesktopLook: Breeze under KDE, libadwaita under GNOME), else WMShell's themed header. */
    private static final class Caption extends Bar {
        final boolean back;
        final DesktopLook.Look look;
        private final TextView title;
        private ImageButton maximize;
        private final java.util.Map<String, ImageButton> buttons = new java.util.LinkedHashMap<>();
        private String shownColors;

        Caption(Bars b, boolean back, ActivityManager.RunningTaskInfo i) {
            this(b, back, i, DesktopLook.current());
        }
        private Caption(Bars b, boolean back, ActivityManager.RunningTaskInfo i, DesktopLook.Look l) {
            super(b, i, 0, l.kind.isEmpty() ? dp(com.android.internal.policy.SystemBarUtils.getDesktopViewAppHeaderHeightId()) : l.height, "Caption");
            this.back = back;
            look = l;
            boolean desk = !l.kind.isEmpty();
            int size = desk ? px(l.button) : height, gap = desk ? px(l.spacing) : 0, edge = desk ? px(l.edge) : 0;
            FrameLayout root = new FrameLayout(ctx);
            LinearLayout start = new LinearLayout(ctx), end = new LinearLayout(ctx);
            for (LinearLayout x : new LinearLayout[] {start, end}) { x.setGravity(Gravity.CENTER_VERTICAL); x.setPadding(edge, 0, edge, 0); }
            if (back) {
                // the app's icon before Back, where a desktop's title bar has it: as large as a button in KDE's style, 16 dp in GNOME's, else WMShell's 24 dp
                int backW = desk ? px(l.back) : height, box = desk ? size : height, pad = l.kind.equals("kde") ? 0 : (box - px(desk ? 16 : 24)) / 2;
                android.graphics.Bitmap ic = appIcon(i, box - 2 * pad);
                if (ic != null) {
                    android.widget.ImageView iv = new android.widget.ImageView(ctx);
                    iv.setImageBitmap(ic);
                    iv.setPadding(pad, pad, pad, pad);
                    start.addView(iv, new LinearLayout.LayoutParams(box, box));
                    D.log("window bar: task " + b.task + ": caption: the app's icon " + (box - 2 * pad) + " px at " + (edge + pad) + ", Back "
                            + backW + " px at " + (edge + box + gap));
                }
                ImageButton bk = button("back", backW, gap, start, text("back_button_label", "Back"));
                bk.setOnTouchListener((v, e) -> back(v, e, "caption"));
                bk.setOnClickListener(v -> backClick("caption"));
            }
            // a system dialog's caption: the title and its drag, no buttons
            String[] sides = (b.task < 0 ? ":" : desk ? l.layout : ":minimize,maximize,close").split(":", -1);
            for (int s = 0; s < Math.min(2, sides.length); s++)
                for (String n : sides[s].split(",")) {
                    LinearLayout into = s == 0 ? start : end;
                    switch (n.trim()) {
                        case "minimize": if (DesktopTasks.minimizes()) button("minimize", size, gap, into, "").setOnClickListener(v -> ask("minimize")); break;
                        case "maximize": maximize = button("maximize", size, gap, into, ""); maximize.setOnClickListener(v -> ask("maximize", bars.maximized ? "off" : "on")); break;
                        case "close": button("close", size, gap, into, "").setOnClickListener(v -> ask("close")); break;
                        default:
                    }
                }
            title = new TextView(ctx);
            title.setSingleLine(true);
            title.setEllipsize(android.text.TextUtils.TruncateAt.END);
            title.setText(b.title);
            FrameLayout.LayoutParams tl = new FrameLayout.LayoutParams(-1, -2, Gravity.CENTER_VERTICAL);
            if (desk) {
                title.setTypeface(l.font);
                title.setTextSize(android.util.TypedValue.COMPLEX_UNIT_DIP, l.titleSize);
                title.setIncludeFontPadding(false);
                title.setGravity(Gravity.CENTER);
                int side = Math.max(width(start, gap), width(end, gap)) + gap;
                tl.leftMargin = tl.rightMargin = side;
            } else {
                title.setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 14);
                title.setPaddingRelative(back ? px(4) : px(16), 0, px(8), 0);
                tl.setMarginStart(width(start, gap));
                tl.setMarginEnd(width(end, gap));
            }
            root.addView(title, tl);
            root.addView(start, new FrameLayout.LayoutParams(-2, -1, Gravity.START));
            root.addView(end, new FrameLayout.LayoutParams(-2, -1, Gravity.END));
            root.setOnTouchListener((v, e) -> drag(e));
            root.setOnGenericMotionListener((v, e) -> {
                if (b.task < 0 || !DesktopTasks.menus()) return false;
                if (e.getActionMasked() == MotionEvent.ACTION_BUTTON_PRESS && e.getActionButton() == MotionEvent.BUTTON_SECONDARY) {
                    ask("menu", String.valueOf((int) e.getX()), String.valueOf((int) e.getY()));
                    return true;
                }
                return false;
            });
            colors();
            show(root, i, "Caption");
        }

        @Override void place() {
            if (bars.task < 0) new SurfaceControl.Transaction().setPosition(root, frame != null ? frame.left : 0, (frame != null ? frame.top : 0) - height).apply();
        }

        /** drawn here once: an icon that fails only when a view draws it would fail at every frame */
        private android.graphics.Bitmap appIcon(ActivityManager.RunningTaskInfo i, int px) {
            android.content.ComponentName base = i.baseActivity != null ? i.baseActivity : i.topActivity;
            if (base == null) return null;
            try { return Icons.bitmap(ctx.getPackageManager().getActivityInfo(base, 0), ctx.getPackageManager(), Math.max(px, 1)); }
            catch (android.content.pm.PackageManager.NameNotFoundException e) { return null; }
        }

        private ImageButton button(String name, int size, int gap, LinearLayout into, String description) {
            ImageButton x = button(glyph(look, name, false), description);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(size, size);
            if (into.getChildCount() > 0) lp.leftMargin = gap;
            into.addView(x, lp);
            buttons.put(name, x);
            return x;
        }
        private static int width(LinearLayout l, int gap) {
            int w = l.getPaddingLeft() + l.getPaddingRight();
            for (int i = 0; i < l.getChildCount(); i++) w += l.getChildAt(i).getLayoutParams().width + (i > 0 ? gap : 0);
            return l.getChildCount() > 0 ? w : 0;
        }

        String style() {
            return look.kind.isEmpty() ? "" : " in the desktop's style " + look.kind + " (" + (look.dark ? "dark" : "light") + ", buttons "
                    + px(look.button) + " px: " + String.join(",", buttons.keySet()) + ", title " + px(look.titleSize) + " px)";
        }

        @Override void insets(WindowContainerTransaction wct, android.window.WindowContainerToken t, int h) { captionInsets(wct, t, h); }

        private void ask(String what, String... args) {
            D.log("window bar: " + (bars.task < 0 ? "dialog " : "task ") + bars.task + ": " + what + (args.length > 0 ? " " + String.join(" ", args) : ""));
            if (!DesktopTasks.request(bars.task, what, args)) D.log("window bar: " + (bars.task < 0 ? "dialog " : "task ") + bars.task + ": " + what + " not asked (no window of the desktop)");
        }

        private float downX, downY;
        private long lastUp;
        private boolean moving;
        private boolean drag(MotionEvent e) {
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = e.getRawX(); downY = e.getRawY(); moving = false;
                    break;
                case MotionEvent.ACTION_MOVE:
                    if (!moving && Math.hypot(e.getRawX() - downX, e.getRawY() - downY) > ViewConfiguration.get(ctx).getScaledTouchSlop()) {
                        moving = true;
                        ask("move");
                    }
                    break;
                case MotionEvent.ACTION_UP:
                    if (moving || bars.task < 0) break;
                    if (e.getEventTime() - lastUp < ViewConfiguration.getDoubleTapTimeout()) { lastUp = 0; ask("maximize", bars.maximized ? "off" : "on"); }
                    else lastUp = e.getEventTime();
                    break;
                default:
            }
            return true;
        }

        void colors() {
            boolean focused = bars.focused;
            int bg, fg;
            boolean dark;
            if (look.kind.isEmpty()) {
                dark = (ctx.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
                Resources r = ctx.getResources();
                bg = r.getColor(dark ? (focused ? android.R.color.system_surface_container_high_dark : android.R.color.system_surface_dim_dark)
                        : (focused ? android.R.color.system_secondary_container_light : android.R.color.system_surface_container_low_light), null);
                fg = r.getColor(dark ? android.R.color.system_on_surface_dark : android.R.color.system_on_secondary_container_light, null);
                fg = withAlpha(fg, focused ? 255 : dark ? 140 : 166);
            } else {
                dark = look.dark;
                bg = focused ? look.bg : look.bg2;
                fg = focused ? look.fg : look.fg2;
            }
            String key = String.format("%s, %s, %s, background #%08x, foreground #%08x, %s, %s", look.kind.isEmpty() ? "WMShell's header" : look.kind,
                    dark ? "dark" : "light", focused ? "active" : "inactive", bg, fg, bars.maximized ? "restore" : "maximize", bars.title);
            if (key.equals(shownColors)) return;
            shownColors = key;
            view().setBackgroundColor(bg);
            title.setTextColor(fg);
            title.setText(bars.title);
            if (maximize != null) maximize.setImageDrawable(glyph(look, "maximize", bars.maximized));
            // the buttons' accessibility texts as WMShell's caption, with the starter's translations
            for (java.util.Map.Entry<String, ImageButton> e : buttons.entrySet()) {
                String n = e.getKey().equals("maximize") && bars.maximized ? "restore" : e.getKey();
                if (n.equals("back")) continue;
                e.getValue().setContentDescription(starterText("window_" + n, Character.toUpperCase(n.charAt(0)) + n.substring(1) + " %1$s", bars.title));
            }
            int[][] states = {{android.R.attr.state_pressed}, {android.R.attr.state_hovered}, {}};
            for (java.util.Map.Entry<String, ImageButton> e : buttons.entrySet()) {
                ImageButton b = e.getValue();
                GradientDrawable o = new GradientDrawable();
                int size = b.getLayoutParams().height;
                if (look.kind.equals("kde")) {
                    int hot = e.getKey().equals("close") ? look.closeHot : fg;
                    o.setShape(GradientDrawable.OVAL);
                    o.setColor(new ColorStateList(states, new int[] {hot, hot, 0}));
                    b.setBackground(new InsetDrawable(o, Math.max(1, px(1))));
                    b.setImageTintList(new ColorStateList(states, new int[] {bg, bg, fg}));
                } else if (look.kind.equals("gnome")) {
                    int a = fg >>> 24;
                    b.setImageTintList(ColorStateList.valueOf(fg));
                    if (e.getKey().equals("back")) {
                        o.setCornerRadius(px(6));
                        o.setColor(new ColorStateList(states, new int[] {withAlpha(fg, a * 16 / 100), withAlpha(fg, a * 7 / 100), 0}));
                        b.setBackground(o);
                    } else {
                        o.setShape(GradientDrawable.OVAL);
                        o.setColor(new ColorStateList(states, new int[] {withAlpha(fg, a * 30 / 100), withAlpha(fg, a * 15 / 100), withAlpha(fg, a * 10 / 100)}));
                        b.setBackground(new InsetDrawable(o, Math.max(0, (size - px(24)) / 2)));
                    }
                } else {
                    b.setImageTintList(ColorStateList.valueOf(fg));
                    o.setShape(GradientDrawable.OVAL);
                    o.setColor(new ColorStateList(states, new int[] {withAlpha(fg, 38), withAlpha(fg, 28), 0}));
                    b.setBackground(new InsetDrawable(o, px(6)));
                }
            }
            D.log("window bar: " + (bars.task < 0 ? "dialog " : "task ") + bars.task + ": caption " + key);
            if (!buttons.isEmpty()) {
                StringBuilder t = new StringBuilder();
                for (java.util.Map.Entry<String, ImageButton> e : buttons.entrySet())
                    t.append(t.length() > 0 ? ", " : "").append(e.getKey()).append(" \u00ab").append(e.getValue().getContentDescription()).append("\u00bb");
                D.log("window bar: task " + bars.task + ": caption texts " + t);
            }
        }
        private View view() { return view != null ? view : title.getRootView(); }

        Drawable glyph(DesktopLook.Look l, String name, boolean restore) {
            switch (l.kind) {
                case "kde": {
                    float pen = 1.01f * Math.max(1f, 20f / l.button);
                    switch (name) {
                        case "close": return strokes(dpi / 160f, 20, pen, l.button, false, new float[] {6, 6, 14, 14}, new float[] {14, 6, 6, 14});
                        case "maximize": return restore ? strokes(dpi / 160f, 20, pen, l.button, true, new float[] {5, 10, 10, 5, 15, 10, 10, 15})
                                : strokes(dpi / 160f, 20, pen, l.button, false, new float[] {5, 12, 10, 7, 15, 12});
                        case "minimize": return strokes(dpi / 160f, 20, pen, l.button, false, new float[] {5, 8, 10, 13, 15, 8});
                        default: return strokes(dpi / 160f, 20, pen, l.button, false, new float[] {12, 5, 7, 10, 12, 15});
                    }
                }
                case "gnome":
                    // 2 px lines; the cross and the bar 8 px wide, the squares' outer edges 8 and 6 px, the chevron 8 x 14 px
                    switch (name) {
                        case "close": return strokes(dpi / 160f, 16, 2f, 16, false, new float[] {5, 5, 11, 11}, new float[] {11, 5, 5, 11});
                        case "maximize": return restore ? square(dpi / 160f, 5, 11, 2) : square(dpi / 160f, 4, 12, 2);
                        case "minimize": return square(dpi / 160f, 4, 12, 0);
                        default: return chevron(dpi / 160f);
                    }
                default:
                    switch (name) {
                        case "close": return icon(CLOSE, 24, 20);
                        case "maximize": return restore ? icon(RESTORE, 24, 16) : icon(MAXIMIZE, 24, 16);
                        case "minimize": return icon(MINIMIZE, 960, 20);
                        default: return icon(ARROW_BACK, 24, 20);
                    }
            }
        }
    }

    /** lines through the points of each polyline (x, y, ...; closed: a polygon) in viewport v, round caps; tinted by its button */
    private static Drawable strokes(float density, float v, float pen, float sizeDp, boolean closed, float[]... lines) {
        android.graphics.Path path = new android.graphics.Path();
        for (float[] l : lines) {
            path.moveTo(l[0], l[1]);
            for (int i = 2; i + 1 < l.length; i += 2) path.lineTo(l[i], l[i + 1]);
            if (closed) path.close();
        }
        ShapeDrawable d = new ShapeDrawable(new PathShape(path, v, v));
        d.getPaint().setStyle(android.graphics.Paint.Style.STROKE);
        d.getPaint().setStrokeWidth(pen);
        d.getPaint().setStrokeCap(android.graphics.Paint.Cap.ROUND);
        d.getPaint().setStrokeJoin(closed ? android.graphics.Paint.Join.ROUND : android.graphics.Paint.Join.MITER);
        d.getPaint().setAntiAlias(true);
        int px = Math.round(sizeDp * density);
        d.setIntrinsicWidth(px);
        d.setIntrinsicHeight(px);
        return d;
    }

    private static Drawable chevron(float density) {
        ShapeDrawable d = (ShapeDrawable) strokes(density, 16, 2f, 16, false, new float[] {11, 2, 5, 8, 11, 14});
        d.getPaint().setStrokeJoin(android.graphics.Paint.Join.ROUND);
        return d;
    }

    /** a filled square frame of Adwaita's window-maximize/restore-symbolic (16 px viewport); pen 0: the bar of window-minimize-symbolic */
    private static Drawable square(float density, float from, float to, float pen) {
        android.graphics.Path p = new android.graphics.Path();
        if (pen == 0) {
            p.addRect(from, 10, to, 12, android.graphics.Path.Direction.CW);
        } else {
            p.setFillType(android.graphics.Path.FillType.EVEN_ODD);
            p.addRect(from, from, to, to, android.graphics.Path.Direction.CW);
            p.addRect(from + pen, from + pen, to - pen, to - pen, android.graphics.Path.Direction.CW);
        }
        ShapeDrawable d = new ShapeDrawable(new PathShape(p, 16, 16));
        d.getPaint().setAntiAlias(true);
        int px = Math.round(16 * density);
        d.setIntrinsicWidth(px);
        d.setIntrinsicHeight(px);
        return d;
    }

    /** The navigation bar at the bottom of the task: in the desktop's style a narrow bar as its title bar (DesktopLook), else 40 dp with SystemUI's keys, not a phone's 48 dp. */
    private static final class Nav extends Bar {
        final DesktopLook.Look look;
        private final ImageButton back, home, recents;
        private String shownTint;

        Nav(Bars b, ActivityManager.RunningTaskInfo i) { this(b, i, DesktopLook.current()); }
        private Nav(Bars b, ActivityManager.RunningTaskInfo i, DesktopLook.Look l) {
            super(b, i, 1, l.kind.isEmpty() ? 40 : l.height, "NavigationBar");
            look = l;
            boolean desk = !l.kind.isEmpty();
            int key = desk ? px(l.button) : height, keyW = Math.round(key * 70f / 48f);
            LinearLayout bar = new LinearLayout(ctx);
            bar.setOrientation(LinearLayout.HORIZONTAL);
            bar.setGravity(Gravity.CENTER_VERTICAL);
            back = button(desk ? glyphOf("back") : icon(SYSBAR_BACK, 20, 20), text("back_button_label", "Back"));
            back.setOnTouchListener((v, e) -> back(v, e, "navigation bar"));
            back.setOnClickListener(v -> backClick("navigation bar"));
            home = button(desk ? glyphOf("home") : icon(SYSBAR_HOME, 20, 20), starterText("window_home", "Home"));
            home.setOnClickListener(v -> {   // no launcher comes in front of the app: its window goes from the desktop (onStop)
                D.log("window bar: task " + bars.task + ": Home (navigation bar): minimize");
                DesktopTasks.request(bars.task, "minimize");
            });
            recents = button(icon(SYSBAR_RECENT, 20, 20), starterText("window_overview", "Overview"));
            D.log("window bar: task " + b.task + ": navigation bar texts back \u00ab" + back.getContentDescription() + "\u00bb, home \u00ab"
                    + home.getContentDescription() + "\u00bb, overview \u00ab" + recents.getContentDescription() + "\u00bb");
            recents.setVisibility(View.INVISIBLE);
            for (ImageButton k : new ImageButton[] {back, home, recents}) { k.setBackground(null); k.setPadding(0, 0, 0, 0); }
            bar.addView(new View(ctx), new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, .5f));
            bar.addView(centered(back, keyW, key), new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f));
            bar.addView(centered(home, keyW, key), new LinearLayout.LayoutParams(keyW, LinearLayout.LayoutParams.MATCH_PARENT));
            bar.addView(centered(recents, keyW, key), new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f));
            bar.addView(new View(ctx), new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, .5f));
            colors(i);
            show(bar, i, "NavigationBar");
        }

        private Drawable glyphOf(String name) {
            if (name.equals("home"))
                return look.kind.equals("kde") ? ring(20, 1.01f * Math.max(1f, 20f / look.button), 5, look.button) : ring(16, 1.5f, 4.5f, 16);
            return look.kind.equals("kde") ? strokes(dpi / 160f, 20, 1.01f * Math.max(1f, 20f / look.button), look.button, false, new float[] {12, 5, 7, 10, 12, 15})
                    : chevron(dpi / 160f);
        }
        private Drawable ring(float v, float pen, float r, float sizeDp) {
            android.graphics.Path p = new android.graphics.Path();
            p.addCircle(v / 2, v / 2, r, android.graphics.Path.Direction.CW);
            ShapeDrawable d = (ShapeDrawable) strokes(dpi / 160f, v, pen, sizeDp, false);
            d.setShape(new PathShape(p, v, v));
            return d;
        }

        private View centered(View key, int w, int h) {
            FrameLayout f = new FrameLayout(ctx);
            f.addView(key, new FrameLayout.LayoutParams(look.kind.isEmpty() ? w : h, h, Gravity.CENTER));
            return f;
        }

        @Override void place() { new SurfaceControl.Transaction().setPosition(root, 0, taskHeight - height).apply(); }

        @Override void insets(WindowContainerTransaction wct, android.window.WindowContainerToken t, int h) { navInsets(wct, t, h); }

        /** the desktop's style: the colors of its title bar; else LightBarController's tint: dark over a light bar the app asks for, else light */
        void colors(ActivityManager.RunningTaskInfo i) {
            String k;
            if (!look.kind.isEmpty()) {
                int bg = bars.focused ? look.bg : look.bg2, fg = bars.focused ? look.fg : look.fg2;
                k = String.format("the desktop's colors #%08x on #%08x", fg, bg);
                if (k.equals(shownTint)) return;
                shownTint = k;
                (view != null ? view : back.getRootView()).setBackgroundColor(bg);
                int[][] states = {{android.R.attr.state_pressed}, {android.R.attr.state_hovered}, {}};
                for (ImageButton b : new ImageButton[] {back, home}) {
                    GradientDrawable o = new GradientDrawable();
                    o.setShape(GradientDrawable.OVAL);
                    int a = fg >>> 24;
                    o.setColor(new ColorStateList(states, look.kind.equals("kde") ? new int[] {fg, fg, 0} : new int[] {withAlpha(fg, a * 30 / 100), withAlpha(fg, a * 15 / 100), 0}));
                    b.setBackground(o);
                    b.setImageTintList(look.kind.equals("kde") ? new ColorStateList(states, new int[] {bg, bg, fg}) : ColorStateList.valueOf(fg));
                }
            } else {
                boolean light = i.taskDescription != null
                        && (i.taskDescription.getSystemBarsAppearance() & WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS) != 0;
                k = light ? "dark icons (a light navigation bar)" : "light icons";
                if (k.equals(shownTint)) return;
                shownTint = k;
                for (ImageButton b : new ImageButton[] {back, home, recents}) b.setImageTintList(ColorStateList.valueOf(light ? 0x99000000 : 0xffffffff));
            }
            if (view != null) D.log("window bar: task " + bars.task + ": navigation bar with " + k);
        }
    }

    private static int dp(int id) {
        Resources s = Resources.getSystem();
        return Math.round(s.getDimension(id) / s.getDisplayMetrics().density);
    }

    private static int withAlpha(int c, int a) { return (c & 0xffffff) | a << 24; }

    // the icons' outlines (vector pathData; viewport size): WMShell's header, SystemUI's navigation bar, Material's arrow_back
    private static final String ARROW_BACK = "M20,11H7.83l5.59,-5.59L12,4l-8,8 8,8 1.41,-1.41L7.83,13H20v-2z";
    private static final String MINIMIZE = "M160,800L160,720L800,720L800,800L160,800Z";
    private static final String MAXIMIZE = "M23.0,1.0v22.0H1V1h22zm-3,19H4V4h16v16z";
    private static final String RESTORE = "M23,16H8V1h15v15zm-12,-3V4h9v9h-9zM4,8H1v15h15v-3H4V8z";
    private static final String CLOSE = "M19,6.41L17.59,5 12,10.59 6.41,5 5,6.41 10.59,12 5,17.59 6.41,19 12,13.41 17.59,19 19,17.59 13.41,12z";
    private static final String SYSBAR_BACK = "M15.5417 1.66669C15.1833 1.66669 14.8417 1.76669 14.5333 1.94169L3.21667 8.74169C2.775 9.00002 2.5 9.48335 2.5 10"
            + "C2.5 10.5167 2.775 11 3.21667 11.2584L14.5333 18.05C14.8417 18.2334 15.1833 18.325 15.5417 18.325C16.625 18.325 17.5 17.45 17.5 16.3667"
            + "V3.62502C17.5 2.54169 16.625 1.66669 15.5417 1.66669Z";
    private static final String SYSBAR_HOME = "M10.0001 18.3334C5.40008 18.3334 1.66675 14.6 1.66675 10C1.66675 5.40002 5.40008 1.66669 10.0001 1.66669"
            + "C14.6001 1.66669 18.3334 5.40002 18.3334 10C18.3334 14.6 14.6001 18.3334 10.0001 18.3334Z";
    private static final String SYSBAR_RECENT = "M4.47634 2.5H15.5241C16.6164 2.5 17.5002 3.38382 17.5002 4.4761V15.5239C17.5002 16.6162 16.6164 17.5 15.5241 17.5"
            + "H4.47634C3.38407 17.5 2.50024 16.6162 2.50024 15.5239V4.4761C2.50024 3.38382 3.38407 2.5 4.47634 2.5Z";

}
