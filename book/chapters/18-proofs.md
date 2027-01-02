# Proofs

`@runtime_checked` catches violations for the specific inputs the program runs with. `@proof_required` catches them for every possible input, before the program ever runs. The prover does not sample — it reasons over the entire input space and either discharges a contract obligation as universally true or produces a concrete counterexample demonstrating a case where it fails. This chapter covers Lyric's SMT-backed verification: how to annotate a module, run the verifier, read the output, and when the investment pays off.

The proof system is not a replacement for runtime checking. It is a different tool for a different class of problem. Most packages should stay `@runtime_checked`. The ones that benefit from `@proof_required` are the ones where you can articulate the correctness properties precisely, where the domain is arithmetic-heavy, and where a bug slipping through testing would be expensive enough to justify the additional discipline. If that sounds like the core of a financial system, that is because it usually is.

## §18.1 When to use `@proof_required`

The proof system discharges contracts by handing them to an SMT solver. That solver is very good at certain things and not at others. Understanding the fit helps you decide where the annotation belongs.

**Well-suited to `@proof_required`:**

- Domain cores with arithmetic invariants: balance arithmetic, conservation properties, range constraints on financial values. These sit squarely in the decidable fragment of linear integer arithmetic, which Z3 handles deterministically and quickly.
- Data structures with universally quantified correctness properties: a sorted set where every element satisfies an ordering invariant, a BST where left keys are smaller than the root. Z3 handles inductive datatypes with quantifiers over finite structure.
- Bounded computations with explicit loop invariants: when you can state what holds before and after each iteration, the wp calculus can verify the loop. The prover checks the invariant on entry, then reasons about an *arbitrary* iteration — every variable the loop assigns holds an unknown value satisfying the invariant and the condition — and checks that the body re-establishes the invariant. After the loop it knows only the invariant and that the condition is false, so the invariant must say everything the rest of the function needs.

**Less suited to `@proof_required`:**

- Code that calls I/O, databases, or network operations. These require `@axiom` boundaries, and every axiom you add is an assumption the prover takes on faith. A package that is mostly axioms provides limited proof value.
- Code with unbounded recursion and no termination argument. The VC generator needs a finite proof tree; diverging code produces obligations it cannot discharge.
- UI and orchestration layers. These tend to involve mutable state, async composition, and external dependencies — all of which push outside the fragment or require extensive axioms.

The pattern that works well in practice is the one from the banking example: `@proof_required` for the domain layer — `Money`, `Account`, `Transfer` — and `@runtime_checked` for everything else. The domain layer is arithmetic-heavy, has clear invariants, and is small enough that proof obligations are tractable. The application layer calls into the domain layer and gets the domain's guarantees for free, without itself needing to be verified.

::: sidebar
**Why per-module and not per-function?** D013 in the decision log captures this choice. Function-level verification opt-in sounds more flexible, but a verified function calling unverified helpers gives you nothing — the prover has to assume the helpers' postconditions rather than checking them. Per-module boundaries enforce the discipline that makes the proof meaningful. Every function in a `@proof_required` package is verified, and every callee it calls is either also verified or explicitly declared as an axiom.
:::

## §18.2 Annotating a module

Marking a package `@proof_required` is a single-line change:

```lyric
@proof_required
package Money

pub type Cents = Long range 0 ..= 1_000_000_000_00 derives Add, Sub, Compare

pub opaque type Amount @projectable {
  value: Cents
  invariant: value > 0
}

pub func make(c: in Cents): Result[Amount, ContractViolation]
  ensures: result.isOk implies result.value.value == c
{
  return if c > 0 then Ok(Amount(value = c))
                  else Err(ContractViolation("amount must be positive"))
}

pub func valueOf(a: in Amount): Cents
  ensures: result == a.value
{
  return a.value
}
```

The annotation makes `requires:` and `ensures:` clauses proof obligations as well as runtime checks. A range subtype such as `Cents` takes part too: the prover knows that every `Cents` parameter, field and callee result lies in `0 ..= 1_000_000_000_00`, and each `Cents.from(x)` is an obligation that `x` lies in that range, since `from` panics outside it. (`Cents.tryFrom(x)` returns an `Err` instead, so it carries no obligation.) `lyric prove` feeds them to the VC generator, which produces SMT formulae the solver must discharge, and fails on any it cannot. `lyric build` does not run the prover, so it still compiles every clause into a runtime check (a quantifier, which has no runtime form, is checked only by `lyric prove`); run `lyric prove` in CI to get the static guarantee.

There is one new constraint on your call graph: a `@proof_required` package may only call:

- Other `@proof_required` packages (whose contracts were already verified)
- Primitive operations built into the language (arithmetic, comparisons, constructors)
- `@axiom` extern boundaries (which are assumed rather than proved)

It may not call `@runtime_checked` code. If it did, the prover would have no basis for reasoning about what that code does — its contracts are checked at runtime, not in advance. The proof would be incomplete and therefore meaningless.

This restriction is detected at compile time. If you annotate a package `@proof_required` and it imports a `@runtime_checked` package, the compiler reports diagnostic `V0002` and tells you exactly which import violates the constraint. Your options are: mark the imported package `@proof_required` (if it can be verified), declare it behind an `@axiom` boundary, or move the calling code back to `@runtime_checked`.

::: note
**Note:** A `@runtime_checked` package can call a `@proof_required` package freely. The restriction is one-directional: proof-required code constrains its callees; runtime-checked code does not. Downstream packages benefit from a `@proof_required` domain layer without needing to adopt `@proof_required` themselves.
:::

## §18.3 Running `lyric prove`

A library that wants its callers to rely on its contracts builds with `lyric build --prove` (or `[build] prove = true` in `lyric.toml`). The build proves each package as `lyric prove` does, fails if an obligation does not hold, and records in the package interface which functions are *Proven*: every goal of the function's proof discharged, and every callee whose postcondition it assumes is Proven too (or an `@axiom`). A `@proof_required` caller in another package assumes an imported function's `ensures:` only when the function is Proven by the same verifier version as the caller's compiler, or is an `@axiom`; a library built without `--prove` is checked at run time and gives the caller's proof nothing to assume. The proof's hash covers the function's callees, so a callee that changes is no longer Proven for its callers until the library is built again with `--prove`. `--prove` needs z3 or cvc5 (`F0056` otherwise) and a project build (`F0057` on a single file).

Once you have annotated a module, run the verifier:

```sh
lyric prove money.l
```

`lyric prove` type-checks the program first, the way `lyric build` does, and proves nothing about a program the build rejects: a proof of an ill-typed program would mean nothing. A file is checked with its own package and the project packages it imports, in every project whose `lyric.toml` lists it, or alone when none does. The check is the build's for the flags you pass: `--target`, `--features`, `--no-default-features`, `--all-features` and `--define` work as they do for `lyric build`, so a package gated to the JVM is proved with `lyric prove --target jvm`. The check also runs the rewrites that target's build runs before its type check: the native build synthesises no `@stubbable` stubs, so `lyric prove --target native` rejects a program that uses one, as `lyric build --target native` does. When a checked package imports a dependency, the dependency must already be restored or built. On a type error `lyric prove` prints the type checker's diagnostics, says that no proof obligation was attempted, and exits 1:

```
money.l: error[T0032] 14:13: equality operands must have the same type (got Cents and Int)
prove: money.l fails the build's checks; no proof obligation was attempted
```

With `--json` the same diagnostics fill the document's `diagnostics` array, and `goals` is empty.

The proof is of what the build compiles for those flags. A package that keeps two versions of one function, one per feature or per target, proves the one the build picks:

```lyric
@cfg(feature = "wide")
pub func limit(): Int
  ensures: result == 1000
{
  1000
}

@cfg(not(feature = "wide"))
pub func limit(): Int
  ensures: result == 10
{
  10
}
```

`lyric prove` proves the second `limit`, and a caller sees `limit() == 10`; `lyric prove --features wide` proves the first, as `lyric build --features wide` compiles it.

Your editor proves under the same builds. The language server proves an open `@proof_required` file for the builds `lyric prove <file>` with no flags uses: `--target dotnet`, with the default features of every `lyric.toml` that lists the file. If your manifest says `default = ["wide"]`, the editor proves the first `limit`, and it marks the other one with an information note saying that no build compiles it. One difference remains: the editor does not stop at a type error the way `lyric prove` does, so it may show proof results for a file that `lyric prove` would refuse to prove.

Every function body the build compiles is proved, methods included: a method in a `record` body, a method in an `impl` block and an interface's default method are proved like functions, with `self` as their first parameter and a field named without `self.` read on `self`. Generic records work too: a field of a `Box[T]` is read at whatever `T` the value has, so `ensures: result == b.n` proves for a `func size[T](b: in Box[T])`, and `Box(n = 1, v = x)` is a `Box[Int]` whose `v` the proof knows. An `impl` method must also meet the `requires:` and `ensures:` of the interface method it implements. `lyric prove` reads the interface's clauses from source, whether it is declared in your package, the standard library or another package of your project. If it is declared in a dependency installed only as a compiled assembly, the verifier cannot see the clauses, so it reports `V0033` instead of proving the method against half of its contract.

When all obligations discharge:

```
money.l: @proof_required  3 goals  discharged (trivial discharger)
```

This output tells you the file, its verification level, how many goals the VC generator produced, and how they were discharged. "Trivial discharger" means the obligations fell within what the built-in syntactic solver could handle without invoking Z3.

When an obligation fails, the output names the goal and provides a counterexample:

```
transfer.l:12:3: error V0008: ensures (conservation) — proof failed
  counterexample:
    from.balance : Int = 100
    to.balance   : Int = 50
    amount       : Int = 0
  falsified conclusion: newFrom.balance + newTo.balance == 150
```

The counterexample is not arbitrary — it is a specific assignment of values to variables that makes the postcondition false. In this case, the solver found that if `amount = 0` and `debit` returns `Err`, the function returns early before binding `newFrom` and `newTo`, so the conservation property cannot hold. The counterexample tells you exactly what inputs expose the gap.

## §18.4 The Hoare call rule (accessible explanation)

The key mechanism that makes module-level proof tractable is the Hoare call rule. When the VC generator encounters a call to `debit(from, amount)` inside `execute`, it does not re-analyse `debit`'s body. It uses `debit`'s contract instead:

1. **Assert** `debit`'s `requires:` at the call site — confirm that the arguments satisfy `debit`'s precondition.
2. **Assume** `debit`'s `ensures:` after the call — treat the postcondition as an established fact for the rest of the analysis.

In both steps each parameter in the contract stands for the argument passed to it. A named argument goes to the parameter it names, whatever order the call writes it in (`debit(amount = a, from = acct)` binds `from` to `acct`), and a parameter the call leaves out stands for its default value.

Enums, and unions whose payloads are integers, `Bool`, `String`, `Double`, other such types, records with no `var` field made of them, `Option`, `Result`, instantiations of generic records and unions over these, or the union itself at its own type parameters, are proved with their cases: `requires: c != Colour.Red` holds for a call passing `Colour.Green` and fails for one passing `Colour.Red`, whether the function is in your file or in a package you import. Write a case as `Colour.Red` (or `Lib.Colour.Red`), or bare as `Red` when no other type in scope has a case of that name. A `match` over one of these values is followed case by case. A generic union is proved the same way where its type arguments are known (from a value's type or a construction's payload). The cases of a union carrying a `Float`, a sequence or a record that can be changed in place are not modelled yet, so an obligation that depends on one is not proved.

When a package declares two functions of one name with different numbers of parameters, a call reaches the one that takes exactly the arguments it passes. If that function is in another file of the package, or the call would reach one only by filling in default arguments, the call is not resolved, and the proof reports `V0033` there instead of guessing.

The same rule covers any `requires:` the proof cannot apply. A function in another file of your package is applied by its contract, like an imported one. A function with a `requires:` that the verifier cannot apply (an `inout` parameter, a record parameter, several functions sharing the name, `unwrapOption`) makes the call `V0033`: the precondition is never skipped.

A method call works the same way when the file declares the function it runs: `acct.withdraw(n)` on an `Account` reaches `func Account.withdraw(a: in Account, n: in Int)`, with `acct` as its first argument. Each such call has a result of its own, so `acct.next() == acct.next()` is provable only if the contract says so (or the method is `@pure`). A method the file does not declare is an unknown function of its receiver and arguments: the same call twice gives the same value, and nothing else is known about it. An argument passed to an `out` or `inout` parameter holds a new value after the call; in the callee's `ensures:` the parameter means its final value and `old(p)` the value passed in.

A record with a `var` field can be written by any code that reaches it, so after a call the proof no longer knows the value of any binding that holds one, whether or not you passed it. Only constructors, `assert`, `old` and `@pure` functions are exempt. To keep a fact, state it in the callee's `ensures:` (which, like an `inout` parameter's, speaks of the value after the call) or mark the callee `@pure`.

A `match` is modelled arm by arm when its patterns are `_`, literals, bindings, `Some`, `None`, `Ok`, `Err`, or a case of a union or enum whose cases are modelled (with an optional guard). The cases of other unions are not modelled. A bare name like `case Other` or `case Err` is a case, not a binding, whenever the compiler would read it as one: `Some`, `None`, `Ok` and `Err` always are, and so is any case of a union or enum your file, your package or its imports declare. Such an arm gets warning `V0027`. Its body is still checked, but the match's value is unknown to the proof, so an obligation that depends on it is reported as error `V0027` and is not proved, rather than proved with the arm left out. Write the contract over values the verifier can follow, or keep the match out of it.

This is the deal: you prove each function independently, and at call sites you trust what you proved. The proof for `execute` does not need to know how `debit` works internally; it only needs to know what `debit` promises.

To see this in action, let us trace through the conservation property proof step by step. The goal is to verify that `execute`'s postcondition holds:

```lyric
ensures: result.isOk implies {
  val (newFrom, newTo) = result.value
  newFrom.balance + newTo.balance == from.balance + to.balance
}
```

The function's body calls `debit` and then `credit`. The VC generator works backwards through the body using the weakest-precondition calculus. At the `debit` call site:

- It checks `debit`'s precondition. (In the full example there is none beyond the implicit range constraints, which the type system already guarantees.)
- It then assumes `debit`'s postcondition:
  ```
  result.isOk implies result.value.balance == from.balance - amountValue(amount)
  ```

Similarly at the `credit` call site, it assumes:
  ```
  result.isOk implies result.value.balance == to.balance + amountValue(amount)
  ```

Now the VC generator has two assumed facts. The conservation property — `newFrom.balance + newTo.balance == from.balance + to.balance` — follows from these two facts by linear arithmetic substitution:

```
newFrom.balance + newTo.balance
  = (from.balance - amountValue(amount)) + (to.balance + amountValue(amount))
  = from.balance + to.balance
```

Z3 discharges this in milliseconds. The entire proof never opened `debit`'s body or `credit`'s body; it used their contracts as black-box specifications. This is why contracts on callees must be strong enough to let their callers reason about them — a `debit` with no postcondition, or a postcondition that does not mention the balance, would leave the VC generator with no facts to work from, and the conservation goal would remain unproven.

## §18.5 `lyric prove --explain` and `--json`

When a proof succeeds or fails, you can inspect the underlying goal in more detail.

**`--explain --goal N`** shows the Lyric-VC IR for goal N — the hypotheses available at the discharge point and the conclusion that must follow from them:

```lyric
@proof_required
package AxDemo

@axiom
func hostAbs(n: in Int): Int
  ensures: result >= 0

func useAbs(n: in Int): Int
  ensures: result >= 0
{
  hostAbs(n)
}
```

```sh
lyric prove --explain --goal 0 abs_use.l
```

The output for `useAbs`, which calls the `@axiom` function `hostAbs`, is:

```
Goal 0: useAbs$post
  kind:   postcondition of useAbs
  origin: <span>
  symbols:
  fun hostAbs(Int): Int
  hypotheses:
    h1: (-2147483648) <= n
    h2: n <= 2147483647
    h3: true
    h4: hostAbs!result!1(n) >= 0
    h5: (-2147483648) <= hostAbs!result!1(n)
    h6: hostAbs!result!1(n) <= 2147483647
  conclusion:
    hostAbs!result!1(n) >= 0
```

The hypotheses are the assembled proof context: the parameter ranges (`h1`, `h2`), the callee postcondition substituted at the call site (`h4`, where `hostAbs!result!1(n)` stands for the callee's result at that call) and the range of the result (`h5`, `h6`). The conclusion is what must follow from them. Reading this output tells you whether the right facts are present: if a postcondition is not discharging, check that the callee's `ensures:` fact appears among the hypotheses. If it is absent, the callee's contract is missing. Here the discharge rests on `h4`, which comes from an `@axiom`, so the proof is only as good as that axiom (see §18.9).

**`--json`** emits machine-readable structured output, designed for CI integration:

```sh
lyric prove --json abs_use.l
```

Output:

```json
{
  "file": "abs_use.l",
  "level": "@proof_required",
  "goals": [
    {
      "index": 0,
      "label": "useAbs$post",
      "kind": "postcondition of useAbs",
      "line": 8,
      "col": 1,
      "outcome": "discharged",
      "model": null,
      "smtPath": null,
      "suggestions": []
    }
  ],
  "diagnostics": [],
  "summary": { "total": 1, "discharged": 1, "unknown": 0, "counterexamples": 0 },
  "assumptions": {
    "axiomCalls": [
      {"caller": "useAbs", "callee": "hostAbs", "line": 11, "col": 3}
    ],
    "unsafeBlocks": [],
    "allowUnverified": false
  }
}
```

Each diagnostic object carries `code`, `severity`, `message`, `line`, `col`, and the `file` it is in. The `outcome` field is `"discharged"`, `"counterexample"`, or `"unknown"`. A CI gate that fails if `counterexamples > 0` or `unknown > 0` ensures that every proof obligation is affirmatively discharged before a merge. The `assumptions` object lists what the proof takes as given: every `@axiom` call, every `unsafe` block and whether `--allow-unverified` was passed. A gate can fail on a non-empty `axiomCalls` to keep axioms out of a package. The `"model"` field, when present, contains the counterexample bindings in the same format the human-readable output shows.

To see what the solver was asked, add `--proof-dir <dir>`: `lyric prove` writes each obligation's SMT-LIB query to `<dir>/<n>-<label>.smt2` (`<n>` is the goal's `index`), after removing the queries an earlier run left there, and sets its `smtPath`. You can run a query through `z3` or `cvc5` yourself, edit it, or attach it to a bug report. To read the queries and the solver's answers in the terminal instead, add `--verbose`: after the diagnostics, each obligation gets a line `goal <n>: <label> (<kind>) at <line>:<col>: <outcome> [z3]`, followed by its query and the solver's raw response (`unsat`, or `sat` and a model), indented under `;;` headings. A goal the built-in trivial discharger settles has no response, and says so. The checks that each `requires:` clause can be met (behind `V0035`/`V0036`) follow, as `precondition check:` blocks. `--verbose` cannot be combined with `--json`; with `--explain --goal N` it adds that goal's query and response after the explanation.

## §18.6 `@axiom` boundaries in `@proof_required` packages

Not everything a domain package needs is itself provable. I/O, clocks, database operations, and .NET BCL calls live outside the decidable fragment. The `@axiom` boundary is the mechanism for bringing them in.

An extern declaration with `@axiom` tells the prover: "treat this function's contract as a fact without asking for a proof of the body." The prover then uses the contract at call sites exactly as it uses any other callee's contract — asserting the `requires:` and assuming the `ensures:`.

```lyric
@axiom("System.Math.Abs contract — documented in BCL spec")
extern func mathAbs(n: in Int): Int
  ensures: result >= 0
  ensures: result == n or result == -n
```

A `@proof_required` package that calls this function gets to assume `result >= 0` and `result == n or result == -n` after every call, without the prover ever looking at `System.Math.Abs`'s implementation.

The cost of this convenience is clear: a wrong axiom produces a wrong proof. If `mathAbs` actually returned a negative number in some edge case, and the proof relied on `result >= 0`, the proof would be unsound. The program would be certified as correct when it is not.

This is why axiom boundaries are socially heavyweight in Lyric. Every `@axiom` line is recorded in the package's interface and shows in code review diffs. The decision log (D013) frames them as "explicit trust" — you are declaring that you trust this contract enough to stake the correctness of your proof on it. That declaration should be deliberate and reviewable.

The practical rule: keep axiom blocks small and tied to well-documented external specifications (BCL contracts, RFC-specified network protocols). Do not axiom away your own code.

## §18.7 `@proof_required(unsafe_blocks_allowed)`

Occasionally a function inside a `@proof_required` package makes a call the prover cannot reason about, and the `@axiom` pattern is not appropriate because the function is not an extern boundary — it is internal code with complex behavior. The escape hatch is `unsafe { }`:

```lyric
@proof_required(unsafe_blocks_allowed)
package Transfer

pub func executeWithAudit(
  from: in Account,
  to: in Account,
  amount: in Amount
): Result[(Account, Account), TransferError]
  requires: from.id != to.id
  ensures: result.isOk implies {
    val (newFrom, newTo) = result.value
    newFrom.balance + newTo.balance == from.balance + to.balance
  }
{
  unsafe {
    val logged = AuditLog.record(from.id, to.id, amount)
    assert(logged.isOk)
  }
  return execute(from, to, amount)
}
```

Inside an `unsafe { }` block, the prover generates no obligations. The `assert(logged.isOk)` at the end of the block becomes an *assumed* fact for the rest of the function — the prover treats it as if it were a proved hypothesis. The block is its own scope: `logged` is not visible after it, but an assignment to a variable declared outside it is, and the assertion may mention the block's own bindings. An `unsafe` block that is the last expression of its block, so that it gives the block's value, is verified like an ordinary block. If the assertion is wrong at runtime, the program will produce a bug; but the proof of the surrounding code can proceed.

Use `unsafe { }` sparingly and document the manual justification. Every `unsafe` block is a gap in the proof. The `(unsafe_blocks_allowed)` annotation forces you to declare the gap at the package level rather than hiding it inside a function body — anyone reading the package annotation knows to look for the blocks.

::: sidebar
**What is Z3?** Z3 is an SMT (Satisfiability Modulo Theories) solver built by Microsoft Research. Given a formula in a supported theory, Z3 can prove it always true, prove it sometimes false (producing a counterexample), or report `unknown` when the formula is outside what it can decide. Lyric feeds it the verification conditions generated from your contracts. You do not need to understand SMT theory to use `lyric prove` — the VC generator handles the translation — but it helps to know that Z3 works with decidable fragments (linear arithmetic, algebraic datatypes, finite quantifiers, bit vectors) and struggles outside those fragments. When Z3 reports `unknown`, it is telling you the formula is in territory it cannot decide, not that the formula is false. Chapter 19 covers the decidable fragment and what to do at its edges.
:::

## §18.8 Checked arithmetic (`@proof_required` vs `@proof_required(unbounded_arithmetic)`)

Financial code has a particular concern: arithmetic operations that overflow silently. On 64-bit integers, `Long.max + 1` wraps around and becomes a large negative number, which can corrupt a balance.

By default, `@proof_required` (and its explicit synonym `@proof_required(checked_arithmetic)`) adds an overflow VC to every arithmetic operation in the package (D415):

```lyric
@proof_required
package Account

pub func credit(a: in Account, amount: in Amount): Result[Account, AccountError]
  ensures: result.isOk implies result.value.balance == a.balance + amountValue(amount)
{
  val v = amountValue(amount)
  if a.balance + v > 1_000_000_000_00 {
    return Err(OverflowError)
  }
  return Ok(a.copy(balance = a.balance + v))
}
```

With checked arithmetic, the expression `a.balance + v` inside the `if` condition generates an additional goal: prove that the addition does not overflow `Long.max`. The bound is the operand's own width: an `SByte` sum must stay within `SByte.max` (127), a `Short` sum within `Short.max` (32,767), an `Int` sum within `Int.max` (2,147,483,647), a `Long` sum within `Long.max`, and an unsigned one (`Byte`, `UShort`, `UInt`, `ULong`) must not wrap. Because `a.balance` is of type `Cents` (range `0 ..= 1_000_000_000_00`) and `v` is also `Cents`, the sum is at most `2_000_000_000_00`, which is well within `Long.max`. Z3 discharges the overflow VC automatically.

`lyric prove` does not depend on the build profile. It reasons as a debug build behaves: an overflow panics rather than producing a value. With checked arithmetic (the default for `@proof_required`), overflow is ruled out altogether, so the proof holds whichever profile (`debug` or `release`) the program is built with. If a package explicitly opts out with `@proof_required(unbounded_arithmetic)`, the body's signed arithmetic is modelled as mathematical unbounded integers, so the proof covers only the executions that do not overflow, and a release build, where the same operation wraps, is outside it. In either mode an `SByte`, `Short`, `Int`, or `Long` parameter or callee result is known to lie within its declared bit-width range.

Checked arithmetic is the default for `@proof_required` because silent release-mode wraparound can otherwise violate an `ensures:` clause that was "proved" over unbounded integers. Packages that intentionally reason over mathematical integers without bounded-width obligations can opt out with `@proof_required(unbounded_arithmetic)`.

## §18.9 What a proof trusts

A discharged goal is a statement about your source code, under assumptions. Knowing the assumptions is part of using `lyric prove` honestly.

**Components you trust.** The SMT solver (`z3`, or `cvc5` when `z3` is not installed) is trusted to answer correctly: the verifier does not check a proof certificate. The verifier's own translation from Lyric into the proof logic is trusted too, as are the type checker, the mode checker and the aspect weaver (the proof is of the woven body). The compiler backends and the runtime are not part of the proof. A miscompile or a kernel bug can still break a property that `lyric prove` discharged, which is why a `@proof_required` module keeps its runtime contract checks in every build.

**Assumptions a proof can carry.**

- Every `@axiom` function a proved function calls: its `ensures:` is assumed, its body is never proved (§18.6).
- Every imported function whose postcondition the proof assumes. A `@proof_required` caller assumes it only when the function is Proven by the same verifier version or is an `@axiom`.
- Every `unsafe { ... }` block: the facts its assertions state are assumed for the code after it (§18.7).
- The numeric model: a signed integer is assumed to be within its bit width, and `@proof_required(unbounded_arithmetic)` drops overflow as an obligation (§18.8).
- Any goal you let through with `--allow-unverified`: the run exits 0, but the goal is not proved.

`lyric prove --json` lists, under `assumptions`, the `@axiom` functions the file's `@proof_required` functions call, its `unsafe` blocks (`unsafeBlocks`) and whether `--allow-unverified` was given, so a CI gate can fail a build that starts relying on a new axiom. It does not yet list the imported postconditions a proof assumes or the numeric model.

**What a proof does not cover.** Termination, timing, stack and heap exhaustion, the behaviour of the machine and operating system, interleavings between tasks, and any package built without proofs. The full statement, with the diagnostics that make the verifier fail closed, is `docs/15-phase-4-proof-plan.md` §18.

## §18.10 A skill for AI assistants

The repository ships an Agent Skill, `skills/lyric-contracts/`, that packages this chapter and chapters 8, 17 and 19 for a coding assistant: choosing a verification level, writing clauses the verifier can decide, the prove loop and what each diagnostic asks you to do, and the rules that keep a green result honest (do not weaken a contract, add `@axiom` or `assume`, or use `--allow-unverified` to make a goal pass; read the `assumptions` object). Copy the directory into your tool's skills folder. Its two worked tasks, a failing postcondition fixed by a precondition and a loop that needs an invariant, run against `lyric prove` in CI, so its commands and diagnostic codes are checked against the compiler.

## Exercises

1. Create a package with `func divide(n: in Int, d: in Int): Int requires: d != 0 ensures: result * d + (n % d) == n` and mark it `@proof_required`. Run `lyric prove`. What goals does the verifier produce? Are they discharged by the trivial discharger or does Z3 engage? One goal fails: every integer `/` and `%` must have a non-zero divisor, and a signed one must also never divide the type's minimum by `-1`, which traps at runtime in every build profile. Strengthen the precondition until it discharges.

2. Remove the `ensures:` clause from `debit` in the banking example, leaving `credit`'s postcondition in place. Mark `Transfer` `@proof_required` and try to prove `execute`'s conservation postcondition. What does the verifier report? What is missing from the hypothesis set in `--explain` output?

3. Work through the conservation proof step by step: start with `@proof_required` packages but no postconditions on `debit` and `credit`. Run `lyric prove --json` and capture the counterexample. Add `debit`'s postcondition, run again. Add `credit`'s, run again. Describe the progression.

4. Run `lyric prove --explain --goal 0` on the passing transfer proof. List the hypotheses shown. Which hypothesis corresponds to `debit`'s postcondition? Which to the `Account` range invariant? Which to the `requires:` precondition on `execute`?

5. Mark a module `@proof_required` that imports a `@runtime_checked` package. What diagnostic code does the compiler report? What are the two paths to resolve it — modifying the import target or adding an axiom boundary — and what does each commit you to?
