# D1146: `for` over a host collection is lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 4)

**Status:** accepted; implemented. Extends D1091 and D1133.

## Context

A `for` over anything that is not a range, a slice or a host `List` (the key and value views of a `Dictionary`, a `HashSet`, `File.ReadLines`, a `Queue`) counted as a fallback ("a for loop over extern System.Collections.Generic.Dictionary`2+KeyCollection", about 55 functions; these are the bodies of `mapKeys` and `mapValues`, so every caller of the instances fell back as well). The AST lowering's `emitIEnumerableProtocolForMsil` iterates through the host's untyped `IEnumerable`: `castclass IEnumerable`, `GetEnumerator()`, a `try` whose body is `while MoveNext() { x = (T) get_Current(); body }` and whose `finally` disposes the enumerator when it is `IDisposable` (ECMA-334 section 13.9.5, #4594).

## Decision

`lowerForHost` emits the same protocol, including the disposal region of `endForDisposeRegionMsil`: the enumerator is held in a local typed `IEnumerator` (the type ILVerify checks the receivers against), the loop and its `break` and `continue` labels sit inside the region (the loop's try depth is the region's, so a `break` is a branch and a `return` leaves through the epilogue), a fault handler sets an "unwinding" flag, and the `finally` disposes the enumerator when it is `IDisposable`, inside a `try`/`catch` that swallows what `Dispose` throws when the flag is set, so the loop's own exception reaches the caller (`for_loop_dispose_extern_self_test.l` pins it). The loop variable is read as the type the checker gave it: the host's own `Object` as it is, a scalar unboxed, a `String` or a Lyric class cast. A loop in an async function, whose body may suspend inside the region, stays on the AST path.

## Verification

`scripts/ci/msil-via-tir/hostiter.l` iterates a `Queue` with `continue`, `break` and an early `return`; output identical to the AST build with the three `@externTarget` stubs the only fallbacks, and `for_loop_dispose_extern_self_test.l` passes with the switch on and off; the census no longer reports the `mapKeys` and `mapValues` instances.
