package io.github.jimbambuli.ahl.permtest;

import android.app.Activity;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Bundle;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/**
 * Started by `am instrument -e package PACKAGE [-e watch N]` (tests/smoke/perm.sh): the permission groups PermissionController
 * shows of PACKAGE on its page of the app, as CTS asks for them (PermissionControllerTest): PermissionControllerManager
 * getAppPermissions (a test API) with the shell's GET_RUNTIME_PERMISSIONS (UiAutomation.adoptShellPermissionIdentity).
 * Results as INSTRUMENTATION_RESULT: groups=[LABEL, ...], granted=[LABEL, ...] (those of them that are allowed), or error=...
 * With watch N: asked right after each of the next N installations of PACKAGE (its PACKAGE_ADDED), as an app store or the
 * starter asks then; results groupsI=[...] for I = 1..N, each also as the line "PT groups I [...]" on stderr.
 */
public class Groups extends Instrumentation {
    String pkg;
    int watch;

    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        pkg = arguments.getString("package");
        watch = Integer.parseInt(arguments.getString("watch", "0"));
        start();
    }

    @Override public void onStart() {
        Bundle r = new Bundle();
        UiAutomation ua = getUiAutomation();
        ua.adoptShellPermissionIdentity("android.permission.GET_RUNTIME_PERMISSIONS");
        try {
            if (watch == 0) { List<String>[] g = groups(); r.putString("groups", g[0].toString()); r.putString("granted", g[1].toString()); }
            else watch(r);
        } catch (Throwable t) { r.putString("error", t.toString()); }
        finally { ua.dropShellPermissionIdentity(); }
        finish(Activity.RESULT_OK, r);
    }

    void watch(Bundle r) throws Exception {
        LinkedBlockingQueue<Boolean> added = new LinkedBlockingQueue<>();
        IntentFilter f = new IntentFilter(Intent.ACTION_PACKAGE_ADDED);
        f.addDataScheme("package");
        getContext().registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { if (pkg.equals(i.getData().getSchemeSpecificPart())) added.offer(true); }
        }, f, Context.RECEIVER_EXPORTED);
        System.err.println("PT groups watching " + pkg);
        for (int n = 1; n <= watch; n++) {
            if (added.poll(120, TimeUnit.SECONDS) == null) { r.putString("error", "no installation " + n + " in 120 s"); return; }
            String g = groups()[0].toString();
            r.putString("groups" + n, g);
            System.err.println("PT groups " + n + " " + g);
        }
    }

    // PermissionControllerManager, its callback and RuntimePermissionPresentationInfo are not in the public SDK: by their names
    @SuppressWarnings("unchecked")
    List<String>[] groups() throws Exception {
        Object pcm = getContext().getSystemService("permission_controller");
        Class<?> cb = Class.forName("android.permission.PermissionControllerManager$OnGetAppPermissionResultCallback");
        CompletableFuture<List<?>> got = new CompletableFuture<>();
        Object callback = Proxy.newProxyInstance(cb.getClassLoader(), new Class<?>[] {cb}, (p, m, a) -> {
            if (m.getName().equals("onGetAppPermissions")) got.complete((List<?>) a[0]);
            return null;
        });
        pcm.getClass().getMethod("getAppPermissions", String.class, cb, android.os.Handler.class).invoke(pcm, pkg, callback, null);
        ArrayList<String> groups = new ArrayList<>(), granted = new ArrayList<>();
        for (Object i : got.get(30, TimeUnit.SECONDS)) {
            String label = String.valueOf(i.getClass().getMethod("getLabel").invoke(i));
            groups.add(label);
            if ((Boolean) i.getClass().getMethod("isGranted").invoke(i)) granted.add(label);
        }
        return new List[] {groups, granted};
    }
}
