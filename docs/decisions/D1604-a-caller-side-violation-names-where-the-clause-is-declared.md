# D1604: a caller-side violation names where the clause is declared (docs/70 §10.2)

Status: accepted; implemented. Completes D1600's message for the clauses the caller checks.

The message of a violation found at the caller is the clause as written, then `, declared at <package>/<file>:<line>`, then the caller's site. The file is its name only, for reproducible output. The call rewrite adds the declaration site to the callee's precondition entry, whose clauses keep their source lines.
