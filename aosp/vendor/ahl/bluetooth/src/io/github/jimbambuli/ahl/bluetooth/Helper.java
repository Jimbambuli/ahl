package io.github.jimbambuli.ahl.bluetooth;

import ahl.bluetooth.IBluetoothHelper;
import ahl.bluetooth.IBluetoothHelperCallback;

import android.os.Handler;
import android.os.IBinder;
import android.os.RemoteException;
import android.util.Log;
import android.util.SparseArray;

import java.util.function.Consumer;

/**
 * The stack app's side of the Bluetooth helper: the service ahl.bluetooth hands the protocol's messages on to it and
 * back (vendor/ahl/hal/bluetooth). Everything of it runs on the handler's thread.
 */
public final class Helper {
    private static final String TAG = "AhlBluetooth";
    public static final String SERVICE = "ahl.bluetooth";

    /** The helper's events, and its end */
    interface Listener {
        void onEvent(Protocol.Message event);
        /** The event that comes with a descriptor (PROFILE_CONNECTION): socket is the listener's to close */
        void onConnection(Protocol.Message event, android.os.ParcelFileDescriptor socket);
        /** The service ended: the open requests were answered with -ENETDOWN before */
        void onGone();
    }

    static final int ENETDOWN = -100;

    private final Handler mHandler;
    private final Listener mListener;
    private final SparseArray<Consumer<Protocol.Message>> mPending = new SparseArray<>();
    private IBluetoothHelper mService;
    private int mSeq;

    private final IBluetoothHelperCallback mCallback = new IBluetoothHelperCallback.Stub() {
        @Override public void onMessage(byte[] message) { mHandler.post(() -> received(message)); }
        @Override public void onConnection(byte[] message, android.os.ParcelFileDescriptor socket) {
            mHandler.post(() -> {
                try { mListener.onConnection(new Protocol.Message(message), socket); }
                catch (IllegalArgumentException e) { Log.e(TAG, "helper: " + e.getMessage()); StackService.close(socket); }
            });
        }
    };
    private final IBinder.DeathRecipient mDeath;

    Helper(Handler handler, Listener listener) {
        mHandler = handler;
        mListener = listener;
        mDeath = () -> handler.post(this::gone);
    }

    private static java.util.function.Supplier<IBinder> sLookup;

    /**
     * How this process finds the service ahl.bluetooth: the service manager is no API of a module (which this code is
     * built against, as the Bluetooth app's sources in it), so the app's own class gives the lookup (StackApplication).
     */
    public static void setServiceLookup(java.util.function.Supplier<IBinder> lookup) { sLookup = lookup; }

    /** The service ahl.bluetooth; it starts with the first who asks for it. Null: the world has none */
    static IBluetoothHelper service() { return IBluetoothHelper.Stub.asInterface(sLookup.get()); }

    /** This process is the helper's client from now on. False: no service */
    boolean open() {
        try {
            IBluetoothHelper service = service();
            if (service == null) return false;
            service.asBinder().linkToDeath(mDeath, 0);
            service.open(mCallback);
            mService = service;
            return true;
        } catch (RemoteException | RuntimeException e) {
            Log.e(TAG, "no Bluetooth helper", e);
            return false;
        }
    }

    /** The session with the helper ends */
    void close() {
        IBluetoothHelper service = mService;
        if (service == null) return;
        mService = null;
        service.asBinder().unlinkToDeath(mDeath, 0);
        try { service.close(); } catch (RemoteException | RuntimeException e) { Log.w(TAG, "close", e); }
        fail();
    }

    /** A request; its reply (status 0 or -errno; ENETDOWN also without a service) comes to reply on the handler's thread */
    void request(int type, Consumer<Protocol.Message> reply, byte... body) {
        int seq = ++mSeq == -1 || mSeq == 0 ? (mSeq = 1) : mSeq;
        mPending.put(seq, reply);
        try {
            if (mService == null) throw new RemoteException("no session");
            mService.send(Protocol.request(type, seq, body));
        } catch (RemoteException | RuntimeException e) {
            Log.w(TAG, "request " + type + ": " + e);
            mHandler.post(() -> answer(seq, type, ENETDOWN));
        }
    }

    private void answer(int seq, int type, int status) {
        Consumer<Protocol.Message> reply = mPending.get(seq);
        if (reply == null) return;
        mPending.remove(seq);
        byte[] m = Protocol.request(type, seq);
        java.nio.ByteBuffer.wrap(m).order(java.nio.ByteOrder.LITTLE_ENDIAN).putInt(8, status);
        reply.accept(new Protocol.Message(m));
    }

    private void received(byte[] bytes) {
        Protocol.Message m;
        try { m = new Protocol.Message(bytes); } catch (IllegalArgumentException e) { Log.e(TAG, "helper: " + e.getMessage()); return; }
        if (m.seq == 0) { mListener.onEvent(m); return; }
        Consumer<Protocol.Message> reply = mPending.get(m.seq);
        if (reply == null) return;   // a reply to a session before this one
        mPending.remove(m.seq);
        reply.accept(m);
    }

    private void fail() {
        SparseArray<Consumer<Protocol.Message>> pending = mPending.clone();
        for (int i = 0; i < pending.size(); i++) answer(pending.keyAt(i), 0, ENETDOWN);
    }

    private void gone() {
        if (mService == null) return;
        Log.e(TAG, "the service " + SERVICE + " ended");
        mService = null;
        fail();
        mListener.onGone();
    }
}
