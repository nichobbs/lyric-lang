# Four typed-IR builder site tables are keyed by node (#8613)

Follow-up to D1708 (docs/70 phase 3b, D1709). The record-arithmetic, record-copy,
invariant-construction and by-reference dot-call tables are keyed by `NodeId`
instead of by source span. No user-visible behaviour changes.
