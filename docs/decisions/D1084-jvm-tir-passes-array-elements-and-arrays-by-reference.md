# D1084: the JVM TIR lowering passes array elements and arrays by reference

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D982, D983 and D1081.

## Decision

An `out` or `inout` argument that is an element `a[i]` of an array is a place reference over the array and the index: `lowerPlaceRef` builds an instance of a synthesised `$TirRef$` class (one per shape, as for a local's cell and a field) holding the array and the `Int` index, whose `get()` and `set(v)` are the element load and store. A typed Java array (D1081) uses `xaload` and `xastore`; an `ArrayList`-form array (D1083) of a reference element uses `ArrayList.get` and `set`, the stored value being the one the TIR already holds. The array and the index are evaluated once, at the argument, so a later write to the index local does not move the place. An element of a list, or of an `ArrayList`-form array with a primitive element, still falls back (`an element of ... passed by reference`).

An `out` or `inout` parameter, or a local passed by reference, of an `array[N, T]` type is a `Lyric$Ref$L`: `refKindOf` answers `L` for a Java array type, `get()` returns the `Object` and is narrowed with `checkcast` to the array descriptor, `set` casts the same way, and the local's heap cell is `new T[1]` with `T` the array type (`anewarray` of the descriptor).

The fixture `scripts/ci/jvm-via-tir/arrayrefs.l` runs through both paths in `jvm-via-tir-e2e.sh`: an element of an `int` array and of a `String` array, a computed index, an `inout` and an `out` array parameter, and one passed on.
