package ahl;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** CONTRIBUTORS.md as the Java class Contributors of AHL Settings; a line it does not know ends the build. */
public final class ContributorsFile {
    /** A heading, and the string that names the group in AHL Settings. */
    private static final String[][] GROUPS = {
            {"Development", "contributors_development"},
            {"Testing", "contributors_testing"},
            {"Bug reports", "contributors_bug_reports"},
            {"Translations", "contributors_translations"},
            {"Documentation and design", "contributors_documentation"},
    };
    // the name is the GitHub account's: a typo in one of the two ends the build
    private static final Pattern ENTRY = Pattern.compile("- \\[([A-Za-z0-9]+(?:-[A-Za-z0-9]+)*)]\\(https://github\\.com/\\1\\): (\\S.*)");

    private ContributorsFile() {
    }

    public static String toJava(List<String> lines) {
        StringBuilder groups = new StringBuilder();
        List<String> people = new ArrayList<>();
        int group = -1;
        for (int i = 0; i < lines.size(); i++) {
            String line = lines.get(i).stripTrailing();
            if (line.startsWith("## ")) {
                int next = group(line.substring(3));
                if (next < 0) throw error(i, "unknown group", line);
                if (next <= group) throw error(i, "group twice or not in the order", line);
                add(groups, group, people);
                group = next;
                continue;
            }
            if (line.isEmpty() || group < 0 && !line.startsWith("- ")) continue;  // above the first group: title and comment
            Matcher m = ENTRY.matcher(line);
            if (group < 0 || !m.matches()) throw error(i, "not «- [name](https://github.com/name): What they did» under a group", line);
            people.add("new Person(\"" + m.group(1) + "\", \"" + m.group(2).replace("\\", "\\\\").replace("\"", "\\\"") + "\")");
        }
        add(groups, group, people);
        return "package io.github.jimbambuli.ahl.settings;\n\n"
                + "/** Made by the build from CONTRIBUTORS.md. */\n"
                + "final class Contributors {\n"
                + "    record Person(String name, String what) {}\n"
                + "    record Group(int title, Person... people) {}\n"
                + "    static final Group[] GROUPS = {\n" + groups + "    };\n"
                + "}\n";
    }

    private static int group(String name) {
        for (int i = 0; i < GROUPS.length; i++) if (GROUPS[i][0].equals(name)) return i;
        return -1;
    }

    /** A group without people is left out. */
    private static void add(StringBuilder groups, int group, List<String> people) {
        if (!people.isEmpty()) groups.append("        new Group(R.string.").append(GROUPS[group][1]).append(", ").append(String.join(", ", people)).append("),\n");
        people.clear();
    }

    private static IllegalArgumentException error(int index, String what, String line) {
        List<String> names = new ArrayList<>();
        for (String[] g : GROUPS) names.add(g[0]);
        return new IllegalArgumentException("CONTRIBUTORS.md, line " + (index + 1) + ": " + what + ": " + line + "\nThe groups, in this order: " + String.join(", ", names));
    }
}
