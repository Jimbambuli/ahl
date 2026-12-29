package ahl;

import android.media.midi.MidiDeviceInfo;
import android.media.midi.MidiDeviceServer;
import android.media.midi.MidiDeviceStatus;
import android.media.midi.MidiManager;
import android.media.midi.MidiReceiver;
import android.os.Bundle;
import com.android.internal.midi.MidiEventScheduler;
import com.android.internal.midi.MidiFramer;
import java.io.DataInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** The desktop's MIDI devices for AOSP's MidiService, as UsbAlsaMidiDevice has a device's: the helper ahl_midi (rust/midi) finds them at the desktop's PipeWire, in a sandbox of its own. It runs while a process of an app that looked up the MIDI service lives. */
final class DesktopMidi extends android.app.IProcessObserver.Stub {
    private static final DesktopMidi I = new DesktopMidi();
    /** an app's lookup waits at most this long for the devices there now: apps ask for them once, at their start */
    private static final long LISTED_MS = 1500;
    /** MidiService's limit is 16 device servers of a uid */
    private static final int MAX_DEVICES = 15;
    /** of a system exclusive message in one piece (rust/midi: CYCLE_BYTES) */
    private static final int PIECE = 1024;

    private final Set<Integer> pids = new HashSet<>();
    private boolean observed;
    private Helper helper;
    private int failures;

    /** the service manager gives an app's process the MIDI service (Broker.Sm) */
    static void wanted(int pid) {
        CountDownLatch listed;
        synchronized (I) {
            if (!I.pids.add(pid) && I.helper == null) return;
            if (I.helper == null) {
                try {
                    if (!I.observed) android.app.ActivityManager.getService().registerProcessObserver(I);
                    I.observed = true;
                } catch (android.os.RemoteException e) { return; }
                I.start();
            }
            if (I.helper == null) return;
            listed = I.helper.listed;
        }
        try { if (!listed.await(LISTED_MS, TimeUnit.MILLISECONDS)) D.warn("midi: the desktop's devices are not known yet"); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    @Override public void onProcessDied(int pid, int uid) {
        Helper h;
        synchronized (this) {
            if (!pids.remove(pid) || !pids.isEmpty()) return;
            h = helper; helper = null; failures = 0;
        }
        if (h != null) { D.log("midi: no app uses MIDI any more"); h.end(); }
    }
    @Override public void onProcessStarted(int pid, int processUid, int packageUid, String packageName, String processName) { }
    @Override public void onForegroundActivitiesChanged(int pid, int uid, boolean foreground) { }
    @Override public void onForegroundServicesChanged(int pid, int uid, int serviceTypes) { }

    private synchronized void start() {
        java.io.File bin = new java.io.File(System.getenv("AHL_N"), "bin/ahl_midi");
        String ahl = System.getenv("AHL_N") + "/bin/ahl";
        String pipewire = System.getenv("AHL_PIPEWIRE");
        if (pids.isEmpty() || helper != null || pipewire == null || pipewire.isEmpty() || !bin.canExecute()) return;
        ProcessBuilder pb = new ProcessBuilder(ahl, "sandbox", "helper", "midi", "serve").redirectError(ProcessBuilder.Redirect.appendTo(D.logFile("midi")));
        pb.environment().remove("LD_PRELOAD");
        pb.environment().remove("LD_LIBRARY_PATH");
        try { helper = new Helper(pb.start()); }
        catch (IOException e) { D.warn("midi: no helper: " + e); }
    }

    /** the helper ended by itself, as with the desktop's sound server: another one a little later */
    private void ended(Helper h) {
        long delay;
        synchronized (this) {
            if (helper != h) return;
            helper = null;
            if (h.listed.getCount() == 0) failures = 0;
            delay = 1000L << Math.min(failures++, 6);
        }
        D.warn("midi: the helper ended, the next one in " + delay + " ms");
        com.android.internal.os.BackgroundThread.getHandler().postDelayed(this::start, delay);
    }

    private final class Helper extends Thread {
        final CountDownLatch listed = new CountDownLatch(1);
        private final Process process;
        private final OutputStream out;
        private final Map<Integer, Device> devices = new HashMap<>();
        private final MidiManager midi = SystemServices.ctx.getSystemService(MidiManager.class);

        Helper(Process p) {
            super("midi");
            process = p; out = p.getOutputStream();
            setDaemon(true); start();
        }

        void end() {
            try { out.close(); } catch (IOException e) { }
            process.destroy();
        }

        void send(char type, int port, int device, byte[] data, int offset, int n) throws IOException {
            byte[] m = new byte[16 + n];
            ByteBuffer.wrap(m).order(ByteOrder.LITTLE_ENDIAN).put((byte) type).put((byte) port).putShort((short) n).putInt(device);
            System.arraycopy(data, offset, m, 16, n);
            synchronized (out) { out.write(m); out.flush(); }
        }

        @Override public void run() {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
            byte[] head = new byte[16];
            try (DataInputStream in = new DataInputStream(process.getInputStream())) {
                for (;;) {
                    in.readFully(head);
                    ByteBuffer h = ByteBuffer.wrap(head).order(ByteOrder.LITTLE_ENDIAN);
                    char type = (char) h.get();
                    int port = h.get(), length = h.getShort() & 0xffff, id = h.getInt();
                    long time = h.getLong();
                    byte[] data = new byte[length];
                    in.readFully(data);
                    Device d = devices.get(id);
                    switch (type) {
                        case 'A': added(id, new String(data, java.nio.charset.StandardCharsets.UTF_8)); break;
                        case 'R': if (d != null) { devices.remove(id); d.close(); } break;
                        case 'L': listed.countDown(); break;
                        case 'D': if (d != null) d.fromDesktop(port, data, time); break;
                        default: throw new IOException("message " + (int) type);
                    }
                }
            } catch (IOException e) { D.log("midi: the helper's end: " + e); }
            for (Device d : devices.values()) d.close();
            devices.clear();
            process.destroy();
            ended(this);
            listed.countDown();
        }

        private void added(int id, String text) {
            String[] l = text.split("\n", -1);
            int inputs = Integer.parseInt(l[2]);
            String[] ins = Arrays.copyOfRange(l, 3, 3 + inputs), outs = Arrays.copyOfRange(l, 3 + inputs, l.length - 1);
            if (devices.size() >= MAX_DEVICES) { D.warn("midi: \"" + l[1] + "\" left out: the desktop has more than " + MAX_DEVICES + " devices"); return; }
            Device d = new Device(this, id, ins.length, outs.length);
            Bundle p = new Bundle();
            p.putString(MidiDeviceInfo.PROPERTY_NAME, l[1]);
            p.putString(MidiDeviceInfo.PROPERTY_PRODUCT, l[1]);
            d.server = midi.createDeviceServer(d.inputs, outs.length, ins, outs, p,
                    l[0].equals("USB") ? MidiDeviceInfo.TYPE_USB : MidiDeviceInfo.TYPE_VIRTUAL, MidiDeviceInfo.PROTOCOL_UNKNOWN, d);
            if (d.server == null) { D.warn("midi: MidiService does not take \"" + l[1] + "\""); return; }
            devices.put(id, d);
            D.log("midi: device " + id + " \"" + l[1] + "\" " + l[0] + ", " + inputs + " in, " + outs.length + " out");
        }
    }

    private static final class Device implements MidiDeviceServer.Callback {
        private static final class Message { int port; byte[] data; long time; }
        private final Helper helper;
        private final int id, outputs;
        final Input[] inputs;
        volatile MidiDeviceServer server;
        private Thread sender;
        private ArrayBlockingQueue<Message> queue;
        private boolean open;

        Device(Helper h, int id, int inputs, int outputs) {
            helper = h; this.id = id; this.outputs = outputs;
            this.inputs = new Input[inputs];
            for (int i = 0; i < inputs; i++) this.inputs[i] = new Input(this, i);
        }

        /** the desktop's device is open while an app has a port of it open */
        @Override public synchronized void onDeviceStatusChanged(MidiDeviceServer s, MidiDeviceStatus status) {
            boolean ports = false;
            for (int i = 0; i < inputs.length; i++) ports |= status.isInputPortOpen(i);
            for (int i = 0; i < outputs; i++) ports |= status.getOutputPortOpenCount(i) > 0;
            if (ports != open) set(ports);
        }
        @Override public void onClose() { }

        private void set(boolean on) {
            open = on;
            try { helper.send(on ? 'O' : 'C', 0, id, new byte[0], 0, 0); } catch (IOException e) { }
            for (Input i : inputs) i.set(on);
            if (on && outputs > 0) {
                ArrayBlockingQueue<Message> q = queue = new ArrayBlockingQueue<>(1024);
                sender = new Thread(() -> toApps(q), "midi " + id + " out");
                sender.start();
            } else if (sender != null) { sender.interrupt(); sender = null; queue = null; }
        }

        synchronized void fromDesktop(int port, byte[] data, long time) {
            if (queue == null || port >= outputs) return;
            Message m = new Message();
            m.port = port; m.data = data; m.time = time;
            if (!queue.offer(m)) D.warn("midi: device " + id + ": an app does not take its messages");
        }

        /** on a thread of its own: an app that does not read a virtual device's port holds up its sender */
        private void toApps(ArrayBlockingQueue<Message> q) {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
            MidiReceiver[] r = server.getOutputPortReceivers();
            try { for (Message m; ; ) { m = q.take(); r[m.port].send(m.data, 0, m.data.length, m.time); } }
            catch (InterruptedException | IOException e) { }
        }

        void close() {
            try { server.close(); } catch (IOException e) { }
            synchronized (this) { if (open) set(false); }
            D.log("midi: device " + id + " went");
        }
    }

    /** Android's input port of a device: messages at their time (AOSP's scheduler), one by one (AOSP's framer) to the desktop */
    private static final class Input extends MidiReceiver {
        private final Device device;
        private final int port;
        private volatile MidiEventScheduler scheduler;
        private final byte[] exclusive = new byte[PIECE];
        private int held;

        Input(Device d, int port) { device = d; this.port = port; }

        @Override public void onSend(byte[] b, int offset, int n, long time) throws IOException {
            MidiEventScheduler s = scheduler;
            if (s != null) s.getReceiver().send(b, offset, n, time);
        }
        @Override public void onFlush() throws IOException {
            MidiEventScheduler s = scheduler;
            if (s != null) s.getReceiver().flush();
        }

        void set(boolean on) {
            MidiEventScheduler s = scheduler;
            if (s != null) s.close();
            scheduler = s = on ? new MidiEventScheduler() : null;
            if (s != null) { MidiEventScheduler now = s; new Thread(() -> toDesktop(now), "midi " + device.id + " in " + port).start(); }
        }

        private void toDesktop(MidiEventScheduler s) {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
            held = 0;
            MidiFramer framer = new MidiFramer(new MidiReceiver() {
                @Override public void onSend(byte[] b, int offset, int n, long time) throws IOException { message(b, offset, n); }
            });
            for (;;) try {
                MidiEventScheduler.MidiEvent e = (MidiEventScheduler.MidiEvent) s.waitNextEvent();
                if (e == null) return;
                framer.send(e.data, 0, e.count, e.getTimestamp());
                s.addEventToPool(e);
            } catch (InterruptedException e) {
            } catch (IOException e) { return; }   // the helper went, and the device with it
        }

        /** a system exclusive message is put together again; a longer one goes in pieces, each after the first with F7 before it */
        private void message(byte[] b, int offset, int n) throws IOException {
            int first = b[offset] & 0xff;
            if (first >= 0x80 && first != 0xf0 && first != 0xf7) { device.helper.send('D', port, device.id, b, offset, n); return; }
            if (first == 0xf0) held = 0;
            for (int i = offset; i < offset + n; i++) {
                if (held == PIECE) {
                    device.helper.send('D', port, device.id, exclusive, 0, held);
                    exclusive[0] = (byte) 0xf7; held = 1;
                }
                exclusive[held++] = b[i];
            }
            if ((b[offset + n - 1] & 0xff) == 0xf7) { device.helper.send('D', port, device.id, exclusive, 0, held); held = 0; }
        }
    }
}
