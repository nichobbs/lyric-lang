# 2026-12-28: native reachability reads contract clauses (docs/70 phase 3c)

The native backend's reachability walk now reads each function's contract clauses, so it no longer runs the AST contract elaborator over the bundled standard library (D1595, #8613).
