# D1308: JVM strict mode is the default, with an explicit tolerated set of tracked families (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Stage 1 of D1304; flips the default of D1124.

## Context

D1304 plans three stages: strict by default, deletion of the AST body lowering (D1125), registries from TIR. Strict mode (D1124) made a function that stays on the AST path `error[J0010]`, but only under `LYRIC_JVM_TIR_STRICT=1`, which nothing in a user's build sets, so a regression of the lowering stayed invisible until a census was read. Stage 2 needs every function outside a known set to lower, and the only way to keep that true is to fail the build when one does not.

## Decision

`LYRIC_JVM_TIR_STRICT` is on unless it is `0` (`LYRIC_JVM_TIR_STRICT=0` opts out; `--no-via-tir` still turns the whole TIR lowering off). `strictTolerated` is an explicit list of reason prefixes, one per family the census of main's push runs (`jvm-tir-census-compiler-self-tests-jvm*`, cf3311e and 040af90) still lists, each tracked by its own issue with a plan:

- `no TIR body` (the instances of generics a restored package declares; docs/70 phase 5, as before);
- #9916 generic function calls and calls of generic functions the code generator does not know;
- #9917 receivers of generic interfaces and of types with a value argument;
- #9918 out/inout fields of generic records, captured out/inout parameters, captured locals without a cell;
- #9919 buffers of arrays, nested array zero values, an index of `Long`, slice operators;
- #9920 `ULong.toLong` and `Double` range types (builder gaps);
- #9921 representation mismatches of returns, arguments, host results, `Unit` fields and `String?` operands.
- #9931 overloaded functions (the checked wrappers of carried generics), #9933 types and value-generic types of restored packages with no layout, #9934 a call through an interface of another package: these three came from the cross-package CI jobs of the PR, which the census does not cover.

The families the census listed that earlier changes cleared (range comparisons D1305, `Result.value`/`Option.value` D1306) are not tolerated. A landing removes its prefix from the list.

## Verification

`scripts/ci/jvm-via-tir-e2e.sh`: a program with a function on the AST path fails with `J0010` with no variable set, a fully lowered program builds, and `LYRIC_JVM_TIR_STRICT=0` builds the first one. The `compiler-self-tests-jvm*` jobs, the ecosystem JVM suites and every other CI job that builds `--target jvm` run under the new default, so a reason missing from the list fails the job that hits it.
