# D1537 - `decreases:` is reserved and not parsed; termination stays unproved until docs/75 phase T1

**Status:** accepted

The Rattle comparison (docs/07) prompted an audit of what Lyric can say about termination and panics (issue #10251). The finding is that the `decreases:` contract clause, which the language reference and the grammar name, is not accepted by the self-hosted parser at all.

## Audit

- `Lyric.Parser` has a `CCDecreases` case in `ContractClause` (`parser_ast.l`) but nothing constructs it: `parseContractClauseOptInner` (`parser_items.l`) handles `requires:`, `ensures:` and `when:` only, so a `decreases:` line is a syntax error (a run of `P0040` "expected an item declaration" diagnostics, one per token, with no mention of `decreases`). The grammar form `where decreases: ...` (`docs/grammar.ebnf`) is rejected the same way.
- The consumers of the case are therefore unreachable today: the `T0132` measure-must-be-an-integer check (`typechecker_stmts.l`), the `old()` placement check (`typechecker_old.l`), the formatter arms (`fmt_core.l`), `ast_map.l`, the alias rewriter and the mode checker's quantifier walk. D-progress-0991 already says the parser "does not yet produce" the clause for functions.
- The contract elaborator ignores the clause, the verifier has no termination obligation, and `lyric prove` states partial correctness only (docs/15 sections 1 and 18.4). Nothing at runtime checks a measure.
- `raises:` is in the same position: reserved in the grammar, not parsed, and the language reference says there is no `raises:` clause (docs/01, error handling).

## Decision

1. **`decreases:` and `raises:` are reserved words of the contract grammar, not features.** The documents that implied otherwise are corrected in the same change: the language reference's lists of clauses that may contain quantifiers and `old()` no longer name `decreases:`; the grammar comment says the clause is not parsed; docs/15 section 18.4 says an unproved termination claim cannot be written down either.
2. **Termination proofs are wanted, as obligations over a measure** (option (a) of the issue), and are designed in docs/75 together with the panic-freedom clause. The dead AST and checker arms stay because that work uses them; they are not removed to be re-added.
3. **Until docs/75 phase T1 lands, the compiler must say so.** T1's first deliverable is a parse diagnostic that names `decreases:` and `raises:` as reserved instead of the `P0040` cascade, with a `reject/` corpus entry (docs/70 phase 1's `testdata/reject/` precedent).
4. **No effect annotation beyond `@pure`/`@io` is introduced** (step 4 of the issue); docs/75 records why it is last.

## Consequences

- No behaviour changes in this decision. The audit's value is that "Lyric has `decreases:`" can no longer be inferred from the documents.
- Phase T1 and later change the language and each need their own entry, the grammar, docs/01, the book and tests on both targets, as the issue requires.
