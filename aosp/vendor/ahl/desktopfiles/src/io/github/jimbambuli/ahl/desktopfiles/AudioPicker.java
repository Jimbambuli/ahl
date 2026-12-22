package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.content.ContentUris;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.provider.DocumentsContract;
import android.provider.MediaStore;
import android.util.Log;
import android.widget.Toast;

/**
 * ACTION_PICK of audio (AOSP's MusicPicker is an empty placeholder): the user picks a sound in the file picker (DocumentsUI), the
 * caller gets it as MediaStore's audio item with a read grant. Exported: nothing of the caller's intent is used, only the user's pick is granted.
 */
public final class AudioPicker extends Activity {
    private static final String MEDIA = "com.android.providers.media.documents", DOWNLOADS = "com.android.providers.downloads.documents";

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        if (b == null) pick();   // else the file picker is open already
    }

    private void pick() {
        startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*")
                .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                .putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildRootUri(MEDIA, "audio_root")), 1);
    }

    @Override protected void onActivityResult(int req, int res, Intent data) {
        Uri doc = res == RESULT_OK && data != null ? data.getData() : null;
        if (doc == null) { finish(); return; }   // RESULT_CANCELED
        Uri audio = audio(doc);
        if (audio == null) {
            Toast.makeText(this, R.string.pick_audio_not_in_library, Toast.LENGTH_LONG).show();
            pick();
            return;
        }
        setResult(RESULT_OK, new Intent().setData(audio).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
        finish();
    }

    /** the picked document as an item of MediaStore's audio; null if it is none */
    private Uri audio(Uri doc) {
        try {
            String id = DocumentsContract.getDocumentId(doc);
            // getMediaUri knows no document of DownloadStorageProvider; its "msf:N" is MediaStore's item N (MediaStoreDownloadsHelper)
            long item;
            if (DOWNLOADS.equals(doc.getAuthority()) && id.startsWith("msf:")) item = Long.parseLong(id.substring(4));
            else {
                Uri media = MediaStore.getMediaUri(this, doc);
                if (media == null) return null;
                item = ContentUris.parseId(media);
            }
            Uri audio = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, item);
            try (Cursor c = getContentResolver().query(audio, new String[] {MediaStore.MediaColumns._ID}, null, null, null)) {
                return c != null && c.moveToFirst() ? audio : null;
            }
        } catch (RuntimeException e) { Log.w(DesktopOpen.TAG, "audio picker: " + doc + ": " + e); return null; }
    }
}
