package io.github.jimbambuli.ahl.picker;

import android.app.Activity;
import android.content.ClipData;
import android.content.ContentResolver;
import android.content.Intent;
import android.content.SharedPreferences;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;
import android.provider.OpenableColumns;
import android.widget.TextView;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** The commands (extra cmd): open1, openmulti, get, tree, save, cancel, again (after the world's restart: what it kept). */
public class Main extends Activity {
    static void log(String s) { System.err.println("PK " + s); }
    static final int RW = Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION;
    private static final String[] CMDS = {"open1", "openmulti", "get", "tree", "save", "cancel"};

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        TextView t = new TextView(this); t.setText("Picker test"); setContentView(t);
        if (b == null) run(getIntent());
    }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); run(i); }

    SharedPreferences prefs() { return getSharedPreferences("picker", MODE_PRIVATE); }

    void run(Intent in) {
        String c = in.getStringExtra("cmd");
        if (c == null) return;
        log("cmd " + c);
        try {
            switch (c) {
                case "open1": pick(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain"), 0); break;
                case "openmulti": pick(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                        .putExtra(Intent.EXTRA_MIME_TYPES, new String[] {"text/plain", "image/png"}).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true), 1); break;
                case "get": pick(new Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), 2); break;
                case "tree": pick(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), 3); break;
                case "save": {
                    Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain").putExtra(Intent.EXTRA_TITLE, "made");
                    String tree = prefs().getString("tree", null);
                    if (tree != null) i.putExtra(DocumentsContract.EXTRA_INITIAL_URI, Uri.parse(tree));   // the dialog starts in that folder
                    pick(i, 4);
                    break;
                }
                case "cancel": pick(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), 5); break;
                case "again": again(); break;
                default: log("unknown " + c);
            }
        } catch (Exception e) { log(c + " error " + e); }
    }

    void pick(Intent i, int req) { startActivityForResult(i, req); }

    static String read(ContentResolver r, Uri u) throws java.io.IOException {
        try (InputStream in = r.openInputStream(u)) { return new String(in.readAllBytes(), StandardCharsets.UTF_8).trim(); }
    }
    static int size(ContentResolver r, Uri u) throws java.io.IOException {
        try (InputStream in = r.openInputStream(u)) { return in.readAllBytes().length; }
    }
    static void write(ContentResolver r, Uri u, String s) throws java.io.IOException {
        try (OutputStream o = r.openOutputStream(u, "wt")) { o.write((s + "\n").getBytes(StandardCharsets.UTF_8)); }
    }
    static String name(ContentResolver r, Uri u) {
        try (Cursor c = r.query(u, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) { return c != null && c.moveToFirst() ? c.getString(0) : null; }
    }
    /** the children of a document of a tree: names (sorted), and their ids by name */
    static List<String> children(ContentResolver r, Uri tree, String parent, java.util.Map<String, String> ids) {
        List<String> l = new ArrayList<>();
        try (Cursor c = r.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent),
                new String[] {Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE}, null, null, null)) {
            while (c != null && c.moveToNext()) { l.add(c.getString(1) + (Document.MIME_TYPE_DIR.equals(c.getString(2)) ? "/" : "")); if (ids != null) ids.put(c.getString(1), c.getString(0)); }
        }
        Collections.sort(l);
        return l;
    }
    String writeTry(ContentResolver r, Uri u) {
        try (OutputStream o = r.openOutputStream(u, "wa")) { return "allowed"; }
        catch (SecurityException e) { return "denied"; }
        catch (Exception e) { return "error " + e; }
    }

    @Override protected void onActivityResult(int req, int res, Intent data) {
        String what = req < CMDS.length ? CMDS[req] : "?";
        ContentResolver r = getContentResolver();
        try {
            if (res != RESULT_OK || data == null) { log(what + " result " + res); return; }
            Uri u = data.getData();
            switch (what) {
                case "open1": {
                    String old = read(r, u);
                    write(r, u, old + " edited by Android");
                    r.takePersistableUriPermission(u, RW);
                    prefs().edit().putString("one", u.toString()).commit();
                    log("open1 " + u + " name " + name(r, u) + " type " + r.getType(u) + " read " + old + " written persisted " + r.getPersistedUriPermissions().size());
                    break;
                }
                case "openmulti": {
                    ClipData c = data.getClipData();
                    List<String> names = new ArrayList<>();
                    for (int i = 0; c != null && i < c.getItemCount(); i++) names.add(name(r, c.getItemAt(i).getUri()) + ":" + size(r, c.getItemAt(i).getUri()));
                    Collections.sort(names);
                    log("openmulti n " + (c == null ? 0 : c.getItemCount()) + " " + String.join(",", names));
                    break;
                }
                case "get":
                    log("get " + u + " read " + read(r, u) + " write " + writeTry(r, u) + " persistable " + ((data.getFlags() & Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION) != 0));
                    break;
                case "tree": {
                    r.takePersistableUriPermission(u, RW);
                    prefs().edit().putString("tree", u.toString()).commit();
                    String root = DocumentsContract.getTreeDocumentId(u);
                    Uri rootDoc = DocumentsContract.buildDocumentUriUsingTree(u, root);
                    java.util.Map<String, String> ids = new java.util.HashMap<>();
                    List<String> before = children(r, u, root, ids);
                    String x = read(r, DocumentsContract.buildDocumentUriUsingTree(u, ids.get("x.txt")));
                    Uri made = DocumentsContract.createDocument(r, rootDoc, "text/plain", "new.txt");
                    write(r, made, "tree file");
                    Uri sub = DocumentsContract.createDocument(r, rootDoc, Document.MIME_TYPE_DIR, "sub");
                    Uri deep = DocumentsContract.createDocument(r, sub, "text/plain", "deep");
                    write(r, deep, "deep file");
                    Uri renamed = DocumentsContract.renameDocument(r, made, "renamed.txt");
                    boolean gone = DocumentsContract.deleteDocument(r, DocumentsContract.buildDocumentUriUsingTree(u, ids.get("gone.txt")));
                    List<String> after = children(r, u, root, null);
                    String escape;   // a document id that steps out of the folder: refused
                    try { escape = name(r, DocumentsContract.buildDocumentUriUsingTree(u, root + "../a.txt")) == null ? "refused" : "OPEN"; }
                    catch (Exception e) { escape = "refused"; }
                    log("tree " + u + " before " + String.join(",", before) + " read " + x + " made " + name(r, renamed) + " " + name(r, deep)
                            + " deleted " + gone + " after " + String.join(",", after) + " in sub " + String.join(",", children(r, u, DocumentsContract.getDocumentId(sub), null))
                            + " escape " + escape + " persisted " + r.getPersistedUriPermissions().size());
                    break;
                }
                case "save": {
                    write(r, u, "saved by Android");
                    r.takePersistableUriPermission(u, RW);
                    log("save " + u + " name " + name(r, u) + " written persisted " + r.getPersistedUriPermissions().size());
                    break;
                }
                default: log(what + " result " + res + " " + u);
            }
        } catch (Exception e) { log(what + " error " + e); }
    }

    /** after the world's restart: the documents it kept access to, used with that access only */
    void again() {
        ContentResolver r = getContentResolver();
        try {
            Uri one = Uri.parse(prefs().getString("one", "")), tree = Uri.parse(prefs().getString("tree", ""));
            String t = DocumentsContract.getTreeDocumentId(tree);
            Uri made = DocumentsContract.createDocument(r, DocumentsContract.buildDocumentUriUsingTree(tree, t), "text/plain", "after.txt");
            write(r, made, "after restart");
            log("again persisted " + r.getPersistedUriPermissions().size() + " one " + read(r, one) + " tree " + String.join(",", children(r, tree, t, null)));
        } catch (Exception e) { log("again error " + e); }
    }
}
