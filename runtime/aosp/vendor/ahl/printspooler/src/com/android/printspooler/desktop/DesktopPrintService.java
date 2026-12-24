package com.android.printspooler.desktop;

import android.os.ParcelFileDescriptor;
import android.printservice.PrintJob;
import android.printservice.PrintService;
import android.printservice.PrinterDiscoverySession;
import android.util.Log;

/** The print service of the desktop's printers: a job goes to the printer its dialog chose (PrintDialog), as a maker's service sends one to its printer. */
public final class DesktopPrintService extends PrintService {
    static final String PRINTER = "desktop";

    /** no printers to discover: the desktop's dialog lists them */
    @Override protected PrinterDiscoverySession onCreatePrinterDiscoverySession() { return null; }

    @Override protected void onPrintJobQueued(PrintJob job) {
        String id = job.getId().flattenToString(), title = job.getInfo().getLabel(), token = job.getAdvancedStringOption(Desktop.TOKEN);
        job.start();
        try (ParcelFileDescriptor f = job.getDocument().getData()) {
            if (f == null || token == null) throw new IllegalStateException(f == null ? "no document" : "no token");
            Desktop.print(id, title, Long.parseLong(token), f, (what, x) -> {
                Log.i(Desktop.TAG, "job " + id + ": the desktop: " + (what == Desktop.DONE ? "has it" : what == Desktop.CANCELLED ? "cancelled" : "failed"));
                if (what == Desktop.DONE) job.complete();
                else if (what == Desktop.CANCELLED) job.cancel();
                else job.fail(getString(com.android.printspooler.R.string.print_error_printer_unavailable));
            });
        } catch (java.io.IOException | RuntimeException e) {
            Log.w(Desktop.TAG, "job " + id + ": " + e);
            job.fail(getString(com.android.printspooler.R.string.print_error_default_message));
        }
    }

    /** until the desktop has the document; what it has is cancelled there */
    @Override protected void onRequestCancelPrintJob(PrintJob job) {
        Desktop.close(job.getId().flattenToString());
        job.cancel();
    }
}
