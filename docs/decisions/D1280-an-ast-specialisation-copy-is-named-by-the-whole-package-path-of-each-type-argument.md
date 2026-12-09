# D1280: an AST specialisation copy is named by the whole package path of each type argument (docs/70 phase 3c part 14, #9879)

**Status:** accepted; implemented. Extends D1257 (JVM copy matching) and D1039/D1150 (instances found under the AST lowering's spelling).

## Context

`Lyric.Mono` named an instance `base__<argument names>`, each type argument written as the pass inferred it. A record constructed through an import alias (`A.Msg(n = 1)`) was inferred as `Msg`, so `unbox(box(A.Msg(...)))` and `unbox(box(B.Msg(...)))` from `Same.A.Logic` and `Same.B.Logic` shared one copy `unbox__Msg`: the JVM AST path rejected the program (J009, "receiver of type Same/A/Logic/Msg has no known field s") or threw `ClassCastException`, and dotnet emitted an invalid program for it. D1257 could not match 44 `Customers.App` copies to their instances for the same reason.

## Decision

1. The type checker spells the type arguments it records for a generic call (`SymbolTable.genericCallTypeArgSites`) by the whole package path of every type that has a package and is not an `extern type`, the call's own package included (`typeExprForRefV`'s `whole` flag; every other use of `typeExprForRef` keeps the bare name where it denotes the type at the use site).
2. `Lyric.Mono` takes those arguments over its own inference for a call whose site the checker recorded closed (not conflicting, not mentioning type variables): `adoptCheckedTypeArgsMono`, applied in the call-return inference and in the call rewrite before the existing `fillCheckedTypeArgsMono` fills what is left unbound.
3. The name grammar is unchanged: `base__arg1__arg2`, an argument's path written with `.` as `_` (`unbox__Same_A_Logic_Msg`, `f__Same_Lib_Box_Same_A_Logic_Msg`); primitives and structural types keep their keys. The names stay legal identifiers on MSIL and the JVM and are deterministic.
4. The JVM TIR lowering matches a copy to the instance whose `fullName` (`astFullInstanceName`) equals the copy's name (`tirTryFunction`), and links a call under that name first (`instanceCalleeAmong`). `astNameAdmits`, `wholePathSpelled`, `sameDescriptor` and the variant search stay as the fallback for a copy whose call the checker recorded no closed arguments for (a call inside a specialised body whose arguments come from the substitution, a conflicting site, an unnameable type): there `Lyric.Mono` keeps the spelling it inferred, which may be shorter, and the copy of a bare short name is unique within the package that holds it.

## Result

The `samename` project (two packages declaring `Msg` through one generic) prints `1 x 3 x!!` on the AST path and from TIR on the JVM and on dotnet. `examples/ui-customers` `Customers.App`: 62 -> 106 of 107 lowered from TIR (the one left is `Ui.Session.dialogButton`, a call the code generator does not know).

## Verification

`scripts/ci/jvm-via-tir-e2e.sh` (the `samename` project, identical output on both lowerings, no fallback); `mono_self_test.l` ("specialisation name carries the whole package path", "takes the checker's whole-path type argument").
