package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Rect;
import android.graphics.RectF;
import android.os.Bundle;
import android.os.Parcelable;
import android.util.AttributeSet;
import android.view.GestureDetector;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.View;

import com.google.android.material.color.MaterialColors;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;

/** A world map in the Web Mercator projection: the app's own land (Natural Earth's 1:110m, assets/world-land.bin, made by
 *  tools/natural-earth-map.py), without the network; with tiles (setTiles: OpenStreetMap's, MapTiles) the tiles of the part
 *  shown over it, each as soon as it is there. Zoom with the mouse wheel, pinching, + and − or zoomBy, pan by dragging or
 *  the arrow keys; a tap, a click or Enter (the centre) chooses a place. The marker shows the chosen place. Colours from
 *  the theme (light, dark). */
public final class WorldMapView extends View {
    /** A place chosen on the map (degrees). */
    interface OnChosen {
        void chosen(double latitude, double longitude);
    }

    private static final double MAX_LAT = 85.0511287798;    // Web Mercator's square world
    private static final float MAX_ZOOM_LAND = 64, MAX_ZOOM_TILES = 1 << 17;
    private static Path land;       // the asset's rings in Web Mercator's unit square (x east, y south), read once per process

    private final Paint landPaint = new Paint(Paint.ANTI_ALIAS_FLAG), coastPaint = new Paint(Paint.ANTI_ALIAS_FLAG),
            gridPaint = new Paint(Paint.ANTI_ALIAS_FLAG), markerPaint = new Paint(Paint.ANTI_ALIAS_FLAG),
            markerRing = new Paint(Paint.ANTI_ALIAS_FLAG), tilePaint = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final int ocean;
    private final float dp;
    private final Path shown = new Path();
    private final Matrix matrix = new Matrix();
    private final Rect src = new Rect();
    private final RectF dst = new RectF();
    private final ScaleGestureDetector pinch;
    private final GestureDetector gestures;
    private double centerX = 0.5, centerY = 0.5;    // the map's centre in the unit square
    private float zoom = 1;                         // 1: the whole world fits
    private double markerLat = Double.NaN, markerLon = Double.NaN;
    private OnChosen onChosen;
    private MapTiles tiles;
    private final Runnable redraw = this::postInvalidateOnAnimation;

    public WorldMapView(Context context, AttributeSet attrs) {
        super(context, attrs);
        dp = getResources().getDisplayMetrics().density;
        ocean = MaterialColors.getColor(this, com.google.android.material.R.attr.colorSurfaceContainerHighest);
        landPaint.setColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorSecondaryContainer));
        coastPaint.setColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOutline));
        coastPaint.setStyle(Paint.Style.STROKE);
        coastPaint.setStrokeWidth(dp);
        gridPaint.setColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOutlineVariant));
        gridPaint.setStrokeWidth(dp);
        markerPaint.setColor(MaterialColors.getColor(this, androidx.appcompat.R.attr.colorPrimary));
        markerRing.setColor(MaterialColors.getColor(this, com.google.android.material.R.attr.colorOnPrimary));
        markerRing.setStyle(Paint.Style.STROKE);
        markerRing.setStrokeWidth(2 * dp);
        land(context);
        pinch = new ScaleGestureDetector(context, new ScaleGestureDetector.SimpleOnScaleGestureListener() {
            @Override
            public boolean onScale(ScaleGestureDetector d) {
                zoomAt(d.getScaleFactor(), d.getFocusX(), d.getFocusY());
                return true;
            }
        });
        gestures = new GestureDetector(context, new GestureDetector.SimpleOnGestureListener() {
            @Override
            public boolean onDown(MotionEvent e) {
                return true;
            }

            @Override
            public boolean onScroll(MotionEvent e1, MotionEvent e2, float dx, float dy) {
                double s = scale();
                moveTo(centerX + dx / s, centerY + dy / s);
                return true;
            }

            @Override
            public boolean onSingleTapUp(MotionEvent e) {
                choose(e.getX(), e.getY());
                return true;
            }
        });
        setFocusable(true);
    }

    void setOnChosen(OnChosen listener) {
        onChosen = listener;
    }

    /** The tiles over the land (null: none, only the land). */
    void setTiles(MapTiles t) {
        tiles = t;
        if (t == null) zoom = Math.min(zoom, MAX_ZOOM_LAND);
        invalidate();
    }

    /** The zoom at which a place found by name is shown: a town with tiles, a region without. */
    float placeZoom() {
        return tiles != null ? 2048 : 16;
    }

    /** The marker at the place; NaN: none. */
    void setMarker(double latitude, double longitude) {
        markerLat = latitude;
        markerLon = longitude;
        invalidate();
    }

    /** Centres the map on the place, zoomed in at least to zoom. */
    void centerOn(double latitude, double longitude, float atLeast) {
        zoom = Math.max(zoom, Math.min(maxZoom(), atLeast));
        moveTo(x(longitude), y(latitude));
    }

    /** Zooms around the centre. */
    void zoomBy(float factor) {
        zoomAt(factor, getWidth() / 2f, getHeight() / 2f);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
        if (!isEnabled()) return false;
        if (e.getActionMasked() == MotionEvent.ACTION_DOWN) getParent().requestDisallowInterceptTouchEvent(true);  // a drag pans the map, not the page
        pinch.onTouchEvent(e);
        if (!pinch.isInProgress()) gestures.onTouchEvent(e);
        if (e.getActionMasked() == MotionEvent.ACTION_UP) performClick();
        return true;
    }

    @Override
    public boolean performClick() {
        return super.performClick();
    }

    @Override
    public boolean onGenericMotionEvent(MotionEvent e) {
        if (isEnabled() && e.isFromSource(InputDevice.SOURCE_CLASS_POINTER) && e.getActionMasked() == MotionEvent.ACTION_SCROLL) {
            float v = e.getAxisValue(MotionEvent.AXIS_VSCROLL);
            if (v != 0) {
                zoomAt((float) Math.pow(1.25, v), e.getX(), e.getY());
                return true;
            }
        }
        return super.onGenericMotionEvent(e);
    }

    /** The keyboard: the arrows pan by a fifth of the view, + and − zoom, Enter chooses the centre. */
    @Override
    public boolean onKeyDown(int code, KeyEvent e) {
        double s = scale(), step = Math.min(getWidth(), getHeight()) / 5.0 / Math.max(s, 1e-9);
        switch (code) {
            case KeyEvent.KEYCODE_DPAD_LEFT: moveTo(centerX - step, centerY); return true;
            case KeyEvent.KEYCODE_DPAD_RIGHT: moveTo(centerX + step, centerY); return true;
            case KeyEvent.KEYCODE_DPAD_UP: moveTo(centerX, centerY - step); return true;
            case KeyEvent.KEYCODE_DPAD_DOWN: moveTo(centerX, centerY + step); return true;
            case KeyEvent.KEYCODE_PLUS: case KeyEvent.KEYCODE_NUMPAD_ADD: case KeyEvent.KEYCODE_EQUALS: zoomBy(2); return true;
            case KeyEvent.KEYCODE_MINUS: case KeyEvent.KEYCODE_NUMPAD_SUBTRACT: zoomBy(0.5f); return true;
            case KeyEvent.KEYCODE_ENTER: case KeyEvent.KEYCODE_NUMPAD_ENTER: case KeyEvent.KEYCODE_DPAD_CENTER:
                choose(getWidth() / 2f, getHeight() / 2f);
                return true;
            default: return super.onKeyDown(code, e);
        }
    }

    private void choose(float px, float py) {
        double s = scale();
        double x = centerX + (px - getWidth() / 2f) / s, y = centerY + (py - getHeight() / 2f) / s;
        if (onChosen != null && x >= 0 && x <= 1 && y >= 0 && y <= 1) onChosen.chosen(lat(y), lon(x));
    }

    @Override
    protected void onDraw(Canvas c) {
        c.drawColor(ocean);
        double s = scale();
        float w = getWidth() / 2f, h = getHeight() / 2f;
        if (s * 1 < (1 << 21) && land != null) {       // the land (beyond that its coarse lines are of no use and floats too short)
            for (int lon = -180; lon <= 180; lon += 30) {       // the graticule, every 30°
                float px = (float) ((x(lon) - centerX) * s + w);
                c.drawLine(px, (float) ((0 - centerY) * s + h), px, (float) ((1 - centerY) * s + h), gridPaint);
            }
            for (int lat = -60; lat <= 60; lat += 30) {
                float py = (float) ((y(lat) - centerY) * s + h);
                c.drawLine((float) ((0 - centerX) * s + w), py, (float) ((1 - centerX) * s + w), py, gridPaint);
            }
            matrix.setTranslate((float) -centerX, (float) -centerY);
            matrix.postScale((float) s, (float) s);
            matrix.postTranslate(w, h);
            land.transform(matrix, shown);
            c.drawPath(shown, landPaint);
            c.drawPath(shown, coastPaint);
        }
        if (tiles != null) drawTiles(c, s, w, h);
        if (!Double.isNaN(markerLat)) {
            float px = (float) ((x(markerLon) - centerX) * s + w), py = (float) ((y(markerLat) - centerY) * s + h);
            c.drawCircle(px, py, 7 * dp, markerPaint);
            c.drawCircle(px, py, 7 * dp, markerRing);
        }
    }

    /** The tiles of the part shown at the level whose tiles are about their size (256 px), where one is not there yet a
     *  level above it, scaled, if that is there; the ones missing are asked for (MapTiles: only those shown now). */
    private void drawTiles(Canvas c, double s, float w, float h) {
        int z = (int) Math.max(0, Math.min(MapTiles.MAX_LEVEL, Math.round(Math.log(s / 256) / Math.log(2))));
        int n = 1 << z;
        double left = centerX - w / s, top = centerY - h / s, right = centerX + w / s, bottom = centerY + h / s;
        int x0 = Math.max(0, (int) Math.floor(left * n)), x1 = Math.min(n - 1, (int) Math.floor(right * n));
        int y0 = Math.max(0, (int) Math.floor(top * n)), y1 = Math.min(n - 1, (int) Math.floor(bottom * n));
        tiles.shown(z, x0, y0, x1, y1);
        for (int ty = y0; ty <= y1; ty++) {
            for (int tx = x0; tx <= x1; tx++) {
                dst.set((float) ((tx / (double) n - centerX) * s + w), (float) ((ty / (double) n - centerY) * s + h),
                        (float) (((tx + 1) / (double) n - centerX) * s + w), (float) (((ty + 1) / (double) n - centerY) * s + h));
                Bitmap b = tiles.tile(z, tx, ty, redraw);
                if (b != null) {
                    c.drawBitmap(b, null, dst, tilePaint);
                    continue;
                }
                for (int up = 1; up <= 3 && up <= z; up++) {   // a coarser one, its part
                    Bitmap p = tiles.cached(z - up, tx >> up, ty >> up);
                    if (p == null) continue;
                    int part = MapTiles.SIZE >> up, ox = (tx & ((1 << up) - 1)) * part, oy = (ty & ((1 << up) - 1)) * part;
                    src.set(ox, oy, ox + part, oy + part);
                    c.drawBitmap(p, src, dst, tilePaint);
                    break;
                }
            }
        }
    }

    @Override
    protected Parcelable onSaveInstanceState() {
        Bundle b = new Bundle();
        b.putParcelable("super", super.onSaveInstanceState());
        b.putDouble("x", centerX);
        b.putDouble("y", centerY);
        b.putFloat("zoom", zoom);
        return b;
    }

    @Override
    protected void onRestoreInstanceState(Parcelable state) {
        Bundle b = (Bundle) state;
        super.onRestoreInstanceState(b.getParcelable("super", Parcelable.class));
        zoom = Math.min(maxZoom(), b.getFloat("zoom", 1));
        moveTo(b.getDouble("x", 0.5), b.getDouble("y", 0.5));
    }

    private float maxZoom() {
        return tiles != null ? MAX_ZOOM_TILES : MAX_ZOOM_LAND;
    }

    /** Pixels per unit of the square world. */
    private double scale() {
        return zoom * Math.min(getWidth(), getHeight());
    }

    private void zoomAt(float factor, float px, float py) {
        double s = scale();
        if (s <= 0) return;
        double x = centerX + (px - getWidth() / 2f) / s, y = centerY + (py - getHeight() / 2f) / s;   // stays under px, py
        zoom = Math.max(1, Math.min(maxZoom(), zoom * factor));
        double t = scale();
        moveTo(x - (px - getWidth() / 2f) / t, y - (py - getHeight() / 2f) / t);
    }

    private void moveTo(double x, double y) {
        centerX = Math.max(0, Math.min(1, x));
        centerY = Math.max(0, Math.min(1, y));
        invalidate();
    }

    static double x(double lon) {
        return (lon + 180) / 360;
    }

    static double y(double lat) {
        double r = Math.toRadians(Math.max(-MAX_LAT, Math.min(MAX_LAT, lat)));
        return (1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2;
    }

    static double lon(double x) {
        return x * 360 - 180;
    }

    static double lat(double y) {
        return Math.toDegrees(Math.atan(Math.sinh(Math.PI * (1 - 2 * y))));
    }

    private static synchronized Path land(Context context) {
        if (land != null) return land;
        try (InputStream raw = context.getAssets().open("world-land.bin"); DataInputStream in = new DataInputStream(
                new java.io.BufferedInputStream(raw))) {
            Path p = new Path();
            p.setFillType(Path.FillType.EVEN_ODD);      // holes are rings too
            for (int rings = in.readInt(); rings > 0; rings--) {
                int n = in.readInt();
                for (int i = 0; i < n; i++) {
                    float lon = in.readFloat(), lat = in.readFloat();
                    float px = (float) x(lon), py = (float) y(lat);
                    if (i == 0) p.moveTo(px, py);
                    else p.lineTo(px, py);
                }
                p.close();
            }
            land = p;
        } catch (IOException e) {
            android.util.Log.w("WorldMapView", "no map data", e);
        }
        return land;
    }
}
