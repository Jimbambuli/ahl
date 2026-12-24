package io.github.jimbambuli.ahl.dev;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.nfc.NdefMessage;
import android.nfc.NdefRecord;
import android.nfc.NfcAdapter;
import android.nfc.Tag;
import android.nfc.tech.IsoDep;
import android.nfc.tech.MifareClassic;
import android.nfc.tech.MifareUltralight;
import android.nfc.tech.Ndef;
import android.nfc.tech.NdefFormatable;
import android.nfc.tech.NfcA;
import android.nfc.tech.NfcB;
import android.nfc.tech.NfcV;
import android.os.Parcelable;
import java.util.Arrays;

class Nfc implements Main.Cmd {
    final Activity a;
    Nfc(Activity a) { this.a = a; }
    static void log(String s) { Main.log("nfc " + s); }
    static Tag last; static Activity reader;

    public void run(String c) throws Exception {
        NfcAdapter n = NfcAdapter.getDefaultAdapter(a);
        switch (c) {
            case "state":
                log("feature " + a.getPackageManager().hasSystemFeature(PackageManager.FEATURE_NFC) + " adapter " + (n != null));
                if (n != null) Main.try_("nfc enabled", n::isEnabled);
                if (n != null) Main.try_("nfc secure", () -> n.isSecureNfcSupported() + " " + n.isSecureNfcEnabled());
                a.registerReceiver(new BroadcastReceiver() { @Override public void onReceive(Context x, Intent i) { log("state " + i.getIntExtra(NfcAdapter.EXTRA_ADAPTER_STATE, -1)); } }, new IntentFilter(NfcAdapter.ACTION_ADAPTER_STATE_CHANGED), Context.RECEIVER_NOT_EXPORTED);
                break;
            case "reader": ui(() -> n.enableReaderMode(a, t -> tag("reader", t), NfcAdapter.FLAG_READER_NFC_A, null)); break;
            case "readerall": reader = a; ui(() -> n.enableReaderMode(a, t -> { tag("reader", t); techs(t); try { run(Ndef.get(t) != null ? "write" : NdefFormatable.get(t) != null ? "format" : "again"); } catch (Exception e) { log("exception " + e); } log("techs done"); }, NfcAdapter.FLAG_READER_NFC_A | NfcAdapter.FLAG_READER_NFC_B | NfcAdapter.FLAG_READER_NFC_V | NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS, null)); break;
            case "readerf": reader = a; ui(() -> n.enableReaderMode(a, t -> tag("reader", t), NfcAdapter.FLAG_READER_NFC_F | NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK, null)); break;
            case "readeroff": ui(() -> n.disableReaderMode(reader)); break;
            case "fg": ui(() -> n.enableForegroundDispatch(a, PendingIntent.getActivity(a, 0, new Intent(a, Main.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_MUTABLE), null, null)); break;
            case "fgmime": ui(() -> {
                IntentFilter f = new IntentFilter(NfcAdapter.ACTION_NDEF_DISCOVERED); f.addDataType("text/plain");
                n.enableForegroundDispatch(a, PendingIntent.getActivity(a, 0, new Intent(a, Main.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_MUTABLE), new IntentFilter[] {f}, null);
            }); break;
            case "fgoff": ui(() -> n.disableForegroundDispatch(a)); break;
            case "again": Main.try_("nfc again", () -> { Ndef x = Ndef.get(last); if (x == null) return "no Ndef"; x.connect(); return x.getNdefMessage(); }); break;
            case "write": Main.try_("nfc write new", () -> { Ndef x = Ndef.get(last); x.connect(); try { x.writeNdefMessage(new NdefMessage(NdefRecord.createUri("ahldev://written"), NdefRecord.createTextRecord("en", "by Android"))); return ndef(x.getNdefMessage()); } finally { x.close(); } }); break;
            case "format": Main.try_("nfc format", () -> { NdefFormatable x = NdefFormatable.get(last); x.connect(); try { x.format(new NdefMessage(NdefRecord.createUri("ahldev://formatted"))); return "formatted"; } finally { x.close(); } }); break;
            case "enable": Main.try_("nfc enable", () -> NfcAdapter.class.getMethod("enable").invoke(n)); break;
            default: throw new IllegalArgumentException(c);
        }
    }
    interface R { void run() throws Exception; }
    void ui(R r) throws Exception {
        java.util.concurrent.CountDownLatch l = new java.util.concurrent.CountDownLatch(1);
        a.runOnUiThread(() -> { try { r.run(); log("ok"); } catch (Exception e) { log("exception " + e); } l.countDown(); });
        l.await();
    }
    static String hex(byte[] b) { StringBuilder s = new StringBuilder(); for (byte x : b) s.append(String.format("%02x", x)); return s.toString(); }
    static String ndef(NdefMessage m) {
        if (m == null) return "none";
        StringBuilder s = new StringBuilder();
        for (NdefRecord r : m.getRecords()) s.append(r.toUri() != null ? r.toUri() : r.toMimeType() + ":" + new String(r.getPayload())).append(' ');
        return s.toString().trim();
    }
    static void tag(String what, Tag t) {
        last = t;
        Ndef n = Ndef.get(t);
        log(what + " tag " + hex(t.getId()) + " " + Arrays.toString(t.getTechList()).replace("android.nfc.tech.", "") + " ndef " + (n == null ? "none" : ndef(n.getCachedNdefMessage())));
        if (n != null) {
            Main.try_("nfc " + what + " read", () -> { n.connect(); String s = ndef(n.getNdefMessage()); n.close(); return s; });
            Main.try_("nfc " + what + " write", () -> { n.connect(); try { n.writeNdefMessage(n.getCachedNdefMessage()); return "written"; } finally { n.close(); } });
        }
        IsoDep d = IsoDep.get(t);
        if (d != null) Main.try_("nfc " + what + " transceive", () -> { d.connect(); d.setTimeout(700); log("timeout " + d.getTimeout()); try { return hex(d.transceive(new byte[] {0, 0, 0, 0})); } finally { d.close(); } });
    }
    /** What each technology of the tag does. */
    static void techs(Tag t) {
        NfcA na = NfcA.get(t);
        if (na != null) log("nfca atqa " + hex(na.getAtqa()) + " sak " + na.getSak());
        NfcB nb = NfcB.get(t);
        if (nb != null) log("nfcb application " + hex(nb.getApplicationData()) + " protocol " + hex(nb.getProtocolInfo()));
        MifareUltralight u = MifareUltralight.get(t);
        if (u != null) Main.try_("nfc ultralight", () -> { u.connect(); try { u.writePage(38, new byte[] {1, 2, 3, 4}); return u.getType() + " " + hex(u.readPages(38)).substring(0, 8) + " version " + hex(u.transceive(new byte[] {0x60})); } finally { u.close(); } });
        MifareClassic m = MifareClassic.get(t);
        if (m != null) {
            Main.try_("nfc classic wrong key", () -> { m.connect(); try { return m.authenticateSectorWithKeyA(2, MifareClassic.KEY_DEFAULT); } finally { m.close(); } });
            Main.try_("nfc classic", () -> { m.connect(); try { boolean a = m.authenticateSectorWithKeyA(2, MifareClassic.KEY_NFC_FORUM); byte[] d = new byte[16]; d[0] = 0x55; m.writeBlock(8, d); return m.getSize() + " " + a + " " + hex(m.readBlock(8)); } finally { m.close(); } });
        }
        NfcV v = NfcV.get(t);
        if (v != null) Main.try_("nfc v", () -> { v.connect(); try { return hex(v.transceive(new byte[] {0x02, 0x20, 0x00})); } finally { v.close(); } });
        IsoDep d = IsoDep.get(t);
        if (d != null) {
            Main.try_("nfc isodep", () -> { d.connect(); try { return hex(d.transceive(new byte[] {(byte) 0x80, (byte) 0xEE, 0, 0, 2, 7, 8})) + " long " + d.transceive(new byte[] {(byte) 0x80, (byte) 0xEF, 0, 0, 0}).length + " max " + d.getMaxTransceiveLength() + " history " + (d.getHistoricalBytes() == null ? "none" : hex(d.getHistoricalBytes())); } finally { d.close(); } });
            Main.try_("nfc isodep reader's command", () -> { d.connect(); try { return hex(d.transceive(new byte[] {(byte) 0xFF, (byte) 0xCA, 0, 0, 0})); } finally { d.close(); } });
        }
    }
    static void intent(String what, Intent i) {
        Parcelable[] m = i.getParcelableArrayExtra(NfcAdapter.EXTRA_NDEF_MESSAGES);
        log(what + " " + i.getAction().replace("android.nfc.action.", "") + " " + i.getData() + " " + i.getType() + " messages " + (m == null ? 0 : m.length));
        Tag t = i.getParcelableExtra(NfcAdapter.EXTRA_TAG, Tag.class);
        new Thread(() -> tag(what, t)).start();
    }
}
