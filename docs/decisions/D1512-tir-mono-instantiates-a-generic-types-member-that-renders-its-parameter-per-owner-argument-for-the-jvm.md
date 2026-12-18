# D1512: `Tir.Mono` instantiates a member of a generic type that renders its type parameter, per owner argument, for the JVM (docs/70 phase 4b part 27)

**Status:** accepted; implemented. Extends D1283 and D1302 (a member of a generic type stays one erased member under the functions-only policy) and D1360 (a free generic called from such a member has an erased instance); the JVM counterpart of D1320 (which gives a member with type parameters of its own an instance for MSIL). Fixes #10161.

## Problem

`Box[T].label(self) = "<" + toString(self.value) + ">"` is one erased member of the JVM class `Box`: `T` is `Object` in its body, and the boxed value does not say whether it was an `Int` or a `UInt`, a `Char` or a `Byte`, a `Long` or a `ULong`. The builtin `toString` has no layout to pick the rendering from, so the member was `J0010` ("toString of param(...)"). A runtime `String.valueOf(Object)` would build, and print `UInt` 3000000000 as `-1294967296`: wrong output, not acceptable. The same `J0010` hit a free generic the member calls (`show[param(Box::label,0)]`, D1360), so it was not a single case.

## Decision

1. `MCtx.memberInstances` (on exactly under the JVM policy: functions-only, not MSIL's own-params mode, as `erasedArgInstances`) lets `instCallee` instantiate a call of a **layout member** at closed owner (and own) arguments. A layout member is a member of a generic type, not of an `impl` (an `impl` member is reached through its interface and keeps its one erased form), whose body renders a value whose type mentions a type parameter with the builtin `toString`, or calls at arguments that mention a parameter a function (a member or a free generic of the bundle) that does (`needsLayout`, `mono_layout.l`). Every other member stays erased, so nothing else on the JVM changes.
2. The instance is an ordinary closed instance, as MSIL's (D1320): a static function whose first parameter is the receiver typed at the closed owner arguments (`Box[Char]`), key `Pkg::Box::label[char](Box[T])`. `Jvm.TirLower.tirTopLevelFn` reads that key (the member's owner is part of the head), the call resolves through `closedInstanceFallback` like any demanded closed instance, and `tirOnlyFunctions` emits the instance, named `__erased_<mangled key>`, into the class of the unit that calls it. Field reads of the receiver go through the existing erased-read and unbox path.
3. The erased member is not emitted when nothing needs it. `layoutDropSet` keeps a layout member only if an erased function (a member that is not itself a layout member, an `impl` member, or a kept layout member) calls it, directly or through a free generic's erased instance, at its own parameters: that call cannot be an instance, so the erased form is needed and its `J0010` stays, naming the construct. A dropped member keeps its signature but has no body in the output, its erased body is not mapped (so no erased instance is made from it), and `tirMemberElided` makes the code generator emit no method and count no fallback for it.

## Limits

- Records only: a member of a generic union is unchanged.
- The scan reads the bundle's own declarations. A free generic carried from a restored package that renders its parameter is not seen, so a member calling it at its own parameter stays erased and is still `J0010`.
- A dropped member is absent from the class, so a package compiled against the library cannot call it at its own type parameters through the erased signature; such a caller is itself a layout member of its own bundle and is instantiated instead.

## Verification

`scripts/ci/jvm-via-tir/layoutmember.l` (`jvm-via-tir-e2e.sh`, 10 of 10 functions from TIR): `Char`, `UInt`, `Byte` and `ULong` rendered through a member, through a free generic and through another member, a record with two parameters, and a member that does not render, which stays erased; the same program in `native-via-tir-e2e.sh` prints the same text.
