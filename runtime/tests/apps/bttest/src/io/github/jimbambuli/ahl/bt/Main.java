package io.github.jimbambuli.ahl.bt;

import android.app.Activity;
import android.app.PendingIntent;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.*;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.ParcelUuid;
import android.os.Process;
import java.io.IOException;
import java.util.*;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.TimeUnit;

/** Bluetooth as apps see it (public SDK); extra "url": commands run in turn. Results as "BT ..." lines. */
public class Main extends Activity {
    static void log(String s) { System.err.println("BT " + s); }
    /** The LE device: the fake BlueZ's (bt.sh) or the extra "le" (bt-hardware.sh). */
    static String LE = "C0:00:00:00:00:01";
    /** The BR/EDR device: the fake BlueZ's or the extra "classic". */
    static String CLASSIC = "00:00:00:00:00:02";
    static final String GONE = "00:00:00:00:00:99";
    static final UUID SPP = u(0x1101), HEART = u(0x180d), RATE = u(0x2a37), CCCD = u(0x2902), OWN = UUID.fromString("12345678-0000-4000-8000-000000000001"),
            OWN_CHAR = UUID.fromString("12345678-0000-4000-8000-000000000002"), SECRET = UUID.fromString("12345678-0000-4000-8000-000000000003");
    static UUID u(int x) { return UUID.fromString(String.format("%08x-0000-1000-8000-00805f9b34fb", x)); }
    BluetoothManager bm; BluetoothAdapter ad; Handler h = new Handler();
    static boolean registered;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        bm = getApplicationContext().getSystemService(BluetoothManager.class); ad = bm == null ? null : bm.getAdapter();
        commands();
    }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); setIntent(i); commands(); }
    void commands() {
        String cmd = getIntent().getStringExtra("url"), le = getIntent().getStringExtra("le"), classic = getIntent().getStringExtra("classic");
        if (le != null) LE = le;
        if (classic != null) CLASSIC = classic;
        log(getPackageName() + " pid " + Process.myPid() + " cmd " + cmd);
        new Thread(() -> {
            for (String c : cmd == null ? new String[0] : cmd.split(",")) {
                try { run(c); } catch (Throwable e) { log(c + " FAILED " + e); }
                log("done " + c);
            }
        }).start();
    }
    void run(String c) throws Exception {
        if (c.matches("tone[0-9]+")) { Audio.tone(Integer.parseInt(c.substring(4))); return; }
        if (c.matches("vol[0-9]+")) {  // media volume (STREAM_MUSIC) to that index
            android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
            am.setStreamVolume(android.media.AudioManager.STREAM_MUSIC, Integer.parseInt(c.substring(3)), 0);
            log("vol now " + am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) + "/" + am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC));
            return;
        }
        if (c.matches("tone[0-9]+at[0-9]+")) {
            String[] v = c.substring(4).split("at"); Audio.tone(this, Integer.parseInt(v[0]), Integer.parseInt(v[1])); return;
        }
        switch (c) {
            case "state": state(); break;
            case "perm": perm(); break;
            case "recv": if (!registered) recv(); registered = true; break;
            case "disc": log("startDiscovery " + ad.startDiscovery()); break;
            case "cancel": log("cancelDiscovery " + ad.cancelDiscovery()); break;
            case "scan": scan(); break;
            case "scanall": scan(false); break;
            case "timeout3000": deviceConfig("3000"); break;  // stack scan timeout (WRITE_DEVICE_CONFIG, a system API)
            case "timeoutdel": deviceConfig(null); break;
            case "scanstop": if (cb != null) ad.getBluetoothLeScanner().stopScan(cb); break;
            case "scanpi": log("scanpi " + ad.getBluetoothLeScanner().startScan(null, null, pi())); break;
            case "pistop": ad.getBluetoothLeScanner().stopScan(pi()); break;
            case "gatt": gatt(false); break;
            case "gattkeep": gatt(true); break;
            case "gattgone": gattGone(); break;
            case "auto": ad.getRemoteDevice(LE).connectGatt(this, true, new BluetoothGattCallback() {
                @Override public void onConnectionStateChange(BluetoothGatt g, int status, int state) { log("auto state " + status + " " + state); } }); break;
            case "bond": log("createBond " + ad.getRemoteDevice(CLASSIC).createBond()); break;
            case "unbond": log("removeBond " + BluetoothDevice.class.getMethod("removeBond").invoke(ad.getRemoteDevice(CLASSIC))); break;
            case "unbondle": log("removeBond le " + BluetoothDevice.class.getMethod("removeBond").invoke(ad.getRemoteDevice(LE)) + " state " + ad.getRemoteDevice(LE).getBondState()); break;
            case "bondgone": log("createBond gone " + ad.getRemoteDevice(GONE).createBond()); break;
            case "bondle": log("createBond le " + ad.getRemoteDevice(LE).createBond()); break;
            case "pin": pin(); break;
            case "relay": relay(); break;
            case "foreign": foreign(); break;
            case "spp": spp(SPP, true); break;
            case "sppinsecure": spp(SPP, false); break;
            case "sppfail": spp(u(0x1199), true); break;
            case "sppclose": sppClose(); break;
            case "nosock": noSocket(); break;
            case "advset": advSet(); break;
            case "serverother": serverOther(); break;
            case "serverclose": gs.close(); log("server closed"); break;
            case "srv": srv(); break;
            case "adv": adv(); break;
            case "advstop": ad.getBluetoothLeAdvertiser().stopAdvertising(ac); break;
            case "server": server(); break;
            case "le": le(); break;
            case "hid": hid(); break;
            case "cdm": cdm(); break;
            case "cdmlist": cdm(new android.companion.AssociationRequest.Builder().addDeviceFilter(new android.companion.BluetoothDeviceFilter.Builder().setNamePattern(java.util.regex.Pattern.compile("Stranger")).build()).build()); break;
            case "cdmone": cdm(new android.companion.AssociationRequest.Builder().setSingleDevice(true).addDeviceFilter(new android.companion.BluetoothDeviceFilter.Builder().setAddress("C0:00:00:00:00:04").build()).build()); break;
            case "cdmmine": cdmMine(); break;
            case "vdm": vdm(); break;
            case "hidend": if (hidp != null) log("hid unregister " + hidp.unregisterApp()); break;
            case "enable": runOnUiThread(() -> startActivityForResult(new Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE), 1)); break;
            case "discoverable": runOnUiThread(() -> startActivityForResult(new Intent(BluetoothAdapter.ACTION_REQUEST_DISCOVERABLE).putExtra(BluetoothAdapter.EXTRA_DISCOVERABLE_DURATION, 120), 2)); break;
            case "legacy": log("legacy enable " + ad.enable() + " disable " + ad.disable()); break;
            case "legacyon": log("legacy enable " + ad.enable()); break;
            case "ble": log("enableBLE " + BluetoothAdapter.class.getMethod("enableBLE").invoke(ad)); break;  // @SystemApi, of the Bluetooth uid
            case "bleoff": log("disableBLE " + BluetoothAdapter.class.getMethod("disableBLE").invoke(ad)); break;
            case "reach": reach(); break;
            case "audio": Audio.state(this); break;
            case "audiowatch": Audio.watch(this); break;
            case "tone": Audio.tone(3000); break;
            case "ask": Audio.ask(this); break;
            case "meta": meta(); break;
            case "serverconnect": log("server connect " + gs.connect(ad.getRemoteDevice(LE), false)); break;
            case "servercancel": gs.cancelConnection(ad.getRemoteDevice(LE)); log("server cancel"); break;
            case "kill": Process.killProcess(Process.myPid()); break;
            case "finish": runOnUiThread(this::finish); break;
            default: Thread.sleep(Integer.parseInt(c));
        }
    }
    @Override protected void onActivityResult(int req, int res, Intent d) {
        Object dev = d == null ? null : d.getParcelableExtra(android.companion.CompanionDeviceManager.EXTRA_DEVICE, Object.class);
        log("result " + req + " " + res + (dev instanceof BluetoothDevice ? " device " + ((BluetoothDevice) dev).getAddress() : ""));
    }

    /** A device's metadata (system API, Bluetooth uid only): set, read back, and what an earlier run kept. */
    void meta() throws Exception {
        BluetoothDevice d = ad.getRemoteDevice(LE);
        java.lang.reflect.Method get = BluetoothDevice.class.getMethod("getMetadata", int.class), set = BluetoothDevice.class.getMethod("setMetadata", int.class, byte[].class);
        byte[] before = (byte[]) get.invoke(d, 1);
        log("meta before " + (before == null ? "null" : new String(before)));
        log("meta set " + set.invoke(d, 1, "Model 7".getBytes()) + " get " + new String((byte[]) get.invoke(d, 1)) + " other " + get.invoke(d, 2));
    }

    interface X { Object run() throws Exception; }
    void try_(String n, X x) { String r; try { r = String.valueOf(x.run()); } catch (Throwable e) { r = e.getClass().getSimpleName() + " " + e.getMessage(); } log("try " + n + " = " + r); }

    static List<String> addresses(List<BluetoothDevice> l) { List<String> r = new ArrayList<>(); for (BluetoothDevice d : l) r.add(d.getAddress()); return r; }
    static String address(BluetoothDevice d) { return d == null ? "null" : d.getAddress(); }
    void state() throws Exception {
        PackageManager pm = getPackageManager();
        log("features " + pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH) + " " + pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE) + " adapter " + (ad != null));
        if (ad == null) return;
        log("state " + ad.getState() + " enabled " + ad.isEnabled());
        PackageInfo pi = pm.getPackageInfo(getPackageName(), PackageManager.GET_PERMISSIONS);
        for (int i = 0; i < pi.requestedPermissions.length; i++) if (pi.requestedPermissions[i].contains("BLUETOOTH_"))
            log("permission " + pi.requestedPermissions[i].substring(19) + " granted " + ((pi.requestedPermissionsFlags[i] & 2) != 0) + " neverForLocation " + ((pi.requestedPermissionsFlags[i] & PackageInfo.REQUESTED_PERMISSION_NEVER_FOR_LOCATION) != 0));
        try_("name", ad::getName);
        try_("address", ad::getAddress);
        try_("scanmode", ad::getScanMode);
        try_("bonded", () -> { List<String> l = new ArrayList<>(); for (BluetoothDevice d : ad.getBondedDevices()) l.add(d.getAddress() + " " + d.getName() + " type " + d.getType() + " class " + d.getBluetoothClass() + " bond " + d.getBondState() + " uuids " + (d.getUuids() == null ? 0 : d.getUuids().length)); return l; });
        try_("le", () -> ad.isMultipleAdvertisementSupported() + " 2m " + ad.isLe2MPhySupported() + " coded " + ad.isLeCodedPhySupported() + " batch " + ad.isOffloadedScanBatchingSupported() + " max " + ad.getLeMaximumAdvertisingDataLength());
        try_("gattdevices", () -> bm.getConnectedDevices(BluetoothProfile.GATT));
        for (int p : new int[] {BluetoothProfile.A2DP, BluetoothProfile.HEADSET}) {
            java.util.concurrent.BlockingQueue<BluetoothProfile> q = new java.util.concurrent.ArrayBlockingQueue<>(1);  // the listener may be called before the poll
            try_("proxy " + p, () -> ad.getProfileProxy(this, new BluetoothProfile.ServiceListener() {
                @Override public void onServiceConnected(int n, BluetoothProfile x) { q.offer(x); }
                @Override public void onServiceDisconnected(int n) {}
            }, p));
            BluetoothProfile x = q.poll(5, TimeUnit.SECONDS);
            try_("profile " + p, () -> addresses(x.getConnectedDevices()) + (p == BluetoothProfile.A2DP && !x.getConnectedDevices().isEmpty() ? " playing " + ((BluetoothA2dp) x).isA2dpPlaying(x.getConnectedDevices().get(0)) : ""));
        }
        try_("profilestate", () -> ad.getProfileConnectionState(BluetoothProfile.A2DP));
    }
    BluetoothProfile proxy(int p) throws Exception {
        java.util.concurrent.BlockingQueue<BluetoothProfile> q = new java.util.concurrent.ArrayBlockingQueue<>(1);  // the listener may be called before the poll
        log("proxy " + p + " " + ad.getProfileProxy(this, new BluetoothProfile.ServiceListener() {
            @Override public void onServiceConnected(int n, BluetoothProfile x) { q.offer(x); }
            @Override public void onServiceDisconnected(int n) {}
        }, p));
        return q.poll(5, TimeUnit.SECONDS);
    }
    void le() throws Exception {
        log("le supported " + ad.isLeAudioSupported() + " source " + ad.isLeAudioBroadcastSourceSupported() + " assistant " + ad.isLeAudioBroadcastAssistantSupported());
        BluetoothLeAudio la = (BluetoothLeAudio) proxy(BluetoothProfile.LE_AUDIO);
        try_("leaudio", () -> { List<String> l = new ArrayList<>(); for (BluetoothDevice d : la.getConnectedDevices()) l.add(d.getAddress() + " group " + la.getGroupId(d) + " lead " + address(la.getConnectedGroupLeadDevice(la.getGroupId(d))) + " state " + la.getConnectionState(d)); return l; });
        BluetoothHearingAid ha = (BluetoothHearingAid) proxy(BluetoothProfile.HEARING_AID);
        try_("hearingaid", () -> addresses(ha.getConnectedDevices()));
        try_("profilestate le", () -> ad.getProfileConnectionState(BluetoothProfile.LE_AUDIO));
    }
    void cdm() { cdm(new android.companion.AssociationRequest.Builder().addDeviceFilter(new android.companion.BluetoothDeviceFilter.Builder().build()).build()); }
    void cdm(android.companion.AssociationRequest r) {
        android.companion.CompanionDeviceManager m = getSystemService(android.companion.CompanionDeviceManager.class);
        log("cdm " + (m != null) + " associations " + m.getMyAssociations().size());
        m.associate(r, Runnable::run, new android.companion.CompanionDeviceManager.Callback() {
            @Override public void onAssociationPending(IntentSender s) {
                log("cdm pending");
                runOnUiThread(() -> { try { startIntentSenderForResult(s, 3, null, 0, 0, 0); } catch (IntentSender.SendIntentException e) { log("cdm " + e); } });
            }
            @Override public void onAssociationCreated(android.companion.AssociationInfo a) { log("cdm created " + a.getDeviceMacAddress()); }
            @Override public void onFailure(CharSequence e) { log("cdm failure " + e); }
        });
    }
    void cdmMine() {
        android.companion.CompanionDeviceManager m = getSystemService(android.companion.CompanionDeviceManager.class);
        List<String> l = new ArrayList<>();
        for (android.companion.AssociationInfo a : m.getMyAssociations()) l.add(String.valueOf(a.getDeviceMacAddress()));
        java.util.Collections.sort(l);
        log("cdm mine " + l);
        for (android.companion.AssociationInfo a : m.getMyAssociations()) m.disassociate(a.getId());
        log("cdm mine after " + m.getMyAssociations().size());
    }
    void vdm() {
        android.companion.virtual.VirtualDeviceManager v = getSystemService(android.companion.virtual.VirtualDeviceManager.class);
        log("vdm " + (v != null) + (v != null ? " devices " + v.getVirtualDevices().size() : "") + " id " + getDeviceId());
        getSystemService(android.media.AudioManager.class).playSoundEffect(android.media.AudioManager.FX_KEY_CLICK);
        log("vdm sound");
    }
    static BluetoothHidDevice hidp;
    void hid() throws Exception {
        hidp = (BluetoothHidDevice) proxy(BluetoothProfile.HID_DEVICE);
        byte[] keyboard = {0x05, 0x01, 0x09, 0x06, (byte) 0xa1, 0x01, 0x05, 0x07, 0x19, (byte) 0xe0, 0x29, (byte) 0xe7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, (byte) 0x95, 0x08,
                (byte) 0x81, 0x02, (byte) 0x95, 0x01, 0x75, 0x08, (byte) 0x81, 0x01, (byte) 0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x25, 0x65, 0x05, 0x07, 0x19, 0x00, 0x29, 0x65,
                (byte) 0x81, 0x00, (byte) 0x95, 0x01, 0x75, 0x08, (byte) 0x91, 0x02, (byte) 0xc0};
        BluetoothHidDeviceAppSdpSettings sdp = new BluetoothHidDeviceAppSdpSettings("Keyboard", "Testkeyboard", "AHL", BluetoothHidDevice.SUBCLASS1_KEYBOARD, keyboard);
        log("hid register " + hidp.registerApp(sdp, null, null, Runnable::run, new BluetoothHidDevice.Callback() {
            @Override public void onAppStatusChanged(BluetoothDevice d, boolean registered) { log("hid app " + registered); }
            @Override public void onConnectionStateChanged(BluetoothDevice d, int state) {
                log("hid state " + d.getAddress() + " " + state);
                if (state == BluetoothProfile.STATE_CONNECTED) log("hid sent " + hidp.sendReport(d, 0, new byte[] {0, 0, 4, 0, 0, 0, 0, 0}) + " connected " + addresses(hidp.getConnectedDevices()));
            }
            @Override public void onGetReport(BluetoothDevice d, byte type, byte id, int size) { log("hid get " + type + " " + id + " " + size + " reply " + hidp.replyReport(d, type, id, new byte[] {0, 0, 0, 0, 0, 0, 0, 0})); }
            @Override public void onSetProtocol(BluetoothDevice d, byte protocol) { log("hid protocol " + protocol); }
            @Override public void onInterruptData(BluetoothDevice d, byte id, byte[] data) { log("hid data " + id + " " + Arrays.toString(data)); }
            @Override public void onVirtualCableUnplug(BluetoothDevice d) { log("hid unplug " + d.getAddress()); }
        }));
    }
    /** What of the desktop's Bluetooth an app reaches beyond the API: the extra "paths" (system bus) and the stack helper's service. */
    void reach() {
        for (String p : getIntent().getStringExtra("paths").split(":")) log("reach " + p + " " + new java.io.File(p).exists());
        try_("reach service", () -> Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "ahl.bluetooth"));
    }
    void pin() {
        BluetoothDevice d = ad.getRemoteDevice(CLASSIC);
        log("bond state " + d.getBondState());
        try_("setPin", () -> d.setPin(new byte[] {'0', '0', '0', '0'}));
        try_("setPairingConfirmation", () -> d.setPairingConfirmation(true));
    }
    /** As an app of the Bluetooth uid (platform-signed, bt.sh): the stack helper's binder, handed to an app of another uid. */
    void relay() throws Exception {
        android.os.IBinder b = (android.os.IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "ahl.bluetooth");
        Bundle e = new Bundle();
        e.putBinder("helper", b);
        log("relay uid " + Process.myUid() + " service " + (b != null));
        startActivity(new Intent().setClassName("io.github.jimbambuli.ahl.bt", Main.class.getName()).putExtra("url", "foreign").putExtra("binder", e).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    }
    void foreign() {
        android.os.IBinder b = getIntent().getBundleExtra("binder").getBinder("helper");
        android.os.Parcel d = android.os.Parcel.obtain(), r = android.os.Parcel.obtain();
        d.writeInterfaceToken("ahl.bluetooth.IBluetoothHelper");
        try_("foreign uid " + Process.myUid(), () -> { b.transact(android.os.IBinder.FIRST_CALL_TRANSACTION + 2, d, r, 0); r.readException(); return "taken"; });
    }
    void perm() {
        for (int p : new int[] {0, 3}) try_("socket " + p, () -> android.system.Os.socket(31 /* AF_BLUETOOTH */, p == 0 ? android.system.OsConstants.SOCK_SEQPACKET : android.system.OsConstants.SOCK_STREAM, p));
        try_("getName", ad::getName);
        try_("bonded", ad::getBondedDevices);
        try_("startDiscovery", ad::startDiscovery);
        try_("isDiscovering", ad::isDiscovering);
        try_("scan", () -> { ad.getBluetoothLeScanner().startScan(new ScanCallback() {}); return "ok"; });
        try_("gatt", () -> ad.getRemoteDevice(LE).connectGatt(this, false, new BluetoothGattCallback() {}));
        try_("socket", () -> { ad.getRemoteDevice(CLASSIC).createRfcommSocketToServiceRecord(SPP).connect(); return "ok"; });
        try_("listen", () -> ad.listenUsingRfcommWithServiceRecord("x", SPP));
        try_("advertise", () -> { ad.getBluetoothLeAdvertiser().startAdvertising(new AdvertiseSettings.Builder().build(), new AdvertiseData.Builder().build(), new AdvertiseCallback() {}); return "ok"; });
        try_("bond", () -> ad.getRemoteDevice(CLASSIC).createBond());
        try_("server", () -> bm.openGattServer(this, new BluetoothGattServerCallback() {}));
    }
    void recv() {
        IntentFilter f = new IntentFilter();
        for (String a : new String[] {BluetoothAdapter.ACTION_STATE_CHANGED, BluetoothAdapter.ACTION_DISCOVERY_STARTED, BluetoothAdapter.ACTION_DISCOVERY_FINISHED, BluetoothAdapter.ACTION_LOCAL_NAME_CHANGED,
                BluetoothAdapter.ACTION_SCAN_MODE_CHANGED, BluetoothAdapter.ACTION_CONNECTION_STATE_CHANGED, BluetoothDevice.ACTION_FOUND, BluetoothDevice.ACTION_ACL_CONNECTED, BluetoothDevice.ACTION_ACL_DISCONNECTED,
                BluetoothDevice.ACTION_BOND_STATE_CHANGED, BluetoothDevice.ACTION_NAME_CHANGED, BluetoothDevice.ACTION_UUID, BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED, BluetoothHeadset.ACTION_CONNECTION_STATE_CHANGED,
                BluetoothLeAudio.ACTION_LE_AUDIO_CONNECTION_STATE_CHANGED, BluetoothHearingAid.ACTION_CONNECTION_STATE_CHANGED, BluetoothHidDevice.ACTION_CONNECTION_STATE_CHANGED}) f.addAction(a);
        Set<String> once = new HashSet<>();
        getApplicationContext().registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                StringBuilder s = new StringBuilder("recv " + i.getAction().replaceAll(".*\\.(action|profile\\.action)\\.(LE_AUDIO_)?", "") + (i.getAction().contains("a2dp") ? " a2dp" : i.getAction().contains("headset") ? " headset" : i.getAction().contains("LE_AUDIO") ? " leaudio"
                        : i.getAction().contains("hearingaid") ? " hearingaid" : i.getAction().contains("hiddevice") ? " hiddevice" : ""));
                BluetoothDevice d = i.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE);
                if (d != null) s.append(" ").append(d.getAddress());
                for (String k : new String[] {BluetoothAdapter.EXTRA_PREVIOUS_STATE, BluetoothAdapter.EXTRA_STATE, BluetoothProfile.EXTRA_PREVIOUS_STATE, BluetoothProfile.EXTRA_STATE, BluetoothDevice.EXTRA_PREVIOUS_BOND_STATE, BluetoothDevice.EXTRA_BOND_STATE, "android.bluetooth.device.extra.REASON"})
                    if (i.hasExtra(k)) s.append(" ").append(i.getIntExtra(k, -1));
                if (i.hasExtra(BluetoothDevice.EXTRA_NAME)) s.append(" name ").append(i.getStringExtra(BluetoothDevice.EXTRA_NAME));
                if (i.hasExtra(BluetoothDevice.EXTRA_RSSI)) s.append(" rssi ").append(i.getShortExtra(BluetoothDevice.EXTRA_RSSI, (short) 0)).append(" class ").append((Object) i.getParcelableExtra(BluetoothDevice.EXTRA_CLASS));
                if (!i.getAction().equals(BluetoothDevice.ACTION_FOUND) || once.add(String.valueOf(d))) log(s.toString());
            }
        }, f);
        log("receiver");
    }
    void deviceConfig(String value) throws Exception {
        Class<?> dc = Class.forName("android.provider.DeviceConfig");
        Object r = value != null ? dc.getMethod("setProperty", String.class, String.class, String.class, boolean.class).invoke(null, "bluetooth", "scan_timeout_millis", value, false)
                : dc.getMethod("deleteProperty", String.class, String.class).invoke(null, "bluetooth", "scan_timeout_millis");
        log("deviceconfig scan_timeout_millis " + value + " " + r);
    }
    static ScanCallback cb;
    void scan() { scan(true); }
    void scan(boolean filtered) {
        Set<String> seen = new HashSet<>();
        cb = new ScanCallback() {
            @Override public void onScanResult(int type, ScanResult r) {
                if (seen.add(r.getDevice().getAddress())) log("scan " + r.getDevice().getAddress() + " rssi " + r.getRssi() + " name " + r.getScanRecord().getDeviceName() + " uuids " + r.getScanRecord().getServiceUuids()
                        + " manufacturer " + Arrays.toString(r.getScanRecord().getManufacturerSpecificData(0x1234)) + " data " + Arrays.toString(r.getScanRecord().getServiceData(new ParcelUuid(HEART))) + " type " + type + " legacy " + r.isLegacy());
            }
            @Override public void onScanFailed(int e) { log("scan failed " + e); }
        };
        ad.getBluetoothLeScanner().startScan(filtered ? List.of(new ScanFilter.Builder().setServiceUuid(new ParcelUuid(HEART)).build()) : null,
                new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), cb);
        log("scan started" + (filtered ? "" : " without a filter"));
    }
    PendingIntent pi() { return PendingIntent.getBroadcast(this, 1, new Intent(this, Found.class), PendingIntent.FLAG_MUTABLE | PendingIntent.FLAG_UPDATE_CURRENT); }

    final SynchronousQueue<String> q = new SynchronousQueue<>();
    void put(String s) { try { q.offer(s, 5, TimeUnit.SECONDS); } catch (InterruptedException e) { } }
    String take() throws InterruptedException { String s = q.poll(10, TimeUnit.SECONDS); log("gatt " + s); return s; }
    static BluetoothGatt kept;
    void gatt(boolean keep) throws Exception {
        int[] notes = {0};
        BluetoothGatt g = ad.getRemoteDevice(LE).connectGatt(this, false, new BluetoothGattCallback() {
            @Override public void onConnectionStateChange(BluetoothGatt g, int status, int state) { if (keep && state == 0) log("kept state " + status + " " + state); put("state " + status + " " + state); }
            @Override public void onServicesDiscovered(BluetoothGatt g, int status) { put("services " + status + " " + g.getServices().size()); }
            @Override public void onMtuChanged(BluetoothGatt g, int mtu, int status) { put("mtu " + mtu + " " + status); }
            @Override public void onCharacteristicRead(BluetoothGatt g, BluetoothGattCharacteristic c, byte[] v, int status) { put("read " + new String(v) + " " + status); }
            @Override public void onCharacteristicWrite(BluetoothGatt g, BluetoothGattCharacteristic c, int status) { put("write " + status); }
            @Override public void onDescriptorWrite(BluetoothGatt g, BluetoothGattDescriptor d, int status) { put("descriptor " + status); }
            @Override public void onDescriptorRead(BluetoothGatt g, BluetoothGattDescriptor d, int status, byte[] v) { put("descriptor read " + Arrays.toString(v) + " " + status); }
            @Override public void onCharacteristicChanged(BluetoothGatt g, BluetoothGattCharacteristic c, byte[] v) { if (notes[0]++ < 2) log("notify " + c.getUuid() + " " + Arrays.toString(v)); else if (keep && notes[0] % 10 == 0) log("notify count " + notes[0]); }
            @Override public void onReadRemoteRssi(BluetoothGatt g, int rssi, int status) { put("rssi " + rssi + " " + status); }
        }, BluetoothDevice.TRANSPORT_LE);
        if (!"state 0 2".equals(take())) return;
        g.discoverServices(); take();
        BluetoothGattCharacteristic rate = g.getService(HEART).getCharacteristic(RATE), own = g.getService(OWN).getCharacteristic(OWN_CHAR);
        BluetoothGattDescriptor conf = rate.getDescriptor(CCCD);
        log("gatt properties " + rate.getProperties() + " " + own.getProperties());
        if (!keep) {
            g.requestMtu(512); take();
            g.readCharacteristic(own); take();
            log("gatt write " + g.writeCharacteristic(own, "neu".getBytes(), BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)); take();
            g.readCharacteristic(own); take();
            g.writeCharacteristic(own, "cmd".getBytes(), BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE); take();
            g.readCharacteristic(own); take();
            g.readCharacteristic(g.getService(OWN).getCharacteristic(SECRET)); take();
            g.readRemoteRssi(); take();
        }
        g.setCharacteristicNotification(rate, true);
        g.writeDescriptor(conf, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE); take();
        if (keep) { kept = g; return; }
        Thread.sleep(1500);
        g.writeDescriptor(conf, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE); take();
        log("gatt notifications " + (notes[0] >= 2));
        g.disconnect(); take();
        BluetoothGattCharacteristic fido = g.getService(u(0xfffd)).getCharacteristics().get(0);
        log("gatt reconnect " + reconnect(g)); take();
        log("gatt undiscovered"); g.readCharacteristic(fido); take();
        g.discoverServices(); take();
        for (int handle : new int[] {0x20000 | fido.getInstanceId(), 0x30000 | fido.getInstanceId(), 0}) { log("gatt forged"); g.readCharacteristic(forged(g.getService(OWN), fido, handle)); take(); }
        try_("restricted", () -> g.readCharacteristic(g.getService(u(0xfffd)).getCharacteristics().get(0)));
        g.close();
    }
    /** A characteristic like c with another handle, in the service s of the device */
    static BluetoothGattCharacteristic forged(BluetoothGattService s, BluetoothGattCharacteristic c, int handle) {
        android.os.Parcel p = android.os.Parcel.obtain();
        c.writeToParcel(p, 0);
        p.setDataPosition(0); android.os.ParcelUuid.CREATOR.createFromParcel(p);
        p.writeInt(handle);
        p.setDataPosition(0);
        BluetoothGattCharacteristic r = BluetoothGattCharacteristic.CREATOR.createFromParcel(p);
        p.recycle();
        s.addCharacteristic(r);
        return r;
    }
    /** BluetoothGatt marks the link idle on the binder thread only after the disconnect callback returned, and connect() refuses until then: retry for a moment, as a device app must; refusals are logged. */
    static String reconnect(BluetoothGatt g) throws InterruptedException {
        int refused = 0;
        while (!g.connect()) { if (++refused == 100) return "refused"; Thread.sleep(20); }
        return "after " + refused + " refusals";
    }
    void gattGone() throws Exception {
        ad.getRemoteDevice("C0:00:00:00:00:77").connectGatt(this, false, new BluetoothGattCallback() {
            @Override public void onConnectionStateChange(BluetoothGatt g, int status, int state) { put("gone " + status + " " + state); }
        }, BluetoothDevice.TRANSPORT_LE);
        log("gatt " + q.poll(40, TimeUnit.SECONDS));
    }
    void spp(UUID uuid, boolean secure) {
        BluetoothDevice d = ad.getRemoteDevice(CLASSIC);
        try (BluetoothSocket s = secure ? d.createRfcommSocketToServiceRecord(uuid) : d.createInsecureRfcommSocketToServiceRecord(uuid)) {
            s.connect();
            s.getOutputStream().write("hello".getBytes());
            byte[] b = new byte[5];
            for (int n = 0; n < 5; ) n += s.getInputStream().read(b, n, 5 - n);
            log("spp " + new String(b) + " connected " + s.isConnected() + " to " + s.getRemoteDevice().getAddress());
            s.getOutputStream().write("bye".getBytes());
            int n = 0; try { while (s.getInputStream().read(b) >= 0) n++; log("spp eof"); } catch (IOException e) { log("spp end " + e.getMessage()); }
        } catch (IOException e) { log("spp IOException " + e.getMessage()); }
    }
    void sppClose() throws IOException {
        BluetoothSocket s = ad.getRemoteDevice(CLASSIC).createRfcommSocketToServiceRecord(SPP);
        s.connect();
        s.getOutputStream().write("hello".getBytes());
        byte[] b = new byte[5];
        for (int n = 0; n < 5; ) n += s.getInputStream().read(b, n, 5 - n);
        s.close();
        log("sppclose " + new String(b) + " closed");
    }
    void noSocket() {
        try_("l2cap", () -> { ad.getRemoteDevice(LE).createInsecureL2capChannel(0x81).connect(); return "connected"; });
        try_("l2capserver", () -> ad.listenUsingInsecureL2capChannel());
        try_("channel", () -> { ((BluetoothSocket) BluetoothDevice.class.getMethod("createRfcommSocket", int.class).invoke(ad.getRemoteDevice(CLASSIC), 5)).connect(); return "connected"; });
    }
    void srv() throws IOException {
        BluetoothServerSocket s = ad.listenUsingInsecureRfcommWithServiceRecord("AHL", OWN);
        log("srv listening");
        for (int i = 0; i < 2; i++) try (BluetoothSocket c = s.accept(15000)) {
            byte[] b = new byte[64];
            int n = c.getInputStream().read(b);
            log("srv " + c.getRemoteDevice().getAddress() + " " + new String(b, 0, n));
            c.getOutputStream().write(("antwort" + i).getBytes());
        }
        s.close();
        log("srv closed");
    }
    static AdvertiseCallback ac;
    void adv() {
        ac = new AdvertiseCallback() {
            @Override public void onStartSuccess(AdvertiseSettings s) { log("adv started"); }
            @Override public void onStartFailure(int e) { log("adv failed " + e); }
        };
        log("adv supported " + ad.isMultipleAdvertisementSupported());
        ad.getBluetoothLeAdvertiser().startAdvertising(new AdvertiseSettings.Builder().setConnectable(true).build(),
                new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(HEART)).addManufacturerData(0x1234, new byte[] {7, 8}).build(), new AdvertiseData.Builder().setIncludeDeviceName(true).build(), ac);
    }
    void advSet() throws Exception {
        SynchronousQueue<String> q = new SynchronousQueue<>();
        AdvertisingSetCallback cb = new AdvertisingSetCallback() {
            @Override public void onAdvertisingSetStarted(AdvertisingSet set, int tx, int status) {
                log("advset started " + status + " tx " + tx + " set " + (set != null));
                // two at once: the second overtakes the first at BlueZ, each has its answer
                if (set != null) for (byte b : new byte[] {4, 5}) set.setAdvertisingData(new AdvertiseData.Builder().addServiceData(new ParcelUuid(HEART), new byte[] {b}).build());
            }
            @Override public void onAdvertisingDataSet(AdvertisingSet set, int status) { log("advset data " + status); }
            @Override public void onAdvertisingEnabled(AdvertisingSet set, boolean enable, int status) { log("advset enabled " + enable + " " + status); q.offer("end"); }
            @Override public void onAdvertisingSetStopped(AdvertisingSet set) { log("advset stopped"); }
        };
        ad.getBluetoothLeAdvertiser().startAdvertisingSet(new AdvertisingSetParameters.Builder().setLegacyMode(true).setConnectable(true).setScannable(true).build(),
                new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(HEART)).build(), null, null, null, 200, 0, cb);
        log("advset end " + q.poll(15, TimeUnit.SECONDS));
        ad.getBluetoothLeAdvertiser().stopAdvertisingSet(cb);
    }
    /** Another app's server: answers and notifies for a second under numbers that are not its own */
    void serverOther() throws Exception {
        BluetoothGattServer o = bm.openGattServer(this, new BluetoothGattServerCallback() {
            @Override public void onConnectionStateChange(BluetoothDevice d, int status, int state) { log("other server state " + d.getAddress() + " " + state); }
        });
        BluetoothDevice d = ad.getRemoteDevice(LE);
        BluetoothGattService s = new BluetoothGattService(OWN, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        BluetoothGattCharacteristic c = new BluetoothGattCharacteristic(OWN_CHAR, BluetoothGattCharacteristic.PROPERTY_NOTIFY, 0);
        for (int id = 1; id <= 100; id++) o.sendResponse(d, id, 0, 0, "other".getBytes());
        for (int handle = 1; handle <= 20; handle++) { o.notifyCharacteristicChanged(d, forged(s, c, handle), false, new byte[] {66}); Thread.sleep(20); }
        o.cancelConnection(null);
        o.close();
    }
    static BluetoothGattServer gs;
    void server() {
        BluetoothGattCharacteristic c = new BluetoothGattCharacteristic(OWN_CHAR, BluetoothGattCharacteristic.PROPERTY_READ | BluetoothGattCharacteristic.PROPERTY_WRITE | BluetoothGattCharacteristic.PROPERTY_NOTIFY,
                BluetoothGattCharacteristic.PERMISSION_READ | BluetoothGattCharacteristic.PERMISSION_WRITE);
        c.addDescriptor(new BluetoothGattDescriptor(CCCD, BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE));
        c.addDescriptor(new BluetoothGattDescriptor(u(0x2901), BluetoothGattDescriptor.PERMISSION_READ));
        BluetoothGattService s = new BluetoothGattService(OWN, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        s.addCharacteristic(c);
        gs = bm.openGattServer(this, new BluetoothGattServerCallback() {
            @Override public void onServiceAdded(int status, BluetoothGattService s) { log("server added " + status + " " + s.getUuid().equals(OWN)); }
            @Override public void onConnectionStateChange(BluetoothDevice d, int status, int state) { log("server state " + d.getAddress() + " " + state); }
            @Override public void onCharacteristicReadRequest(BluetoothDevice d, int id, int off, BluetoothGattCharacteristic x) { if (off == 98) try { log("server slow"); Thread.sleep(4000); } catch (InterruptedException e) { } log("server read " + d.getAddress() + " " + x.getUuid().equals(OWN_CHAR) + " offset " + off); gs.sendResponse(d, id, off == 99 ? BluetoothGatt.GATT_INVALID_OFFSET : 0, off, "value".getBytes()); }
            @Override public void onCharacteristicWriteRequest(BluetoothDevice d, int id, BluetoothGattCharacteristic x, boolean prep, boolean rsp, int off, byte[] v) { log("server write " + new String(v) + " response " + rsp); if (rsp) gs.sendResponse(d, id, 0, 0, null); }
            @Override public void onDescriptorReadRequest(BluetoothDevice d, int id, int off, BluetoothGattDescriptor x) { log("server descriptor read " + x.getUuid()); gs.sendResponse(d, id, 0, 0, "text".getBytes()); }
            @Override public void onDescriptorWriteRequest(BluetoothDevice d, int id, BluetoothGattDescriptor x, boolean prep, boolean rsp, int off, byte[] v) {
                log("server config " + x.getUuid().equals(CCCD) + " " + Arrays.toString(v));
                gs.sendResponse(d, id, 0, 0, null);
                if (v[0] != 0) log("server notify " + gs.notifyCharacteristicChanged(d, c, false, new byte[] {42}));
            }
            @Override public void onNotificationSent(BluetoothDevice d, int status) { log("server sent " + status); }
        });
        log("server " + (gs != null) + " " + (gs != null && gs.addService(s)));
    }
}
