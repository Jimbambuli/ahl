/*
 * Copyright (C) 2026 Jimbambuli
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.android.server.wifi;

import static android.net.wifi.WifiManager.WIFI_STATE_DISABLED;
import static android.net.wifi.WifiManager.WIFI_STATE_ENABLED;

import android.annotation.NonNull;
import android.annotation.Nullable;
import android.app.BroadcastOptions;
import android.content.Context;
import android.content.Intent;
import android.net.DhcpInfo;
import android.net.NetworkInfo.DetailedState;
import android.net.wifi.IExternalWifiController;
import android.net.wifi.ScanResult;
import android.net.wifi.SupplicantState;
import android.net.wifi.WifiConfiguration;
import android.net.wifi.WifiInfo;
import android.net.wifi.WifiManager;
import android.os.Bundle;
import android.os.RemoteException;
import android.os.UserHandle;
import android.util.Log;

import com.android.modules.utils.build.SdkLevel;

import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

/**
 * Wi-Fi that another system on the device runs (config_wifiExternallyManaged): its state,
 * connection, scan results and saved networks (without secrets) in place of a primary
 * ClientModeManager's. All methods run on the Wi-Fi thread.
 */
public class ExternallyManagedWifi {
    private static final String TAG = "ExternallyManagedWifi";

    private final Context mContext;
    private final ActiveModeWarden mActiveModeWarden;
    private final ScanRequestProxy mScanRequestProxy;
    private IExternalWifiController mController;
    private int mWifiState = WIFI_STATE_DISABLED;
    private @Nullable WifiInfo mWifiInfo;   // null: not connected
    private DhcpInfo mDhcpInfo = new DhcpInfo();
    private List<WifiConfiguration> mSavedNetworks = new ArrayList<>();

    public ExternallyManagedWifi(@NonNull Context context, @NonNull ActiveModeWarden activeModeWarden,
            @NonNull ScanRequestProxy scanRequestProxy) {
        mContext = context;
        mActiveModeWarden = activeModeWarden;
        mScanRequestProxy = scanRequestProxy;
    }

    /** The system service that runs the radio, which scans on request; null: none (any longer). */
    public void setController(@Nullable IExternalWifiController controller) {
        mController = controller;
    }

    /**
     * The state the external system reports: one of WIFI_STATE_*, the bands its device has, the
     * connection (null: not connected) and its DHCP info. Sends what a primary ClientModeManager
     * sends when they change.
     */
    public void update(int wifiState, int bands, @Nullable WifiInfo wifiInfo,
            @Nullable DhcpInfo dhcpInfo) {
        mActiveModeWarden.setBandSupported(bands);
        if (wifiState != WIFI_STATE_ENABLED) wifiInfo = null;
        int previousState = mWifiState;
        WifiInfo previousInfo = mWifiInfo;
        mWifiState = wifiState;
        mWifiInfo = wifiInfo;
        mDhcpInfo = wifiInfo != null && dhcpInfo != null ? dhcpInfo : new DhcpInfo();
        if (wifiState != previousState) {
            Log.i(TAG, "Wi-Fi state " + previousState + " -> " + wifiState);
            mActiveModeWarden.setWifiStateForApiCalls(wifiState);
            final Intent intent = new Intent(WifiManager.WIFI_STATE_CHANGED_ACTION);
            intent.addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT);
            intent.putExtra(WifiManager.EXTRA_WIFI_STATE, wifiState);
            intent.putExtra(WifiManager.EXTRA_PREVIOUS_WIFI_STATE, previousState);
            mContext.sendStickyBroadcastAsUser(intent, UserHandle.ALL);
            mScanRequestProxy.enableExternalScanning(wifiState == WIFI_STATE_ENABLED);
        }
        WifiInfo current = wifiInfo;
        if (current == null) {
            current = new WifiInfo();
            current.setSupplicantState(wifiState == WIFI_STATE_ENABLED
                    ? SupplicantState.DISCONNECTED : SupplicantState.UNINITIALIZED);
        }
        mActiveModeWarden.updateCurrentConnectionInfo(current);
        boolean connected = wifiInfo != null;
        boolean wasConnected = previousInfo != null;
        if (connected != wasConnected || (connected
                && !Objects.equals(wifiInfo.getBSSID(), previousInfo.getBSSID()))) {
            Log.i(TAG, "connected " + connected);
            DetailedState state = connected ? DetailedState.CONNECTED : DetailedState.DISCONNECTED;
            mActiveModeWarden.onNetworkStateChanged(
                    WifiManager.WifiNetworkStateChangedListener.WIFI_ROLE_CLIENT_PRIMARY,
                    connected ? WifiManager.WifiNetworkStateChangedListener.WIFI_NETWORK_STATUS_CONNECTED
                            : WifiManager.WifiNetworkStateChangedListener
                                    .WIFI_NETWORK_STATUS_DISCONNECTED);
            ClientModeImpl.sendNetworkChangeBroadcast(mContext, state, false);
        }
        if (connected && (!wasConnected || wifiInfo.getRssi() != previousInfo.getRssi())) {
            sendRssiChangeBroadcast(wifiInfo.getRssi());
        }
    }

    private void sendRssiChangeBroadcast(int rssi) {
        Intent intent = new Intent(WifiManager.RSSI_CHANGED_ACTION);
        intent.addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT);
        intent.putExtra(WifiManager.EXTRA_NEW_RSSI, rssi);
        final Bundle opts = SdkLevel.isAtLeastU() ? BroadcastOptions.makeBasic()
                .setDeliveryGroupPolicy(BroadcastOptions.DELIVERY_GROUP_POLICY_MOST_RECENT)
                .setDeferralPolicy(BroadcastOptions.DEFERRAL_POLICY_UNTIL_ACTIVE)
                .toBundle() : null;
        mContext.sendBroadcastAsUser(intent, UserHandle.ALL, android.Manifest.permission.ACCESS_WIFI_STATE,
                opts);
    }

    /** The DHCP info of the connection; empty when not connected. */
    public @NonNull DhcpInfo getDhcpInfo() {
        return mDhcpInfo;
    }

    /** The networks the external system has saved (their network ids its own, no secrets). */
    public void updateSavedNetworks(@NonNull List<WifiConfiguration> networks) {
        List<WifiConfiguration> saved = new ArrayList<>();
        for (WifiConfiguration c : networks) saved.add(new WifiConfiguration(c));
        mSavedNetworks = saved;
    }

    /** The saved networks as WifiConfigManager#getSavedNetworks gives them: copies, for a caller to keep. */
    public @NonNull List<WifiConfiguration> getSavedNetworks() {
        List<WifiConfiguration> r = new ArrayList<>();
        for (WifiConfiguration c : mSavedNetworks) r.add(new WifiConfiguration(c));
        return r;
    }

    /** Asks the external system to scan; false: there is none to ask. */
    public boolean startScan() {
        if (mController == null) return false;
        try {
            mController.startScan();
            return true;
        } catch (RemoteException e) {
            Log.e(TAG, "startScan: " + e);
            return false;
        }
    }

    /** The scan results the external system has (after a scan of its own or one asked for), or a failed scan. */
    public void updateScanResults(@NonNull List<ScanResult> scanResults, boolean succeeded) {
        mScanRequestProxy.onExternalScanResults(scanResults, succeeded);
    }
}
