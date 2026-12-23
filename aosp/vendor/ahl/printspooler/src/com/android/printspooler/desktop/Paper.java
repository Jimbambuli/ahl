package com.android.printspooler.desktop;

import android.os.Bundle;
import android.print.PageRange;
import android.print.PrintAttributes;
import android.print.PrintAttributes.MediaSize;
import java.util.ArrayList;
import java.util.List;

/** Android's PrintAttributes and page ranges as the Print portal's settings and page setup (org.freedesktop.portal.Print) */
final class Paper {
    private static final double MILS_PER_MM = 1000 / 25.4;
    /** What the app wants, as the dialog's first choice; paper it does not name is the desktop's default */
    static void ask(PrintAttributes a, Bundle settings, Bundle page) {
        MediaSize m = a.getMediaSize();
        boolean portrait = m == null || m.isPortrait();
        if (m != null && !m.getId().startsWith("UNKNOWN_")) {
            MediaSize p = m.asPortrait();
            String ppd = ppd(p.getId()), name = ppd != null ? ppd : p.getId();
            if (ppd != null) page.putString("PPDName", ppd);
            page.putString("Name", name);
            page.putString("DisplayName", name);
            page.putDouble("Width", p.getWidthMils() / MILS_PER_MM);
            page.putDouble("Height", p.getHeightMils() / MILS_PER_MM);
        }
        page.putString("Orientation", portrait ? "portrait" : "landscape");
        settings.putString("orientation", portrait ? "portrait" : "landscape");
        // color is the dialog's own default; KDE's backend takes "yes" for it, GTK's "true"
        if (a.getColorMode() == PrintAttributes.COLOR_MODE_MONOCHROME) settings.putString("use-color", "false");
        switch (a.getDuplexMode()) {
            case PrintAttributes.DUPLEX_MODE_NONE: settings.putString("duplex", "simplex"); break;
            case PrintAttributes.DUPLEX_MODE_LONG_EDGE: settings.putString("duplex", "vertical"); break;
            case PrintAttributes.DUPLEX_MODE_SHORT_EDGE: settings.putString("duplex", "horizontal"); break;
        }
    }

    /** the PPD's name of a standard size, which both desktops' dialogs know; null: another one */
    private static String ppd(String id) {
        if (id.matches("ISO_A\\d+")) return id.substring(4);
        if (id.matches("ISO_B\\d+")) return "ISO" + id.substring(4);
        if (id.matches("JIS_B\\d+")) return id.substring(4);
        switch (id) {
            case "NA_LETTER": return "Letter";
            case "NA_LEGAL": return "Legal";
            case "NA_TABLOID": case "NA_LEDGER": return "Tabloid";
            default: return null;
        }
    }

    /** What the user chose, for the app's layout; paper: if the answer names none */
    static PrintAttributes answer(Bundle settings, Bundle page, MediaSize paper) {
        double w = number(page, "Width"), h = number(page, "Height");
        MediaSize m = w > 0 && h > 0 ? size((int) Math.round(Math.min(w, h) * MILS_PER_MM), (int) Math.round(Math.max(w, h) * MILS_PER_MM), page) : paper.asPortrait();
        if (page.getString("Orientation", settings.getString("orientation", "")).contains("landscape")) m = m.asLandscape();
        PrintAttributes.Builder b = new PrintAttributes.Builder().setMediaSize(m)
                .setMinMargins(new PrintAttributes.Margins(mils(page, "MarginLeft"), mils(page, "MarginTop"), mils(page, "MarginRight"), mils(page, "MarginBottom")))
                .setColorMode(settings.getString("use-color", "true").matches("true|yes") ? PrintAttributes.COLOR_MODE_COLOR : PrintAttributes.COLOR_MODE_MONOCHROME)
                .setDuplexMode(switch (settings.getString("duplex", "simplex")) {
                    case "vertical" -> PrintAttributes.DUPLEX_MODE_LONG_EDGE;
                    case "horizontal" -> PrintAttributes.DUPLEX_MODE_SHORT_EDGE;
                    default -> PrintAttributes.DUPLEX_MODE_NONE;
                });
        // the desktop's may be the screen's (KDE: 96) or more than an app can draw in its memory
        java.util.regex.Matcher r = java.util.regex.Pattern.compile("\\d{1,5}").matcher(settings.getString("resolution", ""));
        int dpi = Math.max(300, Math.min(600, r.find() ? Integer.parseInt(r.group()) : 300));
        return b.setResolution(new PrintAttributes.Resolution("desktop", dpi + " dpi", dpi, dpi)).build();
    }

    private static MediaSize size(int w, int h, Bundle page) {
        for (MediaSize s : MediaSize.getAllPredefinedSizes()) {
            MediaSize p = s.asPortrait();
            if (Math.abs(p.getWidthMils() - w) < 25 && Math.abs(p.getHeightMils() - h) < 25) return p;
        }
        String name = page.getString("DisplayName", page.getString("Name", ""));
        return new MediaSize("desktop_" + w + "x" + h, name.isEmpty() ? "Custom" : name, w, h);
    }

    private static double number(Bundle b, String k) { return b.get(k) instanceof Number n ? n.doubleValue() : 0; }
    private static int mils(Bundle b, String k) { return (int) Math.max(0, Math.round(number(b, k) * MILS_PER_MM)); }

    /** The document's pages to write: the portal's ranges (from 0), and for a file the even or odd ones (a printer's CUPS chooses those itself); count: 0 if unknown; empty: none of its pages */
    static PageRange[] pages(Bundle settings, int count) {
        List<PageRange> l = new ArrayList<>();
        int last = count > 0 ? count - 1 : Integer.MAX_VALUE;
        if ("ranges".equals(settings.getString("print-pages"))) {
            for (String r : settings.getString("page-ranges", "").split(",")) {
                java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\s*(\\d{1,8})(?:-(\\d{1,8}))?\\s*").matcher(r);
                if (!m.matches()) continue;
                int from = Integer.parseInt(m.group(1)), to = Math.min(last, m.group(2) == null ? from : Integer.parseInt(m.group(2)));
                if (from <= to) l.add(new PageRange(from, to));
            }
        } else l.add(count > 0 ? new PageRange(0, last) : PageRange.ALL_PAGES);
        String set = settings.getString("page-set", "all");
        if (count > 0 && settings.getString("output-uri") != null && set.matches("even|odd")) {
            List<PageRange> some = new ArrayList<>();
            for (PageRange r : l) for (int i = r.getStart(); i <= r.getEnd(); i++) if (i % 2 == (set.equals("odd") ? 0 : 1)) some.add(new PageRange(i, i));
            l = some;
        }
        return l.toArray(new PageRange[0]);
    }
}
