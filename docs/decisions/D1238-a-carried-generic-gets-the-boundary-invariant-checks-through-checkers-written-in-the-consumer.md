# D1238: a carried public generic gets the D507 boundary invariant checks, through construction checkers written in the consumer (docs/70 phase 3c part 12)

**Status:** accepted; implemented on top of D1217/D1250 (the interface records each type's `invariant:` clauses, format 11) and D1237. Closes #9849 for non-generic invariant types.

## Decision

The AST path checks a type's `invariant:` clauses where a value crosses the boundary of a public function (D507, D957), by calling the type's construction checker `__lyric_checked_T`. On the typed IR `Tir.Contracts` adds those calls, but the checker is a function the contract elaborator writes into the declaring package's source, so a restored package's interface lists none, and an instance specialised from a carried body (D1237) had no boundary checks. The interface now records each type's clauses (`IfDecl.invariants`, D1217), and the consumer writes the checker from them (the coordinator's option b: no checker is exported by the declaring package):

- `TirBuild.planCarriedChecks` looks at the named types among a public carried declaration's parameters and result. A type no interface declares has no checker. A type with recorded clauses gets `synthChecker`: `__lyric_checked_T(self: T): T`, body `self`, `TFnDecl.invariants` the clauses placed over `self` (`placeClause`), so the contract pass gives it the asserts `InvariantViolated: <owner> invariant <clause>` of a checker made in the declaring package. A type whose clauses are unknown (an older interface), not recorded whole, or generic and with clauses (not recorded yet) holds the declaration back: it stays on the AST path, which checks them (`ChecksHeldBack`).
- `Pipeline.pipeCarriedProvider` builds the `BoundaryCtx` over those checkers, elaborates the carried declaration with it (entry calls for `in`/`inout` parameters of types of another package, exit checks for `inout`/`out` and the result), and returns the used checkers as `CarriedBody.extraFns`/`extraEntries`.
- `Tir.Mono` adds each extra function once to the instances package, records it as its own instance (origin = itself), and places it in the package that first needed it (`carriedHome`), so `instancesByPackage` gives the backends the checker next to the instances that call it.

A generic invariant type's checks are the follow-up: the producer records no clauses for it yet (`complete = false`), so such declarations are held back and keep the AST path.

## Verification

`tir_mono_self_test.l`, over real interface bytes: an instance of a carried public generic with an `Acct` parameter calls `Lib::__lyric_checked_Acct`; the checker is in the output with its one asserted clause, verifies clean and is placed by `instancesByPackage`; a declaration over a generic invariant type is held back.
