//! iface_link.l - reading the linkage table of a function (docs/70 §9.5, D1552).
//!
//! A function's link key is its DefPath key, `Pkg::name(P1,P2)`: the parameter types as the producer wrote them
//! (D313).  A consumer holds the declaration as the interface or the contract metadata rebuilt it, whose type
//! spelling can differ from the producer's, so it finds the entry by the package, the name and the arity, and
//! finds overloads of one arity side by side (their owner and member name are the same).
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.String as Str

/// The number of parameters `key` (`Pkg::name(P1,P2)`) records for the function `name` of `pkg`, or -1 when
/// `key` is not the key of a function of that name.
pub func funcKeyArity(key: in String, pkg: in String, name: in String): Int {
  val head = pkg + "::" + name + "("
  if not Str.startsWith(key, head) {
    return -1
  }
  val rest = Str.substring(key, head.length)
  if rest.length == 0 or Str.substring(rest, rest.length - 1, 1) != ")" {
    return -1
  }
  val inner = Str.substring(rest, 0, rest.length - 1)
  if inner.length == 0 {
    return 0
  }
  var depth = 0
  var commas = 0
  var k = 0
  while k < inner.length {
    val c = Str.substring(inner, k, 1)
    if c == "(" or c == "[" or c == "{" {
      depth = depth + 1
    } else if c == ")" or c == "]" or c == "}" {
      depth = depth - 1
    } else if c == "," and depth == 0 {
      commas = commas + 1
    }
    k = k + 1
  }
  commas + 1
}

/// The function entries of `target`'s table for `pkg::name` with `arity` parameters, in key order.  Empty when the interface records none.
pub func lookupFuncLinks(i: in Iface, target: in String, pkg: in String, name: in String, arity: in Int): List[IfLink] {
  val found: List[IfLink] = newList()
  for t in i.linkage {
    if t.target == target {
      for e in t.entries {
        if ifLinkKindCode(e.kind) == ifLinkKindCode(IfLkFunc) and funcKeyArity(e.key, pkg, name) == arity {
          found.add(e)
        }
      }
    }
  }
  found
}

/// Whether `i` records a linkage table for `target`: a producer wrote it, so a function missing from it is an
/// error and never a name to reconstruct.
pub func hasLinkTable(i: in Iface, target: in String): Bool {
  for t in i.linkage {
    if t.target == target {
      return true
    }
  }
  false
}
