# D957 - Generic invariant types are checked at the public boundary on the AST path

**Status:** accepted, implemented in `Lyric.ContractElaborator`, `Lyric.TypeChecker`, `Lyric.Pipeline`, `Msil.Bridge`, `Jvm.Bridge` and `Jvm.Codegen` (docs/70 phase 3c; #9466, with #9484's fix in D928)

**Superseded in part by D958:** the temporary `Std.*` exemption below was removed (#9581).

## Decision

The TIR contracts pass checks a generic invariant type at the public boundary (D519); `--target dotnet` and `--target jvm` still elaborate on the AST (`contract_elaborator/invariants.l`), which skipped generic types. Four generic cases of `examples/invariant-boundary` (a valid value, a broken value in, a broken result, a broken `inout`, and a generic function taking one, `readCell[T]`) now pass on both targets:

1. **The elaborator and the checker table.** `invariantBoundaryTypes` includes generic invariant types (`symbolIsInvariantCandidate`; the checker of a generic type takes its type arguments from the value it is given), `boundaryTypeKey` resolves `TGenericApp` to its head, and the elaborator calls a generic type's checker by its bare name (`__lyric_checked_Cell(c)`, no `ETypeApp`, no package prefix): `Lyric.Mono` specialises a single-segment callee from the argument's declared type. The result check binds `result` to a local declared at the signature's own type first, since mono cannot type `EResult`.
2. **Generics are specialised from the declaring package's elaborated forms.** A consumer that specialised another package's generic from its checked source got none of the elaborator's work on it, which is why a contract (D928) and `readCell[T]`'s entry check were lost, and the JVM's project path never handed a sibling's generics (the synthesised `__lyric_checked_Cell`, a package's own generics) to mono at all. `Lyric.Pipeline.pipeWithElaboratedGenerics` replaces each generic function of the checked file with its elaborated form (`MiddleEndOptions.genericItemsOut`) and appends the generics only the elaborator wrote; `pipeAddElaboratedGenericFuncs` carries them as mono's imported generics (their checks are in the body, so the carried copy keeps no clauses for `elaborateImportedGenerics` to assert again). Both bridges use it for the later packages of the bundle and for the package's contract metadata, so a restored consumer (a project test entry, a library dependency) specialises the elaborated body too. D928's metadata clause text is dropped for this: the body carries the checks.
3. **An `inout` generic record parameter is narrowed on the JVM.** `c: inout Cell[String]` was read from its place as the erased `Object`, so `c.n = -6` emitted a field access on `java/lang/Object` (`NoSuchFieldError`), with or without an invariant. The parameter prologues now narrow it to the record's class and rebind the name to a fresh slot of it (the `Self` and `in` parameter idiom), carrying the reference bookkeeping.

## Temporary exemption: the standard library's own generics

In a bundle build, the `Std.*` packages keep specialising their own generics from their raw source (`isStdlibOrigin` in `Lyric.Pipeline`'s `pipeReplacePackageGenerics`, `pipeWithElaboratedGenerics` and `pipeAddElaboratedGenericFuncs`). Specialising them from their elaborated forms broke the built stdlib at run time: `Std.HttpServer.appendExtraHeaders` threw `System.TypeLoadException: Could not load type 'Std.Core.Option_Some`1'` (the `rest_service.l` smoke in `run-single-file-examples.sh`). This exemption exists only until #9581 is fixed, which removes it; it is queued after #9571, whose fix removes D928's matching `Std.*` exemption and may share a root cause. Neither exemption stands as a final state.

## Tests

`examples/invariant-boundary` (dotnet and JVM, `scripts/ci/test-multi-package-examples.sh`): the four generic cases above, `readCell[T]` included. `generic_record_var_field_self_test.l` (both targets): a field write and a read-modify-write through an `inout` generic record parameter. `generic_contract_cross_package` still passes with the contract in the body.
