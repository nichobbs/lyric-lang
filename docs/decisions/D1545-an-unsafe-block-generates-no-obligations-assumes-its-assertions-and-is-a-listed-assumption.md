# D1545 - An unsafe block generates no obligations, assumes its assertions, and is a listed assumption

**Status:** accepted

Issue #10258. `unsafe { }` blocks were specified (docs/15 section 4.1, book 18.7) and checked by the mode checker, but a program using one never got past the type checker: the typed IR builder found no recorded type for a statement-position `unsafe` expression (I0002), and, once that was fixed, every backend refused the `XUnsafe` node it produced (I0004). `lyric prove` therefore never ran on a function with an `unsafe` block, and the verifier had no rule for one.

## Decision

- **Checker.** A block or `unsafe` expression in statement position records its type like any other expression (`typechecker_stmts.l`).
- **Typed IR.** `unsafe` has no run-time meaning, so the builder emits the plain block (`XBlock`) for it. `XUnsafe` stays in the IR data model and the interface encoding, and nothing produces it; no backend needs a case for it.
- **Verifier.** A statement-position `unsafe { ... }` that is followed by statements is walked in a scope of its own with its obligations dropped: no goal comes from the block, every fact it establishes (an `assert` above all) is assumed by the later statements, a binding of the block does not reach them, and an assignment in the block does. An `unsafe` block that is the last expression of its block is verified like an ordinary block, since its value is the block's.
- **Report.** `lyric prove --json` lists each `unsafe` block of a `@proof_required` function under `assumptions.assumes` (D1536), and the human line counts them. An `unsafe` block is the gap the book calls it, and the trusted-base statement (docs/15 section 18) was incomplete without it.

## What stays open

`assume(...)` is still not a name the standard library defines, so it exists only in a program that declares its own `@axiom func assume`. Whether to define it as an intrinsic (a Unit-typed checker name with a verifier rule that adds its argument as a hypothesis, and a run-time check under `@runtime_checked`) or remove it from the mode checker and docs/15 is a language decision, left on #10258. The book documents `assert` at the end of an `unsafe` block as the assumed fact, which `unsafe` now implements without it.
