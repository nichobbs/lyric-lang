# D1389: `tir_mono_self_test.l` runs in CI, and the verifier does not apply `closed-type` to the JVM policy's erased instances (docs/70 phase 4b part 20)

**Status:** accepted; implemented.

## Problem

`lyric-compiler/lyric/tir_mono_self_test.l` was run by no CI script (the audit below), so its test "a member of a generic record that calls a free generic has an instance at the record's parameter under the JVM policy (D1360)" failed on `main` unseen: `verifyMonoBundle` reported `closed-type: local x: parameter 0 of #5 is not in scope` for `ident[param(App::Box,0)]`. That instance is open on purpose: under the JVM policy (`MonoFunctionsOnly`) a free generic called from an erased member of a generic type is instantiated at the member's own parameters (D1360), and its body is that of one erased member, so its types name a parameter no instance fixes. The verifier's rule that every type be closed does not apply to it.

## Decision

1. `Tir.Mono.verifyMonoBundle` does not report `closed-type` for an instance whose key has an own-parameter argument (`[param(`; `isOwnParamInstanceDiag`). Every other rule still applies to it.
2. The D1360 test itself was stale: it expected the instance key `ident[param(App::Box,0)]` (D1362 made it `ident[param(App::Box::echo(Box[T]),0)]`) and asserted that no generic function is left, which the JVM policy does not promise for members (they stay one erased member of their class, D947). It names the new key and `assertCleanWith(..., keepsMembers = true)` skips the members.
3. `tir_mono_self_test.l` and the other self-tests no CI script ran are in `scripts/ci/compiler-self-tests-batch.sh`, so they run on every PR.

## Audit of the self-tests no CI script runs

Of the 551 `*_self_test.l` files under `lyric-compiler/`, the numbered `self_test_b<N>.l` files run through `scripts/run-numbered-self-tests.sh`. Of the rest, 20 were named by no non-comment line of `scripts/`, `.github/workflows/` or the `Makefile`; 18 are now in a batch (16 in `compiler-self-tests-batch.sh`, the two JVM-only ones in `jvm-generics-self-tests-batch.sh`; each run once by hand against a fresh compiler bundle with its own target and passing): `tir_mono`, `tir_build`, `tir_verify`, `tir_contracts`, `tir_erase`, `tir_loops`, `tir_propagate`, `tir_unsigned`, `tir_await_hoist`, `iface_build`, `iface_items`, `verifier_iface`, `cli_interface_census`, `enum_union_case`, `list_tolist`, `mixed_overload`, `jvm/closure_catch_captured_var_jvm` and `jvm/ffi_iface_impl_jvm`. Two are not `@test_module`s and so cannot run under `lyric test`: `msil/kernel_self_test.l` is a plain `func main` program (the `ByteWriter` name collision of #3085) and `jvm/sam_detection_self_test.l` is a draft that never compiled (its header says so); both are left as they are and tracked on #8613.
