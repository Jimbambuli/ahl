package ahl;

/** The end of a process a zygote forked, whenever its report comes */
final class ForksTest {
    private static int bad;
    private static void is(String what, boolean holds) {
        System.out.println((holds ? "ok   " : "FAIL ") + what);
        if (!holds) bad = 1;
    }
    public static void main(String[] a) {
        byte[] report = {1, 2, 3};
        Forks f = new Forks();
        f.asks();
        is("a start whose process lives", f.add(5, 1005, 10101) == null && f.all().size() == 1);
        f.answered();
        int[] here = f.ended(5, report);
        is("its end: the pid here and the uid, once", here != null && here[0] == 1005 && here[1] == 10101 && f.ended(5, report) == null && f.all().isEmpty());

        f.asks();
        byte[] buffer = report.clone();
        is("an end before its start is known here: not known yet", f.ended(6, buffer) == null);
        buffer[0] = 9;   // (the next report's)
        is("... the start gets its report", java.util.Arrays.equals(f.add(6, 1006, 10102), report) && f.all().isEmpty());
        f.answered();

        f.asks(); f.asks();
        f.ended(7, report);
        f.answered();
        is("... also while two starts are under way and the other one is answered first", f.add(7, 1007, 10103) != null);
        f.answered();

        f.ended(8, report);   // a process nobody asked for, as the native WebView zygote
        f.asks();
        is("an end without a start under way is nobody's: the number's next process lives", f.add(8, 1008, 10104) == null);
        f.answered();
        f.asks(); f.ended(9, report); f.answered(); f.asks();
        is("... nor one that no start took", f.add(9, 1009, 10105) == null);
        f.answered();
        System.exit(bad);
    }
}
