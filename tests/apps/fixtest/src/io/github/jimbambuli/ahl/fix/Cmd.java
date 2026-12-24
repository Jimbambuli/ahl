package io.github.jimbambuli.ahl.fix;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;
import android.util.Log;

/** Commands (extra cmd): action (picture-in-picture's), clip (another video on top, in picture-in-picture), pip, back (the app leaves it by itself), tone HZ SECONDS, crash (uncaught exception), native (SIGSEGV), quit (the process ends itself, as Unity's Application.Quit). */
public class Cmd extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        String cmd = i.getStringExtra("cmd");
        Log.i(Game.TAG, "cmd " + cmd);
        if (cmd == null) return;
        switch (cmd) {
            case "action": Log.i(Game.TAG, "pip action"); if (Video.now != null) Video.now.setPictureInPictureParams(Video.now.params(4, 3, "Play")); break;
            case "clip": Video.now.startActivity(new Intent(Video.now, Clip.class).putExtra("pip", true).putExtra("color", 0xffc04f8f)); break;
            case "go": Opener.now.open(); break;
            case "open": Opener.how = i.getStringExtra("how"); if (Opener.how.equals("notify")) Opener.post(c); break;
            case "pip": Video.now.pip(); break;
            case "back": Video.now.startActivity(new Intent(Video.now, Clip.class).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)); break;
            case "tone": tone(i.getIntExtra("hz", 660), i.getIntExtra("seconds", 6)); break;
            case "crash": new android.os.Handler(android.os.Looper.getMainLooper()).post(() -> { throw new IllegalStateException("on purpose"); }); break;
            case "native": android.os.Process.sendSignal(android.os.Process.myPid(), 11); break;
            case "quit": android.os.Process.killProcess(android.os.Process.myPid()); break;
        }
    }

    private static void tone(int hz, int seconds) {
        new Thread(() -> {
            int rate = 48000;
            AudioTrack t = new AudioTrack.Builder()
                    .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_GAME).build())
                    .setAudioFormat(new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                    .setTransferMode(AudioTrack.MODE_STREAM).build();
            short[] buf = new short[rate / 10 * 2];
            t.play();
            Log.i(Game.TAG, "tone " + hz + " playing");
            long n = 0;
            for (int k = 0; k < seconds * 10; k++) {
                for (int j = 0; j < buf.length / 2; j++, n++) buf[2 * j] = buf[2 * j + 1] = (short) (0.2 * 32767 * Math.sin(2 * Math.PI * hz * n / rate));
                t.write(buf, 0, buf.length);
            }
            t.stop(); t.release();
            Log.i(Game.TAG, "tone " + hz + " done");
        }, "tone").start();
    }
}
