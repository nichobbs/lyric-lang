# D1331: `Lyric.Pipeline` lists the functions a backend emits from the typed IR (docs/70 phase 4c part 17, D1304 stage 3)

**Status:** accepted; implemented (the list; no backend consumes it yet). Implements the walk D1304 stage 3 names, with the entry fields 4b16 asked for.

## Decision

`pipeFunctionList(interner, monoResult)` (`lyric-compiler/lyric/pipeline/function_list.l`) answers, per package, which functions exist, in a stable order: the package's own `TFnDecl`s in declaration order, then the instances `Tir.Mono` placed in that package (`instancesByPackage`, the only source of instances), the instances package last. An entry is `FnListEntry { pkg, key, decl, ownerKind, ownerParamCount, hidden, isInstance, carried, tirOnly }`: the typed declaration (a backend derives its own registry key and descriptor from it), the DefPath key, `FokTopLevel | FokTypeMember(ownerKey) | FokImplMember(ownerKey)` read from the key, the owner's parameter count, and the flags: a hidden export (a top-level function that is not `pub`, `main`, a `__` helper, annotated, async or extern, D1222/D1205), an instance, a carried body (its generic is in `carriedHome`), and a function the source never had (the equality functions the pass adds). Nothing names a backend.

## Verification

`tir_mono_self_test.l` "the function list holds a package's functions with their owner and hidden flags, instances after them": a non-`pub` helper is hidden and top level, `main` is not hidden, a record's method is a type member with its owner parameter count, one instance follows the package's own functions. The MSIL bridge consumes the list in a following change; the JVM's, per 4b16, after D1125.
