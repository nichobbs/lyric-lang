# 2026-12-08: invariant boundary checks for carried generics (D1238)

A public generic specialised from a carried body now has the D507 entry and exit checks for the invariant types it takes or returns, through construction checkers the consumer writes from the clauses the interface records (format 11). Generic invariant types stay on the AST path until the producer records their clauses.
