package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.content.Intent;
import android.net.MailTo;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.util.Log;
import java.util.ArrayList;
import java.util.Arrays;

/**
 * "E-mail (desktop)": an e-mail in the desktop's mail program (the Email portal's ComposeEmail through the broker,
 * ahl.app_config "desktop" mail): addresses, subject and text of a mailto: link and of the intent's extras, its files
 * (EXTRA_STREAM) as attachments, read here with the rights this target got; a file that it or the sender may not read is left out.
 */
public final class DesktopMail extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        try { mail(getIntent()); }
        catch (RuntimeException e) { Log.w(DesktopOpen.TAG, "desktop mail " + getIntent() + ": " + e); }
        finish();
    }

    private void mail(Intent i) {
        Bundle x = new Bundle();
        ArrayList<String> to = new ArrayList<>(), cc = new ArrayList<>(), bcc = new ArrayList<>();
        Uri d = i.getData();
        if (d != null && "mailto".equals(d.getScheme())) {
            MailTo m = MailTo.parse(d.toString());
            if (m.getTo() != null && !m.getTo().isEmpty()) to.addAll(Arrays.asList(m.getTo().split(",\\s*")));
            if (m.getCc() != null && !m.getCc().isEmpty()) cc.addAll(Arrays.asList(m.getCc().split(",\\s*")));
            if (m.getSubject() != null) x.putString("subject", m.getSubject());
            if (m.getBody() != null) x.putString("body", m.getBody());
        }
        add(to, i.getStringArrayExtra(Intent.EXTRA_EMAIL)); add(cc, i.getStringArrayExtra(Intent.EXTRA_CC)); add(bcc, i.getStringArrayExtra(Intent.EXTRA_BCC));
        if (!to.isEmpty()) x.putStringArrayList("addresses", to);
        if (!cc.isEmpty()) x.putStringArrayList("cc", cc);
        if (!bcc.isEmpty()) x.putStringArrayList("bcc", bcc);
        CharSequence s = i.getCharSequenceExtra(Intent.EXTRA_SUBJECT), t = i.getCharSequenceExtra(Intent.EXTRA_TEXT);
        if (s != null) x.putString("subject", s.toString());
        if (t != null) x.putString("body", t.toString());
        ArrayList<Uri> streams = new ArrayList<>();
        if (Intent.ACTION_SEND_MULTIPLE.equals(i.getAction())) { ArrayList<Uri> l = i.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri.class); if (l != null) streams.addAll(l); }
        else if (Intent.ACTION_SEND.equals(i.getAction()) && i.getParcelableExtra(Intent.EXTRA_STREAM, Uri.class) != null) streams.add(i.getParcelableExtra(Intent.EXTRA_STREAM, Uri.class));
        ArrayList<ParcelFileDescriptor> fds = new ArrayList<>();
        ArrayList<String> names = new ArrayList<>();
        for (Uri u : streams) {
            Bundle f = new Bundle();
            if (u == null || !"content".equals(u.getScheme())) continue;
            if (!DesktopOpen.senderReads(this, u)) { Log.w(DesktopOpen.TAG, "desktop mail: the sender may not read " + u); continue; }
            if (!DesktopOpen.file(this, u, f)) continue;
            fds.add(f.getParcelable("fd", ParcelFileDescriptor.class)); names.add(f.getString("name"));
        }
        if (!fds.isEmpty()) { x.putParcelableArrayList("fds", fds); x.putStringArrayList("names", names); }
        Log.i(DesktopOpen.TAG, "desktop mail: " + fds.size() + " attachment(s) of " + streams.size());
        DesktopOpen.call("desktop", "mail", x);
    }
    private static void add(ArrayList<String> l, String[] a) { if (a != null) for (String v : a) if (v != null && !v.isEmpty()) l.add(v); }
}
