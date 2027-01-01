//! resolve_self_test.l - Lyric.Resolve (docs/70 §4.2-§4.4, D313).
//!
//! Covers the DefPaths the resolver gives every declaration kind and the §4.3
//! lookup: a package's own names, whole, selective, renamed and aliased
//! imports, re-exports, the direct-over-reexport tier (#8709), the prelude,
//! per-file scopes, and the T0010/T0020/T0097/T0123 outcomes.
@test_module
package Lyric.ResolveSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Lyric.PackageMerge as PM
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols
import Lyric.Resolve

func depOf(src: in String): DepPackage {
  val pr = parse(src)
  DepPackage(
    name = modulePathJoin(pr.file.packageDecl.path.segments),
    items = pr.file.items,
    reexports = reexportsOf(pr.file.imports)
  )
}

func ctxOf(deps: in List[String], src: in String): ResolverContext {
  val ds: List[DepPackage] = newList()
  for d in deps {
    ds.add(depOf(d))
  }
  val pr = parse(src)
  buildResolverContext(ds, pr.file, newDefPathInterner())
}

func bare(ctx: in ResolverContext, name: in String): Resolution {
  resolveBare(ctx.tbl, scopeOfFile(ctx, 0), name, UseValue)
}

func bareType(ctx: in ResolverContext, name: in String): Resolution {
  resolveBare(ctx.tbl, scopeOfFile(ctx, 0), name, UseType)
}

func pathKeyOf(ctx: in ResolverContext, r: in Resolution): String {
  match r {
    case RSymbol(id) -> match defPathKeyOf(ctx.tbl.interner, id) { case Some(k) -> k; case None -> "<no path>" }
    case ROverloads(ids) -> "overloads:" + toString(ids.count)
    case RPackage(p) -> "package:" + p
    case RDeferred -> "deferred"
    case RUnresolved(code, _) -> code
  }
}

func codeOf(r: in Resolution): String {
  match r {
    case RUnresolved(code, _) -> code
    case _ -> ""
  }
}

func messageOf(r: in Resolution): String {
  match r {
    case RUnresolved(_, m) -> m
    case _ -> ""
  }
}

func assembled(srcs: in List[String]): SourceFile {
  val paths: List[String] = newList()
  var i = 0
  while i < srcs.count {
    paths.add("f" + toString(i) + ".l")
    i = i + 1
  }
  val none: List[String] = newList()
  PM.assemblePackageFiles("P", srcs, paths, none, none, "dotnet").file
}

func pathResolve(ctx: in ResolverContext, segs: in List[String]): PathResolution {
  resolvePath(ctx.tbl, scopeOfFile(ctx, 0), segs, UseValue)
}

func segs2(a: in String, b: in String): List[String] {
  val l: List[String] = newList()
  l.add(a)
  l.add(b)
  l
}

val money: String = "package Money\npub record Amount { cents: Long }\npub func make(c: in Long): Amount = Amount(cents = c)\npub func secret(): Int = 1\nfunc hidden(): Int = 2\n"

val shapes: String = "package Shapes\npub union Shape {\n  case Circle(r: Int)\n  case Square(n: Int)\n}\npub enum Color {\n  case Red\n  case Blue\n}\n"

// ─────────────────────────────────────────────────────────────────────────────
// DefPaths.
// ─────────────────────────────────────────────────────────────────────────────
test "a type, a union case and a function have stable DefPaths" {
  val src = "package P\nimport Shapes\npub record Point { x: Int }\npub func norm(p: in Point, k: in Int): Int = 0\npub func norm(p: in Point): Int = 0\n"
  val ctx = ctxOf(newList(), src)
  assertEqual(pathKeyOf(ctx, bare(ctx, "Point")), "P::Point", "type")
  val norms = bare(ctx, "norm")
  assertEqual(pathKeyOf(ctx, norms), "overloads:2", "two overloads")
  match norms {
    case ROverloads(ids) -> {
      assertEqual(
        match defPathKeyOf(ctx.tbl.interner, ids[0]) { case Some(k) -> k; case None -> "" },
        "P::norm(_,_)",
        "first overload carries its parameter count"
      )
      assertEqual(
        match defPathKeyOf(ctx.tbl.interner, ids[1]) { case Some(k) -> k; case None -> "" },
        "P::norm(_)",
        "second overload"
      )
    }
    case _ -> assertTrue(false, "an overload set")
  }
}

test "union and enum cases nest under their type" {
  val ctx = ctxOf(newList(), shapes)
  assertEqual(pathKeyOf(ctx, bare(ctx, "Circle")), "Shapes::Shape::Circle", "union case")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Red")), "Shapes::Color::Red", "enum case")
}

test "record methods and impl methods have DefPaths under their owner" {
  val src = "package P\npub record Money {\n  cents: Long\n  func add(self: in Money, o: in Money): Money = self\n}\npub interface Show { func show(self: in Money): String }\nimpl Show for Money {\n  func show(self: in Money): String = \"\"\n}\n"
  val ctx = ctxOf(newList(), src)
  var seenAdd = false
  var seenShow = false
  for d in ctx.tbl.decls {
    val key = defPathKey(d.path)
    if key == "P::Money::add(_,_)" {
      seenAdd = true
    }
    if key == "P::Money::$impl(Show)::show(_)" {
      seenShow = true
    }
  }
  assertTrue(seenAdd, "record method path")
  assertTrue(seenShow, "impl method path")
}

test "a package registered twice interns each declaration once" {
  val a = depOf(money)
  val ds: List[DepPackage] = newList()
  ds.add(a)
  ds.add(a)
  val pr = parse("package P\nimport Money\n")
  val ctx = buildResolverContext(ds, pr.file, newDefPathInterner())
  match bare(ctx, "Amount") {
    case RSymbol(id) -> assertTrue(id.id > 0, "one candidate, not two")
    case r -> assertTrue(false, "Amount resolves once: " + pathKeyOf(ctx, r))
  }
}

test "a record method named like a package-level function is not a bare name" {
  val src = "package P\npub record R {\n  v: Int\n  func twice(self: in R): Int = 0\n}\n"
  val ctx = ctxOf(newList(), src)
  assertEqual(codeOf(bare(ctx, "twice")), "T0020", "a method is reached through its receiver")
}

// ─────────────────────────────────────────────────────────────────────────────
// Bare names.
// ─────────────────────────────────────────────────────────────────────────────
test "a package's own declaration wins over an import" {
  val deps: List[String] = newList()
  deps.add(money)
  val ctx = ctxOf(deps, "package P\nimport Money\nrecord Amount { x: Int }\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Amount")), "P::Amount", "own package first")
}

test "a whole import makes a package's public names visible bare" {
  val deps: List[String] = newList()
  deps.add(money)
  val ctx = ctxOf(deps, "package P\nimport Money\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Amount")), "Money::Amount", "type")
  assertEqual(pathKeyOf(ctx, bare(ctx, "make")), "Money::make(_)", "function")
}

test "a private name of another package is T0097 and a missing one is T0020" {
  val deps: List[String] = newList()
  deps.add(money)
  val ctx = ctxOf(deps, "package P\nimport Money\n")
  assertEqual(codeOf(bare(ctx, "hidden")), "T0097", "private")
  assertEqual(codeOf(bare(ctx, "nope")), "T0020", "unknown")
  assertEqual(codeOf(bareType(ctx, "nope")), "T0010", "unknown in type position")
}

test "an unimported package's name is T0020 with a hint naming the import" {
  val deps: List[String] = newList()
  deps.add(money)
  val ctx = ctxOf(deps, "package P\n")
  val r = bare(ctx, "Amount")
  assertEqual(codeOf(r), "T0020", "not visible")
  assertTrue(messageOf(r).contains("declared in Money; add import Money"), "hint: " + messageOf(r))
}

test "a selective import makes only the listed names visible" {
  val deps: List[String] = newList()
  deps.add(money)
  val ctx = ctxOf(deps, "package P\nimport Money.{Amount}\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Amount")), "Money::Amount", "listed")
  assertEqual(codeOf(bare(ctx, "make")), "T0020", "not listed")
}

test "a listed union brings its cases, a renamed one does not" {
  val deps: List[String] = newList()
  deps.add(shapes)
  val listed = ctxOf(deps, "package P\nimport Shapes.{Shape}\n")
  assertEqual(pathKeyOf(listed, bare(listed, "Circle")), "Shapes::Shape::Circle", "case of a listed union")
  val renamed = ctxOf(deps, "package P\nimport Shapes.{Shape as Shp}\n")
  assertEqual(pathKeyOf(renamed, bare(renamed, "Shp")), "Shapes::Shape", "the rename is the bare name")
  assertEqual(codeOf(bare(renamed, "Shape")), "T0020", "the original name is not visible")
  assertEqual(codeOf(bare(renamed, "Circle")), "T0020", "a renamed union's cases are not bare")
}

test "an aliased import makes no name visible bare" {
  val deps: List[String] = newList()
  deps.add(money)
  val ctx = ctxOf(deps, "package P\nimport Money as M\n")
  val r = bare(ctx, "Amount")
  assertEqual(codeOf(r), "T0020", "alias hides bare names")
  assertTrue(messageOf(r).contains("imported as M; write M.Amount"), "hint: " + messageOf(r))
  assertEqual(
    pathKeyOf(ctx, pathResolve(ctx, segs2("M", "Amount")).res),
    "Money::Amount",
    "qualified through the alias"
  )
}

test "two packages that declare a name are T0123 when both are imported" {
  val other = "package Other\npub record Amount { n: Int }\n"
  val deps: List[String] = newList()
  deps.add(money)
  deps.add(other)
  val ctx = ctxOf(deps, "package P\nimport Money\nimport Other\n")
  val r = bare(ctx, "Amount")
  assertEqual(codeOf(r), "T0123", "ambiguous")
  assertTrue(messageOf(r).contains("'Money', 'Other'"), "names both: " + messageOf(r))
}

test "an alias hides a package from the ambiguity check" {
  val other = "package Other\npub record Amount { n: Int }\n"
  val deps: List[String] = newList()
  deps.add(money)
  deps.add(other)
  val ctx = ctxOf(deps, "package P\nimport Money as QM\nimport Other\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Amount")), "Other::Amount", "the aliased package takes no part")
}

test "overloads of one package are one overload set, not T0123" {
  val m = "package Fmt\npub func show(x: in Int): String = \"\"\npub func show(x: in Int, y: in Int): String = \"\"\n"
  val deps: List[String] = newList()
  deps.add(m)
  val ctx = ctxOf(deps, "package P\nimport Fmt\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "show")), "overloads:2", "one set")
}

test "the same function name in two packages is T0123" {
  val a = "package A\npub func show(x: in Int): String = \"\"\n"
  val b = "package B\npub func show(x: in Int): String = \"\"\n"
  val deps: List[String] = newList()
  deps.add(a)
  deps.add(b)
  val ctx = ctxOf(deps, "package P\nimport A\nimport B\n")
  assertEqual(codeOf(bare(ctx, "show")), "T0123", "two packages")
}

// ─────────────────────────────────────────────────────────────────────────────
// Re-exports and tiers.
// ─────────────────────────────────────────────────────────────────────────────
test "a whole import reaches what the package re-exports, not what it imports" {
  val host = "package Host\npub record Cell { v: Int }\n"
  val facade = "package Facade\nimport Host\npub use Host\npub func make(): Int = 0\n"
  val plain = "package Plain\nimport Host\npub func make2(): Int = 0\n"
  val deps: List[String] = newList()
  deps.add(host)
  deps.add(facade)
  deps.add(plain)
  val viaFacade = ctxOf(deps, "package P\nimport Facade\n")
  assertEqual(pathKeyOf(viaFacade, bare(viaFacade, "Cell")), "Host::Cell", "re-exported")
  val viaPlain = ctxOf(deps, "package P\nimport Plain\n")
  assertEqual(codeOf(bare(viaPlain, "Cell")), "T0020", "only imported")
}

test "a name the file imports directly shadows the same name seen through a re-export" {
  val host = "package Host\npub record Cell { v: Int }\n"
  val facade = "package Facade\nimport Host\npub use Host\n"
  val mine = "package Mine\npub record Cell { w: Int }\n"
  val deps: List[String] = newList()
  deps.add(host)
  deps.add(facade)
  deps.add(mine)
  val ctx = ctxOf(deps, "package P\nimport Facade\nimport Mine\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Cell")), "Mine::Cell", "direct beats re-export")
}

test "a selective import of one name does not make the package's other names direct (#8709)" {
  val host = "package Host\npub record Row { v: Int }\n"
  val facade = "package Facade\npub record Cell { w: Int }\npub record Row { w: Int }\n"
  val deps: List[String] = newList()
  deps.add(host)
  deps.add(facade)
  val ctx = ctxOf(deps, "package P\nimport Facade.{Cell}\nimport Host\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Cell")), "Facade::Cell", "the listed name")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Row")), "Host::Row", "Facade's unlisted Row is not a candidate")
}

test "a qualified name through a re-exporting package finds the re-exported declaration" {
  val host = "package Host\npub func newThing(): Int = 0\n"
  val facade = "package Facade\nimport Host\npub use Host\n"
  val deps: List[String] = newList()
  deps.add(host)
  deps.add(facade)
  val ctx = ctxOf(deps, "package P\nimport Facade as F\n")
  assertEqual(pathKeyOf(ctx, pathResolve(ctx, segs2("F", "newThing")).res), "Host::newThing()", "re-exported")
}

func moneyDeps(): List[String] {
  val deps: List[String] = newList()
  deps.add("package Money\npub union Coin {\n  case Penny\n}\npub func amount(): Int = 42\npub func other(): Int = 7\n")
  deps.add("package Facade\npub use Money.{amount, Coin}\n")
  deps.add("package Outer\npub use Facade.{amount}\n")
  deps.add("package Whole\npub use Facade\n")
  deps
}

test "pub use of names re-exports those names and no others (D1686)" {
  val ctx = ctxOf(moneyDeps(), "package P\nimport Facade\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "amount")), "Money::amount()", "function")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Coin")), "Money::Coin", "type")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Penny")), "Money::Coin::Penny", "a listed union brings its cases")
  assertEqual(codeOf(bare(ctx, "other")), "T0020", "not listed")
}

test "a re-exported name is reached by a selective import, a qualified name and a chain (D1686)" {
  val selective = ctxOf(moneyDeps(), "package P\nimport Facade.{amount as a}\n")
  assertEqual(pathKeyOf(selective, bare(selective, "a")), "Money::amount()", "renamed selective import")
  val qualified = ctxOf(moneyDeps(), "package P\nimport Facade as F\n")
  assertEqual(pathKeyOf(qualified, pathResolve(qualified, segs2("F", "amount")).res), "Money::amount()", "qualified")
  val named = ctxOf(moneyDeps(), "package P\nimport Outer\n")
  assertEqual(pathKeyOf(named, bare(named, "amount")), "Money::amount()", "a name re-exported again")
  val whole = ctxOf(moneyDeps(), "package P\nimport Whole\n")
  assertEqual(pathKeyOf(whole, bare(whole, "amount")), "Money::amount()", "through a whole re-export")
}

test "a name imported directly shadows the same name a re-export by name reaches (D1686)" {
  val deps = moneyDeps()
  deps.add("package Mine\npub func amount(): Int = 1\n")
  val ctx = ctxOf(deps, "package P\nimport Facade\nimport Mine\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "amount")), "Mine::amount()", "direct beats re-export")
}

test "a package the file does not import cannot be named" {
  val a = "package A\nimport B\npub func f(): Int = 0\n"
  val b = "package B\npub func g(): Int = 0\n"
  val deps: List[String] = newList()
  deps.add(a)
  deps.add(b)
  val ctx = ctxOf(deps, "package P\nimport A\n")
  val r = pathResolve(ctx, segs2("B", "g")).res
  assertEqual(codeOf(r), "T0020", "B is imported by A, not by this file")
  assertTrue(messageOf(r).contains("package B is not imported"), "message: " + messageOf(r))
}

test "the prelude is visible without an import" {
  val core = "package Std.Core\npub union Option[T] {\n  case Some(value: T)\n  case None\n}\n"
  val deps: List[String] = newList()
  deps.add(core)
  val ctx = ctxOf(deps, "package P\n")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Option")), "Std.Core::Option", "type")
  assertEqual(pathKeyOf(ctx, bare(ctx, "Some")), "Std.Core::Option::Some", "case")
}

// ─────────────────────────────────────────────────────────────────────────────
// Per-file scopes (docs/70 §4.1).
// ─────────────────────────────────────────────────────────────────────────────
test "each file of a package has its own imports" {
  val srcs: List[String] = newList()
  srcs.add("package P\nimport Money\n")
  srcs.add("package P\nfunc g(): Int = 0\n")
  val merged = assembled(srcs)
  val ds: List[DepPackage] = newList()
  ds.add(depOf(money))
  val ctx = buildResolverContext(ds, merged, newDefPathInterner())
  assertEqualInt(ctx.scopes.count, 2, "one scope per file")
  assertEqual(
    pathKeyOf(ctx, resolveBare(ctx.tbl, scopeOfFile(ctx, 0), "Amount", UseValue)),
    "Money::Amount",
    "the file that imports it"
  )
  assertEqual(
    codeOf(resolveBare(ctx.tbl, scopeOfFile(ctx, 1), "Amount", UseValue)),
    "T0020",
    "the sibling that does not"
  )
}

test "two files may import different packages for one bare name" {
  val other = "package Other\npub record Amount { n: Int }\n"
  val srcs: List[String] = newList()
  srcs.add("package P\nimport Money\n")
  srcs.add("package P\nimport Other\n")
  val merged = assembled(srcs)
  val ds: List[DepPackage] = newList()
  ds.add(depOf(money))
  ds.add(depOf(other))
  val ctx = buildResolverContext(ds, merged, newDefPathInterner())
  assertEqual(pathKeyOf(ctx, resolveBare(ctx.tbl, scopeOfFile(ctx, 0), "Amount", UseValue)), "Money::Amount", "file 0")
  assertEqual(pathKeyOf(ctx, resolveBare(ctx.tbl, scopeOfFile(ctx, 1), "Amount", UseValue)), "Other::Amount", "file 1")
}

test "an alias is per file" {
  val other = "package Other\npub record Amount { n: Int }\n"
  val srcs: List[String] = newList()
  srcs.add("package P\nimport Money as M\n")
  srcs.add("package P\nimport Other as M\n")
  val merged = assembled(srcs)
  val ds: List[DepPackage] = newList()
  ds.add(depOf(money))
  ds.add(depOf(other))
  val ctx = buildResolverContext(ds, merged, newDefPathInterner())
  assertEqual(
    pathKeyOf(ctx, resolvePath(ctx.tbl, scopeOfFile(ctx, 0), segs2("M", "Amount"), UseValue).res),
    "Money::Amount",
    "file 0's M"
  )
  assertEqual(
    pathKeyOf(ctx, resolvePath(ctx.tbl, scopeOfFile(ctx, 1), segs2("M", "Amount"), UseValue).res),
    "Other::Amount",
    "file 1's M"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// import extern.
// ─────────────────────────────────────────────────────────────────────────────
test "an import extern binds the host type under its DefPath" {
  val ctx = ctxOf(newList(), "package P\nimport extern System.Text.{StringBuilder as SB}\n")
  assertEqual(pathKeyOf(ctx, bareType(ctx, "SB")), "extern::System.Text.StringBuilder", "extern type")
}

test "an extern type declared in source and imported by name is one declaration" {
  val src = "package P\nimport extern System.Text.StringBuilder\nextern type Builder = \"System.Text.StringBuilder\"\n"
  val ctx = ctxOf(newList(), src)
  val a = bareType(ctx, "Builder")
  val b = bareType(ctx, "StringBuilder")
  assertEqual(pathKeyOf(ctx, a), "extern::System.Text.StringBuilder", "declared")
  assertEqual(pathKeyOf(ctx, b), "extern::System.Text.StringBuilder", "imported")
}

// ─────────────────────────────────────────────────────────────────────────────
// visibleDecls: every meaning of a name the file can reach.
// ─────────────────────────────────────────────────────────────────────────────
func visibleKeys(ctx: in ResolverContext, name: in String): List[String] {
  val keys: List[String] = newList()
  for d in visibleDecls(ctx.tbl, scopeOfFile(ctx, 0), name, UseValue) {
    match defPathKeyOf(ctx.tbl.interner, d.id) {
      case Some(k) -> keys.add(k)
      case None -> ()
    }
  }
  keys
}

test "visibleDecls lists every tier the file reaches the name at, and no other" {
  val a = "package A\npub record Row { v: Int }\n"
  val b = "package B\npub record Row { w: Int }\n"
  val c = "package C\npub record Row { x: Int }\n"
  val deps: List[String] = newList()
  deps.add(a)
  deps.add(b)
  deps.add(c)
  val ctx = ctxOf(deps, "package P\nimport A\nimport B.{Row}\nrecord Row { own: Int }\n")
  val keys = visibleKeys(ctx, "Row")
  assertEqualInt(keys.count, 3, "own, A whole import, B selective import")
  assertTrue(keys.contains("P::Row"), "own")
  assertTrue(keys.contains("A::Row"), "whole import")
  assertTrue(keys.contains("B::Row"), "selective import")
  assertTrue(not keys.contains("C::Row"), "C is not imported")
}

test "visibleDecls follows a rename and leaves an unlisted name of a selective import out" {
  val a = "package A\npub func f(): Int = 1\npub func g(): Int = 2\n"
  val deps: List[String] = newList()
  deps.add(a)
  val ctx = ctxOf(deps, "package P\nimport A.{f as h}\n")
  assertEqualInt(visibleKeys(ctx, "h").count, 1, "the renamed function")
  assertEqualInt(visibleKeys(ctx, "f").count, 0, "the original name is not bound")
  assertEqualInt(visibleKeys(ctx, "g").count, 0, "g is not listed")
}

// ─────────────────────────────────────────────────────────────────────────────
// bareVia, externVia, qualifiedVia: how a file reaches a name (T0219).
// ─────────────────────────────────────────────────────────────────────────────
func viaText(o: in Option[String]): String {
  match o {
    case Some(v) -> "some:" + v
    case None -> "none"
  }
}

test "bareVia names the import that brings a declaration in, and is empty for the package itself" {
  val a = "package A\npub record Row { v: Int }\n"
  val b = "package B\npub func g(): Int = 1\npub func h(): Int = 2\n"
  val deps: List[String] = newList()
  deps.add(a)
  deps.add(b)
  val ctx = ctxOf(deps, "package P\nimport A\nimport B.{g}\nrecord Own { n: Int }\n")
  val fsc = scopeOfFile(ctx, 0)
  assertEqual(viaText(bareVia(ctx.tbl, fsc, "Row", UseValue, "A")), "some:import A", "whole import")
  assertEqual(viaText(bareVia(ctx.tbl, fsc, "g", UseValue, "B")), "some:import B.{g}", "selective import")
  assertEqual(viaText(bareVia(ctx.tbl, fsc, "h", UseValue, "B")), "none", "unlisted name")
  assertEqual(viaText(bareVia(ctx.tbl, fsc, "Own", UseValue, "P")), "some:", "own package")
}

test "qualifiedVia is the import as written, in any form" {
  val a = "package A\npub func f(): Int = 1\n"
  val b = "package B\npub func g(): Int = 1\n"
  val deps: List[String] = newList()
  deps.add(a)
  deps.add(b)
  val ctx = ctxOf(deps, "package P\nimport A as X\nimport B.{g as k}\n")
  val fsc = scopeOfFile(ctx, 0)
  assertEqual(viaText(qualifiedVia(fsc, "A")), "some:import A as X", "aliased")
  assertEqual(viaText(qualifiedVia(fsc, "B")), "some:import B.{g as k}", "selective with a rename")
  assertEqual(viaText(qualifiedVia(fsc, "P")), "some:", "own package")
  assertEqual(viaText(qualifiedVia(fsc, "C")), "none", "not imported")
}

test "externVia names the import extern that binds a local name" {
  val ctx = ctxOf(newList(), "package P\nimport extern System.Text.{StringBuilder as SB}\n")
  val fsc = scopeOfFile(ctx, 0)
  assertEqual(viaText(externVia(fsc, "SB")), "some:import extern System.Text", "the extern import")
  assertEqual(viaText(externVia(fsc, "Other")), "none", "an unbound name")
}

// ─────────────────────────────────────────────────────────────────────────────
// Node identity (docs/70 §6.1).
// ─────────────────────────────────────────────────────────────────────────────
func hasDuplicates(ids: in List[Int]): Bool {
  val seen: Map[Int, Bool] = newMap()
  var dup = false
  for i in ids {
    match mapGet(seen, i) {
      case Some(_) -> {
        dup = true
      }
      case None -> seen.add(i, true)
    }
  }
  dup
}

test "the parser leaves nodes unnumbered and renumbering numbers every node" {
  val src = "package P\npub func f(x: in Int): Int {\n  val y = match x {\n    case 0 -> 1\n    case n -> n + 1\n  }\n  y\n}\n"
  val file = parse(src).file
  val before = nodeIdsOf(file)
  assertTrue(before.count > 0, "the function has nodes")
  for i in before {
    assertEqualInt(i, 0, "unnumbered after parse")
  }
  val numbered = renumberNodeIds(file)
  val after = nodeIdsOf(numbered.file)
  assertEqualInt(after.count, numbered.count, "every node counted once")
  assertEqualInt(after.count, before.count, "numbering adds no nodes")
  assertFalse(hasDuplicates(after), "ids are unique")
  var mx = 0
  for i in after {
    assertTrue(i >= 1, "ids start at 1")
    if i > mx {
      mx = i
    }
  }
  assertEqualInt(mx, numbered.count, "ids are dense")
}

test "patterns in arms, bindings and range patterns are numbered" {
  val src = "package P\npub func g(x: in Int): Int {\n  val (a, b) = (x, x)\n  match a {\n    case 1 ..= 5 -> b\n    case _ -> 0\n  }\n}\n"
  val numbered = renumberNodeIds(parse(src).file)
  val ids = nodeIdsOf(numbered.file)
  assertFalse(hasDuplicates(ids), "ids are unique")
  for i in ids {
    assertTrue(i >= 1, "no node left at 0")
  }
}

test "renumbering twice gives the same ids" {
  val file = parse("package P\npub func h(): Int = 1 + 2\n").file
  val a = nodeIdsOf(renumberNodeIds(file).file)
  val b = nodeIdsOf(renumberNodeIds(renumberNodeIds(file).file).file)
  assertEqualInt(a.count, b.count, "same count")
  var i = 0
  while i < a.count {
    assertEqualInt(a[i], b[i], "same id")
    i = i + 1
  }
}

func headText(imports: in List[ImportDecl]): String {
  var s = ""
  for h in importHeads(imports) {
    s = s + h.head + "=" + h.target + ";"
  }
  s
}

test "import heads: explicit aliases first, then bare-import tails, then full paths" {
  val src = "package P\nimport Std.Collections\nimport Std.Json as J\nimport Other.Json\nimport Std.Core.{Option}\n"
  val heads = headText(parse(src).file.imports)
  assertEqual(
    heads,
    "J=Std.Json;Std.Json=Std.Json;Collections=Std.Collections;Std.Collections=Std.Collections;Json=Other.Json;Other.Json=Other.Json;Core=Std.Core;Std.Core=Std.Core;",
    "heads"
  )
}

test "import renames and importsPackage" {
  val imports = parse("package P\nimport Std.Collections.{List as L, Map}\nimport extern System.Math\n").file.imports
  val rs = importRenames(imports)
  assertEqualInt(rs.count, 1, "one rename")
  assertEqual(rs[0].local + "=" + rs[0].pkg + "." + rs[0].name, "L=Std.Collections.List", "rename")
  assertTrue(importsPackage(imports, "Std.Collections"), "imports Std.Collections")
  assertFalse(importsPackage(imports, "System.Math"), "extern is not a package")
}

test "import heads: two bare imports sharing a tail resolve first-wins (#3250)" {
  val imports = parse("package P\nimport A.Json\nimport B.Json\n").file.imports
  assertEqual(headText(imports), "Json=A.Json;A.Json=A.Json;B.Json=B.Json;", "first bare import owns the tail")
}

test "a second renumbering keeps ids dense from 1 and drops none" {
  val once = renumberNodeIds(parse("package P\npub func k(x: in Int): Int = x + 1\n").file)
  val twice = renumberNodeIds(once.file)
  assertEqualInt(twice.count, once.count, "same count")
  var seen = 0
  for i in nodeIdsOf(twice.file) {
    assertTrue(i >= 1 and i <= twice.count, "within 1..count")
    seen = seen + 1
  }
  assertEqualInt(seen, twice.count, "every node has an id")
}

func targetText(targets: in Map[String, TypeExpr], name: in String): String {
  match mapGet(targets, name) {
    case Some(te) -> match te.kind {
      case TRef(p) -> modulePathJoin(p.segments)
      case TGenericApp(h, _) -> modulePathJoin(h.segments) + "[..]"
      case TFunction(parameters, retTy) -> {
        var params = ""
        for p in parameters {
          params = params + (if params.length == 0 { "" } else { ", " }) + typeText(p)
        }
        "(" + params + ") -> " + typeText(retTy)
      }
      case _ -> "<other>"
    }
    case None -> "<none>"
  }
}

func typeText(te: in TypeExpr): String {
  match te.kind {
    case TRef(p) -> modulePathJoin(p.segments)
    case _ -> "<other>"
  }
}

test "an alias whose target is a renamed-import type resolves through the rename (#8752)" {
  val one = "package A.One\npub record Seed { n: Int }\n"
  val two = "package A.Two\npub record Seed { n: Int }\n"
  val deps: List[String] = newList()
  deps.add(one)
  deps.add(two)
  val ctx = ctxOf(deps, "package P\nimport A.One\nimport A.Two as T\nalias Pick = T.Seed\n")
  val targets = aliasTargetsFor(ctx, scopeOfFile(ctx, 0))
  assertEqual(targetText(targets, "Pick"), "A.Two.Seed", "T.Seed is A.Two's Seed")
}

test "an alias whose target is a selectively renamed type resolves to the renamed declaration (#8752)" {
  val two = "package A.Two\npub record Seed { n: Int }\n"
  val deps: List[String] = newList()
  deps.add(two)
  val ctx = ctxOf(deps, "package P\nimport A.Two.{Seed as S}\nalias Pick = S\n")
  assertEqual(targetText(aliasTargetsFor(ctx, scopeOfFile(ctx, 0)), "Pick"), "A.Two.Seed", "S is A.Two.Seed")
}

test "a file sees the pub aliases of the packages it imports, its own winning a name both declare" {
  val lib = "package Lib\npub alias Meters = Long\nalias Hidden = Int\npub alias Both = Int\n"
  val deps: List[String] = newList()
  deps.add(lib)
  val ctx = ctxOf(deps, "package P\nimport Lib\nalias Both = Long\n")
  val targets = aliasTargetsFor(ctx, scopeOfFile(ctx, 0))
  assertEqual(targetText(targets, "Meters"), "Long", "imported pub alias")
  assertEqual(targetText(targets, "Hidden"), "<none>", "a private alias is not reached")
  assertEqual(targetText(targets, "Both"), "Long", "own alias wins")
}

test "an imported alias's target names are qualified unless the file reads them bare (#8894)" {
  val lib = "package Lib\npub record Box { n: Int }\npub alias One = (Box) -> Int\n"
  val deps: List[String] = newList()
  deps.add(lib)
  val selective = ctxOf(deps, "package P\nimport Lib.{One}\n")
  assertEqual(targetText(aliasTargetsFor(selective, scopeOfFile(selective, 0)), "One"), "(Lib.Box) -> Int", "not seen")
  val whole = ctxOf(deps, "package P\nimport Lib\n")
  assertEqual(targetText(aliasTargetsFor(whole, scopeOfFile(whole, 0)), "One"), "(Box) -> Int", "seen bare")
  val shadowed = ctxOf(deps, "package P\nimport Lib\nrecord Box { n: Int }\n")
  assertEqual(targetText(aliasTargetsFor(shadowed, scopeOfFile(shadowed, 0)), "One"), "(Lib.Box) -> Int", "shadowed")
}

test "a package the file does not import contributes no alias" {
  val lib = "package Lib\npub alias Meters = Long\n"
  val deps: List[String] = newList()
  deps.add(lib)
  val ctx = ctxOf(deps, "package P\n")
  assertEqual(targetText(aliasTargetsFor(ctx, scopeOfFile(ctx, 0)), "Meters"), "<none>", "not imported")
}

test "a renamed import of an alias is reachable under its local name" {
  val lib = "package Lib\npub alias Meters = Long\n"
  val deps: List[String] = newList()
  deps.add(lib)
  val ctx = ctxOf(deps, "package P\nimport Lib.{Meters as M}\n")
  assertEqual(targetText(aliasTargetsFor(ctx, scopeOfFile(ctx, 0)), "M"), "Long", "M names Lib.Meters")
}

test "a parameterized alias and a self-named alias have no target" {
  val ctx = ctxOf(newList(), "package P\nalias MyList[T] = List[T]\nalias Random = Other.Random\n")
  val targets = aliasTargetsFor(ctx, scopeOfFile(ctx, 0))
  assertEqual(targetText(targets, "MyList"), "<none>", "parameterized")
  assertEqual(targetText(targets, "Random"), "<none>", "self-named")
}

test "expandImportHead leaves a head that already spells its package (#8894)" {
  val lib = "package A.B\npub func f(): Int = 0\n"
  val deps: List[String] = newList()
  deps.add(lib)
  deps.add("package Mq\npub func g(): Int = 0\n")
  val ctx = ctxOf(deps, "package P\nimport Mq\nimport A.B as Ab\n")
  val fsc = scopeOfFile(ctx, 0)
  val spelled: List[String] = newList()
  spelled.add("Mq")
  spelled.add("g")
  assertTrue(not isSome(expandImportHead(fsc, spelled)), "a bare import is not an alias")
  val collapsed: List[String] = newList()
  collapsed.add("A.B")
  collapsed.add("f")
  assertTrue(not isSome(expandImportHead(fsc, collapsed)), "a collapsed dotted head is not an alias")
  val aliased: List[String] = newList()
  aliased.add("Ab")
  aliased.add("f")
  assertTrue(isSome(expandImportHead(fsc, aliased)), "an alias expands")
}

test "expandImportHead leaves a qualified path whose first segment is another import's tail (#8894)" {
  val deps: List[String] = newList()
  deps.add("package A.Testing\npub func g(): Int = 0\n")
  deps.add("package Testing.C\npub func f(): Int = 0\n")
  val ctx = ctxOf(deps, "package P\nimport A.Testing\nimport Testing.C\n")
  val fsc = scopeOfFile(ctx, 0)
  val qualified: List[String] = newList()
  qualified.add("Testing")
  qualified.add("C")
  qualified.add("f")
  assertTrue(not isSome(expandImportHead(fsc, qualified)), "Testing.C is the package, not A.Testing")
  val bare: List[String] = newList()
  bare.add("Testing")
  bare.add("C")
  assertTrue(not isSome(expandImportHead(fsc, bare)), "the package path alone is qualified already")
  val tail: List[String] = newList()
  tail.add("Testing")
  tail.add("g")
  assertTrue(isSome(expandImportHead(fsc, tail)), "the tail head still expands")
}

// ─── Canonical signature type spellings (D1637) ──────────────────────────────
func spelledParams(ps: in List[Param]): String {
  val parts: List[String] = newList()
  for p in ps {
    parts.add(renderTypeExprKey(p.ty))
  }
  "(" + Str.join(",", parts.toArray()) + ")"
}

func sigText(src: in String): String {
  val file = canonicalSignatureTypes(parse(src).file)
  val parts: List[String] = newList()
  for it in file.items {
    match it.kind {
      case IFunc(fn) -> parts.add(fn.name + spelledParams(fn.params))
      case IImpl(d) -> parts.add(modulePathJoin(d.iface.head.segments) + " for " + renderTypeExprKey(d.target))
      case _ -> ()
    }
  }
  var res = ""
  for part in parts {
    res = if res.length == 0 { part } else { res + "; " + part }
  }
  res
}

test "signature types are spelled by the package path an import head names" {
  val src = "package App\nimport Lib.Store as SL\nimport Lib.Util.{Box as B}\nimport Lib.Shapes\n" +
    "func a(x: in SL.Store, f: () -> SL.Item): Unit { }\nfunc b(y: in B, z: in Shapes.Circle, w: in List[SL.Store]): Unit { }\n"
  assertEqual(
    sigText(src),
    "a(Lib.Store.Store,()->Lib.Store.Item); b(Lib.Util.Box,Lib.Shapes.Circle,List[Lib.Store.Store])",
    "heads expanded"
  )
}

test "a bare name, a full path and an unknown head stay as written" {
  val src = "package App\nimport Lib.Store\nfunc a(x: in Store, y: in Lib.Store.Item, z: in Other.T): Unit { }\n"
  assertEqual(sigText(src), "a(Store,Lib.Store.Item,Other.T)", "as written")
}

test "an impl's interface and target are spelled by their package" {
  val src = "package App\nimport Lib.Store as SL\nimpl SL.Sized for SL.Store {\n}\n"
  assertEqual(sigText(src), "Lib.Store.Sized for Lib.Store.Store", "impl spelled")
}

test "each file's signature types read its own import heads" {
  val srcs: List[String] = newList()
  srcs.add("package P\nimport Lib.One as L\nfunc a(x: in L.T): Unit { }\n")
  srcs.add("package P\nimport Lib.Two as L\nfunc b(x: in L.T): Unit { }\n")
  val spelled: List[String] = newList()
  for it in canonicalSignatureTypes(assembled(srcs)).items {
    match it.kind {
      case IFunc(fn) -> spelled.add(fn.name + spelledParams(fn.params))
      case _ -> ()
    }
  }
  assertEqualInt(spelled.count, 2, "two functions")
  assertEqual(spelled[0], "a(Lib.One.T)", "the first file's alias")
  assertEqual(spelled[1], "b(Lib.Two.T)", "the second file's alias")
}

// D1708: tables keyed by `NodeId` need every node the checker types numbered.
test "type invariants and fixtures are numbered" {
  val src = "@test_module\npackage P\nrecord R {\n  n: Int\n  invariant: abs(n) >= 0\n}\nopaque type O {\n  m: Int\n  invariant: abs(m) >= 0\n}\nfixture f: Int = abs(1)\n"
  val numbered = renumberNodeIds(parse(src).file)
  val ids = nodeIdsOf(numbered.file)
  assertEqualInt(ids.count, numbered.count, "every node is visited")
  assertTrue(ids.count >= 12, "both invariants and the fixture initialiser are visited")
  for id in ids {
    assertTrue(id > 0, "no node is left unnumbered")
  }
}
