---
name: lyric-contracts
description: Write and prove Lyric contracts. Use when adding or fixing requires:, ensures:, invariant: or old() in Lyric code, choosing between @runtime_checked, @proof_required and @axiom, or reading the output of `lyric prove` (--json, --explain, V00xx diagnostics). Not for general Lyric syntax.
---

# Writing and proving Lyric contracts

Lyric checks contracts in one of two ways, chosen per package. This skill covers choosing, writing clauses the verifier can discharge, running the prove loop, and the rules that keep a green result honest. The authoritative text is in `book/chapters/08-contracts.md`, `17-runtime-verification.md`, `18-proofs.md` and `19-advanced-verification.md`, and `docs/15-phase-4-proof-plan.md`; this skill is the working summary.

## 1. Pick the level

| Annotation on `package` | What happens | Use when |
|---|---|---|
| `@runtime_checked` (default) | Clauses become runtime checks; a failure is a `Bug`. | Most code. Anything that touches I/O, `String` content, floats beyond `Double` equality, or a library without proofs. |
| `@proof_required` | `lyric prove` must discharge every clause. | Small, pure, high-value cores: arithmetic, state machines, invariants over records. |
| `@axiom` (on a function) | The contract is trusted, the body is not proved (it must have none). | A host boundary the verifier cannot see into. Last resort; see section 5. |

A `@proof_required` function may call only `@pure`, `@proof_required` or `@axiom` functions (`V0002`), and a `@proof_required` package may not import a `@runtime_checked` one (`V0001`).

Arithmetic: `@proof_required` defaults to checked arithmetic, so every `+ - *` carries an overflow obligation. Use `@proof_required(unbounded_arithmetic)` only when the type's range is not the concern, and say so in a comment (book 18.8).

## 2. Write clauses the verifier can decide

- Put the precondition in `requires:`, the promise in `ensures:`. `result` is the return value; `old(e)` is `e` at entry and is valid only in `ensures:`.
- Stay in the decidable fragment (book 19.5): linear integer arithmetic, comparisons, Boolean structure, record fields, `Option`/`Result` cases, `@pure` helpers.
- Quantifiers need a bounded domain (`V0006` otherwise): `forall (k: Int) where 0 <= k and k < n implies ...`.
- Every loop in a `@proof_required` function needs an `invariant:` (`V0005`). The invariant must hold on entry, be preserved by the body, and together with the exit condition imply what you need after the loop. Bound every variable it mentions from above and below, or an overflow obligation will fail.
- A `return`, `?`, `break` or `continue` inside a proved loop body fails closed (`V0026`). Restructure so the loop has one exit.
- A `Float` has no single proof sort across targets (`V0033`); use `Double` in proved code.

## 3. The prove loop

```sh
lyric prove path/to/file.l            # human output, exit code is the verdict
lyric prove --json path/to/file.l     # goals, diagnostics, summary, assumptions
lyric prove --explain --goal N file.l # the hypotheses and conclusion of goal N
```

`lyric prove` takes a file or `--manifest lyric.toml`. A file's directory is its package: put one example per directory, or two copies of a function name become `V0033` (declared more than once).

Read the output in this order:

1. **`summary`** (`total`, `discharged`, `unknown`, `counterexamples`). The only success is `discharged == total` with `unknown == 0` and `counterexamples == 0`. A non-zero exit code means the same thing.
2. **Each goal's `outcome`**: `discharged`, `counterexample` or `unknown`. `label` names the clause (`f$post` is a postcondition of `f`, `f$side` an assertion or overflow check inside it) and `line` and `col` locate it.
3. **A `counterexample`** (`V0008`): `model` holds concrete values of the inputs that violate the goal. Substitute them into the clause by hand. Usually the precondition is too weak (add a `requires:`, or tighten a range type), the postcondition is wrong, or an arithmetic goal needs a bound.
4. **An `unknown`** (`V0007`): the solver ran out of its time limit or left the decidable fragment. Simplify the clause, split the function, bound a quantifier, or move that function to `@runtime_checked`.
5. **`--explain --goal N`**: shows `hypotheses` (`h1`, `h2`, ...) and the `conclusion`. If a fact you expect is missing from the hypotheses, a callee's contract or an earlier `requires:` does not say it.
6. **`V0027`** (a `match` pattern the verifier does not model, such as a record or tuple pattern) and **`V0033`** (an obligation that cannot be translated faithfully, for example mixing `UInt` with `Int`): rewrite the code into a modelled form. They are not solved by adding clauses.

Fix, then re-run until `discharged == total`.

## 4. What not to do

- **Do not weaken a contract to get green.** Deleting the `ensures:` that fails, or loosening it to `true`, proves nothing. If the clause is wrong, say what is true; if the code is wrong, fix the code.
- **Do not add `@axiom` or `assume` to make a goal pass.** Either one makes the proof depend on a statement nobody checked. `assume` is allowed only inside `unsafe` under `@proof_required(unsafe_blocks_allowed)` (neither type-checks today, #10258), and `@axiom` only for a real host boundary, reviewed against `docs/17-axiom-audit.md`.
- **Do not use `--allow-unverified` as a fix.** It turns `V0007` from an error into a warning and the goal stays unproved.
- **Do not hide the gap.** After a green run, read `assumptions` in the `--json` output. It lists every `@axiom` function the proof called (`axiomCalls`), every `assume` (`assumes`, empty until `assume` type-checks, #10258) and whether `--allow-unverified` was used. Report what it lists. `docs/15-phase-4-proof-plan.md` section 18 states what a proof does and does not establish: partial correctness only (termination is not proved), under the stated numeric model, and not covering the solver, compiler or runtime.

## 5. Worked tasks

Both run against the real compiler in CI (`scripts/ci/lyric-contracts-skill-check.sh`), so the transcripts below cannot go stale.

### 5.1 A failing postcondition fixed by a precondition

`examples/precondition/before/main.l`:

```
pub func decrement(n: in Int): Int
  ensures: result >= 0
{
  n - 1
}
```

`lyric prove` reports `V0008` on the postcondition with the counterexample `n = 0` (`n - 1` is `-1`), and a second `V0008` on the subtraction with `n = -2147483648` (the overflow obligation of checked arithmetic). Both come from the same missing fact about `n`. The fix is a precondition (`examples/precondition/after/main.l`):

```
pub func decrement(n: in Int): Int
  requires: n >= 1
  ensures: result >= 0
```

`lyric prove` now reports `3/3 obligations discharged`. The caller, not the function, is now responsible for `n >= 1`, which is the point of a precondition.

### 5.2 A loop needs an invariant

`examples/loop/before/main.l` has a `while` with no `invariant:`. `lyric prove` stops with `V0005` and attempts no goal. `examples/loop/after/main.l` adds

```
  while i < n
    invariant: i >= 0 and i <= n
    invariant: total >= 0 and total <= i * 1000
```

and `lyric prove` reports `7/7 obligations discharged`. The second invariant is the one that does the work: it bounds `total` so the addition cannot overflow and the postcondition follows. Note that it is stated in terms of the loop counter, not the final result.
