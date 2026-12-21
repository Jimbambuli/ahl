package ahl;

import android.content.Context;
import android.os.FileObserver;
import java.io.File;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * The desktop's folders Download, Documents, Pictures, Music and Movies in the shared storage (device-world.sh: AHL_FOLDERS,
 * ANDROID=DESKTOP:...).
 * On a device MediaProvider learns of every change in the volume through its FUSE daemon, and scans the volume when it is
 * mounted. Here the desktop changes these folders without the world: what it writes, moves or deletes in them (inotify,
 * each directory but hidden ones) is scanned by MediaProvider (its scan_file call, MediaStore.scanFile) a second after the
 * change, and the folders are scanned once after the boot (what changed while the world was not running, or a switch of
 * AHL Settings that gave the world its own folder again), on a thread of their own and after the watches are set, so that
 * a large collection neither delays the start nor the scans of the changes; the time of each scan is in the log.
 */
final class DesktopFolders {
    static final String[] NAMES = {"Download", "Documents", "Pictures", "Music", "Movies"};
    private static final String VOLUME = "/storage/emulated/0/";
    private static final int MASK = FileObserver.CLOSE_WRITE | FileObserver.MOVED_TO | FileObserver.MOVED_FROM | FileObserver.DELETE
            | FileObserver.CREATE | FileObserver.DELETE_SELF | FileObserver.MOVE_SELF;
    private static final int MAX_WATCHES = 8192;   // directories of all; in more than that only the scan at the start sees changes

    private final Context ctx;
    private final ExecutorService boot = Executors.newSingleThreadExecutor(r -> new Thread(r, "desktop folders boot"));
    private final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor(r -> new Thread(r, "desktop folders"));
    private final Map<String, Watch> watches = new HashMap<>();     // directory -> its watch (worker thread only)
    private final Set<String> changed = new LinkedHashSet<>();      // device paths to scan (under this)
    private final AtomicBoolean started = new AtomicBoolean();
    private int base = -1;   // the inotify watches of this process before the folders' (worker thread only)
    private boolean full, limited, added;   // MAX_WATCHES reached, the kernel's limit reached (worker thread only)

    private DesktopFolders(Context ctx) { this.ctx = ctx; }

    /** The desktop's folders the world shows now: name (Download, Documents, Pictures, Music, Movies) -> desktop path. */
    static Map<String, String> shown() { return folders("AHL_FOLDERS", VOLUME); }
    /** The desktop's folders there were at the world's start, shown or not: name -> desktop path. */
    static Map<String, String> desktop() { return folders("AHL_DESKTOP_DIRS", ""); }
    private static Map<String, String> folders(String env, String prefix) {
        Map<String, String> m = new HashMap<>();
        String f = System.getenv(env);
        if (f != null) for (String e : f.split(":")) {
            int eq = e.indexOf('=');
            if (eq > prefix.length() && e.startsWith(prefix)) m.put(e.substring(prefix.length(), eq), e.substring(eq + 1));
        }
        return m;
    }

    static void start(Context ctx) {
        DesktopFolders d = new DesktopFolders(ctx);
        // MediaProvider is asked once user 0 is unlocked: at BOOT_COMPLETED, or now if that has come already
        ctx.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context c, android.content.Intent i) { d.begin(); }
        }, new android.content.IntentFilter(android.content.Intent.ACTION_BOOT_COMPLETED));
        if (ctx.getSystemService(android.os.UserManager.class).isUserUnlocked()) d.begin();
    }

    private void begin() {
        if (!started.compareAndSet(false, true)) return;
        Map<String, String> shown = shown();
        worker.execute(() -> {
            base = inotifyWatches();
            for (Map.Entry<String, String> e : shown.entrySet()) {
                int n = watches.size();
                watchTree(new File(e.getValue()), e.getKey(), e.getValue());
                D.log("desktop folders: " + e.getKey() + " is the desktop's, " + (watches.size() - n) + " directories watched");
            }
            checkLimit();
            boot.execute(() -> {
                for (String n : NAMES) {
                    long t = System.nanoTime();
                    scan(VOLUME + n);
                    D.log("desktop folders: " + n + " scanned in " + (System.nanoTime() - t) / 1000000 + " ms");
                }
            });
        });
    }

    /** the kernel took fewer watches than started (fs.inotify.max_user_watches of the desktop's user): a line, the folders go on */
    private void checkLimit() {
        int now = inotifyWatches();
        if (base >= 0 && now >= 0 && now - base < watches.size() && !limited) {
            limited = true;
            D.warn("desktop folders: the kernel's limit of inotify watches (fs.inotify.max_user_watches) is reached, " + (now - base)
                    + " of " + watches.size() + " directories watched; changes in the others are seen at the next start");
        }
    }

    /** the watches this process holds in inotify instances (their fdinfo), -1 if unreadable */
    private static int inotifyWatches() {
        int n = 0;
        File[] fds = new File("/proc/self/fd").listFiles();
        if (fds == null) return -1;
        for (File fd : fds) {
            try {
                if (!java.nio.file.Files.readSymbolicLink(fd.toPath()).toString().equals("anon_inode:inotify")) continue;
                try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader("/proc/self/fdinfo/" + fd.getName()))) {
                    for (String l; (l = r.readLine()) != null; ) if (l.startsWith("inotify wd:")) n++;
                }
            } catch (java.io.IOException | RuntimeException e) { /* the fd is gone */ }
        }
        return n;
    }

    /** dir and the directories below it, but hidden ones (MediaProvider's scan leaves their media out too) */
    private void watchTree(File dir, String name, String root) {
        if (watches.containsKey(dir.getPath())) return;
        if (watches.size() >= MAX_WATCHES) {
            if (!full) D.log("desktop folders: more than " + MAX_WATCHES + " directories, " + dir + " and others unwatched");
            full = true;
            return;
        }
        Watch w = new Watch(dir, name, root);
        watches.put(dir.getPath(), w);
        w.startWatching();
        File[] sub = dir.listFiles(f -> f.isDirectory() && !f.getName().startsWith("."));
        if (sub != null) for (File s : sub) watchTree(s, name, root);
    }

    /** dir and the directories below it moved away or gone: their watches end */
    private void unwatchTree(String dir) {
        watches.entrySet().removeIf(e -> {
            boolean in = e.getKey().equals(dir) || e.getKey().startsWith(dir + "/");
            if (in) e.getValue().stopWatching();
            return in;
        });
    }

    private final class Watch extends FileObserver {
        final File dir; final String name, root;
        Watch(File dir, String name, String root) { super(dir, MASK); this.dir = dir; this.name = name; this.root = root; }

        @Override public void onEvent(int event, String child) {
            int e = event & ALL_EVENTS;
            if ((e & (DELETE_SELF | MOVE_SELF)) != 0) {   // a move is MOVED_FROM and MOVED_TO in the directories
                worker.execute(() -> { if (watches.remove(dir.getPath(), this)) stopWatching(); });
                return;
            }
            if (child == null || child.startsWith(".")) return;   // MediaProvider's pending and trashed files are hidden ones
            File f = new File(dir, child);
            boolean isDir = (event & 0x40000000) != 0;   // IN_ISDIR
            if (e == CREATE && !isDir) return;   // its CLOSE_WRITE comes
            String device = VOLUME + name + f.getPath().substring(root.length());
            worker.execute(() -> {
                if (isDir && (e & (DELETE | MOVED_FROM)) != 0) unwatchTree(f.getPath());
                if (isDir && (e & (CREATE | MOVED_TO)) != 0) { watchTree(f, name, root); added = true; }
                if (changed.isEmpty()) worker.schedule(DesktopFolders.this::flush, 1, TimeUnit.SECONDS);
                changed.add(device);
            });
        }
    }

    /** the paths changed in the last second, each once (one in a directory that is scanned as well not again) */
    private void flush() {
        if (added && !limited) { added = false; checkLimit(); }
        Set<String> all = new LinkedHashSet<>(changed);
        changed.clear();
        for (String p : all) {
            boolean under = false;
            for (String q : all) under |= !q.equals(p) && p.startsWith(q + "/");
            if (!under) scan(p);
        }
    }

    private void scan(String path) {
        try {
            ctx.getContentResolver().call(android.provider.MediaStore.AUTHORITY, "scan_file", path, null);   // MediaStore.SCAN_FILE_CALL
        } catch (RuntimeException e) {
            D.warn("desktop folders: scan of " + path + ": " + e);
        }
    }
}
