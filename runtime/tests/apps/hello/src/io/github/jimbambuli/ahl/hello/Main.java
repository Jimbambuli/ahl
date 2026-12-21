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

/** Test app for the broker smoke test: logs its lifecycle and the broker's permission answers; a small window
 *  (label, text field, button) for the windowed test (tests/smoke/gui.sh), on a background of its own colour (#2a7f62) whose
 *  pixels a screenshot finds, and its input as the activity receives it (tests/smoke/window.sh). */
public class Main extends Activity {
    static void log(String s) { System.err.println("HELLO " + s); }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        log("onCreate " + getPackageName() + " uid " + Process.myUid() + " pid " + Process.myPid() + " app " + getApplication());
        // its one resource, which its overlay replaces when enabled (tests/smoke/zygend.sh)
        int ov = getResources().getIdentifier("overlaid", "string", getPackageName());
        log("resource overlaid=" + (ov == 0 ? "-" : getString(ov)));
        try { System.loadLibrary("hellojni"); log("native " + Native.abi() + " add " + Native.add(40, 2) + " dir " + getApplicationInfo().nativeLibraryDir); }
        catch (Throwable t) { log("native failed " + t); }
        if (getIntent().getBooleanExtra("io.github.jimbambuli.ahl.headless", false)) return;   // broker smoke test without a desktop
        setTitle("Hello AHL");
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setBackgroundColor(0xff2a7f62);
        final TextView label = new TextView(this);
        label.setText("Hello from the broker");
        label.setTextSize(24);
        EditText edit = new EditText(this);
        edit.setHint("Type here");
        // its focus (clipboard.sh: a click of the desktop's pointer into it, then Ctrl+V)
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
        // the hand over Notify, as a view chooses it (cursor.sh; AOSP 16's buttons keep the arrow: enableArrowIconOnHoverWhenClickable)
        note.setPointerIcon(android.view.PointerIcon.getSystemIcon(this, android.view.PointerIcon.TYPE_HAND));
        // an app's own pointer over Vulkan (cursor.sh): a 24x24 bitmap, red with a white top-left quarter, hot spot 2,2
        android.graphics.Bitmap own = android.graphics.Bitmap.createBitmap(24, 24, android.graphics.Bitmap.Config.ARGB_8888);
        own.eraseColor(0xffcc0000);
        for (int y = 0; y < 12; y++) for (int x = 0; x < 12; x++) own.setPixel(x, y, 0xffffffff);
        vk.setPointerIcon(android.view.PointerIcon.create(own, 2, 2));
        l.addView(label); l.addView(edit); l.addView(button); l.addView(note); l.addView(gl); l.addView(vk);
        setContentView(l);
        // where the views lie in the window (cursor.sh: the pointer over each of them), whenever the layout changes
        l.addOnLayoutChangeListener((v, l0, t0, r0, b0, l1, t1, r1, b1) -> {
            StringBuilder at = new StringBuilder();
            String[] names = {"label", "edit", "button", "note", "vk"};
            android.view.View[] views = {label, edit, button, note, vk};
            for (int i = 0; i < views.length; i++) {
                int[] p = new int[2];
                views[i].getLocationInWindow(p);
                at.append(' ').append(names[i]).append(' ').append(p[0]).append(',').append(p[1]).append(' ')
                        .append(views[i].getWidth()).append('x').append(views[i].getHeight());
            }
            log("views" + at + " task " + getTaskId());
        });
        // its text field's input type (textinput.sh, G6: the content type the desktop's input method gets), asked by the shell's
        // broadcast (an int extra "type"; the field keeps its text and its focus: the input restarts)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                edit.setInputType(in.getIntExtra("type", android.text.InputType.TYPE_CLASS_TEXT));
                log("edit input type 0x" + Integer.toHexString(edit.getInputType()) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.INPUT_TYPE"), RECEIVER_EXPORTED);
        // whether the app finds a service of the service manager by its name (textinput.sh: not the broker's ahl.desktop_input),
        // asked by the shell's broadcast (a string extra "name")
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                String name = in.getStringExtra("name");
                Object b;
                try { b = Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, name); }
                catch (ReflectiveOperationException e) { b = e.getClass().getSimpleName(); }
                log("service " + name + " " + (b == null ? "not found" : "found " + b) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.SERVICE"), RECEIVER_EXPORTED);
        // a start without the user's input (window.sh): asked by the shell's broadcast, a task of its own (not the active one)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("start of Hidden in a task of its own");
                startActivity(new android.content.Intent(c, Hidden.class).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK
                        | android.content.Intent.FLAG_ACTIVITY_MULTIPLE_TASK));
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.START_HIDDEN"), RECEIVER_EXPORTED);
        // layers of their own over the window (window.sh, G4): two surfaces with a buffer transform (a quarter turn clockwise;
        // a horizontal flip, then the turn) of a picture in quarters, a third green one at half its alpha, each above the
        // window (setZOrderOnTop), asked by the shell's broadcast (again: they go)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { layers(l); }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.LAYERS"), RECEIVER_EXPORTED);
        // its own toast view (window.sh, G3): a window of no task of the app (TYPE_TOAST, Toast.setView), purple 160x96 at
        // 40,60 of the window's content (Toast's gravity: on the display), shown for Toast.LENGTH_LONG; asked by the shell's broadcast
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                int[] at = new int[2];
                l.getLocationOnScreen(at);
                android.view.View v = new android.view.View(Main.this);
                v.setBackgroundColor(0xff6a1b9a);
                v.setLayoutParams(new android.view.ViewGroup.LayoutParams(160, 96));
                android.widget.FrameLayout f = new android.widget.FrameLayout(Main.this);
                f.addView(v, new android.widget.FrameLayout.LayoutParams(160, 96));
                @SuppressWarnings("deprecation") android.widget.Toast t = new android.widget.Toast(Main.this);
                t.setView(f);
                t.setGravity(android.view.Gravity.TOP | android.view.Gravity.LEFT, at[0] + 40, at[1] + 60);
                t.setDuration(android.widget.Toast.LENGTH_LONG);
                t.show();
                log("toast view shown task " + getTaskId() + " at " + (at[0] + 40) + "," + (at[1] + 60));
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.TOAST_VIEW"), RECEIVER_EXPORTED);
        // a layer of YCbCr pixels over the window (window.sh, G17): a surface of 64x64 pixels (shown 128x128) written through an
        // ImageWriter as YUV_420_888 in BT.601's limited range (DataSpace BT601_625): red (Y 81, Cb 90, Cr 240), asked by the
        // shell's broadcast (again: it goes)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { yuv(l); }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.YUV"), RECEIVER_EXPORTED);
        // its task moved to the back by the app (Activity.moveTaskToBack, as an app does on Back at its root), asked by the
        // shell's broadcast (window.sh: the desktop minimizes the window)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("moveTaskToBack " + moveTaskToBack(true) + " task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.TO_BACK"), RECEIVER_EXPORTED);
        // its notifications asked by the shell's broadcast (flatpak/devcase.sh notify: no desktop to tap on)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { notifyDesktop(); }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.NOTIFY"), RECEIVER_EXPORTED);
        // a crash of the app with its window shown (window.sh): the system's crash dialog (AppErrorDialog), a window of no task
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                log("crash asked task " + getTaskId());
                throw new IllegalStateException("HELLO crash asked by the test");
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.CRASH"), RECEIVER_EXPORTED);
        // Back as the app gets it (windowbar.sh): asked by the shell's broadcast, an OnBackInvokedCallback (the window stays)
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) {
                getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                        () -> log("back invoked task " + getTaskId()));
                log("back callback registered task " + getTaskId());
            }
        }, new android.content.IntentFilter("io.github.jimbambuli.ahl.hello.BACK_CALLBACK"), RECEIVER_EXPORTED);
        // the clipboard (clipboard.sh), asked by the shell's broadcast: what the app reads of it (ClipboardService: null while
        // its window has no focus), or a clip of text and HTML it sets (extra "set"), of its own file NAME (extra "file": a PNG
        // it draws for NAME.png, else the text "file-content-R6e"; its provider Files, which ClipboardService grants the reader)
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
                if (u != null) {   // a file or an image: what the app reads of it with the clip's grant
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
        // the insets of the window's bars (windowbar.sh: the world's caption and navigation bar) whenever they change
        final String[] insets = {null};
        getWindow().getDecorView().setOnApplyWindowInsetsListener((v, in) -> {
            String now = "captionBar " + in.getInsets(android.view.WindowInsets.Type.captionBar()) + " navigationBars "
                    + in.getInsets(android.view.WindowInsets.Type.navigationBars());
            if (!now.equals(insets[0])) { insets[0] = now; log("insets " + now + " task " + getTaskId()); }
            return v.onApplyWindowInsets(in);
        });
        // the window's bounds on the display whenever its size changes (a desktop's resize: no relaunch below the app's size buckets)
        getWindow().getDecorView().addOnLayoutChangeListener((v, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom) -> {
            if (right - left != oldRight - oldLeft || bottom - top != oldBottom - oldTop)
                log("window " + getWindowManager().getCurrentWindowMetrics().getBounds().toShortString() + " task " + getTaskId());
        });
    }

    /** A notification whose click opens Hidden (PendingIntent of this app); a second one with an action (a broadcast of this
     *  app) on a channel of low importance, which the app cancels when the shell asks (CANCEL_ACTION). */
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

    /** Broadcasts, services and PendingIntents across apps (io.github.jimbambuli.ahl.prov) and within the app (headless smoke). */
    void probeComponents() {
        final String own = "io.github.jimbambuli.ahl.hello.PING";
        android.content.Context app = getApplicationContext();   // outlives the activity (headless: finished in onResume)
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
    /** Typical first calls of apps on system services (services without hardware must not make them fail). */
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

    /** SHA-256 of the package's certificate as apps see it: GET_SIGNATURES and GET_SIGNING_CERTIFICATES. */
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

    @Override public boolean dispatchGenericMotionEvent(android.view.MotionEvent e) {   // the desktop's wheel (window.sh)
        if (e.getActionMasked() == android.view.MotionEvent.ACTION_SCROLL)
            log("scroll v " + e.getAxisValue(android.view.MotionEvent.AXIS_VSCROLL) + " h " + e.getAxisValue(android.view.MotionEvent.AXIS_HSCROLL)
                    + " at " + (int) e.getX() + "," + (int) e.getY() + " task " + getTaskId());
        return super.dispatchGenericMotionEvent(e);
    }

    @Override public boolean dispatchKeyEvent(android.view.KeyEvent e) {
        log("key " + (e.getAction() == android.view.KeyEvent.ACTION_DOWN ? "down " : "up ") + android.view.KeyEvent.keyCodeToString(e.getKeyCode()) + " task " + getTaskId());
        // the user's key L starts another app (window.sh: a start by the app of the active window, from the user's input),
        // at an activity of it that goes on to its main one
        if (e.getAction() == android.view.KeyEvent.ACTION_UP && e.getKeyCode() == android.view.KeyEvent.KEYCODE_L) {
            log("start of io.github.jimbambuli.ahl.st");
            startActivity(new android.content.Intent(android.content.Intent.ACTION_MAIN)
                    .setClassName("io.github.jimbambuli.ahl.st", "io.github.jimbambuli.ahl.st.Tramp")
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
        }
        // T and U: the same start by a timer of the app, 2 s and 12 s after the user's key (window.sh: whether its window takes
        // the focus within AOSP's grace period of 10 s after the user's input)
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
        // G: a dialog, P: a popup window, each of a colour of its own; the same key again takes it away (window.sh: windows of
        // the task other than the activity's are in the task's window on the desktop)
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

    // a row of three surfaces of 128x192 pixels at the window's top (layers): their buffers of 96x64 pixels turned a quarter
    // show 64x96, drawn twice as large; asked again, the row goes. Transforms as ANativeWindow's (SurfaceControl's
    // BUFFER_TRANSFORM_*): 4 a quarter turn clockwise, 5 a horizontal flip, then the turn
    private void layers(LinearLayout l) {
        android.view.View had = l.findViewWithTag("layers");
        if (had != null) {   // asked again: they go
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
                try {   // (the writer stays until the surface goes: its buffer is the one shown)
                    if (yuvWriter != null) yuvWriter.close();
                    // (the image's format, not the builder's hardware buffer format: a data space on the builder takes the latter)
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
        // the surface's size as the turned buffer has it (BLASTBufferQueue takes only buffers of that size), scaled to the view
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
        d.setOnKeyListener((dialog, code, event) -> {   // the dialog has the keys while it is shown
            if (event.getAction() != android.view.KeyEvent.ACTION_UP || code != android.view.KeyEvent.KEYCODE_G) return false;
            dialog.dismiss();
            log("dialog dismissed task " + getTaskId());
            return true;
        });
        d.show();
        log("dialog shown task " + getTaskId());
    }

    // the window's focus (window.sh: lost when the desktop activates a window that is not Android's, back with hello's)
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
        // a provider of another app (io.github.jimbambuli.ahl.prov, own process and uid), started by the broker on demand
        android.net.Uri pu = android.net.Uri.parse("content://io.github.jimbambuli.ahl.prov/answer");
        probe("provider getType", () -> cr.getType(pu));
        probe("provider query", () -> { try (android.database.Cursor c = cr.query(pu, null, null, null, null)) {
            return c != null && c.moveToFirst() ? c.getString(0) + "=" + c.getInt(1) + " caller " + c.getInt(2) : "none"; } });
        probe("provider call", () -> { Bundle r = cr.call(android.net.Uri.parse("content://io.github.jimbambuli.ahl.prov"), "ping", "x", null);
            return r != null ? r.getString("reply") : null; });
        log("own pid " + android.os.Process.myPid() + " uid " + android.os.Process.myUid() + " processes visible "
                + new java.io.File("/proc").list((d, n) -> n.matches("[0-9]+")).length);
        // latency: call() on a provider in the broker (settings, one hop) and on the other app's (forwarded, two hops)
        try (android.content.ContentProviderClient sc = cr.acquireContentProviderClient("settings");
             android.content.ContentProviderClient pc = cr.acquireContentProviderClient("io.github.jimbambuli.ahl.prov")) {
            for (int round = 0; round < 2; round++) {   // round 0 warms up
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
        // headless: no window (finished before handleResumeActivity would add it); the process keeps running
        if (getIntent().getBooleanExtra("io.github.jimbambuli.ahl.headless", false)) finish();
    }
}
