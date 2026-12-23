package io.github.jimbambuli.ahl.desktopfiles;

import static android.media.projection.IMediaProjectionManager.EXTRA_PACKAGE_REUSING_GRANTED_CONSENT;
import static android.media.projection.IMediaProjectionManager.EXTRA_USER_REVIEW_GRANTED_CONSENT;
import static android.media.projection.ReviewGrantedConsentResult.RECORD_CANCEL;
import static android.media.projection.ReviewGrantedConsentResult.RECORD_CONTENT_DISPLAY;
import static android.view.WindowManager.LayoutParams.SYSTEM_FLAG_HIDE_NON_SYSTEM_OVERLAY_WINDOWS;

import android.app.Activity;
import android.app.ActivityOptions;
import android.app.AlertDialog;
import android.content.Context;
import android.content.DialogInterface;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.media.projection.IMediaProjection;
import android.media.projection.IMediaProjectionManager;
import android.media.projection.MediaProjectionManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Parcel;
import android.os.RemoteException;
import android.os.ResultReceiver;
import android.os.ServiceManager;
import android.text.BidiFormatter;
import android.text.TextPaint;
import android.text.TextUtils;
import android.util.Log;
import android.view.Display;

/**
 * Android's consent to an app's screen capture (MediaProjection; owner's decision 18.12.2026, G15): AOSP's consent of
 * SystemUI's MediaProjectionPermissionActivity as this world has it (config_mediaProjectionPermissionDialogComponent names
 * this activity). Android's dialog with AOSP's text ("Share your screen with APP?", the entire screen: this world's display;
 * no "one app", whose selection needs SystemUI's recents), then the desktop's: the broker asks the desktop's ScreenCast
 * portal (ahl.app_config "desktop screencast", ahl.DesktopScreenCast). Only both yes give the app the projection
 * (MediaProjectionManagerService.createProjection, as AOSP's activity); its source is Android's display, the portal's
 * stream is not used. As in AOSP: an app that may project without asking (app op PROJECT_MEDIA) gets no Android dialog
 * (the desktop is asked still); the review of a consent an app uses again (MediaProjectionManagerService starts this
 * activity with EXTRA_USER_REVIEW_GRANTED_CONSENT) is the same dialog, its answer given to the service.
 */
public final class DesktopScreenCast extends Activity {
    private static final float MAX_APP_NAME_SIZE_PX = 500f;
    private IMediaProjectionManager service;
    private String pkg;
    private int uid;
    private boolean review, ended;
    private ActivityOptions.LaunchCookie cookie;   // the one task to capture, only for an app that may project without asking (AOSP's)
    private AlertDialog dialog;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Intent in = getIntent();
        review = in.getBooleanExtra(EXTRA_USER_REVIEW_GRANTED_CONSENT, false);
        pkg = getLaunchedFromPackage();
        if (getCallingPackage() == null) {   // started without a result to give: only the service's review names the app
            if (!in.hasExtra(EXTRA_PACKAGE_REUSING_GRANTED_CONSENT)) { cancelled("not started for a result"); return; }
            pkg = in.getStringExtra(EXTRA_PACKAGE_REUSING_GRANTED_CONSENT);
        }
        ApplicationInfo a;
        try { a = getPackageManager().getApplicationInfo(pkg, 0); uid = a.uid; }
        catch (PackageManager.NameNotFoundException | NullPointerException e) { cancelled("no package " + pkg); return; }
        service = IMediaProjectionManager.Stub.asInterface(ServiceManager.getService(Context.MEDIA_PROJECTION_SERVICE));
        try {
            if (service.hasProjectionPermission(uid, pkg)) {
                cookie = in.getParcelableExtra(MediaProjectionManager.EXTRA_LAUNCH_COOKIE, ActivityOptions.LaunchCookie.class);
                Log.i(DesktopOpen.TAG, "screen capture: " + pkg + " may project without Android's dialog");
                desktop();
                return;
            }
        } catch (RemoteException e) { cancelled(e.toString()); return; }
        String name = appName(a);
        dialog = new AlertDialog.Builder(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight)   // SystemUI's: the system's light or dark
                .setTitle(getString(R.string.media_projection_entry_app_permission_dialog_title, name))
                .setMessage(getString(R.string.media_projection_entry_app_permission_dialog_warning_entire_screen, name))
                .setPositiveButton(R.string.media_projection_entry_app_permission_dialog_continue_entire_screen, (d, w) -> desktop())
                .setNegativeButton(android.R.string.cancel, (d, w) -> cancelled("no in Android's dialog"))
                .setOnCancelListener(d -> cancelled("Android's dialog cancelled"))
                .create();
        dialog.create();
        dialog.getButton(DialogInterface.BUTTON_POSITIVE).setFilterTouchesWhenObscured(true);   // AOSP's, against overlays
        dialog.getWindow().addSystemFlags(SYSTEM_FLAG_HIDE_NON_SYSTEM_OVERLAY_WINDOWS);
        dialog.show();
        Log.i(DesktopOpen.TAG, "screen capture: Android's dialog for " + pkg);
    }

    /** the desktop's consent: the broker asks its ScreenCast portal, the answer comes back on the main thread */
    private void desktop() {
        Log.i(DesktopOpen.TAG, "screen capture: " + pkg + ": the desktop asked");
        Bundle x = new Bundle();
        x.putString("package", pkg);
        ResultReceiver answer = new ResultReceiver(new Handler(Looper.getMainLooper())) {
            @Override protected void onReceiveResult(int code, Bundle r) { if (code == 0) granted(); else cancelled("no in the desktop's dialog"); }
        };
        // as a plain ResultReceiver (its binder): the broker has not this class
        Parcel p = Parcel.obtain();
        answer.writeToParcel(p, 0);
        p.setDataPosition(0);
        x.putParcelable("result", ResultReceiver.CREATOR.createFromParcel(p));
        p.recycle();
        try { DesktopOpen.call("desktop", "screencast", x); }
        catch (RuntimeException e) { cancelled("the desktop: " + e); }
    }

    /** yes in both: the projection (as AOSP's createOrReuseProjection) for the app */
    private void granted() {
        if (ended) return;
        try {
            IMediaProjection p = review ? service.getProjection(uid, pkg) : null;
            if (p == null) p = service.createProjection(uid, pkg, MediaProjectionManager.TYPE_SCREEN_CAPTURE, false, Display.DEFAULT_DISPLAY);
            if (cookie != null) p.setLaunchCookie(cookie);
            Intent r = new Intent();
            r.putExtra(MediaProjectionManager.EXTRA_MEDIA_PROJECTION, p.asBinder());
            setResult(RESULT_OK, r);
            Log.i(DesktopOpen.TAG, "screen capture: " + pkg + ": the projection of Android's display");
            end(RECORD_CONTENT_DISPLAY, p);
        } catch (RemoteException e) { cancelled(e.toString()); }
    }

    private void cancelled(String why) {
        if (ended) return;
        Log.i(DesktopOpen.TAG, "screen capture: " + pkg + ": " + why);
        setResult(RESULT_CANCELED);
        end(RECORD_CANCEL, null);
    }

    /** the review's answer to the service (AOSP's setReviewedConsentIfNeeded), then the end */
    private void end(int consent, IMediaProjection p) {
        if (ended) return;
        ended = true;
        if (review) try { service.setUserReviewGrantedConsentResult(consent, p); }
            catch (RemoteException | RuntimeException e) { Log.w(DesktopOpen.TAG, "screen capture: the review's answer: " + e); }
        super.finish();
    }

    @Override public void finish() { end(RECORD_CANCEL, null); }   // without an answer: no (AOSP's)

    @Override protected void onDestroy() {
        super.onDestroy();
        if (dialog != null) { dialog.setOnCancelListener(null); dialog.dismiss(); }
    }

    /** the app's label as AOSP's dialog shows it: up to a line break, ellipsized, bidi-wrapped; else the package */
    private String appName(ApplicationInfo a) {
        String label = a.loadLabel(getPackageManager()).toString();
        for (int o = 0; o < label.length(); ) {
            int c = label.codePointAt(o), t = Character.getType(c);
            if (t == Character.LINE_SEPARATOR || t == Character.CONTROL || t == Character.PARAGRAPH_SEPARATOR) { label = label.substring(0, o) + "…"; break; }
            o += Character.charCount(c);
        }
        if (label.isEmpty()) return pkg;
        TextPaint paint = new TextPaint();
        paint.setTextSize(42);
        String n = BidiFormatter.getInstance().unicodeWrap(TextUtils.ellipsize(label, paint, MAX_APP_NAME_SIZE_PX, TextUtils.TruncateAt.END).toString());
        return n == null || n.isEmpty() ? pkg : n;
    }
}
