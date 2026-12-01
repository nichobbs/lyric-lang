# D929 - A returned value is converted to the declared type like the tail expression

**Status:** accepted, implemented in `Lyric.Tir.Build` (docs/70 phase 3c; #9559, found by phase 4b's JVM TIR lowering)

## Decision

`func f(n: in Long): Long { if n < 0 { return 7 }; n }` built the `return 7` value as a bare `Int` literal, while the tail of `func g(): Long { 5 }` is `XConvert(CvWiden(Long), 5)`. `returnedAsDeclared` wrote only `CvUpcast` and returned every other value as built, so a backend that takes types from the node (docs/70 §8) emitted an `int` where a `long` is returned (JVM VerifyError `Type integer is not assignable to long_2nd`).

A returned value of the function being built (not of a lambda) now takes the same `convertValue` the tail does, for the conversions that are a node of their own: an interface upcast (as before) and a numeric widening (`CvWiden`), and an integer or float literal that fits the declared type is the literal at that type. Any other conversion is still returned as built, as before; a lambda's `return` is unchanged.

## Tests

`tir_build_self_test.l`: `return x` with `x: Int` in a function returning `Long` is a widening node of its own, and `return 7` has type `Long`.
