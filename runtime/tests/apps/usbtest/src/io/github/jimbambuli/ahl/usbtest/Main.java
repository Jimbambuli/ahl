package io.github.jimbambuli.ahl.usbtest;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.hardware.usb.UsbConfiguration;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbDeviceConnection;
import android.hardware.usb.UsbInterface;
import android.hardware.usb.UsbManager;
import android.os.Bundle;
import android.util.Log;
import android.widget.TextView;
import java.util.TreeMap;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/** USB host devices as an app sees them (public SDK only). Every step is a line "USB ..." in the log. The extra "url": commands,
 *  one after the other (a new intent brings more):
 *    list            the feature and the devices of UsbManager.getDeviceList (vendor:product in hex, class, names, version,
 *                    configurations, interfaces, endpoints)
 *    watch           ACTION_USB_DEVICE_ATTACHED and _DETACHED from now on
 *    request:VVVV:PPPP   requestPermission of the device, the answer (its PendingIntent's) within 60 s, with the device it names
 *    ask:VVVV:PPPP   requestPermission of the device without waiting: a PendingIntent of its own (number N, from 1); each
 *                    answer that comes is a line "answer N VVVV:PPPP granted B"
 *    has:VVVV:PPPP   hasPermission
 *    open:VVVV:PPPP  openDevice: its descriptors through the connection's file descriptor (getRawDescriptors), the serial number
 *    N               N ms */
public class Main extends Activity {
    static final String TAG = "usbtest", ACTION = "io.github.jimbambuli.ahl.usbtest.PERMISSION", ASK = "io.github.jimbambuli.ahl.usbtest.ASK";
    static int asks;
    static UsbManager um;
    static final LinkedBlockingQueue<Intent> answers = new LinkedBlockingQueue<>();
    static final LinkedBlockingQueue<String> work = new LinkedBlockingQueue<>();
    static boolean watching;

    static void out(String s) { Log.i(TAG, "USB " + s); }

    static String id(UsbDevice d) { return String.format("%04x:%04x", d.getVendorId(), d.getProductId()); }
    static String fmt(UsbDevice d) {
        int ifs = 0, eps = 0;
        for (int c = 0; c < d.getConfigurationCount(); c++) {
            UsbConfiguration k = d.getConfiguration(c);
            for (int i = 0; i < k.getInterfaceCount(); i++) { UsbInterface f = k.getInterface(i); ifs++; eps += f.getEndpointCount(); }
        }
        return id(d) + " name " + d.getDeviceName() + " class " + d.getDeviceClass() + " mfg \"" + d.getManufacturerName() + "\" product \""
                + d.getProductName() + "\" version " + d.getVersion() + " configs " + d.getConfigurationCount() + " interfaces " + ifs + " endpoints " + eps;
    }
    static UsbDevice find(String vp) {
        for (UsbDevice d : um.getDeviceList().values()) if (id(d).equals(vp)) return d;
        return null;
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setContentView(new TextView(this));
        um = getApplicationContext().getSystemService(UsbManager.class);
        Context app = getApplicationContext();
        app.registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { answers.add(i); }
        }, new IntentFilter(ACTION), Context.RECEIVER_NOT_EXPORTED);
        app.registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                out("answer " + i.getIntExtra("n", 0) + " " + i.getStringExtra("device") + " granted " + i.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false));
            }
        }, new IntentFilter(ASK), Context.RECEIVER_NOT_EXPORTED);
        Thread t = new Thread(() -> { for (;;) { try { run(work.take()); } catch (Throwable e) { out("FAILED " + Log.getStackTraceString(e)); } } }, "usbtest");
        t.setDaemon(true); t.start();
        queue(getIntent());
    }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); queue(i); }
    void queue(Intent i) {
        String u = i.getStringExtra("url");
        if (u != null) for (String c : u.split(",")) work.add(c);
    }

    void run(String c) throws Exception {
        String[] a = c.split(":", 2);
        UsbDevice d = a.length > 1 ? find(a[1]) : null;
        switch (a[0]) {
            case "list": {
                out("feature host " + getPackageManager().hasSystemFeature(PackageManager.FEATURE_USB_HOST) + " manager " + (um != null));
                TreeMap<String, UsbDevice> m = new TreeMap<>();
                if (um != null) for (UsbDevice x : um.getDeviceList().values()) m.put(id(x), x);
                out("devices " + m.size());
                for (UsbDevice x : m.values()) out("device " + fmt(x));
                break;
            }
            case "watch":
                if (!watching) {
                    IntentFilter f = new IntentFilter(UsbManager.ACTION_USB_DEVICE_ATTACHED);
                    f.addAction(UsbManager.ACTION_USB_DEVICE_DETACHED);
                    getApplicationContext().registerReceiver(new BroadcastReceiver() {
                        @Override public void onReceive(Context x, Intent i) {
                            UsbDevice e = i.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice.class);
                            out((UsbManager.ACTION_USB_DEVICE_ATTACHED.equals(i.getAction()) ? "attached " : "detached ") + (e == null ? "null" : id(e)));
                        }
                    }, f, Context.RECEIVER_EXPORTED);
                    watching = true;
                }
                out("watching");
                break;
            case "request": {
                if (d == null) { out("request " + a[1] + " no device"); break; }
                answers.clear();
                PendingIntent pi = PendingIntent.getBroadcast(this, 0, new Intent(ACTION).setPackage(getPackageName()), PendingIntent.FLAG_MUTABLE);
                um.requestPermission(d, pi);
                Intent r = answers.poll(60, TimeUnit.SECONDS);
                if (r == null) { out("permission " + a[1] + " no answer"); break; }
                UsbDevice e = r.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice.class);
                out("permission " + a[1] + " granted " + r.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false) + " device " + (e == null ? "null" : fmt(e)));
                break;
            }
            case "ask": {
                if (d == null) { out("ask " + a[1] + " no device"); break; }
                int n = ++asks;
                um.requestPermission(d, PendingIntent.getBroadcast(this, n, new Intent(ASK).setPackage(getPackageName()).putExtra("n", n).putExtra("device", a[1]),
                        PendingIntent.FLAG_MUTABLE));
                out("asked " + n + " " + a[1]);
                break;
            }
            case "has": out("has " + a[1] + " " + (d == null ? "no device" : um.hasPermission(d))); break;
            case "open": {
                if (d == null) { out("open " + a[1] + " no device"); break; }
                UsbDeviceConnection k;
                try { k = um.openDevice(d); } catch (SecurityException e) { out("open " + a[1] + " SecurityException"); break; }
                if (k == null) { out("open " + a[1] + " null"); break; }
                byte[] r = k.getRawDescriptors();
                StringBuilder s = new StringBuilder();
                for (int i = 0; r != null && i < r.length; i++) s.append(String.format("%02x", r[i]));
                String serial;
                try { serial = d.getSerialNumber(); } catch (SecurityException e) { serial = "SecurityException"; }
                out("open " + a[1] + " fd " + (k.getFileDescriptor() >= 0) + " descriptors " + s + " serial " + serial);
                k.close();
                break;
            }
            default: Thread.sleep(Integer.parseInt(c));
        }
        out("done " + c);
    }
}
