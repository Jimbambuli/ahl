package io.github.jimbambuli.ahl.share;

import android.app.Activity;
import android.content.*;
import android.net.Uri;
import android.os.Bundle;
import android.widget.*;

/** Choosers and desktop targets (public SDK): open a link (two candidates), open and share a file of its provider. */
public class Main extends Activity {
    static void log(String s) { System.err.println("SH " + s); }
    static final Uri FILE = Uri.parse("content://io.github.jimbambuli.ahl.share.files/note.txt"), PIC = Uri.parse("content://io.github.jimbambuli.ahl.share.files/picture.png");
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout l = new LinearLayout(this); l.setOrientation(LinearLayout.VERTICAL);
        button(l, "Open link", new Intent(Intent.ACTION_VIEW, Uri.parse("https://example.org/a?b=c")));
        button(l, "Open file", new Intent(Intent.ACTION_VIEW).setDataAndType(PIC, "image/png").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
        button(l, "Open without grant", new Intent(Intent.ACTION_VIEW).setDataAndType(PIC, "image/png"));
        button(l, "Share text", Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "Hello world").putExtra(Intent.EXTRA_SUBJECT, "Subject"), "Share"));
        button(l, "Share file", Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, PIC).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null));
        button(l, "Write mail", new Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:a@example.org?subject=Greetings")).putExtra(Intent.EXTRA_TEXT, "Text"));
        setContentView(l);
        log("resolve https " + getPackageManager().resolveActivity(new Intent(Intent.ACTION_VIEW, Uri.parse("https://example.org/")), 0).activityInfo.name);
        String go = getIntent().getStringExtra("go");
        if (go != null) new Thread(() -> go(go.split(","))).start();   // the steps one after the other, off the main thread
    }

    /** Without a chooser (tests/smoke/share.sh on the device world, whose views carry no text): the targets Android's
     *  choosers would list for each intent (queryIntentActivities), then the intents named, each to the desktop's package
     *  (its targets "Desktop application" and "E-mail (desktop)"): link, file, nogrant, mail, sharetext, sharefile */
    void go(String[] steps) {
        Intent[] q = {new Intent(Intent.ACTION_VIEW, Uri.parse("https://example.org/")), new Intent(Intent.ACTION_VIEW).setDataAndType(PIC, "image/png"),
                new Intent(Intent.ACTION_SEND).setType("text/plain"), new Intent(Intent.ACTION_SEND).setType("image/png"),
                new Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:a@example.org"))};
        String[] n = {"view-https", "view-file", "send-text", "send-file", "sendto-mailto"};
        for (int k = 0; k < q.length; k++) {
            StringBuilder t = new StringBuilder();
            for (android.content.pm.ResolveInfo r : getPackageManager().queryIntentActivities(q[k], android.content.pm.PackageManager.MATCH_DEFAULT_ONLY))
                t.append(' ').append(r.activityInfo.packageName).append('/').append(r.activityInfo.name).append('=').append(r.loadLabel(getPackageManager()));
            log("targets " + n[k] + t);
        }
        String D = "io.github.jimbambuli.ahl.desktopfiles";
        for (String s : steps) {
            Intent i;
            switch (s) {
                case "link": i = new Intent(Intent.ACTION_VIEW, Uri.parse("https://example.org/a?b=c")); break;
                case "file": i = new Intent(Intent.ACTION_VIEW).setDataAndType(PIC, "image/png").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION); break;
                case "nogrant": i = new Intent(Intent.ACTION_VIEW).setDataAndType(PIC, "image/png"); break;
                case "mail": i = new Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:a@example.org?subject=Greetings")).putExtra(Intent.EXTRA_TEXT, "Text"); break;
                case "sharetext": i = new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "Hello world").putExtra(Intent.EXTRA_SUBJECT, "Subject")
                        .setComponent(new ComponentName(D, D + ".DesktopMail")); break;
                case "sharefile": i = new Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, PIC).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        .setComponent(new ComponentName(D, D + ".DesktopOpen")); break;
                case "mailfile": i = new Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, PIC).putExtra(Intent.EXTRA_TEXT, "Picture").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        .setComponent(new ComponentName(D, D + ".DesktopMail")); break;
                default: log("FAILED step " + s); continue;
            }
            if (i.getComponent() == null) i.setPackage(D);
            try { startActivity(i); log("started " + s); } catch (RuntimeException e) { log("FAILED " + s + " " + e); }
            try { Thread.sleep(1500); } catch (InterruptedException e) { }
        }
        log("done");
    }
    void button(LinearLayout l, String t, Intent i) {
        Button b = new Button(this); b.setText(t); b.setAllCaps(false);
        b.setOnClickListener(v -> { try { startActivity(i); log("started " + t); } catch (RuntimeException e) { log("FAILED " + t + " " + e); } });
        l.addView(b);
    }
    public static class Viewer extends Activity {
        @Override protected void onCreate(Bundle b) { super.onCreate(b); log("viewer " + getIntent().getData() + " referrer " + getReferrer()); finish(); }
    }
    public static class Receiver extends Activity {
        @Override protected void onCreate(Bundle b) { super.onCreate(b); log("receiver " + getIntent().getStringExtra(Intent.EXTRA_TEXT)); finish(); }
    }
}
