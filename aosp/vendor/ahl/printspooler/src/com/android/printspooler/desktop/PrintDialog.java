package com.android.printspooler.desktop;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.ProgressDialog;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.AsyncTask;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.print.IPrintDocumentAdapter;
import android.print.PageRange;
import android.print.PrintAttributes;
import android.print.PrintAttributes.MediaSize;
import android.print.PrintDocumentInfo;
import android.print.PrintJobInfo;
import android.print.PrintManager;
import android.print.PrinterId;
import android.util.Log;
import com.android.printspooler.R;
import com.android.printspooler.model.MutexFileProvider;
import com.android.printspooler.model.PrintSpoolerProvider;
import com.android.printspooler.model.PrintSpoolerService;
import com.android.printspooler.model.RemotePrintDocument;
import com.android.printspooler.renderer.IPdfEditor;
import com.android.printspooler.renderer.PdfManipulationService;
import com.android.printspooler.util.MediaSizeUtils;
import com.android.printspooler.util.PageRangeUtils;
import java.io.File;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;

/** In place of AOSP's PrintActivity: the desktop's print dialog, then the app's document laid out for its answer, then the job queued for DesktopPrintService. It has no window of its own unless the app takes its time or something fails. */
public final class PrintDialog extends Activity implements RemotePrintDocument.UpdateResultCallbacks {
    private static final long SHOWN_AFTER_MS = 700;
    private final Handler main = new Handler(Looper.getMainLooper());
    private PrintSpoolerProvider provider;
    private PrintJobInfo job;
    private String id;
    private MutexFileProvider file;
    private RemotePrintDocument document;
    private MediaSize paper;
    private Bundle settings;   // the desktop's answer; null while its dialog is open
    private boolean writing, ended;
    private int endState = -1;   // the job's state once the app's running command ended
    private android.app.Dialog dialog;

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        job = getIntent().getParcelableExtra(PrintManager.EXTRA_PRINT_JOB, PrintJobInfo.class);
        IBinder adapter = getIntent().getExtras().getBinder(PrintManager.EXTRA_PRINT_DOCUMENT_ADAPTER);
        if (job == null || adapter == null) throw new IllegalArgumentException("no print job or adapter");
        if (job.getAttributes() == null) job.setAttributes(new PrintAttributes.Builder().build());
        id = job.getId().flattenToString();
        provider = new PrintSpoolerProvider(this, () -> {
            // made again (its process went): the desktop's dialog and the app's document are lost
            if (saved == null && !isFinishing() && !isDestroyed()) {
                provider.getSpooler().createPrintJob(job);
                // PrintManagerService hears of the job's states only while it is bound to the spooler: PrintActivity's search for printers binds it, here a question does
                // (its answer comes over this thread)
                AsyncTask.THREAD_POOL_EXECUTOR.execute(() -> {
                    getSystemService(PrintManager.class).getPrintJobs();
                    main.post(() -> { if (!ended) ask(adapter); });
                });
            } else end(PrintJobInfo.STATE_CANCELED);
        });
        getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, () -> end(PrintJobInfo.STATE_CANCELED));
    }

    private void ask(IBinder adapter) {
        try { file = new MutexFileProvider(PrintSpoolerService.generateFileForPrintJob(this, job.getId())); }
        catch (java.io.IOException e) { failed(e.toString(), null); return; }
        document = new RemotePrintDocument(this, IPrintDocumentAdapter.Stub.asInterface(adapter), file, () -> {
            Log.w(Desktop.TAG, "job " + id + ": the printing app or its activity went");
            if (!ended) end(PrintJobInfo.STATE_CANCELED);
        }, this);
        if (document.isDestroyed()) { document = null; end(PrintJobInfo.STATE_CANCELED); return; }
        document.start();
        paper = MediaSizeUtils.getDefault(this);
        Bundle s = new Bundle(), p = new Bundle();
        Paper.ask(job.getAttributes(), s, p);
        s.putString("output-basename", job.getLabel().replaceAll("[/\\x00-\\x1f]", "_").replaceAll("(?i)\\.pdf$", ""));
        try { Desktop.dialog(id, getTaskId(), job.getLabel(), s, p, this::answered); }
        catch (RuntimeException e) { failed(e.toString(), null); }
    }

    private void answered(int what, Bundle x) {
        if (ended || endState >= 0) return;
        if (what == Desktop.CANCELLED) { end(PrintJobInfo.STATE_CANCELED); return; }
        if (what != Desktop.DONE) { failed("the desktop's print dialog", null); return; }
        settings = x.getBundle("settings");
        PrintAttributes a = Paper.answer(settings, x.getBundle("page"), paper);
        job.setAttributes(a);
        job.setPrinterId(new PrinterId(new ComponentName(this, DesktopPrintService.class), DesktopPrintService.PRINTER));
        job.setPrinterName(getString(R.string.desktop_printers));
        try { job.setCopies(Math.max(1, Integer.parseInt(settings.getString("n-copies", "1")))); } catch (NumberFormatException e) { }
        Bundle o = new Bundle();
        o.putString(Desktop.TOKEN, Long.toString(x.getLong("token")));
        job.setAdvancedOptions(o);
        Log.i(Desktop.TAG, "job " + id + ": " + a + " " + settings);
        main.postDelayed(this::progress, SHOWN_AFTER_MS);
        document.update(a, null, false);   // the layout: how many pages there are
    }

    @Override public void onUpdateCompleted(RemotePrintDocument.RemotePrintDocumentInfo d) {
        if (endState >= 0) { end(endState); return; }
        if (ended || settings == null) return;
        int count = d.info == null || d.info.getPageCount() == PrintDocumentInfo.PAGE_COUNT_UNKNOWN ? 0 : d.info.getPageCount();
        if (!writing) {
            writing = true;
            PageRange[] pages = Paper.pages(settings, count);
            if (pages.length == 0) { failed("no such page of " + count, getString(R.string.no_pages)); return; }
            main.post(() -> { if (!ended && endState < 0) document.update(job.getAttributes(), pages, false); });
            return;
        }
        job.setDocumentInfo(d.info);
        job.setPages(d.pagesInFileToPrint == null ? new PageRange[] {PageRange.ALL_PAGES} : d.pagesInFileToPrint);
        fit();
    }

    @Override public void onUpdateCanceled() { end(endState >= 0 ? endState : PrintJobInfo.STATE_CANCELED); }

    @Override public void onUpdateFailed(CharSequence error) {
        if (endState >= 0) end(endState); else failed("the app's document: " + error, error);
    }

    /** The file as the chosen pages on the chosen paper (AOSP's DocumentTransformer in PrintActivity): the portal prints it as it is */
    private void fit() {
        Intent in = new Intent(PdfManipulationService.ACTION_GET_EDITOR).setClass(this, PdfManipulationService.class);
        Context c = getApplicationContext();
        c.bindService(in, new ServiceConnection() {
            private boolean started;
            @Override public void onServiceConnected(ComponentName n, IBinder b) {
                if (started) return;
                started = true;
                ServiceConnection me = this;
                AsyncTask.THREAD_POOL_EXECUTOR.execute(() -> {
                    String error = null;
                    int[] pages = {0};
                    try { pages[0] = edit(IPdfEditor.Stub.asInterface(b)); }
                    catch (java.io.IOException | android.os.RemoteException | RuntimeException e) { error = e.toString(); }
                    String no = error;
                    main.post(() -> {
                        c.unbindService(me);
                        if (ended) return;
                        if (no != null) { failed("the app's PDF: " + no, null); return; }
                        job.setPages(new PageRange[] {PageRange.ALL_PAGES});
                        PrintDocumentInfo i = new PrintDocumentInfo.Builder(job.getDocumentInfo().getName())
                                .setContentType(job.getDocumentInfo().getContentType()).setPageCount(pages[0]).build();
                        i.setDataSize(PrintSpoolerService.generateFileForPrintJob(PrintDialog.this, job.getId()).length());
                        job.setDocumentInfo(i);
                        end(PrintJobInfo.STATE_QUEUED);
                    });
                });
            }
            @Override public void onServiceDisconnected(ComponentName n) { }
        }, Context.BIND_AUTO_CREATE);
    }

    private int edit(IPdfEditor editor) throws java.io.IOException, android.os.RemoteException {
        File f = file.acquireFile(null), t = null;
        try {
            int count;
            try (ParcelFileDescriptor in = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_WRITE)) { count = editor.openDocument(in); }
            int left = count, next = 0;
            java.util.List<PageRange> drop = new java.util.ArrayList<>();
            for (PageRange r : PageRangeUtils.normalize(job.getPages())) {
                if (r.getStart() > next) drop.add(new PageRange(next, r.getStart() - 1));
                next = r.getEnd() == Integer.MAX_VALUE ? Integer.MAX_VALUE : r.getEnd() + 1;
            }
            if (next < count) drop.add(new PageRange(next, count - 1));
            for (PageRange r : drop) left -= Math.max(0, Math.min(count - 1, r.getEnd()) - r.getStart() + 1);
            if (left <= 0) throw new java.io.IOException("no page left of " + count);
            if (!drop.isEmpty()) editor.removePages(drop.toArray(new PageRange[0]));
            editor.applyPrintAttributes(job.getAttributes());
            t = File.createTempFile("print_job", ".pdf", getCacheDir());
            try (ParcelFileDescriptor out = ParcelFileDescriptor.open(t, ParcelFileDescriptor.MODE_READ_WRITE)) { editor.write(out); }
            editor.closeDocument();
            Files.copy(t.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING);
            return left;
        } finally {
            if (t != null) t.delete();
            file.releaseFile();
        }
    }

    private AlertDialog.Builder builder() {
        return new AlertDialog.Builder(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight);
    }

    private void progress() {
        if (ended || endState >= 0 || dialog != null) return;
        ProgressDialog p = new ProgressDialog(this, com.android.internal.R.style.Theme_DeviceDefault_Dialog_Alert_DayNight);
        p.setMessage(getString(R.string.printing_notification_title_template, job.getLabel()));
        p.setCanceledOnTouchOutside(false);
        p.setButton(android.content.DialogInterface.BUTTON_NEGATIVE, getString(R.string.cancel), (d, w) -> p.cancel());
        p.setOnCancelListener(d -> end(PrintJobInfo.STATE_CANCELED));
        dialog = p;
        p.show();
    }

    /** Told to the user, then the job is cancelled, as PrintActivity does with a document it cannot print */
    private void failed(String why, CharSequence text) {
        Log.w(Desktop.TAG, "job " + id + ": " + why);
        if (ended || isFinishing()) return;
        if (dialog != null) dialog.dismiss();
        dialog = builder().setMessage(text == null || text.length() == 0 ? getString(R.string.print_error_default_message) : text)
                .setPositiveButton(android.R.string.ok, (d, w) -> d.cancel()).setOnCancelListener(d -> end(PrintJobInfo.STATE_CANCELED)).show();
    }

    private void end(int state) {
        if (ended) return;
        if (settings == null) Desktop.close(id);
        if (document != null && document.isUpdating()) {   // its callback comes back here
            boolean first = endState < 0;
            endState = state;
            if (first) document.cancel(true);
            return;
        }
        ended = true;
        main.removeCallbacksAndMessages(null);
        if (dialog != null) { dialog.setOnCancelListener(null); dialog.dismiss(); }
        if (document != null) { document.finish(); document.destroy(); }
        PrintSpoolerService s = provider.getSpooler();
        if (s != null) {
            Log.i(Desktop.TAG, "job " + id + ": " + PrintJobInfo.stateToString(state));
            if (state == PrintJobInfo.STATE_QUEUED) s.updatePrintJobUserConfigurableOptionsNoPersistence(job);
            s.setPrintJobState(job.getId(), state, null);
            provider.destroy();
        }
        finish();
    }

    @Override protected void onDestroy() {
        end(PrintJobInfo.STATE_CANCELED);
        super.onDestroy();
    }
}
