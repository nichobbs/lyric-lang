# D1349: Tir.Mono homes the generics a carried instance reaches in the package of its consumer (docs/70 phase 5b part 4)

**Status:** accepted; implemented. Extends D1211 (an instance specialised from a carried body lives in the consumer that first asked for it) and D1237 (the consumer's contract policy).

## Problem

A carried generic that calls another generic of its restored package (`consume[T]` calls the private helper `drain[T]`; `newTank[T]` calls the construction checker `__lyric_checked_Tank[T]`) specialised the helper with no home: `declOfGeneric` asks the provider on behalf of the package of the function being specialised (`c.fnPkg[c.cur[0]]`), and while the body of an instance is rewritten `c.cur[0]` is the instance's own symbol, which `fnPkg` never held (it lists only the functions of the bundle, `mono.l`). So the helper's `carriedHome` was missing, `homePackageOf` named the declaring package (`CarryLib`, which the build does not emit), the MSIL bridge's `byHome` put the instance under it, `tirInstancesMsil` found no environment for that home and dropped it without a census line, and every caller fell back with `a call of a function the code generator does not know: CarryLib::drain[String](Tank[T],Int)`. The provider was also asked with consumer `""`, so the helper's contract clauses followed no consumer's policy.

## Decision

`instFn` records the home of each instance in `fnPkg`: the consumer that first asked for the generic when it came from a carried body (`carriedHome`), else the package that declares it (`fnPkg` of the origin). A generic or carried function reached from an instance's body is then asked for, and homed, on behalf of the package the instance lives in.

## Verification

`scripts/ci/msil-via-tir-restored-e2e.sh` (the `Tank`/`consume`/`drain` leg) and the `ginv` leg of `private-helper-carry-e2e.sh` on both targets; the JVM carried-generic suites (`jvm-via-tir-e2e.sh`, `scripts/ci/tir-builder-shapes-e2e.sh`).
