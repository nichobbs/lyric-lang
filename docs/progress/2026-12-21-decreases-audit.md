# 2026-12-21: `decreases:` audit and termination design

Issue #10251, step 1 to 3. The audit found that the self-hosted parser never produces a `decreases:` clause (and not `raises:`): the AST case and its type-checker, formatter and mode-checker arms are unreachable, and writing the clause is a syntax error with a `P0040` cascade. D1537 records the finding and the decision to reserve both names; docs/01 (clause lists), `docs/grammar.ebnf` (comments) and docs/15 section 18.4 are corrected. docs/75 is the design note for termination obligations and `panics: never`, with phases T0 to T4 and open questions Q-TERM-001 to 006.

No compiler behaviour changed. The next code step is docs/75 phase T0: a parse diagnostic that names the reserved clauses.
