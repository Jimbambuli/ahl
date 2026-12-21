package io.github.jimbambuli.ahl.localetest;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.icu.number.NumberFormatter;
import android.icu.number.Precision;
import android.icu.util.Calendar;
import android.icu.util.LocaleData;
import android.icu.util.MeasureUnit;
import android.icu.util.ULocale;
import android.os.Bundle;
import android.text.format.DateFormat;
import android.util.Log;
import android.widget.TextView;

import java.text.NumberFormat;
import java.util.Locale;

/** What an app sees of the system's language and region formats (public SDK only): lines "LOCALE name value" in the log, again
 *  after each ACTION_LOCALE_CHANGED (the line "LOCALE changed"). */
public class Main extends Activity {
    static void out(String s) { Log.i("localetest", "LOCALE " + s); }

    static void report(Context c) {
        Locale l = c.getResources().getConfiguration().getLocales().get(0);
        out("tag " + l.toLanguageTag());
        out("default " + Locale.getDefault().toLanguageTag());
        out("hour24 " + DateFormat.is24HourFormat(c));
        out("number " + NumberFormat.getInstance(l).format(1234567.891));
        out("firstday " + Calendar.getInstance(ULocale.forLocale(l)).getFirstDayOfWeek());
        LocaleData.MeasurementSystem ms = LocaleData.getMeasurementSystem(ULocale.forLocale(l));
        out("system " + (ms == LocaleData.MeasurementSystem.SI ? "SI" : ms == LocaleData.MeasurementSystem.US ? "US" : "UK"));
        // the temperature as the locale's preference writes it (usage "weather", ICU's unit preferences)
        out("temperature " + NumberFormatter.with().unit(MeasureUnit.CELSIUS).usage("weather").precision(Precision.integer())
                .locale(l).format(20).toString());
        out("time " + DateFormat.getTimeFormat(c).format(new java.util.Date(0L + 13 * 3600000L + 5 * 60000L - java.util.TimeZone.getDefault().getOffset(0))));
        out("date " + DateFormat.getMediumDateFormat(c).format(new java.util.Date(1798675200000L)));
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setContentView(new TextView(this));
        registerReceiver(new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) { out("changed"); report(c); }
        }, new IntentFilter(Intent.ACTION_LOCALE_CHANGED), Context.RECEIVER_EXPORTED);
        report(this);
        out("done");
    }
}
