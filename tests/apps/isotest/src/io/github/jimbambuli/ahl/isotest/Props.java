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

    /** The area files of the app's view that its isolated processes do not read: those not in /dev/__properties__/isolated_app
     *  (aosp/vendor/ahl/hal/PropertyArea.cpp; isolated_app's on a device) */
    static String[] foreign() {
        java.util.Set<String> own = new java.util.HashSet<>();
        String[] iso = new java.io.File("/dev/__properties__/isolated_app").list();
        if (iso != null) own.addAll(java.util.Arrays.asList(iso));
        java.util.List<String> r = new java.util.ArrayList<>();
        java.io.File[] all = new java.io.File("/dev/__properties__").listFiles();
        for (java.io.File f : all == null ? new java.io.File[0] : all) if (f.isFile() && !own.contains(f.getName())) r.add(f.getName());
        return r.toArray(new String[0]);
    }

    /** In an isolated process (isolated_app on a device): of the app's areas it does not read (foreign), how many it opens and how
     *  many are mapped (bionic drops them at its start, as after the zygote's setcon); a property every domain reads. One line. */
    static String isolated(android.os.Bundle b) {
        String[] foreign = b.getStringArray("props_foreign");
        if (foreign == null) foreign = new String[0];
        String maps;
        try { maps = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get("/proc/self/maps"))); }
        catch (java.io.IOException e) { maps = "error " + e; }
        int opened = 0, mapped = 0;
        StringBuilder which = new StringBuilder();
        for (String f : foreign) {
            if (open("/dev/__properties__/" + f).equals("=OPEN")) opened++;
            for (String l : maps.split("\n")) if (l.endsWith("/" + f)) { mapped++; which.append(' ').append(l); break; }
        }
        return "props isolated foreign " + foreign.length + " opened " + opened + " mapped " + mapped + " sdk " + get("ro.build.version.sdk") + "\n"
                + (mapped > 0 ? "props isolated mapped:" + which + "\n" : "");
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
