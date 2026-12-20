# D1075: native generic instances over `NativeWeak[T]` register from TIR

Status: accepted (docs/70 phase 4a, #8613; #9370 item 1; follows D1042).

## Decision

`tirInstArg` turns a monomorphised instance's type arguments into the layout types the AST path gives the same instantiation. It had no case for the extern type `NativeWeak[T]` (D1042 mapped it only in function bodies and signatures), so `Option[NativeWeak[Node]]`, the result of `mapGet` on a `Map[String, NativeWeak[Node]]`, stayed unregistered, and `main` of `llvm_heap_self_test.l` kept falling back with `mapGet producing #N`. A `NativeWeak[T]` argument whose target is a heap reference now registers as the weak marker type (`weakNType`); a target that is not a heap reference stays unregistered.

## Consequences

The last `NativeWeak` census entry clears; the compiler-driver tests of the native sweep (37) and the 73 user-language native tests show no fallback of mine.
