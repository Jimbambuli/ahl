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

/** Back besides the window bars' buttons, for all windows, as the starter sets it (AppConfig backkey, backswipe, AHL 8.3 §7). Back is always KEYCODE_BACK through InputDispatcher and the policy to the focused window, as SystemUI's KeyButtonView injects it. */
final class DesktopBack {
    private DesktopBack() {}

    private static Context context;
    private static Handler handler;
    private static InputMonitor monitor;
    private static InputEventReceiver receiver;
    private static final Region excluded = new Region();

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

    static void inject(int display, long downTime, int action, int flags) {
        KeyEvent k = new KeyEvent(downTime, SystemClock.uptimeMillis(), action, KeyEvent.KEYCODE_BACK, 0, 0, KeyCharacterMap.VIRTUAL_KEYBOARD, 0,
                flags | KeyEvent.FLAG_FROM_SYSTEM | KeyEvent.FLAG_VIRTUAL_HARD_KEY, InputDevice.SOURCE_KEYBOARD);
        k.setDisplayId(display);
        context.getSystemService(InputManager.class).injectInputEvent(k, InputManager.INJECT_INPUT_EVENT_MODE_ASYNC);
    }

    static synchronized void settings() {
        if (handler == null) return;
        String key = AppConfig.backKey();
        boolean swipe = AppConfig.get(AppConfig.STARTER, "backswipe") != null;
        D.log("desktop tasks: back swipe " + (swipe ? "on" : "off") + ", key " + (key == null ? "none" : key));
        handler.post(() -> swipe(swipe));
    }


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

    /** The user's shortcut (null: none) as the one custom input gesture Back: added first (AOSP refuses a reserved or taken key with IllegalArgumentException, the one before stays), then the others of type Back go. */
    static synchronized void shortcut(String key) {
        if (context == null) return;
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
                        monitor.pilferPointers();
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

        private void down(MotionEvent e) {
            int x = Math.round(e.getRawX()), y = Math.round(e.getRawY());
            ActivityManager.RunningTaskInfo t = at(x, y);
            if (t == null) return;
            Rect b = t.configuration.windowConfiguration.getBounds();
            float density = t.configuration.densityDpi / 160f;
            int edge = Math.round(30 * density);
            int[] bars = WindowBar.heights(t.taskId);
            boolean l = x < b.left + edge, r = x >= b.right - edge;
            if (!l && !r || y < b.top + bars[0] || y >= b.bottom - bars[1]) return;
            synchronized (excluded) { if (excluded.contains(x, y)) { D.log("desktop back: swipe of task " + t.taskId + ": in the app's exclusion"); return; } }
            task = t.taskId; left = l; allowed = true;
            downX = e.getRawX(); downY = e.getRawY();
            slop = ViewConfiguration.get(context).getScaledTouchSlop() * 0.75f;
            drag = 16 * density;
        }
    }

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
