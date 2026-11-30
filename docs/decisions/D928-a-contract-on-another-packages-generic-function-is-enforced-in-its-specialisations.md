# D928 - A contract on another package's generic function is enforced in each specialisation

**Status:** accepted, implemented in `Lyric.Pipeline` (docs/70 phase 3c; #9484, the cause behind #9466's `readCell[T]` case)

## Decision

A `requires:` or `ensures:` clause on a generic function declared in another package (the same project, a restored package or the standard library) was dropped on `--target dotnet` and `--target jvm`. The contract elaborator runs on a package before mono, and a consumer specialises another package's generic from its source as parsed, so the specialised copy carried the `contracts` list but no check. The same function called from its own package was enforced, and so was a non-generic function of another package.

docs/70 §10 and D267 put a callee's contract on the callee's side of the call, so the check must live in the specialisation itself, with the caller blamed for a broken precondition. The AST middle end does it the way its own functions are done: `Lyric.Pipeline.elaborateForeignSpecs` runs `ContractElaborator.elaborateFunctionOwned` over every foreign specialisation that carries clauses, after mono has made it a plain function and before its `?` is lowered (the order a package's own functions get). The owner in the message is the declaring package (`Gc.Lib.firstPositive`), as it is for the non-generic function, not the consumer's specialised name.

- Applies where the consumer's contracts are enabled (the profile, or a `@proof_required` file), exactly as for its own functions.
- Native is left alone: it instantiates generics itself from the package's elaborated items, which already carry their checks, so elaborating the specialisation too would assert twice.
- The TIR backends (docs/70 phases 4b and 4c) elaborate the monomorphised bundle, where every specialisation is covered; this pass goes when the AST path does.

#9466's invariant boundary on a generic function (`readCell[T]`) also needed this: the elaborator's entry check on the generic body now survives into the consumer's copy once the elaborator inserts it; the elaborator side of #9466 stays open.

## Tests

`lyric-compiler/fixtures/generic_contract_cross_package` (run on both targets by `scripts/ci/test-multi-package-examples.sh`): a satisfied precondition returns the value for `String` and `Int` instances, a violated `requires:` panics with `PreconditionViolated: Gc.Lib.firstPositive requires n > 0` (a `String` and an `Int` instance and a list bounds check), and a violated `ensures:` panics with `PostconditionViolated`. Before the fix every violated case returned normally on both targets.
