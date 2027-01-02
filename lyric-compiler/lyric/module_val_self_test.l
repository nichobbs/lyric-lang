//! module_val_self_test.l — regression test for module-level `val` declarations
//! (M5.2 stage 3: module-level vals as static readonly fields).
//!
//! Module-level vals at package scope are emitted as static readonly fields
//! initialized in the host-class .cctor.  Two paths exist:
//!
//!   - Literal Int/Bool/Char/Unit inits: inlined into `constValues` by the
//!     token pre-scan; `EPath` emits `ldc.i4` directly (no static field).
//!   - All other inits (String literals, binary ops, function calls, etc.):
//!     emitted as a static field; `EPath` emits `ldsfld <field-token>`.
//!
//! The tests below exercise both paths and verify that function bodies can
//! read module-level vals of each kind at runtime.
//!
//! An untyped (no `: Type` annotation) module-level val whose type must be
//! inferred from its initializer is a THIRD path, gated on #5298: the token
//! pre-scan used to default an untyped val's recorded MSIL type to `MObject`
//! regardless of what the initializer actually produced, so a later `.length`
//! read mis-dispatched through the List/IList fallback and crashed at runtime
//! with `InvalidCastException: String -> IList`. `untypedGreeting` below
//! covers the regression. `untypedNegInt` covers the same bug class for a
//! negative-literal `Int` (`EPrefix(PreNeg, ...)`, #5300), a follow-up gap
//! the inference function initially missed.
//!
//! JVM target parity is tracked in issue #2210.  The JVM emitter currently
//! no-ops on `IVal` items at package scope; this CI step covers MSIL only.
//!
//! Untyped module vals whose initializer is a CALL or a numeric conversion
//! (`1800000.toLong()`, `mkLong()`, `s.length`) are a fourth path: the
//! pre-scan predicted `MObject` for them while the field took the
//! initializer's real type (`int64`/`int32`).  Copying such a val into a
//! local (`val cap = untypedLongConv`) stored the raw integer into an
//! `object`-typed local, and the next use `unbox.any`'d it: an uncatchable
//! AccessViolationException that killed the process.  The cases at the end
//! of the file read each such val through a local and through arithmetic,
//! including from a function declared BEFORE the val.
//!
//! Also covers `extern type`-typed module vals: the #1576 codegen fix ensures
//! that a `val` whose type is a reference-typed `extern type` (e.g. `StringBuilder`)
//! encodes its FieldDef signature as `ELEMENT_TYPE_CLASS + TypeRef` (correct CLR
//! FQN) rather than `ELEMENT_TYPE_OBJECT`, and that the `.cctor` properly
//! initializes the field.
//!
//! Runs in CI via:
//!
//!   lyric test lyric-compiler/lyric/module_val_self_test.l
@test_module
package Lyric.ModuleValSelfTest

import Std.Core
import Std.Testing

// ── Extern-type val test infrastructure (#1576) ───────────────────────────────
// StringBuilder is a reference-typed extern: its FieldDef must encode as
// ELEMENT_TYPE_CLASS + TypeRef, not ELEMENT_TYPE_OBJECT.
extern type SB = "System.Text.StringBuilder"

@externTarget("System.Text.StringBuilder..ctor")
func newSb(): SB = ()

@externTarget("System.Text.StringBuilder.ToString")
@externInstance
func sbToString(sb: in SB): String = ()

// ── Literal inits (inline ldc.i4 path) ────────────────────────────────────────
// Literal IVal items (Int/Bool in the ldc.i4 range) DO emit a FieldDef row
// (fieldDefRow increments unconditionally in Pass 1b), but they are NOT entered
// into staticValTokens.  EPath reads them via constValues and emits ldc.i4
// directly — no ldsfld.  The FieldDef row allocation is required for correct
// token alignment of all subsequent IVal/IConst/IFunc items.
val literalInt: Int = 42

val literalBool: Bool = true

val derivedLit: Int = literalInt

// EPath referencing an earlier literal val
// ── Non-literal inits (static field path) ─────────────────────────────────────
// Not a literal `moduleValLiteralMsil` inlines: a static field, read with ldsfld.
val greeting: String = "Hello, World"

val computedSum: Int = 1 + 1

// EBinop → non-literal, static field
val negated: Int = 0 - 55

// EBinop → non-literal, static field
// Reference-typed extern val: initialized via newSb() in .cctor (#1576).
val sharedSb: SB = newSb()

// ── Untyped inits (type must be inferred from the initializer, #5298) ────────
// No `: String` annotation: before the fix, the pre-scan recorded MObject for
// this field's read type (instead of the String the initializer actually
// produces), so `.length` below crashed with InvalidCastException.
val untypedGreeting = "https://"

func untypedGreetingLength(): Int {
  untypedGreeting.length
}

// `-40` parses as EPrefix(PreNeg, ELiteral(LInt(40))) (#5300): before the
// fix, inferUntypedStaticValMsilType fell through to MObject for this AST
// shape even though the field's real FieldDef type is Int32 — the same
// "recorded type != real field type" bug class as #5298, triggered by a
// negative literal instead of a string.
val untypedNegInt = -40

func untypedNegIntPlusTen(): Int {
  untypedNegInt + 10
}

// ── #5301: dedicated coverage for the other inferUntypedStaticValMsilType
// branches — LFloat, EInterpolated, and an explicit-i64-suffix LInt — none
// of which were exercised by untypedGreeting/untypedNegInt above.
val untypedPi = 3.14

func untypedPiTimesTwo(): Double {
  untypedPi * 2.0
}

val untypedMsg = "n=${untypedGreeting.length}"

func untypedMsgLength(): Int {
  untypedMsg.length
}

val untypedBig = 5000000000i64

func untypedBigPlusOne(): Long {
  untypedBig + 1i64
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────────────────────
test "literal Int val resolves correctly" {
  assertEqualInt(literalInt, 42, "literalInt")
}

test "literal Bool val resolves correctly" {
  assertTrue(literalBool, "literalBool")
}

test "derived literal val (val-of-val) resolves correctly" {
  assertEqualInt(derivedLit, 42, "derivedLit")
}

test "String val resolves via static field" {
  assertEqual(greeting, "Hello, World", "greeting")
}

test "computed Int val resolves via static field" {
  assertEqualInt(computedSum, 2, "computedSum")
}

test "negated Int val resolves via static field" {
  assertEqualInt(negated, -55, "negated")
}

test "module-level val usable in local expression" {
  val doubled = literalInt * 2
  assertEqualInt(doubled, 84, "doubled literalInt")
}

test "module-level String val usable in string operations" {
  val len = greeting.length
  assertEqualInt(len, 12, "greeting.length")
}

test "extern-type val initialized in .cctor (#1576)" {
  val result = sbToString(sharedSb)
  assertEqual(result, "", "extern-type val is non-null: empty StringBuilder produces empty string")
}

test "untyped module-level String val infers String, not MObject (#5298)" {
  assertEqualInt(untypedGreeting.length, 8, "untypedGreeting.length")
}

test "untyped module-level String val readable from a helper function (#5298)" {
  assertEqualInt(untypedGreetingLength(), 8, "untypedGreetingLength()")
}

test "untyped negative-literal Int val infers Int, not MObject (#5300)" {
  assertEqualInt(untypedNegInt, -40, "untypedNegInt")
}

test "untyped negative-literal Int val usable in arithmetic via a helper function (#5300)" {
  assertEqualInt(untypedNegIntPlusTen(), -30, "untypedNegIntPlusTen()")
}

test "untyped float-literal val infers Double, not MObject (#5301)" {
  assertTrue(untypedPi == 3.14, "untypedPi")
}

test "untyped float-literal val usable in arithmetic via a helper function (#5301)" {
  assertTrue(untypedPiTimesTwo() == 6.28, "untypedPiTimesTwo()")
}

test "untyped interpolated-string val infers String, not MObject (#5301)" {
  assertEqualInt(untypedMsg.length, 3, "untypedMsg.length (\"n=8\")")
}

test "untyped interpolated-string val readable from a helper function (#5301)" {
  assertEqualInt(untypedMsgLength(), 3, "untypedMsgLength()")
}

test "untyped explicit-i64-suffix val infers Long, not MObject (#5301)" {
  assertTrue(untypedBig == 5000000000i64, "untypedBig")
}

test "untyped explicit-i64-suffix val usable in arithmetic via a helper function (#5301)" {
  assertTrue(untypedBigPlusOne() == 5000000001i64, "untypedBigPlusOne()")
}

// ── Untyped vals initialised by a call / numeric conversion ────────────────────
// `readsLongCapEarly` is declared BEFORE `untypedLongConv`, so its read is
// lowered before the val's own initializer is.
func readsLongCapEarly(): Bool {
  val cap = untypedLongConv
  val start = mkLong()
  start + cap - start == cap
}

val untypedLongConv = 1800000.toLong()

func mkLong(): Long {
  5000000.toLong()
}

val untypedCallLong = mkLong()

val untypedStrLen = untypedGreeting.length

val untypedDoubleConv = 3.toDouble()

func timeoutExceeded(nowMs: in Long, startMs: in Long): Bool {
  val timeoutMs = untypedLongConv
  nowMs - startMs > timeoutMs
}

test "untyped val initialised by a numeric conversion copies into a local and unboxes safely" {
  assertTrue(readsLongCapEarly(), "readsLongCapEarly()")
}

test "untyped Long val feeds Long subtract-and-compare through a local" {
  assertTrue(timeoutExceeded(5000000.toLong(), 1.toLong()), "5000000 - 1 > 1800000")
  assertTrue(not timeoutExceeded(1900000.toLong(), 1000000.toLong()), "1900000 - 1000000 <= 1800000")
}

test "untyped val initialised by a function call keeps the callee's Long type" {
  val copy = untypedCallLong
  assertTrue(copy - 1.toLong() == 4999999.toLong(), "untypedCallLong - 1")
}

test "untyped val initialised by .length keeps Int" {
  val n = untypedStrLen
  assertEqualInt(n + 1, 9, "untypedStrLen + 1")
}

test "untyped Double-conversion val copies into a local" {
  val d = untypedDoubleConv
  assertTrue(d + 0.5 == 3.5, "untypedDoubleConv + 0.5")
}

// #8894: a parenthesised `()` emitted a `.cctor` the token pre-scan had not counted, so every later method token pointed at
// the method before it.
val parenthesisedUnit: Unit = (())

func declaredAfterParenthesisedUnit(): Int {
  10
}

test "a parenthesised unit val leaves later method tokens in place (#8894)" {
  assertEqualInt(declaredAfterParenthesisedUnit(), 10, "the function after the val")
}
