import ahl.ContributorsFile;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

/** What the build takes from CONTRIBUTORS.md and what ends it. Run by tools/contributors-test.sh. */
public final class ContributorsTest {
    static final String ANNA = "- [anna-b](https://github.com/anna-b): Tests on a tablet";
    static int bad;

    static void check(String what, boolean ok) {
        System.out.println((ok ? "ok   " : "FAIL ") + what);
        if (!ok) bad++;
    }

    static void refused(String what, String says, String... lines) {
        String got = "taken";
        try {
            ContributorsFile.toJava(List.of(lines));
        } catch (IllegalArgumentException e) {
            got = e.getMessage();
        }
        check(what + ": " + got.lines().findFirst().get(), got.startsWith("CONTRIBUTORS.md, " + says));
    }

    public static void main(String[] args) throws Exception {
        String good = ContributorsFile.toJava(List.of("# Contributors", "<!--", "    " + ANNA, "-->", "## Development", "",
                "## Testing", "", ANNA, "- [Bob](https://github.com/Bob): Said \"no\\yes\"", "## Translations", "- [Eva](https://github.com/Eva): Czech"));
        check("the people of a group, in order", good.contains("new Group(R.string.contributors_testing, new Person(\"anna-b\", \"Tests on a tablet\"), new Person(\"Bob\", \"Said \\\"no\\\\yes\\\"\")),"));
        check("the next group", good.contains("new Group(R.string.contributors_translations, new Person(\"Eva\", \"Czech\")),"));
        check("a group without people is left out", !good.contains("contributors_development"));
        check("the example in the comment is nobody", good.split("anna-b", -1).length == 2);

        refused("unknown group", "line 1: unknown group", "## Testers", ANNA);
        refused("group twice", "line 3: group twice", "## Testing", ANNA, "## Testing");
        refused("wrong order", "line 2: group twice or not in the order", "## Testing", "## Development");
        refused("person above the first group", "line 1: not ", ANNA, "## Testing");
        refused("no text", "line 2: not ", "## Testing", "- [anna-b](https://github.com/anna-b)");
        refused("no link", "line 2: not ", "## Testing", "- anna-b: Tests on a tablet");
        refused("no http", "line 2: not ", "## Testing", "- [anna-b](github.com/anna-b): Tests on a tablet");
        refused("http without s", "line 2: not ", "## Testing", "- [anna-b](http://github.com/anna-b): Tests on a tablet");
        refused("another site", "line 2: not ", "## Testing", "- [anna-b](https://example.org/anna-b): Tests on a tablet");
        refused("another account", "line 2: not ", "## Testing", "- [anna-b](https://github.com/anna): Tests on a tablet");
        refused("text between", "line 2: not ", "## Testing", "Thanks to all");

        ContributorsFile.toJava(Files.readAllLines(Path.of(args[0])));
        check("CONTRIBUTORS.md itself", true);
        if (bad > 0) System.exit(1);
    }
}
