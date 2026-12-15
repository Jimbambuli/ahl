package io.github.jimbambuli.ahl.camxtest;

import android.os.Bundle;
import androidx.activity.ComponentActivity;
import androidx.annotation.OptIn;
import androidx.camera.camera2.interop.Camera2CameraInfo;
import androidx.camera.camera2.interop.ExperimentalCamera2Interop;
import androidx.camera.core.Camera;
import androidx.camera.core.CameraInfo;
import androidx.camera.core.CameraSelector;
import androidx.camera.core.ImageAnalysis;
import androidx.camera.core.ImageCapture;
import androidx.camera.core.ImageCaptureException;
import androidx.camera.core.ImageProxy;
import androidx.camera.core.Preview;
import androidx.camera.lifecycle.ProcessCameraProvider;
import androidx.camera.view.PreviewView;
import com.google.common.util.concurrent.ListenableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/** CameraX test (tests/probes/camera/camerax.sh): the cameras CameraX finds, then the back camera, the front camera and the
 *  back camera again, each bound with a preview (PreviewView), an analysis (frames counted, one checked against the SMPTE bars
 *  of the test camera) and a still capture. Every result is a "CAMX ..." line on stderr. */
@OptIn(markerClass = ExperimentalCamera2Interop.class)
public class Main extends ComponentActivity {
    static void log(String s) { System.err.println("CAMX " + s); }

    /** SMPTE bars (top part, 7 bars at 75 %): white yellow cyan green magenta red blue as RGB bits. */
    static final String BARS = "111 110 011 010 101 100 001";

    final ExecutorService worker = Executors.newSingleThreadExecutor();
    PreviewView view;
    ProcessCameraProvider provider;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        view = new PreviewView(this);
        setContentView(view);
        ListenableFuture<ProcessCameraProvider> f = ProcessCameraProvider.getInstance(this);
        f.addListener(() -> {
            try { provider = f.get(); } catch (Exception e) { log("FAIL provider " + e); log("done"); return; }
            new Thread(() -> {
                try { run(); } catch (Throwable e) { log("FAIL " + e); e.printStackTrace(); }
                log("done");
            }, "camxtest").start();
        }, getMainExecutor());
    }

    void run() throws Exception {
        StringBuilder s = new StringBuilder();
        for (CameraInfo i : provider.getAvailableCameraInfos()) s.append(' ').append(Camera2CameraInfo.from(i).getCameraId()).append(':').append(i.getLensFacing());
        log("cameras" + s + " has back " + provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) + " front " + provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA));
        use("back", CameraSelector.DEFAULT_BACK_CAMERA);
        use("front", CameraSelector.DEFAULT_FRONT_CAMERA);
        use("back-again", CameraSelector.DEFAULT_BACK_CAMERA);
    }

    void use(String name, CameraSelector selector) throws Exception {
        AtomicInteger frames = new AtomicInteger();
        String[] picture = {"none"};
        ImageAnalysis analysis = new ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build();
        analysis.setAnalyzer(worker, image -> {
            if (frames.incrementAndGet() == 20) picture[0] = image.getWidth() + "x" + image.getHeight() + " rotation " + image.getImageInfo().getRotationDegrees() + " " + bars(image);
            image.close();
        });
        ImageCapture capture = new ImageCapture.Builder().build();
        Camera[] camera = new Camera[1];
        Exception[] failed = new Exception[1];
        CountDownLatch bound = new CountDownLatch(1);
        runOnUiThread(() -> {
            try {
                provider.unbindAll();
                Preview preview = new Preview.Builder().build();
                preview.setSurfaceProvider(view.getSurfaceProvider());
                camera[0] = provider.bindToLifecycle(this, selector, preview, analysis, capture);
            } catch (Exception e) { failed[0] = e; }
            bound.countDown();
        });
        bound.await();
        if (camera[0] == null) { log("FAIL " + name + " bind " + failed[0]); return; }
        log(name + " bound camera " + Camera2CameraInfo.from(camera[0].getCameraInfo()).getCameraId() + " facing " + camera[0].getCameraInfo().getLensFacing());
        Thread.sleep(4000);
        log(name + " analysis frames " + frames.get() + " image " + picture[0]);
        CountDownLatch taken = new CountDownLatch(1);
        capture.takePicture(worker, new ImageCapture.OnImageCapturedCallback() {
            @Override public void onCaptureSuccess(ImageProxy image) {
                log(name + " capture format " + image.getFormat() + " " + image.getWidth() + "x" + image.getHeight() + " bytes " + image.getPlanes()[0].getBuffer().remaining());
                image.close();
                taken.countDown();
            }
            @Override public void onError(ImageCaptureException e) { log("FAIL " + name + " capture " + e); taken.countDown(); }
        });
        if (!taken.await(15, TimeUnit.SECONDS)) log("FAIL " + name + " capture: no result");
    }

    /** The colours of the seven bars in a YUV_420_888 image (BT.601 full range, JFIF). */
    static String bars(ImageProxy i) {
        ImageProxy.PlaneProxy[] p = i.getPlanes();
        int w = i.getWidth(), h = i.getHeight();
        StringBuilder s = new StringBuilder();
        for (int k = 0; k < 7; k++) {
            int x = w * (2 * k + 1) / 14, y = h / 4;
            int yy = p[0].getBuffer().get(y * p[0].getRowStride() + x * p[0].getPixelStride()) & 255;
            int u = (p[1].getBuffer().get(y / 2 * p[1].getRowStride() + x / 2 * p[1].getPixelStride()) & 255) - 128;
            int v = (p[2].getBuffer().get(y / 2 * p[2].getRowStride() + x / 2 * p[2].getPixelStride()) & 255) - 128;
            int r = (int) (yy + 1.402 * v), g = (int) (yy - 0.344 * u - 0.714 * v), b = (int) (yy + 1.772 * u);
            s.append(k > 0 ? " " : "").append(r > 128 ? 1 : 0).append(g > 128 ? 1 : 0).append(b > 128 ? 1 : 0);
        }
        return "bars " + s + (s.toString().equals(BARS) ? " pattern ok" : " other");
    }
}
