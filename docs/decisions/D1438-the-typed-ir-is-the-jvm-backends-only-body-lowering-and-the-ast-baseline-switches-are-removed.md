# D1438: the typed IR is the JVM backend's only body lowering; the AST baseline switches are removed (docs/70 phase 4b part 23)

**Status:** accepted; implemented. Step 2 of D1125.

## Context

D1123 made the typed IR the default JVM lowering with a per-function fallback to the AST lowering, D1124 and D1308 made a function left on the AST path a build error (strict mode), and D1437 removed the last family strict mode tolerated for extern-interface `impl` members. The census of the JVM CI steps over every program the corpus builds (the three `compiler-self-tests-jvm` jobs, the fixtures of `jvm-via-tir-e2e.sh`, the ecosystem suites) lists no function the typed IR does not lower.

## Decision

- **No fallback.** Every site of the item lowering that took the AST lowering when the typed IR returned `None` (functions, record, `impl`, protected and interface-default members, generators, module values) now counts the member as having no typed-IR lowering and emits nothing: `tirNoteMissing` adds a census entry for a member the lowering returned before it looked at (no unit, a target of another package), so no function can be dropped without a reason. `@externTarget` wrappers are still emitted from their declaration, and the functions the checker appends to the AST after the typed IR is built (`isAstOnlyHelper`: structural `toString`, covariance and range checks) are nodes of the typed IR and get no function.
- **J0010 is unconditional.** At the end of a build every census entry of a function or module value (`fallbacks` and `valFallbacks`), and a reachable package that has no typed IR, is `error[J0010]: no typed-IR lowering: <package>: <function>: <reason>`, one line each. `strictTolerated` and its tolerated families (`no TIR body`, #9933's `which has no layout`) are deleted: the corpus shows no row of either, and a row that appears is a visible build failure for CI to report, not a silent AST emission.
- **The switches go (clean break, D132).** `LYRIC_JVM_VIA_TIR` and `LYRIC_JVM_TIR_STRICT` are no longer read; `--via-tir` for `--target jvm` sets `LYRIC_JVM_TIR_REPORT=1` (the report request); `--no-via-tir` stays for `--target dotnet` and is an error for `--target jvm` that names the flag. `LYRIC_JVM_VIA_TIR_SKIP` stays as a test hook that makes the lowering refuse the named functions, and `LYRIC_JVM_VIA_TIR_TRACE` still names them.
- **Scripts.** The AST-versus-TIR comparisons of `jvm-via-tir-e2e.sh`, `jvm-via-tir-project-e2e.sh`, `tir-impl-inherits-e2e.sh` and `jvm-imported-iface-impl-e2e.sh` become checks against the specified output (every one already had one) and, for a panic, the specified message. `jvm-skip-ast-mono-e2e.sh` compared the default build with the build that kept the AST monomorphiser over every fixture; each of its fixtures now runs in `jvm-via-tir-e2e.sh` with a specified output (`lamrange` was the only one that script alone covered, now added), so it is deleted. `jvm-census-diff.sh` compared the runs with the switch on and off and is deleted; `run-ci-job-steps.py` has no `off` mode for the JVM.

## What remains of the AST lowering

The AST expression lowering (`codegen/02_exprs.l` to `05_stmts.l`) is still reached from `lowerWireBindingInit`: a `wire` binding's initialiser is lowered from the AST, and the typed IR does not carry wire declarations (Q-TIR-006). Deleting the lowering (D1125 step 3) waits on a typed-IR form of wires; the function and member bodies no longer reach it.

- **`compileToJar`.** The AST-only single-package entry `Jvm.Bridge.compileToJar` (used only by the numbered self-tests `self_test_b130` to `self_test_b134`) ran no middle-end typed IR, so with the AST lowering gone it would have dropped every body without an error (`self_test_b131` failed with `NoSuchMethodError: TestEnum131.main()`). It now calls `compileToJarBundled`.
