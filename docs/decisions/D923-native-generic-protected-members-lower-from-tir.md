# D923: members of generic protected types are lowered from TIR on native

Status: accepted; implements D922 pieces 1 to 3 (docs/70 phase 4a, #9635).

## Decision

1. `registerTirInstances` registers an instance of a generic protected type in `protRecs` and `known` (the layout `instantiateGenericRecordOpt` gives it: user fields, the lock last, the mutex-tearing destructor), so locals and constructions of `Store[Int]` lower from TIR.
2. `instantiateTirFnInst` hands a member key of such an instance (`Pkg::Store::hit[Int](...)`) to `instantiateTirProtectedMember`. The member symbol takes the wrapper's IR name, `instIrName("<pkg>.<Type>.<m>.<arity>", args)`; its TIR body is lowered once per instance, through `lowerWithTuples`, as `<pkg>.<Type>.<m>.__inner.<arity><args>`.
3. The lock wrapper is the one `registerProtectedMethods` builds for a non-generic type (`synthProtectedWrapper`), over the instance's `NRecInfo`. The wrapper is recorded in `fnInstCache`, so an AST call site of the same instance reuses it. A member of a type with a `when:` barrier is added to `notifyFns`.

A member whose body does not lower stays on the AST path (the wrapper and inner are emitted by `ensureFnInst` as before); a failed lowering leaves nothing in the module.

## Consequences

`protected_byref_self_test.l` and `llvm_self_test_n34.l` report no fallback with `LYRIC_NATIVE_VIA_TIR=1`. The generic-function calls inside a generic member's body (`ident[Int]`) and value-generic protected types (`Ring[3]`) are separate causes, tracked on #8613.
