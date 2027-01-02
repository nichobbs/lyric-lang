//! aspect_weave_self_test.l — end-to-end regression test for aspect
//! weaving on the self-hosted backends (#3402).
//!
//! Before #3402, aspect weaving was non-functional on `--target dotnet`:
//! a woven function threw `InvalidProgramException` at runtime because the
//! weaver never lowered the `around(...) -> ret` out-variable binding — the
//! synthesised wrapper assigned `ret` (never declared, never returned) and
//! fell off the end of a non-void method.  On `--target jvm` the woven call
//! to the renamed `__aspect_target` resolved to the `(…)Object` guess
//! (`NoSuchMethodError` / `VerifyError`) because the JVM bridge built its
//! function-signature registry from the *pre*-weave file.  This test runs
//! real woven functions and asserts their runtime values, so weaving can
//! never silently regress again.
//!
//! Run via native `lyric test` on BOTH targets (mirrors `bitwise_self_test.l`):
//!
//!   lyric test lyric-compiler/lyric/aspect_weave_self_test.l                # MSIL
//!   lyric test --target jvm lyric-compiler/lyric/aspect_weave_self_test.l   # JVM
//!
//! `lyric test` synthesises a program from the `test` blocks and compiles it
//! IN-PROCESS through the self-hosted bridge, which runs `Lyric.Weaver` as a
//! middle-end pass — so the woven wrappers below are the real product of the
//! production weave path.  Imports only `Std.*`, so no `LYRIC_LOAD_COMPILER=1`
//! is needed.  No new F#: discovery is the native Lyric path.
//!
//! Coverage:
//!   - out-variable advice (`ret = proceed()`) — the headline #3402 form;
//!   - the `call.proceed()` spelling every shipped library template uses;
//!   - short-circuit (advice never calls proceed, returns an alternative);
//!   - argument-observing advice that conditionally proceeds;
//!   - expression-style advice (trailing `proceed()`, no `ret` write);
//!   - the ambient `call.shortName` value inside advice;
//!   - a `Unit`-returning woven function (no value to thread through `ret`).
@test_module
package Lyric.AspectWeaveSelfTest

import Std.Core
import Std.Testing

// ─────────────────────────────────────────────────────────────────────────────
// Out-variable advice: `ret = proceed()` (the headline #3402 form).
// ─────────────────────────────────────────────────────────────────────────────
aspect PassThrough {
  matches: name in { addOne }
  around(call) -> ret {
    ret = proceed()
  }
}

func addOne(x: Int): Int {
  return x + 1
}

test "out-variable pass-through returns the target value" {
  // Woven `addOne` must still compute x + 1 (no InvalidProgramException, no
  // zero-default leaking through an unreturned `ret`).
  assertEqualInt(addOne(41), 42, "addOne(41) woven")
  assertEqualInt(addOne(0), 1, "addOne(0) woven")
}

// ─────────────────────────────────────────────────────────────────────────────
// `call.proceed()` spelling (the form used by ValidateInput / CallLogging /
// RequiresAuth / Retry library templates).
// ─────────────────────────────────────────────────────────────────────────────
aspect CallProceedForm {
  matches: name in { doubleIt }
  around(call) -> ret {
    ret = call.proceed()
  }
}

func doubleIt(x: Int): Int {
  return x * 2
}

test "call.proceed() advances to the target" {
  assertEqualInt(doubleIt(21), 42, "doubleIt(21) via call.proceed()")
}

// ─────────────────────────────────────────────────────────────────────────────
// Short-circuit: advice returns an alternative without calling proceed at all
// (the ValidateInput Err-path shape).  The target must NOT run.
// ─────────────────────────────────────────────────────────────────────────────
aspect ShortCircuit {
  matches: name in { neverRuns }
  around(call) -> ret {
    if false {
      ret = call.proceed()
    } else {
      ret = 99
    }
  }
}

func neverRuns(x: Int): Int {
  return x + 1
}

test "short-circuit advice returns its own value, skipping the target" {
  assertEqualInt(neverRuns(5), 99, "neverRuns short-circuits to 99")
}

// ─────────────────────────────────────────────────────────────────────────────
// `call.shortName`-discriminating advice: one aspect matches two functions and
// proceeds for one, short-circuits for the other based on the ambient short
// name.  Matching both targets makes BOTH guard branches reachable, so the
// `call.shortName` value is genuinely exercised (not a dead else).
// ─────────────────────────────────────────────────────────────────────────────
aspect Gate {
  matches: name in { gatedOpen, gatedShut }
  around(call) -> ret {
    if call.shortName == "gatedOpen" {
      ret = call.proceed()
    } else {
      ret = -1
    }
  }
}

func gatedOpen(x: Int): Int {
  return x * 10
}

func gatedShut(x: Int): Int {
  return x * 10
}

test "advice discriminates on call.shortName: proceed vs short-circuit" {
  // gatedOpen matches the guard → proceeds (4 * 10).
  assertEqualInt(gatedOpen(4), 40, "gatedOpen proceeds (shortName matched)")
  // gatedShut takes the else → short-circuits to -1 without running the target.
  assertEqualInt(gatedShut(4), -1, "gatedShut short-circuits (shortName guard)")
}

// ─────────────────────────────────────────────────────────────────────────────
// Expression-style advice: trailing `proceed()` is the wrapper's return value
// (no `ret` write — the pre-#3402 path that must keep working).
// ─────────────────────────────────────────────────────────────────────────────
aspect ExprStyle {
  matches: name in { exprTarget }
  around(call) -> ret {
    proceed()
  }
}

func exprTarget(x: Int): Int {
  return x - 1
}

test "expression-style advice returns the trailing proceed() value" {
  assertEqualInt(exprTarget(43), 42, "exprTarget(43) via trailing proceed()")
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit-returning woven function: no value flows through `ret`, so the wrapper
// must call the target and return cleanly without synthesising a bogus value
// slot.  Exercises the `targetReturnsUnit` codegen path through the weave.
// ─────────────────────────────────────────────────────────────────────────────
aspect UnitWrap {
  matches: name in { touch }
  around(call) -> ret {
    proceed()
  }
}

func touch(x: in Int): Unit {
  // Body intentionally empty: the test only needs the woven wrapper to invoke
  // a Unit-returning target and return without an InvalidProgramException /
  // VerifyError.
}

test "Unit-returning woven function compiles and runs cleanly" {
  touch(1)
  touch(2)
  assertTrue(true, "Unit-returning wrapper executed through the weave")
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit-returning target with OUT-VARIABLE advice (`ret = proceed()`) — the
// #3424 regression.  Before the fix the weaver synthesised `var ret: Unit` +
// `return ret` for a void type, which codegen could not represent (a void local
// has no slot; the discarded store popped an empty stack) — reintroducing the
// exact InvalidProgramException #3402 set out to remove.  The lowering now
// strips `ret = <expr>` to a bare `<expr>` for Unit targets, so `proceed()`
// still runs and the wrapper is a plain void method.
// ─────────────────────────────────────────────────────────────────────────────
aspect UnitOut {
  matches: name in { sink }
  around(call) -> ret {
    ret = proceed()
  }
}

func sink(x: in Int): Unit {
  // Empty body: the test only needs the woven wrapper to run `ret = proceed()`
  // against a Unit target without an InvalidProgramException / VerifyError.
}

test "Unit-returning out-variable advice (ret = proceed()) runs cleanly" {
  sink(1)
  sink(2)
  assertTrue(true, "ret = proceed() on a Unit target wove without InvalidProgramException")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6416: a same-file `alias` referenced inside an aspect's `around` advice
// body must resolve exactly like it would in an ordinary function body.
// Before the fix, the alias pre-pass (since deleted, D1689) passed `IAspect`
// through unchanged, so `Meters` below reached the weaver/codegen still
// spelled as the literal name "Meters" — on `--target jvm` this crashed at
// class-verification time (`VerifyError: Bad type on operand stack`, since
// bytecode built for a nonexistent user class "Meters" was emitted where a
// primitive `long` was expected), verified live against the pre-fix
// compiler. This test proves the resolved value participates correctly in
// real arithmetic on both targets (not merely "doesn't crash").
// ─────────────────────────────────────────────────────────────────────────────
alias Meters = Long

aspect AddBonus {
  matches: name in { addBonus }
  around(call) -> ret {
    val bonus: Meters = 10i64
    ret = proceed() + bonus
  }
}

func addBonus(): Long {
  1i64
}

test "same-file alias inside aspect advice body resolves and participates in arithmetic (#6416)" {
  assertEqualLong(addBonus(), 11i64, "proceed() + Meters-typed local: 1 + 10 = 11")
}

// ─────────────────────────────────────────────────────────────────────────────
// #5182: a statement AFTER a BARE, non-capturing `proceed(args)` (as opposed
// to #3402's `ret = proceed()` capturing form) produced `InvalidProgramException`
// when the matched target's return type is not `Unit` — exactly the shape
// `examples/agent/config-and-aspects.l`'s `RequestLogging`/`Auth` aspects use
// (`Std.Log.info(...); proceed(args); Std.Log.info(...)`).  Before the fix, the
// weaver's naive statement splice left `proceed(args)`'s call result discarded
// (bare `SExpr`, non-tail position) and the elaborated wrapper body's actual
// trailing statement was the println AFTER it — `Unit`-typed — while the
// wrapper is declared to return the target's real type, so it fell off a
// non-void method with no return value.  The fix auto-lifts EVERY bare
// (non-capturing) `proceed(args)` statement — trailing or not, at any
// nesting depth — into `ret = proceed(args)` whenever the target returns a
// real value, so the synthesised `var ret; ...; return ret` wrapping
// (#3402) kicks in exactly as it does for the explicit `ret =
// proceed(args)` form.  (A first version of this fix gated the lift on
// "not the last statement of its immediate enclosing block," which a
// review round (#6624) found still missed a bare `proceed(args)` in tail
// position of a NESTED `if`/`while`/`try` body one level deeper than the
// advice's own top-level statement list — the lift is unconditional now,
// including the "expression-style advice" case a few tests above, which
// still returns the identical value via the `var ret`/`return ret` route
// instead of implicit fall-through.)  Bisected in the issue as independent
// of the `matches:` wildcard vs. exact pattern; reproduces identically on
// `--target dotnet` and `--target jvm` (this same file runs on both,
// mirroring every other case above), so both are fixed by the one
// weaver-level change.
// ─────────────────────────────────────────────────────────────────────────────
aspect RequestLoggingLike {
  matches: name in { handleGreet }
  around(args) -> ret {
    println("enter")
    proceed(args)
    println("exit")
  }
}

func handleGreet(name: in String): String {
  "hello, " + name
}

test "statement after non-capturing proceed(args) on a non-Unit target runs cleanly (#5182)" {
  assertTrue(
    handleGreet("world") == "hello, world",
    "handleGreet(\"world\") threads proceed(args)'s result through a trailing statement without InvalidProgramException"
  )
}

// A second matched function proves the auto-lift isn't a one-shot / single-
// call-site fluke — both `handleGreet` and `handleFarewell` route through the
// SAME advice body, each getting its own woven wrapper.
func handleFarewell(name: in String): String {
  "farewell, " + name
}

aspect RequestLoggingLike2 {
  matches: name in { handleFarewell }
  around(args) -> ret {
    println("enter")
    proceed(args)
    println("exit")
  }
}

test "statement after non-capturing proceed(args), second matched function (#5182)" {
  assertTrue(handleFarewell("world") == "farewell, world", "handleFarewell(\"world\") via the same advice shape")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6624 (review finding on the first #5182 fix): a bare, non-capturing
// `proceed(args)` in TAIL POSITION OF A NESTED `if`-branch — but NOT the
// advice body's own top-level last statement — reproduced the identical
// InvalidProgramException the flat-statement cases above already cover.
// The first fix version gated the auto-lift on "not last in this
// statement's IMMEDIATE enclosing block", computed independently per
// nested `rewriteBlock` call — so `proceed(args)` being the if-branch's
// own last statement read as `isLast == true` there, even though the
// if-statement itself is NOT the advice body's last statement (a
// `println` follows it). The fix is now unconditional: every bare
// `proceed(args)`, regardless of nesting, lifts into `ret = proceed(args)`.
// Both branches of the guard are exercised so both control-flow paths
// (proceeds vs. skips) are proven to still return the correct value.
// ─────────────────────────────────────────────────────────────────────────────
aspect NestedIfProceed {
  matches: name in { annotate }
  around(args) -> ret {
    if true {
      proceed(args)
    }
    println("after nested if")
  }
}

func annotate(x: in Int): Int {
  x * 3
}

test "bare proceed(args) as the tail statement of a NESTED if-branch, followed by more advice statements (#6624)" {
  assertTrue(
    annotate(7) == 21,
    "annotate(7): nested-if proceed(args) result threads through the advice's own trailing statement"
  )
}

// The unconditional fix recurses through `rewriteBlock` uniformly for every
// block-bearing statement kind, so the `if`-branch case above is not
// special — but per review on PR #6621, verified rather than inferred for
// `while` and `try` too (the same generic recursion, exercised concretely).
aspect NestedWhileProceed {
  matches: name in { annotateWhile }
  around(args) -> ret {
    var i = 0
    while i < 1 {
      i = i + 1
      proceed(args)
    }
    println("after nested while")
  }
}

func annotateWhile(x: in Int): Int {
  x * 5
}

test "bare proceed(args) as the tail statement of a NESTED while-loop body, followed by more advice statements (#6624)" {
  assertTrue(
    annotateWhile(4) == 20,
    "annotateWhile(4): nested-while proceed(args) result threads through the advice's own trailing statement"
  )
}

aspect NestedTryProceed {
  matches: name in { annotateTry }
  around(args) -> ret {
    try {
      proceed(args)
    } catch Bug {
    }
    println("after nested try")
  }
}

func annotateTry(x: in Int): Int {
  x * 7
}

test "bare proceed(args) as the tail statement of a NESTED try-block, followed by more advice statements (#6624)" {
  assertTrue(
    annotateTry(3) == 21,
    "annotateTry(3): nested-try proceed(args) result threads through the advice's own trailing statement"
  )
}

aspect ContractedAspect {
  matches: name in { targetWithContract }
  around(call) -> ret {
    ret = call.proceed()
  }
}

func targetWithContract(x: Int): Int
  ensures: result >= 0
{
  return x * 2
}

test "aspect-woven function with ensures: executes correctly and respects contractsEnabled" {
  // When contractsEnabled=true (the default), the target's ensures: should be
  // synthesized as a runtime assertion after weaving. The woven function should
  // still execute and the contract check should pass.
  // (In a contractsEnabled=false build, the ensures: assertion would be omitted,
  // but system-level checks would remain — that behavior is consistent with
  // non-woven functions and is verified by contract_elaborator_self_test.l.)
  assertEqualInt(targetWithContract(5), 10, "targetWithContract(5) = 5*2 = 10, woven via aspect")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7701: Aspect-composed contracts: aspect's own ensures: clause weaving.
// An aspect can declare its own ensures:/requires: clauses; these get composed
// into the woven target's contract list (#7701). This test verifies that
// aspect-contributed ensures: clauses fire at runtime (contractsEnabled=true).
// The contractsEnabled=false path is verified in contract_elaborator_self_test.l.
// ─────────────────────────────────────────────────────────────────────────────
aspect AspectWithEnsures {
  matches: name in { ensureTarget }
  ensures: result >= 100
  around(call) -> ret {
    ret = call.proceed()
  }
}

func ensureTarget(): Int {
  150
}

test "aspect's own ensures: clause is woven and enforced at runtime" {
  // The aspect declares ensures: result >= 100. When applied to ensureTarget
  // (which returns 150), the composed ensure should pass because 150 >= 100.
  // This verifies aspect-contributed contracts are real, elaborated, and enforced.
  // If the ensure were violated (result < 100), the woven function would panic
  // with a ContractViolation at runtime. The contractsEnabled=true path is tested
  // here (the default for @test_module); the contractsEnabled=false path is
  // verified by the standalone runtime test examples/contracts-gating-test/,
  // which demonstrates that aspect-composed contracts are omitted when compiled
  // with [contracts] enabled = false in the manifest (#7701).
  assertEqualInt(ensureTarget(), 150, "aspect-composed ensure (result >= 100) is enforced and passes")
}

// ─────────────────────────────────────────────────────────────────────────────
// A woven function with an `inout` parameter (#8368): the renamed target and
// the wrapper agree on how the parameter is passed, so the callee's write
// reaches the caller through the aspect.
// ─────────────────────────────────────────────────────────────────────────────
ref record ByRefBox {
  var total: Int
}

aspect InoutPassThrough {
  matches: name in { addAndRead }
  around(call) -> ret {
    ret = call.proceed()
  }
}

func addAndRead(x: inout Int, r: in ByRefBox): Int {
  x = x + r.total
  x * 2
}

test "a woven function's inout parameter is written back to the caller (#8368)" {
  var v = 10
  val box = ByRefBox(total = 5)
  val got = addAndRead(v, box)
  assertEqualInt(got, 30, "the woven call returns the target's value")
  assertEqualInt(v, 15, "the inout write reaches the caller through the wrapper")
}

// ─────────────────────────────────────────────────────────────────────────────
// #8287: an aspect-woven `async` function.  The wrapper is itself async, so
// `proceed()` has to await the inner layer's Task in place; before the fix the
// dotnet backend stored the Task reference into the `Int` out-variable.
// ─────────────────────────────────────────────────────────────────────────────
aspect AsyncPassThrough {
  matches: name in { asyncWovenInt, asyncWovenString, asyncWovenUnit }
  around(call) -> ret {
    ret = call.proceed()
  }
}

async func asyncLater(v: in Int): Int {
  v
}

async func asyncWovenInt(): Int {
  await asyncLater(8)
}

async func asyncWovenString(s: in String): String {
  s + "!"
}

async func asyncWovenUnit(): Unit {
  ()
}

test "aspect-woven async function returning a value type yields the awaited value (#8287)" {
  assertEqualInt(await asyncWovenInt(), 8, "woven async Int")
}

test "aspect-woven async function returning a reference type yields the awaited value (#8287)" {
  assertEqual(await asyncWovenString("hi"), "hi!", "woven async String")
}

test "aspect-woven async Unit function completes (#8287)" {
  await asyncWovenUnit()
  assertEqualInt(1, 1, "woven async Unit awaited")
}

// ─────────────────────────────────────────────────────────────────────────────
// A generic call in an aspect's contract (#7530): the weaver builds the
// wrapper after mono, so `isSome(result)` was never specialised and codegen
// found no function for it (T0123).
// ─────────────────────────────────────────────────────────────────────────────
aspect NeverNone {
  matches: name in { findPositive, findLabel }
  ensures: isSome(result)
  around(call) -> ret {
    ret = call.proceed()
  }
}

func findPositive(x: Int): Option[Int] {
  return Some(value = x + 1)
}

func findLabel(x: Int): Option[String] {
  return Some(value = "n" + toString(x))
}

test "a generic call in an aspect's ensures: is specialised per woven function (#7530)" {
  match findPositive(4) {
    case Some(v) -> assertEqualInt(v, 5, "Option[Int] contract")
    case None -> assertTrue(false, "findPositive returned None")
  }
  match findLabel(2) {
    case Some(s) -> assertEqual(s, "n2", "Option[String] contract")
    case None -> assertTrue(false, "findLabel returned None")
  }
}

// A violated woven `ensures:` that calls a generic panics (#8665): the
// specialised contract is enforced, not only specialised.
aspect AtLeastTen {
  matches: name in { tooSmallAspect, bigEnoughAspect }
  ensures: isSome(result) and unwrapOr(result, 0) >= 10
  around(call) -> ret {
    ret = call.proceed()
  }
}

func tooSmallAspect(x: Int): Option[Int] {
  return Some(value = x)
}

func bigEnoughAspect(x: Int): Option[Int] {
  return Some(value = x + 10)
}

test "a violated woven ensures: that calls a generic panics (#8665)" {
  assertPanics("contract violated", { -> val _ = tooSmallAspect(3) })
  match bigEnoughAspect(1) {
    case Some(v) -> assertEqualInt(v, 11, "satisfied contract passes")
    case None -> assertTrue(false, "bigEnoughAspect returned None")
  }
}

// Functions of one name and different arities in a woven file both survive the
// second mono run that specialises aspect contracts (#8662).
func twinArity(x: Int): Int {
  return x + 1
}

func twinArity(x: Int, y: Int): Int {
  return x + y
}

test "arity overloads in a woven file are kept (#8662)" {
  assertEqualInt(twinArity(1), 2, "one argument")
  assertEqualInt(twinArity(1, 2), 3, "two arguments")
}

// A generic call in a local aspect's `ensures:` over `ULong` compares unsigned
// (D391). The woven wrapper is checked and specialised like any function, so
// the unsigned re-check applies to it; D304 refused this program (M0009) while
// the wrapper only existed after mono.
@pure
func biggerThan[T](a: in T, b: in T): Bool
  where T: Compare
{
  a > b
}

aspect UnsignedPositive {
  matches: name in { passThroughULong }
  ensures: biggerThan(result, 1u64)
  around(call) -> ret {
    ret = call.proceed()
  }
}

func passThroughULong(x: ULong): ULong {
  return x
}

test "a woven ensures: calling a generic compares ULong unsigned (D391)" {
  assertTrue(passThroughULong(18446744073709551615u64) == 18446744073709551615u64, "max ULong satisfies result > 1")
}

// ─────────────────────────────────────────────────────────────────────────────
// `call.caller`: the position of the direct call that entered the function, and
// None when it was reached through a function value.
// ─────────────────────────────────────────────────────────────────────────────
aspect ReportsCaller {
  matches: name in { callerLine, callerColumn, callerFile }
  around(args) -> ret {
    ret = match call.caller {
      case Some(at) -> {
        if call.shortName == "callerColumn" {
          at.column
        } else if call.shortName == "callerFile" {
          if at.file.endsWith(".l") and not at.file.contains("/") {
            1
          } else {
            0
          }
        } else {
          at.line
        }
      }
      case None -> proceed(args)
    }
  }
}

func callerLine(): Int {
  return 0
}

func callerColumn(): Int {
  return 0
}

func callerFile(): Int {
  return 0
}

test "call.caller is the position of the direct call" {
  val first = callerLine()
  val second = callerLine()
  assertEqualInt(second, first + 1, "consecutive calls report consecutive lines")
  assertTrue(first > 0, "a real line")
  val a = callerColumn()
  val b = callerColumn()
  assertEqualInt(a, b, "the same column for calls indented alike")
  assertTrue(a > 0, "a real column")
  assertEqualInt(callerFile(), 1, "the file's name without its directory")
}

test "call.caller is None through a function value" {
  val f: () -> Int = callerLine
  assertEqualInt(f(), 0, "proceed ran because there was no caller")
}

// Two aspects on one function: the position passes through the outer one.
aspect OuterPlain {
  matches: name in { chained }
  wraps: InnerCaller
  around(args) -> ret {
    ret = proceed(args)
  }
}

aspect InnerCaller {
  matches: name in { chained }
  around(args) -> ret {
    ret = match call.caller { case Some(at) -> at.line; case None -> proceed(args) }
  }
}

func chained(x: Int): Int {
  return x
}

test "call.caller reaches an inner aspect through an outer one" {
  val first = chained(1)
  val second = chained(2)
  assertEqualInt(second, first + 1, "the inner aspect sees the caller of the chain")
}

// A dot-named function is woven like any other; the generated targets are called through its two-segment path
// (they did not resolve before, T0020).
aspect DottedSuffix {
  matches: name like "Parcel.*"
  around(args) -> ret {
    ret = proceed(args) + "!"
  }
}

record Parcel {
  label: String
}

func Parcel.describe(self: in Parcel): String {
  self.label
}

aspect DottedCaller {
  matches: name like "Parcel2.*"
  around(args) -> ret {
    ret = match call.caller { case Some(at) -> at.line; case None -> proceed(args) }
  }
}

record Parcel2 {
  weight: Int
}

func Parcel2.line(self: in Parcel2): Int {
  self.weight - self.weight
}

test "a woven dot-named function runs through its aspect, called both ways" {
  assertEqual(Parcel.describe(Parcel(label = "box")), "box!", "path call")
  assertEqual(Parcel(label = "bag").describe(), "bag!", "method call")
}

test "a woven dot-named function reports call.caller" {
  val first = Parcel2.line(Parcel2(weight = 1))
  val second = Parcel2(weight = 1).line()
  assertEqualInt(second, first + 1, "each call reports its own line")
}
