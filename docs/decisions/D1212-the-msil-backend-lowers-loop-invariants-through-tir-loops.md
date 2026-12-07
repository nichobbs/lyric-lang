# D1212: the MSIL via-TIR pipeline runs `Tir.Loops`, so a function with a loop `invariant:` lowers from TIR (docs/70 phase 3c part 11)

**Status:** accepted; implemented. Extends D510 (`Lyric.Tir.Loops`) and D1166.

## Context

The builder emits a loop's `invariant:` clauses as `TsInvariant` statements and `Lyric.Tir.Loops` lowers them to the asserts the AST elaborator writes (D510, not gated by the contracts policy, #7645). The JVM bridge and native run that pass; the MSIL bridge did not, so its TIR lowering met `TsInvariant`, refused it (`a loop invariant`) and kept every function with a loop invariant on the AST path (13 on the MSIL corpus census).

## Decision

`Msil.Bridge` runs `pipeLoopsTir` after `?` lowering and before the contract elaboration and `Tir.Mono`, as the JVM bridge does. The backends' refusal of `TsInvariant` stays as the guard that no bundle reaches them unlowered.

## Verification

`scripts/ci/msil-via-tir/loopinvariants.l` (`msil-via-tir-e2e.sh`): every function lowers from TIR, the output equals the AST path's, and the violated invariant panics with the same message.
