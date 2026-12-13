package io.github.jimbambuli.ahl.apprun;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * Runs the test program lib{prog}.so of this app's native library directory with the arguments args as a child process of
 * this app (tests/smoke/devaudio.sh, media2.sh), in the app's files directory: its output to {name}.txt there, then
 * {name}.rc with "rc N" (N its exit status, -1 if it did not start). Extras: prog, name, args (a string array).
 */
public class Run extends Activity {
    @Override public void onCreate(Bundle s) {
        super.onCreate(s);
        android.widget.TextView v = new android.widget.TextView(this); v.setText("Apprun"); setContentView(v);
        start(getIntent());
    }

    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); start(i); }

    void start(Intent i) {
        final String prog = i.getStringExtra("prog"), name = i.getStringExtra("name");
        final String[] args = i.getStringArrayExtra("args");
        if (prog == null || name == null) return;   // started without a program (the launcher)
        new Thread(() -> run(prog, name, args), "apprun " + name).start();
    }

    void run(String prog, String name, String[] args) {
        File dir = getFilesDir();
        List<String> cmd = new ArrayList<>();
        cmd.add(getApplicationInfo().nativeLibraryDir + "/lib" + prog + ".so");
        if (args != null) cmd.addAll(Arrays.asList(args));
        File out = new File(dir, name + ".txt");
        int rc;
        try {
            rc = new ProcessBuilder(cmd).directory(dir).redirectErrorStream(true).redirectOutput(out).start().waitFor();
        } catch (IOException | InterruptedException e) {
            write(out, "apprun: " + e + "\n", true);
            rc = -1;
        }
        File tmp = new File(dir, name + ".rc.tmp");   // complete when it appears
        write(tmp, "rc " + rc + "\n", false);
        if (!tmp.renameTo(new File(dir, name + ".rc"))) System.err.println("apprun: cannot rename " + tmp);
    }

    static void write(File f, String s, boolean append) {
        try (FileOutputStream o = new FileOutputStream(f, append)) { o.write(s.getBytes(StandardCharsets.UTF_8)); }
        catch (IOException e) { System.err.println("apprun: " + f + ": " + e); }
    }
}
