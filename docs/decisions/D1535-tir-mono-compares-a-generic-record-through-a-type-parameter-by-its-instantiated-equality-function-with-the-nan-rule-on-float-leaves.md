# D1535: `Tir.Mono` compares a generic record through a type parameter by its instantiated equality function, with the `NaN` rule on a `Float`/`Double` leaf (docs/70 phase 3c, #9500)

**Status:** accepted; implemented. Extends D888 and D889.

## Problem

`a == b` written at a type parameter reaches the typed IR as one `IoEq` on `T`. D889 rewrote it into a call of the closed `__lyric_eq_Box__<args>` function for an instance of a generic record, but only where the instance was a symbol of its own (the full policy, native) and only when every argument compared plainly: a `Float`/`Double`, a `List` or a slice argument kept the `IoEq`. Two gaps followed.

1. Under MSIL's functions-only policy a generic record is not instanced (`Box[Int]` stays `TNamed(Box, [Int])`), so nothing was rewritten at all: `same[Box[Int]]` was refused (I0004, "a call of a function the code generator does not know"), and so were `Pair[Int, Double]` and `Box[List[Int]]`. Native refused `Box[List[Int]]` (N0007).
2. The generic template states each leaf at `T` as a plain `IoEq`, so once `T` is a `Float` or `Double` the leaf would use IEEE `==` where a record's structural `==` says two `NaN` are equal (D172).

## Decision

1. Under a policy that keeps generic records (MSIL's), an `IoEq`/`IoNeq` whose operands are `TNamed(Box, args)` with closed arguments that each compare plainly calls the generic template instantiated at those arguments (`eqFnOfApplied`): a function named by the arguments and a number per distinct application, typed over `Box[args]`. The JVM keeps its own by-type rule: its lowering compares an application of a generic record itself and has no class for such a function.
2. What compares plainly (`eqPlainAt`) grows by a `Float`/`Double`, a `List` (a collection host type) and a slice. A `List` and a slice stay `IoEq` at the leaf: every backend compares them by contents, by type, as it does where the comparison is written.
3. Inside an instance of an equality function, an `IoEq`/`IoNeq` whose operands were a type parameter in the template and are a `Float` or `Double` in the instance is expanded to `a == b or (a != a and b != b)` over two locals (the shape `Lyric.Tir.Build.floatEqCore` writes for a leaf declared `Float`), so the leaf has the `NaN` rule of D172. A user's `a == b` at `T` instantiated at `Double` keeps the IEEE rule: only an equality-function instance is expanded. The pass writes its locals from `firstMonoLocalId` (1800000000).

An argument that is a tuple, a union, a distinct type or an array keeps the `IoEq` (#10245): its comparison is an `EqShape` the checker writes where the type is known.

## Verification

`tir_mono_self_test.l` (a `Double` argument gets an equality function with three `IoEq` at `Double`; a tuple argument keeps `IoEq`) and `scripts/ci/{msil,jvm,native}-via-tir/recordeqargs.l`, one program on all three targets: `Box[Double]`, `Pair[Int, Double]` and `Box[Box[Double]]` with `NaN`, `Box[List[Int]]` and `Box[Int]`, run by the three `*-via-tir-e2e.sh` scripts (native also under AddressSanitizer).
