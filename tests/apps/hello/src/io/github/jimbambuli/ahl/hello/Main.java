package io.github.jimbambuli.ahl.hello;

import android.app.Activity;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Process;
import android.text.Editable;
import android.text.TextWatcher;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Broker smoke test app: logs its lifecycle and permission answers; a small window on a #2a7f62 background (window.sh) that logs the input it receives. */
public class Main extends Activity {
    static void log(String s) { System.err.println("HELLO " + s); }

    /** Parcel.marshall of an app's Parcel, which is an RPC Parcel here (patch frameworks/base marshall-an-rpc-parcel): read back; one with a binder refused, as on a device. */
    static String marshall() {
        android.os.Parcel p = android.os.Parcel.obtain(), q = android.os.Parcel.obtain(), held = android.os.Parcel.obtain();
        try {
            p.writeInt(42);
            p.writeString("forty-two");
            byte[] bytes = p.marshall();
            q.unmarshall(bytes, 0, bytes.length);
            q.setDataPosition(0);
            String back = q.readInt() + " " + q.readString();
            held.writeStrongBinder(new android.os.Binder());
            String refused;
            try { held.marshall(); refused = "no"; } catch (RuntimeException e) { refused = "yes"; }
            return "read back " + back + ", with a binder refused " + refused;
        } catch (RuntimeException e) {
            return "failed " + e;
        } finally {
            p.recycle(); q.recycle(); held.recycle();
        }
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        log("onCreate " + getPackageName() + " uid " + Process.myUid() + " pid " + Process.myPid() + " app " + getApplication());
        // its one resource, replaced by its overlay when enabled (zygend.sh)
        int ov = getResources().getIdentifier("overlaid", "string", getPackageName());
        log("resource overlaid=" + (ov == 0 ? "-" : getString(ov)));
        try { System.loadLibrary("hellojni"); log("native " + Native.abi() + " add " + Native.add(40, 2) + " dir " + getApplicationInfo().nativeLibraryDir); }
        catch (Throwable t) { log("native failed " + t); }
        // a library linked to eglCreateNativeClientBufferANDROID (arm64.sh: the native bridge's libEGL has it, patch native_bridge_support client-buffer-of-egl)
        try { System.loadLibrary("helloegl"); log("egl client buffer library loaded"); }
        catch (Throwable t) { log("egl client buffer library failed " + t); }
        log("marshall " + marshall());
        if (getIntent().getBooleanExtra("io.github.jimbambuli.ahl.headless", false)) return;
        setTitle("Hello AHL");
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setBackgroundColor(0xff2a7f62);
        final TextView label = new TextView(this);
        label.setText("Hello from the broker");
        label.setTextSize(24);
        EditText edit = new EditText(this);
        edit.setHint("Type here");
        // focus target of clipboard.sh
        edit.setOnFocusChangeListener((v, f) -> log("edit focus " + f + " in touch mode " + v.isInTouchMode()));
        edit.addTextChangedListener(new TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
            public void onTextChanged(CharSequence s, int a, int b, int c) {}
            public void afterTextChanged(Editable e) { log("text \"" + e + "\""); }
        });
        Button button = new Button(this);
        button.setText("Press me");
        final int[] n = {0};
        button.setOnClickListener(v -> { n[0]++; label.setText("Pressed " + n[0]); log("click " + n[0]); });
        Button note = new Button(this);
        note.setText("Notify");
        note.setOnClickListener(v -> notifyDesktop());
        Button gl = new Button(this);
        gl.setText("GL");
        gl.setOnClickListener(v -> startActivity(new android.content.Intent(this, Gl.class)));
        Button vk = new Button(this);
        vk.setText("Vulkan");
        vk.setOnClickListener(v -> startActivity(new android.content.Intent(this, Vk.class)));
        // AOSP 16's buttons keep the arrow on hover (enableArrowIconOnHoverWhenClickable), so the hand is set explicitly (cursor.sh)
        note.setPointerIcon(android.view.PointerIcon.getSystemIcon(this, android.view.PointerIcon.TYPE_HAND));
        // own pointer over Vulkan (cursor.sh): 24x24 bitmap, hot spot 2,2
        android.graphics.Bitmap own = android.graphics.Bitmap.createBitmap(24, 24, android.graphics.Bitmap.Config.ARGB_8888);
        own.eraseColor(0xffcc0000);
        for (int y = 0; y < 12; y++) for (int x = 0; x < 12; x++) own.setPixel(x, y, 0xffffffff);
        vk.setPointerIcon(android.view.PointerIcon.create(own, 2, 2));
        // one that would cover the desktop beside the window, over GL
        android.graphics.Bitmap large = android.graphics.Bitmap.createBitmap(512, 512, android.graphics.Bitmap.Config.ARGB_8888);
        large.eraseColor(0xffcc0000);
        gl.setPointerIcon(android.view.PointerIcon.create(large, 2, 2));
        l.addView(label); l.addView(edit); l.addView(button); l.addView(note); l.addView(gl); l.addView(vk);
        setContentView(l);
        // view positions on every layout change (cursor.sh)
        l.addOnLayoutChangeListener((v, l0, t0, r0, b0, l1, t1, r1, b1) -> {
            StringBuilder at = new StringBuilder();
            String[] names = {"label", "edit", "button", "note", "vk", "gl"};
            android.view.View[] views = {label, edit, button, note, vk, gl};
            for (int i = 0; i < views.length; i++) {
                int[] p = new int[2];
                views[i].getLocationInWindow(p);
                at.append(' ').append(names[i]).append(' ').append(p[0]).append(',').append(p[1]).append(' ')
                        .append(views[i].getWidth()).append('x').append(views[i].getHeight());
            }
            log("views" + at + " task " + getTaskId());
        });
        // text field input type by broadcast (textinput.sh); the input restarts, text and focus stay
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                edit.setInputType(in.getIntExtra("type", android.text.InputType.TYPE_CLASS_TEXT));
                log("edit input type 0x" + Integer.toHexString(edit.getInputType()) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.INPUT_TYPE"), RECEIVER_EXPORTED);
        // by broadcast: over GL a pointer larger than any desktop shows (cursor.sh)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                android.graphics.Bitmap huge = android.graphics.Bitmap.createBitmap(2048, 2048, android.graphics.Bitmap.Config.ARGB_8888);
                huge.eraseColor(0xffcc0000);
                gl.setPointerIcon(android.view.PointerIcon.create(huge, 2, 2));
                log("huge pointer task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.HUGE_POINTER"), RECEIVER_EXPORTED);
        // whether the app finds a service by name (textinput.sh), by broadcast
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                String name = in.getStringExtra("name");
                Object b;
                try { b = Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, name); }
                catch (ReflectiveOperationException e) { b = e.getClass().getSimpleName(); }
                log("service " + name + " " + (b == null ? "not found" : "found " + b) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.SERVICE"), RECEIVER_EXPORTED);
        // a start without user input, in a task of its own (window.sh)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("start of Hidden in a task of its own");
                startActivity(new android.content.Intent(c, Hidden.class).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK
                        | android.content.Intent.FLAG_ACTIVITY_MULTIPLE_TASK));
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.START_HIDDEN"), RECEIVER_EXPORTED);
        // by broadcast (again: they go): two surfaces with buffer transforms and a third at half alpha, each above the window (window.sh)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { layers(l); }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.LAYERS"), RECEIVER_EXPORTED);
        // own toast view (window.sh): a window of no task (TYPE_TOAST), shown for LENGTH_LONG, by broadcast
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                android.view.View v = new android.view.View(Main.this);
                v.setBackgroundColor(0xff6a1b9a);
                v.setLayoutParams(new android.view.ViewGroup.LayoutParams(160, 96));
                android.widget.FrameLayout f = new android.widget.FrameLayout(Main.this);
                f.addView(v, new android.widget.FrameLayout.LayoutParams(160, 96));
                @SuppressWarnings("deprecation") android.widget.Toast t = new android.widget.Toast(Main.this);
                t.setView(f);
                t.setGravity(android.view.Gravity.TOP | android.view.Gravity.LEFT, 40, 60);
                t.setDuration(android.widget.Toast.LENGTH_LONG);
                t.show();
                log("toast view shown task " + getTaskId() + " at 40,60");
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.TOAST_VIEW"), RECEIVER_EXPORTED);
        // YCbCr layer over the window (window.sh): 64x64 surface written via ImageWriter as YUV_420_888, BT.601 limited, by broadcast (again: it goes)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { yuv(l); }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.YUV"), RECEIVER_EXPORTED);
        // moveTaskToBack by broadcast: the desktop minimizes the window (window.sh)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("moveTaskToBack " + moveTaskToBack(true) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.TO_BACK"), RECEIVER_EXPORTED);
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { notifyDesktop(); }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.NOTIFY"), RECEIVER_EXPORTED);
        // crash with the window shown (window.sh): the system's crash dialog is a window of no task
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("crash asked task " + getTaskId());
                throw new IllegalStateException("HELLO crash asked by the test");
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.CRASH"), RECEIVER_EXPORTED);
        // Back as the app gets it, by broadcast (windowbar.sh)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                        () -> log("back invoked task " + getTaskId()));
                log("back callback registered task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.BACK_CALLBACK"), RECEIVER_EXPORTED);
        // clipboard by broadcast (clipboard.sh): what the app reads (null while its window has no focus), or sets a text/HTML clip (extra "set") or a file clip (extra "file")
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                android.content.ClipboardManager cm = getSystemService(android.content.ClipboardManager.class);
                String set = in.getStringExtra("set"), file = in.getStringExtra("file");
                if (set != null) {
                    cm.setPrimaryClip(android.content.ClipData.newHtmlText("hello", set, "<b>" + set + "</b>"));
                    log("clip set \"" + set + "\" task " + getTaskId());
                    return;
                }
                if (file != null) {
                    try (java.io.FileOutputStream o = new java.io.FileOutputStream(new java.io.File(getFilesDir(), file))) {
                        if (file.endsWith(".png")) {
                            android.graphics.Bitmap b = android.graphics.Bitmap.createBitmap(40, 30, android.graphics.Bitmap.Config.ARGB_8888);
                            b.eraseColor(0xff2a7f62);
                            b.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, o);
                        } else o.write("file-content-R6e\n".getBytes());
                    } catch (java.io.IOException e) { log("clip file " + e); return; }
                    android.net.Uri u = android.net.Uri.parse("content://io.github.jimbambuli.ahl.hello.files/" + file);
                    cm.setPrimaryClip(android.content.ClipData.newUri(getContentResolver(), file, u));
                    log("clip set file " + file + " " + cm.getPrimaryClipDescription().getMimeType(0) + " task " + getTaskId());
                    return;
                }
                android.content.ClipData d = cm.getPrimaryClip();
                android.net.Uri u = d == null ? null : d.getItemAt(0).getUri();
                if (u != null) {
                    String what;
                    try (java.io.InputStream i = getContentResolver().openInputStream(u)) {
                        byte[] b = i.readAllBytes();
                        what = b.length + " bytes " + (b.length > 8 && b[0] == (byte) 0x89 && b[1] == 'P' ? "png" : new String(b).trim());
                    } catch (Exception e) { what = e.toString(); }
                    log("clip read uri " + d.getDescription().getMimeType(0) + " " + what + " task " + getTaskId());
                    return;
                }
                log("clip read " + (d == null ? "null" : "\"" + d.getItemAt(0).getText() + "\" html " + d.getItemAt(0).getHtmlText()) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.CLIP"), RECEIVER_EXPORTED);
        registerReceiver(new Limits(this), new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.LIMITS"), RECEIVER_EXPORTED);
        // bar insets on every change (windowbar.sh)
        final String[] insets = {null};
        getWindow().getDecorView().setOnApplyWindowInsetsListener((v, in) -> {
            String now = "captionBar " + in.getInsets(android.view.WindowInsets.Type.captionBar()) + " navigationBars "
                    + in.getInsets(android.view.WindowInsets.Type.navigationBars());
            if (!now.equals(insets[0])) { insets[0] = now; log("insets " + now + " task " + getTaskId()); }
            return v.onApplyWindowInsets(in);
        });
        // window bounds on every size change (a resize does not relaunch below the app's size buckets)
        getWindow().getDecorView().addOnLayoutChangeListener((v, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom) -> {
            if (right - left != oldRight - oldLeft || bottom - top != oldBottom - oldTop)
                log("window " + getWindowManager().getCurrentWindowMetrics().getBounds().toShortString() + " task " + getTaskId());
        });
    }

    /** A notification whose click opens Hidden, and a second with a broadcast action on a low-importance channel that the app cancels on CANCEL_ACTION. */
    void notifyDesktop() {
        android.app.NotificationManager nm = getSystemService(android.app.NotificationManager.class);
        nm.createNotificationChannel(new android.app.NotificationChannel("hello", "Hello", android.app.NotificationManager.IMPORTANCE_DEFAULT));
        nm.createNotificationChannel(new android.app.NotificationChannel("quiet", "Quiet", android.app.NotificationManager.IMPORTANCE_LOW));
        android.app.PendingIntent pi = android.app.PendingIntent.getActivity(this, 0, new android.content.Intent(this, Hidden.class),
                android.app.PendingIntent.FLAG_IMMUTABLE);
        nm.notify(1, new android.app.Notification.Builder(this, "hello").setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Hello note").setContentText("Click to open").setContentIntent(pi).setAutoCancel(true).build());
        String ping = getPackageName() + ".PING_ACTION";
        android.content.Context app = getApplicationContext();
        app.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { log("notification action " + in.getStringExtra("x")); }
        }, new android.content.IntentFilter(ping), RECEIVER_NOT_EXPORTED);
        app.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { nm.cancel(2); log("cancelled 2"); }
        }, new android.content.IntentFilter(getPackageName() + ".CANCEL_ACTION"), RECEIVER_EXPORTED);
        android.app.PendingIntent action = android.app.PendingIntent.getBroadcast(this, 1, new android.content.Intent(ping).setPackage(getPackageName())
                .putExtra("x", "ping"), android.app.PendingIntent.FLAG_IMMUTABLE);
        nm.notify(2, new android.app.Notification.Builder(this, "quiet").setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Hello action").setContentText("With a button")
                .addAction(new android.app.Notification.Action.Builder(null, "Ping", action).build()).build());
        log("notified");
    }

    void probeComponents() {
        final String own = "io.github.jimbambuli.ahl.hello.PING";
        android.content.Context app = getApplicationContext();
        app.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("broadcast registered got " + in.getAction() + " x=" + in.getStringExtra("x"));
            }
        }, new android.content.IntentFilter(own), RECEIVER_NOT_EXPORTED);
        sendBroadcast(new android.content.Intent(own).setPackage(getPackageName()).putExtra("x", "direct"));
        try {
            android.app.PendingIntent.getBroadcast(this, 1, new android.content.Intent(own).setPackage(getPackageName()).putExtra("x", "pending"),
                    android.app.PendingIntent.FLAG_IMMUTABLE).send();
        } catch (Exception e) { log("pendingintent: " + e); }
        android.content.ComponentName rcv = new android.content.ComponentName("io.github.jimbambuli.ahl.prov", "io.github.jimbambuli.ahl.hello.Rcv");
        app.sendOrderedBroadcast(new android.content.Intent("io.github.jimbambuli.ahl.ORDERED").setComponent(rcv), null, new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { log("ordered result " + getResultData()); }
        }, null, 0, null, null);
        android.content.Intent svc = new android.content.Intent("io.github.jimbambuli.ahl.BIND").setComponent(new android.content.ComponentName("io.github.jimbambuli.ahl.prov", "io.github.jimbambuli.ahl.hello.Svc"));
        startService(new android.content.Intent("io.github.jimbambuli.ahl.START").setComponent(svc.getComponent()));
        boolean ok = app.bindService(svc, new android.content.ServiceConnection() {
            @Override public void onServiceConnected(android.content.ComponentName n, android.os.IBinder b) {
                android.os.Parcel d = android.os.Parcel.obtain(b), r = android.os.Parcel.obtain();
                try { b.transact(android.os.IBinder.FIRST_CALL_TRANSACTION, d, r, 0); log("service connected " + n.getShortClassName() + " answers " + r.readString()); }
                catch (android.os.RemoteException e) { log("service call: " + e); }
                finally { d.recycle(); r.recycle(); }
                app.unbindService(this);
            }
            @Override public void onServiceDisconnected(android.content.ComponentName n) { log("service disconnected"); }
        }, BIND_AUTO_CREATE);
        log("bindService " + ok);
    }

    interface Probe { Object get() throws Exception; }
    void probe(String what, Probe p) {
        String r;
        try { Object o = p.get(); r = String.valueOf(o instanceof int[] ? java.util.Arrays.toString((int[]) o) : o); }
        catch (Throwable e) { r = e.getClass().getSimpleName(); }
        log("service " + what + " = " + r);
    }
    void probeServices() {
        probe("uimode.getCurrentModeType", () -> ((android.app.UiModeManager) getSystemService(UI_MODE_SERVICE)).getCurrentModeType());
        probe("uimode.getNightMode", () -> ((android.app.UiModeManager) getSystemService(UI_MODE_SERVICE)).getNightMode());
        probe("vibrator.hasVibrator", () -> ((android.os.Vibrator) getSystemService(VIBRATOR_SERVICE)).hasVibrator());
        probe("vibrator.vibrate", () -> { ((android.os.Vibrator) getSystemService(VIBRATOR_SERVICE)).vibrate(android.os.VibrationEffect.createOneShot(20, 255)); return "ok"; });
        probe("vibrator_manager.getVibratorIds", () -> ((android.os.VibratorManager) getSystemService(VIBRATOR_MANAGER_SERVICE)).getVibratorIds());
        probe("connectivity.getActiveNetwork", () -> ((android.net.ConnectivityManager) getSystemService(CONNECTIVITY_SERVICE)).getActiveNetwork());
        probe("connectivity.getActiveNetworkInfo", () -> ((android.net.ConnectivityManager) getSystemService(CONNECTIVITY_SERVICE)).getActiveNetworkInfo());
        probe("connectivity.registerDefaultNetworkCallback", () -> { ((android.net.ConnectivityManager) getSystemService(CONNECTIVITY_SERVICE))
                .registerDefaultNetworkCallback(new android.net.ConnectivityManager.NetworkCallback()); return "ok"; });
        probe("connectivity.isActiveNetworkMetered", () -> ((android.net.ConnectivityManager) getSystemService(CONNECTIVITY_SERVICE)).isActiveNetworkMetered());
        probe("accessibility.isEnabled", () -> ((android.view.accessibility.AccessibilityManager) getSystemService(ACCESSIBILITY_SERVICE)).isEnabled());
        probe("accessibility.isTouchExplorationEnabled", () -> ((android.view.accessibility.AccessibilityManager) getSystemService(ACCESSIBILITY_SERVICE)).isTouchExplorationEnabled());
        probe("autofill.isEnabled", () -> ((android.view.autofill.AutofillManager) getSystemService(android.view.autofill.AutofillManager.class)).isEnabled());
        probe("textservices", () -> getSystemService(TEXT_SERVICES_MANAGER_SERVICE));
        probe("content_capture", () -> getSystemService(android.view.contentcapture.ContentCaptureManager.class));
        probe("netstats", () -> getSystemService(NETWORK_STATS_SERVICE));
    }

    String signer(String pkg) {
        try {
            PackageManager pm = getPackageManager();
            android.content.pm.Signature[] a = pm.getPackageInfo(pkg, PackageManager.GET_SIGNATURES).signatures;
            android.content.pm.Signature[] b = pm.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo.getApkContentsSigners();
            return "signatures " + sha256(a) + " signingInfo " + sha256(b);
        } catch (PackageManager.NameNotFoundException e) { return "not installed"; }
    }
    static String sha256(android.content.pm.Signature[] s) {
        if (s == null || s.length == 0) return "none";
        try {
            StringBuilder h = new StringBuilder();
            for (byte x : java.security.MessageDigest.getInstance("SHA-256").digest(s[0].toByteArray())) h.append(String.format("%02x", x));
            return h.substring(0, 16) + (s.length > 1 ? "+" + (s.length - 1) : "");
        } catch (java.security.NoSuchAlgorithmException e) { throw new RuntimeException(e); }
    }

    @Override protected void onStart() { super.onStart(); log("onStart"); }

    @Override protected void onDestroy() { super.onDestroy(); log("onDestroy task " + getTaskId()); }

    @Override public boolean dispatchTouchEvent(android.view.MotionEvent e) {
        if (e.getActionMasked() != android.view.MotionEvent.ACTION_MOVE)
            log("touch " + android.view.MotionEvent.actionToString(e.getActionMasked()) + " at " + (int) e.getX() + "," + (int) e.getY() + " task " + getTaskId());
        return super.dispatchTouchEvent(e);
    }

    @Override public boolean dispatchGenericMotionEvent(android.view.MotionEvent e) {
        if (e.getActionMasked() == android.view.MotionEvent.ACTION_SCROLL)
            log("scroll v " + e.getAxisValue(android.view.MotionEvent.AXIS_VSCROLL) + " h " + e.getAxisValue(android.view.MotionEvent.AXIS_HSCROLL)
                    + " at " + (int) e.getX() + "," + (int) e.getY() + " task " + getTaskId());
        return super.dispatchGenericMotionEvent(e);
    }

    @Override public boolean dispatchKeyEvent(android.view.KeyEvent e) {
        log("key " + (e.getAction() == android.view.KeyEvent.ACTION_DOWN ? "down " : "up ") + android.view.KeyEvent.keyCodeToString(e.getKeyCode()) + " task " + getTaskId());
        // key L starts another app from the active window, at an activity that goes on to its main one (window.sh)
        if (e.getAction() == android.view.KeyEvent.ACTION_UP && e.getKeyCode() == android.view.KeyEvent.KEYCODE_L) {
            log("start of io.github.jimbambuli.ahl.st");
            startActivity(new android.content.Intent(android.content.Intent.ACTION_MAIN)
                    .setClassName("io.github.jimbambuli.ahl.st", "io.github.jimbambuli.ahl.st.Tramp")
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
        }
        // T and U: the same start by timer, 2 s and 12 s after the key (window.sh: focus within AOSP's 10 s grace period)
        if (e.getAction() == android.view.KeyEvent.ACTION_UP && (e.getKeyCode() == android.view.KeyEvent.KEYCODE_T
                || e.getKeyCode() == android.view.KeyEvent.KEYCODE_U)) {
            final long ms = e.getKeyCode() == android.view.KeyEvent.KEYCODE_T ? 2000 : 12000;
            log("start of io.github.jimbambuli.ahl.st in " + ms + " ms");
            getWindow().getDecorView().postDelayed(() -> {
                log("start of io.github.jimbambuli.ahl.st after " + ms + " ms");
                startActivity(new android.content.Intent(android.content.Intent.ACTION_MAIN)
                        .setClassName("io.github.jimbambuli.ahl.st", "io.github.jimbambuli.ahl.st.Tramp")
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
            }, ms);
        }
        // G: dialog, P: popup, each its own colour, same key removes it (window.sh: non-task windows land in the task's window)
        if (e.getAction() == android.view.KeyEvent.ACTION_UP && e.getKeyCode() == android.view.KeyEvent.KEYCODE_G) dialog();
        if (e.getAction() == android.view.KeyEvent.ACTION_UP && e.getKeyCode() == android.view.KeyEvent.KEYCODE_P) {
            if (popup == null) {
                popup = new android.widget.PopupWindow(coloured(0xfff9a825), 200, 120);
                popup.showAtLocation(getWindow().getDecorView(), android.view.Gravity.TOP | android.view.Gravity.LEFT, 40, 40);
                log("popup shown task " + getTaskId());
            } else {
                popup.dismiss();
                popup = null;
                log("popup dismissed task " + getTaskId());
            }
        }
        return super.dispatchKeyEvent(e);
    }

    private android.widget.PopupWindow popup;

    // three 128x192 surfaces at the top with 96x64 buffers turned a quarter (shown 64x96, drawn twice as large); asked again, they go. BUFFER_TRANSFORM_*: 4 a quarter turn clockwise, 5 a horizontal flip then the turn
    private void layers(LinearLayout l) {
        android.view.View had = l.findViewWithTag("layers");
        if (had != null) {
            l.removeView(had);
            log("layers removed task " + getTaskId());
            return;
        }
        LinearLayout row = new LinearLayout(this);
        row.setTag("layers");
        row.addView(layer(4, false), new LinearLayout.LayoutParams(128, 192));
        android.view.View gap = new android.view.View(this);
        row.addView(gap, new LinearLayout.LayoutParams(32, 192));
        row.addView(layer(5, false), new LinearLayout.LayoutParams(128, 192));
        android.view.View gap2 = new android.view.View(this);
        row.addView(gap2, new LinearLayout.LayoutParams(32, 192));
        row.addView(layer(0, true), new LinearLayout.LayoutParams(128, 192));
        l.addView(row, 0);
        log("layers asked task " + getTaskId());
    }

    private android.media.ImageWriter yuvWriter;

    private void yuv(LinearLayout l) {
        android.view.View had = l.findViewWithTag("yuv");
        if (had != null) {
            l.removeView(had);
            if (yuvWriter != null) yuvWriter.close();
            yuvWriter = null;
            log("yuv removed task " + getTaskId());
            return;
        }
        final android.view.SurfaceView v = new android.view.SurfaceView(this);
        v.setTag("yuv");
        v.setZOrderOnTop(true);
        v.getHolder().setFixedSize(64, 64);
        v.getHolder().addCallback(new android.view.SurfaceHolder.Callback() {
            @Override public void surfaceCreated(android.view.SurfaceHolder h) {}
            @Override public void surfaceChanged(android.view.SurfaceHolder h, int format, int w, int ht) {
                boolean drawn = false;
                try {  // the writer stays until the surface goes
                    if (yuvWriter != null) yuvWriter.close();
                    // the image's format, not the builder's hardware buffer format: a data space on the builder takes the latter
                    android.media.ImageWriter iw = yuvWriter = new android.media.ImageWriter.Builder(h.getSurface()).setWidthAndHeight(64, 64)
                            .setImageFormat(android.graphics.ImageFormat.YUV_420_888).setMaxImages(2).build();
                    android.media.Image img = iw.dequeueInputImage();
                    img.setDataSpace(android.hardware.DataSpace.DATASPACE_BT601_625);
                    android.media.Image.Plane[] p = img.getPlanes();
                    byte[] value = {81, 90, (byte) 240};
                    for (int i = 0; i < 3; i++) {
                        int size = i == 0 ? 64 : 32;
                        java.nio.ByteBuffer b = p[i].getBuffer();
                        for (int y = 0; y < size; y++)
                            for (int x = 0; x < size; x++) b.put(y * p[i].getRowStride() + x * p[i].getPixelStride(), value[i]);
                    }
                    iw.queueInputImage(img);
                    drawn = true;
                } catch (RuntimeException e) { log("yuv failed " + e); }
                log("yuv drawn " + drawn + " " + w + "x" + ht + " task " + getTaskId());
            }
            @Override public void surfaceDestroyed(android.view.SurfaceHolder h) {}
        });
        l.addView(v, 0, new LinearLayout.LayoutParams(128, 128));
        log("yuv asked task " + getTaskId());
    }

    private android.view.SurfaceView layer(final int transform, final boolean half) {
        final android.view.SurfaceView v = new android.view.SurfaceView(this);
        v.setZOrderOnTop(true);
        if (half) v.setAlpha(0.5f);
        boolean turned = (transform & 4) != 0;
        v.getHolder().setFixedSize(turned ? 64 : 96, turned ? 96 : 64);
        v.getHolder().addCallback(new android.view.SurfaceHolder.Callback() {
            @Override public void surfaceCreated(android.view.SurfaceHolder h) {}
            @Override public void surfaceChanged(android.view.SurfaceHolder h, int format, int w, int ht) {
                int[] p = new int[2];
                v.getLocationInWindow(p);
                log("layer transform " + transform + " alpha " + v.getAlpha() + " drawn "
                        + Native.quarters(h.getSurface(), transform, 96, 64, half) + " at " + p[0] + "," + p[1] + " " + w + "x" + ht
                        + " task " + getTaskId());
            }
            @Override public void surfaceDestroyed(android.view.SurfaceHolder h) {}
        });
        return v;
    }

    private android.view.View coloured(int colour) {
        android.view.View v = new android.view.View(this);
        v.setBackgroundColor(colour);
        return v;
    }

    private void dialog() {
        final android.app.Dialog d = new android.app.Dialog(this);
        d.requestWindowFeature(android.view.Window.FEATURE_NO_TITLE);
        d.setContentView(coloured(0xffc2185b), new android.view.ViewGroup.LayoutParams(240, 160));
        d.setOnKeyListener((dialog, code, event) -> {
            if (event.getAction() != android.view.KeyEvent.ACTION_UP || code != android.view.KeyEvent.KEYCODE_G) return false;
            dialog.dismiss();
            log("dialog dismissed task " + getTaskId());
            return true;
        });
        d.show();
        log("dialog shown task " + getTaskId());
    }

    // focus: lost when the desktop activates a non-Android window (window.sh)
    @Override public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        log("window focus " + hasFocus + " task " + getTaskId());
    }

    @Override protected void onStop() {
        super.onStop();
        log("onStop task " + getTaskId());
    }

    @Override protected void onResume() {
        super.onResume();
        log("density " + getResources().getDisplayMetrics().densityDpi + " task " + getTaskId());
        log("night " + ((getResources().getConfiguration().uiMode & android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                == android.content.res.Configuration.UI_MODE_NIGHT_YES) + " task " + getTaskId());
        if (android.os.Build.VERSION.SDK_INT >= 34) log(String.format("palette %06x %06x", getColor(android.R.color.system_accent1_500) & 0xffffff,
                getColor(android.R.color.system_primary_light) & 0xffffff) + " task " + getTaskId());   // Android's colors (accent.sh); before fontscale, which display.sh waits for
        log("fontscale " + getResources().getConfiguration().fontScale + " task " + getTaskId());
        for (String p : new String[] {"android.permission.CAMERA", "android.permission.RECORD_AUDIO", "android.permission.INTERNET",
                "android.permission.FAKE_PACKAGE_SIGNATURE"})
            log("checkSelfPermission(" + p + ") = " + (checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED ? "GRANTED" : "DENIED"));
        for (String p : new String[] {getPackageName(), "com.google.android.gms", "com.android.vending"}) log("signature " + p + " " + signer(p));
        android.content.ContentResolver cr = getContentResolver();
        String w;
        try { android.provider.Settings.System.putInt(cr, android.provider.Settings.System.SCREEN_OFF_TIMEOUT, 1); w = "allowed"; }
        catch (SecurityException e) { w = "SecurityException"; }
        log("settings screen_off_timeout=" + android.provider.Settings.System.getString(cr, android.provider.Settings.System.SCREEN_OFF_TIMEOUT)
                + " window_animation_scale=" + android.provider.Settings.Global.getString(cr, android.provider.Settings.Global.WINDOW_ANIMATION_SCALE)
                + " android_id=" + (android.provider.Settings.Secure.getString(cr, android.provider.Settings.Secure.ANDROID_ID) != null ? "set" : "null")
                + " (" + android.provider.Settings.Secure.getString(cr, android.provider.Settings.Secure.ANDROID_ID) + ")"
                + " system write " + w);
        android.net.Uri pu = android.net.Uri.parse("content://io.github.jimbambuli.ahl.prov/answer");
        probe("provider getType", () -> cr.getType(pu));
        probe("provider query", () -> { try (android.database.Cursor c = cr.query(pu, null, null, null, null)) {
            return c != null && c.moveToFirst() ? c.getString(0) + "=" + c.getInt(1) + " caller " + c.getInt(2) : "none"; } });
        probe("provider call", () -> { Bundle r = cr.call(android.net.Uri.parse("content://io.github.jimbambuli.ahl.prov"), "ping", "x", null);
            return r != null ? r.getString("reply") : null; });
        log("own pid " + android.os.Process.myPid() + " uid " + android.os.Process.myUid() + " processes visible "
                + new java.io.File("/proc").list((d, n) -> n.matches("[0-9]+")).length);
        try (android.content.ContentProviderClient sc = cr.acquireContentProviderClient("settings");
             android.content.ContentProviderClient pc = cr.acquireContentProviderClient("io.github.jimbambuli.ahl.prov")) {
            for (int round = 0; round < 2; round++) {  // round 0 warms up
                long t0 = System.nanoTime();
                for (int i = 0; i < 500; i++) sc.call("GET_system", "screen_off_timeout", null);
                long t1 = System.nanoTime();
                for (int i = 0; i < 500; i++) pc.call("ping", "x", null);
                long t2 = System.nanoTime();
                if (round == 1) log("latency call us: broker " + (t1 - t0) / 500000 + "." + (t1 - t0) / 50000 % 10
                        + " forwarded " + (t2 - t1) / 500000 + "." + (t2 - t1) / 50000 % 10);
            }
        } catch (Exception e) { log("latency: " + e); }
        try { cr.query(android.net.Uri.parse("content://io.github.jimbambuli.ahl.prov.private/x"), null, null, null, null); log("provider private: opened (unexpected)"); }
        catch (SecurityException e) { log("provider private: SecurityException"); }
        probeServices();
        probeComponents();
        log("onResume wall " + System.currentTimeMillis());
        if (getIntent().getBooleanExtra("io.github.jimbambuli.ahl.headless", false)) finish();
    }
}
