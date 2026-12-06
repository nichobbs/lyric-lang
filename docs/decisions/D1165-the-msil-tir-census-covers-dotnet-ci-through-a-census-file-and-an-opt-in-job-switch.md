# D1165: the MSIL TIR census covers dotnet CI through a census file and an opt-in job switch (docs/70 phase 4c, part 9, step c)

**Status:** accepted; implemented. The analogue of D1122 (JVM) and D898 (native). The job switch below is inverted by D1167: with the TIR lowering the default, `MSIL_VIA_TIR_CI=0` is the AST baseline.

## Context

The default flip (step d) needs to know, over everything dotnet CI builds and not only the fixtures, which functions stay on
the AST path and why: D898 found that a chosen set of programs is not enough. MSIL had `msil-via-tir-census.sh` (the
libraries and the compiler closure) and `msil-fallback-report.sh` (one script's stderr), neither of which sees the builds the
dotnet self-test, stdlib and ecosystem jobs make.

## Decision

`LYRIC_MSIL_TIR_CENSUS_FILE=<path>` makes every `--target dotnet` build that has the TIR lowering on write its census to
`<path>.<millis>-<nanos>.<tag>` as `<label><TAB><line>` lines (the label is the package built) instead of printing it on
stderr, so a test that compares a build's stderr is not disturbed; it also turns on the per-function lines
(`fallback-fn: <name>: <reason>`). `scripts/ci/msil-fallback-census.sh <path> [--strict]` aggregates the files (a package built
by several programs counts once): the distinct reasons by count, by family, and the functions behind each, written to the job
summary and `$MSIL_FALLBACK_CENSUS_OUT`; `--strict` fails when any function stayed on the AST path (the step D909 took for native).
`.github/actions/msil-tir-census` runs it as the last step of a job (`if: always()`) and uploads the report and the raw census as
the `msil-tir-census-<job>` artifact. `scripts/ci/run-ci-job-steps.py <job> on <dir> --target msil` replays a job's steps outside
Actions with the switch and the census file set, so a local run uses the jobs' own steps as the corpus.

`compiler-self-tests-dotnet-a`, `compiler-self-tests-dotnet-b` and `crosspackage-and-codegen-tests` carry the census step and
`env: LYRIC_MSIL_VIA_TIR` taken from the repository variable `MSIL_VIA_TIR_CI`: unset (the default), the jobs build on the AST path
as before and the census step finds nothing; set to `1`, every dotnet build of the three jobs lowers through TIR and reports. The
switch is a variable and not a constant because dotnet CI has not run on the TIR path end to end, and a TIR defect in a required
job must not block unrelated work: the owner turns the variable on, reads the artifacts and the per-step results, and the
variable goes (the jobs set the switch unconditionally) when the corpus is green, as the JVM jobs did under D1122.

## Verification

A build with `LYRIC_MSIL_VIA_TIR=1` and the census path set writes no census to stderr and one file per package; the aggregator
over those files reports the same reasons the stderr census does. The workflow parses and the jobs' other steps are unchanged.
