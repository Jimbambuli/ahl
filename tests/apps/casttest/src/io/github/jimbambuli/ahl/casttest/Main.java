package io.github.jimbambuli.ahl.casttest;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.graphics.PixelFormat;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.util.Log;
import android.view.View;

/**
 * Screen capture test (public SDK): the consent (createScreenCaptureIntent), a foreground service of type mediaProjection,
 * a 400x400 virtual display into an ImageReader; logs of the fifth frame how many pixels have this activity's colour (green
 * 00c000, its whole window, drawn anew every frame so that the display keeps changing) and how many the test desktop's
 * screen cast colour (magenta ff00ff), and the colour near its top edge (the display, wider than high, fits with black above
 * and below); that the token cannot make a second display, and the projection's end. Extra "hold": the projection is not
 * stopped here (the desktop ends it). Lines "CAST ..." in the log (tag casttest).
 */
public class Main extends Activity {
    static Main self;
    static void log(String s) { Log.i("casttest", s); System.out.println("CAST " + s); }
    MediaProjectionManager mpm;
    Intent data;
    int code;
    boolean hold;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        self = this;
        hold = getIntent().getBooleanExtra("hold", false);
        setContentView(new View(this) {
            @Override protected void onDraw(android.graphics.Canvas c) { c.drawColor(0xff00c000); postInvalidateOnAnimation(); }
        });
        mpm = getSystemService(MediaProjectionManager.class);
        if (getIntent().getBooleanExtra("direct", false)) { direct(); finish(); return; }
        startActivityForResult(mpm.createScreenCaptureIntent(), 7);
    }

    /** the broker's way from the consent dialog to the desktop (ahl.app_config "desktop screencast"), called by this app:
     *  the service's answer ("direct SecurityException": only for the dialog's package) */
    void direct() {
        String r;
        try {
            android.os.IBinder b = (android.os.IBinder) Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, "ahl.app_config");
            if (b == null) r = "not found";
            else {
                android.os.Parcel d = android.os.Parcel.obtain(), reply = android.os.Parcel.obtain();
                Bundle x = new Bundle();
                x.putString("package", getPackageName());
                x.putParcelable("result", new android.os.ResultReceiver(null));
                d.writeString("desktop"); d.writeString("screencast"); d.writeBundle(x);
                try { b.transact(android.os.IBinder.FIRST_CALL_TRANSACTION, d, reply, 0); reply.readException(); r = "accepted"; }
                catch (RuntimeException | android.os.RemoteException e) { r = e.getClass().getSimpleName(); }
                d.recycle(); reply.recycle();
            }
        } catch (ReflectiveOperationException e) { r = e.getClass().getSimpleName(); }
        log("direct " + r);
    }

    @Override protected void onActivityResult(int req, int code, Intent data) {
        log("result " + req + " " + code + " " + (data != null && data.hasExtra("android.media.projection.extra.EXTRA_MEDIA_PROJECTION")));
        if (code != RESULT_OK) { log("done"); return; }
        this.code = code; this.data = data;
        startForegroundService(new Intent(this, Rec.class));   // then capture() from the service
    }

    void capture() {
        Handler h = new Handler(Looper.getMainLooper());
        MediaProjection mp = mpm.getMediaProjection(code, data);
        mp.registerCallback(new MediaProjection.Callback() {
            @Override public void onStop() { log("stopped"); log("done"); }
        }, h);
        ImageReader r = ImageReader.newInstance(400, 400, PixelFormat.RGBA_8888, 2);
        int[] frames = {0};
        r.setOnImageAvailableListener(ir -> {
            Image i = ir.acquireLatestImage();
            if (i == null) return;
            if (++frames[0] == 5) {
                java.nio.ByteBuffer p = i.getPlanes()[0].getBuffer();
                int stride = i.getPlanes()[0].getRowStride();
                log("frame " + i.getWidth() + "x" + i.getHeight() + " green " + count(p, stride, i.getWidth(), i.getHeight(), 0x00, 0xc0, 0x00)
                        + " magenta " + count(p, stride, i.getWidth(), i.getHeight(), 0xff, 0x00, 0xff) + " top " + rgb(p, stride, 200, 10));
                if (hold) { log("holding"); i.close(); return; }   // (a second display on the token stops the projection: AOSP's)
                try { mp.createVirtualDisplay("again", 100, 100, 160, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, null, null, null); log("again created"); }
                catch (SecurityException e) { log("again SecurityException"); }
                h.postDelayed(mp::stop, 200);
            }
            i.close();
        }, h);
        VirtualDisplay vd = mp.createVirtualDisplay("cast", 400, 400, 160, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.getSurface(), null, h);
        log("display " + vd.getDisplay().getDisplayId() + " " + vd.getDisplay().getWidth() + "x" + vd.getDisplay().getHeight());
    }
    /** pixels within 24 of the colour R G B in each channel */
    static int count(java.nio.ByteBuffer p, int stride, int w, int h, int r, int g, int b) {
        int n = 0;
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            int o = y * stride + x * 4;
            if (Math.abs((p.get(o) & 255) - r) <= 24 && Math.abs((p.get(o + 1) & 255) - g) <= 24 && Math.abs((p.get(o + 2) & 255) - b) <= 24) n++;
        }
        return n;
    }
    static String rgb(java.nio.ByteBuffer p, int stride, int x, int y) {
        int o = y * stride + x * 4;
        return String.format("%02x%02x%02x", p.get(o) & 255, p.get(o + 1) & 255, p.get(o + 2) & 255);
    }

    public static class Rec extends Service {
        @Override public IBinder onBind(Intent i) { return null; }
        @Override public int onStartCommand(Intent i, int f, int id) {
            NotificationManager n = getSystemService(NotificationManager.class);
            n.createNotificationChannel(new NotificationChannel("cast", "Cast", NotificationManager.IMPORTANCE_LOW));
            startForeground(1, new Notification.Builder(this, "cast").setSmallIcon(android.R.drawable.ic_menu_camera).setContentTitle("Cast").build(),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
            log("foreground");
            self.capture();
            return START_NOT_STICKY;
        }
    }
}
