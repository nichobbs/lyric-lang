//! tir_await_hoist_self_test.l - Lyric.Tir.AwaitHoist (docs/70 §7.2, D504): await hoisting on TIR.
//!
//! Each case builds a small async package into TIR, hoists its awaits, and checks that the output verifies and
//! that no `await` is left at a non-empty stack: every operand ahead of an awaiting operand is a local read.
@test_module
package Lyric.TirAwaitHoistSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Resolve
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Verify
import Lyric.Tir.Walk
import Lyric.Tir.AwaitHoist
import Lyric.Tir.Contracts

record Hoisted {
  pb: PackageBuild
  before: PackageBuild
  diagnostics: Int
}

func hoistOf(src: in String): Hoisted {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  Hoisted(pb = hoistAwaitsBundle(bundle)[0], before = pb, diagnostics = cr.diagnostics.count)
}

/// `src` built, its contracts lowered into the bodies, then hoisted: the order of the pipeline.
func hoistedAfterContracts(src: in String): Hoisted {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  val elaborated = elaborateBundle(cr.symbols.interner, bundle, true)
  Hoisted(pb = hoistAwaitsBundle(elaborated)[0], before = elaborated[0], diagnostics = cr.diagnostics.count)
}

func assertHoisted(h: in Hoisted, what: in String): Unit {
  assertEqualInt(h.diagnostics, 0, what + ": the source checks")
  assertTrue(h.before.total > 0, what + ": the source has bodies")
  assertEqualInt(h.before.built, h.before.total, what + ": every body builds")
  val ds = verifyPackage(h.pb.pkg, newList())
  assertEqualInt(
    ds.count,
    0,
    what + ": verifies" + (if ds.count > 0 { " " + renderVerifyDiag("t", ds[0]) } else { "" })
  )
}

/// How many calls have an `await` among their arguments ahead of which another argument sits: the hazard.
func stackedAwaits(pb: in PackageBuild): Int {
  val acc: List[Int] = newList()
  acc.add(0)
  val w = newWalker(pre = { e: TExpr -> skipQuantifier(e) }, post = { e: TExpr -> countStacked(acc, e) })
  for f in pb.pkg.funcs {
    match f.body {
      case Some(b) -> {
        walkExpr(w, b)
      }
      case None -> ()
    }
  }
  acc[0]
}

/// A quantifier is never evaluated as code, so its awaits are not stacked ones.
func skipQuantifier(e: in TExpr): Option[TExpr] {
  match e.kind {
    case XForall(_, _, _) -> Some(value = e)
    case XExists(_, _, _) -> Some(value = e)
    case _ -> None
  }
}

func isAwait(e: in TExpr): Bool {
  match e.kind {
    case XAwait(_) -> true
    case _ -> false
  }
}

func countStacked(acc: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XCall(_, args) -> {
      var i = 0
      for a in args {
        match a {
          case TArgIn(v) -> {
            if i > 0 and isAwait(v) {
              acc[0] = acc[0] + 1
            }
            i = i + 1
          }
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  e
}

func isTryBlock(e: in TExpr): Bool {
  match e.kind {
    case XBlock(stmts, _) -> {
      var found = false
      for st in stmts {
        match st.kind {
          case TsTry(_, _, _) -> {
            found = true
          }
          case _ -> ()
        }
      }
      found
    }
    case _ -> false
  }
}

/// How many calls have a `try` expression among their arguments behind another argument: a handler empties the stack
/// the call's earlier operands sit on (D1122).
func stackedTries(pb: in PackageBuild): Int {
  val acc: List[Int] = newList()
  acc.add(0)
  val w = newWalker(pre = { e: TExpr -> skipQuantifier(e) }, post = { e: TExpr -> countStackedTries(acc, e) })
  for f in pb.pkg.funcs {
    match f.body {
      case Some(b) -> {
        walkExpr(w, b)
      }
      case None -> ()
    }
  }
  acc[0]
}

func countStackedTries(acc: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XCall(_, args) -> {
      var i = 0
      for a in args {
        match a {
          case TArgIn(v) -> {
            if i > 0 and isTryBlock(v) {
              acc[0] = acc[0] + 1
            }
            i = i + 1
          }
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  e
}

test "a try expression after another argument is bound to a local ahead of the call (D1122)" {
  val h = hoistOf(
    "package App\nfunc g(): Int { 1 }\nfunc add(a: Int, b: Int): Int { a + b }\nfunc f(x: Int): Int {\n  add(x, try { g() } catch Bug as b { 0 })\n}\n"
  )
  assertEqualInt(stackedTries(h.before), 1, "one stacked try before")
  assertEqualInt(stackedTries(h.pb), 0, "none after")
  assertHoisted(h, "try argument")
}

test "a try expression as the first argument stays where it is (D1122)" {
  val h = hoistOf(
    "package App\nfunc g(): Int { 1 }\nfunc add(a: Int, b: Int): Int { a + b }\nfunc f(x: Int): Int {\n  add(try { g() } catch Bug as b { 0 }, x)\n}\n"
  )
  assertEqualInt(stackedTries(h.pb), 0, "none")
  assertHoisted(h, "first try argument")
}

test "a try expression in a binary operand's right side is hoisted (D1122)" {
  val h = hoistOf(
    "package App\nfunc g(): Int { 1 }\nfunc f(x: Int): Int {\n  x + (try { g() } catch Bug as b { 0 })\n}\n"
  )
  assertEqualInt(stackedTries(h.before), 1, "one stacked try before")
  assertEqualInt(stackedTries(h.pb), 0, "none after")
  assertHoisted(h, "try in a binary")
}

test "an await after another argument is bound to a local ahead of the call" {
  val h = hoistOf(
    "package App\nasync func g(): Int { 1 }\nfunc add(a: Int, b: Int): Int { a + b }\nasync func f(x: Int): Int {\n  add(x, await g())\n}\n"
  )
  assertEqualInt(stackedAwaits(h.before), 1, "one stacked await before")
  assertEqualInt(stackedAwaits(h.pb), 0, "none after")
  assertHoisted(h, "argument")
}

test "an await as the first argument stays where it is" {
  val h = hoistOf(
    "package App\nasync func g(): Int { 1 }\nfunc add(a: Int, b: Int): Int { a + b }\nasync func f(x: Int): Int {\n  add(await g(), x)\n}\n"
  )
  assertEqualInt(stackedAwaits(h.pb), 0, "none")
  assertHoisted(h, "first argument")
}

test "an await in a binary operand's right side is hoisted" {
  val h = hoistOf("package App\nasync func g(): Int { 1 }\nasync func f(x: Int): Int {\n  x + await g()\n}\n")
  assertEqualInt(stackedAwaits(h.before), 1, "one stacked await before")
  assertEqualInt(stackedAwaits(h.pb), 0, "none after")
  assertHoisted(h, "binary")
}

test "an await in the right side of a short-circuit stays inside it" {
  val h = hoistOf("package App\nasync func g(): Bool { true }\nasync func f(x: Bool): Bool {\n  x and await g()\n}\n")
  assertHoisted(h, "short-circuit")
}

test "a function without await is untouched" {
  val h = hoistOf("package App\nfunc f(x: Int): Int { x + 1 }\n")
  assertEqualInt(stackedAwaits(h.pb), 0, "none")
  assertHoisted(h, "plain")
}

test "a while condition with an await becomes a loop that evaluates it each turn" {
  val h = hoistOf(
    "package App\nasync func more(): Bool { false }\nasync func f(): Int {\n  var n = 0\n  while await more() {\n    n = n + 1\n  }\n  n\n}\n"
  )
  assertHoisted(h, "while")
}

/// How many `await`s sit inside an `out`/`inout` argument's place: the hazard the call spine now enters.
func awaitsInPlaces(pb: in PackageBuild): Int {
  val acc: List[Int] = newList()
  acc.add(0)
  val w = newWalker(pre = { e: TExpr -> None }, post = { e: TExpr -> countPlaceAwaits(acc, e) })
  for f in pb.pkg.funcs {
    match f.body {
      case Some(b) -> {
        walkExpr(w, b)
      }
      case None -> ()
    }
  }
  acc[0]
}

func placeHasAwait(p: in TPlace): Bool {
  match p.kind {
    case PlField(recv, _) -> hasAwaitIn(recv)
    case PlIndex(recv, idx, _) -> hasAwaitIn(recv) or hasAwaitIn(idx)
    case _ -> false
  }
}

func hasAwaitIn(e: in TExpr): Bool {
  val found: List[Bool] = newList()
  found.add(false)
  val w = newWalker(pre = { x: TExpr -> None }, post = { x: TExpr -> markAwait(found, x) })
  walkExpr(w, e)
  found[0]
}

func markAwait(found: in List[Bool], x: in TExpr): TExpr {
  if isAwait(x) {
    found[0] = true
  }
  x
}

func countPlaceAwaits(acc: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XCall(_, args) -> {
      for a in args {
        match a {
          case TArgOut(p) -> if placeHasAwait(p) { acc[0] = acc[0] + 1 }
          case TArgInout(p) -> if placeHasAwait(p) { acc[0] = acc[0] + 1 }
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  e
}

test "an await in an inout argument's index is bound ahead of the call (#9374)" {
  val h = hoistOf(
    "package App\nasync func idx(): Int { 1 }\nfunc bump(x: inout Int): Unit { x = x + 1 }\nasync func f(): Int {\n  var a: array[3, Int] = [1, 2, 3]\n  bump(a[await idx()])\n  a[1]\n}\n"
  )
  assertEqualInt(awaitsInPlaces(h.before), 1, "one await in a place before")
  assertEqualInt(awaitsInPlaces(h.pb), 0, "none after")
  assertHoisted(h, "inout index")
}

test "an await in an out argument's index and in an inout field's receiver is bound ahead of the call (#9374)" {
  val h = hoistOf(
    "package App\nref record Cell { var n: Int }\nasync func idx(): Int { 1 }\nasync func cell(): Cell { Cell(n = 0) }\nfunc put(x: out Int): Unit { x = 5 }\nfunc add(k: Int, x: inout Int): Unit { x = x + k }\nasync func f(): Int {\n  var a: array[3, Int] = [1, 2, 3]\n  put(a[await idx()])\n  add(1, (await cell()).n)\n  a[1]\n}\n"
  )
  assertEqualInt(awaitsInPlaces(h.before), 2, "two awaits in places before")
  assertEqualInt(awaitsInPlaces(h.pb), 0, "none after")
  assertHoisted(h, "out index and inout field")
}

test "an inout place ahead of an awaiting argument has its operands bound in order (#9374)" {
  val h = hoistOf(
    "package App\nasync func g(): Int { 1 }\nfunc bump(x: inout Int, n: Int): Unit { x = x + n }\nasync func f(): Int {\n  var a: array[3, Int] = [1, 2, 3]\n  bump(a[0], await g())\n  a[0]\n}\n"
  )
  assertHoisted(h, "inout before await")
}

test "an await in an old(..) operand is evaluated once at entry, on an empty stack (#9374)" {
  val h = hoistedAfterContracts(
    "package App\n@pure\nasync func idx(): Int { 1 }\nasync func f(x: Int): Int\n  ensures: result == old(x + (await idx())) + 1\n{\n  x + 1 + 1\n}\n"
  )
  assertEqualInt(h.diagnostics, 0, "the source checks")
  assertEqualInt(stackedAwaits(h.pb), 0, "no stacked await")
  assertHoisted(h, "old operand")
}

test "an await inside a quantifier is left alone, as it is never evaluated (#9374)" {
  val h = hoistedAfterContracts(
    "package App\n@pure\nasync func idx(): Int { 1 }\nasync func f(x: Int): Int\n  requires: forall (i: Int) where i == await idx() implies i >= 0\n{\n  x\n}\n"
  )
  assertEqualInt(h.diagnostics, 0, "the source checks")
  assertEqualInt(stackedAwaits(h.pb), 0, "no stacked await")
}
