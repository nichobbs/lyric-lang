//! tir_erase_self_test.l - Lyric.Tir.Erase (docs/70 §7.3, D930): the JVM erasure pass marks every crossing of an
//! erased slot with `CvErase` (a value written) or `CvUnerase` (a value read), keeps the type on both sides, leaves
//! a slot that is not a bare type parameter alone, is idempotent, and its output verifies.
//!
//! Each case builds a small package from source, runs the pass, and counts the markers by site.
@test_module
package Lyric.TirEraseSelfTest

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
import Lyric.Tir.Erase

record Erased {
  pb: PackageBuild
  before: PackageBuild
  diagnostics: Int
}

func eraseOf(src: in String): Erased {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  val done = eraseBundle(bundle)
  Erased(pb = done[0], before = pb, diagnostics = cr.diagnostics.count)
}

/// Markers by kind: erase, unerase.
func marks(pb: in PackageBuild): List[Int] {
  val acc: List[Int] = newList()
  acc.add(0)
  acc.add(0)
  val w = newWalker(pre = { e: TExpr -> None }, post = { e: TExpr -> tally(acc, e) })
  for f in pb.pkg.funcs {
    match f.body {
      case Some(b) -> {
        walkExpr(w, b)
      }
      case None -> ()
    }
  }
  acc
}

func tally(acc: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XConvert(CvErase, inner) -> {
      acc[0] = acc[0] + 1
      if not tyEq(inner.ty, e.ty) {
        acc[0] = acc[0] + 1000
      }
    }
    case XConvert(CvUnerase, inner) -> {
      acc[1] = acc[1] + 1
      if not tyEq(inner.ty, e.ty) {
        acc[1] = acc[1] + 1000
      }
    }
    case _ -> ()
  }
  e
}

func assertErased(l: in Erased, what: in String): Unit {
  assertEqualInt(l.diagnostics, 0, what + ": the source checks")
  assertEqualInt(l.before.built, l.before.total, what + ": every body builds")
  val ds = verifyPackage(l.pb.pkg, newList())
  assertEqualInt(
    ds.count,
    0,
    what + ": verifies" + (if ds.count > 0 { " " + renderVerifyDiag("t", ds[0]) } else { "" })
  )
}

val BOX = "package App\nrecord Box[T] {\n  value: T\n}\n"

test "constructing a generic record marks the argument as written to an erased slot" {
  val l = eraseOf(BOX + "func mk(n: in Int): Box[Int] { Box(value = n) }\n")
  assertErased(l, "construct")
  val m = marks(l.pb)
  assertEqualInt(m[0], 1, "one erase")
  assertEqualInt(m[1], 0, "no unerase")
  assertEqualInt(marks(l.before)[0], 0, "none before")
}

test "reading a field of a generic record marks the read" {
  val l = eraseOf(BOX + "func get(b: in Box[Int]): Int { b.value }\n")
  assertErased(l, "field read")
  val m = marks(l.pb)
  assertEqualInt(m[0], 0, "no erase")
  assertEqualInt(m[1], 1, "one unerase")
}

test "a field that only mentions a type parameter is not an erased slot" {
  val l = eraseOf(
    BOX + "record Wrap[T] {\n  inner: Box[T]\n  n: Int\n}\nfunc size(w: in Wrap[Int]): Int { w.n }\n" +
      "func inner(w: in Wrap[Int]): Box[Int] { w.inner }\n"
  )
  assertErased(l, "mention only")
  val m = marks(l.pb)
  assertEqualInt(m[0] + m[1], 0, "no marker")
}

test "reading an element of a slice marks the read, as a List read is" {
  val l = eraseOf("package App\nfunc first(xs: in slice[Int]): Int { xs[0] }\n")
  assertErased(l, "slice read")
  val m = marks(l.pb)
  assertEqualInt(m[0], 0, "no erase")
  assertEqualInt(m[1], 1, "one unerase")
}

test "a record copy marks the replaced erased field" {
  val l = eraseOf(BOX + "func upd(b: in Box[Int], n: in Int): Box[Int] { b.copy(value = n) }\n")
  assertErased(l, "copy")
  assertEqualInt(marks(l.pb)[0], 1, "one erase for the update")
}

test "assigning an erased field marks the value written" {
  val l = eraseOf(
    "package App\nref record Cell[T] {\n  var value: T\n}\nfunc set(c: inout Cell[Int], n: in Int): Unit { c.value = n }\n"
  )
  assertErased(l, "assign")
  assertEqualInt(marks(l.pb)[0], 1, "one erase")
}

test "a call of a generic function marks the argument and the result" {
  val l = eraseOf("package App\nfunc id[T](x: in T): T { x }\nfunc f(n: in Int): Int { id(n) }\n")
  assertErased(l, "generic call")
  val m = marks(l.pb)
  assertEqualInt(m[0], 1, "the argument is boxed")
  assertEqualInt(m[1], 1, "the result is unerased")
}

test "inside a generic body a use that is still generic is not marked" {
  val l = eraseOf(BOX + "func unwrap[T](b: in Box[T]): T { b.value }\n")
  assertErased(l, "still generic")
  val m = marks(l.pb)
  assertEqualInt(m[0] + m[1], 0, "no marker: T to T")
}

test "a generic union case marks its payload" {
  val l = eraseOf(
    "package App\nunion Tagged[T] {\n  case Payload(v: T)\n  case Empty\n}\nfunc mk(n: in Int): Tagged[Int] { Payload(v = n) }\n"
  )
  assertErased(l, "case")
  assertEqualInt(marks(l.pb)[0], 1, "one erase")
}

test "the pass is idempotent" {
  val l = eraseOf(BOX + "func mk(n: in Int): Box[Int] { Box(value = n) }\nfunc get(b: in Box[Int]): Int { b.value }\n")
  val again = eraseBundle([l.pb])
  assertErased(l, "once")
  val m1 = marks(l.pb)
  val m2 = marks(again[0])
  assertEqualInt(m1[0], m2[0], "erase markers stay")
  assertEqualInt(m1[1], m2[1], "unerase markers stay")
}

test "an erase or unerase that changes the type does not verify" {
  val l = eraseOf(BOX + "func get(b: in Box[Int]): Int { b.value }\n")
  val f = l.pb.pkg.funcs[0]
  val body = match f.body { case Some(b) -> b; case None -> panic("body") }
  val w = newWalker(pre = { e: TExpr -> None }, post = { e: TExpr -> retype(e) })
  val bad = walkExpr(w, body)
  val broken = TPackage(name = l.pb.pkg.name, symbols = l.pb.pkg.symbols, funcs = [f.copy(body = Some(value = bad))])
  assertTrue(verifyPackage(broken, newList()).count > 0, "a marker at another type is rejected")
}

func retype(e: in TExpr): TExpr {
  match e.kind {
    case XConvert(CvUnerase, _) -> TExpr(id = e.id, ty = tyString(), span = e.span, kind = e.kind)
    case _ -> e
  }
}
