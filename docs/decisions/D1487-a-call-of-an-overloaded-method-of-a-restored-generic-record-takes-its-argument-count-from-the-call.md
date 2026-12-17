# D1487: a call of an overloaded method of a restored generic record takes its argument count from the call (docs/70 phase 4c part 32)

**Status:** accepted; implemented. Follows D1299 and D1347.

## Context

A method of a generic record of another package is called through the closed instantiation of the receiver's type, from the open signature the AST lowering registered under `<class>/<name>/<parameters besides the receiver>` (D1299). The DefPath key of a method lists the receiver only where the declaration writes `self`, so the key `Pack::combine(Pack[T])` fits `combine(self)` (registered `combine/0`) and a method with an implicit receiver and one parameter (registered `combine/1`). `genericMethodRegisterMsil` tries both counts and, when both are registered because the record overloads `combine(self)` and `combine(self, v)`, treats the method as not known. In strict mode the call was refused: "a call of a generic function: RestoredOverloadLib::Pack::combine(Pack[T])" (found by the strict census of `msil_restored_bridge_self_test`).

## Decision

`TirLowerEnv.externGenericAt(id, argc)` resolves the method from the call's own argument count, which includes the receiver whichever way the declaration is written: the registered parameters are `argc - 1` and no other count is the method's. The lowering asks it only after `externOf` has found nothing, where it used to refuse the call. It is a function value built by `externGenericAtResolverMsil` (a function of its own for the stage-0 seed, #9682).

## Verification

`scripts/ci/msil-via-tir-restored-overload-e2e.sh`: a library with `Pack[T]` overloading `combine(self)` and `combine(self, v)` and an application that calls both at `Int` and `String`, built strict with no fallback, prints what the AST build prints.
