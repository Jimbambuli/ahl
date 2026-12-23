package io.github.jimbambuli.ahl.screentest;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.media.MediaPlayer;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.WindowManager;

/**
 * Display test app (smoke "screen"): MediaPlayer loops getFilesDir()/loop.mp4 on a SurfaceView, without FLAG_KEEP_SCREEN_ON (extra "keep" true: with it, as a video player);
 * every 5 s "SCREEN playing S s position P"; also activity and Surface life, SCREEN_OFF/ON, USER_PRESENT and isInteractive as "SCREEN ..." lines. Public SDK.
 */
public class Main extends Activity implements SurfaceHolder.Callback {
    static void log(String s) { System.err.println("SCREEN " + s); }
    final Handler handler = new Handler(Looper.getMainLooper());
    MediaPlayer player;
    long started;

    final BroadcastReceiver screen = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent i) {
            log("broadcast " + i.getAction() + " interactive " + c.getSystemService(PowerManager.class).isInteractive());
        }
    };
    final Runnable tick = new Runnable() {
        @Override public void run() {
            MediaPlayer p = player;
            if (p != null && p.isPlaying()) log("playing " + (SystemClock.elapsedRealtime() - started) / 1000 + " s position " + p.getCurrentPosition());
            handler.postDelayed(this, 5000);
        }
    };

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        SurfaceView view = new SurfaceView(this);
        view.getHolder().addCallback(this);
        setContentView(view);
        if (getIntent().getBooleanExtra("keep", false)) { getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); log("keep screen on"); }
        IntentFilter f = new IntentFilter(Intent.ACTION_SCREEN_OFF);
        f.addAction(Intent.ACTION_SCREEN_ON);
        f.addAction(Intent.ACTION_USER_PRESENT);
        registerReceiver(screen, f);
        handler.post(tick);
        log("create");
    }
    @Override protected void onResume() { super.onResume(); log("resume"); }
    @Override protected void onPause() { super.onPause(); log("pause"); }
    @Override protected void onStop() { super.onStop(); log("stop"); }
    @Override protected void onDestroy() { super.onDestroy(); unregisterReceiver(screen); handler.removeCallbacks(tick); log("destroy"); }

    @Override public void surfaceCreated(SurfaceHolder h) {
        log("surface created");
        try {
            MediaPlayer p = new MediaPlayer();
            p.setDataSource(getFilesDir() + "/loop.mp4");
            p.setDisplay(h);
            p.setLooping(true);
            p.setOnInfoListener((mp, what, extra) -> {
                if (what == MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START) { started = SystemClock.elapsedRealtime(); log("first frame"); }
                return false;
            });
            p.setOnErrorListener((mp, what, extra) -> { log("error " + what + " " + extra); return false; });
            p.prepare();
            p.start();
            player = p;
        } catch (Exception e) { log("player failed " + e); }
    }
    @Override public void surfaceChanged(SurfaceHolder h, int f, int w, int hh) { }
    @Override public void surfaceDestroyed(SurfaceHolder h) {
        log("surface destroyed");
        if (player != null) { player.release(); player = null; }
    }
}
