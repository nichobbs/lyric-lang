package CarryLib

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
