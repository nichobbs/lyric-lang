//! iface_link.l - reading the linkage table of a function (docs/70 §9.5, D1552).
//!
//! A function's link key is its DefPath key, `Pkg::name(P1,P2)`: the parameter types as the producer wrote them
//! (D313).  A consumer holds the declaration as the interface rebuilt it, whose type
//! spelling can differ from the producer's, so it finds the entry by the package, the name and the arity, and
//! finds overloads of one arity side by side (their owner and member name are the same).
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Parse as Parse
import Lyric.Symbols

/// The number of parameters `key` (`Pkg::name(P1,P2)`) records for the function `name` of `pkg`, or -1 when
/// `key` is not the key of a function of that name.
pub func funcKeyArity(key: in String, pkg: in String, name: in String): Int {
  val slash = pkg + "::" + name + "/"
  if Str.startsWith(key, slash) {
    // A function the backend emitted that the interface declares no top-level function for (a lifted method or a companion function of
    // a distinct type): its key ends in the arity.
    return match Parse.parseOptInt(Str.substring(key, slash.length)) { case Some(n) -> n; case None -> -1 }
  }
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

/// The names of the functions a backend emits that the interface declares no top-level function for, and that another package
/// may call: the public lifted methods (`Box.triple`), the hidden position entries of woven ones, the companion functions of a public distinct or range type
/// (`Cid.tryFrom`).  A private function is none of these, so its name never reaches the table.
pub record ExtraEmittedNames {
  exact: Map[String, Bool]
  prefixes: List[String]
}

pub func extraEmittedNames(i: in Iface): ExtraEmittedNames {
  val exact: Map[String, Bool] = newMap()
  val prefixes: List[String] = newList()
  for d in i.decls {
    // A dot-named function's position-taking entry is a hidden export that consumers call (`T.__lyric_at_m`).
    if ifVisCode(d.vis) == ifVisCode(IfHidden) and ifKindCode(d.kind) == ifKindCode(IfKMethod) and d.path.segments.count == 2 and isDottedSegment(d.path.segments[1]) {
      exact.add(segmentName(d.path.segments[0]) + "." + segmentName(d.path.segments[1]), true)
    }
    if ifVisCode(d.vis) == ifVisCode(IfPublic) {
      if ifKindCode(d.kind) == ifKindCode(IfKMethod) and d.path.segments.count == 2 {
        exact.add(segmentName(d.path.segments[0]) + "." + segmentName(d.path.segments[1]), true)
      }
      if ifKindCode(d.kind) == ifKindCode(IfKDistinct) and d.path.segments.count == 1 {
        prefixes.add(segmentName(d.path.segments[0]) + ".")
      }
    }
  }
  ExtraEmittedNames(exact = exact, prefixes = prefixes)
}

/// Whether the emitted function `name` is one `extra` allows a table entry for.
pub func isExtraEmittedName(extra: in ExtraEmittedNames, name: in String): Bool {
  if extra.exact.containsKey(name) {
    return true
  }
  for p in extra.prefixes {
    if Str.startsWith(name, p) {
      return true
    }
  }
  false
}

/// The code of a linkage writer that cannot read back the interface it was handed, or cannot write the table into it (D1550).
pub val linkageDecodeFailureCode: String = "I0010"

/// The code of a linkage writer that finds more declared overloads of one name and arity than it emitted methods (D1550).
pub val linkageOverloadCode: String = "I0011"

/// A fault a linkage writer found while recording a backend's table: the diagnostic code and its message.  The writer
/// reports it instead of returning an interface that quietly lacks entries.
pub record LinkageProblem {
  code: String
  message: String
}

/// An interface with a backend's linkage table recorded, and what the writer could not record.
pub record LinkedInterface {
  bytes: slice[Byte]
  problems: List[LinkageProblem]
}

/// The interface of `pkg` could not be read back or rewritten by the `target` linkage writer for the reason `why`.
pub func linkageDecodeProblem(pkg: in String, target: in String, why: in String): LinkageProblem {
  LinkageProblem(
    code = linkageDecodeFailureCode,
    message = "the " + target + " linkage of package '" + pkg + "' cannot be recorded: " + why
  )
}

/// The interface of `pkg` declares an overload number `ordinal` (from 1) of `name` with `arity` parameters, and the `target`
/// backend emitted only `emitted` methods of that name and arity: the overload with no emitted method has no entry, never a
/// copy of another's.
pub func linkageOverloadProblem(
  pkg: in String,
  target: in String,
  name: in String,
  arity: in Int,
  ordinal: in Int,
  emitted: in Int,
): LinkageProblem {
  LinkageProblem(
    code = linkageOverloadCode,
    message = "the interface of package '" + pkg + "' declares overload " + toString(ordinal) + " of the function '" +
      name +
      "' with " +
      toString(arity) +
      " parameter(s), but the " +
      target +
      " backend emitted " +
      toString(emitted) +
      " method(s) of that name and arity"
  )
}
