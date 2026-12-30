package ahl;

import android.content.ComponentName;
import android.content.Context;
import android.hardware.biometrics.IBiometricSysuiCallback;
import android.hardware.biometrics.IBiometricSysuiEvents;
import android.hardware.biometrics.PromptInfo;
import android.os.Bundle;
import android.os.RemoteException;
import android.os.UserHandle;
import android.view.SurfaceControlViewHost.SurfacePackage;

/** BiometricService's dialog (IBiometricSysuiEvents, SystemUI's AuthController): AhlDesktopFiles' DesktopBiometricPrompt, a window of the desktop. */
final class DesktopPrompt extends IBiometricSysuiEvents.Stub {
    private final Context ctx;
    private static final ComponentName PROMPT =
            new ComponentName(AppConfig.DESKTOP_FILES, AppConfig.DESKTOP_FILES + ".DesktopBiometricPrompt");
    private static final int PROMPT_CONNECT = 1, PROMPT_AUTHENTICATED = 2, PROMPT_HELP = 3, PROMPT_ERROR = 4, PROMPT_HIDE = 5;
    private final android.os.Handler prompts;
    private final android.os.Messenger promptBar;
    private long promptId = -1;
    private android.os.Messenger promptDialog;
    private IBiometricSysuiCallback promptReceiver;
    private final java.util.ArrayList<android.os.Message> promptQueue = new java.util.ArrayList<>();

    private DesktopPrompt(Context ctx) {
        this.ctx = ctx;
        android.os.HandlerThread p = new android.os.HandlerThread("desktop biometric prompt");
        p.start();
        prompts = p.getThreadHandler();
        promptBar = new android.os.Messenger(new android.os.Handler(p.getLooper(), this::promptConnected));
    }
    static void register(Context ctx) throws RemoteException {
        android.hardware.biometrics.IBiometricService.Stub.asInterface(android.os.ServiceManager.getService(Context.BIOMETRIC_SERVICE))
                .registerSysuiEvents(new DesktopPrompt(ctx));
    }

    @Override public void showAuthenticationDialog(PromptInfo promptInfo, IBiometricSysuiCallback callback, int[] sensorIds,
            boolean credentialAllowed, boolean requireConfirmation, int userId, long operationId, String opPackageName, long requestId) {
        prompts.post(() -> {
            if (promptId != -1) promptSend(PROMPT_HIDE, 0, 0, 0, null);
            promptId = requestId; promptDialog = null; promptReceiver = callback; promptQueue.clear();
            Bundle x = new Bundle();
            x.putParcelable("prompt", promptInfo);
            x.putBinder("receiver", callback.asBinder());
            x.putIntArray("sensorIds", sensorIds);
            x.putBoolean("credentialAllowed", credentialAllowed);
            x.putBoolean("requireConfirmation", requireConfirmation);
            x.putInt("userId", userId);
            x.putLong("operationId", operationId);
            x.putString("opPackageName", opPackageName);
            x.putLong("requestId", requestId);
            x.putParcelable("statusbar", promptBar);
            x.putParcelable("desktopKey", DesktopKey.forPrompt(userId));
            // a task of its own each time: into the one of a dialog that is still ending Android starts nothing (the same intent), it only brings it to the front
            android.content.Intent i = new android.content.Intent().setComponent(PROMPT)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK | android.content.Intent.FLAG_ACTIVITY_MULTIPLE_TASK).putExtras(x);
            int appUid = -1;
            try { appUid = ctx.getPackageManager().getPackageUidAsUser(opPackageName, userId); }
            catch (android.content.pm.PackageManager.NameNotFoundException e) { }
            // the dialog the app asked for: its window is activated as the app's own start would be
            DesktopTasks.systemStartFor(AppConfig.DESKTOP_FILES, appUid);
            DesktopTasks.dialogFor(PROMPT, opPackageName);
            try {
                ctx.startActivityAsUser(i, UserHandle.CURRENT);
                D.log("broker: biometric prompt of " + opPackageName + " (request " + requestId + "): the dialog started");
            } catch (RuntimeException e) {
                D.warn("broker: biometric prompt of " + opPackageName + ": no dialog: " + e);
                DesktopTasks.systemStartFor(AppConfig.DESKTOP_FILES, -1);
                promptId = -1;
                try { callback.onDialogDismissed(android.hardware.biometrics.BiometricPrompt.DISMISSED_REASON_ERROR_NO_WM, null); }
                catch (RemoteException r) { }
            }
        });
    }
    @Override public void onBiometricAuthenticated(int modality) { prompts.post(() -> promptSend(PROMPT_AUTHENTICATED, modality, 0, 0, null)); }
    @Override public void onBiometricHelp(int modality, String message) { prompts.post(() -> promptSend(PROMPT_HELP, modality, 0, 0, message)); }
    @Override public void onBiometricError(int modality, int error, int vendorCode) { prompts.post(() -> promptSend(PROMPT_ERROR, modality, error, vendorCode, null)); }
    @Override public void hideAuthenticationDialog(long requestId) {
        prompts.post(() -> {
            if (requestId != promptId) return;
            promptSend(PROMPT_HIDE, 0, 0, 0, null);
            promptId = -1;
        });
    }
    private void promptSend(int what, int modality, int error, int vendorCode, String message) {
        if (promptId == -1) return;
        android.os.Message m = android.os.Message.obtain(null, what);
        m.getData().putLong("requestId", promptId);
        m.getData().putInt("modality", modality);
        m.getData().putInt("error", error);
        m.getData().putInt("vendorCode", vendorCode);
        m.getData().putString("message", message);
        if (promptDialog == null) { promptQueue.add(m); return; }
        try { promptDialog.send(m); } catch (RemoteException e) { D.warn("broker: biometric prompt: the dialog is gone: " + e); }
    }
    private boolean promptConnected(android.os.Message m) {
        if (m.what != PROMPT_CONNECT || m.replyTo == null) return true;
        long id = m.getData().getLong("requestId");
        if (id != promptId) {
            android.os.Message h = android.os.Message.obtain(null, PROMPT_HIDE);
            h.getData().putLong("requestId", id);
            try { m.replyTo.send(h); } catch (RemoteException e) { }
            return true;
        }
        promptDialog = m.replyTo;
        // its process ends without an answer (a crash, no memory): cancelled, as a dialog whose window the desktop closed. One answered or hidden is no session of BiometricService any more
        try { promptDialog.getBinder().linkToDeath(() -> prompts.post(() -> promptDied(id)), 0); }
        catch (RemoteException e) { promptDied(id); return true; }
        for (android.os.Message q : promptQueue) try { promptDialog.send(q); } catch (RemoteException e) { break; }
        promptQueue.clear();
        return true;
    }

    private void promptDied(long id) {
        if (id != promptId) return;
        D.log("broker: biometric prompt: the dialog of request " + id + " ended with its process");
        promptId = -1;
        try { promptReceiver.onDialogDismissed(android.hardware.biometrics.BiometricPrompt.DISMISSED_REASON_USER_CANCEL, null); }
        catch (RemoteException e) { }
    }

    // a prompt inside an app's own window or beside a second display's: the dialog is a window of its own
    @Override public void onSurfacePackageAvailable(long requestId, SurfacePackage surfacePackage, int width, int height) {}
    @Override public void resumeAuthentication(long sessionId) {}
    @Override public void pauseAuthentication(long sessionId) {}
    @Override public void setIsAuthenticationDelayed(long sessionId, boolean isDelayed) {}
    @Override public void onNextTranslationOffsetUpdated(long requestId, int offset) {}
}
