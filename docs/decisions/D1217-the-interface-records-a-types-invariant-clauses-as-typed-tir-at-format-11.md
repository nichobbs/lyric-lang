# D1217: the interface records a type's `invariant:` clauses as typed TIR at format 11 (docs/70 §9.2)

Status: accepted (docs/70 phase 6b part 2, slice 1: the codec and model; the producer is the next slice). Agreed with 3c part 12 (the consumer half is D1238, #9849) and requested by the coordinator so the interface format changes once.

- `IfDecl.invariants: Option[IfInvariants]` on a record, exposed record, protected or opaque type, and on the hidden types a carried body names. `IfInvariants { selfLocal, clauses: List[IfClause], complete: Bool, entries: List[TSymEntry] }`: a clause reads the value of the type (a protected type's receiver) as `XLocal` of one slot, written and read as slot 0, quantifier binders from slot 1 up, so the bytes do not depend on the builder's local numbering; `text` is the formatter's rendering; `complete` is false when a clause could not be recorded, so a consumer keeps the AST path for the type; `entries` are the declarations the clauses name.
- `None` is "unknown": every artifact of format 10 or older, and a type whose producer did not record them. A type that declares none has `Some` with no clauses and `complete = true`. A consumer never reads `None` as "no invariant" (D507's boundary checks must not be dropped).
- The declaring package does not export a checker; the consumer synthesises `__lyric_checked_T` from the clauses (3c part 12, D1238).
- This slice adds the model, the codec (`putInvariants`/`readInvariants`), the dump and the tests; no producer fills it yet, so every freshly built type reads `None` until the producer lands (record and opaque clauses are built where `buildInvariantClause` builds a protected type's today, `tir/build/build_expr.l`). Tracked on #8613.

Covered by `iface_self_test.l` (round trip, slot numbering independent of the builder's ids, older formats read `None`).
