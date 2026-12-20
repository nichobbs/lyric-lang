# D1142: `await` of a call through an interface is lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 2)

**Status:** accepted; implemented. Extends D1087 and D1090.

## Context

`lowerAwaitOperand` took the callee of an awaited call only from a `Direct` call of a function the code generator knows; every other callee was "an await of a call of this kind" (37 functions in the ecosystem census). The inventory of part 7 attributed them to awaits of host calls and asked for the AST lowering's behaviour to be matched. Reading the AST lowering and the checker shows there is no such program to match: a host call returning a `Task` is untyped by the checker inside an `async func` (`I0002`, on both lowerings), and the standard library's idiom is to return the `Task[T]` from a plain wrapper (`clientGetTask`) and `await` the handle, which D1090 already lowers. What the census counted were the awaits of calls through an interface (`await s.load(key)`), whose callee is `Interface`, and a call of a function value (`Indirect`).

## Decision

The awaited operand may be a call through a non-generic interface: the method is resolved like a direct call (`mapGet(callees)` or `externOf`, which D1141 extends to the methods of restored interfaces) and lowered with `lowerKnownCallWith`; the task protocol that follows (suspension in an async function, blocking `GetAwaiter().GetResult()` outside one, a non-`Task` result passing through) is unchanged. An awaited call of a function value, a generic interface or any other callee reports its own reason ("an await of a call of a function value", "an await of a call through a generic interface") instead of the generic one.

The host-task semantics the coordinator asked to be recorded (the TIR lowering matching the AST path, which blocks on a host `Task` right after an auto-FFI call inside an `async func`, `unwrapAutoFfiTaskMsil`) therefore has no reachable program today: the host-call plan keeps refusing a `Task` result in an async function ("a host call that returns a Task in an async function"), the AST lowering is the specification if the checker ever types one, and real asynchronous lowering of host tasks is tracked in #9747 for after the AST lowering is deleted.

## Verification

`scripts/ci/msil-via-tir/asyncifaces.l` awaits an `async` interface method with a value and with a `Unit` result from an `async func` and from `main`; output identical to the AST build, with the two async methods of the `impl` the only fallbacks (async methods are not lowered yet).
