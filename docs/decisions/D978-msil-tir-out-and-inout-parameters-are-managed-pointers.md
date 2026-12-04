# D978: `out` and `inout` parameters and arguments are lowered from TIR on dotnet as managed pointers (docs/70 phase 4c, part 4, slice 4)

**Status:** accepted; implemented.

## Decision

An `out` or `inout` parameter is the caller's place itself (D183). On dotnet it is a managed pointer `T&` (`MByRef`), as the AST lowering's signature has it, so the TIR lowering accepts the parameter when its type is the AST lowering's or its pointer. The parameter's slot type records the pointer: a read of it is `ldarg` and `ldind <T>`; an assignment parks the value in a temporary, then `ldarg`, the value and `stind <T>` (the pointer must go under the value). A caller passes the address of the place: `ldloca` for a local, `ldarga` for a parameter of its own, the pointer it already holds for one of its own `out` or `inout` parameters, and `ldflda` of the field for a field of a record; an `out`/`inout` receiver of a method, an element of a list or array, a global and an argument of an intrinsic stay on the AST path and are counted with their reason. Compound assignment to a by-reference parameter lowers as for any local.

## Verification

`scripts/ci/msil-via-tir/outparams.l` (an `inout` `Int`, two `out` `Int`s, two `inout` `String`s, a field passed twice, a by-reference parameter passed on, a local in a loop) is lowered 9 of 9 and run both ways by `msil-via-tir-e2e.sh`; ilverify reports no error.
