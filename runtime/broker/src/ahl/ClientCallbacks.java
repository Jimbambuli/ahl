package ahl;

import android.os.Binder;
import android.os.IBinder;
import android.os.IClientCallback;
import android.os.RemoteException;
import java.util.*;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/** servicemanager's client callbacks (ServiceManager.cpp: registerClientCallback, handleClientCallbacks, tryUnregisterService), by which a lazy service ends when no one uses it: LazyServiceRegistrar in the service's process registers a callback per service and learns here whether it has clients. */
final class ClientCallbacks {
    private static final long INTERVAL_S = 5;

    private static final class Service {
        long held;
        Object registration;
        int pid;
        final List<IClientCallback> callbacks = new ArrayList<>();
        boolean hasClients;
        boolean guaranteeClient;
    }
    private static final Map<String, Service> SERVICES = new HashMap<>();
    private static final ScheduledExecutorService TIMER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "client-callbacks"); t.setDaemon(true); return t;
    });
    private static ScheduledFuture<?> interval;

    static List<String> names() {
        synchronized (SERVICES) {
            List<String> r = new ArrayList<>();
            SERVICES.forEach((n, s) -> { if (s.held != 0) r.add(n); });
            return r;
        }
    }

    /** The service of that name if held here, handed out: it is about to have a client (as servicemanager's tryGetBinder: onClients(true) at once, no unregistering before the next interval) */
    static IBinder get(String n) {
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            if (s == null || s.held == 0) return null;
            IBinder b = Rpc.held(s.held);
            s.guaranteeClient = true;
            handle(n, s, false);
            s.guaranteeClient = true;
            return b;
        }
    }

    /** servicemanager's addService for a name with client callbacks (LazyServiceRegistrar's reRegister): held here from the start; false: no such name. waited: someone waits for the name and gets the service */
    static boolean added(String n, IBinder b, int pid, boolean waited) {
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            if (s == null) return false;
            if (s.held != 0) release(s); else s.hasClients = false;
            hold(n, s, b, pid);
            s.guaranteeClient = false;
            if (waited) { s.guaranteeClient = true; handle(n, s, false); s.guaranteeClient = true; }
            return true;
        }
    }

    static void register(String n, IBinder b, IClientCallback cb) {
        int pid = Binder.getCallingPid();
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            IBinder registered = s != null && s.held != 0 ? Rpc.held(s.held) : Broker.SERVICES.get(n);
            if (registered == null) throw new IllegalArgumentException("Service doesn't exist.");
            if (Hals.pid(n, -1) != pid) throw new UnsupportedOperationException("Only service can register client callback for itself.");
            if (registered != b) throw new IllegalArgumentException("Service mismatch.");
            try { cb.asBinder().linkToDeath(() -> callbackDied(n, cb), 0); }
            catch (RemoteException e) { throw new IllegalStateException("Couldn't linkToDeath."); }
            if (s == null) SERVICES.put(n, s = new Service());
            if (s.held == 0) {
                hold(n, s, b, pid);
                Hals.forget(n, b);
            }
            if (s.hasClients) { try { cb.onClients(b, true); } catch (RemoteException e) { } }
            s.callbacks.add(cb);
            handle(n, s, false);
            if (interval == null) interval = TIMER.scheduleAtFixedRate(ClientCallbacks::onInterval, INTERVAL_S, INTERVAL_S, TimeUnit.SECONDS);
        }
    }

    static void tryUnregister(String n, IBinder b) {
        int pid = Binder.getCallingPid();
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            boolean held = s != null && s.held != 0;
            IBinder registered = held ? Rpc.held(s.held) : Broker.SERVICES.get(n);
            if (registered == null) throw new IllegalStateException("Service not registered.");
            if (Hals.pid(n, -1) != pid) throw new UnsupportedOperationException("Service can only unregister itself.");
            if (registered != b) throw new IllegalStateException("Different service registered under this name.");
            if (held && s.guaranteeClient) {
                D.log("servicemanager: tried to unregister " + n + ", but there is about to be a client");
                throw new IllegalStateException("Can't unregister, pending client.");
            }
            if (!held || handle(n, s, false)) {
                D.log("servicemanager: tried to unregister " + n + ", but there are clients");
                if (held) s.guaranteeClient = true;
                throw new IllegalStateException("Can't unregister, known client.");
            }
            D.log("servicemanager: unregistering " + n);
            release(s);
            Hals.forgetPid(n);
        }
    }

    private static void hold(String n, Service s, IBinder b, int pid) {
        Object registration = new Object();
        long h = Rpc.hold(b, () -> serviceDied(n, registration));
        if (h == 0) throw new IllegalStateException("Couldn't linkToDeath.");
        s.held = h; s.registration = registration; s.pid = pid;
    }

    private static void release(Service s) {
        Rpc.release(s.held);
        s.held = 0; s.registration = null;
    }

    private static void serviceDied(String n, Object registration) {
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            if (s == null || s.registration != registration) return;
            if (s.hasClients) D.log("servicemanager: " + n + " was removed when there are clients");
            release(s);
            s.hasClients = false; s.guaranteeClient = false;
            Hals.forgetPid(n);
            D.warn("servicemanager: service " + n + " died");
            dropIfUnused(n, s);
        }
    }

    private static void callbackDied(String n, IClientCallback cb) {
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            if (s == null) return;
            s.callbacks.removeIf(c -> c.asBinder() == cb.asBinder());
            dropIfUnused(n, s);
        }
    }

    private static void dropIfUnused(String n, Service s) {
        if (s.held != 0 || !s.callbacks.isEmpty()) return;
        SERVICES.remove(n);
        if (SERVICES.isEmpty() && interval != null) { interval.cancel(false); interval = null; }
    }

    private static void onInterval() {
        try {
            synchronized (SERVICES) { SERVICES.forEach((n, s) -> handle(n, s, true)); }
        } catch (RuntimeException e) { D.warn("servicemanager: client callbacks: " + android.util.Log.getStackTraceString(e)); }
    }

    /** servicemanager's handleServiceClientCallback: whether the service has clients as its callbacks know; true for one not registered or without callbacks. References are counted at the interval: more than the service manager's own are clients'. */
    private static boolean handle(String n, Service s, boolean onInterval) {
        if (s.held == 0 || s.callbacks.isEmpty()) return true;
        boolean reported = onInterval && Rpc.heldReferences(s.held) > 1;
        if (s.guaranteeClient) {
            if (!s.hasClients && !reported) tell(n, s, true, "service is guaranteed to be in use");
            s.guaranteeClient = false;
        }
        if (reported && !s.hasClients) tell(n, s, true, "we now have a record of a client");
        if (onInterval && !reported && s.hasClients) tell(n, s, false, "we now have no record of a client");
        return s.hasClients;
    }

    private static void tell(String n, Service s, boolean hasClients, String context) {
        D.log("servicemanager: notifying " + n + " they " + (hasClients ? "do" : "don't") + " (previously: " + (s.hasClients ? "do" : "don't")
                + ") have clients when " + context);
        IBinder b = Rpc.held(s.held);
        for (IClientCallback cb : s.callbacks) { try { cb.onClients(b, hasClients); } catch (RemoteException e) { } }
        s.hasClients = hasClients;
    }
}
