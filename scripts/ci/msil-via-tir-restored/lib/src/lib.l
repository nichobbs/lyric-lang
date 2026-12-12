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
