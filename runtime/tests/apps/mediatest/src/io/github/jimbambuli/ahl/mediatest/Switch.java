package io.github.jimbambuli.ahl.mediatest;

import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.media.Image;
import android.media.ImageReader;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.SystemClock;
import android.view.Surface;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.PrintStream;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.zip.CRC32;

/**
 * One decoder fed several clips in a row (smoke "mediaswitch"), whose picture size, colour description or bit depth differ. DIR/runs has a line "NAME DECODER|TYPE OUTPUT HOW CLIP..." per run;
 * OUTPUT: buffers, p010, reader (ImageReader), reader10, opaque (ImageReader without access) or view (the SurfaceView). HOW: csd (the clip's codec specific data as a buffer of its own), inband (before its first
 * picture), flush (each clip but the last only to its middle, then flush), eos (the end of the stream after each clip, then flush), stop (stop, configure and start again for each clip), late (as csd, six pictures
 * are held back before they are shown, as a player does).
 * DIR/out-NAME gets a line per picture: clip, its place in the clip's display order, size, CRC-32 of the samples of Y, Cb and Cr, colour standard, range and transfer, HDR metadata, the image's data space.
 */
class Switch {
    static final long CLIP_US = 10_000_000;
    final String dir;
    final Surface view;
    Switch(String dir, Surface view) { this.dir = dir; this.view = view; }

    static class Clip {
        MediaFormat format;
        byte[] csd = new byte[0];
        final List<byte[]> data = new ArrayList<>();
        final List<Long> pts = new ArrayList<>(), sorted = new ArrayList<>();
        Clip(String path) throws Exception {
            MediaExtractor x = new MediaExtractor(); x.setDataSource(path); x.selectTrack(0);
            format = x.getTrackFormat(0);
            ByteArrayOutputStream c = new ByteArrayOutputStream();
            for (int i = 0; format.containsKey("csd-" + i); i++) { ByteBuffer b = format.getByteBuffer("csd-" + i).duplicate(); byte[] d = new byte[b.remaining()]; b.get(d); c.write(d); }
            csd = c.toByteArray();
            ByteBuffer b = ByteBuffer.allocate(8 << 20);
            for (int n; (n = x.readSampleData(b, 0)) >= 0; x.advance()) { byte[] d = new byte[n]; b.position(0); b.get(d); b.clear(); data.add(d); pts.add(x.getSampleTime()); }
            x.release();
            sorted.addAll(pts); java.util.Collections.sort(sorted);
        }
    }

    void run() throws Exception {
        for (String line : Files.readAllLines(new File(dir + "runs").toPath())) {
            String[] w = line.trim().split(" +");
            if (w.length < 5) continue;
            long t = SystemClock.elapsedRealtime();
            String name = w[1].contains("/") ? Main.firstDecoder(w[1]) : w[1], r;
            try { r = one(w[0], name, w[2], w[3], java.util.Arrays.copyOfRange(w, 4, w.length)); } catch (Throwable e) { r = "error " + e; e.printStackTrace(); }
            Main.log("switch " + w[0] + " " + name + " " + r + " in " + (SystemClock.elapsedRealtime() - t) + " ms");
        }
    }

    ImageReader reader;
    PrintStream out;
    MediaCodec c;
    List<Clip> clips;
    int pictures;
    final java.util.ArrayDeque<Object[]> held = new java.util.ArrayDeque<>();
    int hold;   // pictures held back
    boolean surface, ended;   // surface: the output goes to one

    String one(String run, String name, String output, String how, String[] files) throws Exception {
        clips = new ArrayList<>(); pictures = 0;
        for (String f : files) clips.add(new Clip(dir + f));
        reader = output.startsWith("reader") ? ImageReader.newInstance(640, 480, output.equals("reader10") ? ImageFormat.YCBCR_P010 : ImageFormat.YUV_420_888, 4)
                : output.equals("opaque") ? ImageReader.newInstance(640, 480, ImageFormat.PRIVATE, 4) : null;
        Surface to = output.equals("view") ? view : reader != null ? reader.getSurface() : null;
        surface = to != null; held.clear(); hold = how.equals("late") ? 6 : 0;
        out = new PrintStream(dir + "out-" + run + ".part");
        c = MediaCodec.createByCodecName(name);
        String res = "ok";
        try {
            for (int k = 0; k < clips.size(); k++) {
                Clip clip = clips.get(k);
                if (k == 0 || how.equals("stop")) {
                    MediaFormat f = new MediaFormat(clip.format);
                    for (String key : new String[] {"color-standard", "color-range", "color-transfer", "hdr-static-info"}) f.removeKey(key);   // the streams say them
                    if (to == null) f.setInteger(MediaFormat.KEY_COLOR_FORMAT, output.equals("p010") ? MediaCodecInfo.CodecCapabilities.COLOR_FormatYUVP010 : MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible);
                    c.configure(f, to, null, 0); c.start();
                } else if (!how.equals("inband") && clip.csd.length > 0) feed(clip.csd, 0, MediaCodec.BUFFER_FLAG_CODEC_CONFIG);
                int n = how.equals("flush") && k + 1 < clips.size() ? clip.data.size() / 2 : clip.data.size();
                for (int i = 0; i < n; i++) {
                    byte[] d = clip.data.get(i);
                    if (i == 0 && k > 0 && how.equals("inband") && clip.csd.length > 0) {
                        byte[] both = java.util.Arrays.copyOf(clip.csd, clip.csd.length + d.length);
                        System.arraycopy(d, 0, both, clip.csd.length, d.length); d = both;
                    }
                    feed(d, k * CLIP_US + clip.pts.get(i), 0);
                }
                boolean last = k + 1 == clips.size();
                if (last || how.equals("eos") || how.equals("stop")) {
                    ended = false; feed(new byte[0], k * CLIP_US, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                    for (long end = SystemClock.elapsedRealtime() + 10000; !ended; ) { if (SystemClock.elapsedRealtime() > end) throw new Exception("no end of the stream"); drain(10000); }
                }
                if (!last && (how.equals("flush") || how.equals("eos"))) c.flush();
                if (!last && how.equals("stop")) c.stop();
                if (output.equals("view")) hold(run + "-" + k);
            }
        } catch (MediaCodec.CodecException e) { res = "codec error " + e.getDiagnosticInfo(); }
        out.close(); new File(dir + "out-" + run + ".part").renameTo(new File(dir + "out-" + run));
        c.release(); if (reader != null) reader.close();
        return res + " pictures " + pictures;
    }
    void hold(String what) {
        File done = new File(dir + "done-" + what);
        SystemClock.sleep(200); Main.log("switch holding " + what);
        for (long end = SystemClock.elapsedRealtime() + 20000; !done.exists() && SystemClock.elapsedRealtime() < end; ) SystemClock.sleep(50);
    }
    void feed(byte[] d, long pts, int flags) throws Exception {
        for (long end = SystemClock.elapsedRealtime() + 10000; ; ) {
            int i = c.dequeueInputBuffer(2000);
            if (i >= 0) {
                ByteBuffer b = c.getInputBuffer(i);
                if (b.capacity() < d.length) throw new Exception("a picture of " + d.length + " bytes, the input buffer has " + b.capacity());
                b.put(d); c.queueInputBuffer(i, 0, d.length, pts, flags);
                break;
            }
            if (SystemClock.elapsedRealtime() > end) throw new Exception("no input buffer");
            drain(2000);
        }
        drain(0);
    }
    void drain(long us) throws Exception {
        MediaCodec.BufferInfo bi = new MediaCodec.BufferInfo();
        for (int o; (o = c.dequeueOutputBuffer(bi, us)) != MediaCodec.INFO_TRY_AGAIN_LATER; ) {
            if (o < 0) continue;
            boolean eos = (bi.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
            if (!eos || bi.size > 0) { MediaCodec.BufferInfo b = new MediaCodec.BufferInfo(); b.set(bi.offset, bi.size, bi.presentationTimeUs, bi.flags); held.add(new Object[] {o, b}); }
            else c.releaseOutputBuffer(o, false);
            while (held.size() > (eos ? 0 : hold)) { Object[] p = held.remove(); picture((Integer) p[0], (MediaCodec.BufferInfo) p[1]); }
            if (eos) { ended = true; return; }
        }
    }
    void picture(int o, MediaCodec.BufferInfo bi)throws Exception {
        pictures++;
        int k = (int) (bi.presentationTimeUs / CLIP_US);
        MediaFormat f = c.getOutputFormat(o);
        ByteBuffer h = f.getByteBuffer("hdr-static-info");
        String hdr = "-";
        if (h != null) { hdr = hex(h.duplicate()); if (hdr.matches("0*")) hdr = "-"; }
        Image im = null; int space = 0;
        if (!surface) im = c.getOutputImage(o);
        else {
            c.releaseOutputBuffer(o, true);
            for (long end = SystemClock.elapsedRealtime() + 3000; reader != null && (im = reader.acquireNextImage()) == null; SystemClock.sleep(1)) if (SystemClock.elapsedRealtime() > end) throw new Exception("no image");
            if (im != null) space = im.getDataSpace();
        }
        String size = im != null ? im.getCropRect().width() + "x" + im.getCropRect().height() : "-";
        String crc = im != null && im.getFormat() != ImageFormat.PRIVATE ? crc(im) : "-";
        if (surface) { if (im != null) im.close(); else SystemClock.sleep(10); } else c.releaseOutputBuffer(o, false);
        int[] v = new int[3]; String[] keys = {"color-standard", "color-range", "color-transfer"};
        for (int i = 0; i < 3; i++) v[i] = f.containsKey(keys[i]) ? f.getInteger(keys[i]) : -1;
        int fw = f.containsKey("crop-right") ? f.getInteger("crop-right") + 1 - f.getInteger("crop-left") : f.getInteger("width"), fh = f.containsKey("crop-bottom") ? f.getInteger("crop-bottom") + 1 - f.getInteger("crop-top") : f.getInteger("height");
        out.println(k + " " + clips.get(k).sorted.indexOf(bi.presentationTimeUs - k * CLIP_US) + " " + size + " " + crc + " " + f.getInteger("width") + "x" + f.getInteger("height") + " " + fw + "x" + fh
                + " " + v[0] + "," + v[1] + "," + v[2] + " " + hdr + " 0x" + Integer.toHexString(space));
    }
    static String hex(ByteBuffer b) { StringBuilder s = new StringBuilder(); while (b.hasRemaining()) s.append(String.format("%02x", b.get())); return s.toString(); }

    /** The visible samples as ffmpeg's yuv420p, or yuv420p10le of a P010 image; without the last chroma column or row of an odd size, which an Image leaves out. */
    static String crc(Image im) {
        boolean ten = im.getFormat() == ImageFormat.YCBCR_P010;
        Rect r = im.getCropRect(); String all = "";
        for (int p = 0; p < 3; p++) {
            CRC32 z = new CRC32();
            Image.Plane pl = im.getPlanes()[p]; ByteBuffer b = pl.getBuffer();
            int s = p == 0 ? 1 : 2, w = r.width() / s, h = r.height() / s, step = pl.getPixelStride(), row = pl.getRowStride(), n = ten ? 2 : 1;
            byte[] in = new byte[(w - 1) * step + n], o = new byte[w * n];
            for (int y = 0; y < h; y++) {
                b.position((y + r.top / s) * row + r.left / s * step); b.get(in);
                for (int x = 0; x < w; x++) {
                    if (!ten) { o[x] = in[x * step]; continue; }
                    int v = ((in[x * step] & 255) | (in[x * step + 1] & 255) << 8) >> 6;
                    o[2 * x] = (byte) v; o[2 * x + 1] = (byte) (v >> 8);
                }
                z.update(o);
            }
            all += String.format(p == 0 ? "%08x" : ",%08x", z.getValue());
        }
        return all;
    }
}
