# D1554 - There is no assume statement, and the assumptions report lists unsafe blocks

**Status:** accepted. Resolves the open item of D1545 and refines D1536 (issue #10258).

`assume(...)` was a name only the mode checker knew (V0009 required it to sit inside an `unsafe { }` block). No type checker rule, standard-library definition or verifier rule gave it a meaning, so it existed only in a program that declared its own `@axiom func assume`. The book already specifies the way to assume a fact: an `assert` at the end of an `unsafe { }` block, which D1545 made work.

## Decision

- `assume` is removed. A fact the prover cannot establish is assumed by writing `unsafe { assert(phi) }` under `@proof_required(unsafe_blocks_allowed)`, so the gap is declared at the package level and listed by the report. `unsafe` gives the same power with no new language surface.
- `V0009` is retired, not reused: its number stays reserved so an old diagnostic cannot change meaning. The LSP quick fix that wrapped an expression in `unsafe { }` for `V0009` is gone with it.
- D1536's `assumptions.assumes` is renamed `assumptions.unsafeBlocks`: it lists each `unsafe { }` block of a `@proof_required` function (`function`, `line`, `col`), which is all it can list. D1536 shipped hours earlier and no consumer reads the field, so the rename is a correction, not a compatibility break. The human line is `taken as given without proof: N @axiom call(s), M unsafe block(s) (see --json: assumptions)`.

## Not done

A runtime-checked `unsafe { assert(...) }` still runs its assertion as an ordinary assertion; only the verifier treats it as assumed.
