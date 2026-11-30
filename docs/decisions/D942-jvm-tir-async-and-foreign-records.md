# D942: `async func` as a synchronous method, `await` of a call, and records of other packages on the JVM TIR path (docs/70 phase 4b, slice 11)

Status: accepted; shipped. Slice 11 of the plan of D930.

## Decision

1. **An `async func` is lowered like any function**: the JVM has no suspend point (docs/44, `awaitAsyncCalls` is false for the JVM, so the middle end does not turn a direct call into an explicit `await`), the method returns the value, and the descriptor check against the AST lowering confirms it. `await e` of a call is the call's value. An `await` of a `Task[T]` handle (the built-in task type, a negative symbol id) and `spawn`/`scope` need the executor and the package's `__lyric_await` helper and stay on the AST path until the spawn slice. An async generator stays too.

2. **A record of another package** is a record to the lowering when the code generator laid out a class with fields for it (`TirLookups.layout`) and it is not opaque: a union's base class, an enum and a distinct type have no such entry. This gives `Std.*` records the same construction, field read, copy and pattern lowering as the unit's own.

## Verification

`scripts/ci/jvm-via-tir/asyncs.l` (async functions calling each other with and without `await`, an `async func main`) is built both ways by `jvm-via-tir-e2e.sh`.
