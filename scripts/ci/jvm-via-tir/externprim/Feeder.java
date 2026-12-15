package fx;

public class Feeder {
  public static void feed(Sink s) {
    s.putInts(new int[] {1, 2, 3});
    s.putLongs(new long[] {10L, 20L});
    s.putDoubles(new double[] {0.5, 1.5});
    s.putFloats(new float[] {0.25f, 0.75f});
    s.putBools(new boolean[] {true, false, true});
    s.putChars(new char[] {'a', 'b'});
  }
}
