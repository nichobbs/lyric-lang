# D1302: the erased member of a generic method of a type or an `impl` lowers from TIR on the JVM (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1283 (under the functions-only policy a generic method of a type or an `impl` stays one generic member) and D1193.

## Problem

`impl Mapper for Id { func apply[T](self: in Id, x: in T): T }` is dispatched through one erased `(Object)Object` method on the JVM. Until D1283 `Tir.Mono` instantiated the member per call site (`apply[Int]`, descriptor `(I)I`), which could not be that method, so the member stayed on the AST path (census: `its descriptor differs from the AST lowering's`). D1283 keeps the generic member, and a call through the interface still asks for an instance beside it, so `tirTryMethod` found two TIR functions and refused with `an overloaded method`.

## Decision

When `tirTryMethod` finds several TIR functions for one AST method and exactly one of them keeps its own type parameters, that is the member the AST lowering's erased method corresponds to: its body is lowered with the AST descriptor. The instances are not emitted (nothing calls them: the interface dispatches through the erased method).

## Verification

`scripts/ci/jvm-via-tir/unitgeneric.l`: 5 of 5 functions from TIR (4 of 5 before). The e2e's strict-mode check forces a fallback with `LYRIC_JVM_VIA_TIR_SKIP` since no fixture keeps one of its own.
