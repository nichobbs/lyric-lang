# D1303: a `for` over a host class the checker accepted lowers from TIR as the `Iterator` protocol (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D143 (a host `Iterable`'s iterator may be `AutoCloseable`) and the host-iterable loops of D1038.

## Problem

The census (`extern_iter_jvm_self_test.l`, `auto_ffi_jvm_self_test.l`) names `a for loop over extern java.util.ArrayList`, `java.nio.file.Path`, `java.util.List` and `java.util.Collection<String>`: `iterableElemOfLoop` accepted only a host type whose arguments name the element or a bare `java.lang.Iterable`, so a host class that is iterable through its own `Iterable` signature stayed on the AST path.

## Decision

For any host (`extern`) type that names no element type itself, the loop variable's type is the type the loop's pattern binds. The checker already walked the class's generic `Iterable<T>` signature to give the pattern that type (D302, #7809), so the loop lowers as `lowerForIterable` does for the other host iterables: `Iterable.iterator()`, `hasNext`/`next`, each element unerased to the pattern's type.

## Verification

`scripts/ci/jvm-via-tir/externiter.l`: 3 of 3 functions from TIR (1 of 3 before); a raw `ArrayList` yields `Object`, a `Path` yields `Path`.
