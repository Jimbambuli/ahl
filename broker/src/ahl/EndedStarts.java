package ahl;

import android.os.SystemClock;
import com.android.internal.os.BackgroundThread;

/**
 * ActivityManagerService counts an app it brings to the front as in the foreground at once, until its next look at the running apps. One that
 * ended before that look stayed so, and what it may do "only while in use" (location, camera, microphone) stayed allowed until its next start.
 */
final class EndedStarts extends android.app.IUidObserver.Stub {
    private final android.app.ActivityManagerInternal am = com.android.server.LocalServices.getService(android.app.ActivityManagerInternal.class);

    static void watch(com.android.server.am.ActivityManagerService ams) {
        ams.registerUidObserver(new EndedStarts(), android.app.ActivityManager.UID_OBSERVER_GONE, android.app.ActivityManager.PROCESS_STATE_UNKNOWN, "android");
    }

    @Override public void onUidGone(int uid, boolean disabled) {
        BackgroundThread.getExecutor().execute(() -> {
            long now = SystemClock.elapsedRealtime();   // before the look: a start from here on is newer and stays
            if (!am.isUidActive(uid)) am.deletePendingTopUid(uid, now);
        });
    }
    @Override public void onUidStateChanged(int uid, int procState, long seq, int capability) { }
    @Override public void onUidActive(int uid) { }
    @Override public void onUidIdle(int uid, boolean disabled) { }
    @Override public void onUidCachedChanged(int uid, boolean cached) { }
    @Override public void onUidProcAdjChanged(int uid, int adj) { }
}
