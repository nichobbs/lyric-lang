# D893: the native TIR lowering takes a call of an async interface method

Status: accepted (docs/70 phase 4a, part 10; D520 slice 56).

## Decision

A call of an `async` method through an interface value (`Std.Http`'s client `get`, for one) lowers from TIR. The vtable slot of an async method returns the callee's task handle, so the lowering calls the slot, views the result as the task of the call's result type and awaits it in place (`unwrapTask`: a blocking join outside a coroutine, a suspend point inside one), as at a direct async call. `TirIfaceMethod` carries the method's result element (`asyncElem`); `plain` now excludes only a `Self` result, a `Self` parameter and a by-reference parameter, which stay on the AST path. The AST path's own interface call (`lowerIfaceCall` in `llvm_codegen.l`) does the same, so the two agree.

Covered by `scripts/ci/native-via-tir/asynciface.l` (a reference, a scalar and a `Unit` result, awaited from a synchronous function and from a coroutine: the same output as the AST path, every function from TIR, a clean AddressSanitizer run in `native-via-tir-e2e.sh`) and by `llvm_stdlib_self_test.l` through the census (a user impl of a bundled client interface dispatching `get`, under AddressSanitizer).
