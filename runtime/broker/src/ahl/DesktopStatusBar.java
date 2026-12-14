package ahl;

import android.app.INotificationManager;
import android.app.ITransientNotificationCallback;
import android.content.ComponentName;
import android.content.Context;
import android.graphics.drawable.Icon;
import android.hardware.biometrics.IBiometricContextListener;
import android.hardware.biometrics.IBiometricSysuiReceiver;
import android.hardware.biometrics.PromptInfo;
import android.hardware.fingerprint.IUdfpsRefreshRateRequestCallback;
import android.media.INearbyMediaDevicesProvider;
import android.media.MediaRoute2Info;
import android.media.session.MediaSession;
import android.os.Bundle;
import android.os.IBinder;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.UserHandle;
import android.view.KeyEvent;
import android.view.accessibility.IAccessibilityManager;
import android.widget.ToastPresenter;
import com.android.internal.statusbar.DisableStates;
import com.android.internal.statusbar.IAddTileResultCallback;
import com.android.internal.statusbar.IStatusBarService;
import com.android.internal.statusbar.IUndoMediaTransferCallback;
import com.android.internal.statusbar.LetterboxDetails;
import com.android.internal.statusbar.StatusBarIcon;
import com.android.internal.view.AppearanceRegion;

/**
 * StatusBarManagerService's bar (IStatusBar, SystemUI's CommandQueue) for what the desktop shows of it (AHL 8.3 §7: no Android
 * status bar). StatusBarManagerService runs in this process, so its calls arrive here directly on its own threads, not one
 * way: each returns at once.
 * <ul>
 * <li>Text toasts (NotificationManagerService hands those of apps to the bar, SystemUI's ToastUI shows them): the toast's
 *     text as a transient notification of the desktop (DesktopNotifications: not kept in its list), named as the app, closed
 *     when NMS hides it; the accessibility event and the app's callbacks (onToastShown, onToastHidden) and the token's end
 *     (finishToken) as ToastUI's ToastPresenter makes them. One toast at a time: a new one hides the one shown, as ToastUI.</li>
 * <li>A tile request (StatusBarManager.requestAddTile): answered as with no bar, TILE_ADD_REQUEST_ERROR_NO_STATUS_BAR_SERVICE:
 *     the desktop has no quick settings.</li>
 * <li>Everything else of the bar (icons, panels, disable flags, system bar appearance, recents, IME switcher, biometric
 *     dialogs, media output switcher ...) has no place on the desktop: nothing is shown, as before with no bar. A shell command
 *     or proto dump passed to the bar ends with no output (StatusBarManagerService's pipe closes with its call).</li>
 * </ul>
 */
final class DesktopStatusBar extends com.android.internal.statusbar.IStatusBar.Stub {
    private final Context ctx;
    private final INotificationManager nm;
    private final IAccessibilityManager am;
    /** the toasts' thread ("desktop toasts"), and the toast shown (on it) */
    private final android.os.Handler handler;
    private String toastPkg, toastId;
    private IBinder toastToken;
    private ITransientNotificationCallback toastCallback;

    private DesktopStatusBar(Context ctx) {
        this.ctx = ctx;
        nm = INotificationManager.Stub.asInterface(android.os.ServiceManager.getService(Context.NOTIFICATION_SERVICE));
        am = IAccessibilityManager.Stub.asInterface(android.os.ServiceManager.getService(Context.ACCESSIBILITY_SERVICE));
        android.os.HandlerThread t = new android.os.HandlerThread("desktop toasts");
        t.start();
        handler = t.getThreadHandler();
    }
    static void register(Context ctx, IStatusBarService service) throws RemoteException {
        service.registerStatusBar(new DesktopStatusBar(ctx));
    }

    // ---- toasts (ToastUI)
    @Override public void showToast(int uid, String pkg, IBinder token, CharSequence text, IBinder windowToken, int duration,
            ITransientNotificationCallback callback, int displayId) {
        handler.post(() -> {
            if (toastToken != null) hide();
            Context pc = DesktopNotifications.packageContext(pkg, UserHandle.getUserHandleForUid(uid));
            CharSequence label = DesktopNotifications.label(pc, pkg);
            android.graphics.Bitmap icon = null;
            try { icon = DesktopNotifications.bitmap(pc.getPackageManager().getApplicationIcon(pkg)); } catch (Exception e) { /* none */ }
            toastId = DesktopNotifications.post(null, pkg, label, text, null, icon, DesktopNotifications.NORMAL, false,
                    java.util.Collections.emptyList(), true, false, false);
            toastPkg = pkg; toastToken = token; toastCallback = callback;
            D.log("broker: toast of " + pkg + (toastId != null ? " as desktop notification " + toastId : " not shown: no desktop notification service"));
            // as ToastPresenter.show: the accessibility event of the text toast's view, then the app's callback
            try { new ToastPresenter(pc, am, nm, pkg).trySendAccessibilityEvent(ToastPresenter.getTextToastView(pc, text), pkg); }
            catch (RuntimeException e) { D.log("broker: toast's accessibility event: " + e); }
            if (callback != null) try { callback.onToastShown(); } catch (RemoteException e) { /* the app ended */ }
        });
    }
    @Override public void hideToast(String pkg, IBinder token) {
        handler.post(() -> {
            if (toastToken == null || !toastToken.equals(token) || !pkg.equals(toastPkg)) return;
            hide();
        });
    }
    /** as ToastPresenter.hide: gone, the token finished, the app's callback */
    private void hide() {
        if (toastId != null) DesktopNotifications.close(toastId);
        try { nm.finishToken(toastPkg, toastToken); } catch (RemoteException e) { /* same process */ }
        if (toastCallback != null) try { toastCallback.onToastHidden(); } catch (RemoteException e) { /* the app ended */ }
        toastPkg = null; toastId = null; toastToken = null; toastCallback = null;
    }

    // ---- a tile request: the desktop has no quick settings
    @Override public void requestAddTile(int callingUid, ComponentName componentName, CharSequence appName, CharSequence label, Icon icon,
            IAddTileResultCallback callback) {
        try { callback.onTileRequest(android.app.StatusBarManager.TILE_ADD_REQUEST_ERROR_NO_STATUS_BAR_SERVICE); } catch (RemoteException e) { /* gone */ }
    }
    @Override public void cancelRequestAddTile(String packageName) {}

    // ---- no place on the desktop (as with no bar)
    @Override public void setIcon(String slot, StatusBarIcon icon) {}
    @Override public void removeIcon(String slot) {}
    @Override public void disable(int displayId, int state1, int state2) {}
    @Override public void disableForAllDisplays(DisableStates disableStates) {}
    @Override public void animateExpandNotificationsPanel() {}
    @Override public void animateExpandSettingsPanel(String subPanel) {}
    @Override public void animateCollapsePanels() {}
    @Override public void toggleNotificationsPanel() {}
    @Override public void showWirelessChargingAnimation(int batteryLevel) {}
    @Override public void setImeWindowStatus(int displayId, int vis, int backDisposition, boolean showImeSwitcher) {}
    @Override public void setWindowState(int display, int window, int state) {}
    @Override public void showRecentApps(boolean triggeredFromAltTab) {}
    @Override public void hideRecentApps(boolean triggeredFromAltTab, boolean triggeredFromHomeKey) {}
    @Override public void toggleRecentApps() {}
    @Override public void toggleTaskbar() {}
    @Override public void toggleSplitScreen() {}
    @Override public void preloadRecentApps() {}
    @Override public void cancelPreloadRecentApps() {}
    @Override public void showScreenPinningRequest(int taskId) {}
    @Override public void confirmImmersivePrompt() {}
    @Override public void immersiveModeChanged(int rootDisplayAreaId, boolean isImmersiveMode, int windowType) {}
    @Override public void dismissKeyboardShortcutsMenu() {}
    @Override public void toggleKeyboardShortcutsMenu(int deviceId) {}
    @Override public void appTransitionPending(int displayId) {}
    @Override public void appTransitionCancelled(int displayId) {}
    @Override public void appTransitionStarting(int displayId, long statusBarAnimationsStartTime, long statusBarAnimationsDuration) {}
    @Override public void appTransitionFinished(int displayId) {}
    @Override public void showAssistDisclosure() {}
    @Override public void startAssist(Bundle args) {}
    @Override public void onCameraLaunchGestureDetected(int source) {}
    @Override public void onWalletLaunchGestureDetected() {}
    @Override public void onEmergencyActionLaunchGestureDetected() {}
    @Override public void showPictureInPictureMenu() {}
    @Override public void showGlobalActionsMenu() {}
    @Override public void onProposedRotationChanged(int rotation, boolean isValid) {}
    @Override public void setTopAppHidesStatusBar(boolean hidesStatusBar) {}
    @Override public void addQsTile(ComponentName tile) {}
    @Override public void addQsTileToFrontOrEnd(ComponentName tile, boolean end) {}
    @Override public void remQsTile(ComponentName tile) {}
    @Override public void setQsTiles(String[] tiles) {}
    @Override public void clickQsTile(ComponentName tile) {}
    @Override public void handleSystemKey(KeyEvent key) {}
    @Override public void showPinningEnterExitToast(boolean entering) {}
    @Override public void showPinningEscapeToast() {}
    @Override public void showShutdownUi(boolean isReboot, String reason) {}
    @Override public void showAuthenticationDialog(PromptInfo promptInfo, IBiometricSysuiReceiver sysuiReceiver, int[] sensorIds,
            boolean credentialAllowed, boolean requireConfirmation, int userId, long operationId, String opPackageName, long requestId) {}
    @Override public void onBiometricAuthenticated(int modality) {}
    @Override public void onBiometricHelp(int modality, String message) {}
    @Override public void onBiometricError(int modality, int error, int vendorCode) {}
    @Override public void hideAuthenticationDialog(long requestId) {}
    @Override public void setBiometicContextListener(IBiometricContextListener listener) {}
    @Override public void setUdfpsRefreshRateCallback(IUdfpsRefreshRateRequestCallback callback) {}
    @Override public void onDisplayAddSystemDecorations(int displayId) {}
    @Override public void onDisplayRemoveSystemDecorations(int displayId) {}
    @Override public void onSystemBarAttributesChanged(int displayId, int appearance, AppearanceRegion[] appearanceRegions,
            boolean navbarColorManagedByIme, int behavior, int requestedVisibleTypes, String packageName, LetterboxDetails[] letterboxDetails) {}
    @Override public void showTransient(int displayId, int types, boolean isGestureOnSystemBar) {}
    @Override public void abortTransient(int displayId, int types) {}
    @Override public void showInattentiveSleepWarning() {}
    @Override public void dismissInattentiveSleepWarning(boolean animated) {}
    @Override public void startTracing() {}
    @Override public void stopTracing() {}
    @Override public void suppressAmbientDisplay(boolean suppress) {}
    @Override public void requestMagnificationConnection(boolean connect) {}
    @Override public void passThroughShellCommand(String[] args, ParcelFileDescriptor pfd) {}
    @Override public void setNavigationBarLumaSamplingEnabled(int displayId, boolean enable) {}
    @Override public void runGcForTest() {}
    @Override public void requestTileServiceListeningState(ComponentName componentName) {}
    @Override public void updateMediaTapToTransferSenderDisplay(int displayState, MediaRoute2Info routeInfo, IUndoMediaTransferCallback undoCallback) {}
    @Override public void updateMediaTapToTransferReceiverDisplay(int displayState, MediaRoute2Info routeInfo, Icon appIcon, CharSequence appName) {}
    @Override public void registerNearbyMediaDevicesProvider(INearbyMediaDevicesProvider provider) {}
    @Override public void unregisterNearbyMediaDevicesProvider(INearbyMediaDevicesProvider provider) {}
    @Override public void dumpProto(String[] args, ParcelFileDescriptor pfd) {}
    @Override public void showRearDisplayDialog(int currentBaseState) {}
    @Override public void moveFocusedTaskToFullscreen(int displayId) {}
    @Override public void moveFocusedTaskToStageSplit(int displayId, boolean leftOrTop) {}
    @Override public void setSplitscreenFocus(boolean leftOrTop) {}
    @Override public void showMediaOutputSwitcher(String targetPackageName, UserHandle targetUserHandle, MediaSession.Token sessionToken) {}
    @Override public void moveFocusedTaskToDesktop(int displayId) {}
}
