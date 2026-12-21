package io.github.jimbambuli.ahl.camtest;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.ImageFormat;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.CaptureResult;
import android.hardware.camera2.TotalCaptureResult;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.media.MediaRecorder;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/** Camera test (public SDK only): Camera2 preview (SurfaceView and a YUV_420_888 ImageReader checked against the
 *  SMPTE bars of the test source), a JPEG still through ImageReader, a 3 s MediaRecorder clip (VideoSource.SURFACE,
 *  H.264, MPEG-4, no sound). Other runs by the words of the start intent's extra "mode" (Modes); the camera is the first
 *  of the list, or the one of the extra "camera". Every result is a "CAM ..." line on stderr. */
public class Main extends Activity {
    static void log(String s) { System.err.println("CAM " + s); }

    SurfaceView sv;
    final CountDownLatch svReady = new CountDownLatch(1);
    Handler h;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        sv = new SurfaceView(this);
        sv.getHolder().setFixedSize(640, 480);
        sv.getHolder().addCallback(new SurfaceHolder.Callback() {
            public void surfaceCreated(SurfaceHolder x) { log("surfaceview created"); svReady.countDown(); }
            public void surfaceChanged(SurfaceHolder x, int f, int w, int hh) { log("surfaceview " + w + "x" + hh + " format " + f); }
            public void surfaceDestroyed(SurfaceHolder x) {}
        });
        setContentView(sv);
        HandlerThread t = new HandlerThread("cam");
        t.start();
        h = new Handler(t.getLooper());
        new Thread(() -> {
            // the activity in front, its window with the desktop's focus: its process has the priority of the app in front
            try { focused.await(10, TimeUnit.SECONDS); if (!Modes.run(this)) run(); } catch (Throwable e) { log("FAIL " + e); e.printStackTrace(); }
            log("done");
        }, "camtest").start();
    }

    final CountDownLatch focused = new CountDownLatch(1);
    @Override public void onWindowFocusChanged(boolean has) { super.onWindowFocusChanged(has); if (has) focused.countDown(); }

    /** The camera of the run: the start intent's, else the first. */
    String camera(String[] ids) { String id = getIntent().getStringExtra("camera"); return id != null ? id : ids[0]; }

    /** SMPTE bars (top part, 7 bars at 75 %): white yellow cyan green magenta red blue as RGB bits. */
    static final String BARS = "111 110 011 010 101 100 001";
    static String classify(int[][] rgb) {
        StringBuilder s = new StringBuilder();
        for (int[] c : rgb) s.append(s.length() > 0 ? " " : "").append(c[0] > 128 ? 1 : 0).append(c[1] > 128 ? 1 : 0).append(c[2] > 128 ? 1 : 0);
        return s.toString();
    }

    void run() throws Exception {
        CameraManager cm = getSystemService(CameraManager.class);
        String[] ids = cm.getCameraIdList();
        log("feature camera.any " + getPackageManager().hasSystemFeature("android.hardware.camera.any") + " ids " + Arrays.toString(ids));
        if (ids.length == 0) return;
        String id = camera(ids);
        CameraCharacteristics cc = cm.getCameraCharacteristics(id);
        // camera extensions: none without a vendor's (ro.camerax.extensions.enabled unset)
        log("extensions " + cm.getCameraExtensionCharacteristics(id).getSupportedExtensions());
        StreamConfigurationMap map = cc.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
        log("characteristics level " + cc.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL) + " facing " + cc.get(CameraCharacteristics.LENS_FACING)
                + " jpeg " + Arrays.toString(map.getOutputSizes(ImageFormat.JPEG)) + " yuv " + Arrays.toString(map.getOutputSizes(ImageFormat.YUV_420_888))
                + " surfaceholder " + Arrays.toString(map.getOutputSizes(SurfaceHolder.class)) + " fps " + Arrays.toString(cc.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)));

        CameraDevice[] dev = new CameraDevice[1];
        CountDownLatch opened = new CountDownLatch(1);
        try {
            cm.openCamera(id, new CameraDevice.StateCallback() {
                public void onOpened(CameraDevice d) { dev[0] = d; log("opened " + d.getId()); opened.countDown(); }
                public void onDisconnected(CameraDevice d) { log("disconnected"); opened.countDown(); }
                public void onError(CameraDevice d, int e) { log("error " + e); opened.countDown(); }
                public void onClosed(CameraDevice d) { log("closed"); }
            }, h);
        } catch (SecurityException e) {
            log("open denied SecurityException: " + e.getMessage());
            return;
        } catch (CameraAccessException e) {
            log("open denied CameraAccessException reason " + e.getReason() + ": " + e.getMessage());
            return;
        }
        if (!opened.await(10, TimeUnit.SECONDS) || dev[0] == null) { log("FAIL open"); return; }
        CameraDevice d = dev[0];

        boolean haveSv = svReady.await(3, TimeUnit.SECONDS);
        Surface svs = haveSv ? sv.getHolder().getSurface() : null;
        log("surfaceview " + (haveSv ? "ready" : "none (no SurfaceView layer in this build)"));
        // a second consumer of the preview stream, read by the CPU
        ImageReader tex = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 3);
        ImageReader jpeg = ImageReader.newInstance(640, 480, ImageFormat.JPEG, 2);
        List<Surface> outs = new ArrayList<>(Arrays.asList(tex.getSurface(), jpeg.getSurface()));
        if (svs != null) outs.add(svs);
        CameraCaptureSession s = session(d, outs);
        CaptureRequest.Builder pb = d.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
        pb.addTarget(tex.getSurface());
        if (svs != null) pb.addTarget(svs);
        AtomicInteger completed = new AtomicInteger();
        Image[] latest = new Image[1];   // the newest preview frame, kept open
        tex.setOnImageAvailableListener(r -> { synchronized (latest) { Image i = r.acquireLatestImage(); if (i != null) { if (latest[0] != null) latest[0].close(); latest[0] = i; } } }, h);
        CountDownLatch thirty = new CountDownLatch(30);
        long[] ts = new long[2];   // the first and the 30th result's sensor time: the rate is the camera's, not the wait for its start
        s.setRepeatingRequest(pb.build(), new CameraCaptureSession.CaptureCallback() {
            public void onCaptureCompleted(CameraCaptureSession x, CaptureRequest r, TotalCaptureResult res) {
                int n = completed.incrementAndGet();
                Long t = res.get(CaptureResult.SENSOR_TIMESTAMP);
                if (t != null && n == 1) ts[0] = t;
                if (t != null && n <= 30) ts[1] = t;
                thirty.countDown();
            }
        }, h);
        boolean got = thirty.await(30, TimeUnit.SECONDS);
        int nr = Math.min(completed.get(), 30);
        double fps = nr > 1 && ts[1] > ts[0] ? (nr - 1) * 1e9 / (ts[1] - ts[0]) : 0;
        Thread.sleep(100);
        tex.setOnImageAvailableListener(null, null);
        Image img;
        synchronized (latest) { img = latest[0]; latest[0] = null; }
        if (img == null) log("FAIL preview: no image (results " + completed.get() + ")");
        else {
            log("preview results " + completed.get() + " (" + String.format("%.1f", fps) + " fps) image " + img.getWidth() + "x" + img.getHeight()
                    + " ts " + img.getTimestamp() + " " + Modes.yuv(img));
            img.close();
        }
        // still: JPEG
        CaptureRequest.Builder jb = d.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE);
        jb.addTarget(jpeg.getSurface());
        jb.set(CaptureRequest.JPEG_QUALITY, (byte) 95);
        tex.setOnImageAvailableListener(r -> { Image i = r.acquireLatestImage(); if (i != null) i.close(); }, h);
        CountDownLatch shot = new CountDownLatch(1);
        long[] shotTs = new long[1];
        s.capture(jb.build(), new CameraCaptureSession.CaptureCallback() {
            public void onCaptureCompleted(CameraCaptureSession x, CaptureRequest r, TotalCaptureResult res) { shotTs[0] = res.get(android.hardware.camera2.CaptureResult.SENSOR_TIMESTAMP); shot.countDown(); }
        }, h);
        boolean shotOk = shot.await(5, TimeUnit.SECONDS);
        Image ji = null;
        for (int i = 0; i < 100 && ji == null; i++) { ji = jpeg.acquireNextImage(); if (ji == null) Thread.sleep(20); }
        if (ji == null) log("FAIL jpeg: no image (result " + shotOk + ")");
        else {
            ByteBuffer jbuf = ji.getPlanes()[0].getBuffer();
            byte[] bytes = new byte[jbuf.remaining()];
            jbuf.get(bytes);
            File f = new File(getExternalFilesDir(null), "still.jpg");
            try (FileOutputStream o = new FileOutputStream(f)) { o.write(bytes); }
            Bitmap bm = BitmapFactory.decodeByteArray(bytes, 0, bytes.length);
            int[][] rgb = new int[7][];
            for (int i = 0; bm != null && i < 7; i++) { int c = bm.getPixel(bm.getWidth() * (2 * i + 1) / 14, bm.getHeight() / 4); rgb[i] = new int[] {(c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff}; }
            String c = bm != null ? classify(rgb) : "none";
            log("jpeg " + bytes.length + " bytes image " + ji.getWidth() + "x" + ji.getHeight() + " ts " + ji.getTimestamp() + " result ts " + shotTs[0]
                    + " decoded " + (bm != null ? bm.getWidth() + "x" + bm.getHeight() : "null") + " bars " + c + (c.equals(BARS) ? " pattern ok" : " pattern WRONG") + " file " + f);
            ji.close();
        }
        s.stopRepeating();
        s.close();

        // video: MediaRecorder with a surface input, the camera's record stream into it (with sound: Modes, "av")
        File mp4 = new File(getExternalFilesDir(null), "clip.mp4");
        MediaRecorder mr = new MediaRecorder(this);
        mr.setVideoSource(MediaRecorder.VideoSource.SURFACE);
        mr.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);
        mr.setVideoEncoder(MediaRecorder.VideoEncoder.H264);
        mr.setVideoSize(640, 480);
        mr.setVideoFrameRate(30);
        mr.setVideoEncodingBitRate(2000000);
        mr.setOutputFile(mp4.getPath());
        mr.prepare();
        Surface rs = mr.getSurface();
        List<Surface> vouts = new ArrayList<>(Arrays.asList(tex.getSurface(), rs));
        CameraCaptureSession vs = session(d, vouts);
        CaptureRequest.Builder rb = d.createCaptureRequest(CameraDevice.TEMPLATE_RECORD);
        rb.addTarget(tex.getSurface());
        rb.addTarget(rs);
        AtomicInteger vframes = new AtomicInteger();
        vs.setRepeatingRequest(rb.build(), new CameraCaptureSession.CaptureCallback() {
            public void onCaptureCompleted(CameraCaptureSession x, CaptureRequest r, TotalCaptureResult res) { vframes.incrementAndGet(); }
        }, h);
        mr.start();
        long r0 = System.nanoTime();
        Thread.sleep(3000);
        mr.stop();
        long rms = (System.nanoTime() - r0) / 1000000;
        vs.stopRepeating();
        vs.close();
        mr.release();
        log("recorded " + rms + " ms frames " + vframes.get() + " file " + mp4 + " bytes " + mp4.length());
        d.close();
        tex.close(); jpeg.close();
    }

    CameraCaptureSession session(CameraDevice d, List<Surface> outs) throws Exception {
        CameraCaptureSession[] s = new CameraCaptureSession[1];
        CountDownLatch l = new CountDownLatch(1);
        d.createCaptureSession(outs, new CameraCaptureSession.StateCallback() {
            public void onConfigured(CameraCaptureSession x) { s[0] = x; l.countDown(); }
            public void onConfigureFailed(CameraCaptureSession x) { log("FAIL configure"); l.countDown(); }
        }, h);
        if (!l.await(5, TimeUnit.SECONDS) || s[0] == null) throw new IllegalStateException("session not configured");
        log("session configured " + outs.size() + " outputs");
        return s[0];
    }
}
