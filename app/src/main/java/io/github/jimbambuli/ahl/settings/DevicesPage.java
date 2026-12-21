package io.github.jimbambuli.ahl.settings;

import android.bluetooth.BluetoothManager;
import android.content.Intent;
import android.content.pm.FeatureInfo;
import android.content.pm.PackageManager;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraManager;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import android.net.wifi.WifiManager;
import android.provider.Settings;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;

import androidx.core.widget.NestedScrollView;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import java.util.ArrayList;
import java.util.List;
import java.util.TreeSet;

/** The page Devices: what apps see of the desktop's devices; only read. */
final class DevicesPage extends Page {
    /** The features apps ask for most (the corpus of R24/R26), each a row; all of them in a dialog. */
    private static final String[] FEATURES = {PackageManager.FEATURE_WIFI, PackageManager.FEATURE_BLUETOOTH,
            PackageManager.FEATURE_BLUETOOTH_LE, PackageManager.FEATURE_CAMERA_ANY, PackageManager.FEATURE_CAMERA,
            PackageManager.FEATURE_CAMERA_FRONT, PackageManager.FEATURE_MICROPHONE, PackageManager.FEATURE_LOCATION,
            PackageManager.FEATURE_LOCATION_NETWORK, PackageManager.FEATURE_LOCATION_GPS, PackageManager.FEATURE_TOUCHSCREEN,
            PackageManager.FEATURE_FAKETOUCH, PackageManager.FEATURE_TELEPHONY, PackageManager.FEATURE_NFC,
            PackageManager.FEATURE_USB_HOST, PackageManager.FEATURE_PC};

    DevicesPage(MainActivity activity) {
        super(activity);
    }

    @Override
    int id() {
        return R.id.shown_devices;
    }

    @Override
    CharSequence title() {
        return a.getString(R.string.page_devices);
    }

    @Override
    View create(ViewGroup parent) {
        NestedScrollView page = Ui.page(a);
        LinearLayout column = Ui.column(page);

        Ui.heading(column, R.string.devices_network);
        LinearLayout net = Ui.card(column);
        Ui.fact(net, a.getString(R.string.devices_wifi), a.getString(wifiOn() ? R.string.on : R.string.off));
        Ui.fact(net, a.getString(R.string.devices_connection), connection());
        // no row for Settings' Wi-Fi page: it crashes in the world (R32)

        Ui.heading(column, R.string.devices_bluetooth);
        LinearLayout bt = Ui.card(column);
        BluetoothManager bm = a.getSystemService(BluetoothManager.class);
        boolean btOn = bm != null && bm.getAdapter() != null && bm.getAdapter().isEnabled();
        Ui.fact(bt, a.getString(R.string.devices_bluetooth), a.getString(btOn ? R.string.on : R.string.devices_bluetooth_off));
        Ui.android(a, bt, R.id.aosp_bluetooth, a.getString(R.string.devices_bluetooth), null, new Intent(Settings.ACTION_BLUETOOTH_SETTINGS));

        Ui.heading(column, R.string.devices_camera);
        Ui.fact(Ui.card(column), a.getString(R.string.devices_cameras), cameras());

        Ui.heading(column, R.string.devices_microphone);
        Ui.fact(Ui.card(column), a.getString(R.string.devices_inputs), microphones());

        Ui.heading(column, R.string.devices_features);
        LinearLayout features = Ui.card(column);
        Ui.note(features, a.getString(R.string.devices_features_text));
        PackageManager pm = a.getPackageManager();
        for (String f : FEATURES) {
            Ui.fact(features, f.substring("android.hardware.".length()).replace("software.", ""),
                    a.getString(pm.hasSystemFeature(f) ? R.string.yes : R.string.no));
        }
        Ui.next(features, R.id.all_features, a.getString(R.string.devices_all_features), null, v -> allFeatures());
        return page;
    }

    private boolean wifiOn() {
        try {
            WifiManager wifi = a.getSystemService(WifiManager.class);
            return wifi != null && wifi.isWifiEnabled();
        } catch (RuntimeException e) {   // no Wi-Fi service
            return false;
        }
    }

    /** How the world reaches the network: the active network's transport (the desktop's connection is the world's). */
    private String connection() {
        ConnectivityManager cm = a.getSystemService(ConnectivityManager.class);
        NetworkCapabilities nc;
        try {
            nc = cm == null ? null : cm.getNetworkCapabilities(cm.getActiveNetwork());
        } catch (RuntimeException e) {
            nc = null;
        }
        if (nc == null) return a.getString(R.string.devices_no_network);
        if (nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return a.getString(R.string.devices_wifi);
        if (nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return a.getString(R.string.devices_ethernet);
        return a.getString(R.string.devices_other_network);
    }

    private String cameras() {
        List<String> out = new ArrayList<>();
        try {
            CameraManager cm = a.getSystemService(CameraManager.class);
            for (String id : cm.getCameraIdList()) {
                Integer facing = cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING);
                int f = facing == null ? -1 : facing;
                out.add(a.getString(f == CameraCharacteristics.LENS_FACING_FRONT ? R.string.devices_camera_front
                        : f == CameraCharacteristics.LENS_FACING_BACK ? R.string.devices_camera_back : R.string.devices_camera_external, id));
            }
        } catch (android.hardware.camera2.CameraAccessException | RuntimeException e) {
            return a.getString(R.string.unknown);
        }
        return out.isEmpty() ? a.getString(R.string.devices_none) : String.join("\n", out);
    }

    /** Inputs of Android's own (another app's sound, a call's, the echo reference, tuners): no device of the desktop's. */
    private static final java.util.Set<Integer> VIRTUAL_INPUTS = java.util.Set.of(AudioDeviceInfo.TYPE_REMOTE_SUBMIX,
            AudioDeviceInfo.TYPE_TELEPHONY, AudioDeviceInfo.TYPE_ECHO_REFERENCE, AudioDeviceInfo.TYPE_FM_TUNER, AudioDeviceInfo.TYPE_TV_TUNER);

    private String microphones() {
        List<String> out = new ArrayList<>();
        AudioManager am = a.getSystemService(AudioManager.class);
        for (AudioDeviceInfo d : am.getDevices(AudioManager.GET_DEVICES_INPUTS)) {
            if (VIRTUAL_INPUTS.contains(d.getType())) continue;
            CharSequence name = d.getProductName();
            // the world's own input (the audio HAL's: the desktop's PipeWire) is "built in" for Android, named after the device
            out.add(d.getType() == AudioDeviceInfo.TYPE_BUILTIN_MIC ? a.getString(R.string.devices_input_desktop)
                    : name == null || name.length() == 0 ? a.getString(R.string.devices_input_type, d.getType()) : name.toString());
        }
        return out.isEmpty() ? a.getString(R.string.devices_no_microphone) : String.join("\n", new TreeSet<>(out));
    }

    private void allFeatures() {
        TreeSet<String> names = new TreeSet<>();
        for (FeatureInfo f : a.getPackageManager().getSystemAvailableFeatures()) if (f.name != null) names.add(f.name);
        new MaterialAlertDialogBuilder(a).setTitle(R.string.devices_all_features).setMessage(String.join("\n", names))
                .setPositiveButton(R.string.close, null).show();
    }
}
