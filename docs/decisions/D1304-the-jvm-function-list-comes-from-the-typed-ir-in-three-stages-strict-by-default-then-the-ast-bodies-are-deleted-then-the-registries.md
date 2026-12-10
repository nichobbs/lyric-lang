# D1304: the JVM's function list comes from the typed IR, in three stages (docs/70 phase 4b part 15)

**Status:** accepted as the plan; stage 1 is the next change, stages 2 and 3 are open. Extends D1122, D1124 and D1125, and D1264 (the first TIR-only functions). Shared with MSIL (4c part 16), which follows the same stages.

## Where the list comes from today

`Jvm.Codegen`'s `codegenPackage` walks the parsed file's items. For each `func`, `impl` member, record method, protected member and generator it builds the signature from the AST, registers it in `funcSigs` (`<class>#<name>[/<arity>]`), lowers the body, and asks `TirLower.tirTry*` for a TIR body under that name and descriptor; the AST body is the fallback. The typed IR never decides what exists. Only the equality functions of records (`__lyric_eq_<Record>`, D1264, `tirOnlyFunctions`) are emitted from TIR because the AST never had them. Everything else the TIR knows (instances from `Tir.Mono`, carried bodies) is matched to an AST copy by name (`astNameAdmits`, D1257, D1280) or linked from the generic-carry path.

## Decision

Three stages, each its own change and decision, in this order. A stage lands only when its precondition holds on the census of main's latest green push run.

1. **Strict by default (D1124's default flip).** `LYRIC_JVM_TIR_STRICT` is on unless `LYRIC_JVM_TIR_STRICT=0`: a function that stays on the AST path is `J0010`, apart from an explicit tolerated set. Today's tolerated set is "no TIR body" (the dead `__priv_<Pkg>_<name>__copy` copies of phase 5); the census rule that excuses one is shared with MSIL (the carried instance exists). Precondition: the census lists no other fallback, or each remaining family is named in the tolerated set with a tracked issue.
2. **Delete the AST body lowering (D1125).** The `lower*Body` functions of the expression, statement, match and call lowerings (`codegen/02`..`05b`, `lowering.l`) go, with `Lyric.Mono` and the AST copies' naming on the JVM path. The AST keeps what is not a body: class layout, signatures, the `funcSigs` registry and the item walk. A function without a TIR body is a build error. Precondition: stage 1 shipped and `generic_carry.l` unused by the JVM.
3. **The registries and the walk come from TIR.** `funcSigs`, the class layout and the item walk are built from `TFnDecl`/`TTypeDecl` (`DefPath` to class, descriptor from the typed signature), so the function list is the TIR's and an instance exists exactly when `Tir.Mono` made it. `astNameAdmits` and the AST name spellings are deleted; `generic_carry.l` goes once MSIL also has no fallback. Precondition: stage 2 shipped and `Lyric.Pipeline` holds the walk both backends use (a `TFnDecl` to its class and descriptor key, carried and hidden exports included).

## Shared with MSIL

The inversion is the same: strict default, deletion of the AST bodies, then registries from TIR. Nothing backend-specific goes in `Lyric.Pipeline`: it gets the walk (`pipeFunctionList(bundle)`: the `TFnDecl`s of a package in a stable order, each with its `DefPath` key, owner kind and whether it is an instance, a carried body, a hidden export or TIR-only), which both bridges consume in stage 3. Stages 1 and 2 need nothing shared beyond the census rule.

### Constraints from MSIL (4c part 16)

- The walk is computable before codegen: MSIL assigns every `MethodDef` row up front (`addPackageTokens`), so the order is stable and includes `Tir.Mono`'s instances (placed in the consumer's `__TirInstances` class); the lifted-lambda stubs' rows go away with the AST.
- Each entry carries its package, `DefPath` key, owner kind (type member, impl member, top-level), the `isInstance`, carried and hidden flags, and the member's `ownerParamCount` (MSIL treats the owner's parameters as class `!i`, D1312).
- The AST registry layer (layout, signatures) stays the source of types until stage 3.

## What this does not decide

The JVM's `Lyric.Mono` is kept for the dotnet AST path until MSIL's own deletion; stage 2 removes only its use on the JVM. Phase 5 (the contract metadata and generic carry replaced by package interfaces) is outside this decision.
