package ahl;

import java.util.Map;
import java.util.TreeMap;
import java.util.Locale;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Takes personal data out of logs and dumps, line by line, as far as it is recognised by its form: credentials, addresses, names of the user's machine, networks and files, phone numbers, places. Plain Java (tests/redaction). */
final class Redaction {
    /** What was taken out, by kind: the number of places. */
    final Map<String, Integer> removed = new TreeMap<>();
    private final Map<String, Integer> ids = new TreeMap<>();
    private final String home, user, host;
    private final String hardware;   // names of processors and graphics cards as alternatives of a pattern, or ""
    private String subject;   // the text sub() works on

    /** hardware: names of this computer's processor and graphics cards; a computer called ryzen is not in "AMD Ryzen 9". */
    Redaction(String home, String user, String host, java.util.Collection<String> hardware) {
        this.home = home; this.user = user; this.host = host;
        StringBuilder b = new StringBuilder();
        for (String n : hardware) if (n.trim().contains(" ")) b.append(Pattern.quote(n.trim())).append('|');   // (one word could be the computer's name itself)
        this.hardware = b.toString();
    }

    /** For this computer and its user; cards: its graphics cards, where they are known. */
    static Redaction here(java.util.Collection<String> cards) {
        java.util.List<String> hardware = new java.util.ArrayList<>(cards);
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/cpuinfo")))
                if (l.startsWith("model name") && l.indexOf(':') > 0) { hardware.add(l.substring(l.indexOf(':') + 1)); break; }
        } catch (java.io.IOException e) { /* its name is taken out of the processor's too */ }
        String home = System.getenv("AHL_DESKTOP_HOME");
        return new Redaction(home != null ? home : System.getenv("HOME"), System.getenv("USER"), System.getenv("HOSTNAME"), hardware);
    }

    // a quote as it is, escaped (JSON in a string) or percent-encoded
    private static final String Q = "(?:\\\\*[\"']|%22)";
    /** NAME: VALUE and NAME=VALUE, the name perhaps quoted. */
    private static final Pattern PAIR = Pattern.compile("(?<![\\w.-])([\\w.-]++)(" + Q + "?[ \\t]{0,3}(?:=>|[:=]|%3[AaDd])[ \\t]{0,3})");
    private static final Pattern QUOTE = Pattern.compile(Q);
    private static final Pattern WORD = Pattern.compile("[^\\s&,;\"'<>)\\]}\\\\]+");
    private static final Pattern PHRASE = Pattern.compile("[^\\r\\n&,;\"'<>}\\\\]+");
    private static final Pattern LINE = Pattern.compile("[^\\r\\n]+");
    private static final Pattern SECRET = Pattern.compile(".*(?:token|tokens|password|passwd|passwort|passphrase|passcode|pwd|secret|apikey|accesskey|privatekey|secretkey|sharedkey|sessionkey"
            + "|sessionid|authcode|authorizationcode|credentials?|jwt|psk)");
    private static final Pattern SHORT = Pattern.compile("(?:.*[_.-])?(?:sid|auth|otp|pin)");       // short words: only as a whole one
    private static final Pattern HEADER = Pattern.compile("(?:.*[_.-])?(?:authorization|cookie2?)");
    private static final Pattern QUERY = Pattern.compile("key|code|sig|signature|state|nonce");      // in a link's query
    private static final Pattern NAME = Pattern.compile(".*(?:ssid|hostname|devicename|bluetoothname)");
    private static final Pattern PLACE = Pattern.compile("(?:.*[_.-])?m?(?:lat|latitude|lon|lng|longitude)");
    /** No secret: nothing, a yes or no, one of Android's objects (Token{1a2b ...}, android.os.BinderProxy@1a2b), what is out already. */
    private static final Pattern PLAIN = Pattern.compile("(?i)(?:null|none|true|false|unknown|[\\w.$]+@[0-9a-f]{1,8}|\\w*Token\\{.*|<[a-z]+(?:-\\d+)?>?.*|\\*+)");

    private static final Pattern SCHEME = Pattern.compile("(?i)\\b(bearer[ \\t]+)[^\\s\"',;<>]{6,}|\\b((?:basic|digest|negotiate|ntlm)[ \\t]+)(?=[^\\s\"']*[0-9=])[^\\s\"',;<>]{6,}");
    private static final Pattern OPTION = Pattern.compile("(?i)((?<![\\w-])--?[\\w-]*(?:password|token|secret|api-?key)[ \\t]+)[^\\s-]\\S*");
    private static final Pattern XML = Pattern.compile("(?i)(name=\"[^\"]*(?:token|password|secret|api_?key|session_?id|cookie|auth)[^\"]*\"[^<>]*>)[^<\\r\\n]+");
    private static final Pattern USERINFO = Pattern.compile("(://)[^\\s/@\"'<>]+(?=@)");
    /** Credentials known by their own form. */
    private static final Pattern KNOWN = Pattern.compile("(?<![\\w-])(?:eyJ[\\w-]{8,}\\.[\\w-]+(?:\\.[\\w-]*)*|ya29\\.[\\w-]+|1//0[\\w-]{20,}|AIza[\\w-]{30,}|aas_et/[\\w=/+-]+|gh[pousr]_\\w{20,}|github_pat_\\w{20,}|xox[abprs]-[\\w-]+)");
    private static final Pattern EMAIL = Pattern.compile("(?<![\\w@.%+-])[A-Za-z0-9._%+-]+(?:@|%40)[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}(?![\\w@-])");
    private static final Pattern MAC = Pattern.compile("(?<![\\w:-])[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\\1){4}[0-9A-Fa-f]{2}(?![\\w:-])");
    private static final Pattern IPV4 = Pattern.compile("(?<![\\w.])(?:\\d{1,3}\\.){3}\\d{1,3}(?!\\w|\\.\\d)");
    private static final Pattern IPV6 = Pattern.compile("(?<![0-9A-Fa-f:])[0-9A-Fa-f:]*:[0-9A-Fa-f:]*+(?:(?:\\.\\d{1,3}){3})?(?![\\w])");
    private static final Pattern PHONE = Pattern.compile("(?i)(\\b(?:tel|sms|smsto|mms|mmsto|callto):)(?://)?[+%0-9][-0-9A-F%+().]{2,}|(?<![\\w+)])\\+[1-9](?:[ ()/-]{0,2}\\d){7,14}(?!\\w)");
    private static final Pattern POSITION = Pattern.compile("(\\bgeo:)-?\\d+(?:\\.\\d+)?,-?\\d+(?:\\.\\d+)?|(?<![\\w.,-])(?<!, )-?\\d{1,3}\\.\\d{5,}, ?-?\\d{1,3}\\.\\d{5,}(?![\\w.])(?!, ?-?\\d)");
    // names of the user's files: in the shared storage below its folder, in the home folder, given by a portal or a documents provider
    private static final Pattern FILE = Pattern.compile("((?:/storage/emulated/\\d+|/storage/self/primary|/sdcard|/data/media/\\d+|/mnt/user/\\d+/\\w+/\\d+)/(?!Android/)(?:[A-Z][A-Za-z]+/)?|(?<!\\w)~/(?!\\.)|/run/(?:user/\\d+|flatpak)/doc/\\w+/)"
            + "([^\\s\"'<>|:,;()\\[\\]{}]+)|((?:/document/|/tree/)(?:primary|home|raw|msd|msf|\\w{4}-\\w{4})(?:%3A|:))([^\\s\"'<>/?,;()\\[\\]{}]+)");

    private static final Pattern FOLDER = Pattern.compile("(?:Alarms|Android|Audiobooks|DCIM|Documents|Download|Movies|Music|Notifications|Pictures|Podcasts|Recordings|Ringtones|\\.\\w+)/?");

    String text(String t) {
        if (home != null && home.length() > 1) t = sub("home", Pattern.compile(Pattern.quote(home) + "(?![\\w.-])"), t, m -> "~");
        t = sub("home", Pattern.compile("(?<![\\w.])/(?:var/)?home/[^/\\s\"':]+"), t, m -> "~");
        t = pairs(t);
        t = sub("secret", SCHEME, t, m -> (m.group(1) != null ? m.group(1) : m.group(2)) + "<secret>");
        t = sub("secret", OPTION, t, m -> m.group(1) + "<secret>");
        t = sub("secret", XML, t, m -> m.group(1) + "<secret>");
        t = sub("secret", USERINFO, t, m -> m.group(1) + "<secret>");
        t = sub("secret", KNOWN, t, m -> "<secret>");
        t = sub("email", EMAIL, t, m -> id("email", m.group()));
        t = sub("mac", MAC, t, m -> id("mac", m.group()));
        t = sub("phone", PHONE, t, m -> (m.group(1) != null ? m.group(1) : "") + "<phone>");
        t = sub("location", POSITION, t, m -> (m.group(1) != null ? m.group(1) : "") + "<location>");
        t = sub("ip", IPV6, t, this::ipv6);
        t = sub("ip", IPV4, t, m -> m.group().startsWith("127.") || m.group().equals("0.0.0.0") || !ipv4(m.group()) ? m.group() : id("ip", m.group()));
        t = sub("file", FILE, t, m -> {
            String before = m.group(1) != null ? m.group(1) : m.group(3), name = m.group(1) != null ? m.group(2) : m.group(4);
            if (FOLDER.matcher(name).matches()) return m.group();
            int dot = name.lastIndexOf('.');
            String type = dot > 0 && name.substring(dot).matches("\\.\\w{1,5}") ? name.substring(dot) : "";
            return before + id("file", name) + type;
        });
        if (user != null && user.length() >= 3) t = sub("user", Pattern.compile("(?<![\\w.-])" + Pattern.quote(user) + "(?![\\w-])"), t, m -> "<user>");
        if (host != null && host.length() >= 3) t = sub("host", Pattern.compile(hardware + "((?i)(?<![\\w.-])" + Pattern.quote(host) + "(?![\\w-]))"), t, m -> m.group(1) == null ? m.group() : "<host>");
        return t;
    }

    /** The values of names that stand for a credential, a network's or device's name or a place. */
    private String pairs(String t) {
        StringBuilder b = new StringBuilder();
        Matcher m = PAIR.matcher(t), q = QUOTE.matcher(t);
        int from = 0, at = 0;
        while (m.find(at)) {
            at = m.end();
            String key = m.group(1).toLowerCase(Locale.ROOT), flat = key.replaceAll("[_.-]", "");
            char before = m.start() > 0 ? t.charAt(m.start() - 1) : ' ';
            boolean header = HEADER.matcher(key).matches();
            String kind = header || SECRET.matcher(flat).matches() || SHORT.matcher(key).matches() || (before == '?' || before == '&') && QUERY.matcher(key).matches() ? "secret"
                    : NAME.matcher(flat).matches() ? "name" : PLACE.matcher(key).matches() ? "location" : null;
            if (kind == null) continue;
            int start = m.end(), end;
            q.region(start, t.length());
            if (q.lookingAt()) {
                start = q.end();
                end = t.indexOf(q.group(), start);
                int line = t.indexOf('\n', start);
                if (line < 0) line = t.length();
                if (end < 0 || end > line) end = line;
            } else {
                Matcher v = (header ? LINE : flat.contains("pass") || kind.equals("name") ? PHRASE : WORD).matcher(t).region(start, t.length());
                if (!v.lookingAt()) continue;
                end = v.end();
            }
            String value = t.substring(start, end);
            if (value.isEmpty() || PLAIN.matcher(value).matches() || flat.endsWith("sessionid") && value.matches("-?\\d{1,9}")
                    || kind.equals("location") && !value.matches("-?\\d+[.,]\\d+.*")) continue;
            b.append(t, from, start).append('<').append(kind).append('>');
            removed.merge(kind, 1, Integer::sum);
            from = at = end;
        }
        return b.append(t, from, t.length()).toString();
    }

    private String ipv6(Matcher m) {
        String a = m.group(), before = "", after = "";
        if (m.start() > 0 && Character.isLetterOrDigit(subject.charAt(m.start() - 1))) {   // the end of a word: NAME:ADDRESS, but not C++'s NAME::NAME
            int c = a.indexOf(':');
            if (a.startsWith("::", c)) return a;
            before = a.substring(0, c + 1); a = a.substring(c + 1);
        } else if (a.startsWith(":") && !a.startsWith("::")) { before = ":"; a = a.substring(1); }
        if (a.endsWith(":::") || a.endsWith(":") && !a.endsWith("::")) { after = ":"; a = a.substring(0, a.length() - 1); }
        return a.equals("::") || a.equals("::1") || !a.matches(".*\\d.*") || !ipv6(a) ? m.group() : before + id("ip", a.toLowerCase(Locale.ROOT)) + after;
    }

    static boolean ipv4(String a) { return a.matches("(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)(?:\\.(?!$)|$)){4}"); }

    /** An IPv6 address as RFC 4291 writes it, :: and an IPv4 end included. */
    static boolean ipv6(String a) {
        int gap = a.indexOf("::");
        if (gap >= 0 && a.indexOf("::", gap + 1) >= 0) return false;
        int groups = 0;
        String rest = gap < 0 ? a : a.substring(0, gap) + (gap > 0 && gap + 2 < a.length() ? ":" : "") + a.substring(gap + 2);
        if (rest.isEmpty()) return gap >= 0;
        String[] g = rest.split(":", -1);
        for (int i = 0; i < g.length; i++) {
            if (i == g.length - 1 && g[i].indexOf('.') >= 0) { if (!ipv4(g[i])) return false; groups += 2; }
            else if (g[i].matches("[0-9A-Fa-f]{1,4}")) groups++;
            else return false;
        }
        return gap < 0 ? groups == 8 : groups < 8;
    }

    private String id(String rule, String v) {
        Integer k = ids.get(rule + " " + v);
        if (k == null) ids.put(rule + " " + v, k = (int) ids.keySet().stream().filter(y -> y.startsWith(rule + " ")).count() + 1);
        return "<" + rule + "-" + k + ">";
    }
    private String sub(String rule, Pattern p, String t, Function<Matcher, String> f) {
        subject = t;
        Matcher m = p.matcher(t);
        StringBuffer b = new StringBuffer();
        int k = 0;
        while (m.find()) { String r = f.apply(m); if (!r.equals(m.group())) k++; m.appendReplacement(b, Matcher.quoteReplacement(r)); }
        m.appendTail(b);
        if (k > 0) removed.merge(rule, k, Integer::sum);
        return b.toString();
    }
}
