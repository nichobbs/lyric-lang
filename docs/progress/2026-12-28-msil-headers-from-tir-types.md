# MSIL record, union, opaque and distinct headers from the typed IR (#8894)

First part of docs/70 phase 4 for the MSIL declaration headers. The field
types of records, unions and opaque types and the underlying types of distinct
types, for the packages a build compiles, are now read from
`TPackage.types` (D1615) instead of being re-resolved from the AST
(`msil/codegen.l` `msilHeaderTy`).

Output was compared before and after over the standard library and about
twenty ecosystem projects. It is byte-identical except `lyric-db`, where two
`TypeRef` rows changed order: the token pre-scan used to type `extern`-typed
fields named through an import alias differently from the lowering that emits
them, and both now read the same resolved type.

Still typed from the AST: protected types, function signatures, restored and
standard-library dependencies, and therefore `cctx.aliasTargets` and
`resolveTypeAliasesMsil`.
