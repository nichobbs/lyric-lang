# D1135: The MSIL TIR census covers the compiler and standard library closure (docs/70 phase 4c, part 7, slice 3)

**Status:** accepted; implemented. Extends D1118.

## Context

`scripts/ci/msil-via-tir-census.sh` built every `lyric-*/lyric.toml` with the switch on, which includes the small `lyric-stdlib/lyric.toml` set but not the closure the bootstrap actually emits (the compiler and the full standard library, per package). The default flip and the deletion of the AST lowering need the report to show every function the build lowers.

## Decision

With no arguments the census also builds, with `LYRIC_MSIL_VIA_TIR=1`, the closure `bootstrap.sh` stage 2 emits: one `--internal-perpackage-build` over a driver importing `Lyric.Cli`, `Lyric.ContractMetaEmit` and every public `Std.*` package of `lyric-stdlib/lyric.full.toml`. Its per-package `msil via-TIR` lines and fallbacks join the report (`msil-fallback-report.sh` sums them); a failure of that build is a regression. `LYRIC_CENSUS_SKIP_COMPILER=1` leaves the step out.

## Verification

The census script's output now ends with the closure's packages; the counts are recorded in the progress entry of the day.
