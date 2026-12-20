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

/**
 * servicemanager's client callbacks (frameworks/native/cmds/servicemanager/ServiceManager.cpp: registerClientCallback,
 * handleClientCallbacks, tryUnregisterService), by which a lazy service ends when no one uses it: libbinder's
 * LazyServiceRegistrar in the service's process registers a callback for each of its services, hears from the service
 * manager when a service gets its first client and when it has none left, then asks to unregister its services and
 * exits (ART's artd; init does not start a oneshot service again, ahl.Hals). Its next lookup starts it again.
 * <p>
 * servicemanager counts a service's clients by the strong references the kernel's binder has for its node, of which one
 * is its own. Here the references are those to the service's binder in this process, which holds the service manager's
 * own (a native one, Rpc.hold), the forwarder through which the processes of other sessions use the service (one while
 * any of them holds it, libbinder's RpcForwarder), the native code of this process, and one for the Java proxy of this
 * process while it lives: the system server's own use, and any proxy this service manager made to hand the service out.
 * So a service with client callbacks is not kept as its Java proxy (Broker.SERVICES), which would be that reference
 * for good. A Java proxy goes with a collection of this process, as the system server's does on a device; until then
 * the service has a client.
 * <p>
 * The references are counted at the interval only, where servicemanager also counts within a call (its own reference and
 * the transaction's are the two it knows then). Here a call's own references are not that plain: the one Java proxy of
 * this process stands for the call's argument and for a client of this process alike, and libbinder keeps a reference
 * of its own for a binder sent back to its process (onClients) until that process has acknowledged it. What a count
 * within a call would add is known without it: a service that had no client at the last interval gets one only from
 * this service manager, which guarantees a client each time it hands the service out, to a lookup as to one that waits
 * for it; a service is not unregistered while a client is guaranteed or its callbacks know of one.
 */
final class ClientCallbacks {
    /** servicemanager's timer (main.cpp ClientCallbackCallback): the interval at which a service hears that it has no client left */
    private static final long INTERVAL_S = 5;

    private static final class Service {
        long held;                // Rpc.hold: the service manager's reference; 0 while the service is not registered
        Object registration;      // of the reference held: its death is that registration's
        int pid;                  // the process that added it (servicemanager's ctx.debugPid)
        final List<IClientCallback> callbacks = new ArrayList<>();
        boolean hasClients;       // what the callbacks were told last
        boolean guaranteeClient;  // handed out since the last interval
    }
    /** by name, as servicemanager's mNameToClientCallback: the callbacks stay when the service unregisters */
    private static final Map<String, Service> SERVICES = new HashMap<>();
    private static final ScheduledExecutorService TIMER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "client-callbacks"); t.setDaemon(true); return t;
    });
    private static ScheduledFuture<?> interval;   // while there is a service with callbacks

    /** The names of the services held here (listServices) */
    static List<String> names() {
        synchronized (SERVICES) {
            List<String> r = new ArrayList<>();
            SERVICES.forEach((n, s) -> { if (s.held != 0) r.add(n); });
            return r;
        }
    }

    /** The service of that name if it is held here, handed out: it is about to have a client (servicemanager's
     *  tryGetBinder: onClients(true) at once, and no unregistering before the next interval) */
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

    /** servicemanager's addService for a name with client callbacks (a service that could not unregister all its services
     *  registers again those it did: LazyServiceRegistrar's reRegister): held here from the start; false: no such name.
     *  waited: someone waits for the name (registerForNotifications) and gets the service now. */
    static boolean added(String n, IBinder b, int pid, boolean waited) {
        synchronized (SERVICES) {
            Service s = SERVICES.get(n);
            if (s == null) return false;
            if (s.held != 0) release(s); else s.hasClients = false;   // one overwritten keeps what its callbacks were told (b/279898063)
            hold(n, s, b, pid);
            s.guaranteeClient = false;
            if (waited) { s.guaranteeClient = true; handle(n, s, false); s.guaranteeClient = true; }
            return true;
        }
    }

    /** servicemanager's registerClientCallback, with its refusals; the caller may add the service (Broker.Sm) */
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
            if (s.held == 0) {   // its first callback: from now on the service manager's reference is not the Java proxy
                hold(n, s, b, pid);
                Hals.forget(n, b);
            }
            if (s.hasClients) { try { cb.onClients(b, true); } catch (RemoteException e) { } }   // a consistent state for all callbacks (b/278038751)
            s.callbacks.add(cb);
            handle(n, s, false);   // a client it has already: known at the next interval
            if (interval == null) interval = TIMER.scheduleAtFixedRate(ClientCallbacks::onInterval, INTERVAL_S, INTERVAL_S, TimeUnit.SECONDS);
        }
    }

    /** servicemanager's tryUnregisterService, with its refusals; the caller may add the service (Broker.Sm) */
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
            // one without client callbacks always has clients, as for servicemanager
            if (!held || handle(n, s, false)) {
                D.log("servicemanager: tried to unregister " + n + ", but there are clients");
                if (held) s.guaranteeClient = true;   // against thrashing, as servicemanager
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

    /** servicemanager's binderDied for a service: not handed out any more; its callbacks go with their own death */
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

    /** servicemanager's binderDied for a client callback */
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

    /** servicemanager's handleClientCallbacks */
    private static void onInterval() {
        try {
            synchronized (SERVICES) { SERVICES.forEach((n, s) -> handle(n, s, true)); }
        } catch (RuntimeException e) { D.warn("servicemanager: client callbacks: " + android.util.Log.getStackTraceString(e)); }
    }

    /** servicemanager's handleServiceClientCallback: whether the service has clients as its callbacks know; true as well
     *  ("do nothing") for one not registered or without callbacks. The references are counted at the interval (see above):
     *  more than the service manager's own are clients'. */
    private static boolean handle(String n, Service s, boolean onInterval) {
        if (s.held == 0 || s.callbacks.isEmpty()) return true;
        boolean reported = onInterval && Rpc.heldReferences(s.held) > 1;
        if (s.guaranteeClient) {
            if (!s.hasClients && !reported) tell(n, s, true, "service is guaranteed to be in use");
            s.guaranteeClient = false;   // the guarantee is temporary
        }
        // a new client as soon as possible; the end of the last one only at the interval (against thrashing)
        if (reported && !s.hasClients) tell(n, s, true, "we now have a record of a client");
        if (onInterval && !reported && s.hasClients) tell(n, s, false, "we now have no record of a client");
        return s.hasClients;
    }

    /** servicemanager's sendClientCallbackNotifications */
    private static void tell(String n, Service s, boolean hasClients, String context) {
        D.log("servicemanager: notifying " + n + " they " + (hasClients ? "do" : "don't") + " (previously: " + (s.hasClients ? "do" : "don't")
                + ") have clients when " + context);
        IBinder b = Rpc.held(s.held);
        for (IClientCallback cb : s.callbacks) { try { cb.onClients(b, hasClients); } catch (RemoteException e) { } }   // oneway, its result not looked at
        s.hasClients = hasClients;
    }
}
