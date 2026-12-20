# D1083: the JVM TIR lowering covers `array[N, T]` of a non-primitive element, with `XArrayCopy` as a shallow `ArrayList` copy

Status: accepted (docs/70 phase 4b, part 6; #8613). Extends D1081.

## Decision

An `array[N, T]` of an element that is not a primitive is a `java.util.ArrayList`, as `List[T]` is (D167); it lowers from TIR through the paths a `List` has: `listElemOf` answers for it, so an element read is `get`, an element write is `set` with the value boxed, `a.length` is `size`, `for x in a` is the index loop over the list, and a literal is the `ArrayList` literal. The index must be an `Int`.

The value copy needs no new node: the builder already writes it as `XArrayCopy` at the places array value semantics require (docs/70 section 6, the checker's array copy sites), where the AST lowering had the middle-end's `__lyric_ac_` block. Each backend lowers the node in its own representation: the JVM copies the list shallowly (`new ArrayList(Collection)`), as native does with `lyric_list_copy`; an array of arrays, whose elements the AST block copies in turn, stays a fallback on both backends (`a copy of an array of arrays`). No TIR change, and nothing for the native and MSIL backends to adjust.

`XZeroValue` of such an array (a `var a: array[N, String]` without an initializer) stays a fallback: a `String` or reference element has no zero value (T0156), and a record element's zero is built by the checker's expression.

The fixture `scripts/ci/jvm-via-tir/arrays.l` runs through both paths in `jvm-via-tir-e2e.sh` with a `String` array next to the primitive ones.
