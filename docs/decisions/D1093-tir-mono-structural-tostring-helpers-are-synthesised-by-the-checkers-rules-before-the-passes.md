# D1093 - The structural toString helpers of a monomorphised instance are synthesised by the checker's rules, before the TIR passes

**Status:** shipped

D1034 made the checker's `__lyric_str_N` renderers ordinary typed functions in the TIR, for each `toString` site the checker sees at a structured type. A generic function's `toString(x)` is the exception: its operand has the type `T`, so the checker records no site, and `Lyric.Tir.Mono` copies the builtin call into each instance with the operand now a record, a union, a tuple or a collection. A backend that lowers from TIR then meets a builtin `toString` of a structured type: native and the JVM (under `MonoFunctionsOnly`) count it as a fallback, and MSIL wherever it monomorphises has the same gap. The AST path does not have it because it re-checks each AST-monomorphised copy, which records the sites.

The rules that render a type (the covariant constructors, the reference-record depth guard, union cases, enum names, tuples, slices, `List`, `Map`, `Set`, the unsigned and `Char` leaves) are the checker's, in `typechecker_show.l`. A second copy of them in `Tir.Mono` or in a backend would drift, so there is none. The instance's helpers are written by those rules and rejoin the TIR before the passes that rewrite helper bodies (the unsigned conversions and the loops).

## Decision

1. **`Tir.Mono` reports what it meets.** In a generic body, a builtin `toString` whose operand type mentions a type parameter and whose substituted type does not is a *request*: the substituted type, read back from the instances its arguments already are (`uTy`) so it names the generic application, and its `tyKey`. A scalar, `String`, function, array or other extern type is not asked for; a host `List`, `Map` or `Set` is. `MonoResult.showRequests` lists them (deduplicated by key, in discovery order). Where `MCtx.showFns` (`tyKey` to helper symbol) has the type's helper, the call is rewritten to `helper(x, 0)`; where it has none the call stays the builtin, as now.
2. **`Lyric.Pipeline.pipeShowHelpersTir(interner, builds)`** runs once, before `pipePropagateTir`. When some generic function body holds such a call, it runs one discovery monomorphisation over `builds`, then, for each request, maps the TIR `Ty` to the checker's `Type` (a `TNamed` to `TyUser` by its symbol, or by its DefPath key when the table registered it under another id, a host collection to the `Std.CollectionsHost` type, tuples, slices, `TLen`) and asks the checker's own `showHelperName` over a package's table for the helper, which creates the helper and the helpers it calls. A package that can name the type hosts the helper: each build carries a `ShowHost` (its file, its checked table, the recheck function and the builder), the packages are tried from the project's own packages to the bundled ones, and a host whose second check reports an error is skipped for the next.
3. The host's file gets the helpers it lacks (a helper already in the file, from a D1034 site, is not added twice), is checked again over the same interner, and is built again. The new package build replaces the old one; the helper's symbol is read from it by name. The helpers are `pub`, since an instance in another package calls them. The result is `ShowHelpers { builds, fns }`, with `fns` keyed by `tyKey`.
4. The bridges pass `fns` to `pipeMonoTir` / `pipeMonoTirFunctionsOnly`, so the one real monomorphisation rewrites each request. A request no package can spell, or whose host does not check, keeps the builtin and so the AST path for that function, which is what happens today.
5. A helper whose body needs a further instance (a helper of `List[Option[Int]]` calls the helper of `Option[Int]`) is created by the same `showHelperFor` call, in the same table, so the closure is complete after one round. With `LYRIC_VERIFY_IR=1` the pipeline prints each host's recheck errors and each request no package renders.

## Why a discovery pass and not a patch of the monomorphised output

The helper bodies contain `toUInt`/`toULong` leaves, `for` and `while` loops and a `match`, which the unsigned and loop passes lower. Adding the helpers to the instances package after those passes would leave them unlowered. Adding them to the host's build before the passes means they travel the same path as every other function.

## Scope

Native lowers every instance from TIR. The JVM's instances at a record or scalar lower; those at `Option` or `List` type arguments and tuple parameters stay on the AST path for reasons of the JVM lowering that this decision does not change (the instance call is named by an argument the JVM code generator does not know, and tuples are not lowered); they are listed in the JVM census as before and tracked in #9696.

## Verification

`tir_mono_self_test.l` pins the request, its key and the rewrite to a renderer; `structural_tostring_native_self_test.l` lowers all three generic functions from TIR on native (the strict census drops by 3); `scripts/ci/native-via-tir/structtostring_generic.l` (record, `List[Int]`, `Option[Int]`, tuple, scalar: 11 of 11) and `scripts/ci/jvm-via-tir/structtostring_generic.l` (record and scalar: 5 of 5) compare TIR and AST output, run by `native-via-tir-e2e.sh` and `jvm-via-tir-e2e.sh`. MSIL does not run `Tir.Mono` yet, so it has no fixture.
