/*
 * Copyright (C) 2026 Jimbambuli
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.android.server.am;

import static com.android.server.am.ActivityManagerDebugConfig.TAG_AM;
import static com.android.server.am.ActivityManagerDebugConfig.TAG_WITH_CLASS_NAME;

import android.app.ApplicationExitInfo;
import android.app.IAppTraceRetriever;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.util.AtomicFile;
import android.util.Slog;
import android.util.SparseIntArray;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The pid of an app process in its own pid namespace: while it lives, then with its exit record
 * (AppExitInfoTracker).
 */
final class InnerPidsOfExits {
    // The tracker's.
    private static final String TAG = TAG_WITH_CLASS_NAME ? "AppExitInfoTracker" : TAG_AM;
    // Lines "PID/TIMESTAMP INNERPID" beside the records, oldest first.
    private static final String FILE = "ahl-inner-pids";
    private final SparseIntArray mOfLiving = new SparseIntArray();
    private final LinkedHashMap<String, Integer> mOfExit = new LinkedHashMap<>() {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, Integer> eldest) {
            return size() > 2048;
        }
    };
    private final Object mLock = new Object();
    private final IAppTraceRetriever mTraces;   // the tracker's, by the system's pids

    InnerPidsOfExits(IAppTraceRetriever traces) {
        mTraces = traces;
    }

    /** A process attached: its pid inside, if it has one of its own. */
    void noteLiving(int pid) {
        final int inner = PidNamespaces.innerPid(pid);
        synchronized (mLock) {
            if (inner != pid) mOfLiving.put(pid, inner);
            else mOfLiving.delete(pid);
        }
    }

    /** The record of a process' end: it keeps the pid the process had inside. */
    void noteExit(ApplicationExitInfo info) {
        synchronized (mLock) {
            final int inner = mOfLiving.get(info.getPid(), 0);
            if (inner > 0) {
                mOfLiving.delete(info.getPid());
                mOfExit.put(exitKey(info), inner);
            }
        }
    }

    private static String exitKey(ApplicationExitInfo info) {
        return info.getPid() + "/" + info.getTimestamp();
    }

    private static AtomicFile fileBeside(File records) {
        return new AtomicFile(new File(records.getParentFile(), FILE));
    }

    /** Those kept beside the records in the file records (null: none kept). */
    void load(File records) {
        if (records == null) return;
        final AtomicFile af = fileBeside(records);
        if (!af.exists()) return;
        final LinkedHashMap<String, Integer> loaded = new LinkedHashMap<>();
        try (BufferedReader r = new BufferedReader(
                new InputStreamReader(af.openRead(), StandardCharsets.US_ASCII))) {
            for (String l = r.readLine(); l != null; l = r.readLine()) {
                final int sp = l.indexOf(' ');
                if (sp > 0) loaded.put(l.substring(0, sp), Integer.parseInt(l.substring(sp + 1)));
            }
        } catch (IOException | RuntimeException e) {
            Slog.w(TAG, "Error in loading the pids of historical app exit info: " + e);
        }
        synchronized (mLock) {   // the loaded ones are older
            loaded.putAll(mOfExit);
            mOfExit.clear();
            mOfExit.putAll(loaded);
        }
    }

    /** Beside the records in the file records (null: none kept). */
    void persist(File records) {
        if (records == null) return;
        final StringBuilder b = new StringBuilder();
        synchronized (mLock) {
            for (Map.Entry<String, Integer> e : mOfExit.entrySet()) {
                b.append(e.getKey()).append(' ').append(e.getValue()).append('\n');
            }
        }
        final AtomicFile af = fileBeside(records);
        FileOutputStream out = null;
        try {
            out = af.startWrite();
            out.write(b.toString().getBytes(StandardCharsets.US_ASCII));
            af.finishWrite(out);
        } catch (IOException | RuntimeException e) {
            Slog.w(TAG, "Unable to write the pids of historical app exit info: " + e);
            af.failWrite(out);
        }
    }

    /** Copies of the records with the pids inside their namespaces, filtered, limited by them. */
    ArrayList<ApplicationExitInfo> asSeenInside(List<ApplicationExitInfo> infos, int filterPid,
            int maxNum) {
        final ArrayList<ApplicationExitInfo> r = new ArrayList<>();
        for (ApplicationExitInfo info : infos) {
            final Integer inner;
            synchronized (mLock) {
                inner = mOfExit.get(exitKey(info));
            }
            final ApplicationExitInfo copy = new ApplicationExitInfo(info);
            if (inner != null) {
                copy.setPid(inner);
                // Its trace by the system's pid: several records can have the same pid inside.
                if (info.getTraceFile() != null) {
                    copy.setAppTraceRetriever(retrieverOf(info.getPid()));
                }
            }
            if (filterPid <= 0 || copy.getPid() == filterPid) r.add(copy);
        }
        Collections.sort(r, (a, b) -> Long.compare(b.getTimestamp(), a.getTimestamp()));
        while (maxNum > 0 && r.size() > maxNum) r.removeLast();
        return r;
    }

    // Asks the tracker's within the app's call, so that its checks see the app as the caller.
    private IAppTraceRetriever retrieverOf(int pid) {
        return new IAppTraceRetriever.Stub() {
            @Override
            public ParcelFileDescriptor getTraceFileDescriptor(String packageName, int uid,
                    int innerPid) throws RemoteException {
                return mTraces.getTraceFileDescriptor(packageName, uid, pid);
            }
        };
    }
}
