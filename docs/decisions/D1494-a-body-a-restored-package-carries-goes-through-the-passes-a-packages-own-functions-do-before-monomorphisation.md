# D1494: a body a restored package carries goes through the passes a package's own functions do before monomorphisation (docs/70 phase 4c part 33)

**Status:** accepted; implemented. Follows D1211, D1232, D1237, D1404; D503, D508, D510.

## Context

A generic function of a restored package is specialised in the consumer from the body its interface carries (docs/70 section 9.4). The own packages of a bundle go through `pipePropagateTir` (`?` becomes a match and an early return, D503), `pipeUnsignedTir` (`ULong` conversions, D508) and `pipeLoopsTir` (loop `invariant:` clauses, D510) before `Tir.Mono`; the carried body, supplied to `Tir.Mono` by `pipeCarriedProvider` afterwards, went through none of them (only the contract pass, `elaborateCarried`, D1237). A carried generic with `?` therefore reached the lowering as `XPropagate`, which no backend lowers: with strict mode on for every package (D1404) `restored-dependency-codegen-e2e.sh` failed its `try` and `tryopt` cases ("the TIR lowering refused instance TqLib::g2e[String](T,Int): expression XPropagate"), and before D1404 the same functions only built because the dead AST body was used. A carried body with a loop `invariant:` lost its checks, and a carried `ULong.toDouble()` kept its signed reading.

A local generic instance lowers because its declaring package ran the passes before `Tir.Mono` copied the body.

## Decision

`pipeCarriedProvider` runs the three passes on a carried body, in the order of the bundle (`?`, `ULong`, loops), before the contract elaboration of D1237. Each pass gets a function-level entry that takes its own counters (`lowerPropagateCarried`, `lowerUnsignedCarried`, `lowerLoopsCarried`), as the counters of a package's functions sit far above the ids the builder wrote. A body whose `?` cannot be lowered (an operand and a result of different monads) is held back like any other carried body that cannot be specialised, with the reason in `heldBack`.

The provider is shared, so the JVM and native consumers get the same bodies.

## Verification

- `restored-dependency-codegen-e2e.sh` (dotnet and JVM, as a restored dependency and as a sibling package): the `try` and `tryopt` cases fail before and pass after, strict by default; a new `passes` case calls a restored generic with a loop `invariant:` and a `ULong.toDouble()` of a value above `2^63`.
- The `msil-via-tir` e2e scripts, `value-generic-record-e2e.sh`, `inout-receiver-e2e.sh`, `unit-lambda-cross-package-e2e.sh`, and the `tir_propagate`, `tir_unsigned`, `tir_loops`, `tir_mono` and `loop_invariant` self-tests pass.
