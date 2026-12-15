package fx;

public class Reader {
  public static String read(Src s) {
    int[] i = s.ints();
    long[] l = s.longs();
    double[] d = s.doubles();
    float[] f = s.floats();
    boolean[] b = s.bools();
    char[] c = s.chars();
    return i.length + ":" + (i[0] + i[1]) + " " + l[1] + " " + d[0] + " " + f[1] + " " + b[0] + b[1] + " " + new String(c);
  }
}
