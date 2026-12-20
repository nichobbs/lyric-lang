# D1360: `Tir.Mono` instantiates a free generic at an erased member's parameters, and the JVM emits the instance from the typed IR (docs/70 phase 4b part 19)

**Status:** accepted; implemented. Extends D1283 and D1302 (a member of a generic type stays one erased member under the functions-only policy) and D1304 (stage 3: the function list comes from the typed IR); tracked by #9916.

## Problem

`Box[T].echo(self) = ident(self.v)` is one erased member of the class `Box`: `T` is `Object` in its body. The call is `ident[T]` with `T` the owner's parameter. Under the JVM policy `instCallee` left such a call generic (its arguments mention the caller's own parameters) and tainted the caller, so the member stayed on the AST path with the reason "a call of a generic function". The AST path specialised `ident` into a method of the record, which the typed IR never had.

## Decision

1. `MCtx.erasedArgInstances` (on exactly under the JVM policy: functions-only, not MSIL's own-params mode) lets `instCallee` instantiate a free generic, one that is not itself a member of a type, at arguments that mention `TParam`s. The instance key is `ident[param(Pkg::Box,0)]`: the owner is part of the key, so two records' parameters give two instances, and the instance's own body calls itself at the same key. MSIL (D1320) and native do not set the flag.
2. The JVM erases every `TParam` to `Object`, so the instance is the erased copy the member's body calls. `Jvm.TirLower.tirOnlyFunctions` emits an instance whose key mentions `param(` as a static method of its package's class under `__erased_<head with every character outside [A-Za-z0-9] written _>`, and `calleeFor` resolves a call of it from the same signature (`erasedInstanceCallee`), so the descriptor of the callee and of the emitted method come from one source. An instance with no body (an `extern` generic such as `newList`) is not emitted: the host call lowers as it does for a closed type argument.

## Verification

`tir_mono_self_test.l`: a member of `Box[T]` calling `ident` has one instance at `param(App::Box,0)` and no other. `scripts/ci/jvm-via-tir/erasedinst.l`: two generic records calling `ident` and `pair`, every function from TIR, output identical to the AST build. `generic_member_calls_self_test` and `generic_member_calls_std_self_test` lose their "a call of a generic function" fallbacks.
