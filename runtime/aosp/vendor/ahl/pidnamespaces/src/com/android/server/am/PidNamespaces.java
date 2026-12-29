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

import android.os.Process;
import android.util.SparseIntArray;

import java.util.Arrays;

/** Pids and tids between the system's pid namespace and an app's own one, from /proc. */
public final class PidNamespaces {
    private PidNamespaces() {}

    // The ids of a process in a pid namespace of its own, null for one in this namespace or gone.
    private static int[] pidsInside(int pid) {
        final int[] n = Process.getNamespacePids(pid);
        return n == null || n.length < 2 ? null : n;
    }

    /** Whether the process is in a pid namespace of its own. */
    static boolean isInside(int pid) {
        return pidsInside(pid) != null;
    }

    // Pid 1 of the namespace of pid, -1 for this namespace or no such process.
    // /proc/PID/ns/pid of an app process is not readable here (not dumpable).
    private static int namespaceInit(int pid) {
        for (int p = pid, depth = 0; p > 0; p = Process.getParentPid(p)) {
            final int[] n = pidsInside(p);
            if (n == null || (depth != 0 && n.length != depth)) return -1;
            depth = n.length;
            if (n[depth - 1] == 1) return p;
        }
        return -1;
    }

    /** The number of pid in the caller's pid namespace, 0 if it is not in there. */
    public static int pidSeenBy(int caller, int pid) {
        if (pid <= 0 || caller == Process.myPid()) return pid;
        final int[] c = pidsInside(caller);
        if (c == null) return pid;
        final int[] p = pidsInside(pid);
        final int init = namespaceInit(caller);
        if (p == null || p.length != c.length || init < 0 || init != namespaceInit(pid)) return 0;
        return p[p.length - 1];
    }

    /** The process the caller names pid in its pid namespace, 0 if there is none. */
    public static int pidOfCaller(int caller, int pid) {
        if (pid <= 0 || caller == Process.myPid()) return pid;
        final int[] c = pidsInside(caller);
        if (c == null) return pid;
        if (c[c.length - 1] == pid) return caller;   // the caller itself, the usual case
        final int init = namespaceInit(caller);
        if (init < 0) return 0;
        for (int p : listPids("/proc")) {
            final int[] n = pidsInside(p);
            if (n != null && n.length == c.length && n[n.length - 1] == pid
                    && namespaceInit(p) == init) {
                return p;
            }
        }
        return 0;
    }

    /** The thread that process pid names tid in its own namespace, else tid. */
    public static int threadOfCaller(int pid, int tid) {
        if (!isInside(pid)) return tid;
        for (int t : listPids("/proc/" + pid + "/task")) {
            final int[] n = pidsInside(t);
            if (n != null && n[n.length - 1] == tid) return t;
        }
        return tid;
    }

    /** threadOfCaller for the caller and the other processes of its pid namespace. */
    public static int threadOfCallerNamespace(int caller, int tid) {
        final int own = threadOfCaller(caller, tid);
        if (own != tid) return own;
        final int init = namespaceInit(caller);
        if (init < 0) return tid;
        for (int p : listPids("/proc")) {
            if (p == caller || namespaceInit(p) != init) continue;
            final int t = threadOfCaller(p, tid);
            if (t != tid) return t;
        }
        return tid;
    }

    static int innerPid(int pid) {
        final int[] n = pidsInside(pid);
        return n == null ? pid : n[n.length - 1];
    }

    /** pidSeenBy for many pids: number in the caller's namespace -> pid here. */
    static SparseIntArray seenBy(int caller, int[] known) {
        final SparseIntArray r = new SparseIntArray();
        final int init = namespaceInit(caller);
        if (init < 0) return r;
        for (int k : known) {
            if (k <= 0 || namespaceInit(k) != init) continue;
            final int inner = innerPid(k);
            if (r.indexOfKey(inner) < 0) r.put(inner, k);
        }
        return r;
    }

    // The numbers in a directory of /proc.
    private static int[] listPids(String dir) {
        final int[] pids = Process.getPids(dir, null);
        if (pids == null) return new int[0];
        int n = 0;
        while (n < pids.length && pids[n] >= 0) n++;   // the rest is filled with -1
        return Arrays.copyOf(pids, n);
    }
}
