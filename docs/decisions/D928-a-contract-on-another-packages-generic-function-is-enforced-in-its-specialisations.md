# D928 - A contract on another package's generic function is enforced in each specialisation

**Status:** accepted, implemented in `Lyric.Pipeline` (docs/70 phase 3c; #9484, the cause behind #9466's `readCell[T]` case)

**Superseded in part by D958:** the `Std.*` exemption in the list below was removed (#9571).

## Decision

A `requires:` or `ensures:` clause on a generic function declared in another package (the same project, a restored package or the standard library) was dropped on `--target dotnet` and `--target jvm`. The contract elaborator runs on a package before mono, and a consumer specialises another package's generic from its source as parsed, so the specialised copy carried the `contracts` list but no check. The same function called from its own package was enforced, and so was a non-generic function of another package.

docs/70 §10 and D267 put a callee's contract on the callee's side of the call, so the check must live in the specialisation itself, with the caller blamed for a broken precondition. Two changes make that so on the AST middle end:

1. **Elaborate carried generics before mono.** `Lyric.Pipeline.elaborateImportedGenerics` runs `ContractElaborator.elaborateFunctionOwned` over each imported generic that has clauses before `Lyric.Mono` sees it, named for the declaring package (`Gc.Lib.firstPositive`, as for the non-generic function). The checks are then part of the body mono specialises, so a clause's own generic calls (`requires: isSome(o)` on `unwrapOption`) are specialised like any call in the body. (Elaborating the specialisation after mono failed the stdlib build with T0123 on exactly that clause.)
2. **Carry the clauses in contract metadata.** A package restored from a DLL (and the test entries of a project, which build the library first) specialise a generic from its contract metadata, whose `repr` is the signature and whose `body` was the block only, so the `requires:`/`ensures:` clauses never reached the consumer. `ContractMeta.funcDecl` now writes them in front of the body text (`withContractClauses`).

- The standard library's own generics are not enforced yet: the `buffer[T]` functions' `ensures: result.length == ...` evaluate false in a consumer's specialisation though the lengths are right (#9571, found by CI), so `isStdlibOrigin` leaves `Std.*` out until that is fixed. The packages of a project, restored packages and the ecosystem libraries are enforced.
- Applies where the consumer's contracts are enabled (the profile, or a `@proof_required` file), exactly as for its own functions.
- Native is left alone: it instantiates generics itself from the package's elaborated items, which already carry their checks, so elaborating again would assert twice.
- The TIR backends (docs/70 phases 4b and 4c) elaborate the monomorphised bundle, where every specialisation is covered; this goes when the AST path does.

#9466's invariant boundary on a generic function (`readCell[T]`) also needed this: the elaborator's entry check on the generic body now survives into the consumer's copy once the elaborator inserts it; the elaborator side of #9466 stays open.

## Tests

`lyric-compiler/fixtures/generic_contract_cross_package` (run on both targets by `scripts/ci/test-multi-package-examples.sh`): a satisfied precondition returns the value for `String` and `Int` instances, a violated `requires:` panics with `PreconditionViolated: Gc.Lib.firstPositive requires n > 0` (a `String` and an `Int` instance and a list bounds check), and a violated `ensures:` panics with `PostconditionViolated`. Before the fix every violated case returned normally on both targets.
