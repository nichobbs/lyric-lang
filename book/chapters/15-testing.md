# Testing

Testing in Lyric is a language feature, not a framework. The `test`, `property`, and snapshot constructs are built into the compiler and the standard library, and `lyric test` runs them with no configuration, no test runner to install, no XML to write. If you are coming from JUnit, NUnit, or Jest, the mechanics are familiar — what is different is that the primitives are part of the language itself, which means they compose with everything else: contracts, opaque types, wire blocks, and async code.

This chapter covers the three test styles (unit tests, property tests, and snapshots), doctests extracted from doc comments, and the command-line flags that control what runs. The next chapter covers stubs and test wires, which are how you isolate code that depends on interfaces.

::: note
**Test runner status.** `lyric test <file.l>` runs `test` blocks and supports `--filter` and `--list`. `Std.Testing.Snapshot` is fully shipped and `@stable` — snapshot assertions write on first run and compare on subsequent runs, with diff output and a configurable snapshot directory (`snapshotIn(dir, label, actual)`). `lyric test --properties` (#677) now actually runs `property` declarations instead of unconditionally skipping them, but only for the v1.x slice described in §15.5's status note below — auto-derived generators for `Int`/`Bool`/`Double` `forall` binders, with real shrinking on failure. `--manifest`-driven multi-file discovery, `lyric test --update-snapshots`, doctests (`--doctests`) and test-module access to non-`pub` items (§15.1) have all shipped (#678). See `docs/24-test-runner-plan.md`.
:::

## §15.1 `@test_module`

Test code lives in packages annotated `@test_module`. The annotation does two things: it marks the package as test-only (excluded from production builds) and it grants access to the package-private declarations of the package being tested.

```lyric
@test_module
package Account

import Std.Testing
import Account.{Account, debit}

test "debit reduces balance" {
  // debit is imported from the Account package;
  // the Account type's internals are visible because
  // this package is @test_module for Account
}
```

The package declaration (`package Account`) names which package this module tests. You can test package-private helpers directly without making them `pub`. That is the point: `@test_module` is the only mechanism for crossing the visibility boundary, and it is per-package. A test module for `Account` does not gain visibility into `Money.Cents` internals; it only gains visibility into its declared target.

The mechanism is a merge. When the package you declare is one of the project's `[project.packages]`, `lyric test` compiles your test module as one more file of that package, next to the package's own files (all of them, if it has several). Your tests are then simply inside the package, which is why they see its private functions, types and `val`s. Because they are inside it, an import of the package itself is accepted but not needed. A test module that declares a different package name (say `Account.Tests`) is a separate package and sees only what `Account` makes `pub`; use that form when a test should only use the public API.

::: note
**Note:** Test modules cannot be imported by non-test packages. The compiler enforces this. Circular test-module dependencies (two test packages that import each other) are also rejected.
:::

Run the tests for a package with:

```sh
lyric test <file.l>
```

Run only tests whose names match a substring:

```sh
lyric test <file.l> --filter "debit"
```

The filter matches on the full test name, including any grouping prefix you establish by convention. `--filter` accepts a plain substring, not a regex.

## §15.2 Assertions

`Std.Testing` ships a small, deliberately thin assertion vocabulary. There is no assertion library to learn; these five functions cover essentially everything:

| Function | What it does |
|---|---|
| `assertTrue(condition, label)` | Fails if `condition` is `false`; prints `label` on failure |
| `assertEqualInt(actual, expected, label)` | Fails if `actual != expected`; prints both values and `label` |
| `assertEqual(actual, expected, label)` | String-equality assertion; prints both sides and `label` on failure |
| `assertPanics(label, fn)` | Fails unless `fn()` panics — for pinning documented panic behaviour |
| `assertPanicsWith(label, expectedSubstring, fn)` | Like `assertPanics`, additionally checks the panic message contains `expectedSubstring` |

`--target native` cannot unwind, so there `assertPanics` and `assertPanicsWith` run `fn` in a forked child process and read how it ended (D608). A body that panics passes, one that returns fails with the same message, and the test run carries on. Three things differ from dotnet and the JVM: what `fn` changes in memory (a `var` it assigns, a list it fills) is not visible to the test afterwards; a body that ends the process some other way (`exitCode`, a crash) fails the assertion rather than counting as a panic; and wasm32-wasi fails the assertion with a message saying so. Windows has no `fork`, so there `fn` runs in the test process itself (D1693): what it changes stays visible, a panic skips the `defer` blocks of the frames it leaves, and a panic inside an `async` task or a crash ends the test run.

A complete test block using several of these:

```lyric
@test_module
package Account

import Std.Testing
import Account.{Account, debit, credit, balanceOf}
import Money.{Amount, Cents}

test "debit reduces balance by the amount" {
  val initial = makeTestAccount(balanceCents = 10_000)
  val amount  = Amount.make(Cents.tryFrom(3_000).unwrap()).unwrap()

  val result = debit(initial, amount)
  assertTrue(result.isOk, "debit should succeed when funds are sufficient")

  val updated = result.unwrap()
  assertEqualInt(balanceOf(updated).toLong(), 7_000, "balance after debit")
}

test "credit increases balance" {
  val initial = makeTestAccount(balanceCents = 5_000)
  val amount  = Amount.make(Cents.tryFrom(2_000).unwrap()).unwrap()

  val result = credit(initial, amount)
  assertTrue(result.isOk, "credit should succeed when no overflow")
  assertEqualInt(balanceOf(result.unwrap()).toLong(), 7_000, "balance after credit")
}

test "debit fails when insufficient funds" {
  val initial = makeTestAccount(balanceCents = 100)
  val amount  = Amount.make(Cents.tryFrom(500).unwrap()).unwrap()

  val result = debit(initial, amount)
  assertTrue(result.isErr, "debit should fail when balance too low")
}
```

When a test fails, the output names the test and the assertion:

```
Account: "debit reduces balance by the amount"
  FAILED: assertEqualInt
    actual:   6500
    expected: 7000
    label:    "balance after debit"
```

The compiler assigns each test block a name from its string literal. Names must be unique within a test module; duplicate names are a compile error.

## §15.3 Unit tests in practice

Here is a complete test file for a `divmod` utility — a function that returns the quotient and remainder of integer division:

```lyric
// math.l
package Math

pub func divmod(n: Int, d: Int, q: out Int, r: out Int)
  requires: d != 0
{
  q = n / d
  r = n % d
}
```

```lyric
// math_test.l
@test_module
package Math

import Std.Testing
import Math.divmod

test "basic division" {
  var q: Int = 0
  var r: Int = 0
  divmod(17, 5, q, r)
  assertEqualInt(q, 3, "quotient of 17 / 5")
  assertEqualInt(r, 2, "remainder of 17 / 5")
}

test "zero remainder" {
  var q: Int = 0
  var r: Int = 0
  divmod(12, 4, q, r)
  assertEqualInt(q, 3, "quotient of 12 / 4")
  assertEqualInt(r, 0, "remainder of 12 / 4")
}

test "negative numerator" {
  var q: Int = 0
  var r: Int = 0
  divmod(-7, 2, q, r)
  assertEqualInt(q, -3, "quotient of -7 / 2")
  assertEqualInt(r, -1, "remainder of -7 / 2")
}
```

Each `test "..." { }` block runs independently. A failure in one block does not cancel the others; `lyric test` reports all failures in a single pass.

The test runner exits with a non-zero status code when any test fails, making it straightforward to gate CI on `lyric test`.

## §15.4 Snapshot testing

Snapshot tests capture a string output on the first run and compare against it on subsequent runs. They are useful for formatted output, rendered reports, serialized data, or anything where the expected value would be tedious to write by hand.

```lyric
@test_module
package Reports

import Std.Testing.Snapshot
import Reports.{generateReport, sampleData}

test "report format" {
  snapshotMatch("report", generateReport(sampleData()))
}
```

The first time this test runs, it creates `snapshots/report.txt` with the actual output and exits with success. On every subsequent run it compares the actual output against the saved file. A mismatch fails the test and prints a diff:

```
Reports: "report format"
  FAILED: snapshot mismatch for "report"
  --- snapshots/report.txt
  +++ actual
  @@ -1,3 +1,3 @@
   Date: 2026-01-01
  -Total: $1,000.00
  +Total: $1,500.00
   Items: 3
```

When you intentionally change the output — say, you updated the report format — regenerate the baseline with:

```sh
lyric test --update-snapshots
```

This overwrites all snapshot files with the current actual output and then runs the tests normally. Commit the updated snapshot files alongside your source code; they are part of the test contract.

Snapshot files live in a `snapshots/` directory relative to the test source file. The label you pass to `snapshotMatch` becomes the filename (`"report"` becomes `snapshots/report.txt`). Labels must be unique within a package.

::: note
**Note:** Snapshot tests are included in the default `lyric test` run. They are not a separate mode. The `--update-snapshots` flag is only for regenerating baselines.
:::

## §15.5 Property-based testing

A property test states an invariant that should hold for all inputs of a given type, then lets the runtime search for a counterexample. Where a unit test checks the cases you thought of, a property test searches the space you didn't.

::: note
**Current implementation status (v1.x, #677; `--property-trials`/`--seed` shipped in v2 slice 1, D-progress-942).** `lyric test --properties` runs a property for real only when every `forall` binder is `Int`, `Bool`, or `Double` — those get an auto-derived generator (100 samples by default, seeded per property for reproducible runs) and real shrinking toward the simplest failing value on the first counterexample. A `where` guard is evaluated before each sample; a sample that fails the guard is skipped rather than counted as pass or fail. `--property-trials <N>` overrides the sample count and `--seed <N>` overrides the starting RNG seed (both require `--properties`); a failure's panic message reports the exact `[seed=…, trials=…]` used, so it can be replayed exactly. A property whose binders include any other type — `SortedSet[Int]` in the worked example below, or any record/union/opaque type — still parses but reports `# skip` naming the unsupported type, exactly as it does without `--properties`. The generator catalogue below (records generated field-by-field, unions picking a random case, invariant-respecting opaque-type generation, range-subtype generation) and the `ensures:`-clause-to-property auto-derivation described in the sidebar are the intended v2 design and are **not implemented yet** — treat the rest of this section as the target shape property testing is heading toward, not the current CLI surface. `--properties` is rejected outright on `--target native` (no exception unwinding to isolate a failing sample). See `docs/24-test-runner-plan.md` §5.
:::

```lyric
@test_module
package SortedSet

import Std.Testing
import SortedSet.{SortedSet, insert, contains, remove, empty}

property "insert then contains" forall(s: SortedSet[Int], x: Int) {
  val updated = insert(s, x)
  expect(contains(updated, x))
}

property "insert is idempotent" forall(s: SortedSet[Int], x: Int) {
  val once = insert(s, x)
  val twice = insert(once, x)
  expect(once == twice)
}

property "remove undoes insert when not previously present" forall(initial: SortedSet[Int], x: Int)
  where not contains(initial, x)
{
  val inserted = insert(initial, x)
  val removed = remove(inserted, x)
  expect(removed == initial)
}
```

The `where` clause on the third property is a precondition guard. The generator skips any input that fails the guard rather than counting it as a test case. The property is checked against 100 valid inputs by default (configurable with `--property-trials`).

The generators for common types are built in:

- **All primitives** (`Int`, `Long`, `Bool`, `Double`, `String`, etc.) have built-in generators covering the full range and interesting edge cases (0, -1, `Int.max`, empty string, and so on).
- **Records** are generated field-by-field from the field types' generators.
- **Unions** pick a random case and generate the payload for that case.
- **Opaque types with invariants** generate values that satisfy the declared invariant by construction. A `SortedSet[Int]` generator never produces an unsorted or non-unique set; the generator respects the type's invariant.
- **Range subtypes** generate values within the declared range.

When a property fails, the runner prints the minimal failing input after shrinking:

```
SortedSet: "insert then contains"
  FAILED after 12 trials
  Shrunk to minimal failing case:
    s = SortedSet([])
    x = 0
  Counterexample:
    expect(contains(updated, x)) was false
```

Shrinking reduces the failing input to the smallest version that still fails, which makes diagnosis much easier than working from whatever random large value first triggered the problem.

::: sidebar
**Why property testing?** Unit tests check cases you thought of. Property tests search for counterexamples you didn't think of. The combination is more powerful than either alone.

There is a deeper integration with Lyric's contract system: when a function has a contract `ensures:` clause, `lyric test --properties` can automatically generate a property test from it. If `insert` declares `ensures: contains(result, x)`, that postcondition becomes a property test for free. You get contract verification at runtime without writing extra test code. This is one of the payoffs of combining a contract-rich type system with built-in testing — the spec and the test share the same expression.

This behavior is covered in Chapters 16–18, which go into depth on `@runtime_checked` and `@proof_required`.
:::

Property tests are not included in the default `lyric test` run because they are slower. Run them with:

```sh
lyric test --properties
```

In CI, run `lyric test --properties` separately, perhaps on a longer schedule or only on certain branches. Use `--property-trials <N>` to widen sampling for a suspect property and `--seed <N>` to pin the RNG seed for a reproducible re-run (see the status note above).

## §15.6 Doctests

Code blocks inside `///` doc comments are extracted and run as tests. This keeps examples in documentation from going stale.

```lyric
/// Computes the area of a shape.
///
/// ```lyric
/// import Std.Testing
/// import Shape.{Shape, area}
///
/// val c = Shape.Circle(radius = 1.0)
/// expect(area(c) > 3.14 and area(c) < 3.15)
/// ```
pub func area(s: in Shape): Double {
  return match s {
    case Circle(r) -> 3.14159265 * r * r
    case Rectangle(w, h) -> w * h
  }
}
```

The doctest block is a complete snippet: it may include its own imports and multiple statements. The test runner treats each block as an anonymous test. If the block raises a `Bug` or an assertion fails, the test fails and the output identifies the file and line number of the failing doc comment.

To opt a block out of doctest execution — for pseudocode, incomplete examples, or code that requires external services — add `// no_test` as the first line of the block:

```lyric
/// ```lyric
/// // no_test
/// val result = externalService.fetch(id)   // illustrative only
/// ```
```

Doctests run only when you ask for them:

```sh
lyric test --doctests                  # every source file of every [project.packages] entry
lyric test src/shape.l --doctests      # one file
```

In a project, each source file that has doctests is one more run after the `[project.tests]` entries; a failing block shows up as `not ok N - doctest src/shape.l:12`, named by the line of the block's first code line. A block is a list of statements, so it cannot declare functions or types. Its leading `import` lines are lifted out of the test body; an import of the package the comment belongs to is not needed (and is ignored), because the doctest runs inside that package, where even its non-`pub` helpers are visible. Only `import` lines at the head of the block, one per line, are lifted; an `import` after the first statement, or one split over several lines, stays in the body and is a compile error there.

`lyric test` runs the files `[project.tests]` names, not everything in `tests/`. A `@test_module` file there that the manifest does not name is reported as warning W0045, with the line that lists it. A helper module the tests import goes under `[project.packages]`.

Diagnostics of a doctest cite the doctest module, not the comment: in a project the path is `<file>#doctests` and the line numbers are those of the synthesised module (the title `doctest <file>:<line>` tells you which comment it came from); in single-file mode the file and its doctests are merged first, so lines past the file's header are reported against the merged text.

A fence opts out with ` ```lyric,no_test ` (or `ignore`), or with `// no_test` as the first line. Fences in another language, or with no language, are never run.

## §15.7 Running tests

A summary of the available modes:

```sh
lyric test                          # unit tests and snapshot tests
lyric test --properties             # also run property tests (slower)
lyric test --update-snapshots       # regenerate snapshot baselines
lyric test --filter "transfer"      # substring match on test name
lyric test --filter "debit" --properties  # flags compose
```

All flags compose. `lyric test --properties --filter "sorted"` runs only property tests whose names contain "sorted".

Exit codes follow the convention: 0 for all passing, non-zero for any failure. Test output goes to stdout. The runner prints a summary line at the end:

```
14 passed, 0 failed, 2 skipped (guard failures in property tests)
```

Skipped counts reflect property test inputs that were discarded due to `where` guards. They are not failures.

### Tests for one target or feature

A `fixture name: T = expr` is a module-level `val` of the `@test_module`, under `lyric build` and `lyric prove` as under `lyric test`: tests and ordinary helper functions of the module read it by name.

A `test` (or `property`, or `fixture`) can be gated with `@cfg`, exactly like a function. When the feature or target is not active for the run, the test is left out entirely — it is not reported as skipped and is not counted in the `1..N` plan — so its body can use code that only exists under that feature:

```lyric
@cfg(feature = "redis")
func redisRoundTrip(): Bool {
  // ... talks to a real Redis server; only compiled under `redis`
  true
}

@cfg(feature = "redis")
test "sessions round-trip through Redis" {
  assertTrue(redisRoundTrip(), "round trip")
}

@cfg(target = "jvm")
test "runs only on the JVM" {
  assertTrue(true, "jvm")
}
```

`lyric test --features redis` runs the first test (and `redisRoundTrip` exists only in that build); `lyric test --target jvm` runs the second.

## Exercises

1. **Username validator**

   Write a `validateUsername` function that returns `Result[String, String]` — the original username on success, an error message on failure. It should reject empty strings, strings longer than 20 characters, and strings containing spaces. Write three `test` blocks: one for an empty input, one for a 21-character input, and one for a valid input. Run `lyric test` and confirm all three pass.

2. **Property test for range subtype addition**

   Define `type Percentage = Int range 0 ..= 100`. Write a property test that verifies: for any two `Percentage` values `a` and `b` where `a + b <= 100`, the result of `Percentage.tryFrom(a.toInt() + b.toInt())` is `Ok`. Confirm the property holds and that the `where` guard correctly filters out inputs that would overflow the range.

3. **Snapshot test with format change**

   Write a `formatSummary` function that returns a multi-line string. Write a snapshot test for it. Run `lyric test` once to capture the baseline, then change the format (add a line, change a label). Observe the diff on the next run, then run `lyric test --update-snapshots` to accept the new format. Commit both the source change and the updated snapshot.

4. **Deliberately wrong doctest**

   Add a `///` doc comment to a function with a code block that contains a false assertion — for example, `assertEqualInt(1 + 1, 3, "arithmetic")`. Doctest execution is not implemented yet, so this exercise is a design thought experiment: write the doc comment and note what `lyric test` would need to extract and run.

5. **Property test with a precondition guard**

   Write a property test for a `remove` operation on a sorted set (or a similar data structure you have). State the property: for any set `s` and element `x` where `x` is not already in `s`, inserting then removing `x` returns a set equal to `s`. Use `where not contains(s, x)` as the guard. Observe how many inputs are discarded due to the guard versus how many are actually tested. Adjust the trial count with `--property-trials 500` and note the difference.
