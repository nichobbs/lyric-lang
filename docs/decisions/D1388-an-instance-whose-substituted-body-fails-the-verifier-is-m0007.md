# D1388: an instance whose substituted body fails the verifier is M0007 (docs/70 phase 4b part 20)

**Status:** accepted; implemented. Extends D1387 (the diagnostics of `Tir.Mono` are build errors); removes `pipeGateMonoDiags`, which D1387 added and no bridge called.

## Problem

The AST monomorphiser type-checked each specialisation again with its type arguments substituted and refused one whose body did not check (M0007, D-progress for #7842, #7996, #8019), the one thing that stood between a bad substitution and a backend. `Tir.Mono` had no such check: an instance is its generic's typed body with the arguments substituted, and nothing asked whether the result was well formed. An instance that is not would reach a backend and fail obscurely, which is the bug class docs/70 exists to remove.

## Decision

1. `Tir.Mono` runs the verifier (`Lyric.Tir.Verify.verifyPackage`) over the instances package at the end of every monomorphisation (`mono_verify.l`, `verifyInstances`), always and on every backend. The first failure of each instance is **M0007** with the existing message prefix, `cannot specialise '<instance key>': with its type arguments substituted the body does not type-check (<rule>: <reason>), so its operations on UInt/ULong, array or structured values cannot be lowered`, at the span of the call that demanded the instance (`MCtx.demandSpans`, set where `mExpr` rewrites a call or a global). D1387's gate makes it a build error.
2. M0007 is now an internal-consistency diagnostic. The source checker rejects every program whose generic body is ill typed over its parameters (T0060 for `val s: String = x` over `T`), so no source-level program reaches it; the unit tests in `tir_mono_self_test.l` build a bundle whose generic is wrong on purpose (its result type rewritten to `Int`) and read the diagnostic. There is no `testdata/reject/` case, because the checker rejects first.
3. Two exemptions, both existing rules of the pass: an instance of a function that calls a generic with no declaration in the bundle (`MCtx.tainted`) keeps the unmatched signature of that call and is not judged, as `verifyMonoBundle` does; and the JVM policy's erased instances at a member's own parameters (D1360, key `ident[param(Box::echo(Box[T]),0)]`) are open on purpose, so the verifier's `closed-type` rule is not applied to them. A third, temporary one: a `call-arg-type` or `call-result-type` failure whose expected type is still a type parameter (a bound interface call whose callee signature names the generic caller's own parameter, `selfbound.l`; the mono census already reported it as I0003) is not judged, until #9981 has the pass rewrite such a call.
4. The AST `Lyric.Mono`'s other two M0007 sites do not exist on TIR: the "declaring package is not available" site (a package that cannot be scoped to re-check a generic) has no counterpart because nothing is re-checked, and a generic whose declaration is not in the bundle is `MCtx.tainted`, which a strict build reports for the function that calls it (`J0010 ... no TIR body` on the JVM), not a panic. The name hiding of D286 (a caller type with the name of a type of the generic's package) is gone with the origin scope: names are `SymbolId`s.
5. `pipeGateMonoDiags` is removed (unused).

## Cost

Measured on a stage-1 build of the compiler's own closure: see the progress entry (`2026-12-12-tir-mono-m0007.md`).
