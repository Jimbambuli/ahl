package io.github.jimbambuli.ahl.dev;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.pm.PackageManager;
import android.hardware.biometrics.BiometricManager;
import android.hardware.biometrics.BiometricManager.Authenticators;
import android.hardware.biometrics.BiometricPrompt;
import android.hardware.fingerprint.FingerprintManager;
import android.os.CancellationSignal;

class Bio implements Main.Cmd {
    final Activity a;
    static CancellationSignal cancel;
    Bio(Activity a) { this.a = a; }
    static void log(String s) { Main.log("bio " + s); }

    public void run(String c) {
        BiometricManager bm = a.getSystemService(BiometricManager.class);
        FingerprintManager fm = a.getSystemService(FingerprintManager.class);
        switch (c) {
            case "caps":
                log("feature " + a.getPackageManager().hasSystemFeature(PackageManager.FEATURE_FINGERPRINT) + " manager " + (bm != null) + " fingerprint " + (fm != null));
                Main.try_("bio can strong", () -> bm.canAuthenticate(Authenticators.BIOMETRIC_STRONG));
                Main.try_("bio can weak", () -> bm.canAuthenticate(Authenticators.BIOMETRIC_WEAK));
                Main.try_("bio can credential", () -> bm.canAuthenticate(Authenticators.DEVICE_CREDENTIAL));
                Main.try_("bio can both", () -> bm.canAuthenticate(Authenticators.BIOMETRIC_STRONG | Authenticators.DEVICE_CREDENTIAL));
                Main.try_("bio can invalid", () -> bm.canAuthenticate(1 << 20));
                Main.try_("bio label", () -> bm.getStrings(Authenticators.BIOMETRIC_STRONG).getButtonLabel());
                if (fm != null) { Main.try_("bio detected", fm::isHardwareDetected); Main.try_("bio enrolled", fm::hasEnrolledFingerprints); }
                Main.try_("bio secure", () -> a.getSystemService(KeyguardManager.class).isDeviceSecure() + " locked " + a.getSystemService(KeyguardManager.class).isDeviceLocked());
                break;
            case "can": Main.try_("bio can", () -> bm.canAuthenticate(Authenticators.BIOMETRIC_STRONG)); break;
            case "prompt": prompt(Authenticators.BIOMETRIC_STRONG, true); break;
            case "weak": prompt(Authenticators.BIOMETRIC_WEAK, true); break;
            case "weakcancel": prompt(Authenticators.BIOMETRIC_WEAK | Authenticators.DEVICE_CREDENTIAL, false); break;   // no negative button of the app: Cancel
            case "dialog":   // BiometricPrompt's dialog started by an app (it is the system's: refused)
                Main.try_("bio dialog", () -> { a.startActivity(new android.content.Intent().setClassName("io.github.jimbambuli.ahl.desktopfiles",
                        "io.github.jimbambuli.ahl.desktopfiles.DesktopBiometricPrompt")); return "started"; });
                break;
            case "both": prompt(Authenticators.BIOMETRIC_STRONG | Authenticators.DEVICE_CREDENTIAL, false); break;
            case "credential": prompt(Authenticators.DEVICE_CREDENTIAL, false); break;
            // the app's fallback options: N of them, with the sensor (weak) or beside the credential alone (credential)
            case "weakoptions1": case "weakoptions2": prompt(Authenticators.BIOMETRIC_WEAK, false, c.charAt(11) - '0', false); break;
            case "weaklist": prompt(Authenticators.BIOMETRIC_WEAK, true, 0, true); break;
            case "credentialoptions1": case "credentialoptions2": prompt(Authenticators.DEVICE_CREDENTIAL, false, c.charAt(17) - '0', false); break;
            case "credentiallist": prompt(Authenticators.DEVICE_CREDENTIAL, false, 1, true); break;
            case "cancel": cancel.cancel(); break;
            case "afternegative":   // until the prompt's negative button was pressed (a test's next step after the user's), at most 60 s
                try { log("after negative " + negative.await(60, java.util.concurrent.TimeUnit.SECONDS)); } catch (InterruptedException e) { }
                break;
            case "fp":
                cancel = new CancellationSignal();
                Main.try_("bio fp", () -> { fm.authenticate(null, cancel, 0, new FingerprintManager.AuthenticationCallback() {
                    @Override public void onAuthenticationError(int e, CharSequence s) { log("fp error " + e + " " + s); }
                    @Override public void onAuthenticationHelp(int e, CharSequence s) { log("fp help " + e + " " + s); }
                    @Override public void onAuthenticationSucceeded(FingerprintManager.AuthenticationResult r) { log("fp succeeded"); }
                    @Override public void onAuthenticationFailed() { log("fp failed"); }
                }, null); return "started"; });
                break;
            default: throw new IllegalArgumentException(c);
        }
    }
    final java.util.concurrent.CountDownLatch negative = new java.util.concurrent.CountDownLatch(1);
    void prompt(int authenticators, boolean negative) { prompt(authenticators, negative, 0, false); }
    void prompt(int authenticators, boolean negative, int options, boolean list) {
        cancel = new CancellationSignal();
        BiometricPrompt.Builder b = new BiometricPrompt.Builder(a).setTitle("Title").setSubtitle("Subtitle").setDescription("Description").setAllowedAuthenticators(authenticators);
        if (negative) b.setNegativeButton("Password", a.getMainExecutor(), (d, w) -> { log("negative " + w); this.negative.countDown(); });
        for (int i = 0; i < options; i++) {   // (BiometricPrompt.Builder.addFallbackOption, API 36.1; icons: BiometricManager's account 2, QR code 1)
            final int k = i;
            try {
                BiometricPrompt.Builder.class.getMethod("addFallbackOption", CharSequence.class, int.class, java.util.concurrent.Executor.class, android.content.DialogInterface.OnClickListener.class)
                        .invoke(b, i == 0 ? "Other account" : "Scan a code", i == 0 ? 2 : 1, a.getMainExecutor(), (android.content.DialogInterface.OnClickListener) (d, w) -> log("option " + k));
            } catch (ReflectiveOperationException e) { log("no fallback option: " + e); }
        }
        if (list) b.setContentView(new android.hardware.biometrics.PromptVerticalListContentView.Builder().setDescription("What the app asks for")
                .addListItem(new android.hardware.biometrics.PromptContentItemBulletedText("Your name"))
                .addListItem(new android.hardware.biometrics.PromptContentItemPlainText("Your address")).build());
        Main.try_("bio prompt", () -> { b.build().authenticate(cancel, a.getMainExecutor(), new BiometricPrompt.AuthenticationCallback() {
            @Override public void onAuthenticationError(int e, CharSequence s) { log("error " + e + " " + s); }
            @Override public void onAuthenticationHelp(int e, CharSequence s) { log("help " + e + " " + s); }
            @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult r) { log("succeeded " + r.getAuthenticationType()); }
            @Override public void onAuthenticationFailed() { log("failed"); }
        }); return "shown"; });
    }
}
