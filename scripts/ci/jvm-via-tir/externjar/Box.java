package fx;

public class Box {
  private final int v;

  public Box(int v) {
    this.v = v;
  }

  public static Box of(int v) {
    return new Box(v);
  }

  public boolean isOk() {
    return v > 0;
  }

  public int value() {
    return v;
  }

  public int twice() {
    return v * 2;
  }
}
