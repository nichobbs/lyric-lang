package App

import Std.Collections

// `Self` nested in a type argument of an interface method: through an interface value `Self` is the interface, so the result is a mutable
// list of the interface in the slot and a list of the implementing type in the impl; no one type describes it on every target (D1488).
// Reported once, at the interface; the impl adds nothing.
interface Snapshot {
  func snapshot(): List[Self]
}

protected type Ledger {
  var n: Int = 0
}

impl Snapshot for Ledger {
  func snapshot(): List[Self] {
    val xs = newList()
    xs.add(self)
    xs
  }
}

func main(): Int {
  0
}
