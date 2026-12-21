package ahl;

import android.hardware.health.BatteryHealthData;
import android.hardware.health.DiskStats;
import android.hardware.health.HealthInfo;
import android.hardware.health.HingeInfo;
import android.hardware.health.IHealth;
import android.hardware.health.IHealthInfoCallback;
import android.hardware.health.StorageInfo;
import android.os.BatteryManager;
import android.os.RemoteCallbackList;
import android.os.RemoteException;
import java.util.Map;

/**
 * The health HAL of the device world (AHL 8.3 §8 Hardware and Desktop): android.hardware.health.IHealth/default (AIDL V4,
 * declared by data/ahl_health.xml) on the desktop's power state, which UPower has from the machine's batteries and
 * chargers. AOSP's BatteryService talks to it unchanged (HealthServiceWrapperAidl) and sends from its values what it sends on
 * a device: the sticky ACTION_BATTERY_CHANGED, POWER_CONNECTED/DISCONNECTED, BATTERY_LOW/OKAY; BatteryManager, JobScheduler's
 * charging and battery-not-low constraints and DeviceIdleController's power state follow it.
 * UPower's display device is the machine's batteries as one, as the desktop shows them; its OnBattery is the charger.
 * Without UPower, without a display device or without a battery in it: a device on mains power without a battery, as
 * healthd's BatteryMonitor reports a device without a battery supply (always plugged, level 100, status unknown).
 * What UPower does not give (charge counter, currents, cycle count, storage, hinges, charging policy) is unsupported, as a
 * HAL without the hardware answers (EX_UNSUPPORTED_OPERATION); BatteryService then leaves those values out.
 * The HAL is a service of the broker on its own service manager, not a process: it has no device of its own to open, and
 * the desktop's D-Bus is the broker's (the desktop bridge); its callbacks reach BatteryService as on a device. Only the
 * broker's own process calls it (see the constructor): other processes (dumpsys, lshal) do not reach it.
 */
final class HealthHal extends IHealth.Stub {
    static final String NAME = IHealth.DESCRIPTOR + "/default";
    private static final String UPOWER = "org.freedesktop.UPower", PATH = "/org/freedesktop/UPower", DISPLAY = PATH + "/devices/DisplayDevice";
    // UPower's device type and states (up-types.h)
    private static final int TYPE_BATTERY = 2, CHARGING = 1, DISCHARGING = 2, EMPTY = 3, FULLY_CHARGED = 4, PENDING_CHARGE = 5, PENDING_DISCHARGE = 6;

    private final RemoteCallbackList<IHealthInfoCallback> callbacks = new RemoteCallbackList<>();
    private HealthInfo info = read(null);
    private Dbus bus;

    /** The services.jar of the device build has IHealth.Stub only for its Proxy (no server of it in system_server), and R8
     *  left out what a server needs: its constructor leaves the interface unattached (getInterfaceDescriptor() null,
     *  measured), so asInterface would give BatteryService a Proxy of this local object, and asBinder is gone
     *  (AbstractMethodError, measured). Both here as the Stub's source has them (aidl: attachInterface(this, DESCRIPTOR),
     *  asBinder() returns this). Its onTransact is gone as well: the HAL serves the broker's own process only. */
    private HealthHal() {
        if (getInterfaceDescriptor() == null) attachInterface(this, DESCRIPTOR);
    }
    @Override public android.os.IBinder asBinder() { return this; }

    /** Adds the HAL to the service manager (before BatteryService asks for it, step battery) and follows UPower. */
    static void start() {
        HealthHal h = new HealthHal();
        h.follow();   // UPower's values before BatteryService registers: its first values are the machine's (JobScheduler, BatteryStats)
        android.os.ServiceManager.addService(NAME, h);
    }

    private void follow() {
        try { bus = Dbus.system(); } catch (Dbus.Error e) { D.warn("broker: health: no system bus, no battery: " + e.getMessage()); return; }
        bus.subscribe(UPOWER, null, Dbus.PROPS, "PropertiesChanged", (p, i, m, a) -> changed());
        changed();
        bus.watch(UPOWER, false, present -> changed());   // UPower started or gone
    }

    /** The health info as UPower has it now; bus null: none. */
    private static HealthInfo read(Dbus bus) {
        HealthInfo h = new HealthInfo();
        h.batteryStatus = BatteryManager.BATTERY_STATUS_UNKNOWN;
        h.batteryHealth = BatteryManager.BATTERY_HEALTH_UNKNOWN;
        h.batteryLevel = 100;
        h.chargerAcOnline = true;
        h.batteryTechnology = "";
        h.batteryChargeTimeToFullNowSeconds = HealthInfo.BATTERY_CHARGE_TIME_TO_FULL_NOW_SECONDS_UNSUPPORTED;
        h.diskStats = new DiskStats[0];
        h.storageInfos = new StorageInfo[0];
        h.hingeInfos = new HingeInfo[0];
        if (bus == null) return h;
        try {
            boolean onBattery = Boolean.TRUE.equals(bus.get(UPOWER, PATH, UPOWER, "OnBattery"));
            Map<String, Object> d = bus.getAll(UPOWER, DISPLAY, UPOWER + ".Device");
            if (num(d.get("Type")) != TYPE_BATTERY || !Boolean.TRUE.equals(d.get("IsPresent"))) return h;
            h.batteryPresent = true;
            h.chargerAcOnline = !onBattery;
            h.batteryHealth = BatteryManager.BATTERY_HEALTH_GOOD;
            h.batteryLevel = (int) Math.round(d.get("Percentage") instanceof Number ? ((Number) d.get("Percentage")).doubleValue() : 0);
            switch ((int) num(d.get("State"))) {
                case CHARGING: h.batteryStatus = BatteryManager.BATTERY_STATUS_CHARGING; break;
                case DISCHARGING: case EMPTY: case PENDING_DISCHARGE: h.batteryStatus = BatteryManager.BATTERY_STATUS_DISCHARGING; break;
                case FULLY_CHARGED: h.batteryStatus = BatteryManager.BATTERY_STATUS_FULL; break;
                case PENDING_CHARGE: h.batteryStatus = BatteryManager.BATTERY_STATUS_NOT_CHARGING; break;
                default: break;
            }
            if (d.get("Voltage") instanceof Number) h.batteryVoltageMillivolts = (int) Math.round(((Number) d.get("Voltage")).doubleValue() * 1000);
            if (d.get("Temperature") instanceof Number) h.batteryTemperatureTenthsCelsius = (int) Math.round(((Number) d.get("Temperature")).doubleValue() * 10);
            long toFull = num(d.get("TimeToFull"));
            if (h.batteryStatus == BatteryManager.BATTERY_STATUS_CHARGING && toFull > 0) h.batteryChargeTimeToFullNowSeconds = toFull;
        } catch (Dbus.Error | RuntimeException e) {
            D.warn("broker: health: no UPower display device (" + e.getMessage() + "): mains power, no battery");
        }
        return h;
    }

    private static long num(Object o) { return o instanceof Number ? ((Number) o).longValue() : -1; }

    private final Object telling = new Object();   // one change at a time is read and told

    /** UPower's values read anew and told to the callbacks. Called from the bus' thread (a change of UPower's) and from a
     *  thread per update() (BatteryService and BatteryStats ask for it, at boot more than one at once): one at a time, a
     *  RemoteCallbackList takes one broadcast at a time (a second beginBroadcast throws, which ended the broker), and the
     *  callbacks get the values in the order they were read. */
    private void changed() {
        synchronized (telling) {
            HealthInfo h = read(bus);
            synchronized (this) { info = h; }
            D.log("broker: health: battery present=" + h.batteryPresent + " level=" + h.batteryLevel + " status=" + h.batteryStatus + " ac=" + h.chargerAcOnline);
            int n = callbacks.beginBroadcast();
            try {
                for (int i = 0; i < n; i++) {
                    try { callbacks.getBroadcastItem(i).healthInfoChanged(h); }
                    catch (RemoteException e) { D.warn("broker: health: a callback: " + e); }
                }
            } finally { callbacks.finishBroadcast(); }
        }
    }

    private synchronized HealthInfo info() { return info; }

    @Override public void registerCallback(IHealthInfoCallback c) throws RemoteException {
        if (c == null) throw new IllegalArgumentException("callback");
        callbacks.register(c);
        c.healthInfoChanged(info());   // as AOSP's Health::registerCallback: the current values at once
    }
    @Override public void unregisterCallback(IHealthInfoCallback c) {
        if (!callbacks.unregister(c)) throw new IllegalArgumentException("not registered");
    }
    @Override public void update() {
        Thread t = new Thread(this::changed, "health-hal update");
        t.setDaemon(true);
        t.start();
    }
    @Override public int getCapacity() { return info().batteryLevel; }
    @Override public int getChargeStatus() { return info().batteryStatus; }
    @Override public HealthInfo getHealthInfo() { return info(); }
    @Override public HingeInfo[] getHingeInfo() { return new HingeInfo[0]; }
    @Override public int getChargeCounterUah() { throw new UnsupportedOperationException(); }
    @Override public int getCurrentNowMicroamps() { throw new UnsupportedOperationException(); }
    @Override public int getCurrentAverageMicroamps() { throw new UnsupportedOperationException(); }
    @Override public long getEnergyCounterNwh() { throw new UnsupportedOperationException(); }
    @Override public StorageInfo[] getStorageInfo() { throw new UnsupportedOperationException(); }
    @Override public DiskStats[] getDiskStats() { throw new UnsupportedOperationException(); }
    @Override public void setChargingPolicy(int policy) { throw new UnsupportedOperationException(); }
    @Override public int getChargingPolicy() { throw new UnsupportedOperationException(); }
    @Override public BatteryHealthData getBatteryHealthData() { throw new UnsupportedOperationException(); }
    @Override public int getInterfaceVersion() { return IHealth.VERSION; }
    @Override public String getInterfaceHash() { return IHealth.HASH; }
}
