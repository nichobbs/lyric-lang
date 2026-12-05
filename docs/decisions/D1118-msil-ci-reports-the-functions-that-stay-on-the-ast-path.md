# D1118: dotnet CI reports the functions that stay on the AST path (docs/70 phase 4c, part 6, slice 5)

**Status:** accepted; implemented. The MSIL analogue of D898 (native) and its JVM counterpart.

## Context

`msil-via-tir-e2e.sh` pins what the TIR lowering covers with fixtures, but the fixtures are chosen. The functions that decide whether the AST lowering can be deleted are the ones in real code, and `msil-fallback-report.sh` (D961) existed without anything feeding it.

## Decision

`scripts/ci/msil-via-tir-census.sh` builds every ecosystem library (`lyric-*/lyric.toml`) for dotnet with `LYRIC_MSIL_VIA_TIR=1`, printing each build's census. A library with no dotnet build is skipped; a build that fails only with the switch on is rebuilt with it off and reported as a TIR regression, which fails the run. It runs in one shard of `compiler-self-tests-batch.sh` through `msil-fallback-report.sh`, whose end-of-run summary (written to the job summary too) lists the distinct fallback reasons and how many builds report each. It is report-only for fallbacks: `LYRIC_TIR_FALLBACK_STRICT=1` (strict mode, the gate that precedes making the lowering unconditional, as D909 for native) is turned on once the report is empty, and the default flip and the deletion of the AST lowering follow only then. The census at this decision (3262 functions of the libraries, 1943 lowered) is in the progress entry; its largest remaining groups are `slice[T]` of a record or union (the List-backed representation, docs/59), cross-package opaque and interface types, `Result` of tuples and slices, host-member calls (`Callee.Extern`) and the functions the AST path synthesises (default-argument thunks, AST-monomorphised generics).

## Verification

The script runs under the wrapper locally and in the shard; the report lists the reasons.
