# D927 - A call only the generic overload of a mixed overload set takes is specialised from it

**Status:** accepted, implemented in `Lyric.Mono` (the AST monomorphiser the dotnet and JVM backends still use; docs/70 phase 3c; #9444, found checking the native TIR path)

## Decision

A non-generic function may share its name with generic ones (`func gen(x: in Int)` with `func gen[T](x: in T, y: in Int = 1)`): the checker binds each call to the declaration that fits and fills the fewest defaults. `Lyric.Mono` resolves such a set per call site (`resolveAmbiguousOverload`, #8461), but it read a generic candidate's parameter written with the candidate's own type parameter (`x: T`) as a conflict with any concrete argument type, so for `gen("a")` no candidate was a type fit (`gen(x: Int)` contradicts the `String`, `gen[T]` "contradicts" it too), the resolver fell back to the fewest-defaults rule over every fitting candidate, bound the non-generic overload, and never specialised the generic one. The build then produced invalid code: an `InvalidProgramException` on dotnet and a `NoClassDefFoundError` for the type parameter on the JVM, where native through TIR (which takes the checker's resolution) was right.

1. When no candidate is a type fit, a generic candidate that takes the call is tried before that fallback: `genericCandidateTakesCall` is true when no inferable argument contradicts a parameter written without the candidate's own type parameters and at least one inferable argument meets a parameter written with one. An argument whose type is not known meets nothing, so the "do not guess" rule that guards the resolver (#5843) is unchanged.
2. A call both a non-generic and a generic overload fit (`gen(5)`) still has a type fit (the non-generic one), is not touched by the fallback and still binds the non-generic overload, as the checker does.

## Tests

`mixed_overload_self_test.l` runs the set on dotnet and the JVM (before the fix its generic calls failed on both); `mono_self_test.l` pins the specialisation from the generic overload at `String` only; the native TIR fixture `overloads_mixed.l` already pins the TIR side (fixed output, no fallback).
