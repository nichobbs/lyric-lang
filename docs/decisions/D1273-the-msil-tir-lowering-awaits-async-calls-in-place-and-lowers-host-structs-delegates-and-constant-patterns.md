# D1273 - the MSIL TIR lowering awaits async calls in place and lowers host struct defaults, host base classes, delegates through erased function values and `@NAME` patterns

**Status:** accepted; implemented (docs/70 phase 4c part 14). Follows D1254 with the next families of the #9859 census.

## Decision

- **Implicit awaits.** A call of an async function inside an `async func` (no `await` written) is awaited in place: the checker gives the call the awaited type, so a call whose callee returns a task of exactly that type lowers as the `await` of itself (`isImplicitAwait`, the AST lowering's `awaitAsyncCalls`). `Std.Process.runCaptureAsync` and `runCaptureWithInputAsync` lower from TIR.
- **`default()` of a host struct** (`DateTime`) is an `initobj` of a scratch local, as `pushDefaultValueMsil` does.
- **A host class as its base class or interface** (`MemoryStream` as `Stream`) is a `CvBoxToHost` between two class references: no instruction.
- **Delegates through erased function values.** A function value held as `object` is a reference: boxing it is a no-op and narrowing it back is a `castclass` of the closed `Func`/`Action` type, as `castObjectToDelegateMsil` does, so a function that takes or returns a function value no longer falls back (lyric-grpc streaming, lyric-ui). A slice an erased function returns is narrowed with `narrowSliceInto` (a `List`-backed slice is copied) when no operand is pending on the evaluation stack.
- **Undeclared host classes.** A host class the checker read off a member's signature (`ContentDisposition`, the result of a property) resolves from the reference-assembly metadata like a declared `extern type`.
- **`@NAME` constant patterns** compare the scrutinee with the constant read as an inlined literal or a static field, as a literal pattern does (lyric-proto).

## Verification

`msil-via-tir-e2e.sh`; the library census (lyric-mail, lyric-ui, lyric-proto, lyric-grpc streaming have no non-"no TIR body" fallback).
