# Contracts

A function's name and type signature tell you what it takes and what it returns. Its contract tells you what must be true before it runs, and what it promises will be true when it returns. Lyric builds contracts into the language as first-class constructs — not comments, not docstrings, but code that the compiler checks. You write them alongside the function they describe, the tooling includes them in generated documentation, and the proof system (when you want it) can verify them statically. Contracts are the language's answer to the question every reader of unfamiliar code eventually asks: "what is this function actually allowed to receive?"

The concept is not new — Eiffel called it design by contract in the 1980s, Ada/SPARK uses it for safety-critical software today — but Lyric is the first language in the .NET space to make it ergonomic at the granularity of a typical application service. You do not need to switch tools, write annotations in a separate file, or adopt a heavyweight formal methods workflow. You add `requires:` and `ensures:` to functions you already write. If the contracts are violated at runtime, you get a precise error with the values that caused the failure. If you want static guarantees, you switch a package to `@proof_required` and the compiler does the proof work.

This chapter introduces how contracts are written and what they mean. Chapters 16 and 17 cover the two verification modes in depth.

## §8.1 What a contract is

Think of a contract as a signed agreement between a function and its callers. The caller promises: "when I call you, I guarantee these conditions hold." The function promises: "if you hold up your end, I guarantee these conditions hold when I return." If either party breaks the agreement, the violation is a bug — not a recoverable error, not an exception to be caught in normal code, but a `Bug` that propagates up the call stack (see Chapter 7).

Here is a concrete example:

```lyric
func divide(n: in Int, d: in Int): Int
  requires: d != 0
  ensures: result * d + (n % d) == n
{
  return n / d
}
```

The `requires: d != 0` clause is the precondition: the caller is not allowed to call `divide` with a zero denominator. The `ensures: result * d + (n % d) == n` clause is the postcondition: the function promises that integer division satisfies the division algorithm. `result` in an `ensures:` clause refers to the return value.

Neither clause is decoration. In `@runtime_checked` mode — the default — the `requires:` clause is evaluated on entry, and a failing check raises a `PreconditionViolated` bug with a message that includes the function name and the violated condition. The `ensures:` clause runs on return. In `@proof_required` mode, `lyric prove` hands both clauses to an SMT solver before the program ever runs, and fails if any obligation cannot be proved. `lyric build` still compiles the clauses into runtime checks, so a package that has not been proved yet is never left unchecked.

## §8.2 `requires:` — preconditions

A precondition captures what the caller must guarantee before the function body runs. Multiple `requires:` clauses are conjoined — all of them must hold:

```lyric
func transfer(from: in Account, to: in Account, amount: in Amount): Result[TransferReceipt, TransferError]
  requires: from.id != to.id
  requires: amount > 0
{
  // ...
}
```

When this function is called, the runtime checks `from.id != to.id` first, then `amount > 0`. If either fails, execution stops with a `PreconditionViolated` bug. The clauses are ordered — the first that fails is the one reported — so if both would fail, you see the first.

**What belongs in a precondition.** A precondition documents what the *caller* must guarantee. Things the function should handle gracefully — invalid input from an external API, a user's typo, an empty file — belong in the return type as `Result[T, E]`, not in a `requires:` clause. Reserve `requires:` for conditions that represent caller mistakes: passing the same account as both source and destination, or passing a zero denominator to a division function. The rule of thumb: if a reasonable caller could trigger the condition without a programming error on their part, it should be a `Result`; if only a buggy caller could trigger it, it belongs in `requires:`.

Keep preconditions simple. A precondition that requires a caller to demonstrate some complex global property becomes a burden on every call site. The harder a precondition is to satisfy, the more likely callers will work around it rather than satisfy it.

## §8.3 `ensures:` — postconditions

A postcondition describes what the function promises will be true on every return path. `result` refers to the return value. Here is a function whose postcondition expresses the exact value it returns:

```lyric
pub func balanceOf(a: in Account): Cents
  ensures: result == a.balance
{
  return a.balance
}
```

That particular postcondition is trivial — the implementation makes it obviously true — but it is also documentation that survives refactoring. If someone later rewrites the body and accidentally returns `a.balance - 1`, the `ensures:` catches it.

More useful postconditions talk about error cases explicitly:

```lyric
pub func debit(a: in Account, amount: in Amount): Result[Account, AccountError]
  ensures: result.isOk implies result.value.balance == a.balance - amountValue(amount)
  ensures: result.isErr implies a.balance < amountValue(amount)
{
  // ...
}
```

The `implies` operator is `a implies b`, meaning "if `a` is true, then `b` must also be true" — equivalent to `not a or b`. Here the two postconditions say: if the debit succeeded, the new balance is exactly reduced by the amount; if it failed, the balance was already too low. Together they rule out the silent-failure case where the function returns `Err` even when there was enough balance.

One path is exempt: an early exit written with `?` (Chapter 7) hands the callee's `Err` or `None` straight back without evaluating your postconditions. For a function returning `Result` or `Option`, state what success guarantees in the `result.isOk implies ...` form, so the clause holds on every path, including the ones that skip the check.

### `old()` — referring to the pre-state

Postconditions on functions that modify `inout` parameters, or that capture a snapshot of a parameter's state for comparison, use `old(expr)`. The `old()` form evaluates `expr` against the state at the moment the function body began executing — before any modifications:

```lyric
func push(s: inout Stack[T], x: in T): Unit
  ensures: s.depth == old(s.depth) + 1
  ensures: s.top() == x
{
  // ...
}
```

`old(s.depth)` is the depth of the stack when `push` was called. The postcondition says the depth increases by exactly one and the new top is the pushed element. Without `old`, you cannot write this: `s.depth` in an `ensures:` clause would refer to the post-state, which is what you are trying to characterize.

The snapshot is taken after the `requires:` clauses have been evaluated and before the function body runs. The runtime captures only the fields the contract actually reads — `old(s.depth)` costs one integer snapshot, not a deep copy of the stack.

`old` belongs to postconditions only. Written anywhere else — a function body, a `requires:` clause, a `when:` barrier, a loop `invariant:`, a type `invariant:` — it is compile error `T0080`, and so is `old(old(x))` or an `old` whose operand mentions `result`. A loop invariant that needs a value from function entry reads a `val` bound before the loop instead.

### Contracts on methods and interfaces

Methods take contracts exactly like free functions, whether they live in a `record` body or an `impl` block. An `interface` can also put contracts on its method signatures, and then every implementation is held to them:

```lyric
interface Shape {
  func area(self: in Self, scale: in Int): Int
    requires: scale > 0
    ensures: result >= 0
}

impl Shape for Square {
  func area(self: in Square, s: in Int): Int {
    self.side * self.side * s
  }
}
```

`Square(side = 2).area(0)` fails the interface's precondition, whether you call it on a `Square` or through a `Shape`. The interface clause names the parameter `scale` and the implementation calls it `s`; clauses are matched to parameters by position, so the rename is fine. An implementation can add its own `requires:` and `ensures:` on top of the interface's, but it cannot drop them.

Keep the §8.2 rule in mind when writing an interface: its preconditions bind every implementation and every caller, so they must describe programmer obligations. An interface over data that arrives from outside, such as storage keys taken from upload names, validates in each implementation and returns a `Result` instead.

## §8.4 Type invariants

Functions are not the only place contracts live. Records and opaque types can declare invariants — conditions that must hold for every valid value of the type:

```lyric
opaque type Account {
  balance: Cents
  invariant: balance >= 0 and balance <= 1_000_000_000_00
}
```

The invariant is checked every time a value of the type is built: each constructor call, wherever it is written, and each `.copy(...)`. `Account(balance = -5)` stops with `InvariantViolated: Bank.Account invariant balance >= 0 and balance <= 1_000_000_000_00 (constructed at Bank/main.l:12:5)`, naming where the value was built. A value is also re-checked where it crosses a public boundary, so a `var` field written after construction is caught the next time the value reaches one. A `pub` top-level function, a method of a `pub` record or exposed record, or an `impl` method declared in another package checks each `in` or `inout` parameter of the type before its `requires:` clauses, and its result and `inout` or `out` parameters when it returns; one in the type's own package re-checks its `inout` and `out` parameters on exit. The writes themselves are not checked. The same checks reach values held in `Option`, `Result`, a tuple or a union case payload, but not elements of a `List`, `Map` or other collection, and not a union's recursive payload (language reference §6.2).

What this buys you: once you hold an `Account` value, you can assume `balance >= 0` without checking. The type carries its own proof of validity. A function that receives an `Account` does not need to re-validate it; the compiler and runtime ensure it was valid when it entered the package.

::: note
**Note:** Invariants on `opaque type` are particularly powerful because the constructor is package-private. Callers outside the package can never create an `Account` value except through constructor functions you control, which means the invariant is enforced at every construction site. Chapter 9 covers this in depth.
:::

## §8.5 The contract expression sublanguage

Contract expressions are restricted. They must be pure — no side effects, no I/O, no mutation. The compiler enforces this statically: a contract expression (including a loop `invariant:`) that calls a non-`@pure` function is a compile error, **T0133**. Every clause is also type-checked like the function body: `requires:`, `ensures:`, `when:` and `invariant:` must be `Bool` (**T0132**).

`@pure` is a promise the compiler trusts; it does not inspect the function's body. Built-in members such as `xs.count` or `s.length` are not function calls and need no annotation. A function from another compiled package can be called from a contract when that package was built with its `@pure` annotations recorded in its package interface.

What you can use:

- Standard arithmetic, comparison, and logical operators (`+`, `-`, `*`, `/`, `%`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `and`, `or`, `not`)
- Calls to functions explicitly marked `@pure`
- Field access (`a.balance`, `s.depth`)
- `result` and `old(expr)` in `ensures:` clauses
- `implies` — `a implies b` is equivalent to `not a or b`
- `forall` and `exists` quantifiers:

```lyric
ensures: forall (x: T) where xs.contains(x) { result.contains(x) }
```

A quantifier ranges over a type, so a `@runtime_checked` build cannot evaluate it: the `and`-conjunct of the clause that contains it is skipped, with warning `W0002`, and the clause's other conjuncts are still checked. In `@proof_required` mode it becomes a universally-quantified formula for the SMT solver.

What you cannot use:

- Calls to non-`@pure` functions
- Side effects, allocation, or mutation
- The early-return operator `?`
- Body-local variables — contracts can only reference the function's parameters, `result`, and `old(...)` forms

The restriction exists because contracts need to be evaluable at multiple points in the function's lifecycle (on entry, on return, and by an external proof system) without changing the program's behavior. A contract that writes to a database or allocates would be impossible to evaluate soundly in proof mode.

## §8.6 Verification levels (a preview)

Every Lyric package carries a verification level, declared with a package-level annotation:

```lyric
@runtime_checked
package Account

@proof_required
package Transfer
```

**`@runtime_checked`** is the default. Contracts are evaluated at runtime and produce bugs if violated. This is the mode you develop in: fast feedback, precise error messages, argument values captured at the violation point. It costs runtime overhead proportional to contract complexity, which is usually negligible.

**`@proof_required`** requires every contract obligation to be discharged statically. `lyric prove` has the SMT solver verify that no execution of the code could violate a contract; if it cannot prove an obligation, it fails with a counterexample. Run it alongside `lyric build` (for example in CI): the build keeps runtime checks for every clause, whether or not the package has been proved. A `@proof_required` package can only call other `@proof_required` packages or `@axiom` extern boundaries — calling `@runtime_checked` code would make the proof unsound, because the proof system cannot reason about code whose contracts are only checked at runtime.

Chapters 16 and 17 cover both modes in depth. For most of the code you write, `@runtime_checked` is the right choice. `@proof_required` is for the packages where the stakes are high enough to justify the additional constraint on what you can call.

::: sidebar
**Why put contracts in the source?** The alternative — comments, documentation, or README sections describing what a function expects — rots the moment someone changes the implementation without reading the doc. A `requires:` clause fails loud and immediately when violated at runtime. More importantly, it is part of the code the proof system reads: if the precondition is in the source, the prover can use it as a hypothesis when verifying callers; if it is in a comment, the prover cannot. Contracts in source are executable documentation with teeth.
:::

## §8.7 Reading contract violations

When a contract is violated at runtime in `@runtime_checked` mode, the bug's message names the kind of violation, the function that owns the contract (qualified by its package), and the clause as written. On `--target dotnet` an unhandled violation looks like this:

```
Unhandled exception. System.Exception: PreconditionViolated: Division.divide requires d != 0
   at Division.Program.divide(Int32, Int32)
   at Division.Program.main()
```

and on `--target jvm`, where the stack frames also carry source lines:

```
Exception in thread "main" java.lang.RuntimeException: PreconditionViolated: Division.divide requires d != 0
	at Division.divide(division.l:5)
	at Division.main(division.l:12)
```

The message tells you which contract failed; the stack trace shows the call chain that reached it. A `PreconditionViolated` means the caller at the frame below the owner passed bad arguments. The runtime does not print argument values, so reproduce the call (or add logging at the call site) to see them.

In `@proof_required` mode, `lyric prove` finds the problem before the program ever runs: the solver reports the unprovable obligation with a counterexample (the argument values that break it) at compile time, not at 3am in production. This is the practical value of static verification: the bug is found when you write the code, not when a specific set of inputs reaches production.

Postcondition violations (`PostconditionViolated: Division.divide ensures ...`), protected-type invariant violations (`InvariantViolated`) and loop-invariant violations (`LoopInvariantViolated`) follow the same format. The tag at the front of the message tells you which kind of contract failed.

## Exercises

1. Write a `func factorial(n: in Int): Long` with a `requires: n >= 0` precondition and an `ensures: result > 0` postcondition. Call it with `-1` and observe the runtime violation message. Then try calling it with `0` — does the postcondition hold? What does `factorial(0)` return, and does `result > 0` hold for that value?

2. Add an `ensures` clause to a simple string-processing function: `func trimAndLower(s: in String): String ensures: result.length <= s.length`. In `@runtime_checked` mode, this is a runtime check. Can you construct an implementation that violates it? What does the violation message look like?

3. Write a function with two `requires:` clauses. Violate each one separately — pass arguments that break only the first clause, then only the second. Which violation is reported in each case? Does the order of `requires:` clauses in the source affect which one is reported?

4. Use `old()` to write a postcondition on a function that modifies an `inout` counter: `func increment(counter: inout Int, n: in Int): Unit ensures: counter == old(counter) + n`. Implement it correctly, then break the implementation and verify the postcondition fires.

5. Mark a package `@runtime_checked` and write a function with a `forall` in an `ensures:` clause — for example, a function returning a `slice[Int]` where the postcondition asserts every element is positive. Implement a version that satisfies the contract, then implement a version that violates it. Observe that the runtime iterates the slice to evaluate the `forall`.
