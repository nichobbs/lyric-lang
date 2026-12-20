# D1239: a carried public generic over a generic invariant type gets the D507 boundary checks through a generic construction checker written in the consumer (docs/70 phase 3c part 13)

**Status:** accepted; implemented on top of D1238 (checkers written in the consumer) and D1251 (the interface records a generic type's clauses over the type's own parameters).

## Decision

D1238 held a carried declaration back (`ChecksHeldBack`, so it stayed on `generic_carry.l`) whenever a named type among its parameters or result was generic and declared clauses, because the interface recorded none for it. D1251 records them, over `TParam(typeSym, i)`. The consumer now writes the checker for such a type as a generic function:

- `TirBuild.synthChecker` gives `__lyric_checked_T[...]` the type's own type parameters (read from the declaring package's interface, unnamed and unbounded placeholders when it records none), `self: T[P0..Pn]` and the recorded clauses as they were recorded, over `TParam(typeSym, i)`. No clause is rewritten: the checker is the one function whose type parameters are another declaration's. `CarriedChecker.generic` says so and `CarriedBody.extraOwners` (`ParamOwner{fn, owner}`) carries the pairing.
- `Tir.Mono` keeps the pairing in `MCtx.paramOwner`; `substOwnerOf` is the declaration whose `TParam`s an instance replaces (the function itself everywhere else). `declOfGeneric` registers a generic extra function like any generic declaration (`c.decls`), not as one of the non-generic extras (`carriedFns`), and records its home (`carriedHome`) like the generic that asked for it. The boundary call `BoundaryCtx` already writes (`typeArgsOfTy` of the parameter's type) is specialised with the generic that makes it, so each instance gets `__lyric_checked_T[Int]` placed in the consumer by `instancesByPackage`.
- A type whose clauses are unknown or not recorded whole still holds the declaration back. Invariant types nested in containers or tuples (`List[Acct]`) stay out of scope on every path.

## Verification

`tir_mono_self_test.l`, over real interface bytes: a library `record Box[U]` with an invariant clause and `make[T]`; the instance `make[Int]` calls the checker, `__lyric_checked_Box[Int]` is in the output with its one asserted clause, and the bundle verifies clean.
