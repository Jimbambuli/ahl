import ahl.Placeholders;

import java.io.File;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

/** Which translations the build refuses for their placeholders. Run by tools/build-test.sh. */
public final class PlaceholdersTest {
    static final String PLURAL = "<plurals name=\"n\"><item quantity=\"one\">%d day</item><item quantity=\"other\">%d days</item></plurals>";
    static int bad;

    static void check(String what, Path res, String translated, String... says) throws Exception {
        for (String[] f : new String[][]{{"values", "<string name=\"a\">%1$s of %2$d, 5 %%</string>" + PLURAL}, {"values-xx", translated}})
            Files.writeString(Files.createDirectories(res.resolve(f[0])).resolve("strings.xml"), "<resources>" + f[1] + "</resources>");
        List<String> got = Placeholders.check(res.toFile());
        boolean ok = got.size() == says.length;
        for (int i = 0; ok && i < says.length; i++) ok = got.get(i).startsWith(says[i]);
        System.out.println((ok ? "ok   " : "FAIL ") + what + (got.isEmpty() ? "" : ": " + got));
        if (!ok) bad++;
    }

    public static void main(String[] args) throws Exception {
        Path res = Files.createTempDirectory(Path.of(args[1]), "res");
        check("another order, other forms", res, "<string name=\"a\">%2$d, %1$s</string><plurals name=\"n\"><item quantity=\"few\">%d d</item><item quantity=\"many\">%d dd</item><item quantity=\"other\">%d</item></plurals>");
        check("one left out", res, "<string name=\"a\">%1$s</string>", "values-xx: a: ");
        check("another kind", res, "<string name=\"a\">%1$s %2$s</string>", "values-xx: a: ");
        check("a plural's form without it", res, "<plurals name=\"n\"><item quantity=\"few\">x</item><item quantity=\"other\">%d</item></plurals>", "values-xx: n: ");
        List<String> own = Placeholders.check(new File(args[0]));
        System.out.println((own.isEmpty() ? "ok   " : "FAIL ") + "AHL Settings' own texts " + own);
        if (bad > 0 || !own.isEmpty()) System.exit(1);
    }
}
