package ahl;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.ComponentInfo;
import android.content.pm.PackageItemInfo;
import android.content.pm.PackageManager;
import android.content.res.Resources;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.ImageDecoder;
import android.graphics.drawable.AdaptiveIconDrawable;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.Icon;

/** The apps' images for the desktop, decoded at most MAX pixels wide and high. One that cannot be loaded or drawn, whatever the error, is no image: this process is the whole world's. */
final class Icons {
    private static final int MAX = 512;

    /** An app's or activity's icon as the launcher draws it, PackageManager's default one if it cannot be loaded. */
    static Drawable drawable(PackageItemInfo i, PackageManager pm) {
        try {
            int id = i instanceof ComponentInfo ? ((ComponentInfo) i).getIconResource() : i.icon;
            if (id != 0) return resource(pm.getResourcesForApplication(i instanceof ComponentInfo ? ((ComponentInfo) i).applicationInfo : (ApplicationInfo) i), id);
        } catch (Throwable e) { D.warn("broker: icon of " + i.packageName + ": " + e); }
        return pm.getDefaultActivityIcon();
    }
    static Bitmap bitmap(PackageItemInfo i, PackageManager pm, int px) {
        try { return draw(drawable(i, pm), px); }
        catch (Throwable e) { D.warn("broker: icon of " + i.packageName + ": " + e); }
        return draw(pm.getDefaultActivityIcon(), px);
    }
    static Bitmap bitmap(String pkg, Context pc, int px) {
        try { return bitmap(pc.getPackageManager().getApplicationInfo(pkg, 0), pc.getPackageManager(), px); }
        catch (PackageManager.NameNotFoundException e) { return null; }
    }

    static Drawable drawable(Icon i, Context pc) {
        try { return load(i, pc); }
        catch (Throwable e) { D.warn("broker: image " + i + " of " + pc.getPackageName() + ": " + e); return null; }
    }
    static Bitmap bitmap(Icon i, Context pc, int px) {
        try { return draw(load(i, pc), px); }
        catch (Throwable e) { D.warn("broker: image " + i + " of " + pc.getPackageName() + ": " + e); return null; }
    }
    static Bitmap bitmap(ImageDecoder.Source s, String of, int px) {
        try { return draw(decode(s), px); }
        catch (Throwable e) { D.warn("broker: image of " + of + ": " + e); return null; }
    }

    /** Icon.loadDrawable with the size kept (a bitmap in it has come decoded). */
    private static Drawable load(Icon i, Context pc) throws Exception {
        Drawable d;
        switch (i.getType()) {
            case Icon.TYPE_RESOURCE: {
                String p = i.getResPackage();
                d = resource("android".equals(p) ? Resources.getSystem() : p == null || p.isEmpty() || p.equals(pc.getPackageName()) ? pc.getResources()
                        : pc.getPackageManager().getResourcesForApplication(p), i.getResId());
                break;
            }
            case Icon.TYPE_DATA: d = decode(ImageDecoder.createSource(i.getDataBytes(), i.getDataOffset(), i.getDataLength())); break;
            case Icon.TYPE_URI: d = decode(ImageDecoder.createSource(pc.getContentResolver(), i.getUri())); break;
            case Icon.TYPE_URI_ADAPTIVE_BITMAP: d = new AdaptiveIconDrawable(null, decode(ImageDecoder.createSource(pc.getContentResolver(), i.getUri()))); break;
            default: return i.loadDrawable(pc);
        }
        if (i.hasTint()) { d = d.mutate(); d.setTintList(i.getTintList()); d.setTintBlendMode(i.getTintBlendMode()); }
        return d;
    }
    private static Drawable resource(Resources r, int id) throws java.io.IOException {
        android.util.TypedValue v = new android.util.TypedValue();
        r.getValue(id, v, true);
        if (v.string == null || v.string.toString().endsWith(".xml")) return r.getDrawable(id, null);
        return decode(ImageDecoder.createSource(r, id));
    }
    private static Drawable decode(ImageDecoder.Source s) throws java.io.IOException {
        return new BitmapDrawable(Resources.getSystem(), ImageDecoder.decodeBitmap(s, (d, info, x) -> {
            d.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
            int w = info.getSize().getWidth(), h = info.getSize().getHeight(), m = Math.max(w, h);
            if (m > MAX) d.setTargetSize(Math.max(1, (int) ((long) w * MAX / m)), Math.max(1, (int) ((long) h * MAX / m)));
        }));
    }
    private static Bitmap draw(Drawable d, int px) {
        if (d == null) return null;
        Bitmap b = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888);
        d.setBounds(0, 0, px, px);
        d.draw(new Canvas(b));
        return b;
    }
}
