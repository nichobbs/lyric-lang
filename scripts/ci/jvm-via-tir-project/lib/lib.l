//! lib.l - the library package of the two-package fixture of `jvm-via-tir-project-e2e.sh` (docs/70 phase 4b, D990): generic
//! functions called from another package at a type that package declares, one that calls a helper the library keeps to
//! itself, and one whose instance calls an instance of another generic.
package XLib

import Std.Core

func bump(n: in Int): Int {
  n + 10
}

pub func pick[T](a: in T, b: in T, first: in Bool): T {
  if first {
    a
  } else {
    b
  }
}

pub func tag[T](x: in T): Int {
  bump(1)
}

pub func wrap[T](x: in T): Int {
  tag(x) + 1
}

pub func plain(n: in Int): Int {
  bump(n) * 2
}
