package ahl;

import android.app.ActivityManager;
import android.app.WindowConfiguration;
import android.content.Context;
import android.graphics.Rect;
import android.graphics.Region;
import android.hardware.input.InputGestureData;
import android.hardware.input.InputManager;
import android.hardware.input.KeyGestureEvent;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import android.view.Display;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.InputEventReceiver;
import android.view.InputMonitor;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.ViewConfiguration;

/**
 * Back besides the window bars' buttons (AHL 8.3 §7, decision 13.12.2026: E2, E3), for all windows, as the starter sets it
 * (AppConfig backkey, backswipe). Back is always KEYCODE_BACK through InputDispatcher and the policy to the focused window, as
 * SystemUI's KeyButtonView injects it ({@link #inject}; the window bars' buttons too).
 * <ul>
 * <li>The keyboard shortcut: one of AOSP's custom input gestures (InputManager.addCustomInputGesture: a key trigger with
 *     KEY_GESTURE_TYPE_BACK; InputManagerService keeps them itself, input_gestures.xml); this desktop role handles the gesture
 *     as WMShell's BackAnimationController does (registerKeyGestureEventHandler for KEY_GESTURE_TYPE_BACK; without that
 *     handler KeyGestureController swallows the key and nothing happens). WMShell starts its back animation there; without
 *     WMShell, Back is the key. AOSP refuses reserved shortcuts and system keys: the starter hears it (AppConfig).
 *     AOSP's own Back shortcuts (Meta+Escape, Meta+Left) are the same gesture and act alike where the desktop lets them through.</li>
 * <li>The swipe (off by default): Android's back gesture at the edge of a task's window, as SystemUI's EdgeBackGestureHandler
 *     recognizes it, through a gesture monitor of the display (InputManager.monitorGestureInput): a press within the edge
 *     (config_backGestureInset of the gestural navigation overlay, 30 dp) at the left or right side of the task below its
 *     caption and above its navigation bar (WindowBar) and outside the apps' system gesture exclusion, a horizontal move
 *     beyond 0.75 of the touch slop takes the pointer from the app (pilferPointers: it gets ACTION_CANCEL), and releasing it at
 *     least navigation_edge_action_drag_threshold (16 dp, SystemUI) inward is Back; a vertical move, a second pointer or a
 *     long press end it. The monitor's coordinates are the display's, the edges the task's (its bounds on the display). A
 *     finger, and the mouse with its primary button held (a named deviation: EdgeBackGestureHandler leaves out a mouse's
 *     presses, isButtonPressFromMouse; decision E2 asks for the mouse). Not the touchpad's swipes (the desktop's).</li>
 * <li>The mouse's back side button is Back as AOSP has it (InputReader: BUTTON_BACK -> KEYCODE_BACK), no setting (E3).</li>
 * </ul>
 */
final class DesktopBack {
    private DesktopBack() {}

    private static Context context;
    private static Handler handler;   // "desktop-back": the key gestures' handler and the swipe's monitor
    private static InputMonitor monitor;
    private static InputEventReceiver receiver;
    private static final Region excluded = new Region();   // the apps' system gesture exclusion on the display (display pixels)

    /** The desktop's role (DesktopTasks.serve): the handler of the Back gesture, the user's shortcut and swipe as set. */
    static synchronized void start(Context ctx) {
        if (handler != null) return;
        context = ctx;
        HandlerThread t = new HandlerThread("desktop-back");
        t.start();
        handler = new Handler(t.getLooper());
        InputManager im = ctx.getSystemService(InputManager.class);
        im.registerKeyGestureEventHandler(java.util.List.of(KeyGestureEvent.KEY_GESTURE_TYPE_BACK), (e, focused) -> {
            int display = e.getDisplayId() != Display.INVALID_DISPLAY ? e.getDisplayId() : Display.DEFAULT_DISPLAY;
            D.log("desktop back: key gesture Back on display " + display + " (" + e + ")");
            long now = SystemClock.uptimeMillis();
            inject(display, now, KeyEvent.ACTION_DOWN, 0);
            inject(display, now, KeyEvent.ACTION_UP, 0);
        });
        try {
            android.view.WindowManagerGlobal.getWindowManagerService().registerSystemGestureExclusionListener(
                    new android.view.ISystemGestureExclusionListener.Stub() {
                        @Override public void onSystemGestureExclusionChanged(int display, Region r, Region unrestricted) {
                            synchronized (excluded) { excluded.set(r); }
                        }
                    }, Display.DEFAULT_DISPLAY);
        } catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        String key = AppConfig.backKey();
        try { shortcut(key); } catch (IllegalArgumentException e) { D.warn("desktop back: " + e.getMessage()); }
        settings();
    }

    /** KEYCODE_BACK as SystemUI's KeyButtonView injects it, on display (canceled: FLAG_CANCELED at the up) */
    static void inject(int display, long downTime, int action, int flags) {
        KeyEvent k = new KeyEvent(downTime, SystemClock.uptimeMillis(), action, KeyEvent.KEYCODE_BACK, 0, 0, KeyCharacterMap.VIRTUAL_KEYBOARD, 0,
                flags | KeyEvent.FLAG_FROM_SYSTEM | KeyEvent.FLAG_VIRTUAL_HARD_KEY, InputDevice.SOURCE_KEYBOARD);
        k.setDisplayId(display);
        context.getSystemService(InputManager.class).injectInputEvent(k, InputManager.INJECT_INPUT_EVENT_MODE_ASYNC);
    }

    /** the starter's settings as they are (AppConfig backswipe, backkey): logged, the swipe's monitor made or ended */
    static synchronized void settings() {
        if (handler == null) return;
        String key = AppConfig.backKey();
        boolean swipe = AppConfig.get(AppConfig.STARTER, "backswipe") != null;
        D.log("desktop tasks: back swipe " + (swipe ? "on" : "off") + ", key " + (key == null ? "none" : key));
        handler.post(() -> swipe(swipe));
    }

    // ---- the shortcut

    /** A key of the starter's setting ("CTRL+ALT+SHIFT+META+" before a KeyEvent name without KEYCODE_) as AOSP's key trigger. */
    static InputGestureData gesture(String key) {
        int meta = 0;
        String[] parts = key.split("\\+");
        for (int i = 0; i < parts.length - 1; i++)
            switch (parts[i]) {
                case "CTRL": meta |= KeyEvent.META_CTRL_ON; break;
                case "ALT": meta |= KeyEvent.META_ALT_ON; break;
                case "SHIFT": meta |= KeyEvent.META_SHIFT_ON; break;
                case "META": meta |= KeyEvent.META_META_ON; break;
                default: throw new IllegalArgumentException("backkey: " + key);
            }
        int code = KeyEvent.keyCodeFromString("KEYCODE_" + parts[parts.length - 1]);
        if (code == KeyEvent.KEYCODE_UNKNOWN) throw new IllegalArgumentException("backkey: " + key);
        return new InputGestureData.Builder().setTrigger(InputGestureData.createKeyTrigger(code, meta))
                .setKeyGestureType(KeyGestureEvent.KEY_GESTURE_TYPE_BACK).build();
    }

    /**
     * The user's shortcut (null: none) as the one custom input gesture Back: added first (AOSP refuses a reserved one, a system
     * key or one another gesture has: IllegalArgumentException "backkey: KEY is taken", the one before stays), then the
     * others of type Back go (one before, or one InputManagerService kept from an earlier world).
     */
    static synchronized void shortcut(String key) {
        if (context == null) return;   // the broker's desktop role is not there (no Wayland bridge): kept for its start
        InputManager im = context.getSystemService(InputManager.class);
        InputGestureData want = key == null ? null : gesture(key);
        if (want != null) {
            int rc = im.addCustomInputGesture(want);
            if (rc != InputManager.CUSTOM_INPUT_GESTURE_RESULT_SUCCESS && !(rc == InputManager.CUSTOM_INPUT_GESTURE_RESULT_ERROR_ALREADY_EXISTS
                    && im.getCustomInputGestures(null).contains(want))) {
                D.warn("desktop back: shortcut " + key + " refused by the input manager (" + rc + ")");
                throw new IllegalArgumentException("backkey: " + key + " is taken");
            }
        }
        for (InputGestureData g : im.getCustomInputGestures(null))
            if (g.getAidlData().gestureType == KeyGestureEvent.KEY_GESTURE_TYPE_BACK && !g.equals(want)) {
                int rc = im.removeCustomInputGesture(g);
                D.log("desktop back: shortcut " + g.getTrigger() + " removed (" + rc + ")");
            }
        D.log("desktop back: shortcut " + (key == null ? "none" : key + " (" + want.getTrigger() + ")"));
    }

    // ---- the swipe (the thread's)

    private static void swipe(boolean on) {
        if (on == (monitor != null)) return;
        if (!on) {
            receiver.dispose(); monitor.dispose();
            receiver = null; monitor = null;
            D.log("desktop back: swipe off");
            return;
        }
        monitor = context.getSystemService(InputManager.class).monitorGestureInput("ahl.DesktopBack", Display.DEFAULT_DISPLAY);
        receiver = new Swipe(monitor, handler.getLooper());
        D.log("desktop back: swipe on (a gesture monitor of display " + Display.DEFAULT_DISPLAY + ")");
    }

    /** EdgeBackGestureHandler's recognition (onMotionEvent without its back animation and ML model) */
    private static final class Swipe extends InputEventReceiver {
        private final InputMonitor monitor;
        private boolean allowed, crossed;
        private int task;
        private boolean left;
        private float downX, downY, slop, drag;

        Swipe(InputMonitor m, android.os.Looper looper) { super(m.getInputChannel(), looper); monitor = m; }

        @Override public void onInputEvent(InputEvent ev) {
            try { if (ev instanceof MotionEvent) motion((MotionEvent) ev); }
            finally { finishInputEvent(ev, false); }
        }

        private void motion(MotionEvent e) {
            int a = e.getActionMasked();
            if (a == MotionEvent.ACTION_DOWN) {
                allowed = crossed = false;
                boolean mouse = e.isFromSource(InputDevice.SOURCE_MOUSE) && e.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE;
                if (mouse && (e.getButtonState() & MotionEvent.BUTTON_PRIMARY) == 0) return;
                down(e);
                return;
            }
            if (!allowed) return;
            switch (a) {
                case MotionEvent.ACTION_POINTER_DOWN: end("a second pointer"); return;
                case MotionEvent.ACTION_CANCEL: end("canceled"); return;
                case MotionEvent.ACTION_MOVE:
                    if (crossed) return;
                    if (e.getEventTime() - e.getDownTime() > ViewConfiguration.getLongPressTimeout()) { end("a long press"); return; }
                    float dx = Math.abs(e.getRawX() - downX), dy = Math.abs(e.getRawY() - downY);
                    if (dy > dx && dy > slop) end("a vertical move");
                    else if (dx > dy && dx > slop) {
                        crossed = true;
                        monitor.pilferPointers();   // the app's pointer ends (ACTION_CANCEL), as without a back animation
                        D.log("desktop back: swipe at the " + (left ? "left" : "right") + " edge of task " + task + ": the pointer taken from the app");
                    }
                    return;
                case MotionEvent.ACTION_UP: {
                    float in = left ? e.getRawX() - downX : downX - e.getRawX();
                    allowed = false;
                    if (!crossed || in < drag) { D.log("desktop back: swipe of task " + task + " ended without Back (" + Math.round(in) + " px inward)"); return; }
                    D.log("desktop back: swipe Back of task " + task + " (" + Math.round(in) + " px inward)");
                    long now = SystemClock.uptimeMillis();
                    inject(e.getDisplayId(), now, KeyEvent.ACTION_DOWN, 0);
                    inject(e.getDisplayId(), now, KeyEvent.ACTION_UP, 0);
                    return;
                }
                default:
            }
        }

        private void end(String why) {
            allowed = false;
            D.log("desktop back: swipe of task " + task + " ended: " + why);
        }

        /** a press within the edge of a task's window, not in its bars nor in an app's exclusion */
        private void down(MotionEvent e) {
            int x = Math.round(e.getRawX()), y = Math.round(e.getRawY());
            ActivityManager.RunningTaskInfo t = at(x, y);
            if (t == null) return;
            Rect b = t.configuration.windowConfiguration.getBounds();
            float density = t.configuration.densityDpi / 160f;
            int edge = Math.round(30 * density);   // config_backGestureInset of NavigationBarModeGesturalOverlay
            int[] bars = WindowBar.heights(t.taskId);
            boolean l = x < b.left + edge, r = x >= b.right - edge;
            if (!l && !r || y < b.top + bars[0] || y >= b.bottom - bars[1]) return;
            synchronized (excluded) { if (excluded.contains(x, y)) { D.log("desktop back: swipe of task " + t.taskId + ": in the app's exclusion"); return; } }
            task = t.taskId; left = l; allowed = true;
            downX = e.getRawX(); downY = e.getRawY();
            slop = ViewConfiguration.get(context).getScaledTouchSlop() * 0.75f;   // EdgeBackGestureHandler's BACK_GESTURE_SLOP_MULTIPLIER
            drag = 16 * density;   // SystemUI's navigation_edge_action_drag_threshold
        }
    }

    /** the topmost visible task of an app whose bounds on the display hold x, y (null: none) */
    private static ActivityManager.RunningTaskInfo at(int x, int y) {
        com.android.server.wm.ActivityTaskManagerService atm = DesktopTasks.served();
        if (atm == null) return null;
        long id = android.os.Binder.clearCallingIdentity();
        try {
            for (ActivityManager.RunningTaskInfo i : atm.getTasks(Integer.MAX_VALUE)) {
                if (!i.isVisible || i.getActivityType() != WindowConfiguration.ACTIVITY_TYPE_STANDARD) continue;
                if (i.configuration.windowConfiguration.getBounds().contains(x, y)) return i;
            }
            return null;
        } finally { android.os.Binder.restoreCallingIdentity(id); }
    }
}
