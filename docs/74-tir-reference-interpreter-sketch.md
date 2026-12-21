# 74. A reference interpreter over TIR as a differential oracle

_Status: **Unbacked sketch** (2026-12). Extends docs/70 §11 (testing), answers
the backend divergences catalogued in docs/59 §3, §4 and §9.1, and is the
nearest practical step toward the backend assurance docs/15 §18.2 says Lyric
does not have. No decision-log entry yet. Q-ORACLE-001 to
Q-ORACLE-006 were answered by the project owner (2026-12-20) and are recorded
as decisions in §10; the pre-`mono` first input changed §3 and §9._

## 1. Why this exists

Three backends (MSIL, JVM, native) lower the same typed IR (`Lyric.Tir`,
docs/70 §6). Nothing in the repository says what a correct run of a program
is, except the three backends themselves. Two things follow.

1. **Parity is tested only where someone wrote an assertion.** The
   `*_self_test.l` suites run on `--target dotnet` and `--target jvm` and
   assert values written by hand (`bitwise_self_test.l`,
   `block_shadow_self_test.l`, `aspect_weave_self_test.l`, ...). A divergence
   in a construct no test names is found by a user. docs/59 lists the shape
   of what this misses: JVM pattern bindings that bypass lexical scope (§4.1),
   compound assignment on `String` and `Float` locals (§4.2), two
   representations of `Byte` (§4.3), MSIL signatures encoded by two
   different encoders (§3.1).
2. **The verifier's claim has no executable reference.** `lyric prove`
   proves facts about the source semantics of docs/01 and docs/08
   (docs/15 §18.1), then trusts the backends to implement them (§18.2).
   There is no program one can run that *is* those semantics, so there is
   nothing to compare a backend, or the VC generator's model, against.

The review of 2026-10 behind docs/70 named the same gap from the other side:
"when checker and backend disagree, nothing notices until the program runs".
docs/70 fixed that for the checker/backend boundary by making the IR typed
and verified. This sketch adds the second half: something that executes the
verified IR with no code generation at all.

## 2. Proposal

`Lyric.Tir.Interp`: a definitional interpreter over verified TIR. It is
deliberately small and slow, written from the language specification, not
from any backend, and it is the executable statement of the source semantics.

It has three uses, in this order of value:

1. **Differential oracle.** Run a program through the interpreter and through
   each backend; compare the observable behaviour (§5). Any difference is a
   bug in one of them, found without anyone writing an expected value.
2. **Fuzz target.** A seeded program generator over the supported fragment
   (§7) feeds the same comparison, finding divergences in constructs no
   test names.
3. **Reference for the verifier.** The VC generator's model of a construct
   can be checked against the interpreter on closed programs: if the
   interpreter evaluates `f(3)` to `7`, the generator's term for `f(3)` must
   not be provably `8`. This is future work (phase O6) and not needed for
   uses 1 and 2.

It is not a verified interpreter, not a fast one, and not a replacement for
the backends. It does not make a backend correct; it makes a backend's
disagreement with the specification visible.

## 3. Where it sits in the pipeline

TIR passes today (docs/70 §7.2): build, then the middle-end passes (`erase`,
`loops`, `propagate`, `contracts`, `mono`, `await_hoist`, `unsigned`) under
the `Lyric.Tir.Verify` check. The backends consume the result of the last.
All three backends lower from TIR only: native since D1073, the JVM since
D1125 and MSIL since D1510 and D1527, which deleted the AST body lowerings.
A divergence between backends is therefore a divergence in three lowerings of
one verified input, which is what makes a single interpreter of that input a
meaningful reference.

| Stage interpreted | Tests | Cost |
|---|---|---|
| After the last pass (what the backends read) | Every backend lowering. Does not test the passes. | No generics to evaluate (mono has run). Smallest interpreter. |
| Before `mono` | The monomorphizer as well, by comparing `interp(pre-mono)` with `interp(post-mono)`. docs/59 §5.2 is where this matters. | The interpreter must evaluate generics (type-passing or dictionary-free by-name instantiation). |
| Before all passes | Every pass. | Must also implement what the passes lower (`?`, loops, contracts). Largest. |

Decision (Q-ORACLE-001): the **first input is the TIR before `mono`**, so
generics are evaluated by the interpreter from the start. That makes the
interpreter larger at the outset, and it lets the first comparisons test the
monomorphizer (docs/59 §5.2) as well as the backends. The post-pass stage is
added second, and `interp(pre-mono) == interp(post-mono)` is then a test of
every pass between them.

## 4. Scope of v1

In: integer widths and `Bool`, `Char`, `String`, `Float` (`Double` today;
§6), records, unions, enums, tuples, distinct types and range subtypes,
`match` and patterns, loops, closures and captured state, `Option`/`Result`
and `?`, `panic`, `requires:`/`ensures:`/`invariant` as runtime checks (the
`debug` profile of docs/01 §2.1), `List`/`Map`/`slice` through the
standard library's own source where it is Lyric, and a small table of host
functions for the externs the corpus needs (console output, arithmetic,
string primitives).

Out: `async`, `spawn`, `scope`, protected types, FFI, aspects (woven away
before TIR), the UI hosts, reflection-like annotation readers, and anything
whose result depends on the host (time, randomness, file system, network).
A program that reaches an out-of-scope construct is reported as
"unsupported", never skipped silently, so the corpus's coverage is a number.

## 5. What is compared

The interpreter's *observable behaviour* is the pair of standard output
bytes and an outcome: normal exit with a code, or a panic naming its kind.
Panic text is normalised to the kind and the contract clause blamed
(docs/70 §10.2), since stack-trace text is a host artifact. Standard error
is compared only after that normalisation.

Everything else a backend does (allocation, boxing, field layout) is
unobservable by design and is not compared. A property the language
promises but a program cannot observe is not the oracle's job.

## 6. Semantics the interpreter must take a position on

- **Overflow.** `debug` semantics: an overflowing `+`, `-`, `*` panics
  (D163, docs/01 §2.1). The interpreter takes the profile as a parameter, so
  `release` wrap-around is a second configuration, as it is for the
  backends.
- **Float width.** `Float` is `double` on MSIL and native and 32-bit on the
  JVM since D-progress-464; docs/67 G1 makes it 32-bit everywhere. The
  interpreter is parameterised by the width and the comparison runs once per
  configuration, which turns the current inconsistency into a visible,
  tracked diff instead of a silent one.
- **Evaluation order.** Left to right with the argument rules of docs/01.
  `named_arg_eval_order_self_test.l` and
  `slice_compound_assign_eval_order_self_test.l` are the first two corpus
  entries.
- **Equality and hashing.** Structural equality as docs/01 defines it,
  including the NaN rule D1535 pins for generic records.
- **Iteration order.** `Map` iteration order is whatever the standard
  library specifies. If it specifies none, the comparison sorts, and the
  gap is a finding.

## 7. Where programs come from

1. **The existing self-tests.** Each `*_self_test.l` that stays inside the
   fragment becomes a differential test with its expected values ignored
   (they remain as assertions). This is free coverage.
2. **The worked examples** of docs/02 and the book's programs, as they stay
   inside the fragment.
3. **A generator.** A typed expression and statement generator over the
   fragment, deterministic from a logged seed, with an iteration count and
   a seed override in the environment, as `http_h2fuzz_tests.l` does
   (`LYRIC_H2_FUZZ_ITERS`, `LYRIC_H2_FUZZ_SEED`). It generates *well-typed
   programs*, so a failure is never "the program was invalid". The existing
   `jvm/fuzzer.l` shapes JVM method bodies and is not reusable here; the
   generator is new.
4. **Reduced reproducers** from bug reports, added as corpus entries.
5. **A spec-conformance corpus** (Q-ORACLE-006): programs whose expected
   results are written by hand from docs/01 and docs/08, never from the
   interpreter's or a backend's output, kept apart from the differential
   corpus and checked by the interpreter as assertions. It guards against
   the interpreter and the backends agreeing and both being wrong, which a
   differential corpus cannot see.

## 8. Relation to verification

This is not translation validation of the whole compiler, and it does not
shrink the backend entry in docs/15 §18.2 to nothing. It does three things
for it. It turns "tested for parity" (docs/59) into "compared with an
executable specification on a corpus and a seeded generator". It gives the
VC generator a second opinion on closed programs (phase O6). And it is the
prerequisite for anything stronger: a per-program translation check is the
same comparison run at build time instead of in CI, and a verified backend
needs a formal semantics to verify against, of which an executable one is
the first approximation.

The alternative that would remove the backend from the trusted base
(a verified compilation pipeline to machine code, as in the research
language compared in docs/07) is a research programme and is not planned.

## 9. Phases

| Phase | Deliverable | Done when |
|---|---|---|
| O0 | Interpreter core over pre-`mono` TIR: scalars, control flow, functions, generics (instantiation by type arguments at call time), panics, contracts. | `tir_interp_self_test.l` covers each construct; the arithmetic, control-flow and generic-function self-tests run. |
| O1 | Records, unions, enums, tuples, `match`, closures, `Option`/`Result`/`?`, generic records and unions. | The pattern, union, closure and generic-record self-tests run. |
| O2 | The standard library's Lyric source plus the per-kernel host-function tables (§10, Q-ORACLE-002). | `List`, `Map` and `String` programs run; every extern is in a table or reported unsupported. |
| O3 | The harness (`scripts/ci/tir-oracle.sh`): the corpus through the interpreter and each target, with a coverage report (programs run, programs unsupported and why). The corpus includes the spec-conformance corpus of §7 item 5. | CI fails on a divergence between the interpreter and a target, and on a spec-conformance program the interpreter fails. |
| O4 | The post-pass stage: the interpreter over the TIR the backends read, and the `interp(pre) == interp(post)` check. | Every pass between the two stages is covered by the corpus. |
| O5 | The generator, with a nightly long run. | The generator has found, or ruled out within budget, divergences in each of docs/59's classes. |
| O6 | VC generator cross-check on closed programs (§8). | Disagreements are reported as verifier bugs. |

An entry the interpreter cannot run is a listed gap with an issue, not an
exclusion.

## 10. Decisions (formerly open questions)

Answered by the project owner on 2026-12-20.

- **Q-ORACLE-001, the first input: the TIR before `mono`.** Generics are
  evaluated from phase O0 (§3, §9).
- **Q-ORACLE-002, the host-function table: next to each `_kernel/` file.**
  A new extern then forces a table entry where the audited boundary of
  docs/14 Decision F is already reviewed. An extern with no entry is reported
  unsupported.
- **Q-ORACLE-003, packaging: a separate package, outside the shipped
  compiler.** The interpreter has no use in a user build.
- **Q-ORACLE-004, nondeterminism: excluded from v1** (§4).
- **Q-ORACLE-005, shared code with the verifier: none.** The interpreter and
  the VC generator's expression translation are written independently, so the
  cross-check of phase O6 is a second opinion.
- **Q-ORACLE-006, a spec-conformance corpus: yes**, separate from the
  differential corpus (§7 item 5).

## 11. Non-goals

Speed, `async` and concurrency, FFI, a debugger or REPL built on it
(`Lyric.Repl` shells out to the compiler and is unrelated), and a proof that
the interpreter is correct.
