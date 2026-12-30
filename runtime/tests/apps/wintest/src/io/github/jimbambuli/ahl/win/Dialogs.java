package io.github.jimbambuli.ahl.win;
import android.content.Intent;
import android.content.pm.PackageInstaller;
/** An app that opens the dialog "do" names in a task of its own: the system's for an installation (as an app store's session) or a removal, or an activity of this app. */
public class Dialogs extends Main {
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); setIntent(i); }
    @Override protected void onResume() {
        super.onResume();
        String what = getIntent().getStringExtra("do");
        if (what == null) return;
        getIntent().removeExtra("do");
        getWindow().getDecorView().postDelayed(() -> open(what), 500);
    }
    private void open(String what) {
        try {
            switch (what) {
                case "delete": own(new Intent(Intent.ACTION_DELETE, android.net.Uri.parse("package:" + getIntent().getStringExtra("package")))); break;
                case "install": install(); break;
                case "asks": own(new Intent(this, Asks.class)); break;
                case "floats": own(new Intent(this, Floats.class)); break;
                case "grows": own(new Intent(this, Grows.class)); break;
                case "other": own(new Intent().setClassName(getIntent().getStringExtra("package"), "io.github.jimbambuli.ahl.win." + getIntent().getStringExtra("class"))); break;
                case "over": own(new Intent(this, Over.class)); break;
            }
        } catch (Exception e) { log("dialogs " + what + ": " + e); }
    }
    private void own(Intent i) { startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); }
    /** itself again: an update, which Android asks the user for */
    private void install() throws Exception {
        PackageInstaller all = getPackageManager().getPackageInstaller();
        int id = all.createSession(new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL));
        try (PackageInstaller.Session s = all.openSession(id)) {
            try (var in = new java.io.FileInputStream(getPackageCodePath()); var out = s.openWrite("base", 0, -1)) { in.transferTo(out); s.fsync(out); }
            String done = getPackageName() + ".INSTALL";
            registerReceiver(new android.content.BroadcastReceiver() {
                @Override public void onReceive(android.content.Context c, Intent i) {
                    log("dialogs install: status " + i.getIntExtra(PackageInstaller.EXTRA_STATUS, -99));
                    if (i.getIntExtra(PackageInstaller.EXTRA_STATUS, -99) == PackageInstaller.STATUS_PENDING_USER_ACTION) own(i.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class));
                }
            }, new android.content.IntentFilter(done), RECEIVER_NOT_EXPORTED);
            s.commit(android.app.PendingIntent.getBroadcast(this, id, new Intent(done).setPackage(getPackageName()), android.app.PendingIntent.FLAG_MUTABLE).getIntentSender());
        }
    }
}
