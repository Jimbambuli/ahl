package ahl;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.ConnectivityManager;
import android.net.Network;
import android.os.Binder;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Parcel;
import android.os.RemoteException;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The "network_stack" service ConnectivityService waits for before a NetworkAgent counts as registered
 * (ConnectivityService.handleRegisterNetworkAgent: makeNetworkMonitor, then EVENT_REGISTER_NETWORK_AGENT on
 * onNetworkMonitorCreated). Named exception (AHL draft 7.2 §7 c, decision of 7.12.): AOSP's NetworkStack is an app of its own
 * that probes each network over sockets bound and marked by netd, which a sandbox without CAP_NET_ADMIN cannot do; the
 * desktop's NetworkManager has checked the connectivity already, so each network's monitor reports NetworkManager's result
 * for it: FULL valid, LIMITED partial, PORTAL a captive portal, NONE invalid; UNKNOWN (checking off, or no NetworkManager)
 * valid when the network reaches the internet (HostNetwork's rule). A portal's redirect URL is NetworkManager's connectivity
 * check URI: NetworkManager does not publish the portal's login page, and the portal redirects that URI to it.
 * Behind a portal the monitor does what NetworkMonitor's CaptivePortalState does: ConnectivityService shows its sign-in
 * notification (showProvisioningNotification with a broadcast to a receiver of this monitor; hidden again when the portal
 * is gone), and the notification's click or launchCaptivePortalApp (ConnectivityManager.startCaptivePortalApp of Settings)
 * starts the sign-in app the way NetworkMonitor starts it: ConnectivityService's startCaptivePortalApp with the network and
 * the page (ACTION_CAPTIVE_PORTAL_SIGN_IN). The world has no CaptivePortalLogin: the desktop signs in (owner 17.12.2026),
 * AhlDesktopFiles' "Desktop application" opens the page in the desktop's browser (OpenURI). Whether the login worked is
 * NetworkManager's next check, which reaches ConnectivityService as a new result.
 * Raw transactions of networkstack-aidl-interfaces: INetworkStackConnector, INetworkMonitor, INetworkMonitorCallbacks.
 */
final class NetworkStack extends Binder {
    static final String CONNECTOR = "android.net.INetworkStackConnector", MONITOR = "android.net.INetworkMonitor",
            CALLBACKS = "android.net.INetworkMonitorCallbacks";
    // INetworkStackConnector.makeNetworkMonitor; INetworkMonitor forceReevaluation, notifyNetworkConnected,
    // notifyNetworkDisconnected, notifyNetworkConnectedParcel; INetworkMonitorCallbacks onNetworkMonitorCreated,
    // notifyProbeStatusChanged, notifyNetworkTestedWithExtras
    // INetworkMonitor launchCaptivePortalApp; INetworkMonitorCallbacks showProvisioningNotification, hideProvisioningNotification
    static final int MAKE_NETWORK_MONITOR = FIRST_CALL_TRANSACTION + 1, FORCE_REEVALUATION = FIRST_CALL_TRANSACTION + 4,
            NETWORK_CONNECTED = FIRST_CALL_TRANSACTION + 7, NETWORK_DISCONNECTED = FIRST_CALL_TRANSACTION + 8,
            NETWORK_CONNECTED_PARCEL = FIRST_CALL_TRANSACTION + 11, MONITOR_CREATED = FIRST_CALL_TRANSACTION,
            PROBE_STATUS_CHANGED = FIRST_CALL_TRANSACTION + 5, NETWORK_TESTED = FIRST_CALL_TRANSACTION + 6,
            LAUNCH_CAPTIVE_PORTAL_APP = FIRST_CALL_TRANSACTION + 1, SHOW_PROVISIONING = FIRST_CALL_TRANSACTION + 3,
            HIDE_PROVISIONING = FIRST_CALL_TRANSACTION + 4;
    /** NetworkMonitor's action of its sign-in notification's broadcast (with a random number) */
    static final String ACTION_LAUNCH_CAPTIVE_PORTAL_APP = "android.net.netmon.launchCaptivePortalApp";
    static final int GET_INTERFACE_VERSION = 16777214, GET_INTERFACE_HASH = 16777213;
    // NetworkMonitorUtils / INetworkMonitor: validation results and probes
    static final int VALIDATION_VALID = 0x01, VALIDATION_PARTIAL = 0x02, PROBE_DNS = 0x04, PROBE_HTTP = 0x08, PROBE_HTTPS = 0x10;

    /** The host's state of each network by netId, as its agent registered it (NetworkAgents). */
    static final Map<Integer, HostNetwork.State> STATES = new ConcurrentHashMap<>();
    private static final Map<Integer, Monitor> MONITORS = new ConcurrentHashMap<>();
    private final Context ctx;
    private final Handler handler;   // the monitors' sign-in side, off ConnectivityService's thread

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
        data.enforceInterface(CONNECTOR);
        if (code != MAKE_NETWORK_MONITOR) {   // makeDhcpServer, makeIpClient, fetchIpMemoryStore, allowTestUid: no DHCP, no IpClient here
            D.warn("broker: net: network_stack code " + code + " not served");
            return true;
        }
        Network network = data.readInt() != 0 ? Network.CREATOR.createFromParcel(data) : null;
        data.readString();   // the agent's name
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

    private static boolean version(int code, Parcel reply) {
        if (code == GET_INTERFACE_VERSION) { reply.writeNoException(); reply.writeInt(Integer.MAX_VALUE); return true; }
        if (code == GET_INTERFACE_HASH) { reply.writeNoException(); reply.writeString("notfrozen"); return true; }
        return false;
    }

    /** NetworkManager's result again for the network netId (its state changed), if its monitor knows it is connected. */
    static void reevaluate(int netId) {
        Monitor m = MONITORS.get(netId);
        if (m != null && m.connected) m.report();
    }

    private final class Monitor extends Binder {
        final Network network;
        final IBinder cb;
        volatile boolean connected;
        volatile String portal;              // the page of the portal the last result named, or null
        private BroadcastReceiver signIn;    // while ConnectivityService shows the sign-in notification (on handler)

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
                default: break;   // start, the sign-in app's answer, private DNS, DNS responses, LinkProperties and capabilities
            }
            return true;
        }

        void report() {
            HostNetwork.State s = STATES.get(network.getNetId());
            int c = s == null ? 1 : s.connectivity;
            boolean portal = c == 2;
            int result = c == 4 || (c <= 0 && s.validated) ? VALIDATION_VALID : c == 3 ? VALIDATION_PARTIAL : 0;
            int probes = PROBE_DNS | PROBE_HTTP | PROBE_HTTPS;
            int succeeded = result == VALIDATION_VALID ? probes : result == VALIDATION_PARTIAL || portal ? PROBE_DNS : 0;
            D.log("broker: net: network " + network + " NetworkManager connectivity " + c + " -> validation result " + result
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
                d.writeLong(System.currentTimeMillis());   // timestampMillis
                d.writeInt(result);                        // result
                d.writeInt(succeeded);                     // probesSucceeded
                d.writeInt(probes);                        // probesAttempted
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

        /** ConnectivityService's sign-in notification while the network is behind a portal (page): shown once with a
         *  receiver of its click, as CaptivePortalState shows it, hidden when the portal is gone or the network goes */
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

        /** The sign-in app for the portal's page, started as NetworkMonitor starts it (CMD_LAUNCH_CAPTIVE_PORTAL_APP) */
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
