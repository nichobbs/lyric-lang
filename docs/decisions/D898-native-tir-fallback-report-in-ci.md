# D898: native CI reports the functions that stay on the AST path

Status: accepted (docs/70 phase 4a, part 11).

## Decision

`scripts/ci/native-via-tir-census.sh` covers a chosen set of programs, and it reaches zero fallbacks (two lines are left: `Box::into[Int]`, which goes with the AST path, and the deliberate `String.normalize` refusal). The AST path cannot be deleted on that evidence: running the other native CI scripts with `LYRIC_NATIVE_VIA_TIR=1` finds functions the census never sees (`buffer[T]` in `Std.Parallel`, the zero value of records with field defaults and a lambda that mutates a captured variable in `lyric-ws`, an `Option` of a function type, an instance of `mapPutAll`).

`scripts/ci/native-fallback-report.sh <script> [args...]` runs a native CI script with the census on, passes its output through, and ends with the distinct fallback reasons and their counts (symbol ids dropped), written to the job summary as well. It is report-only: the wrapped script's exit status is the wrapper's. `LYRIC_TIR_FALLBACK_STRICT=1` makes any fallback an error; that is the gate that precedes making the TIR lowering unconditional (docs/70 §13 phase 4a), turned on once the reports are empty. `String.normalize` is never counted (docs/01 marks it dotnet/JVM only).

The graphics, window, text, draw, game, UI, accessibility and `Std.Parallel` steps of `native-platforms.yml` and the web smoke step of `ci.yml` run through the wrapper, so the CI logs of the jobs that have SDL3, wgpu (lavapipe) and Xvfb give the full census.
