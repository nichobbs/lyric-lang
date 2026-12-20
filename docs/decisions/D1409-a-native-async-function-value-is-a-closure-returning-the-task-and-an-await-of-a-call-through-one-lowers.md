# D1409: a native async function value is a closure that returns the task, and an await of a call through one lowers (#10035)

**Status:** accepted; implemented for `--target native`. The native counterpart of D1402.

## Decision

`val g = fetchOne; await g()` failed on native with N0007 ("a local of type async func(): Int"): `funcType` refused an async function type and `lowerFnValue` refused a reference to an async function.

- The closure type of an async function type returns the callee's `Task[ret]` (the task, unawaited), keyed by the async type's own rendering so it never collides with the sync closure type.
- A reference to an async function (module-level, found in `asyncFns` as well as `fnNames`) is the forwarding closure of the sync case whose body is `spawn f(p0, ...)`, so the closure returns the task its call makes. In the multi-threaded scheduler the spawn hint lets a worker start the body; the awaiter sees the same result either way.
- A call through an async function value calls the closure for the task and awaits it where the call is, as a direct async call is (`unwrapTask`); `lowerAwait` passes the resulting value through. This covers the implicit await the checker inserts for `val t = g()` and generic instances.

## Verification

`llvm_self_test_async.l` runs a program with a non-generic value, a value with parameters, an implicit await and a generic instance under AddressSanitizer (leak-free, exit code asserted). The JVM counterpart is #10034.
