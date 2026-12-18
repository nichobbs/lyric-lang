# D1404: strict mode is on for every MSIL package (docs/70 phase 4c part 32)

**Status:** accepted; implemented. Supersedes the default of D1317 (and the "keep the default" of D1403): strict mode was on for the toolchain's own packages only.

## Context

A function the typed-IR lowering refuses stays on the AST path, counted as a fallback with its reason; strict mode (`LYRIC_MSIL_TIR_STRICT`) makes each such function the error `I0004`. D1317 turned it on for `Std.*`, `Lyric.*`, `Msil.*` and `Jvm.*` (without their tests) and D1403 kept it there because the census of the whole corpus was not clean. The fixes behind that census have landed (#10043 to #10050, D1478, D1484 to D1487), the AST path is to be deleted (docs/70 section 13, steps 3 to 7), and a program of any other package that only builds through the AST path would stop building at step 3 with no warning.

## Decision

`TirLower.strictFor` is true for every package unless `LYRIC_MSIL_TIR_STRICT=0` (`--no-via-tir` is the AST baseline). `isToolchainPackage` is deleted. `strictTolerated` is unchanged: emptying it is step 2.

The strict sweep of every fixture of `msil-via-tir-e2e.sh` as a single-file build found two refusals, both lowered here:
- `==` on `array[N, R]` where `R` is a record of the unit with no structural equality function (a `var` field, D1462) compares the elements with `Object.Equals`, which for a class without an override is the reference comparison `==` on one such record already is.
- A scalar slice an erased function value returns, narrowed into a genuine array while operands are pending (`1 + g(7).length`): the copy is one `CopyTo` call and one forward branch, so no empty evaluation stack is needed (the comment that said the copy loops was stale).

Census of the remaining strict refusals, as of this decision:
- `==` on `array[N, Map[K, V]]` (`emitArrayEq` has no `MConcreteMap` element): #10149, specified by D172 and D206 (element-wise, `Map` content equality). `scripts/ci/msil-via-tir/strict_refused.l` pins `I0004` with it; the fix gives the block another refused program, or step 3 replaces the block with a check that `I0004` is unreachable.
- An untyped module-level `val` whose initialiser is an extern-type call chain (`val big0047 = Bc0047.ToInt16(...)`, `msil_codegen_diag_self_test`): `no TIR body`, tolerated until step 2 (4b27).
- The tolerated reasons of `strictTolerated` (`no TIR body`, an extern stub, an erased member, #7602 `Self` nested) stay for step 2.
- Full local sweep of the CI jobs `compiler-self-tests-core` (all three shards), `compiler-self-tests-dotnet-a`, `compiler-self-tests-dotnet-b`, `crosspackage-and-codegen-tests` and every `ecosystem-tests` library (2026-12-17, strict on by default, this branch's build). The batch script stops a shard at its first failing script, so the scripts after each failure were run one by one. Every script passes except four, and every self-test passes. `inout-receiver-e2e` and `value-generic-record-e2e` are the restored generic record method shapes owned by D1491 and D1492. Two fail only in strict mode (both pass with `LYRIC_MSIL_TIR_STRICT=0`) and are open refusals: `generic-opaque-restored-e2e.sh` (a call result of the restored generic opaque type `OgLib::Opq[Int]`, and a call of the restored generic `OgLib::Opq.get(Opq[T])`) and `restored-dependency-codegen-e2e.sh` (the `try` and `tryopt` cases: `?` inside a restored generic function, `the TIR lowering refused instance TqLib::g2e[String](T,Int): expression XPropagate`). Not run locally: the `ui` browser tests (no Playwright browser here) and the native cases of `hoisted-callee-cross-package-e2e.sh` (no `lyric_rt.a`).
- Not MSIL user code, so out of this census: `cli_wasm_npm_project_self_test` (wasm32 native build, needs the wasi-sdk) and `jvm_auto_ffi_bridge_self_test` (a JVM build that resolves Maven artifacts).

A single-file build still runs the AST monomorphiser and keeps the erased members of generic records (its generic calls are registered through it); it is strict, and the tolerated reasons cover what that leaves.

## Verification

`msil-via-tir-e2e.sh`: every fixture builds strict by default; `fallbacks` and `erased_scalar_slice_pending` are plain fixtures (7 of 7, 3 of 3); `strict_refused.l` is refused with `I0004` and builds with `LYRIC_MSIL_TIR_STRICT=0`. `msil-via-tir-project-e2e.sh`, `msil-via-tir-restored-e2e.sh`, `msil-via-tir-erased-member-e2e.sh` and `msil-skip-ast-mono-e2e.sh` pass; `lyric build --manifest lyric-stdlib/lyric.full.toml` builds.
