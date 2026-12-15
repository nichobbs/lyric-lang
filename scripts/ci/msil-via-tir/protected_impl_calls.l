//! protected_impl_calls.l - a call of the member of an `impl` block whose target is a protected type, on the concrete type and through the
//! interface (docs/70 phase 4c part 25, D1440): the member is a locked entry of the type, so the caller lowers from TIR.
package ProtectedImplCallsViaTirMsil

interface Counter {
  func bump(by: in Int): Int
  func current(): Int
}

protected type Tally {
  var n: Int = 0
}

impl Counter for Tally {
  func bump(by: in Int): Int {
    n = n + by
    n
  }

  func current(): Int {
    self.n
  }
}

func viaIface(c: in Counter): Int {
  c.bump(2) + c.bump(3)
}

func main(): Int {
  val t = Tally()
  println(toString(t.bump(5)))
  println(toString(viaIface(t)))
  println(toString(t.current()))
  0
}
