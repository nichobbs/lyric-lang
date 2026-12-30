# D1660: imported records with invariants over their own fields

Date: 2026-12-29
Refs: #10383, #8616 (docs/70 10.3)

Extends D1631 and D1633: an imported record with an `invariant:` is modelled when every clause uses only the
record's own fields and literals (from source), or has a source equivalent over `self` (from a package
interface). The invariant is then checked at construction and assumed for values, as for a record of the
proved package. A clause that names anything else of the record's package (a `val`, a function) keeps the
record unmodelled, since the name could bind to something else in the proved package.
