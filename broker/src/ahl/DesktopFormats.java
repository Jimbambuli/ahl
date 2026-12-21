package ahl;

import android.icu.text.DateTimePatternGenerator;
import android.icu.util.Calendar;
import android.icu.util.LocaleData;
import android.icu.util.ULocale;
import java.util.Locale;

/**
 * The desktop's language and region formats as the one locale Android has for them (AHL 8.3 §4): the language is the
 * messages' (DesktopEntries.desktopLocale), the region and the formats those of LC_TIME (else of the messages), and the
 * choices Android's regional preferences keep as Unicode extensions are written out from the desktop's categories, as
 * Settings' «Regional preferences» writes them: hc (hour cycle: h23 or h12) and fw (first day of the week) of LC_TIME's
 * locale, mu (temperature unit: celsius or fahrenhe) of LC_MEASUREMENT's. A category is looked up as the C library does:
 * LC_ALL, else the category's own variable, else LANG; C and POSIX name none. The number format is the region's (ICU's data
 * of the locale): a LC_NUMERIC of another region than LC_TIME's cannot be had apart from it, nor can LC_PAPER, which
 * Android has no setting for.
 */
final class DesktopFormats {
    private DesktopFormats() {}

    /** The desktop's locale for Android, null for C/POSIX (the device build's language stays). */
    static Locale locale() {
        Locale lang = DesktopEntries.desktopLocale();
        if (lang == null) return null;
        Locale time = category("LC_TIME"), measure = category("LC_MEASUREMENT");
        Locale.Builder b = new Locale.Builder().setLocale(lang);
        if (time != null && !time.getCountry().isEmpty()) b.setRegion(time.getCountry());
        Locale base = b.build();
        ULocale formats = ULocale.forLocale(time != null ? time : base), units = ULocale.forLocale(measure != null ? measure : base);
        try {
            b.setUnicodeLocaleKeyword("fw", firstDay(formats));
            b.setUnicodeLocaleKeyword("hc", hourCycle(formats));
            b.setUnicodeLocaleKeyword("mu", LocaleData.getMeasurementSystem(units) == LocaleData.MeasurementSystem.US ? "fahrenhe" : "celsius");
        } catch (RuntimeException e) { D.warn("broker: desktop formats: " + e); return base; }
        return b.build();
    }

    private static Locale category(String name) {
        for (String n : new String[] {"LC_ALL", name, "LANG"}) {
            String v = System.getenv(n);
            if (v == null || v.isEmpty()) continue;
            v = v.replaceAll("[.@].*", "");
            return v.isEmpty() || v.equals("C") || v.equals("POSIX") ? null : Locale.forLanguageTag(v.replace('_', '-'));
        }
        return null;
    }

    private static String firstDay(ULocale l) {
        return switch (Calendar.getInstance(l).getFirstDayOfWeek()) {
            case Calendar.MONDAY -> "mon"; case Calendar.TUESDAY -> "tue"; case Calendar.WEDNESDAY -> "wed";
            case Calendar.THURSDAY -> "thu"; case Calendar.FRIDAY -> "fri"; case Calendar.SATURDAY -> "sat"; default -> "sun";
        };
    }

    private static String hourCycle(ULocale l) {
        return switch (DateTimePatternGenerator.getInstance(l).getDefaultHourCycle()) {
            case HOUR_CYCLE_11 -> "h11"; case HOUR_CYCLE_12 -> "h12"; case HOUR_CYCLE_24 -> "h24"; default -> "h23";
        };
    }
}
