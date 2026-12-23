package ahl;

import android.icu.text.DateTimePatternGenerator;
import android.icu.util.Calendar;
import android.icu.util.LocaleData;
import android.icu.util.ULocale;
import java.util.Locale;

/** The desktop's language and region formats as the one locale Android has for them (AHL 8.3 §4): the language is the messages' (DesktopEntries.desktopLocale), the region and formats those of LC_TIME (else of the messages). */
final class DesktopFormats {
    private DesktopFormats() {}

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
        String[] days = {"sun", "mon", "tue", "wed", "thu", "fri", "sat"};
        return days[Calendar.getInstance(l).getFirstDayOfWeek() - 1];
    }

    private static String hourCycle(ULocale l) {
        switch (DateTimePatternGenerator.getInstance(l).getDefaultHourCycle()) {
            case HOUR_CYCLE_11: return "h11";
            case HOUR_CYCLE_12: return "h12";
            case HOUR_CYCLE_24: return "h24";
            default: return "h23";
        }
    }
}
