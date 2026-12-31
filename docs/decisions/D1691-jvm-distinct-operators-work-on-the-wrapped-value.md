# D1691: A JVM operator on a distinct type is the operator on the value it wraps (#10580)

**Status:** accepted; implemented.

## Context

docs/01 section 2.3 says a distinct value's operators act on its underlying value. The JVM's typed-IR lowering listed the underlying types it handled (`Int`, `Long`, `Float`, `Double`, and `Byte` comparisons), so `==` on a distinct `String`, `Char`, `Bool`, `UInt` or `ULong`, the derived comparisons and arithmetic on several of them and compound assignment on a distinct `Byte` failed with `J0010`.

## Decision

`Jvm.TirLower` unwraps both operands of an operator on one distinct type and lowers the operator on them as it does for any value of that type, then wraps an arithmetic result through `from`. A distinct type over a distinct type unwraps and wraps one level at a time. No underlying type is listed, so one the backend can operate on needs nothing of its own.
