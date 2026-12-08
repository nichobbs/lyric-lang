# D1204: the MSIL TIR lowering calls a wire's generated bootstrap and accessors (docs/70 phase 4c, part 11, slice 2)

**Status:** accepted; implemented. Extends D1203 and the wire ABI of #5021.

## Context

A call of a wire's factory (`App.bootstrap(provided...)`) or of the accessor of an exposed binding (`App.router()`) is the intrinsic `IoWire(owner, member)` in the TIR. The MSIL lowering refused it (`an intrinsic operator`), so every function that touched a wire stayed on the AST path: 13 in `wire_templates_self_test`.

## Decision

`IoWire` lowers as a call of the static the code generator emitted for the wire. `TirLowerEnv.wireMember` (a function value behind `wireMemberResolverMsil`, for the stage-0 seed, #9682) answers `<package>.<Wire>.<member>/<arity>` from the tokens, parameter types and result type `registerWireStaticMsil` registered; the call then goes through the same argument and result checks as any known callee, so a wire member whose registered signature differs from the TIR's types falls back with its reason.

## Verification

`msil-via-tir-e2e.sh` with the new fixture `wire`; the census of `wire_templates_self_test` goes from 16 of 29 to 29 of 29 functions lowered from TIR, with 13 tests passing.
