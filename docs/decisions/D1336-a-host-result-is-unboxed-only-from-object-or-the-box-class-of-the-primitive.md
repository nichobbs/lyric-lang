# D1336: a host result is unboxed only from `Object` or the box class of the primitive on the JVM (docs/70 phase 4b part 17)

**Status:** accepted; implemented. Narrows D1324.

## Problem

D1324 lowered a host call whose result is a box object (`java.lang.Float` for a primitive the method answers) read as the Lyric scalar by unboxing it. The condition accepted any reference type as the source (`isRefJvm(from)`), so a host result of an unrelated class converted to a scalar (a `String` read as an `Int`) emitted a `checkcast` to the box class that fails at run time instead of reporting that the TIR lowering has no conversion.

## Decision

The unboxing applies when the host result's JVM type is `java.lang.Object` (a generic member's erased result, checked as `coerceArgTo` does on the AST path) or the box class of the target primitive itself (`isBoxOrObjectFor`). Any other class is a mismatch, `a host result converted from <type> to <type>`, and the function stays on the AST path.

## Notes

The review of D1324 also asked for a negative fixture for a lambda that writes a captured `inout` parameter. The checker rejects such a program (`T0087`, D183: a lambda captures the parameter's value, not the caller's place), so the case `a captured out or inout parameter` cannot be reached from source and has no fixture; its `strictTolerated` prefix stays until the census of main shows nothing reaches it.

## Verification

`scripts/ci/jvm-via-tir-e2e.sh` (the boxed host primitive fixture of D1324 and the rest, 133 fixtures with identical output).
