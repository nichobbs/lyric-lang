//! block_shadow_self_test.l — runtime regression test for general nested-block
//! variable shadowing on both self-hosted backends (#5191, D-progress-602).
//!
//! Before the fix, a nested `{ … }` block that re-bound a name already live in
//! an enclosing scope reused the enclosing binding's local slot AND never
//! restored the enclosing name→slot mapping on block exit, so the outer binding
//! read the inner (shadow) value after the block.  The bug was spawn-independent
//! and identical on MSIL and JVM: `val t = 7; if c { val t = 99 }; t` returned
//! `99`, not `7`.
//!
//!
//! Cases 21–22 (#6595, MSIL only) cover the same class of defect in a
//! DIFFERENT per-block-scope map: `FuncCtx.varEnumTypes` (the enum-typed-
//! local bookkeeping added by #5995 for bare-case `match` scrutinees).
//! `varEnumTypes.add` was called unguarded, so re-binding a name already
//! tracked there (legal shadowing) crashed with `Map.add`'s duplicate-key
//! `ArgumentException`; and even once guarded, `varEnumTypes` was never
//! wired into the `scopeUndoMsil` log the other per-scope maps use, so an
//! inner block's enum-typed shadow of a DIFFERENT enum type permanently
//! leaked past the block's exit, corrupting a later bare `match` against the
//! OUTER binding.
//!
//! Run by the native `lyric test` on BOTH targets (like `bitwise_self_test.l`):
//!   lyric test --target dotnet lyric-compiler/lyric/block_shadow_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/block_shadow_self_test.l
//! `lyric test` synthesises a program from the `test` blocks and compiles it
//! in-process through the self-hosted `Msil.Bridge` / `Jvm.Bridge`, then asserts
//! every embedded value.  Imports only `Std.*` (no `LYRIC_LOAD_COMPILER=1`).
@test_module
package Lyric.BlockShadowSelfTest

import Std.Core
import Std.Testing
import Std.Collections

// A runtime-evaluated condition the codegen cannot fold away, so the shadowed
// branch is really emitted.
func cond(x: in Int): Bool {
  x > 0
}

// 1. Plain `val` shadow in an `if`-then; the enclosing `t` must survive.
func plainShadow(): Int {
  val t = 7
  if cond(1) {
    val t = 99
    assertEqualInt(t, 99, "inner t is 99")
  }
  t
}

// 2. Shadow in both arms of an `if`/`else`.
func ifElseShadow(): Int {
  val t = 3
  if cond(1) {
    val t = 50
    assertEqualInt(t, 50, "then-arm t")
  } else {
    val t = 60
  }
  t
}

// 3. Doubly-nested shadow; the middle binding must survive the innermost block.
func nestedShadow(): Int {
  val t = 1
  if cond(1) {
    val t = 2
    if cond(1) {
      val t = 3
      assertEqualInt(t, 3, "innermost t")
    }
    return t
  }
  t
}

// 4. Shadow inside a `while` body; the enclosing `t` survives the loop.
func loopShadow(): Int {
  val t = 11
  var i = 0
  while i < 3 {
    val t = 100
    i = i + 1
  }
  t
}

// 5. `var` reassignment through a nested block still mutates the enclosing var
//    (assignment is not a rebind, so the slot is preserved either way).
func varMutateThroughBlock(): Int {
  var t = 5
  if cond(1) {
    t = 20
  }
  t
}

// 6. Shadow in a `match` arm; the enclosing `t` survives.
func matchArmShadow(): Int {
  val t = 8
  val o: Option[Int] = Some(value = 42)
  match o {
    case Some(v) -> {
      val t = 999
    }
    case None -> ()
  }
  t
}

// 7. Value-producing block (`if`-expression branch) shadow; the enclosing `t`
//    survives while the inner `t` is the branch value.
func valueBlockShadow(): Int {
  val t = 4
  val r = if cond(1) { val t = 77; t + 1 } else { 0 }
  t + r
}

// 8. Reference-typed shadow (`String`); the enclosing binding survives.
func refShadow(): String {
  val s = "outer"
  if cond(1) {
    val s = "inner"
  }
  s
}

// 10. Shadow declared directly in a `scope { }` body — the one construct D119
//     slice S4 ships real semantics for (#5204).  A bare `scope` (no `spawn`)
//     still opens/closes its executor on the JVM; the enclosing `t` must survive.
func scopeBodyShadow(): Int {
  val t = 7
  scope {
    val t = 99
  }
  t
}

// 11. Match-arm PATTERN BINDING shadowing an outer binding of the SAME frame
//     type (Int payload vs Int outer — the slot-REUSE path, docs/59 §4.1): the
//     helper's declared `Option[Int]` return resolves the payload to a real
//     Int, so before the fix `allocSlot` reused the outer `v`'s slot and the
//     payload clobbered it.
func mkIntOpt(x: in Int): Option[Int] {
  Some(value = x)
}

func matchBindShadowSameType(): Int {
  val v = 7
  val r = match mkIntOpt(100) { case Some(v) -> v + 1; case None -> 0 }
  assertEqualInt(r, 101, "arm binding reads the payload")
  v
}

// 12. Match-arm pattern binding shadowing an outer binding of a DIFFERENT
//     frame type (erased-Object payload vs String outer — the remap-LEAK path):
//     the arm's fresh slot was already taken pre-fix, but the name→slot remap
//     leaked until the enclosing block exit, so the outer read went to the
//     arm's slot.
func matchBindShadowDifferentType(): String {
  val name = "outer"
  val o: Option[Int] = Some(value = 5)
  var seen = 0
  match o {
    case Some(name) -> {
      seen = seen + 1
    }
    case None -> ()
  }
  assertEqualInt(seen, 1, "arm body ran")
  name
}

// 13. Guard expression reads: the guard sees the ARM binding (shadowing the
//     outer `k`) plus an untouched outer `limit`; after the match the outer
//     `k` is intact.
func guardReadsBindingAndOuter(): Int {
  val k = 3
  val limit = 5
  val got = match mkIntOpt(9) { case Some(k) if k > limit -> k; case Some(k) -> 0 - k; case None -> 0 }
  assertEqualInt(got, 9, "guarded arm selected on the ARM k")
  k
}

// 14. Nested match arms re-binding the same name: the inner arm's `p` shadows
//     the outer arm's `p`; after the inner match the outer arm's binding is
//     intact, and after both the function-level `p` is intact.
func nestedMatchArms(): Int {
  val p = 1
  var innerSeen = 0
  var outerAfterInner = 0
  match mkIntOpt(10) {
    case Some(p) -> {
      match mkIntOpt(20) {
        case Some(p) -> {
          innerSeen = p
        }
        case None -> ()
      }
      outerAfterInner = p
    }
    case None -> ()
  }
  assertEqualInt(innerSeen, 20, "inner arm p")
  assertEqualInt(outerAfterInner, 10, "outer arm p survives the inner match")
  p
}

// 15. Range-`for` loop-variable bind shadowing an outer val (same frame type).
func forLoopBindShadow(): Int {
  val i = 42
  var sum = 0
  for i in 0 ..< 5 {
    sum = sum + i
  }
  assertEqualInt(sum, 10, "loop summed its own counter")
  i
}

// 16. Collection-`for` element bind shadowing an outer val.  Iterates a
//     `toArray()` slice: on MSIL the element is a typed Int (slot-reuse path
//     against the outer Int), on the JVM it is an erased Object (remap-leak
//     path) — one case covers both shapes across targets.  (A bare list
//     LITERAL iterable is deliberately not used here: MSIL's erased
//     `List<object>` element arithmetic is a separate pre-existing gap.)
func forElemBindShadow(): Int {
  val x = 100
  val data: List[Int] = newList()
  data.add(1)
  data.add(2)
  data.add(3)
  var total = 0
  for x in data.toArray() {
    total = total + x
  }
  assertEqualInt(total, 6, "loop summed its own elements")
  x
}

// 17. Or-pattern re-binding inside one arm scope: both alternatives populate
//     the same arm-local slot, and the outer same-named binding survives.
func orPatternBindShadow(): Int {
  val x = 55
  val r1: Result[Int, Int] = Ok(value = 4)
  val r2: Result[Int, Int] = Err(error = 9)
  var sum = 0
  match r1 {
    case Ok(x) | Err(x) -> {
      sum = sum + x
    }
  }
  match r2 {
    case Ok(x) | Err(x) -> {
      sum = sum + x
    }
  }
  assertEqualInt(sum, 13, "or-pattern bound from either alternative")
  x
}

// 9. Sibling `match`-arm scopes reusing the same binding name; each arm is
//    independent and both contribute.
func siblingScopes(): Int {
  var total = 0
  val o1: Option[Int] = Some(value = 1)
  match o1 {
    case Some(x) -> {
      total = total + x
    }
    case None -> ()
  }
  val o2: Option[Int] = Some(value = 10)
  match o2 {
    case Some(x) -> {
      total = total + x
    }
    case None -> ()
  }
  total
}

test "plain val shadow in if-then leaves the outer binding intact" {
  assertEqualInt(plainShadow(), 7, "plainShadow")
}

test "shadow in both if/else arms leaves the outer binding intact" {
  assertEqualInt(ifElseShadow(), 3, "ifElseShadow")
}

test "doubly-nested shadow returns the middle binding" {
  assertEqualInt(nestedShadow(), 2, "nestedShadow")
}

test "shadow inside a loop body leaves the outer binding intact" {
  assertEqualInt(loopShadow(), 11, "loopShadow")
}

test "var reassignment through a nested block mutates the outer var" {
  assertEqualInt(varMutateThroughBlock(), 20, "varMutateThroughBlock")
}

test "shadow in a match arm leaves the outer binding intact" {
  assertEqualInt(matchArmShadow(), 8, "matchArmShadow")
}

test "value-producing block shadow leaves the outer binding intact" {
  assertEqualInt(valueBlockShadow(), 82, "valueBlockShadow")
}

test "reference-typed shadow leaves the outer binding intact" {
  assertEqual(refShadow(), "outer", "refShadow")
}

test "sibling match-arm scopes each bind independently" {
  assertEqualInt(siblingScopes(), 11, "siblingScopes")
}

test "shadow directly in a scope body leaves the outer binding intact" {
  assertEqualInt(scopeBodyShadow(), 7, "scopeBodyShadow")
}

test "match-arm pattern bind of the same frame type leaves the outer binding intact" {
  assertEqualInt(matchBindShadowSameType(), 7, "matchBindShadowSameType")
}

test "match-arm pattern bind of a different frame type leaves the outer binding intact" {
  assertEqual(matchBindShadowDifferentType(), "outer", "matchBindShadowDifferentType")
}

test "guard reads the arm binding and the outer binding survives the match" {
  assertEqualInt(guardReadsBindingAndOuter(), 3, "guardReadsBindingAndOuter")
}

test "nested match arms shadow independently at each level" {
  assertEqualInt(nestedMatchArms(), 1, "nestedMatchArms")
}

test "range-for loop variable shadow leaves the outer binding intact" {
  assertEqualInt(forLoopBindShadow(), 42, "forLoopBindShadow")
}

test "collection-for element shadow leaves the outer binding intact" {
  assertEqualInt(forElemBindShadow(), 100, "forElemBindShadow")
}

test "or-pattern arm binds shadow and restore the outer binding" {
  assertEqualInt(orPatternBindShadow(), 55, "orPatternBindShadow")
}

// #5572: a binding statement followed by a parenthesized boolean-chain tail
// expression on the next line.  This mis-parsed as a CALL of the binding's
// initializer value (`toInt(c)(cp >= 48 …)`) because the lexer inserts no
// statement ends inside braces — the binding then never existed for the tail
// expression ("reference 'cp' resolves to no local" from the JVM bundled-
// stdlib compile).  The parser now line-gates the postfix `(` / `[` forms
// (`postfixOnSameLine`); this runtime case pins the statement boundary AND
// the value-position lowering of the nested parenthesized chain on both
// targets (the `_kernel_jvm/http_server.l` `isHexDigit` shape).
func isHexCode(cp: in Int): Bool {
  val base = cp + 0;
  (base >= 48 and base <= 57) or (base >= 97 and base <= 102) or (base >= 65 and base <= 70)
}

test "paren boolean-chain tail after a binding is its own statement" {
  assertTrue(isHexCode(48), "digit 0")
  assertTrue(isHexCode(57), "digit 9")
  assertTrue(isHexCode(97), "lower a")
  assertTrue(isHexCode(70), "upper F")
  assertFalse(isHexCode(47), "below digits")
  assertFalse(isHexCode(58), "between digits and uppercase")
  assertFalse(isHexCode(200), "above hex range")
}

// 18. #5522: a `catch` exception binding shadowing an outer binding of the
//     SAME frame type — the slot-REUSE path.  Both the outer and inner
//     bindings are catch-exception bindings (always erased-object typed on
//     both backends), so before the fix `allocSlot(fctx/ctx, bname, exTy)`
//     had no scope bracket and reused the outer `e`'s slot for the inner
//     catch, clobbering it: reading `e` after the inner catch returned the
//     INNER exception's message instead of the outer one's.
func catchBindShadowSameType(): String {
  var outerSeen = "unset"
  try {
    panic("outer-boom")
  } catch Bug as e {
    outerSeen = e.message
    try {
      panic("inner-boom")
    } catch Bug as e {
      assertTrue(e.message.contains("inner-boom"), "inner e reads the inner exception")
    }
    assertTrue(e.message.contains("outer-boom"), "outer e survives the inner catch")
  }
  outerSeen
}

// 19. #5522: a `catch` exception binding shadowing an outer binding of a
//     DIFFERENT frame type (Int outer vs erased-object exception) — the
//     remap-LEAK path.  Pre-fix, the catch's fresh slot was allocated (types
//     differ so no reuse), but with no scope bracket the name→slot remap for
//     `e` leaked past the catch handler, so reading `e` afterward resolved to
//     the exception's slot instead of the outer Int.
func catchBindShadowDifferentType(): Int {
  val e = 42
  try {
    panic("boom")
  } catch Bug as e {
    assertTrue(e.message.contains("boom"), "catch binding reads the exception")
  }
  e
}

test "catch binding shadow of the same frame type leaves the outer binding intact" {
  assertTrue(catchBindShadowSameType().contains("outer-boom"), "catchBindShadowSameType")
}

test "catch binding shadow of a different frame type leaves the outer binding intact" {
  assertEqualInt(catchBindShadowDifferentType(), 42, "catchBindShadowDifferentType")
}

// 21. #6595: a nested block's enum-typed shadow of an outer binding of the
//     SAME enum type — the duplicate-key crash repro.  Before the fix,
//     `fctx.varEnumTypes.add("a", "Color")` was called unguarded for both the
//     outer and the inner `val a: Color = …` binding, and `Map.add` throws
//     `ArgumentException` on the duplicate key (same defect class as the
//     weaver's #1296 duplicate-key crash).  Legal shadowing (#5191) must
//     compile; a bare `match a { … }` must resolve against `Color` both
//     inside the block and after it exits.
enum Color {
  case Red
  case Blue
}

func colorShadowSameType(): String {
  val a: Color = Red
  if cond(1) {
    val a: Color = Blue
    val inner = match a { case Red -> "red"; case Blue -> "blue" }
    assertEqual(inner, "blue", "inner a resolves as Blue")
  }
  match a {
    case Red -> "red"
    case Blue -> "blue"
  }
}

// 22. #6595: a nested block's enum-typed shadow of an outer binding of a
//     DIFFERENT enum type — the scope-undo defect.  `varEnumTypes` was never
//     registered with the scope-undo log the way `slots`/`types` are
//     (`recordScopeUndoMsil` / `exitBlockScopeMsil`), so the inner shadow's
//     `Frame` mapping for `a` permanently overwrote the outer `Color`
//     mapping past the inner block's exit: a bare `match a { case Red -> }`
//     after the block would try to resolve `Red`/`Blue` against `Frame`'s
//     case table instead of `Color`'s.
enum Frame {
  case Open
  case Closed
}

func frameShadowDifferentType(): String {
  val a: Color = Blue
  if cond(1) {
    val a: Frame = Open
    val inner = match a { case Open -> "open"; case Closed -> "closed" }
    assertEqual(inner, "open", "inner a resolves against Frame")
  }
  match a {
    case Red -> "red"
    case Blue -> "blue"
  }
}

test "enum-typed shadow of the same enum type compiles and resolves both bindings" {
  assertEqual(colorShadowSameType(), "red", "colorShadowSameType")
}

test "enum-typed shadow of a different enum type restores the outer enum's resolution on block exit" {
  assertEqual(frameShadowDifferentType(), "blue", "frameShadowDifferentType")
}

// #10258: a statement-position `unsafe { }` is a plain block at run time.  It
// used to fail the typed IR's census (I0002) and, past that, every backend
// refused its `XUnsafe` node (I0004).
func unsafeBlockEffects(n: in Int): Int {
  var total = n
  unsafe { val extra = n + 1; total = total + extra }
  total
}

func unsafeBlockShadow(n: in Int): Int {
  val t = n
  unsafe { val t = 99; assert(t == 99) }
  t
}

test "a statement-position unsafe block runs as a plain block (#10258)" {
  assertEqualInt(unsafeBlockEffects(3), 7, "assignment through the block reaches the function")
  assertEqualInt(unsafeBlockShadow(7), 7, "a binding in the block does not leak out")
}
