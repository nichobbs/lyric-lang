# MSIL typed-IR lowering: `Int` range checks (docs/70 phase 4c part 14, D1254)

A value checked against an inline `Int` range type lowers from TIR with the AST path's `RangeViolated: <subject> must be in <type>` panic text, the subject coming from the checker's range-check sites like the JVM lowering. `never_refined.l` no longer needs a fallback; the new `range_check.l` fixture pins the panic.
