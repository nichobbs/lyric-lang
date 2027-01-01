# Four checker site tables are keyed by node (#8613)

Follow-up to D1708 (docs/70 phase 3b). The callee-position, generator-call,
empty-collection-constructor and silent-`TyError` tables of the checker are keyed
by `NodeId` instead of by source span, so two nodes that share a span no longer
share an entry. No user-visible behaviour changes.

Node numbering now also reaches record and opaque type invariants and fixture initialisers, which it had skipped.
Dependency-package expressions are not numbered, and the four tables ignore them.
