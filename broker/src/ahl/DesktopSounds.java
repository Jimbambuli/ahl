package ahl;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.IRingtonePlayer;
import android.media.MediaCodec;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.media.Ringtone;
import android.media.VolumeShaper;
import android.net.Uri;
import android.os.Binder;
import android.os.IBinder;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.UserHandle;
import android.provider.MediaStore;
import com.android.systemui.media.NotificationPlayer;
import java.io.File;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayDeque;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;

/** SystemUI's RingtonePlayer on the desktop: NotificationManagerService decides whether a notification sounds and with what, the desktop plays it with the notification (its Do Not Disturb, its volume); Android does where the desktop cannot and its Do Not Disturb still holds. */
final class DesktopSounds extends IRingtonePlayer.Stub {
    static final class Sound {
        final Uri uri; final UserHandle user; final boolean looping; final AudioAttributes attributes; final float volume; final long at = System.currentTimeMillis();
        Sound(Uri uri, UserHandle user, boolean looping, AudioAttributes attributes, float volume) {
            this.uri = uri; this.user = user; this.looping = looping; this.attributes = attributes; this.volume = volume;
        }
    }

    private static final int MAX_S = 30, MAX_PCM = 16 << 20, KEEP = 16;   // of a sound file for the desktop (seconds, bytes); files kept
    private static final File DIR = new File(System.getenv("AHL_RUN"), "sounds");
    private static final ArrayDeque<Sound> ASKED = new ArrayDeque<>();
    private static final Map<String, Long> ALERTED = new LinkedHashMap<>() {
        @Override protected boolean removeEldestEntry(Map.Entry<String, Long> e) { return size() > 512; }
    };
    private static final Map<String, NotificationPlayer> PLAYERS = new HashMap<>();   // by package: one waits for the app whose sound it opens
    private static NotificationPlayer last;
    private static Context ctx;
    private final Map<IBinder, Client> clients = new HashMap<>();

    static void start(Context sys) throws RemoteException {
        ctx = sys;
        File[] old = DIR.listFiles();
        if (old != null) for (File f : old) f.delete();
        android.media.IAudioService.Stub.asInterface(android.os.ServiceManager.getService(Context.AUDIO_SERVICE)).setRingtonePlayer(new DesktopSounds());
    }

    /** What NotificationManagerService asked to play for the notification that alerted at this time (its ranking's), null if it did not alert now. */
    static Sound of(String key, long alerted) {
        synchronized (ASKED) {
            if (alerted <= 0 || Long.valueOf(alerted).equals(ALERTED.put(key, alerted))) return null;
            Sound s = null;
            while (!ASKED.isEmpty() && ASKED.peek().at <= alerted) s = ASKED.poll();
            return s != null && alerted - s.at < 1000 ? s : null;
        }
    }
    @Override public void playAsync(Uri uri, UserHandle user, boolean looping, AudioAttributes aa, float volume) {
        system();
        synchronized (ASKED) {
            if (ASKED.size() >= 64) ASKED.poll();
            ASKED.add(new Sound(uri, UserHandle.ALL.equals(user) ? UserHandle.SYSTEM : user, looping, aa, volume));
        }
    }
    @Override public void stopAsync() { system(); synchronized (PLAYERS) { if (last != null) last.stop(); } }

    /** The sound as a file for the desktop's notification service (libcanberra: WAV), null where Android plays it (play) or it cannot be read. */
    static String forDesktop(Sound s) {
        if (!DesktopNotifications.desktopPlays() || (s.looping && DesktopNotifications.mayPlay())) return null;
        try { return wav(s).getPath(); }
        catch (Throwable e) { D.warn("broker: notification sound " + s.uri + " not for the desktop: " + e); return null; }
    }
    static long lengthMs(String wav) {
        try (RandomAccessFile r = new RandomAccessFile(wav, "r")) {
            r.seek(28);   // the header's bytes per second
            return Math.max(1000, (r.length() - 44) * 1000 / Integer.reverseBytes(r.readInt()));
        } catch (java.io.IOException | ArithmeticException e) { return MAX_S * 1000; }
    }
    static void play(Sound s, String pkg) {
        if (!DesktopNotifications.mayPlay()) { D.log("broker: notification sound " + s.uri + " not played: the desktop's Do Not Disturb is on or not known"); return; }
        D.log("broker: notification sound " + s.uri + (s.looping ? " (insistent)" : ""));
        synchronized (PLAYERS) {
            NotificationPlayer p = PLAYERS.computeIfAbsent(pkg, k -> { NotificationPlayer n = new NotificationPlayer("DesktopSounds"); n.setUsesWakeLock(ctx); return n; });
            if (last != null && last != p) last.stop();   // one at a time, as SystemUI's one player
            last = p;
            p.play(context(s.user), s.uri, s.looping, s.attributes, s.volume);
        }
    }

    private static File wav(Sound s) throws Exception {
        MediaExtractor x = new MediaExtractor();
        MediaCodec c = null;
        try {
            int type = android.media.RingtoneManager.getDefaultType(s.uri);   // the system's sound: the file the user chose
            x.setDataSource(context(s.user), type == -1 ? s.uri : android.media.RingtoneManager.getActualDefaultRingtoneUri(context(s.user), type), null);
            int t = 0;
            while (t < x.getTrackCount() && !x.getTrackFormat(t).getString(MediaFormat.KEY_MIME).startsWith("audio/")) t++;
            if (t == x.getTrackCount()) throw new java.io.IOException("no audio");
            x.selectTrack(t);
            MediaFormat f = x.getTrackFormat(t);
            c = MediaCodec.createDecoderByType(f.getString(MediaFormat.KEY_MIME));
            f.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT);
            c.configure(f, null, null, 0);
            c.start();
            java.io.ByteArrayOutputStream pcm = new java.io.ByteArrayOutputStream();
            MediaCodec.BufferInfo b = new MediaCodec.BufferInfo();
            long end = android.os.SystemClock.uptimeMillis() + 5000;
            for (boolean in = true, out = true; out; ) {
                if (android.os.SystemClock.uptimeMillis() > end) throw new java.io.IOException("not decoded within 5 s");
                int i = in ? c.dequeueInputBuffer(0) : -1;
                if (i >= 0) {
                    int n = x.readSampleData(c.getInputBuffer(i), 0);
                    in = n >= 0 && x.getSampleTime() < MAX_S * 1000000L;
                    c.queueInputBuffer(i, 0, in ? n : 0, in ? x.getSampleTime() : 0, in ? 0 : MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                    x.advance();
                }
                int o = c.dequeueOutputBuffer(b, 10000);
                if (o < 0) continue;
                byte[] a = new byte[b.size];
                ByteBuffer d = c.getOutputBuffer(o);
                d.position(b.offset);
                d.get(a);
                pcm.write(a);
                if (pcm.size() > MAX_PCM) throw new java.io.IOException("more than " + MAX_PCM + " bytes");
                c.releaseOutputBuffer(o, false);
                out = (b.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) == 0;
            }
            MediaFormat of = c.getOutputFormat();
            int rate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE);
            short ch = (short) of.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
            return write(pcm.toByteArray(), rate, ch);
        } finally {
            if (c != null) c.release();
            x.release();
        }
    }
    // named after its content: the desktop's sound library caches by name
    private static File write(byte[] pcm, int rate, short channels) throws Exception {
        ByteBuffer h = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN);
        h.put("RIFF".getBytes()).putInt(36 + pcm.length).put("WAVEfmt ".getBytes()).putInt(16).putShort((short) 1).putShort(channels)
                .putInt(rate).putInt(rate * channels * 2).putShort((short) (channels * 2)).putShort((short) 16).put("data".getBytes()).putInt(pcm.length);
        java.security.MessageDigest d = java.security.MessageDigest.getInstance("SHA-256");
        d.update(h.array());
        d.update(pcm);
        File f = new File(DIR, String.format("%032x", new java.math.BigInteger(1, java.util.Arrays.copyOf(d.digest(), 16))) + ".wav");
        if (f.setLastModified(System.currentTimeMillis())) return f;
        DIR.mkdirs();
        File[] all = DIR.listFiles();
        java.util.Arrays.sort(all, java.util.Comparator.comparingLong(File::lastModified));
        for (int i = 0; i <= all.length - KEEP; i++) all[i].delete();
        File n = new File(f + ".new");
        try (RandomAccessFile w = new RandomAccessFile(n, "rw")) { w.setLength(0); w.write(h.array()); w.write(pcm); }
        if (!n.renameTo(f)) throw new java.io.IOException(f + " not written");
        return f;
    }

    private static Context context(UserHandle user) { return ctx.createContextAsUser(user, 0); }
    private static void system() {
        if (Binder.getCallingUid() != android.os.Process.SYSTEM_UID) throw new SecurityException("Async playback only available from system UID.");
    }

    // ---- an app's Ringtone that the app's own process cannot open (as SystemUI's RingtonePlayer)

    private final class Client implements IBinder.DeathRecipient {
        final IBinder token; final Ringtone ringtone;
        Client(IBinder token, Uri uri, UserHandle user, AudioAttributes aa, VolumeShaper.Configuration shaper) {
            this.token = token;
            ringtone = new Ringtone(context(user), false);
            ringtone.setAudioAttributesField(aa);
            ringtone.setUri(uri, shaper);
            ringtone.createLocalMediaPlayer();
        }
        @Override public void binderDied() {
            synchronized (clients) { clients.remove(token); }
            ringtone.stop();
        }
    }
    // oneway in IRingtonePlayer: NotificationManagerService calls them in this process from threads of its own, and expects neither an exception nor another order
    private static final java.util.concurrent.ExecutorService ONEWAY = java.util.concurrent.Executors.newSingleThreadExecutor(r -> new Thread(r, "ringtones"));
    private static void oneway(String what, Runnable r) {
        ONEWAY.execute(() -> { try { r.run(); } catch (RuntimeException e) { D.warn("broker: ringtone: " + what + ": " + e); } });
    }
    private Client client(IBinder token) { synchronized (clients) { return clients.get(token); } }
    private static void sameUser(Uri uri) {
        int of = android.content.ContentProvider.getUserIdFromUri(uri, UserHandle.getCallingUserId());
        if (UserHandle.isApp(Binder.getCallingUid()) && of != UserHandle.getCallingUserId()) throw new SecurityException("Illegal access to uri=" + uri);
    }
    @Override public void play(IBinder token, Uri uri, AudioAttributes aa, float volume, boolean looping) {
        playWithVolumeShaping(token, uri, aa, volume, looping, null);
    }
    @Override public void playWithVolumeShaping(IBinder token, Uri uri, AudioAttributes aa, float volume, boolean looping,
            VolumeShaper.Configuration shaper) {
        sameUser(uri);
        UserHandle user = Binder.getCallingUserHandle();
        oneway("play " + uri, () -> {
            Client c;
            synchronized (clients) {
                c = clients.get(token);
                if (c == null) {
                    c = new Client(token, uri, user, aa, shaper);
                    try { token.linkToDeath(c, 0); } catch (RemoteException e) { return; }
                    clients.put(token, c);
                }
            }
            c.ringtone.setLooping(looping);
            c.ringtone.setVolume(volume);
            c.ringtone.play();
        });
    }
    @Override public void stop(IBinder token) {
        oneway("stop", () -> {
            Client c;
            synchronized (clients) { c = clients.remove(token); }
            if (c == null) return;
            c.token.unlinkToDeath(c, 0);
            c.ringtone.stop();
        });
    }
    @Override public boolean isPlaying(IBinder token) { Client c = client(token); return c != null && c.ringtone.isPlaying(); }
    @Override public void setPlaybackProperties(IBinder token, float volume, boolean looping, boolean hapticGeneratorEnabled) {
        oneway("properties", () -> {
            Client c = client(token);
            if (c == null) return;
            c.ringtone.setVolume(volume);
            c.ringtone.setLooping(looping);
            c.ringtone.setHapticGeneratorEnabled(hapticGeneratorEnabled);
        });
    }
    @Override public String getTitle(Uri uri) {
        sameUser(uri);
        return Ringtone.getTitle(context(Binder.getCallingUserHandle()), uri, false, false);
    }
    @Override public ParcelFileDescriptor openRingtone(Uri uri) {
        sameUser(uri);
        // only a known ringtone, alarm or notification sound: not any file of the storage
        android.content.ContentResolver r = context(Binder.getCallingUserHandle()).getContentResolver();
        if (uri.toString().startsWith(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI.toString()))
            try (android.database.Cursor c = r.query(uri, new String[] {MediaStore.Audio.AudioColumns.IS_RINGTONE,
                    MediaStore.Audio.AudioColumns.IS_ALARM, MediaStore.Audio.AudioColumns.IS_NOTIFICATION}, null, null, null)) {
                if (c != null && c.moveToFirst() && (c.getInt(0) != 0 || c.getInt(1) != 0 || c.getInt(2) != 0)) return r.openFileDescriptor(uri, "r");
            } catch (java.io.IOException e) { throw new SecurityException(e); }
        throw new SecurityException("Uri is not ringtone, alarm, or notification: " + uri);
    }
}
