package ahl;

/** Holds and ends processes as it is told on its standard input: hold NUMBER, runs, kill, close */
final class PidTest {
    public static void main(String[] a) throws java.io.IOException {
        System.load(a[0]);
        java.io.BufferedReader in = new java.io.BufferedReader(new java.io.InputStreamReader(System.in));
        Pid p = null;
        for (String l; (l = in.readLine()) != null; ) {
            String[] w = l.split(" ");
            String said = "done";
            switch (w[0]) {
                case "hold": p = Pid.of(Integer.parseInt(w[1])); said = p != null ? "held" : "none"; break;
                case "runs": said = p.runs() ? "runs" : "ended"; break;
                case "kill": p.kill(); break;
                default: p.close();
            }
            System.out.println(said);
        }
    }
}
