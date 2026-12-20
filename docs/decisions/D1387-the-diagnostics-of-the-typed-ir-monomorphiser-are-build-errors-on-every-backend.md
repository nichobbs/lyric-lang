# D1387: the diagnostics of the typed IR monomorphiser are build errors on every backend; M0009 stays retired (docs/70 phase 4b part 20)

**Status:** accepted; implemented.

## Problem

`Tir.Mono` records its problems in `MonoResult.diags` (`M0010`, polymorphic recursion, so far). Only the mono census (`pipeReportMonoCensus`, `LYRIC_VERIFY_IR`) read them: `Jvm.Bridge`, `Msil.Bridge` and `Lyric.LlvmBridge` took `mono.pkgs` and ignored the rest, so a build that made a diagnostic carried on to the backends with an incomplete bundle. Acceptance that nobody can see is the bug class docs/70 exists to remove.

The AST `Lyric.Mono` reported `M0001`-`M0009` as build errors. Before any package can skip it (D1309, the coordinator's option C) the TIR pass must report the same classes, and the diagnostics it makes must stop a build.

## Decision

1. `MonoDiag` carries an optional `span` (the call that demanded the instance), and `Tir.Mono` has `addDiagAt` beside `addDiag`.
2. `Lyric.Pipeline.pipeMonoDiagnostics(r)` turns a `MonoResult`'s diagnostics into errors with their codes; `pipeGateMonoDiags(sink, r)` reports them into a sink. Each bridge reports them right after its `pipeMonoTir*` call and stops: the JVM bridge returns `false` after `pipeGateTo` (`jvmBundleTirUnits` collects them in `monoDiagsOut` and builds no units), the MSIL bridge puts them in `MsilTirBundle.monoDiags` and aborts (the project build into `outDiagnostics`, the single-file build through `cctx.diagnostics`), the native bridge returns `false` from both entry points (`monoTirInputs`' `monoDiagsOut`). The census still reads `r.diags`.
3. `M0009` (D304, "cannot specialise in an aspect contract") stays retired: D393 deleted it when every weave moved ahead of the check, so a generic call in an aspect contract is an ordinary call of the woven function and is specialised like any other. Nothing in the TIR pass needs it, and no port exists. D393 is the record of that retirement; this entry only confirms it for the TIR pass.

## Verification

`tir_mono_self_test` pins `pipeMonoDiagnostics` (one error per diagnostic, the code kept, none for a clean bundle). The polymorphic-recursion program is a build error with `M0010` on the dotnet, JVM and native builds (checked by hand; see the progress entry).

M0007 (a substituted body the verifier rejects) follows in D1388.
