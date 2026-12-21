# 75. Termination and panic-freedom as contracts

_Status: **Unbacked sketch** (2026-12). Records the audit of `decreases:` in D1537 and designs the two obligations the Rattle comparison (docs/07) pointed at: termination of recursion and loops, and absence of a reachable panic. Extends docs/15 (verifier) and docs/08 (contract semantics). Open questions Q-TERM-001 to Q-TERM-006 are in section 8._

## 1. Where Lyric stands

D1537 has the audit. In short: `decreases:` and `raises:` are in the grammar's reserved list, the AST has a `CCDecreases` case, and the type checker, formatter and mode checker handle it, but the parser never produces it, so writing it is a syntax error. The verifier proves partial correctness: a `discharged` goal says "if the function returns, the postcondition holds" (docs/15 section 18.1). Two things follow that a user cannot currently state or check:

- **Termination.** A recursive function or loop that never ends satisfies every postcondition vacuously.
- **Panics.** Lyric has one failure channel for bugs (docs/01 error handling): a failed contract, an out-of-range value, a checked-arithmetic overflow, an index out of range, `unwrap()` on `Err`, a failed `assert`. The verifier proves some of these as side effects of other obligations (a range type's bounds, the width obligation of `checked_arithmetic`, docs/15 section 10); there is no way to ask "can this function panic?" and get one answer.

Rattle's contracts name system calls and whether a function may panic or diverge, and its README lists an effect system as an open question. Lyric should not copy the surface; it should say which of the two properties it can prove with what it already has.

## 2. Termination

### 2.1 Clause

```
func gcd(a: in Int, b: in Int): Int
  requires: a >= 0 and b >= 0
  decreases: b
{
  if b == 0 { a } else { gcd(b, a % b) }
}
```

`decreases: e` names a measure `e` over the parameters. The type checker already requires an integer type (`T0132`); the proposal also admits a tuple of integers compared lexicographically (Q-TERM-002).

### 2.2 Obligations (`@proof_required` only)

For each direct call from `f` to `f` (and for each strongly connected component of the call graph, to each member, with one measure per function):

1. **Bounded below:** under the call's path condition, `e >= 0` at entry (a hypothesis from `requires:` or a new goal).
2. **Strictly smaller:** `e[args/params] < e` at the call site, under the path condition.

For a loop, the measure is written on the loop (`decreases: e` beside `invariant:`, V0005's neighbour) and the obligations are that `e >= 0` holds at the head under the invariant and that `e` at the back edge is below `e` at the head.

Mutual recursion across packages needs the callee's measure in the package interface (docs/70 phase 5). Until then a call into an imported function that is not marked terminating is an assumption of the proof and appears in the `assumptions` object (D1536) as `terminationAssumed`.

### 2.3 Soundness note

A measure over `Int` under `unbounded_arithmetic` is a sound well-founded order only over the non-negative integers; under `checked_arithmetic` a measure that wraps is a panic, not a decrease, so the strictly-smaller goal carries the width obligation. Both need to be said in docs/15 section 10 when the feature lands.

## 3. Panic-freedom

### 3.1 What exists

Lyric already derives goals for the following (to be confirmed against the verifier by phase T0, since this section must not claim more than `lyric prove` checks): a range subtype's bounds at construction and assignment, the width obligation of `+ - *` under `checked_arithmetic`, `requires:` of every callee at each call (the Hoare call rule, docs/15 section 6), loop invariants on entry and preservation. Division and remainder by zero, index bounds on `slice`/`List`, `unwrap()` on a value not known to be `Ok`/`Some`, and `assert` are the panic sources to audit.

### 3.2 Clause

```
func head(xs: in slice[Int]): Int
  requires: xs.length > 0
  panics: never
{
  xs[0]
}
```

`panics: never` asks the verifier for one extra goal class: every panic source in the body (and in every callee that is not itself `panics: never`) is unreachable under the function's `requires:`. A callee without the clause is treated by its contract: its `requires:` is a goal at the call site, as today, and any panic source inside it is its own concern; the clause then says "this function, assuming its callees meet their stated preconditions, cannot fail on its own account" (Q-TERM-003 is whether that is the right reading or whether it must be transitive).

The aggregation is the value: a library author states `panics: never` once and the goals are named and reported together (`lyric prove --json` gains a `kind` such as `"panic-freedom: index"`), instead of a reader inferring it from the union of unrelated obligations.

### 3.3 What it is not

It does not make `Bug`s recoverable and does not add `raises:`. Docs/01's position (recoverable errors in the return type, bugs uniform) is unchanged.

## 4. Effects

Last, and only if 2 and 3 land. docs/65's `@pure`/`@io` classification is a call-graph rule (`V0002`, the layers), not a contract. Generalising it to "this function performs no I/O" as a clause would overlap `@pure`; the useful extension is a **capability list** on `@io` for the plugin sandbox (docs/69), where the capabilities are already typed. That is a docs/69 question, not a verifier one, and is left there.

## 5. Phases

| Phase | Deliverable | Done when |
|---|---|---|
| T0 | Audit which panic sources have goals today, listed in docs/15 with the test that pins each. A parse diagnostic naming `decreases:` and `raises:` as reserved, replacing the `P0040` cascade, and a `testdata/reject/` entry. | The list is in docs/15; the reject corpus has the entry. |
| T1 | `decreases:` on functions: parser, formatter (arms exist), obligations 2.2 for direct and mutual recursion in one package. docs/01, grammar, book 18, both targets for the runtime side (see 6). | A recursive example proves; the same with a wrong measure is refuted with a counterexample. |
| T2 | `decreases:` on loops. | `while` and `for` examples. |
| T3 | `panics: never` for the sources T0 found proved, with goal kinds in `--json`. | A function with an unguarded index is refuted; its guarded twin proves. |
| T4 | Cross-package: measures and `panics: never` in the package interface (docs/70 phase 5). | An imported terminating function is no longer an assumption. |

## 6. Runtime

`@runtime_checked` code cannot check termination. A debug-profile check that the measure strictly decreases at each recursive call is possible and cheap (compare on entry and at the call); it would turn a non-decreasing measure into a `Bug` instead of a stack overflow. Whether that check is worth shipping is Q-TERM-004. `panics: never` has no runtime form: it is a claim about the absence of failures and the failures themselves are the check.

## 7. Cost

Each phase changes the language, so each needs a decision entry, the grammar, docs/01, the book and tests on every target the construct reaches, per CLAUDE.md. T1 alone touches the parser, type checker (`T0132` and the new mutual-recursion check), elaborator (if a runtime check ships), verifier (`vcgen_contracts.l` already finds contract-call cycles and is the starting point) and the formatter.

## 8. Open questions

- **Q-TERM-001.** Is `decreases:` on the function or on each recursive call? Function is simpler and matches Dafny and Why3; call-site is more flexible for non-structural recursion.
- **Q-TERM-002.** Lexicographic tuples from the start, or integers only in T1?
- **Q-TERM-003.** Is `panics: never` transitive through callees without the clause?
- **Q-TERM-004.** A runtime measure check in `@runtime_checked` debug builds: ship, or leave termination proof-only?
- **Q-TERM-005.** Do generators and `async` functions get a termination meaning (a generator that yields forever is productive, not divergent)?
- **Q-TERM-006.** Should a package-level attribute, as for `checked_arithmetic`, make `panics: never` the default for `@proof_required` functions?
