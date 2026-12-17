package ahl;

import android.app.PendingIntent;
import android.content.Context;
import android.media.MediaMetadata;
import android.media.session.MediaController;
import android.media.session.MediaSessionManager;
import android.media.session.PlaybackState;
import android.os.Handler;
import android.os.SystemClock;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The apps' media sessions as players of the desktop (MPRIS 2: its media widget, the media keys), as SystemUI's media
 * controls show them on a device. MediaSessionService runs in this process; its active sessions (MediaSessionManager, as
 * SystemUI's MediaSessionBasedFilter gets them) are read with AOSP's MediaController, nothing of the app's is read
 * otherwise:
 * <ul>
 * <li>each app with an active session has one player on the session bus, its first active session (the one
 *     MediaSessionService ranks first, as the media key would reach): the name org.mpris.MediaPlayer2.PRODUCT.PACKAGE (a
 *     Flatpak may own org.mpris.MediaPlayer2.APPID.* without a further right), the object /org/mpris/MediaPlayer2;</li>
 * <li>org.mpris.MediaPlayer2: Identity is the app's label, DesktopEntry its desktop entry (DesktopTasks.appId), Raise sends
 *     the session's activity (MediaController.getSessionActivity); no track list, no Quit;</li>
 * <li>org.mpris.MediaPlayer2.Player: PlaybackStatus, Metadata (title, artist, album, length), Position (the state's position
 *     moved on by its speed since its update, as MediaController's users compute it) and the Can* properties from the
 *     state's actions; Play, Pause, PlayPause, Stop, Next, Previous, Seek and SetPosition are the controller's transport
 *     controls; changes are PropertiesChanged signals, a jump of the position Seeked;</li>
 * <li>the player is gone when the app has no active session any more.</li>
 * </ul>
 * Without a session bus (no desktop) nothing is shown.
 */
final class DesktopMedia {
    static final String ROOT = "org.mpris.MediaPlayer2", PLAYER = ROOT + ".Player", PATH = "/org/mpris/MediaPlayer2";
    static final String NO_TRACK = "/org/mpris/MediaPlayer2/TrackList/NoTrack";
    private static final String ROOT_XML = "<node><interface name='" + ROOT + "'>"
            + "<method name='Raise'/><method name='Quit'/>"
            + "<property name='CanQuit' type='b' access='read'/><property name='CanRaise' type='b' access='read'/>"
            + "<property name='HasTrackList' type='b' access='read'/><property name='Identity' type='s' access='read'/>"
            + "<property name='DesktopEntry' type='s' access='read'/>"
            + "<property name='SupportedUriSchemes' type='as' access='read'/><property name='SupportedMimeTypes' type='as' access='read'/>"
            + "</interface></node>";
    private static final String PLAYER_XML = "<node><interface name='" + PLAYER + "'>"
            + "<method name='Next'/><method name='Previous'/><method name='Pause'/><method name='PlayPause'/><method name='Stop'/>"
            + "<method name='Play'/><method name='Seek'><arg name='Offset' type='x' direction='in'/></method>"
            + "<method name='SetPosition'><arg name='TrackId' type='o' direction='in'/><arg name='Position' type='x' direction='in'/></method>"
            + "<method name='OpenUri'><arg name='Uri' type='s' direction='in'/></method>"
            + "<signal name='Seeked'><arg name='Position' type='x'/></signal>"
            + "<property name='PlaybackStatus' type='s' access='read'/><property name='Rate' type='d' access='read'/>"
            + "<property name='Metadata' type='a{sv}' access='read'/><property name='Volume' type='d' access='read'/>"
            + "<property name='Position' type='x' access='read'/><property name='MinimumRate' type='d' access='read'/>"
            + "<property name='MaximumRate' type='d' access='read'/><property name='CanGoNext' type='b' access='read'/>"
            + "<property name='CanGoPrevious' type='b' access='read'/><property name='CanPlay' type='b' access='read'/>"
            + "<property name='CanPause' type='b' access='read'/><property name='CanSeek' type='b' access='read'/>"
            + "<property name='CanControl' type='b' access='read'/>"
            + "</interface></node>";

    private static Context ctx;
    private static Handler handler;
    private static final Map<String, Player> PLAYERS = new HashMap<>();   // by package; the handler's thread only

    /** After the step mediasession: the active sessions from now on. */
    static void start(Context sys) {
        ctx = sys;
        android.os.HandlerThread t = new android.os.HandlerThread("desktop media");
        t.start();
        handler = t.getThreadHandler();
        MediaSessionManager m = sys.getSystemService(MediaSessionManager.class);
        m.addOnActiveSessionsChangedListener(DesktopMedia::sessions, null, handler);
        handler.post(() -> sessions(m.getActiveSessions(null)));
    }

    /** The first active session of each app is its player; players of apps without one end. */
    private static void sessions(List<MediaController> active) {
        Map<String, MediaController> first = new LinkedHashMap<>();
        if (active != null) for (MediaController c : active) first.putIfAbsent(c.getPackageName(), c);
        for (String pkg : new ArrayList<>(PLAYERS.keySet())) {
            Player p = PLAYERS.get(pkg);
            MediaController c = first.get(pkg);
            if (c == null || !c.getSessionToken().equals(p.c.getSessionToken())) { p.end(); PLAYERS.remove(pkg); }
        }
        for (Map.Entry<String, MediaController> e : first.entrySet()) {
            if (PLAYERS.containsKey(e.getKey())) continue;
            try { PLAYERS.put(e.getKey(), new Player(e.getValue())); }
            catch (Exception x) { D.log("desktop media: no player for " + e.getKey() + ": " + x.getMessage()); }
        }
    }

    /** One app's player on the session bus. */
    private static final class Player extends MediaController.Callback {
        final MediaController c;
        final String pkg, name;
        final Dbus bus;
        final int root, player;
        long lastPosition = -1;   // the position the last state named (ms), for Seeked

        Player(MediaController c) throws Exception {
            this.c = c;
            pkg = c.getPackageName();
            name = ROOT + "." + DesktopEntries.PRODUCT + "." + pkg;
            bus = Dbus.session();
            try {
                root = bus.export(PATH, ROOT_XML, this::call);
                player = bus.export(PATH, PLAYER_XML, this::call);
                if (!bus.own(name)) throw new Dbus.Error("org.freedesktop.DBus.Error.AddressInUse", name + " not owned");
            } catch (Dbus.Error e) {
                bus.close();
                throw e;
            }
            PlaybackState s = c.getPlaybackState();
            lastPosition = s == null ? -1 : s.getPosition();
            c.registerCallback(this, handler);
            D.log("desktop media: " + pkg + " is the player " + name);
        }

        void end() {
            c.unregisterCallback(this);
            bus.close();   // its name and objects with it
            D.log("desktop media: " + pkg + " ends as a player");
        }

        // ---- the session's changes
        @Override public void onPlaybackStateChanged(PlaybackState s) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("PlaybackStatus", status(s));
            capabilities(s, m);
            changed(m);
            long pos = s == null ? -1 : s.getPosition();
            if (s != null && lastPosition >= 0 && Math.abs(pos - expected(lastPosition)) > 1000) {
                bus.emit(PATH, PLAYER, "Seeked", "x", pos * 1000);
            }
            lastPosition = pos;
            lastUpdate = SystemClock.elapsedRealtime();
        }
        @Override public void onMetadataChanged(MediaMetadata md) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("Metadata", metadata(md));
            changed(m);
        }
        @Override public void onSessionDestroyed() { handler.post(() -> sessions(ctx.getSystemService(MediaSessionManager.class).getActiveSessions(null))); }

        long lastUpdate = SystemClock.elapsedRealtime();
        /** where a position named at the last update would be now while playing (a jump beyond it is a seek) */
        private long expected(long last) {
            PlaybackState s = c.getPlaybackState();
            return s != null && s.getState() == PlaybackState.STATE_PLAYING ? last + SystemClock.elapsedRealtime() - lastUpdate : last;
        }

        private void changed(Map<String, Object> props) {
            bus.emit(PATH, Dbus.PROPS, "PropertiesChanged", "sa{sv}as", PLAYER, props, new ArrayList<String>());
        }

        // ---- the desktop's calls
        Object[] call(String path, String itf, String method, Object[] a) throws Exception {
            if (itf.equals(Dbus.PROPS)) {
                String i = (String) a[0];
                Map<String, Object> all = i.equals(ROOT) ? rootProps() : i.equals(PLAYER) ? playerProps() : new LinkedHashMap<>();
                if (method.equals("GetAll")) return new Object[] {"a{sv}", all};
                if (method.equals("Get") && all.containsKey((String) a[1])) return new Object[] {"v", all.get((String) a[1])};
                throw new Dbus.Error("org.freedesktop.DBus.Error.InvalidArgs", "no writable property " + a[1]);
            }
            MediaController.TransportControls t = c.getTransportControls();
            PlaybackState s = c.getPlaybackState();
            switch (method) {
                case "Raise": {
                    PendingIntent pi = c.getSessionActivity();
                    if (pi != null) pi.send();
                    break;
                }
                case "Quit": throw new Dbus.Error("org.freedesktop.DBus.Error.NotSupported", "an app is not quit from its player");
                case "Play": if (can(s, PlaybackState.ACTION_PLAY)) t.play(); break;
                case "Pause": if (can(s, PlaybackState.ACTION_PAUSE)) t.pause(); break;
                case "PlayPause":
                    if (s != null && s.getState() == PlaybackState.STATE_PLAYING) { if (can(s, PlaybackState.ACTION_PAUSE)) t.pause(); }
                    else if (can(s, PlaybackState.ACTION_PLAY)) t.play();
                    break;
                case "Stop": if (can(s, PlaybackState.ACTION_STOP)) t.stop(); break;
                case "Next": if (can(s, PlaybackState.ACTION_SKIP_TO_NEXT)) t.skipToNext(); break;
                case "Previous": if (can(s, PlaybackState.ACTION_SKIP_TO_PREVIOUS)) t.skipToPrevious(); break;
                case "Seek": if (can(s, PlaybackState.ACTION_SEEK_TO)) t.seekTo(Math.max(0, position(s) + (Long) a[0] / 1000)); break;
                case "SetPosition": {
                    long to = (Long) a[1] / 1000;
                    if (can(s, PlaybackState.ACTION_SEEK_TO) && trackId(c.getMetadata()).equals(a[0]) && to >= 0 && to <= length(c.getMetadata())) t.seekTo(to);
                    break;
                }
                case "OpenUri": throw new Dbus.Error("org.freedesktop.DBus.Error.NotSupported", "no URIs");
                default: throw new Dbus.Error("org.freedesktop.DBus.Error.UnknownMethod", method);
            }
            return new Object[] {""};
        }

        Map<String, Object> rootProps() {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("CanQuit", false);
            m.put("CanRaise", c.getSessionActivity() != null);
            m.put("HasTrackList", false);
            CharSequence label = pkg;
            try { label = ctx.getPackageManager().getApplicationLabel(ctx.getPackageManager().getApplicationInfo(pkg, 0)); }
            catch (Exception e) { /* gone: its package name */ }
            m.put("Identity", label.toString());
            m.put("DesktopEntry", DesktopTasks.appId(pkg));
            m.put("SupportedUriSchemes", new ArrayList<String>());
            m.put("SupportedMimeTypes", new ArrayList<String>());
            return m;
        }

        Map<String, Object> playerProps() {
            PlaybackState s = c.getPlaybackState();
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("PlaybackStatus", status(s));
            m.put("Rate", 1.0);
            m.put("Metadata", metadata(c.getMetadata()));
            m.put("Volume", 1.0);   // the app's volume is the desktop mixer's (AHL 8.3 §8)
            m.put("Position", position(s) * 1000);
            m.put("MinimumRate", 1.0);
            m.put("MaximumRate", 1.0);
            capabilities(s, m);
            m.put("CanControl", true);
            return m;
        }
    }

    static boolean can(PlaybackState s, long action) { return s != null && (s.getActions() & action) != 0; }

    static void capabilities(PlaybackState s, Map<String, Object> m) {
        m.put("CanGoNext", can(s, PlaybackState.ACTION_SKIP_TO_NEXT));
        m.put("CanGoPrevious", can(s, PlaybackState.ACTION_SKIP_TO_PREVIOUS));
        m.put("CanPlay", can(s, PlaybackState.ACTION_PLAY) || can(s, PlaybackState.ACTION_PLAY_PAUSE));
        m.put("CanPause", can(s, PlaybackState.ACTION_PAUSE) || can(s, PlaybackState.ACTION_PLAY_PAUSE));
        m.put("CanSeek", can(s, PlaybackState.ACTION_SEEK_TO));
    }

    static String status(PlaybackState s) {
        if (s == null) return "Stopped";
        switch (s.getState()) {
            case PlaybackState.STATE_PLAYING: case PlaybackState.STATE_BUFFERING: case PlaybackState.STATE_FAST_FORWARDING:
            case PlaybackState.STATE_REWINDING: case PlaybackState.STATE_CONNECTING:
                return "Playing";
            case PlaybackState.STATE_PAUSED: return "Paused";
            default: return "Stopped";
        }
    }

    /** the position now (ms): the state's, moved on by its speed since its update while playing */
    static long position(PlaybackState s) {
        if (s == null || s.getPosition() < 0) return 0;
        if (s.getState() != PlaybackState.STATE_PLAYING) return s.getPosition();
        return s.getPosition() + (long) ((SystemClock.elapsedRealtime() - s.getLastPositionUpdateTime()) * s.getPlaybackSpeed());
    }

    static long length(MediaMetadata md) { return md == null ? 0 : md.getLong(MediaMetadata.METADATA_KEY_DURATION); }

    /** the track's id: one per media id (MPRIS wants an object path), NoTrack without metadata */
    static String trackId(MediaMetadata md) {
        if (md == null) return NO_TRACK;
        String id = md.getString(MediaMetadata.METADATA_KEY_MEDIA_ID);
        return "/io/github/Jimbambuli/ApkStarter/Track/" + Integer.toHexString(id == null ? 0 : id.hashCode());
    }

    static Map<String, Object> metadata(MediaMetadata md) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("mpris:trackid", new Dbus.Var("o", trackId(md)));
        if (md == null) return m;
        String title = md.getString(MediaMetadata.METADATA_KEY_TITLE), artist = md.getString(MediaMetadata.METADATA_KEY_ARTIST),
                album = md.getString(MediaMetadata.METADATA_KEY_ALBUM);
        if (title == null && md.getDescription() != null && md.getDescription().getTitle() != null) title = md.getDescription().getTitle().toString();
        if (title != null) m.put("xesam:title", title);
        if (artist != null) { List<String> l = new ArrayList<>(); l.add(artist); m.put("xesam:artist", l); }
        if (album != null) m.put("xesam:album", album);
        if (length(md) > 0) m.put("mpris:length", length(md) * 1000);
        return m;
    }
}
