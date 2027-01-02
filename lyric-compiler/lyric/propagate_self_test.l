//! propagate_self_test.l — #1475 (Band 2): the `?` error-propagation operator.
//!
//! Runs `?` programs compiled by the self-hosted `Msil.Bridge` (the typed-IR
//! lowering), and checks the F0020, F0045 and F0046 diagnostics through
//! `Lyric.TypeChecker` and `Lyric.ModeChecker`.  MSIL target only.
@test_module
package Lyric.PropagateSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.ModeChecker

// A Result-producing helper whose Err carries a distinguishing label, so the
// tests can prove WHICH `?` short-circuited (i.e. evaluation order).
func okIf(cond: in Bool, v: in Int, label: in String): Result[Int, String] {
  if cond {
    Ok(v)
  } else {
    Err(label)
  }
}

// Two `?` in sequence in a Result-returning function.  On the first Err the
// function must return immediately, never evaluating the second operand.
func chain(a: in Int, b: in Int): Result[Int, String] {
  val x = okIf(a > 0, a, "a")?
  val y = okIf(b > 0, b, "b")?
  Ok(x + y)
}

func resultLabel(r: in Result[Int, String]): String {
  match r {
    case Ok(_) -> "ok"
    case Err(e) -> e
  }
}

func resultValue(r: in Result[Int, String]): Int {
  match r {
    case Ok(v) -> v
    case Err(_) -> -1
  }
}

test "Result `?`: all-Ok unwraps and continues" {
  assertEqualInt(resultValue(chain(3, 4)), 7, "3 + 4 = 7")
  assertEqual(resultLabel(chain(3, 4)), "ok", "no early return")
}

test "Result `?`: first failure short-circuits before the second is evaluated" {
  // a <= 0 -> first `?` returns Err(\"a\"); the second okIf must not run.
  assertEqual(resultLabel(chain(-1, -2)), "a", "first ? wins")
}

test "Result `?`: second failure propagates after the first succeeds" {
  assertEqual(resultLabel(chain(3, -2)), "b", "second ? propagates")
}

// `?` in a non-tail / nested position: inside the argument of `Ok(...)` and an
// arithmetic expression.
func nested(a: in Int): Result[Int, String] {
  Ok(okIf(a > 0, a, "n")? + 1)
}

test "Result `?`: nested non-tail position unwraps then continues" {
  assertEqualInt(resultValue(nested(5)), 6, "5 + 1 = 6")
  assertEqual(resultLabel(nested(-1)), "n", "nested ? early-returns Err")
}

// ── Option propagation ───────────────────────────────────────────────────────
func optDiv(n: in Int, d: in Int): Option[Int] {
  if d == 0 {
    None
  } else {
    Some(n / d)
  }
}

func compute(a: in Int, b: in Int): Option[Int] {
  val x = optDiv(100, a)?
  val y = optDiv(100, b)?
  Some(x + y)
}

func optTag(o: in Option[Int]): Int {
  match o {
    case None -> -1
    case Some(v) -> v
  }
}

test "Option `?`: all-Some unwraps and continues" {
  assertEqualInt(optTag(compute(2, 4)), 75, "50 + 25 = 75")
}

test "Option `?`: a None short-circuits to None" {
  assertEqualInt(optTag(compute(0, 4)), -1, "first ? -> None")
  assertEqualInt(optTag(compute(2, 0)), -1, "second ? -> None")
}

// ── `?` inside nested statement forms (if branch, while body) ─────────────────
// Exercises the rewriter's recursion through `if` / `while` bodies, and the
// early-return from inside a loop.
func condProp(useA: in Bool, a: in Int, b: in Int): Result[Int, String] {
  if useA {
    val x = okIf(a > 0, a, "a")?
    Ok(x)
  } else {
    val y = okIf(b > 0, b, "b")?
    Ok(y)
  }
}

test "Result `?` inside both arms of an if" {
  assertEqualInt(resultValue(condProp(true, 5, 9)), 5, "then-arm Ok")
  assertEqualInt(resultValue(condProp(false, 5, 9)), 9, "else-arm Ok")
  assertEqual(resultLabel(condProp(true, -1, 9)), "a", "then-arm ? Err")
  assertEqual(resultLabel(condProp(false, 5, -9)), "b", "else-arm ? Err")
}

// `?` inside a while-loop body: a negative element early-returns Err mid-loop.
// (The earlier "loop early-return dropped" symptom was actually #1779 bug A —
// a `List[Int]` element comparison miscompiling; with that fixed, `?` over a
// value-type list inside a loop works.)
func sumPositives(xs: in List[Int]): Result[Int, String] {
  var total = 0
  var i = 0
  while i < xs.count {
    val v = okIf(xs[i] > 0, xs[i], "neg")?
    total = total + v
    i = i + 1
  }
  Ok(total)
}

test "Result `?` inside a while-loop body early-returns mid-iteration" {
  val all: List[Int] = newList()
  all.add(1)
  all.add(2)
  all.add(3)
  assertEqualInt(resultValue(sumPositives(all)), 6, "1+2+3 = 6")

  val mixed: List[Int] = newList()
  mixed.add(1)
  mixed.add(-2)
  mixed.add(3)
  assertEqual(resultLabel(sumPositives(mixed)), "neg", "negative element ? -> Err")
}

// NOTE: `?` inside an impl/interface method body now runs correctly — what
// blocked it was #1784 (a value-type *parameter* on an interface/impl method
// faulted the JIT, unrelated to `?`), fixed separately.  End-to-end coverage of
// `?` in an impl method lives in `impl_method_self_test.l`.
// ── Async implicit-await propagation (#6920) ──────────────────────────────────
// `expr?` where `expr` is DIRECTLY a call to an `async func` — no literal
// `await` — used to desugar `?` straight to `match expr { ... }`, leaving the
// async kickoff's raw `Task<Result[T,E]>` as the scrutinee instead of the
// awaited `Result[T,E]`: the pattern-bound `Ok`/`Err` payload name was never
// resolved against it, surfacing (only later, at its first read) as a
// confusing T0115 "cannot resolve name" panic when the enclosing function
// was ALSO async (its body then Phase-B-synthesizes a MoveNext method).
// `buildResultMatch`/`buildOptionMatch` now wrap the scrutinee in an
// implicit `EAwait` — unless one is already there — matching the language
// reference's "a direct call to an async function awaits in place with or
// without the `await` keyword" rule (docs/01 §7.1).
async func asyncMayFailProp(n: in Int): Result[Int, String] {
  if n < 0 {
    return Err("negative")
  }
  Ok(n * 2)
}

// The exact #6920 repro shape: `?` applied directly to a call to an async
// function, inside another async function's body, with no literal `await`.
async func asyncChainImplicit(): Result[Int, String] {
  val a = asyncMayFailProp(3)?
  val b = asyncMayFailProp(4)?
  Ok(a + b)
}

async func asyncChainImplicitErr(): Result[Int, String] {
  val a = asyncMayFailProp(-1)?
  val b = asyncMayFailProp(4)?
  Ok(a + b)
}

// The #6920-reported workaround — `?` applied to an explicit `(await ...)` —
// must keep compiling and computing the identical result: `isAlreadyAwaitedExpr`
// must recognise the existing `EAwait` and skip the implicit wrap rather than
// double-awaiting it.
async func asyncChainExplicit(): Result[Int, String] {
  val a = (await asyncMayFailProp(3))?
  val b = (await asyncMayFailProp(4))?
  Ok(a + b)
}

test "async Result `?`: implicit-await propagation on a direct async call (#6920)" {
  val result = await asyncChainImplicit()
  assertEqualInt(resultValue(result), 14, "3*2 + 4*2 = 14")
  assertEqual(resultLabel(result), "ok", "no early return")
}

test "async Result `?`: implicit-await propagation short-circuits on Err (#6920)" {
  val result = await asyncChainImplicitErr()
  assertEqual(resultLabel(result), "negative", "negative input ? -> Err, second call never evaluated")
}

test "async Result `?`: explicit (await ...)? still compiles and matches the implicit form (#6920)" {
  val result = await asyncChainExplicit()
  assertEqualInt(resultValue(result), 14, "explicit-await workaround computes the same value")
}

// The implicit-await wrap must be a safe no-op for a `?` whose operand is
// NOT an async call (the overwhelmingly common case) — a plain synchronous
// `Result`-returning call inside an async function's body.
async func asyncChainMixed(a: in Int, b: in Int): Result[Int, String] {
  val x = okIf(a > 0, a, "a")?
  val y = asyncMayFailProp(b)?
  Ok(x + y)
}

test "async Result `?`: implicit await is a no-op for a non-async operand mixed with an async one (#6920)" {
  val result = await asyncChainMixed(5, 3)
  assertEqualInt(resultValue(result), 11, "5 + 3*2 = 11")
  assertEqual(resultLabel(await asyncChainMixed(-1, 3)), "a", "sync ? still short-circuits first")
}

async func asyncOptDiv(n: in Int, d: in Int): Option[Int] {
  if d == 0 {
    None
  } else {
    Some(n / d)
  }
}

// Option-flavored async chain — implicit-await propagation on `Some`/`None`.
async func asyncOptChainImplicit(n: in Int, d1: in Int, d2: in Int): Option[Int] {
  val a = asyncOptDiv(n, d1)?
  val b = asyncOptDiv(a, d2)?
  Some(b)
}

test "async Option `?`: implicit-await propagation on a direct async call (#6920)" {
  assertEqualInt(optTag(await asyncOptChainImplicit(20, 2, 5)), 2, "20/2/5 = 2")
  assertEqualInt(optTag(await asyncOptChainImplicit(20, 0, 5)), -1, "divide-by-zero ? -> None")
}

// ── F0020, F0045 and F0046 ───────────────────────────────────────────────────
// The type checker reports F0020; the mode checker reports F0045 and F0046,
// which need to know which calls bind to an `async func`.
val monadSrc = "union Result[T, E] { case Ok(value: T)\n case Err(error: E) }\n"

val asyncMayFailSrc = monadSrc + "async func mayFail(n: in Int): Result[Int, String] {\n  if n < 0 {\n    Err(\"neg\")\n  } else {\n    Ok(n)\n  }\n}\n" + "func syncCall(n: in Int): Result[Int, String] { Ok(n) }\n"

func diagnosticsOf(src: in String, propagateHazard: in Bool, callHazard: in Bool): List[Diagnostic] {
  val file = parse("package P\n" + src).file
  val tc = check(file)
  val noImports: List[ImportedMeta] = newList()
  val noItems: List[Item] = newList()
  val mc = checkFileWithImportsAndExtra(
    tc.file,
    noImports,
    noItems,
    ImplicitAwaits(
      sites = tc.symbols.asyncCallSites,
      propagateHazard = propagateHazard,
      callHazard = callHazard
    )
  )
  val all: List[Diagnostic] = newList()
  for d in tc.diagnostics {
    all.add(d)
  }
  for d in mc.diagnostics {
    all.add(d)
  }
  all
}

func has(diags: in List[Diagnostic], code: in String): Bool {
  var found = false
  for d in diags {
    if d.code == code {
      found = true
    }
  }
  found
}

// `async func f` whose `try` holds `stmt`.
func inTry(stmt: in String): String = asyncMayFailSrc + "async func f(n: in Int): Result[Int, String] {\n  try {\n    " + stmt + "\n    Ok(0)\n  } catch Bug as b {\n    Err(b.message)\n  }\n}\n"

test "F0020: ? in a function returning neither Result nor Option" {
  val src = monadSrc + "func f(r: in Result[Int, String]): Int {\n  r?\n}\n"
  assertTrue(has(diagnosticsOf(src, true, true), "F0020"), "F0020 for ? in an Int function")
}

test "F0020: ? inside a lambda body" {
  val src = monadSrc + "func f(r: in Result[Int, String]): Result[Int, String] {\n  val g = { -> r? }\n  Ok(1)\n}\n"
  assertTrue(has(diagnosticsOf(src, true, true), "F0020"), "F0020 for ? in a lambda")
}

test "F0020: not for a function returning an alias of Result" {
  val src = monadSrc + "alias R = Result[Int, String]\nfunc f(r: in R): R {\n  val x = r?\n  Ok(x)\n}\n"
  assertFalse(has(diagnosticsOf(src, true, true), "F0020"), "the alias is the Result")
}

test "F0045: ? on an async call in try, catch and finally" {
  assertTrue(has(diagnosticsOf(inTry("val x = mayFail(n)?"), true, true), "F0045"), "try body")
  val inCatch = asyncMayFailSrc +
    "async func f(n: in Int): Result[Int, String] {\n  try {\n    Ok(0)\n  } catch Bug as b {\n    val x = mayFail(n)?\n    Ok(x)\n  }\n}\n"
  assertTrue(has(diagnosticsOf(inCatch, true, true), "F0045"), "catch handler")
  val inFinally = asyncMayFailSrc +
    "async func f(n: in Int): Result[Int, String] {\n  try {\n    Ok(0)\n  } finally {\n    val x = mayFail(n)?\n  }\n}\n"
  assertTrue(has(diagnosticsOf(inFinally, true, true), "F0045"), "finally block")
}

test "F0045: ? on a branch that yields an async call" {
  val stmt = "val x = (if n > 0 { mayFail(n) } else { syncCall(n) })?"
  assertTrue(has(diagnosticsOf(inTry(stmt), true, false), "F0045"), "if branch")
}

test "F0045: not for an explicit await, a sync call, a local, or outside try" {
  assertFalse(
    has(diagnosticsOf(inTry("val x = (await mayFail(n))?"), true, true), "F0045"),
    "explicit await is V0012's"
  )
  assertFalse(has(diagnosticsOf(inTry("val x = syncCall(n)?"), true, true), "F0045"), "sync call")
  assertFalse(has(diagnosticsOf(inTry("val r = syncCall(n)\n    val x = r?"), true, true), "F0045"), "a local")
  val outside = asyncMayFailSrc + "async func f(n: in Int): Result[Int, String] {\n  val x = mayFail(n)?\n  Ok(x)\n}\n"
  assertFalse(has(diagnosticsOf(outside, true, true), "F0045"), "no try")
}

test "F0045: not on a target where ? awaits safely" {
  assertFalse(has(diagnosticsOf(inTry("val x = mayFail(n)?"), false, false), "F0045"), "no hazard")
}

test "F0046: a direct async call in a try body of an async function" {
  val diags = diagnosticsOf(inTry("val x = mayFail(n)"), true, true)
  assertTrue(has(diags, "F0046"), "F0046 emitted")
}

test "F0046: not for an explicit await, a spawn, a sync function, or a target that awaits itself" {
  assertFalse(has(diagnosticsOf(inTry("val x = await mayFail(n)"), true, true), "F0046"), "explicit await")
  val syncFn = asyncMayFailSrc +
    "func f(n: in Int): Unit {\n  try {\n    val x = mayFail(n)\n  } catch Bug as b {\n  }\n}\n"
  assertFalse(has(diagnosticsOf(syncFn, true, true), "F0046"), "a synchronous function blocks instead")
  assertFalse(has(diagnosticsOf(inTry("val x = mayFail(n)"), true, false), "F0046"), "native awaits itself")
}
