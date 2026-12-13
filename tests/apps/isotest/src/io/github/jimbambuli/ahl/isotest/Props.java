package io.github.jimbambuli.ahl.isotest;

/**
 * The system properties as an app reaches them (AHL draft 8.3 §6.2, properties): on a device the kernel lets an app's SELinux
 * domain read the property areas property_contexts and the policy give it (one file per context in /dev/__properties__), and
 * bionic answers "" for a property of another context; an app sets none. Lines "props WHO ...".
 */
final class Props {
    static final String[] NAMES = {"ro.build.version.sdk", "ro.product.model", "ro.debuggable"};
    static final String DEBUGGABLE_AREA = "u:object_r:userdebug_or_eng_prop:s0", BUILD_AREA = "u:object_r:build_prop:s0";

    static String probe(String who) {
        StringBuilder r = new StringBuilder();
        String[] files = new java.io.File("/dev/__properties__").list();
        java.util.List<String> area = files == null ? java.util.List.of() : java.util.Arrays.asList(files);
        r.append("props ").append(who).append(" area ").append(area.size()).append(" files, build_prop ").append(area.contains(BUILD_AREA))
                .append(", userdebug_or_eng_prop ").append(area.contains(DEBUGGABLE_AREA)).append('\n');
        // ro.debuggable's area by its path (untrusted_app does not read it, domain.te): what the kernel's SELinux check
        // answers on a device, here the sandbox's view
        r.append("props ").append(who).append(" open userdebug_or_eng_prop area ").append(open("/dev/__properties__/" + DEBUGGABLE_AREA)).append('\n');
        for (String n : NAMES) r.append("props ").append(who).append(" get ").append(n).append(" =").append(get(n)).append('\n');
        r.append("props ").append(who).append(" set debug.ahl.pidns ").append(set("debug.ahl.pidns", who)).append('\n');
        return r.toString();
    }

    static String open(String path) {
        try (java.io.FileInputStream in = new java.io.FileInputStream(path)) { return "=OPEN"; }
        catch (java.io.IOException e) {
            String m = String.valueOf(e.getMessage());
            return m.contains("ENOENT") ? "ENOENT" : m.contains("EACCES") ? "EACCES" : "error " + m;
        }
    }

    /** android.os.SystemProperties.get (bionic's __system_property_find) */
    static String get(String name) {
        try { return (String) Class.forName("android.os.SystemProperties").getMethod("get", String.class).invoke(null, name); }
        catch (Exception e) { return "error " + e; }
    }

    /** android.os.SystemProperties.set: "set" or the error */
    static String set(String name, String value) {
        try { Class.forName("android.os.SystemProperties").getMethod("set", String.class, String.class).invoke(null, name, value); return "set"; }
        catch (java.lang.reflect.InvocationTargetException e) { return "refused " + e.getCause().getClass().getSimpleName(); }
        catch (Exception e) { return "error " + e; }
    }
}
