# D966: the MSIL TIR lowering covers the methods a record declares in its body (docs/70 phase 4c)

Status: accepted; shipped. Slice 9 of the plan of D961.

## Decision

A method declared in the body of a non-generic record of the unit (`Pkg::Record::name(Self, P1, ...)`, the receiver is the first parameter) has its own seam, beside `lowerRecordMethodMsil`: the AST lowering runs, and its parameter types (without the receiver) and result type are the contract, as for a function. The receiver is argument 0 (`this`) and the other parameters follow in order, which is the numbering of the TIR's parameter list, so a parameter's argument index is its TIR position. A call of such a method is `callvirt` on the `MethodDef` token registered in `methodTokens` under `<class>/<name>/<arity without the receiver>`, with the parameter types from `methodParamTypes` (`<key>#<i>`) and the result from `methodRetTypes`; the receiver is the first argument of the TIR call and is not checked against a parameter. A method whose name and arity another member of the unit shares (the registry keeps one entry for the key), a generic record's method, an `impl` member and a method with an `out` or `inout` parameter stay on the AST path; they are the next slices.

## Verification

`scripts/ci/msil-via-tir/methods.l` (methods reading fields, calling one another, returning `String` and `Bool`), run both ways by `msil-via-tir-e2e.sh`: every function and method lowers from TIR and the output equals the AST build's.
