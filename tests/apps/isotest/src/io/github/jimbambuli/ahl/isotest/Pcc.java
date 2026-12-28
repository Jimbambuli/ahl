package io.github.jimbambuli.ahl.isotest;

import android.os.IBinder;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

/** Binds the app's service in the Private Compute Core, or (extra services) makes every call of the services named, for a package not its own and for itself; lines "PCC ...", "SVC ..." */
public class Pcc extends android.app.Activity {
    static void log(String s) { System.err.println(s); }
    @Override public void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        String services = getIntent().getStringExtra("services");
        if (services != null) { new Thread(() -> { for (String s : services.split(",")) service(s); log("SVC done"); }).start(); return; }
        try {
            java.io.File f = new java.io.File(getFilesDir(), "secret");
            java.nio.file.Files.write(f.toPath(), "secret".getBytes());
            log("PCC app uid " + android.os.Process.myUid() + " pid " + android.os.Process.myPid());
            boolean ok = bindService(new android.content.Intent(this, PccSvc.class).putExtra("app", android.os.Process.myPid()).putExtra("file", f.getPath()), new android.content.ServiceConnection() {
                public void onServiceConnected(android.content.ComponentName n, IBinder s) { log("PCC bound"); }
                public void onServiceDisconnected(android.content.ComponentName n) { log("PCC gone"); }
            }, BIND_AUTO_CREATE);
            log("PCC bind " + ok);
        } catch (Exception e) { log("PCC FAILED " + e); }
    }

    private void service(String name) {
        try {
            IBinder b = (IBinder) Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, name);
            if (b == null) { log("SVC " + name + " - none"); return; }
            Class<?> i = Class.forName(b.getInterfaceDescriptor());
            Object o = Class.forName(i.getName() + "$Stub").getMethod("asInterface", IBinder.class).invoke(null, b);
            for (Method m : i.getMethods()) {
                if (m.getDeclaringClass() != i) continue;
                for (String pkg : new String[] {"android", getPackageName()}) log("SVC " + name + " " + m.getName() + (pkg.equals("android") ? " other " : " own ") + call(o, m, pkg));
            }
            // oneway, so its refusal is not told: whether "do not disturb" changed
            if (name.equals("contextual_mode")) {
                Object before = i.getMethod("getZenMode").invoke(o);
                i.getMethod("setZenMode", int.class, android.net.Uri.class, String.class, boolean.class).invoke(o, 1, null, "test", false);
                Thread.sleep(500);
                log("SVC contextual_mode zen " + before + " " + i.getMethod("getZenMode").invoke(o));
            }
        } catch (Exception e) { log("SVC " + name + " - FAILED " + e); }
    }
    /** the result of a call that names pkg, user 0 and nothing else; 5 s at most */
    private static String call(Object o, Method m, String pkg) {
        Class<?>[] t = m.getParameterTypes(); Object[] a = new Object[t.length];
        for (int k = 0; k < a.length; k++)
            a[k] = t[k] == int.class ? (Object) 0 : t[k] == long.class ? (Object) 0L : t[k] == boolean.class ? (Object) false : t[k] == float.class ? (Object) 0f : t[k] == byte.class ? (Object) (byte) 0
                    : t[k] == String.class ? pkg : t[k] == String[].class ? new String[] {pkg} : t[k] == android.os.Bundle.class ? new android.os.Bundle() : t[k] == java.util.List.class ? new java.util.ArrayList<>() : null;
        String[] r = {"no answer"};
        Thread c = new Thread(() -> {
            try { Object v = m.invoke(o, a); r[0] = "returned " + (m.getReturnType() == void.class ? "" : v instanceof Object[] ? java.util.Arrays.toString((Object[]) v) : String.valueOf(v)); }
            catch (InvocationTargetException e) { r[0] = e.getCause().getClass().getSimpleName() + ": " + e.getCause().getMessage(); }
            catch (Exception e) { r[0] = "FAILED " + e; }
        });
        c.start();
        try { c.join(5000); } catch (InterruptedException e) { }
        return r[0].replace('\n', ' ');
    }
}
