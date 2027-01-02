# One package plan drives the MSIL pre-scan and emission (#8894)

`Msil.Codegen.planPackageMsil` lists the items of a package that add TypeDef, Field or MethodDef rows, with
the member positions that take a row. `addPackageTokens` predicts rows from that list and `codegenMPackage`
emits from the same list (recorded on `CodegenCtx.packagePlans`), so the two cannot disagree about which items
and members there are. Emission order is unchanged.

Dead code removed on the way: the pre-scan's async return-type seeding (`preSeedBundleAsyncRetTypesMsil`,
`pbFuncRetTypes`), which only served the deleted state-machine field count, and the `__lyric_closure_host`
handling, whose producer no longer exists.
