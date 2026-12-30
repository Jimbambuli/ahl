package io.github.jimbambuli.ahl.nettest;

import android.app.Activity;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.net.Network;
import android.os.Bundle;
import java.io.IOException;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.MulticastSocket;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;

/** What an app reaches (smoke part ownnet): the steps in the extra "do", separated by blanks, one after another; each says "NET step: what came of it".
 *  A later intent goes on in the same process, with the connection and the server it has. */
public class Main extends Activity {
    private static final ExecutorService ONE = Executors.newSingleThreadExecutor();
    private static Socket kept;
    private static boolean watches;

    @Override protected void onCreate(Bundle state) { super.onCreate(state); todo(getIntent()); }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); todo(i); }

    private void todo(Intent i) {
        String steps = i.getStringExtra("do"), id = i.getStringExtra("id");
        if (steps == null) return;
        watch();
        ONE.execute(() -> {
            for (String s : steps.split(" ")) {
                String r;
                try { r = step(s.split("/")); } catch (Exception e) { r = said(e); }
                log(s + ": " + r);
            }
            log("done " + id);
        });
    }

    private static void log(String s) { System.err.println("NET " + s); }
    private static String said(Throwable e) {
        while (e.getCause() != null) e = e.getCause();
        return e instanceof android.system.ErrnoException ? android.system.OsConstants.errnoName(((android.system.ErrnoException) e).errno) : e.getClass().getSimpleName() + " " + e.getMessage();
    }

    private static Socket connected(String host, String port) throws IOException {
        Socket s = new Socket();
        s.connect(new InetSocketAddress(host, Integer.parseInt(port)), 5000);
        s.setSoTimeout(5000);
        return s;
    }
    private static String line(Socket s) throws IOException { return new java.io.BufferedReader(new java.io.InputStreamReader(s.getInputStream())).readLine(); }

    private static String step(String[] a) throws Exception {
        switch (a[0]) {
            case "tcp":   // HOST/PORT: what the service calls itself and us
                try (Socket s = connected(a[1], a[2])) { return "reached " + line(s); }
            case "udp":   // HOST/PORT
                try (DatagramSocket s = new DatagramSocket()) {
                    s.setSoTimeout(1500);
                    s.send(new DatagramPacket(new byte[] {'x'}, 1, InetAddress.getByName(a[1]), Integer.parseInt(a[2])));
                    DatagramPacket p = new DatagramPacket(new byte[100], 100);
                    s.receive(p);
                    return "reached " + new String(p.getData(), 0, p.getLength());
                }
            case "abstract":
                try (LocalSocket s = new LocalSocket()) { s.connect(new LocalSocketAddress(a[1])); return "reached"; }
            case "group": {   // GROUP/PORT: a question to a group, the answer comes to it
                try (MulticastSocket s = new MulticastSocket(Integer.parseInt(a[2]))) {
                    InetAddress g = InetAddress.getByName(a[1]);
                    s.joinGroup(g);
                    s.setSoTimeout(3000);
                    s.send(new DatagramPacket(new byte[] {'?'}, 1, g, Integer.parseInt(a[2])));
                    for (byte[] b = new byte[100]; ; ) {
                        DatagramPacket p = new DatagramPacket(b, 100);
                        s.receive(p);
                        if (b[0] == '!') return "reached " + p.getAddress().getHostAddress();
                    }
                }
            }
            case "keep": kept = connected(a[1], a[2]); return "reached " + line(kept);
            case "kept":
                try { kept.getOutputStream().write("again\n".getBytes()); return "answers " + line(kept); } catch (IOException e) { return "over: " + said(e); }
            case "listen": {   // PORT: a server of the app at all addresses
                ServerSocket l = new ServerSocket(Integer.parseInt(a[1]));
                new Thread(() -> { while (true) try (Socket s = l.accept()) { s.getOutputStream().write("the app\n".getBytes()); } catch (IOException e) { return; } }).start();
                return "listens";
            }
            case "many": {   // HOST/PORT/COUNT at once
                AtomicInteger well = new AtomicInteger();
                Thread[] all = new Thread[Integer.parseInt(a[3])];
                for (int i = 0; i < all.length; i++) (all[i] = new Thread(() -> { try (Socket s = connected(a[1], a[2])) { if (line(s) != null) well.incrementAndGet(); } catch (IOException e) { log(said(e)); } })).start();
                for (Thread t : all) t.join();
                return well + " of " + all.length;
            }
            case "times": {   // HOST/PORT/COUNT one after another
                long t = System.nanoTime();
                int n = Integer.parseInt(a[3]);
                for (int i = 0; i < n; i++) connected(a[1], a[2]).close();
                return (System.nanoTime() - t) / n / 1000 + " us each";
            }
            case "load": case "send": {   // HOST/PORT/SECONDS
                try (Socket s = connected(a[1], a[2])) {
                    byte[] b = new byte[1 << 18];
                    long bytes = 0, t = System.nanoTime(), end = t + Long.parseLong(a[3]) * 1_000_000_000L;
                    while (System.nanoTime() < end) {
                        int n = b.length;
                        if (a[0].equals("load")) n = s.getInputStream().read(b); else s.getOutputStream().write(b);
                        if (n < 0) break;
                        bytes += n;
                    }
                    return bytes * 8000 / (System.nanoTime() - t) + " Mbit/s";
                }
            }
            case "name": return InetAddress.getByName(a[1]).getHostAddress();
            case "interfaces": {
                StringBuilder r = new StringBuilder();
                for (NetworkInterface n : java.util.Collections.list(NetworkInterface.getNetworkInterfaces()))
                    for (InetAddress i : java.util.Collections.list(n.getInetAddresses())) if (i instanceof java.net.Inet4Address) r.append(n.getName()).append(' ').append(i.getHostAddress()).append(' ');
                return r.toString().trim();
            }
            case "sleep": Thread.sleep(Long.parseLong(a[1])); return "slept";
            default: return "no such step";
        }
    }

    /** The default network, as the app hears of it */
    private void watch() {
        if (watches) return;
        watches = true;
        getApplicationContext().getSystemService(ConnectivityManager.class).registerDefaultNetworkCallback(new ConnectivityManager.NetworkCallback() {
            @Override public void onLinkPropertiesChanged(Network n, LinkProperties p) { log("default network " + p.getInterfaceName()); }
            @Override public void onLost(Network n) { log("default network lost"); }
        });
    }
}
