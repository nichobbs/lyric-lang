package fx;

public interface Sink {
  void putInts(int[] a);

  void putLongs(long[] a);

  void putDoubles(double[] a);

  void putFloats(float[] a);

  void putBools(boolean[] a);

  void putChars(char[] a);

  String report();
}
