# D1428 - MSIL passes the address of a place to an out or inout parameter of a method of a generic type (docs/70 phase 4c part 24)

**Status:** accepted; implemented (#10043: the "a call of a generic function" refusals of `Box[T].take(x: inout T)`; the issue stays open for the rest).

## Problem

A method of a generic type is called through the closed instantiation of the receiver's type (D1299). The registration left out any method with an `out` or `inout` parameter and the call rejected non-`in` arguments, so `b.take(n)` with `take(self: in Box[T], x: inout T)` stayed on the AST path (`byref_value_type_self_test.l`).

## Decision

`TirGenericMethod` carries `byref`, a flag per parameter (the entry in `params` is the pointee type, as the AST lowering registers it). `genericMethodRegisterMsil` registers such a method, and the call passes each by-reference argument through `lowerByrefArg` against the parameters at the type's arguments (`lowerGenericByrefArg`), then builds the MemberRef signature with `MByRef` for those parameters. A place that needs a temporary and a write-back after the call (an erased `inout Self`, an element of a collection) is a fallback with that reason, as it is for a free function whose call has no room for the write-back.

## Verification

`scripts/ci/msil-via-tir/generic_byref_args.l` (3 of 3 from TIR: `Box[Int]`, `Box[String]` and an `inout` with a result); `byref_value_type_self_test.l` has no fallback under strict mode.
