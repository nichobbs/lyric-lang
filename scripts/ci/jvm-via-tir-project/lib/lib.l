//! lib.l - the library package of the two-package fixture of `jvm-via-tir-project-e2e.sh` (docs/70 phase 4b, D990): a record,
//! a function that calls a helper the package keeps to itself, a function over the record, and a private generic named as one of the entry package's (D1153).
package XLib

import Std.Core

pub record Pt {
  x: Int
  y: Int
}

func bump(n: in Int): Int {
  n + 10
}

pub func plain(n: in Int): Int {
  bump(n) * 2
}

pub func origin(): Pt {
  Pt(x = 0, y = 0)
}

pub func sum(p: in Pt): Int {
  p.x + p.y
}

pub func choose[T](a: in T, b: in T, first: in Bool): T {
  if first {
    a
  } else {
    b
  }
}

func twice[T](a: in T, b: in T): T {
  b
}

pub func libTwice(n: in Int): Int {
  twice(n, n + 1)
}
