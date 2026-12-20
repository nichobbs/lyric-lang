# FFI Target Delegate Instantiation (Proposal)

_Specced in D122 (`docs/03-decision-log.md`): shipped bounded to `@externTarget`
functions' own `TFunction`-typed parameters, not the fully general lambda-ABI
version this proposal describes below (that would require changing
`typeExprToMsilCtx`'s shared default, used by every native HOF/lambda call
site across the stdlib and every ecosystem library — too much blast radius).
See `lyric-compiler/lyric/typed_ffi_delegate_self_test.l` for the verification
case and `CodegenCtx.funcParamIsExternTargetDelegate`'s doc comment in
`lyric-compiler/msil/codegen.l` for the exact trigger condition. The proposal
below is kept as-is for historical context on the fully general form, which
remains unimplemented.

_Update (D1465): an instance member of a value-type generic receiver (`ValueTask`1.get_Result`, the gap D-progress-686 declined) is called on the
receiver's address: `emitGenericExternMember` unboxes the boxed receiver into a temporary typed as the closed struct and uses `call`, with
the MemberRef on the closed TypeSpec. `host_generic_value_self_test.l` runs it against `ValueTask<int>` and `ValueTask<string>`; the
`ValueTaskOfObj` fixture of `msil_project_bridge_self_test.l` builds instead of panicking._

_Update (D288): the bounded form now reads the delegate type from the BCL
member's metadata. A parameter typed with a named delegate (not `Func`/`Action`)
is built with that delegate's own `.ctor`, and a delegate position that the
`<object,...>`-erased generic-declaring-type call spells `!N` is built over
`object` with the lambda unboxing its own arguments (#5525, #5800, #5947).
`typed_ffi_delegate_self_test.l` and `generic_extern_self_test.l` invoke the
delegates._
D-progress-687 closed a gap found investigating #5801/#5803: the mechanism
correctly resolved a `TFunction`-typed parameter's own real closed `Func`/
`Action` type at every ordinary (non-receiver) position from the start, but a
`TFunction`-typed parameter at the RECEIVER position of an `@externInstance`
call (e.g. binding straight to `System.Func`N.Invoke`) fell back to the
erased `Func<object,...,object>` ABI when building the receiver `castclass`
target, throwing `InvalidCastException` against the real closed delegate the
lambda itself had correctly bound to. See #5833.
D-progress-688 closed two further gaps found investigating #5851 (test
coverage for the void-return side of D-progress-687's fix): a
`Unit`-returning delegate-bridged lambda's CALLER always built a
`Func`N<...,object>` ctor token instead of `Action`N<...>` (reading the
wrong "return type" registry — every lambda's own registered return type is
always `Object` under the Uniform Func ABI, unrelated to the callee's
declared delegate return type), masked until now because the one existing
void-return test (`Task.ContinueWith`) never observes its own asynchronous,
unawaited invocation failing; and once that was fixed, a real closed
value-type receiver instantiation (e.g. `Action`1<Int32>`) exposed a second
bug where `emitGenericExternMember` still unconditionally boxed a
value-type argument meant for a `!0`-typed BCL parameter, correct only for
the erased-`<object>` case. See #5853._
`docs/66-ffi-generic-instantiation-boundary.md` §7 "Gap 2" scopes the
remaining general-delegate-ABI gap this proposal's "below" section describes:
a contravariance mismatch when a `TFunction` argument's strongly-typed
delegate meets `emitGenericExternMember`'s erased-`<object,…>` generic-
declaring-type convention in the same call (`#5525`/`#5800`), and the
delegate-ctor builders' Func/Action-only construction, never a named BCL
delegate type (`#5947`). Design direction there, not implemented yet._

Provide a way to pass Lyric lambdas or method references to .NET methods expecting strongly typed delegates via auto FFI.

## Goal Description

Currently, the MSIL emitter struggles with bridging Lyric lambdas to .NET delegates because of the interim "Uniform Func ABI" where all lambdas lower to `System.Func<object, ..., object>`. .NET delegates are nominally typed, meaning the runtime rejects passing a `System.Func<object, object>` where a `System.Predicate<int>` is expected.

With the upcoming transition to a strongly-typed lambda ABI (Epic #1877, see `docs/52-strongly-typed-lambdas-proposal.md`), Lyric lambdas will natively compile to strongly-typed `System.Func` closures. Because the Lyric lambda signatures will structurally match the .NET delegate signatures, this FFI bridging can be drastically simplified to a direct MSIL instantiation without any complex thunking or adapter synthesis.

## Proposed Changes

### 1. FFI Target Resolution (`type_checker`)
- Update `lyric-compiler/lyric/type_checker/` to unwrap the `.Invoke` signature of nominal .NET `System.Delegate` subclasses during overload resolution.
- Because Epic #1877 means the Lyric lambda is strongly typed, the type checker can perform a direct structural match between the Lyric `TFunction(params, ret)` and the target delegate's `.Invoke` signature.
- Introduce a new AST node to represent a direct FFI delegate cast.

### 2. Direct MSIL Delegate Instantiation (`msil/codegen.l`)
- Because the underlying Lyric lambda is now emitted as a strongly-typed instance method on a closure class (or a strongly-typed static method for non-capturing lambdas), we no longer need to synthesize adapter thunks.
- Generate an `ldftn` (or `ldvirtftn`) instruction pointing directly to the strongly-typed Lyric lambda method.
- Construct the target `.NET` delegate type by pushing the closure environment (or null for static) and the function pointer, then calling the delegate constructor (e.g., `newobj instance void class [mscorlib]System.Predicate\`1<int32>::.ctor(object, native int)`).
- The constructed delegate is now perfectly strongly-typed and can be passed directly to the underlying .NET FFI call.

## Open Questions / Resolution

### Q: Structurally mapping to generic delegates
> [!IMPORTANT]
> How will the MSIL generator know which concrete generic arguments to provide to a delegate like `System.Action<T>` when instantiating it?

**Proposed Resolution**: The AST's delegate cast node will carry the fully resolved target `MsilType` (which will be an `MTypeSpec` for closed generic delegates). The MSIL generator uses this exact `MsilType` when emitting the `newobj` instruction. 

## Verification Plan

### Automated Tests
- Passing a strongly-typed lambda `(Int) -> Bool` to `System.Collections.Generic.List<T>::RemoveAll(Predicate<T>)`.
- Passing a method reference to a C# event handler.
- Verify MSIL output to ensure no adapter thunks were generated and the lambda is instantiated directly into the nominal delegate type.
