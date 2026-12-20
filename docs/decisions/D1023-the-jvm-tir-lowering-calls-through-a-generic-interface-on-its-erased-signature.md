# D1023 - The JVM TIR lowering calls through a generic interface on its erased signature (docs/70 phase 4b, slice 34)

**Status:** accepted and implemented for a call on a value of a generic interface of the unit; a generic *method* of an interface (`typeArgs` on the call) and a generic interface of another package are still fallbacks.

## Context

The AST path emits a generic interface as one JVM interface with every signature erased (a bare reference to one is `Object`, D860 to D869), and the checker records the instantiated result so the caller narrows the `Object` it gets back. The lowering refused every call through such an interface and every parameter, local and result of its type.

## Decision

1. **A value of a generic interface is an `Object`** (`jvmTyOf`: a `TNamed` applied to arguments whose symbol is an interface the code generator emits), as in every signature the AST path writes.
2. **A call on it is `invokeinterface` on the erased method.** The receiver is cast to the interface class, the arguments cross the erased parameters through the erasure pass's `CvErase` (D931) and the result is read with `CvUnerase`. The descriptor is the code generator's registry entry for `<interface class>#<method>`, so the lowering invents no signature.
3. **An `impl` of a generic interface stays checked by the descriptor guard** (D932): the AST path's bridge-free erased methods are compared as for any impl method, and a mismatch is a fallback.

## Tests

`scripts/ci/jvm-via-tir/geniface.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: `Source[Int]` and `Source[String]` with an `impl` each, a generic free function over `Source[T]` and a function that calls the same value twice.
