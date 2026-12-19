package io.github.jimbambuli.ahl.settings;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.Path;
import android.os.Bundle;
import android.os.Parcelable;
import android.util.AttributeSet;
import android.view.GestureDetector;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.View;

import com.google.android.material.color.MaterialColors;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;

/** A world map from the app's own data, no tiles from the network: Natural Earth's 1:110m land (assets/world-land.bin, made by
 *  tools/natural-earth-map.py) in the equirectangular projection. Zoom with the mouse wheel, pinching or zoomBy, pan by
 *  dragging; a tap or click chooses a place. The marker shows the chosen place. Colours from the theme (light, dark). */
public final class WorldMapView extends View {
    /** A place chosen on the map (degrees). */
    interface OnChosen {
        void chosen(double latitude, double longitude);
    }

    private static final float MAX_ZOOM = 64;
    private static Path land;       // the asset's rings in degrees (x: longitude, y: -latitude), read once per process

    private final Paint landPaint = new Paint(Paint.ANTI_ALIAS_FLAG), coastPaint = new Paint(Paint.ANTI_ALIAS_FLAG),
            gridPaint = new Paint(Paint.ANTI_ALIAS_FLAG), markerPaint = new Paint(Paint.ANTI_ALIAS_FLAG),
            markerRing = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final int ocean;
    private final float dp;
    private final Path shown = new Path();
    private final Matrix matrix = new Matrix();
    private final ScaleGestureDetector pinch;
    private final GestureDetector gestures;
    private double centerLon, centerLat;    // the map's centre (degrees)
    private float zoom = 1;                 // 1: the whole world fits
    private double markerLat = Double.NaN, markerLon = Double.NaN;
    private OnChosen onChosen;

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
                moveTo(centerLon + dx / s, centerLat - dy / s);
                return true;
            }

            @Override
            public boolean onSingleTapUp(MotionEvent e) {
                double s = scale();
                double lon = centerLon + (e.getX() - getWidth() / 2f) / s, lat = centerLat - (e.getY() - getHeight() / 2f) / s;
                if (onChosen != null && Math.abs(lon) <= 180 && Math.abs(lat) <= 90) onChosen.chosen(lat, lon);
                return true;
            }
        });
        setFocusable(true);
    }

    void setOnChosen(OnChosen listener) {
        onChosen = listener;
    }

    /** The marker at the place; NaN: none. */
    void setMarker(double latitude, double longitude) {
        markerLat = latitude;
        markerLon = longitude;
        invalidate();
    }

    /** Centres the map on the place, zoomed in at least to zoom. */
    void centerOn(double latitude, double longitude, float atLeast) {
        zoom = Math.max(zoom, Math.min(MAX_ZOOM, atLeast));
        moveTo(longitude, latitude);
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

    @Override
    protected void onDraw(Canvas c) {
        c.drawColor(ocean);
        float s = (float) scale(), w = getWidth() / 2f, h = getHeight() / 2f;
        for (int lon = -180; lon <= 180; lon += 30) {       // the graticule, every 30°
            float x = (float) ((lon - centerLon) * s + w);
            c.drawLine(x, (float) ((centerLat - 90) * s + h), x, (float) ((centerLat + 90) * s + h), gridPaint);
        }
        for (int lat = -90; lat <= 90; lat += 30) {
            float y = (float) ((centerLat - lat) * s + h);
            c.drawLine((float) ((-180 - centerLon) * s + w), y, (float) ((180 - centerLon) * s + w), y, gridPaint);
        }
        if (land != null) {
            matrix.setTranslate((float) -centerLon, (float) centerLat);
            matrix.postScale(s, s);
            matrix.postTranslate(w, h);
            land.transform(matrix, shown);
            c.drawPath(shown, landPaint);
            c.drawPath(shown, coastPaint);
        }
        if (!Double.isNaN(markerLat)) {
            float x = (float) ((markerLon - centerLon) * s + w), y = (float) ((centerLat - markerLat) * s + h);
            c.drawCircle(x, y, 7 * dp, markerPaint);
            c.drawCircle(x, y, 7 * dp, markerRing);
        }
    }

    @Override
    protected Parcelable onSaveInstanceState() {
        Bundle b = new Bundle();
        b.putParcelable("super", super.onSaveInstanceState());
        b.putDouble("lon", centerLon);
        b.putDouble("lat", centerLat);
        b.putFloat("zoom", zoom);
        return b;
    }

    @Override
    protected void onRestoreInstanceState(Parcelable state) {
        Bundle b = (Bundle) state;
        super.onRestoreInstanceState(b.getParcelable("super", Parcelable.class));
        zoom = b.getFloat("zoom", 1);
        moveTo(b.getDouble("lon"), b.getDouble("lat"));
    }

    /** Pixels per degree. */
    private double scale() {
        return zoom * Math.min(getWidth() / 360.0, getHeight() / 180.0);
    }

    private void zoomAt(float factor, float x, float y) {
        double s = scale();
        if (s <= 0) return;
        double lon = centerLon + (x - getWidth() / 2f) / s, lat = centerLat - (y - getHeight() / 2f) / s;   // stays under x, y
        zoom = Math.max(1, Math.min(MAX_ZOOM, zoom * factor));
        double t = scale();
        moveTo(lon - (x - getWidth() / 2f) / t, lat + (y - getHeight() / 2f) / t);
    }

    private void moveTo(double lon, double lat) {
        centerLon = Math.max(-180, Math.min(180, lon));
        centerLat = Math.max(-90, Math.min(90, lat));
        invalidate();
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
                    if (i == 0) p.moveTo(lon, -lat);
                    else p.lineTo(lon, -lat);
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
