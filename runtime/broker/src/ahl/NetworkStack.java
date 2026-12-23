package ahl;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Binder;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import java.io.FileOutputStream;
import java.io.PrintWriter;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/** The "network_stack" service ConnectivityService waits for before a NetworkAgent counts as registered (makeNetworkMonitor, then onNetworkMonitorCreated): a named exception, the host's state decides validation instead of NetworkStack's probes. */
final class NetworkStack extends Binder {
    static final String CONNECTOR = "android.net.INetworkStackConnector", MONITOR = "android.net.INetworkMonitor",
            CALLBACKS = "android.net.INetworkMonitorCallbacks";
    static final int MAKE_NETWORK_MONITOR = FIRST_CALL_TRANSACTION + 1, FORCE_REEVALUATION = FIRST_CALL_TRANSACTION + 4,
            NETWORK_CONNECTED = FIRST_CALL_TRANSACTION + 7, NETWORK_DISCONNECTED = FIRST_CALL_TRANSACTION + 8,
            NETWORK_CONNECTED_PARCEL = FIRST_CALL_TRANSACTION + 11, MONITOR_CREATED = FIRST_CALL_TRANSACTION,
            PROBE_STATUS_CHANGED = FIRST_CALL_TRANSACTION + 5, NETWORK_TESTED = FIRST_CALL_TRANSACTION + 6,
            LAUNCH_CAPTIVE_PORTAL_APP = FIRST_CALL_TRANSACTION + 1, SHOW_PROVISIONING = FIRST_CALL_TRANSACTION + 3,
            HIDE_PROVISIONING = FIRST_CALL_TRANSACTION + 4;
    static final String ACTION_LAUNCH_CAPTIVE_PORTAL_APP = "android.net.netmon.launchCaptivePortalApp";
    static final int GET_INTERFACE_VERSION = 16777214, GET_INTERFACE_HASH = 16777213;
    static final int VALIDATION_VALID = 0x01, VALIDATION_PARTIAL = 0x02, VALIDATION_SKIPPED = 0x04, PROBE_DNS = 0x04, PROBE_HTTP = 0x08, PROBE_HTTPS = 0x10;

    static final Map<Integer, HostNetwork.State> STATES = new ConcurrentHashMap<>();
    private static final Map<Integer, Monitor> MONITORS = new ConcurrentHashMap<>();
    private final Context ctx;
    private final Handler handler;

    NetworkStack(Context ctx) {
        this.ctx = ctx;
        HandlerThread t = new HandlerThread("NetworkStack");
        t.start();
        handler = new Handler(t.getLooper());
    }

    @Override
    protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
        if (code == INTERFACE_TRANSACTION) { reply.writeString(CONNECTOR); return true; }
        if (version(code, reply)) return true;
        // dump and shell commands: an exception here never answers `cmd`, which waits for its result for ever
        if (code < FIRST_CALL_TRANSACTION || code > LAST_CALL_TRANSACTION) return super.onTransact(code, data, reply, flags);
        data.enforceInterface(CONNECTOR);
        if (code != MAKE_NETWORK_MONITOR) {
            D.warn("broker: net: network_stack code " + code + " not served");
            return true;
        }
        Network network = data.readInt() != 0 ? Network.CREATOR.createFromParcel(data) : null;
        data.readString();
        IBinder cb = data.readStrongBinder();
        Monitor m = new Monitor(network, cb);
        MONITORS.put(network.getNetId(), m);
        Parcel d = Parcel.obtain(), r = Parcel.obtain();
        try {
            d.writeInterfaceToken(CALLBACKS);
            d.writeStrongBinder(m);
            cb.transact(MONITOR_CREATED, d, r, 0);
            r.readException();
        } finally { d.recycle(); r.recycle(); }
        return true;
    }

    /** `cmd network_stack`: AOSP's service has no command that works without its IpClients (apf: "No active IpClient found") */
    @Override
    public int handleShellCommand(ParcelFileDescriptor in, ParcelFileDescriptor out, ParcelFileDescriptor err, String[] args) {
        PrintWriter pw = new PrintWriter(new FileOutputStream(err.getFileDescriptor()));
        pw.println("network_stack: no IpClient here, the desktop configures the networks: " + String.join(" ", args));
        pw.flush();
        return 255;
    }

    private static boolean version(int code, Parcel reply) {
        if (code == GET_INTERFACE_VERSION) { reply.writeNoException(); reply.writeInt(Integer.MAX_VALUE); return true; }
        if (code == GET_INTERFACE_HASH) { reply.writeNoException(); reply.writeString("notfrozen"); return true; }
        return false;
    }

    static void reevaluate(int netId) {
        Monitor m = MONITORS.get(netId);
        if (m != null && m.connected) m.report();
    }

    private final class Monitor extends Binder {
        final Network network;
        final IBinder cb;
        volatile boolean connected;
        volatile String portal;
        private BroadcastReceiver signIn;

        Monitor(Network network, IBinder cb) { this.network = network; this.cb = cb; }

        @Override
        protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code == INTERFACE_TRANSACTION) { reply.writeString(MONITOR); return true; }
            if (version(code, reply)) return true;
            data.enforceInterface(MONITOR);
            switch (code) {
                case FORCE_REEVALUATION:
                case NETWORK_CONNECTED:
                case NETWORK_CONNECTED_PARCEL:
                    connected = true;
                    report();
                    break;
                case NETWORK_DISCONNECTED:
                    connected = false;
                    MONITORS.remove(network.getNetId());
                    STATES.remove(network.getNetId());
                    handler.post(() -> signIn(null));
                    break;
                case LAUNCH_CAPTIVE_PORTAL_APP:
                    handler.post(this::launch);
                    break;
                default: break;
            }
            return true;
        }

        /** NetworkMonitorUtils.isValidationRequired for a network that is not the host's (a test network's agent) */
        private boolean validationRequired() {
            NetworkCapabilities nc = ctx.getSystemService(ConnectivityManager.class).getNetworkCapabilities(network);
            return nc == null || nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    || nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || nc.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
                    || nc.hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH) || nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET);
        }

        void report() {
            HostNetwork.State s = STATES.get(network.getNetId());
            int c = s == null ? 1 : s.connectivity;
            boolean portal = c == 2;
            boolean skipped = s == null && !validationRequired();
            int result = skipped ? VALIDATION_VALID | VALIDATION_SKIPPED : c == 4 || (c <= 0 && s.validated) ? VALIDATION_VALID : c == 3 ? VALIDATION_PARTIAL : 0;
            int probes = skipped ? 0 : PROBE_DNS | PROBE_HTTP | PROBE_HTTPS;
            int succeeded = result == VALIDATION_VALID ? probes : result == VALIDATION_PARTIAL || portal ? PROBE_DNS : 0;
            D.log("broker: net: network " + network + (skipped ? " not NetworkManager's, without internet" : " NetworkManager connectivity " + c) + " -> validation result " + result
                    + (portal ? " portal " + s.checkUri : ""));
            Parcel d = Parcel.obtain(), r = Parcel.obtain();
            try {
                d.writeInterfaceToken(CALLBACKS);   // notifyProbeStatusChanged(probesCompleted, probesSucceeded)
                d.writeInt(probes);
                d.writeInt(succeeded);
                cb.transact(PROBE_STATUS_CHANGED, d, r, 0);
                r.readException();
                d.recycle(); r.recycle(); d = Parcel.obtain(); r = Parcel.obtain();
                d.writeInterfaceToken(CALLBACKS);   // notifyNetworkTestedWithExtras(NetworkTestResultParcelable)
                d.writeInt(1);
                int start = d.dataPosition();
                d.writeInt(0);
                d.writeLong(System.currentTimeMillis());
                d.writeInt(result);
                d.writeInt(succeeded);
                d.writeInt(probes);
                d.writeString(portal ? s.checkUri : null); // redirectUrl: ConnectivityService marks the network CAPTIVE_PORTAL
                int end = d.dataPosition();
                d.setDataPosition(start);
                d.writeInt(end - start);
                d.setDataPosition(end);
                cb.transact(NETWORK_TESTED, d, r, 0);
                r.readException();
            } catch (RemoteException e) {
                D.warn("broker: net: network monitor callbacks: " + e);
            } finally { d.recycle(); r.recycle(); }
            String page = portal ? s.checkUri : null;
            this.portal = page;
            handler.post(() -> signIn(page));
        }

        /** ConnectivityService's sign-in notification while the network is behind a portal: shown once with a receiver of its click, as CaptivePortalState shows it, hidden when the portal or network is gone */
        private void signIn(String page) {
            if ((page != null) == (signIn != null)) return;
            Parcel d = Parcel.obtain(), r = Parcel.obtain();
            try {
                d.writeInterfaceToken(CALLBACKS);
                if (page != null) {
                    String action = ACTION_LAUNCH_CAPTIVE_PORTAL_APP + new java.util.Random().nextInt();
                    signIn = new BroadcastReceiver() {
                        @Override public void onReceive(Context c, Intent i) { if (action.equals(i.getAction())) launch(); }
                    };
                    ctx.registerReceiver(signIn, new IntentFilter(action), null, handler, Context.RECEIVER_NOT_EXPORTED);
                    d.writeString(action);
                    d.writeString(ctx.getPackageName());
                    cb.transact(SHOW_PROVISIONING, d, r, 0);
                } else {
                    ctx.unregisterReceiver(signIn);
                    signIn = null;
                    if (connected) cb.transact(HIDE_PROVISIONING, d, r, 0);
                }
                r.readException();
                D.log("broker: net: network " + network + " sign-in notification " + (page != null ? "shown" : "hidden"));
            } catch (RemoteException | RuntimeException e) {
                D.warn("broker: net: network " + network + " sign-in notification: " + e);
            } finally { d.recycle(); r.recycle(); }
        }

        /** The sign-in app for the portal's page, started as NetworkMonitor starts it */
        private void launch() {
            String page = portal;
            if (page == null) { D.log("broker: net: network " + network + " sign-in: no portal"); return; }
            Bundle x = new Bundle();
            x.putParcelable(ConnectivityManager.EXTRA_NETWORK, network);
            x.putString(ConnectivityManager.EXTRA_CAPTIVE_PORTAL_URL, page);
            try {
                ctx.getSystemService(ConnectivityManager.class).startCaptivePortalApp(network, x);
                D.log("broker: net: network " + network + " sign-in app started for " + page);
            } catch (RuntimeException e) {
                D.warn("broker: net: network " + network + " sign-in app: " + e);
            }
        }
    }
}
