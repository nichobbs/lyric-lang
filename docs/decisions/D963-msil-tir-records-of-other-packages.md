# D963: the MSIL TIR lowering reads and builds records of other packages (docs/70 phase 4c)

Status: accepted; shipped. Slice 6 of the plan of D961.

## Decision

A non-generic record declared in another package of the build, or in the bundled standard library or a restored package, is resolved lazily by symbol id through the same registries the AST lowering reads: its DefPath key `Pkg::Name` gives the class `Pkg.Name`, `recordCtorTokens` the constructor, and the fields are the names `fieldDeclaredNames` holds at `<class>/field<position>` with the FieldDef token (`fieldTokens`) and MSIL type (`fieldMsilTypes`) under `<class>/<name>`. A class with no registered constructor (a union, an enum, an opaque type), a field with no token or type, or no fields at all is not a record to the lowering, and every use of it is a fallback. The type, construction, field read, `.copy` and record pattern rules of D962 apply unchanged: a value whose MSIL type is not the registered field type is a fallback.

Functions and records of other packages share one lookup, `TirLowerEnv.externOf: (Int) -> TirExtern` (`ExCallee`, `ExRecord`, `ExNone`), replacing the function-only `externCallee` of D962. One closure, not two: with a third closure literal in the one `TirLowerEnv(...)` construction the stage-0 seed's compiler gave the later closures the wrong body (both lookups returned nothing), and folding the two lookups into one restored the shape that works. A closure field added to a record built from several closure literals is checked against the seed before it is relied on.

## Verification

`scripts/ci/msil-via-tir/xrecords.l` (a `Std.AnnotationMeta.AnnotationArg` built and read), run both ways by `msil-via-tir-e2e.sh`: every function lowers from TIR and the output equals the AST build's.
