//! try_catch_expr_jvm_self_test.l — JVM try/catch-as-expression regression test
//! (#3193, epic #2663).
//!
//! `lowerTryCatchExpr` (jvm/codegen/05_stmts.l) routes the try body's value and
//! each catch arm's value through a single result slot so the operand stack is
//! empty at the join label.  Two properties matter and are pinned here:
//!
//!   - When every arm yields a value of the try-body type, the result slot is
//!     stored and loaded correctly: the normal (no-throw) path yields the try
//!     body's value and the throwing path yields the catch arm's value.  This
//!     is the regression guard for the #3193 change, which only narrows the
//!     value-less-catch-arm abort path and must leave valid cases untouched.
//!   - A catch arm that yields Unit while the try body yields a value is the
//!     documented type-checker gap #2042.  The JVM backend cannot route an
//!     absent value through the result slot, so it now aborts codegen with a
//!     source-located `error[J004]` diagnostic (replacing the unlocated panic
//!     from #2690) rather than emitting an unverifiable class.  That error path
//!     aborts compilation, so it is verified manually with
//!     `lyric build --target jvm` (see the issue / PR) rather than asserted at
//!     runtime here.
//!
//! Run by native `lyric test --target jvm`, which compiles this module in-process
//! through the self-hosted `Jvm.Bridge` (`compileToJarBundled`) and runs it under
//! `java`.  Imports only `Std.*`.
@test_module
package Jvm.TryCatchExprSelfTest

import Std.Core
import Std.Collections
import Std.Testing

// try/catch in expression position where BOTH arms yield an Int.  The trailing
// `r` is the function's value, so the try-catch expression's result slot must be
// loaded on every path.
func computeInt(n: Int): Int {
  val r = try {
    if n < 0 {
      panic("negative")
    }
    n * 2
  } catch Bug as _ {
    -1
  }
  r
}

// Same shape, String-valued, to pin the `astore`/`aload` result-slot variant
// (the Int case pins `istore`/`iload`).
func computeStr(n: Int): String {
  val r = try {
    if n == 0 {
      panic("zero")
    }
    "ok"
  } catch Bug as _ {
    "caught"
  }
  r
}

// The catch arm binds the exception and still yields a value: pins that the
// bind-name slot allocation does not disturb the result-slot routing.
func computeBound(n: Int): Int {
  val r = try {
    if n > 100 {
      panic("too big")
    }
    n + 1
  } catch Bug as e {
    0
  }
  r
}

// ── Tests ─────────────────────────────────────────────────────────────────────
test "try-catch expression: Int arms, no-throw path yields try-body value" {
  assertEqualInt(computeInt(5), 10, "5 * 2 = 10 (try body)")
  assertEqualInt(computeInt(21), 42, "21 * 2 = 42 (try body)")
}

test "try-catch expression: Int arms, throwing path yields catch-arm value" {
  assertEqualInt(computeInt(-1), -1, "negative -> caught -> -1 (catch arm)")
}

test "try-catch expression: String arms route through the aload result slot" {
  assertEqual(computeStr(3), "ok", "non-zero -> try body 'ok'")
  assertEqual(computeStr(0), "caught", "zero -> panic -> catch 'caught'")
}

test "try-catch expression: bound exception arm still yields a value" {
  assertEqualInt(computeBound(4), 5, "4 + 1 = 5 (try body)")
  assertEqualInt(computeBound(200), 0, "200 > 100 -> panic -> catch 0")
}

// ─────────────────────────────────────────────────────────────────────────────
// #5572: a try/catch expression whose success arm constructs a record with a
// `slice[Byte]`-typed local failed stackmap verification — the raw JDK
// primitive array (`s.getBytes()` -> `[B`) was stored into the constructor's
// arg slot whose StackMapTable entry (and the field descriptor) declare the
// erased `[Ljava/lang/Object;` slice shape, so the handler-entry frame
// disagreed with the dataflow type ("Stack map does not match the one at
// exception handler"; the plain no-try form failed the same way as "Bad type
// on operand stack" at the ctor invokespecial).  `lowerConstruction` (and
// annotated `slice[T]` local bindings) now box a primitive array into the
// erased representation via `coerceValueTo`.
// ─────────────────────────────────────────────────────────────────────────────
record BytesWrapper {
  tag: Int
  payload: slice[Byte]
}

// The direct form of the shape `_kernel_jvm/http_host.l` worked around by
// isolating the try/catch into the bytes-only `readAllAndClose` helper.
func buildWrapped(s: String): BytesWrapper {
  try {
    val bytes = s.getBytes()
    BytesWrapper(tag = 1, payload = bytes)
  } catch Bug as b {
    panic(b.message)
  }
}

// Same construction without the try/catch: the plain-form VerifyError repro.
func buildPlain(s: String): BytesWrapper {
  val bytes = s.getBytes()
  BytesWrapper(tag = 2, payload = bytes)
}

// Annotated `slice[Byte]` local bound straight from the FFI `[B` (the
// `coerceValueTo` let/val binding path).
func lengthViaAnnotatedLocal(s: String): Int {
  val bs: slice[Byte] = s.getBytes()
  bs.length
}

test "try-catch success arm constructs a record from a byte[] local (#5572)" {
  val w = buildWrapped("hi")
  assertEqualInt(w.tag, 1, "tag")
  assertEqualInt(w.payload.length, 2, "payload length through the field read")
  val p: slice[Byte] = w.payload
  val b0: Byte = p[0]
  assertEqualInt(b0.toInt(), 104, "payload[0] is 'h'")
}

test "plain construction from a byte[] local verifies and runs (#5572)" {
  val w = buildPlain("abc")
  assertEqualInt(w.tag, 2, "tag")
  assertEqualInt(w.payload.length, 3, "payload length")
}

test "annotated slice[Byte] local binds a byte[] initializer (#5572)" {
  assertEqualInt(lengthViaAnnotatedLocal("lyric"), 5, "length via annotated local")
}

// `catch Exception` catches every panic, like `catch Bug`; on the JVM it
// used to lower to a nonexistent class `Exception`, so the method threw
// `NoClassDefFoundError` the first time it ran (#7243).
func caughtAsException(fail: in Bool): String {
  try {
    if fail {
      panic("boom")
    }
    "ok"
  } catch Exception as e {
    "caught: " + e.message
  }
}

test "catch Exception catches a panic, like catch Bug" {
  assertEqual(caughtAsException(false), "ok", "no panic")
  assertEqual(caughtAsException(true), "caught: boom", "the panic is caught with its message")
}

// ── #10369: a `try` as the value of an `else if` branch of a `val` ──────────
//
// The first branch yields `None`, so the value's type comes from the later
// branches, and the catch records its message through a field of a list
// element before yielding `None` (the shape of `codegenNativeBundle`).
record Tried {
  name: String
}

ref record TriedLog {
  var seen: List[String]
}

record TriedUnit {
  log: TriedLog
}

func triedName(s: in String): Option[Tried] {
  if s == "bad" {
    panic("nope")
  }
  Some(value = Tried(name = s))
}

func elseIfTry(units: in List[TriedUnit], tolerate: in Bool, s: in String): String {
  val found = if units.count == 0 {
    None
  } else if tolerate {
    try {
      triedName(s)
    } catch Bug as b {
      units[0].log.seen.add(b.message)
      None
    }
  } else {
    triedName(s)
  }
  match found {
    case Some(t) -> t.name
    case None -> "none"
  }
}

test "a try is the value of an else-if branch (#10369)" {
  val units: List[TriedUnit] = newList()
  assertEqual(elseIfTry(units, true, "a"), "none", "the first branch")
  units.add(TriedUnit(log = TriedLog(seen = newList())))
  assertEqual(elseIfTry(units, true, "a"), "a", "the try body")
  assertEqual(elseIfTry(units, true, "bad"), "none", "the catch")
  assertEqual(elseIfTry(units, false, "c"), "c", "the else branch")
  assertEqualInt(units[0].log.seen.count, 1, "the catch ran once")
}
