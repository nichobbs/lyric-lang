# D1446 — The native backend refuses a wire block where it is declared until it has a lowering

**Status:** accepted; the lowering itself is tracked in #10090

Fourth slice of the typed-IR wires (D1443 to D1445, docs/70 §13).

## Context

`wire { ... }` is a language feature defined for every target. The JVM (D1444) and MSIL (D1445) lower a wire's `TWireDecl` from the typed
IR. The native backend has none: a call of a wire's `bootstrap` or accessor was refused by the TIR lowering (`IoWire`, N0007, "a call through
the wire"), and a wire nothing called was skipped without a word.

## Decision

Native wires are not implemented in this slice: they need what native does not have, an assignable module-level slot with ARC ownership that
`bootstrap` fills and the accessors read (module values are lazily initialised read-only globals, and no `PlGlobal` assignment is lowered), which
is a code-generator change of its own and should not ship half-finished. The plan (the slot, the `XAssign` and `XGlobal` lowering, the
`bootstrap` built from the `TWireDecl` as D1445 builds it, ASan fixtures) is in #10090.

Until then `Lyric.LlvmCodegen` refuses a package that declares a wire, where the wire is declared: `the wire <Pkg>.<Wire> cannot be built for
--target native: wire blocks have no native lowering yet (#10090); build for --target dotnet or --target jvm`, reported as the existing N0007
codegen failure (no new diagnostic code). `native-via-tir-e2e.sh` asserts it.

## Consequences

A wire declared in a package no native program builds is unaffected; a package that declares one (the examples and test programs that do are not
built for native) fails on native instead of silently dropping the block.
