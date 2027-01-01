package ahl;

import java.io.File;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.xml.parsers.DocumentBuilderFactory;
import org.w3c.dom.Element;
import org.w3c.dom.NodeList;

/** Each translated text, each form of a plural too, has the placeholders of the English one. Lint finds texts missing or too many, and of the placeholders not those of plurals. */
public final class Placeholders {
    private static final Pattern PLACEHOLDER = Pattern.compile("%(?:(\\d+)\\$)?[-#+ 0,(]*\\d*(?:\\.\\d+)?([a-zA-Z%])");

    private Placeholders() {
    }

    /** RES: a folder with values and values-*. What is wrong, a line each: language, name, both lists. */
    public static List<String> check(File res) throws Exception {
        Map<String, String> english = new TreeMap<>();
        texts(new File(res, "values/strings.xml")).forEach((name, forms) -> english.put(name, forms.get(forms.size() - 1)));  // of a plural «other», the last
        List<String> wrong = new ArrayList<>();
        File[] folders = res.listFiles((d, n) -> n.startsWith("values-") && new File(d, n + "/strings.xml").isFile());
        Arrays.sort(folders);
        for (File f : folders) {
            texts(new File(f, "strings.xml")).forEach((name, forms) -> {
                String want = english.get(name);
                for (String has : forms) if (want != null && !has.equals(want)) wrong.add(f.getName() + ": " + name + ": placeholders " + has + ", English " + want);
            });
        }
        return wrong;
    }

    /** The placeholders by name: of a string, or of each form of a plural. */
    private static Map<String, List<String>> texts(File file) throws Exception {
        Map<String, List<String>> all = new TreeMap<>();
        NodeList nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getDocumentElement().getElementsByTagName("*");
        for (int i = 0; i < nodes.getLength(); i++) {
            Element e = (Element) nodes.item(i), up = (Element) e.getParentNode();
            if (e.getTagName().equals("string") && !e.getAttribute("formatted").equals("false")) all.put(e.getAttribute("name"), List.of(placeholders(e.getTextContent())));
            else if (e.getTagName().equals("item") && up.getTagName().equals("plurals"))
                all.computeIfAbsent(up.getAttribute("name"), n -> new ArrayList<>()).add(placeholders(e.getTextContent()));
        }
        return all;
    }

    /** Sorted, each with its number: a translation may change their order. */
    private static String placeholders(String text) {
        List<String> found = new ArrayList<>();
        int next = 1;
        for (Matcher m = PLACEHOLDER.matcher(text); m.find(); ) {
            if (!m.group(2).equals("%")) found.add("%" + (m.group(1) != null ? m.group(1) : next++) + "$" + m.group(2));
        }
        found.sort(null);
        return found.toString();
    }
}
