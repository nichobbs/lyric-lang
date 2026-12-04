//! ownopaque.l - an opaque type's fields read inside its own package (docs/70 phase 4b): through the `$name`
//! accessors the class carries.  A construction (with its invariant check) stays on the AST path for now.
package OwnOpaqueViaTir

import Std.Core
import Std.Console as Console

opaque type Tag {
  label: String
  weight: Int
  small: Byte
}

func makeTag(l: in String, w: in Int): Tag {
  Tag(label = l, weight = w, small = 200.toByte())
}

func describe(t: in Tag): String {
  t.label + ":" + toString(t.weight + 1) + ":" + toString(t.small.toInt())
}

func main(): Unit {
  Console.println(describe(makeTag("a", 41)))
}
