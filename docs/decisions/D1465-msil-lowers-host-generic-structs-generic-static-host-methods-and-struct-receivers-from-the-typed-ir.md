# D1465 - MSIL lowers host generic structs, generic static host methods and instance members of a generic struct from the typed IR (docs/70 phase 4c part 29)

**Status:** accepted; implemented. Closes the instance-call gap of docs/50 and D-progress-686 (#5809, #5825) for a receiver declared through the closed alias of a struct. Extends D1166 (a generic host type is `object`, its type arguments erased) and D1259 (a value-type receiver is passed by address).

## Context

`auto_ffi_self_test` and `generic_extern_valuetype_instance_self_test` were refused by strict mode on four shapes: a local of `ValueTuple<int, int>`, a static generic host method (`Array.IndexOf<int>`, `ValueTuple.Create<int, int>`), a host static member whose trailing struct parameter is omitted (`JsonDocument.Parse(string)` fills `JsonDocumentOptions` with its zero value), and a `Char` constant read as an `int`. The AST lowering holds a value of a generic host type as `object` in every signature, field and local it declares, and only a host call's own plan knows the closed struct.

## Decision

- **Generic host struct values stay `object`.** `msilTyOf` gives `object` to a host generic type, a class or a struct (`hostGenericErased`), as the AST lowering does, so signatures of both lowerings agree. The value-type-ness comes from the host's metadata (`Mdr.isValueTypeFqn`), never from a name list. A host call whose plan returns the closed struct boxes it; a call of a callee that takes or returns the closed struct (`MValueTypeGenericInst`) unboxes the argument and boxes the result (`isHostStructOverObject`), through the `box` and `unbox.any` token of the closed TypeSpec (`TirLowerEnv.valueTypeToken`, `boxTypeRef`). `toString` of such a value is its own `ToString`.
- **Generic static host methods are plans.** `planResolvedGenericAutoFfi` (shared by the AST lowering's `emitResolvedGenericAutoFfi`) returns coercions and a `call` through the `MethodSpec`; the method type arguments are read off the argument types.
- **Struct default arguments are scratch locals of the plan.** A plan made with no function context lists the locals its tail needs (`HostCallPlan.scratchTys`, slots from `hostScratchSlotBase()`); the lowering allocates them and rewrites the slots. `autoFfiDefaultLoadable` no longer depends on a function context.
- **An instance member of a generic struct is called on the receiver's address.** `emitGenericExternMember` (the one emission helper for `@externTarget` members of a generic host type, used by the AST lowering and the typed IR alike) unboxes the receiver into a temporary typed as the closed struct, takes its address and uses `call`, never `callvirt`. Its MemberRef is on the closed TypeSpec; a receiver declared through the closed alias supplies the type arguments.
- `ValueTask<T>` of a scalar or struct argument (`buildValueTaskGenericMsilTypeFromClrFqn`) takes the type argument from the metadata (`argFqnToMsil`) instead of tagging every argument a class (`ValueTask<class Int32>` failed to load).
- A `Char` constant read (a literal pushed as an `int32`) is a `Char` result.

## Not done

Members of a generic host struct called from Lyric source (`pair.Item1`, `task.Result`) need the checker and the builder to type them; today both refuse (`T0121`, "the builder has no case for a member access"). The `constrained.` prefix for interface and virtual members of a struct is not emitted: no reachable shape needs it. The first is tracked in #10114 and both on #8613.

## Verification

`host_generic_value_self_test` (3 of 3: a `ValueTuple` local, a `ValueTask<int>` passed through functions, instance members of closed `ValueTask<int>` and `ValueTask<string>` receivers), `auto_ffi_self_test` (33 of 33) and `msil_project_bridge_self_test` build and pass under `LYRIC_MSIL_TIR_STRICT=1`; `scripts/ci/msil-via-tir-e2e.sh` runs them strict.
