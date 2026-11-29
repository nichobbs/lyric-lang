# D896: the native TIR lowering takes by-value records at the C boundary

Status: accepted (docs/70 phase 4a, part 11; D520 slice 59).

## Decision

A call of an `extern func` that takes or returns a by-value record, and a closure passed to C as a callback whose signature carries one, lower from TIR (#8009). Both used to stay on the AST path ("a callback with a by-value record"; a call built with LLVM aggregate arguments against a C-ABI declaration).

The platform's C ABI lowering (`cAbiPlanOf`, `cAbiExternCall`, `cAbiTrampoline`: System V, Microsoft x64, AAPCS64, wasm32) stays where it is, in `llvm_codegen.l`, and the TIR lowering reaches it through `TirLowerEnv.cabi`, a record of two functions the code generator provides (`TirCAbi`): `call` emits the call of an extern in the C form and returns the result, `trampoline` builds the ccc trampoline of a callback and the type of its address. `TirLowerEnv.cExterns` holds the IR names of the `extern func` symbols, so only a call of a C function takes the path; a Lyric function that takes a record is an ordinary call. `cabi` is None where the target has no C ABI lowering (N0010 is reported before lowering), and the function then stays on the AST path as before.

The hook's function-level context shares the lowering's alloca list and temporary counter. The two name temporaries differently (`tmp` after the counter grows, `freshTmp` before), so the lowering grows the counter once before the call and the hook's first name cannot be one already issued. A trampoline is a module function of its own and takes a fresh context.

Covered by the `scripts/ci/native-via-tir/cabi` project (calls returning and taking a float vector, a `{double, int}` and a 32-byte record; a closure called back with a vector and with the 32-byte record) linked against a helper library `native-via-tir-e2e.sh` builds: the same output as the AST path, every function from TIR, a clean AddressSanitizer run. `llvm_c_abi_self_test.l` keeps covering the AST path's declarations on every triple.
