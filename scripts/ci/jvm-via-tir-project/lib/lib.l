//! lib.l - the library package of the two-package fixture of `jvm-via-tir-project-e2e.sh` (docs/70 phase 4b, D990): a record,
//! a function that calls a helper the package keeps to itself, a function over the record, and a private generic named as one of the entry package's (D1153).
package XLib

import Std.Core
import Std.Encoding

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

pub func byteCount(b: in slice[Byte]): Int {
  b.length
}

/// A `slice[Byte]` a stdlib call returns, passed to an `in slice[Byte]` parameter of this package (#9049).
pub func encodedLength(s: in String): Int {
  byteCount(encodeUtf8(s))
}

func firstByte(): slice[Byte] {
  [1u8]
}

/// An empty slice literal as the value of a `catch` arm (#9049).
pub func recovered(): slice[Byte] {
  return try {
    firstByte()
  } catch Bug as _ {
    []
  }
}

/// A slice literal written directly inside `Ok(...)` (#9039).
pub func names(wide: in Bool): Result[slice[String], String] {
  val x = "p"
  val y = "q"
  if wide {
    Ok([x, y])
  } else {
    Ok([x])
  }
}

/// A method written without a `self` parameter: the clause an `impl` in another package inherits names the receiver first (#9043, #8983).
pub interface Sink {
  func put(n: in Int): Int
    requires: n > 0
}

/// The member type of the entry package's `wire`, a type of another package (#10482).
pub record Box {
  n: Int
}

pub func bonus(): Int {
  100
}

/// Named as the entry package's block, with a field of another type.
config Knobs {
  size: String = "big"
}

pub func libKnob(): String {
  Knobs.size
}
