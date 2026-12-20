//! captured_inout_cell.l - a `var` a closure captures and a call passes to an erased `inout Self` parameter (the slot erases `Self` of an
//! interface method to `object&`) lowers from TIR: the cell holds an `object`, its address is the argument, and each read narrows it back
//! (docs/70 phase 4c part 25).
package CapturedInoutCellViaTirMsil

ref record Acc {
  var n: Int
}

interface Merger {
  func merge(self: in Self, other: inout Self, w: in () -> Unit): Int
  func put(self: in Self, other: inout Self): Unit
}

impl Merger for Acc {
  func merge(self: in Self, other: inout Self, w: in () -> Unit): Int {
    other.n = other.n + self.n
    w()
    other.n
  }

  func put(self: in Self, other: inout Self): Unit {
    other = self
  }
}

func closureWrites(): Int {
  val x = Acc(n = 5)
  var y = Acc(n = 7)
  val w = { -> y = Acc(n = 100) }
  val r = x.merge(y, w)
  r * 1000 + y.n
}

func calleeReplaces(): Int {
  val x = Acc(n = 5)
  var y = Acc(n = 7)
  val read: () -> Int = { -> y.n }
  x.put(y)
  read()
}

func setAcc(a: inout Acc, n: in Int): Unit {
  a = Acc(n = n)
}

func mixed(): Int {
  val x = Acc(n = 5)
  var y = Acc(n = 7)
  val read: () -> Int = { -> y.n }
  setAcc(y, 3)
  val afterTyped: Int = read()
  x.put(y)
  afterTyped * 100 + read()
}

func main(): Int {
  println(toString(closureWrites()))
  println(toString(calleeReplaces()))
  println(toString(mixed()))
  0
}
