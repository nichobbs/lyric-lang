//! iface_diff_self_test.l - `lyric public-api-diff` over package interfaces (docs/01 §13.5, D040, D1565).
//!
//! Builds the interfaces of small packages and compares them: removals, additions and signature changes, the
//! experimental exemption, contract clauses and `@pure`.
@test_module
package Lyric.IfaceDiffSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols.{DefPathInterner, newDefPathInterner}
import Lyric.Iface.{Iface, baselineStabilityNote, decodeIface, diffIfaces, encodeIface, hasBreakingApiChanges}
import Lyric.IfaceBuild.{buildIface}
import Lyric.TypeChecker.{check}

record Built {
  iface: Iface
  interner: DefPathInterner
}

func build(body: in String): Built {
  val pr = parse("package P\n\n" + body)
  val res = check(renumberNodeIds(pr.file).file)
  var errs = ""
  for d in res.diagnostics {
    errs = errs + d.code + " " + d.message + "; "
  }
  assertEqual(errs, "", "the source checks")
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIface(res, newList(), targets) {
    case Ok(i) -> Built(iface = i, interner = res.symbols.interner)
    case Err(e) -> panic("build: " + Str.joinList("; ", e))
  }
}

func diffOf(a: in String, b: in String): List[String] {
  val o = build(a)
  val n = build(b)
  diffIfaces(o.iface, o.interner, n.iface, n.interner)
}

func joined(es: in List[String]): String {
  Str.joinList("\n", es)
}

val fInt: String = "pub func f(): Int {\n  1\n}\n"

val fIntInt: String = "pub func f(x: Int): Int {\n  x\n}\n"

test "identical interfaces have no diff" {
  assertEqualInt(diffOf(fInt, fInt).count, 0, "no entries")
}

test "a removed declaration is breaking" {
  val es = diffOf(fInt, "")
  assertEqual(joined(es), "  - func f", "removed entry")
  assertTrue(hasBreakingApiChanges(es), "removal breaks")
}

test "an added declaration is compatible" {
  val es = diffOf("", fInt)
  assertEqual(joined(es), "  + func f", "added entry")
  assertFalse(hasBreakingApiChanges(es), "addition does not break")
}

test "a changed signature is one breaking change, not a removal and an addition" {
  val es = diffOf(fInt, fIntInt)
  assertEqualInt(es.count, 1, joined(es))
  assertTrue(Str.startsWith(es[0], "  ~ func f: "), es[0])
  assertTrue(hasBreakingApiChanges(es), "signature change breaks")
}

test "a new overload is an addition and leaves the old one unchanged" {
  val es = diffOf(fInt, fInt + fIntInt)
  assertEqual(joined(es), "  + func f", "only the new overload")
}

test "a private declaration is not part of the API" {
  assertEqualInt(diffOf(fInt, fInt + "func g(): Int {\n  2\n}\n").count, 0, "no entries")
}

test "removing or changing an experimental declaration is not breaking" {
  val ex = "@experimental\n" + fInt
  val removed = diffOf(ex, "")
  assertEqual(joined(removed), "  - func f [experimental]", "removed experimental")
  assertFalse(hasBreakingApiChanges(removed), "experimental removal")
  val changed = diffOf(ex, "@experimental\n" + fIntInt)
  assertEqualInt(changed.count, 1, joined(changed))
  assertFalse(hasBreakingApiChanges(changed), "experimental change")
}

test "removing a stable declaration is breaking" {
  val es = diffOf("@stable(since = \"1.0\")\n" + fInt, "")
  assertEqual(joined(es), "  - func f", "removed stable")
  assertTrue(hasBreakingApiChanges(es), "stable removal breaks")
}

test "strengthening requires or weakening ensures is breaking" {
  val base = "pub func f(x: Int): Int\n  requires: x > 0\n  ensures: result > 0\n{\n  x\n}\n"
  val strong = "pub func f(x: Int): Int\n  requires: x > 0\n  requires: x < 10\n  ensures: result > 0\n{\n  x\n}\n"
  val weakEns = "pub func f(x: Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertTrue(hasBreakingApiChanges(diffOf(base, strong)), "requires strengthened")
  assertTrue(hasBreakingApiChanges(diffOf(base, weakEns)), "ensures weakened")
}

test "weakening requires or strengthening ensures is compatible" {
  val base = "pub func f(x: Int): Int\n  requires: x > 0\n  ensures: result > 0\n{\n  x\n}\n"
  val weakReq = "pub func f(x: Int): Int\n  ensures: result > 0\n{\n  x\n}\n"
  val strongEns = "pub func f(x: Int): Int\n  requires: x > 0\n  ensures: result > 0\n  ensures: result < 99\n{\n  x\n}\n"
  val a = diffOf(base, weakReq)
  assertEqualInt(a.count, 1, joined(a))
  assertFalse(hasBreakingApiChanges(a), "requires weakened is compatible")
  assertFalse(hasBreakingApiChanges(diffOf(base, strongEns)), "ensures strengthened is compatible")
}

test "stable to experimental is breaking, experimental to stable is not" {
  val st = "@stable(since = \"1.0\")\n" + fInt
  val ex = "@experimental\n" + fInt
  assertTrue(hasBreakingApiChanges(diffOf(st, ex)), "downgrade breaks")
  assertFalse(hasBreakingApiChanges(diffOf(ex, st)), "promotion is compatible")
}

test "losing @pure is breaking and gaining it is not" {
  val pure = "@pure\n" + fInt
  assertTrue(hasBreakingApiChanges(diffOf(pure, fInt)), "lost @pure")
  assertFalse(hasBreakingApiChanges(diffOf(fInt, pure)), "gained @pure")
}

// The old side of a diff is usually a library an earlier release built, whose format-15 interface records no stability.
func asFormat15(b: in Built): Built {
  val stale = b.iface.copy(header = b.iface.header.copy(formatVersion = 15))
  val interner = newDefPathInterner()
  val bytes = match encodeIface(stale, b.interner) { case Ok(x) -> x; case Err(e) -> panic(e) }
  match decodeIface(bytes, interner) {
    case Ok(i) -> Built(iface = i, interner = interner)
    case Err(e) -> panic(e)
  }
}

test "a format-15 baseline is read as all stable, and says so" {
  val ex = "@experimental\n" + fInt
  val prior = asFormat15(build(ex))
  val same = build(ex)
  assertEqualInt(
    diffIfaces(prior.iface, prior.interner, same.iface, same.interner).count,
    0,
    "a newly recorded annotation is not a change"
  )
  val gone = build("")
  val es = diffIfaces(prior.iface, prior.interner, gone.iface, gone.interner)
  assertEqual(joined(es), "  - func f", "the unrecorded annotation exempts nothing")
  assertTrue(hasBreakingApiChanges(es), "the removal breaks")
  match baselineStabilityNote(prior.iface, "old.dll") {
    case Some(n) -> assertTrue(Str.contains(n, "format 15"), n)
    case None -> assertTrue(false, "a format-15 baseline is noted")
  }
  assertTrue(isNone(baselineStabilityNote(same.iface, "new.dll")), "a format-16 one is not")
}

test "record fields are part of the surface" {
  val one = "pub record R {\n  x: Int\n}\n"
  val two = "pub record R {\n  x: Int\n  y: Int\n}\n"
  val es = diffOf(one, two)
  assertEqualInt(es.count, 1, joined(es))
  assertTrue(Str.startsWith(es[0], "  ~ record R: "), es[0])
}
