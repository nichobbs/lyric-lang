# D1389: `tir_mono_self_test.l` runs in CI, and the verifier does not apply `closed-type` to the JVM policy's erased instances (docs/70 phase 4b part 20)

**Status:** accepted; implemented.

## Problem

`lyric-compiler/lyric/tir_mono_self_test.l` was run by no CI script (the audit below), so its test "a member of a generic record that calls a free generic has an instance at the record's parameter under the JVM policy (D1360)" failed on `main` unseen: `verifyMonoBundle` reported `closed-type: local x: parameter 0 of #5 is not in scope` for `ident[param(App::Box,0)]`. That instance is open on purpose: under the JVM policy (`MonoFunctionsOnly`) a free generic called from an erased member of a generic type is instantiated at the member's own parameters (D1360), and its body is that of one erased member, so its types name a parameter no instance fixes. The verifier's rule that every type be closed does not apply to it.

## Decision

1. `Tir.Mono.verifyMonoBundle` does not report `closed-type` for an instance whose key has an own-parameter argument (`[param(`; `isOwnParamInstanceDiag`). Every other rule still applies to it.
2. `tir_mono_self_test.l` is in `scripts/ci/compiler-self-tests-batch.sh`, so it runs on every PR.

## Audit of the self-tests no CI script runs

See the progress entry: of the 551 `*_self_test.l` files under `lyric-compiler/`, the numbered `self_test_b<N>.l` files run through `scripts/run-numbered-self-tests.sh`; of the others, the files listed there are named by no non-comment line of `scripts/`, `.github/workflows/` or the `Makefile`.
