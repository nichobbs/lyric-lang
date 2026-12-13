package ProtectedMembers

protected type Counter {
  var n: Int = 0
  invariant: n >= 0
  entry add(k: in Int): Unit {
    n = n + k
  }
  entry sub(k: in Int): Int {
    if k > n {
      return -1
    }
    n = n - k
    return n
  }
  entry boom(): Unit {
    if n >= 0 {
      panic("boom")
    }
  }
  func get(): Int = n
}

protected type Slot {
  var v: Int = 0
  var full: Bool = false
  entry put(x: in Int): Unit
    when: not full
  {
    v = x
    full = true
  }
  entry take(): Int
    when: full
  {
    full = false
    return v
  }
  func isFull(): Bool = full
  entry peek(): Int
    requires: full
    when: full
  {
    return v
  }
}

protected type Cell[T] {
  var item: T
  entry set(x: in T): Unit {
    item = x
  }
  func get(): T = item
}

func main(): Int {
  val c = Counter()
  c.add(5)
  println(c.sub(2))
  println(c.sub(9))
  println(c.get())
  try {
    c.boom()
  } catch e {
    println("caught")
  }
  c.add(1)
  println(c.get())
  val s = Slot()
  s.put(7)
  println(s.isFull())
  println(s.peek())
  println(s.take())
  println(s.isFull())
  val cell = Cell(item = "a")
  cell.set("b")
  println(cell.get())
  // `requires:` is checked before the barrier is waited on (docs/08 section 8.2): this call fails at once, where waiting first would
  // block for ever on an empty slot.
  println(s.peek())
  0
}
