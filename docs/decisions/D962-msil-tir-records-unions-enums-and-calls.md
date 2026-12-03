# D962: the MSIL TIR lowering covers records, unions, enums and calls of other packages (docs/70 phase 4c, slices 2 to 5)

Status: accepted; shipped. Slices 2 to 5 of the plan of D961.

## Decision

The linkage table of D961 grows from functions to types, built by the code generator from the registries the AST path filled, never searched by name in the lowering:

1. **Records** (non-generic, declared in the unit). `TirLowerEnv.records` maps a record's symbol id to its class, its constructor token (the parameters are the fields in declaration order) and its fields (name, FieldDef token, MSIL type), taken from `recordCtorTokens`, `fieldTokens` and `fieldMsilTypes` under `<package>.<Record>` and `<package>.<Record>/<field>`. A record missing any of them is left out and every use of it is a fallback. Lowered: construction (`XConstruct`, the defaults are already in the TIR), field reads, `.copy` (the base is evaluated once, then the updates in source order, then the record is built from the updated values and the other fields) and record patterns. A value for a field whose MSIL type is not the one registered for the field is a fallback, so the lowering never boxes or casts to repair a mismatch.

2. **Unions** (non-generic). `unions` and `cases` map a union's and each case's symbol id to the class `<package>.<Union>` and `<package>.<Union>_<Case>`, the case's constructor, the token of the `Instance` static field of a nullary case (a nullary case is that singleton, as the AST path has it) and its fields (`<case>/<name>` for a named field, `<case>/field<i>` for a positional one). A case pattern is `isinst` on the case class, then a `castclass` into a local and a read of each field a sub-pattern uses.

3. **Enums.** An enum is an `Int` ordinal on MSIL (`typeExprToMsilCtx` erases it), and a case's ordinal is its position in the declaration, checked against `enumCaseOrdinalsByPkgType` (`<package>::<Enum>.<Case>`, the registry that is unambiguous when two packages declare an enum of one name). An enum case is `ldc.i4`, a case pattern compares the ordinal, `==` and `!=` on an enum compare ordinals. An enum's representation does not depend on package emission order (#9069): it is decided from the enum's own declaration, never from where it is first met.

4. **Calls of other packages.** A callee that is not a function of the unit is resolved lazily through `TirLowerEnv.externCallee`, which reads its DefPath key (`Pkg::name(P1,P2)`) and answers from `funcTokens`, `funcParamTypes` and `funcRetTypes` under `<package>.<name>/<arity>`, as the AST path's call resolution does. Each argument must have the registered parameter type and the call the registered result type, or the caller is a fallback; a callee whose registered parameters are `object` (a restored function, #7827) is therefore a fallback until the boxing slice.

## Verification

`scripts/ci/msil-via-tir/{records,unions,enums,xpkg}.l`, run both ways by `msil-via-tir-e2e.sh`: every function of each fixture lowers from TIR and the output equals the AST build's and the specified output.
