package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.content.ClipData;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.provider.DocumentsContract;
import android.util.Log;
import android.webkit.MimeTypeMap;
import java.util.ArrayList;
import java.util.Arrays;

/**
 * Android's file picker as the desktop's file dialog (owner's decision of 21.12.2026, round R73): the system's document
 * manager (role SYSTEM_DOCUMENT_MANAGER, in place of DocumentsUI) for OPEN_DOCUMENT, GET_CONTENT (what Android's photo
 * picker does not take: MediaProvider's picker hands it on to the document manager), CREATE_DOCUMENT and
 * OPEN_DOCUMENT_TREE. The broker asks the FileChooser portal (ahl.app_config "pick", ahl.DesktopPicks); what the user
 * picked are documents of this package's provider (DesktopDocuments), given to the app with the grants DocumentsUI's picker
 * gives (ActionHandler.onPickFinished): GET_CONTENT read, OPEN_DOCUMENT and CREATE_DOCUMENT read, write and persistable,
 * OPEN_DOCUMENT_TREE also the prefix; several files as the result's ClipData. Cancelled in the dialog: RESULT_CANCELED.
 * No window of its own (translucent, in the app's task): the dialog is the desktop's.
 */
public final class DesktopPicker extends Activity {
    static final String AUTHORITY = "io.github.jimbambuli.ahl.desktopfiles.documents";
    private String action;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Intent in = getIntent();
        action = in.getAction();
        // a picker recreated after its process went: the portal's answer went with it
        if (b != null || getCallingPackage() == null) { done(RESULT_CANCELED, null, b != null ? "recreated" : "not started for a result"); return; }
        Bundle x = new Bundle();
        String kind = Intent.ACTION_CREATE_DOCUMENT.equals(action) ? "save" : Intent.ACTION_OPEN_DOCUMENT_TREE.equals(action) ? "tree" : "open";
        x.putString("action", kind);
        x.putBoolean("multiple", in.getBooleanExtra(Intent.EXTRA_ALLOW_MULTIPLE, false));
        x.putStringArrayList("mimes", mimes(in));
        x.putString("title", getString(kind.equals("save") ? R.string.picker_save : kind.equals("tree") ? R.string.picker_folder
                : in.getBooleanExtra(Intent.EXTRA_ALLOW_MULTIPLE, false) ? R.string.picker_open_files : R.string.picker_open));
        if (kind.equals("save")) x.putString("name", name(in));
        String folder = ours(in.getParcelableExtra(DocumentsContract.EXTRA_INITIAL_URI, Uri.class));
        if (folder != null) x.putString("folder", folder);
        x.putParcelable("messenger", new Messenger(new Handler(Looper.getMainLooper()) {
            @Override public void handleMessage(Message m) { answer(m.what, m.getData().getStringArrayList("ids")); }
        }));
        Log.i(DesktopOpen.TAG, "picker: " + action + " for " + getCallingPackage() + ": the desktop's dialog");
        try { DesktopOpen.call("pick", kind, x); }
        catch (RuntimeException e) { done(RESULT_CANCELED, null, "the desktop: " + e); }
    }

    /** the types the app takes: EXTRA_MIME_TYPES, else the intent's (DocumentsUI's State.acceptMimes) */
    private static ArrayList<String> mimes(Intent in) {
        String[] m = in.getStringArrayExtra(Intent.EXTRA_MIME_TYPES);
        if (m == null || m.length == 0) m = new String[] {in.getType() != null ? in.getType() : "*/*"};
        return new ArrayList<>(Arrays.asList(m));
    }

    /** the new file's name the app proposes (EXTRA_TITLE), with its type's extension where it has none */
    private static String name(Intent in) {
        String n = in.getStringExtra(Intent.EXTRA_TITLE);
        if (n == null || n.isEmpty()) n = "file";
        String ext = in.getType() == null ? null : MimeTypeMap.getSingleton().getExtensionFromMimeType(in.getType());
        return n.indexOf('.') < 0 && ext != null ? n + "." + ext : n;
    }

    /** the document of this provider a Uri names (the dialog starts in its folder), else null */
    private static String ours(Uri u) {
        if (u == null || !AUTHORITY.equals(u.getAuthority())) return null;
        try { return DocumentsContract.getDocumentId(u); }
        catch (IllegalArgumentException e) {
            try { return DocumentsContract.getTreeDocumentId(u); } catch (IllegalArgumentException f) { return null; }
        }
    }

    private void answer(int what, ArrayList<String> ids) {
        if (isFinishing()) return;
        if (what == 1) { done(RESULT_CANCELED, null, "cancelled in the desktop's dialog"); return; }
        if (what != 0 || ids == null || ids.isEmpty()) { done(RESULT_CANCELED, null, "the desktop's dialog failed"); return; }
        boolean tree = Intent.ACTION_OPEN_DOCUMENT_TREE.equals(action);
        Uri[] uris = new Uri[ids.size()];
        for (int i = 0; i < uris.length; i++) uris[i] = tree ? DocumentsContract.buildTreeDocumentUri(AUTHORITY, ids.get(i)) : DocumentsContract.buildDocumentUri(AUTHORITY, ids.get(i));
        Intent r = new Intent();
        if (uris.length == 1) r.setData(uris[0]);
        else {
            ClipData c = new ClipData(null, mimes(getIntent()).toArray(new String[0]), new ClipData.Item(uris[0]));
            for (int i = 1; i < uris.length; i++) c.addItem(new ClipData.Item(uris[i]));
            r.setClipData(c);
        }
        if (Intent.ACTION_GET_CONTENT.equals(action)) r.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        else r.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                | (tree ? Intent.FLAG_GRANT_PREFIX_URI_PERMISSION : 0));
        done(RESULT_OK, r, uris.length + " picked");
    }

    private void done(int result, Intent data, String why) {
        Log.i(DesktopOpen.TAG, "picker: " + action + " for " + getCallingPackage() + ": " + why);
        setResult(result, data);
        finish();
    }
}
