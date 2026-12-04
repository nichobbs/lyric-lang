//! lib.l - the library package of the two-package fixture of `msil-via-tir-project-e2e.sh` (docs/70 phase 4c, D975): a record,
//! generic functions the entry package calls at its own and the library's types, an instance that calls an instance and a
//! generic that calls a helper the package keeps to itself.
package MLib

import Std.Core

pub record Pt {
  x: Int
  y: Int
}

func bump(n: in Int): Int {
  n + 10
}

pub func ident[T](v: in T): T {
  v
}

pub func twiceId[T](v: in T): T {
  ident(ident(v))
}

pub func firstOr[T](flag: in Bool, a: in T, b: in T): T {
  if flag {
    a
  } else {
    b
  }
}

pub func shifted[T](v: in T, n: in Int): Int {
  bump(n)
}

pub func sum(p: in Pt): Int {
  p.x + p.y
}
