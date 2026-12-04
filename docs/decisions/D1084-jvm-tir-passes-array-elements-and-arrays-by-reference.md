# D1084: the JVM TIR lowering passes array elements and arrays by reference

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D982, D983 and D1081.

## Decision

An `out` or `inout` argument that is an element `a[i]` of an array is copied in and out, as docs/01 section 2.7 specifies and as the AST lowering does: the array and the `Int` index are evaluated once into locals, the element is copied into a fresh one-element cell passed as the place (the local-cell reference class of D982), and after the call returns (its result held in a local meanwhile) the cell is stored back into the element. A typed Java array (D1081) uses `xaload` and `xastore`; an `ArrayList`-form array (D1083) of a reference element uses `ArrayList.get` and `set`. A closure that reads or writes the array during the call sees the element unchanged until the call returns (`closure_captured_var_byref_self_test.l`, #8180). An element of a list, or of an `ArrayList`-form array with a primitive element, still falls back (`an element of ... passed by reference`).

An `out` or `inout` parameter, or a local passed by reference, of an `array[N, T]` type is a `Lyric$Ref$L`: `refKindOf` answers `L` for a Java array type, `get()` returns the `Object` and is narrowed with `checkcast` to the array descriptor, `set` casts the same way, and the local's heap cell is `new T[1]` with `T` the array type (`anewarray` of the descriptor).

The fixture `scripts/ci/jvm-via-tir/arrayrefs.l` runs through both paths in `jvm-via-tir-e2e.sh`: an element of an `int` array and of a `String` array, a computed index, an `inout` and an `out` array parameter, and one passed on.
