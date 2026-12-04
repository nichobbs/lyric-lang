# D971: the MSIL TIR lowering covers unions declared in other packages (docs/70 phase 4c)

Status: accepted; shipped. Slice 14 of the plan of D961. The fallback histogram over the compiler and standard library closure (171 DLLs) put "a value of type" a union of another package first after `Option` (the parser's `ExprKind`, `TypeExprKind`, `ItemKind`, `StatementKind` and `PatternKind`, about 1500 functions), so it goes before `Option` and `Result`.

## Decision

`TirLowerEnv.externOf` answers two more shapes (D963 gave it records and functions): `ExUnion` for a non-generic union of the build, the standard library or a restored package, and `ExCase` for one of its cases, with the class, the constructor, the singleton field of a nullary case and the case's fields, all read from the registries the AST lowering filled (`caseParentUnion`, `recordCtorTokens`, `fieldTokens` and `fieldMsilTypes` under the positional `<Case>/field<i>` keys, `singletonFieldTokens`). A case is found by its DefPath key `Pkg::Union::Case`; a union is one when some registered case names it as its parent and it is not generic (`genericTypeArity`). A value of such a union has the MSIL type of its class, so parameters, results, fields and locals of it map; construction and case patterns use the same code as the unit's own unions. Generic unions (`Option`, `Result`) remain a fallback until their slice.

## Verification

`scripts/ci/msil-via-tir/xunions.l` (`ParseError` and `IOError` of `Std.Errors`: constructed, passed, matched with named and wildcard patterns), run both ways by `msil-via-tir-e2e.sh`.
