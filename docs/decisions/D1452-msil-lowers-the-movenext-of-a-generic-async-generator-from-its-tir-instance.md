# D1452 - MSIL lowers the `MoveNext` of a generic async generator from its typed instance (docs/70 phase 4c part 26)

**Status:** accepted; implemented (the `generator_element_type_self_test` refusals `each[Pt]` and `each[Option[Int]]` of the strict census, D1403). Extends D1378 (the same join for `async` generics).

## Context

An `async func each[T](xs: in List[T]): T` with `yield` is a generator. The AST middle end monomorphises it into copies `each__Pt`, which `synthesizeGeneratorMsil` emits as a generator class; `Tir.Mono` makes a typed instance `each[Pt]` of the same generic. The instance was offered as an ordinary function instance and refused ("an async generator"), and the copy's `MoveNext` was looked up by the copy's name, which has no TIR body.

## Decision

An async generator instance is registered with the async instances (`asyncInstances`, D1378) and joined to its AST copy: the copy named `<generic>__...` of the same arity whose parameter types are the instance's (a generator's copy returns the generator object, so the result is not compared, and it must not be a task). The copy's `MoveNext` is then lowered from the instance's typed declaration (`tirTryAsyncInstance`), whose body is the generic's with the type arguments substituted; without a unique copy the instance is a counted fallback.

## Verification

`scripts/ci/msil-via-tir/genericgen.l` (3 of 3 from TIR, output identical to the AST build). Under `LYRIC_MSIL_TIR_STRICT=1`: `generator_element_type_self_test` 11 of 11, `async_generator_self_test`, `generator_for_loop_self_test` and `generator_control_flow_self_test` pass.
