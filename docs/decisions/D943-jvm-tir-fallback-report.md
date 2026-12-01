# D943: the JVM TIR fallback report (docs/70 phase 4b, step 4 of D930)

Status: accepted; shipped. The report of D898 for the JVM.

## Decision

`scripts/ci/jvm-fallback-report.sh <script> [args...]` runs a JVM script with `LYRIC_JVM_VIA_TIR=1`, so every `--target jvm` build (including the in-process builds of `lyric test --target jvm` and `lyric run --target jvm`) prints its census, and ends with the distinct fallback reasons and their counts, written to the job summary too, and the number of functions lowered from TIR. It is report-only: the inventory is not empty, and `LYRIC_TIR_FALLBACK_STRICT=1`, which fails the run on any function left on the AST path, is the switch that D909 turned on for native once its inventory reached zero. The order of D930 stands: the report over all JVM CI, then the default flip (D859's analogue), then strict mode, then deletion of the AST lowering and its inference.

The sweep that found the divergences fixed in D937 to D941 (a double return, a shared or-pattern slot, an unmangled dot-named callee, wrapping where D163 panics) is this wrapper's local form: build every `lyric-compiler/jvm/*_jvm_self_test.l` with and without the switch and compare the pass counts.

## Verification

The wrapper is run over `scripts/ci/jvm-via-tir-e2e.sh` (every fixture reports no fallback).
