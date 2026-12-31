package ahl;

import java.io.File;
import java.nio.file.Files;

/**
 * Whether this is a phone or a tablet: what its firmware says (DMI: hand held, tablet; a laptop of any kind is none), else its build: a battery and a touchscreen, but no
 * keyboard. Only what is built in counts, so nothing plugged in changes it.
 */
final class Handheld {
    private static final int USB = 3, BLUETOOTH = 5, VIRTUAL = 6;   // (linux/input.h)
    private static Boolean is;

    static synchronized boolean is() {
        if (is == null) is = look();
        return is;
    }

    private static boolean look() {
        int chassis = 0;   // (none: most ARM devices)
        try { chassis = Integer.parseInt(line("/sys/class/dmi/id/chassis_type")); } catch (NumberFormatException e) { }
        boolean battery = false, touch = false, keyboard = false;
        for (File s : files("/sys/class/power_supply")) battery |= line(s + "/type").equals("Battery") && !line(s + "/scope").equals("Device");   // (a mouse's)
        for (File e : files("/sys/class/input")) {
            if (!e.getName().startsWith("event")) continue;
            long bus = bits(e + "/device/id/bustype");
            if (bus == USB || bus == BLUETOOTH || bus == VIRTUAL) continue;
            touch |= (bits(e + "/device/properties") & 2) != 0 && (bits(e + "/device/capabilities/abs") >> 53 & 1) != 0;   // INPUT_PROP_DIRECT, ABS_MT_POSITION_X
            keyboard |= (bits(e + "/device/capabilities/key") >> 16 & 0x3ff) == 0x3ff;   // KEY_Q to KEY_P
        }
        boolean r;
        switch (chassis) {
            case 11: case 30: r = true; break;   // hand held, tablet
            case 8: case 9: case 10: case 14: case 31: case 32: r = false; break;   // portable, laptop, notebook, sub notebook, convertible, detachable
            default: r = battery && touch && !keyboard;
        }
        D.warn("device: " + (r ? "a phone or tablet" : "no phone or tablet") + " (chassis type " + chassis + ", built in: battery " + battery + ", touchscreen " + touch + ", keyboard " + keyboard + ")");
        return r;
    }

    /** the lowest 64 bits of a mask of sysfs (words of 64 bits, the highest first) */
    private static long bits(String file) {
        String s = line(file);
        try { return Long.parseUnsignedLong(s.substring(s.lastIndexOf(' ') + 1), 16); } catch (NumberFormatException e) { return 0; }
    }

    private static String line(String file) {
        try { return Files.readString(java.nio.file.Path.of(file)).trim(); } catch (java.io.IOException | RuntimeException e) { return ""; }
    }

    private static File[] files(String dir) {
        File[] f = new File(dir).listFiles();
        return f != null ? f : new File[0];
    }
}
