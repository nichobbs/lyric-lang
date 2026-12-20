# D1003 - An extern collection argument with other type arguments is rejected

**Status:** accepted, implemented in `Lyric.TypeChecker` (docs/70 phase 3c; #9623, found by phase 4b, D985)

## Decision

`List`, `Map` and `Set` are extern types. `externAssignable` took two uses of one host class as assignable ("the host's type arguments are not compared"), so a call with a `Map[String, Int]` argument for a `Map[String, String]` parameter was accepted: `typeEquiv` found the arguments different, and the extern fallback then answered yes because both spell `System.Collections.Generic.Dictionary`. Only `ilverify` reported it (`StackUnexpected`), long after the build.

`externAssignable` now returns false when both types are the same declaration (the same `SymbolId`): the callers have already found the type arguments not equivalent, and a shared host class says nothing of them. Two different declarations of one host class (`JSet` and `KeyView[K, V]`) stay assignable as before. `typeAssignable` still reaches its covariant rule for the same head, so `List[English]` for `List[Greeter]` is as it was.

The diagnostic is T0043, the argument mismatch the checker already reports.

## Tests

Reject corpus: `map_argument_other_type_arguments` and `list_argument_other_type_arguments` (T0043 on dotnet and the JVM). Building the whole standard library and compiler with the stricter rule found no other use that relied on it.
