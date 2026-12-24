package io.github.jimbambuli.ahl.print;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.pdf.PdfDocument;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.print.PageRange;
import android.print.PrintAttributes;
import android.print.PrintDocumentAdapter;
import android.print.PrintDocumentInfo;
import android.print.PrintJob;
import android.print.PrintJobInfo;
import android.print.PrintManager;
import android.print.pdf.PrintedPdfDocument;
import android.util.Log;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.TextView;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.Arrays;

/** Prints on `--es go KIND --es title TITLE`: text (six pages), all (writes every page whatever it is asked for), image, web, slow (a layout of 4 s, cancelled as asked), fail (a layout that fails), gone (the activity ends while the dialog is open). What the adapter is asked and the job's states go to the log as "PR TITLE ...". */
public class Main extends Activity {
    private static final int PAGES = 6;
    private final Handler h = new Handler(Looper.getMainLooper());

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        TextView t = new TextView(this);
        t.setText("Printtest");
        t.setTextSize(32);
        t.setGravity(android.view.Gravity.CENTER);
        setContentView(t);
        go(getIntent());
    }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); go(i); }

    static void log(String title, String s) { Log.i("print", "PR " + title + " " + s); }

    private void go(Intent i) {
        String kind = i.getStringExtra("go"), title = i.getStringExtra("title");
        if (kind == null) return;
        PrintManager m = getSystemService(PrintManager.class);
        log(title, "feature " + getPackageManager().hasSystemFeature("android.software.print") + " manager " + (m != null));
        if (m == null) return;
        if (kind.equals("cancel")) { for (PrintJob j : m.getPrintJobs()) { log(title, "cancels " + j.getInfo().getLabel()); j.cancel(); } return; }
        if (kind.equals("web")) { web(m, title); return; }
        // the attributes of the "want" cases: what the desktop's dialog starts with
        PrintAttributes a = !i.getBooleanExtra("want", false) ? null : new PrintAttributes.Builder().setMediaSize(PrintAttributes.MediaSize.NA_LETTER.asLandscape())
                .setColorMode(PrintAttributes.COLOR_MODE_MONOCHROME).setDuplexMode(PrintAttributes.DUPLEX_MODE_LONG_EDGE).build();
        watch(title, m.print(title, kind.equals("image") ? new Image(title) : new Text(title, kind), a));
        if (kind.equals("gone")) h.postDelayed(this::finish, 3000);
    }

    private void watch(String title, PrintJob j) {
        if (j == null) { log(title, "no job"); return; }
        int[] last = {-1};
        h.post(new Runnable() {
            @Override public void run() {
                int s = j.getInfo().getState();   // once: isCompleted() and its like ask again, and the state may change between two questions
                if (s != last[0]) log(title, "state " + (last[0] = s) + (s == PrintJobInfo.STATE_COMPLETED ? " completed" : s == PrintJobInfo.STATE_CANCELED ? " cancelled" : s == PrintJobInfo.STATE_FAILED ? " failed" : ""));
                if (s != PrintJobInfo.STATE_COMPLETED && s != PrintJobInfo.STATE_CANCELED) h.postDelayed(this, 20);
            }
        });
    }

    private void web(PrintManager m, String title) {
        WebView w = new WebView(this);
        w.setWebViewClient(new WebViewClient() {
            private boolean done;
            @Override public void onPageFinished(WebView v, String url) {
                if (done) return;
                done = true;
                watch(title, m.print(title, v.createPrintDocumentAdapter(title), null));
            }
        });
        setContentView(w);
        StringBuilder s = new StringBuilder("<html><body><h1>Web heading</h1>");
        for (int i = 1; i <= 120; i++) s.append("<p>Paragraph ").append(i).append("</p>");
        w.loadDataWithBaseURL(null, s.append("</body></html>").toString(), "text/html", "utf-8", null);
    }

    private static String size(PrintAttributes a) {
        PrintAttributes.Margins g = a.getMinMargins();
        return a.getMediaSize().getId() + " " + a.getMediaSize().getWidthMils() + "x" + a.getMediaSize().getHeightMils() + " color " + a.getColorMode() + " duplex " + a.getDuplexMode()
                + " dpi " + a.getResolution().getHorizontalDpi() + " margins " + g.getLeftMils() + "," + g.getTopMils() + "," + g.getRightMils() + "," + g.getBottomMils();
    }

    private class Text extends PrintDocumentAdapter {
        final String title, kind; PrintAttributes a;
        Text(String title, String kind) { this.title = title; this.kind = kind; }
        @Override public void onStart() { log(title, "onStart"); }
        @Override public void onFinish() { log(title, "onFinish"); }
        @Override public void onLayout(PrintAttributes o, PrintAttributes n, CancellationSignal c, LayoutResultCallback r, Bundle x) {
            log(title, "onLayout " + size(n) + " preview " + x.getBoolean(EXTRA_PRINT_PREVIEW));
            a = n;
            if (kind.equals("fail")) { r.onLayoutFailed("No layout today"); return; }
            Runnable done = () -> r.onLayoutFinished(new PrintDocumentInfo.Builder(title + ".pdf").setPageCount(PAGES).setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT).build(), true);
            if (!kind.equals("slow")) { done.run(); return; }
            c.setOnCancelListener(() -> { h.removeCallbacks(done); log(title, "layout cancelled"); r.onLayoutCancelled(); });
            h.postDelayed(done, 4000);
        }
        @Override public void onWrite(PageRange[] pages, ParcelFileDescriptor to, CancellationSignal c, WriteResultCallback r) {
            log(title, "onWrite " + Arrays.toString(pages));
            PrintedPdfDocument d = new PrintedPdfDocument(Main.this, a);
            Paint p = new Paint();
            p.setTextSize(24);
            for (int i = 0; i < PAGES; i++) {
                boolean want = kind.equals("all");
                for (PageRange g : pages) want |= i >= g.getStart() && i <= g.getEnd();
                if (!want) continue;
                PdfDocument.Page g = d.startPage(i);
                g.getCanvas().drawText("Page number " + (i + 1), 72, 72, p);
                d.finishPage(g);
            }
            try (FileOutputStream o = new FileOutputStream(to.getFileDescriptor())) { d.writeTo(o); }
            catch (IOException e) { r.onWriteFailed(e.toString()); return; }
            finally { d.close(); }
            r.onWriteFinished(kind.equals("all") ? new PageRange[] {PageRange.ALL_PAGES} : pages);
        }
    }

    /** a picture on one page, as androidx.print's PrintHelper prints one: scaled to fit, the page turned as the desktop's answer says */
    private class Image extends PrintDocumentAdapter {
        final String title; PrintAttributes a;
        Image(String title) { this.title = title; }
        @Override public void onLayout(PrintAttributes o, PrintAttributes n, CancellationSignal c, LayoutResultCallback r, Bundle x) {
            log(title, "onLayout " + size(n));
            a = n;
            r.onLayoutFinished(new PrintDocumentInfo.Builder(title).setContentType(PrintDocumentInfo.CONTENT_TYPE_PHOTO).setPageCount(1).build(), !n.equals(o));
        }
        @Override public void onWrite(PageRange[] pages, ParcelFileDescriptor to, CancellationSignal c, WriteResultCallback r) {
            Bitmap b = Bitmap.createBitmap(300, 200, Bitmap.Config.ARGB_8888);
            Canvas k = new Canvas(b);
            k.drawColor(Color.RED);
            Paint p = new Paint();
            p.setColor(Color.BLUE);
            k.drawRect(150, 0, 300, 200, p);
            PrintedPdfDocument d = new PrintedPdfDocument(Main.this, a);
            PdfDocument.Page g = d.startPage(1);
            RectF to2 = new RectF(g.getInfo().getContentRect());
            Matrix m = new Matrix();
            m.setRectToRect(new RectF(0, 0, 300, 200), to2, Matrix.ScaleToFit.CENTER);
            g.getCanvas().drawBitmap(b, m, null);
            d.finishPage(g);
            try (FileOutputStream o = new FileOutputStream(to.getFileDescriptor())) { d.writeTo(o); }
            catch (IOException e) { r.onWriteFailed(e.toString()); return; }
            finally { d.close(); }
            r.onWriteFinished(new PageRange[] {PageRange.ALL_PAGES});
        }
    }
}
