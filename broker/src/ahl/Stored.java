package ahl;

import android.util.AtomicFile;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

/** A small text file with settings: written whole and to the disk before it takes the old one's place (AtomicFile). One that cannot be read is an error, never an empty one: written back, it would lose what it has. */
final class Stored {
    private Stored() {}

    /** null: there is none */
    static String read(File f) throws IOException {
        try { return new String(new AtomicFile(f).readFully(), StandardCharsets.UTF_8); }
        catch (java.io.FileNotFoundException e) { if (f.exists()) throw e; return null; }   // (also: no descriptor left)
    }

    static void write(File f, String s) throws IOException {
        AtomicFile a = new AtomicFile(f);
        FileOutputStream o = a.startWrite();
        try { o.write(s.getBytes(StandardCharsets.UTF_8)); }
        catch (IOException e) { a.failWrite(o); throw e; }
        a.finishWrite(o);
    }
}
