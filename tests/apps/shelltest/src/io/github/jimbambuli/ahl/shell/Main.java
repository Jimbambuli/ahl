package io.github.jimbambuli.ahl.shell;

import android.app.Activity;
import android.os.Bundle;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** An app started as any app (io.github.jimbambuli.ahl.shell2): the shell's commands run by the app itself, as itself */
public class Main extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        new Thread(() -> {
            System.err.println("SHELLTEST app id: " + exec("id"));
            System.err.println("SHELLTEST app settings: " + exec("settings put global ahl_shell_test 2"));
            System.err.println("SHELLTEST app odsign: [" + prop("odsign.verification.success") + "] [" + exec("getprop odsign.verification.success") + "]");
            System.err.println("SHELLTEST app done");
            runOnUiThread(this::finish);
        }).start();
    }

    static String exec(String command) {
        try {
            Process p = Runtime.getRuntime().exec(command);
            p.getOutputStream().close();
            String out = read(p.getInputStream()) + " " + read(p.getErrorStream());
            return "rc " + p.waitFor() + " " + out.trim().replace('\n', ' ');
        } catch (Exception e) {
            return e.toString();
        }
    }

    /** A property as this process reads it (SystemProperties, a system API) */
    static String prop(String name) {
        try {
            return (String) Class.forName("android.os.SystemProperties").getMethod("get", String.class).invoke(null, name);
        } catch (Exception e) {
            return e.toString();
        }
    }

    static String read(InputStream in) throws java.io.IOException {
        try (InputStream i = in) { return new String(i.readAllBytes(), StandardCharsets.UTF_8); }
    }
}
