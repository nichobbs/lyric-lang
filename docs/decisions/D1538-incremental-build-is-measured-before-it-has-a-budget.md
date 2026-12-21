# D1538 - Incremental builds are measured before they get a budget

**Status:** accepted

The Rattle comparison (docs/07) singled out one thing worth copying outright: a stated, measured edit-to-binary budget. Lyric has none. This decision records the scenarios, the first baseline, what it shows, and how the numbers are guarded, and deliberately states no budget the baseline cannot support (issue #10249).

## Scenarios

`scripts/ci/incremental-build-benchmark.sh`, fixtures and baseline in `benchmarks/incremental_build/`:

- **User program**, per target (`dotnet`, `jvm`, `native`): `single` (one package, one file, ten functions with contracts) and `multi` (one package, eleven files). Each is measured cold (`lyric clean` then `lyric run`), with no edit (`noop`), and after a one-literal edit (`edit`, median of 5 runs, from the edit to the program's output).
- **Compiler developer**: `lyric test lyric-compiler/lyric/<name>_self_test.l` for `parser` (front end), `weaver` (middle end), `modechecker` and `verifier`, the loop `make self-test NAME=<name>` runs after the DLLs are staged. `make stage1-fast` takes minutes and is run by hand.

## Baseline

Measured with `bin/lyric` built from `main` of 2026-12-21, on a 4-core sandbox (JDK 21, clang), milliseconds, medians of 5 for `edit` and `dev`:

| Scenario | dotnet | jvm | native |
|---|---|---|---|
| single, cold | 3408 | 13223 | 3783 |
| single, no edit | 4141 | 8765 | 3307 |
| single, edit | 4195 | 9442 | 3271 |
| multi, cold | 3993 | 9308 | 4590 |
| multi, no edit | 4710 | 8471 | 3476 |
| multi, edit | 3185 | 9165 | 4007 |

| Compiler-developer scenario | ms |
|---|---|
| `parser` self-test | 6817 |
| `weaver` self-test | 6154 |
| `modechecker` self-test | 6414 |
| `verifier` self-test | 37614 |

## What it shows

1. **There is no incremental build.** Cold, no-edit and edit times are equal within the noise of the runs (the dotnet figures differ by up to 1.5 s in either direction between repeats of the same scenario), and the ten-file package costs about what the one-file package does. Every `lyric run` recompiles the package and the standard-library closure it imports. The cost is dominated by that closure, not by the edited package, which is why the multi-file fixture is not slower.
2. **The floor is about 3 to 4 seconds on dotnet and native and about 9 seconds on the JVM**, for a program of a few dozen lines. Rattle's stated target is under 100 ms. The gap is not closed by tuning the one-file path; it needs the docs/70 per-file imports and a persisted per-package interface (docs/70 phases 2 to 5) so an unchanged dependency is not reprocessed.
3. The compiler-developer loop is a few seconds for the small packages and 38 seconds for the verifier's self-test, which runs a solver for most of its 248 cases.

## Decision

- The benchmark and fixtures above are the measurement. The baseline is committed (`benchmarks/incremental_build/baseline.txt`).
- **No target is stated yet.** A budget is proposed per scenario only when the docs/70 phase it depends on lands and its figure has been measured: the user-program `edit` budget after phase 5 (package interfaces), the cold budget after the stdlib is consumed as interfaces. Until then the guard is relative, not absolute.
- **The guard** is the nightly job `.github/workflows/incremental-bench.yml`: it builds the compiler, runs the benchmark with `--check` and fails when a figure exceeds its baseline by more than 1.5 times (`BENCH_TOLERANCE`). It uploads `results.txt` every run. Baselines are machine-dependent; when the runner image changes, the baseline is re-recorded from the artifact in a PR that says so. This decision's table is the sandbox figure and is the reference for the shape of the numbers, not for the gate.
- The scenarios are listed in docs/70 section 13 as the acceptance measure of phases 2 to 5.
