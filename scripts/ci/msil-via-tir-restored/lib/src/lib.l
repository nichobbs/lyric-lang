package RestoredLib

pub record Box[T] {
  v: T

  func get(self: in Box[T]): T = v

  func replace(self: in Box[T], x: in T): Box[T] = Box(v = x)
}

pub func wrap[T](x: in T): Box[T] = Box(v = x)

pub func unwrap[T](b: in Box[T]): T = b.get()

pub interface Holder[T] {
  func get(self: in Self): T
  func twice(self: in Self, x: in T): T = x
}

pub func readIt(h: in Holder[Int]): Int = h.get()

pub record Tank[T] {
  label: T
  level: Int
  invariant: level >= 0
}

pub func newTank[T](label: in T, level: in Int): Tank[T] {
  Tank(label = label, level = level)
}

pub func levelOf[T](t: in Tank[T]): Int {
  t.level
}

func drain[T](t: in Tank[T], n: in Int): Tank[T] {
  t.copy(level = t.level - n)
}

pub func consume[T](t: in Tank[T], n: in Int): Tank[T] {
  drain(t, n)
}

pub record Out[M] {
  model: M
  n: Int
}

pub interface Sink {
  func send(self: in Self, s: in String): Unit
}

pub record Echo {
  prefix: String
}

impl Sink for Echo {
  func send(self: in Echo, s: in String): Unit = println(self.prefix + s)
}

pub func emitOut[M](o: in Out[M], sink: in Sink): Unit {
  if o.n > 0 {
    sink.send("n=" + toString(o.n))
  }
}

pub func runBoth[M](m: in M, sink: in Sink, f: in (M) -> Int): Int {
  val start = { s: Sink -> { -> val o: Out[M] = Out(model = m, n = f(m)); emitOut(o, s); f(m) } }
  val g = start(sink)
  g()
}
