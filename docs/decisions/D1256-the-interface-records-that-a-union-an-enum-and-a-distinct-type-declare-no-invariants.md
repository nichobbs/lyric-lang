# D1256: the interface records that a union, an enum and a distinct type declare no invariants (docs/70 phase 3c part 13)

**Status:** accepted; extends D1217 and D1250 (the interface records each type's `invariant:` clauses, format 11) and D1238/D1239 (the consumer's boundary checks of a carried generic).

## Decision

`planCarriedChecks` holds a carried declaration back when a type among its parameters or result is `TiUnknown`, a declaration whose interface entry has no `invariants` record (D1238). The producer (`buildPackageInvariants`) recorded entries only for records, exposed records, opaque and protected types, so every declaration whose signature named a generic union (`Box[T]`), an enum or a distinct type of a restored package was held back although these types cannot declare an `invariant:` clause (the grammar gives only records, opaque and protected types an `InvariantClause`). The restored-dependency fixture `unwrapOrBox(makeFull(42), 0)` over `pub union Box[T]` read `Box does not record its invariants`, stayed generic in the consumer (MSIL: "a call of a generic function", 0 of 2 AST specialisation copies with a Tir.Mono instance) and was the cause of the "0 of N" rows of the MSIL census.

The producer now records a complete, empty `IfInvariants` for each union, enum and distinct type, so the consumer reads "no clauses" instead of "unknown". The entry rides in the existing format 11 (`IfDecl.invariants` is written for any declaration), so no format bump and no change to a reader.

## Verification

`tir_mono_self_test.l` (a carried generic over a union, an enum and a distinct type, over real interface bytes: not held back, nothing unresolved, the instance is made) and the shapes e2e restored-dependency census.
