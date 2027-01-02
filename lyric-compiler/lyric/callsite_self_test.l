//! callsite_self_test.l - Lyric.CallsiteExpand: the entry points of public functions with preconditions (docs/70 §10.2).
@test_module
package Lyric.CallsiteSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.CallsiteExpand
import Lyric.Resolve
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Callsite
import Lyric.Tir.Verify

func expandOf(src: in String): SourceFile {
  val origins: Map[String, Span] = newMap()
  expandEntries(parse(src).file, origins)
}

func names(file: in SourceFile): List[String] {
  val res: List[String] = newList()
  for it in file.items {
    match it.kind {
      case IFunc(d) -> res.add(d.name)
      case _ -> ()
    }
  }
  res
}

func funcNamed(file: in SourceFile, name: in String): FunctionDecl {
  for it in file.items {
    match it.kind {
      case IFunc(d) -> if d.name == name { return d }
      case _ -> ()
    }
  }
  panic("no function " + name)
}

func requiresCount(d: in FunctionDecl): Int {
  var n = 0
  for c in d.contracts {
    match c {
      case CCRequires(_, _) -> {
        n = n + 1
      }
      case _ -> ()
    }
  }
  n
}

test "a public function with requires: gets a precondition and a body entry" {
  val f = expandOf(
    "package P\n\npub func sub(a: Int, b: Int = 1): Int\n  requires: a >= b\n  ensures: result >= 0\n{\n  a - b\n}\n"
  )
  val ns = names(f)
  assertEqualInt(ns.count, 3, "the original and two helpers")
  val pre = funcNamed(f, preName("sub"))
  assertEqualInt(pre.params.count, 3, "the parameters and the call site")
  assertEqual(pre.params[2].name, siteParam, "the site is last")
  assertEqualInt(requiresCount(pre), 1, "the precondition moved to the entry")
  assertEqualInt(pre.contracts.count, 1, "no postcondition on the check")
  assertFalse(isSome(pre.params[1].dflt), "a helper takes every argument")
  val body = funcNamed(f, bodyName("sub"))
  assertEqualInt(requiresCount(body), 0, "the body never re-checks")
  assertEqualInt(body.contracts.count, 1, "the body keeps its postcondition")
  assertEqualInt(requiresCount(funcNamed(f, "sub")), 1, "the function itself is untouched")
}

test "generated items are private and the file still type-checks" {
  val f = expandOf("package P\n\npub func half(a: Int): Int\n  requires: a >= 0\n{\n  a / 2\n}\n")
  for it in f.items {
    match it.kind {
      case IFunc(d) -> if d.name.startsWith("__lyric_") { assertFalse(isSome(it.visibility), d.name + " is private") }
      case _ -> ()
    }
  }
  val res = check(f)
  for d in res.diagnostics {
    assertTrue(false, "unexpected: " + d.code + " " + d.message)
  }
}

test "an inout parameter is checked by value and passed by reference to the body" {
  val f = expandOf("package P\n\npub func byRef(a: inout Int): Int\n  requires: a > 0\n{\n  a\n}\n")
  assertTrue(isInMode(funcNamed(f, "__lyric_pre_byRef").params[0].mode), "the check takes the value")
  assertFalse(isInMode(funcNamed(f, "__lyric_body_byRef").params[0].mode), "the body takes the reference")
}

func isInMode(m: in ParamMode): Bool {
  match m {
    case PMIn -> true
    case _ -> false
  }
}

test "an out parameter is left out of the check and passed by reference to the body" {
  val f = expandOf("package P\n\npub func fill(n: Int, a: out Int): Int\n  requires: n > 0\n{\n  a = n\n  n\n}\n")
  assertTrue(funcNamed(f, "__lyric_pre_fill").params.count == 2, "the check takes n and the site")
  assertFalse(isInMode(funcNamed(f, "__lyric_body_fill").params[1].mode), "the body takes the reference")
}

test "an async function gets a synchronous check and an async body" {
  val f = expandOf("package P\n\npub async func later(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n")
  assertFalse(funcNamed(f, "__lyric_pre_later").isAsync, "the check runs at the call")
  assertTrue(funcNamed(f, "__lyric_body_later").isAsync, "the body stays async")
}

test "an interface method with requires: gets a precondition entry over the interface value" {
  val f = expandOf(
    "package P\n\npub interface Gauge {\n  func set(self: in Self, level: in Int): Int\n    requires: level > 0\n\n" +
      "  func twin(self: in Self, other: in Self): Int\n    requires: true\n}\n"
  )
  val pre = funcNamed(f, ifacePreName("Gauge", "set"))
  assertEqualInt(pre.params.count, 3, "the receiver, the argument and the call site")
  assertEqual(pre.params[2].name, siteParam, "the site is last")
  assertEqualInt(requiresCount(pre), 1, "the interface's clause")
  val twin = funcNamed(f, ifacePreName("Gauge", "twin"))
  assertEqual(typeHead(twin.params[1].ty), "Gauge", "a `Self` parameter is typed as the interface")
}

func typeHead(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> path.segments[0]
    case _ -> ""
  }
}

test "a bare sibling call in a clause becomes a call on the receiver" {
  val f = expandOf(
    "package P\n\npub interface Gauge {\n  @pure\n  func floor(self: in Self): Int\n\n" +
      "  func set(self: in Self, level: in Int): Int\n    requires: level > floor()\n\n" +
      "  func named(self: in Self, floor: in Int): Int\n    requires: floor > 0\n}\n"
  )
  assertEqualInt(requiresCount(funcNamed(f, ifacePreName("Gauge", "set"))), 1, "the clause is in the entry")
  assertEqualInt(requiresCount(funcNamed(f, ifacePreName("Gauge", "named"))), 1, "a parameter shadows the method")
  val res = check(f)
  for d in res.diagnostics {
    assertTrue(false, "unexpected: " + d.code + " " + d.message)
  }
}

test "an interface entry name reads back the interface and method, underscores included" {
  for pair in [("Gauge", "set"), ("Foo_", "_m"), ("A__b", "c__d"), ("Long_interface_name", "x")] {
    val (iface, method) = pair
    match ifacePreParts(ifacePreName(iface, method)) {
      case Some((i, m)) -> {
        assertEqual(i, iface, "interface of " + iface + "/" + method)
        assertEqual(m, method, "method of " + iface + "/" + method)
      }
      case None -> assertTrue(false, "unreadable: " + ifacePreName(iface, method))
    }
  }
  assertFalse(isSome(ifacePreParts(preName("sub"))), "a function's entry is not an interface's")
}

test "interface methods that cannot have an entry keep only the in-callee check" {
  val f = expandOf(
    "package P\n\npub interface Shadowed {\n  @pure\n  func floor(self: in Self): Int\n\n" +
      "  func set(self: in Self, level: in Int): Int\n    requires: forall (floor: Int) where floor == 0 implies level > floor()\n}\n\n" +
      "pub interface Impure {\n  func floor(self: in Self): Int\n\n" +
      "  func set(self: in Self, level: in Int): Int\n    requires: level > self.floor()\n}\n"
  )
  for n in names(f) {
    assertFalse(n.startsWith(ifacePrePrefix), "no entry: " + n)
  }
}

test "a generic interface and a method with type parameters get entries (D1699)" {
  val f = expandOf(
    "package P\n\npub interface Gen[T] {\n  func set(self: in Self, level: in Int): Int\n    requires: level > 0\n}\n\n" +
      "pub interface Typed {\n  func put[U](self: in Self, v: in U, n: in Int): Int\n    requires: n > 0\n}\n"
  )
  val ns = names(f)
  assertTrue(ns.contains(ifacePreName("Gen", "set")), "the generic interface's entry")
  assertTrue(ns.contains(ifacePreName("Typed", "put")), "the generic method's entry")
}

test "a clause calling a @pure sibling through self gets an entry" {
  val f = expandOf(
    "package P\n\npub interface Gauge {\n  @pure\n  func floor(self: in Self): Int\n\n" +
      "  func set(self: in Self, level: in Int): Int\n    requires: level > self.floor()\n}\n"
  )
  assertEqualInt(requiresCount(funcNamed(f, ifacePreName("Gauge", "set"))), 1, "the clause is in the entry")
}

test "a method of a generic record gets the two entry points as members" {
  val f = expandOf(
    "package P\n\npub record Box[T] {\n  item: T\n  n: Int\n\n" +
      "  func pull(self: in Box[T], q: in Int): T\n    requires: q <= self.n\n  {\n    self.item\n  }\n}\n"
  )
  var members = 0
  for it in f.items {
    match it.kind {
      case IRecord(d) -> {
        for m in d.members {
          match m {
            case RMFunc(fn) -> if fn.name.startsWith("__lyric_") { members = members + 1 }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  assertEqualInt(members, 2, "a precondition entry and a body entry")
}

test "functions that cannot split keep only the in-callee check" {
  val f = expandOf(
    "package P\n\nfunc priv(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\npub func noPre(a: Int): Int {\n  a\n}\n\n" +
      "pub func byOut(a: out Int): Int\n  requires: a == 0\n{\n  a = 1\n  a\n}\n\npub async func gen(a: Int): Int\n  requires: a > 0\n{\n  yield a\n}\n\n" +
      "@axiom\npub func ax(a: Int): Int\n  requires: a > 0\n"
  )
  for n in names(f) {
    assertFalse(n.startsWith("__lyric_"), "no helper: " + n)
  }
}

// `App`'s calls of `Lib`, rewritten by the caller-side check, and the verifier's findings over the result.
func rewrittenAppFindings(libSrc: in String, appSrc: in String): List[String] {
  val interner = newDefPathInterner()
  val noIter: Map[String, ExternIterInfo] = newMap()
  val noResolvers: List[ExternIterResolver] = newList()
  val noPkgs: List[ImportedPackage] = newList()
  val origins: Map[String, Span] = newMap()
  val libFile = renumberNodeIds(expandEntries(parse(libSrc).file, origins)).file
  val libCr = checkWithImportedPackagesForTargetIterShared(
    libFile,
    noPkgs,
    true,
    SMSUnchecked,
    noIter,
    noResolvers,
    interner
  )
  val libPb = buildPackage(newTyConvCtx(libCr.symbols), libCr.symbols, libFile, "Lib")
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(ImportedPackage(name = "Lib", items = libFile.items, imports = newList(), wholeImports = newList()))
  val appFile = renumberNodeIds(parse(appSrc).file).file
  val appCr = checkWithImportedPackagesForTargetIterShared(
    appFile,
    pkgs,
    true,
    SMSUnchecked,
    noIter,
    noResolvers,
    interner
  )
  val bundle: List[PackageBuild] = newList()
  bundle.add(libPb)
  bundle.add(buildPackage(newTyConvCtx(appCr.symbols), appCr.symbols, appFile, "App"))
  val done = rewriteCallsites(interner, bundle, newList())
  val res: List[String] = newList()
  for d in verifyPackage(done[1].pkg, libPb.pkg.symbols) {
    res.add(renderVerifyDiag("callsite", d))
  }
  res
}

test "a rewritten call with a nested or indexed inout place keeps every node unique (#10500)" {
  val lib = "package Lib\npub func bump(x: inout Int): Unit\n  requires: x > 0\n{\n  x = x + 1\n}\n"
  val app = "package App\nimport Lib\nrecord Inner {\n  var n: Int\n}\nrecord Outer {\n  var inner: Inner\n}\n" +
    "func f(): Unit {\n  var o = Outer(inner = Inner(n = 1))\n  var xs: array[2, Int] = [1, 2]\n" +
    "  var os: array[1, Outer] = [o]\n  val i = 0\n  bump(o.inner.n)\n  bump(xs[i])\n  bump(os[0].inner.n)\n}\n"
  val found = rewrittenAppFindings(lib, app)
  assertEqualInt(found.count, 0, if found.count > 0 { found[0] } else { "verifies" })
}

test "an impl entry name reads back the interface, type and method, underscores included" {
  match implPreParts(implPreName("I_a", "T_b", "m_c")) {
    case Some((iface, target, method)) -> {
      assertEqual(iface, "I_a", "the interface")
      assertEqual(target, "T_b", "the type")
      assertEqual(method, "m_c", "the method")
    }
    case None -> assertTrue(false, "the name reads back")
  }
  assertFalse(isSome(implPreParts(ifacePreName("I", "m"))), "an interface entry is not an impl entry")
}

test "the clauses an impl adds get an entry over the record, member names written through it" {
  val f = expandOf(
    "package P\n\npub record R {\n  pub cap: Int\n}\n\npub interface I {\n  func run(self: in Self, n: in Int): Int\n}\n\nimpl I for R {\n  func run(self: in R, n: in Int): Int\n    requires: n <= cap\n  {\n    n\n  }\n}\n"
  )
  val pre = funcNamed(f, implPreName("I", "R", "run"))
  assertEqualInt(pre.params.count, 3, "the receiver, the argument and the call site")
  assertEqual(pre.params[2].name, siteParam, "the site is last")
  assertEqualInt(requiresCount(pre), 1, "the added clause")
}

test "an added clause that may shadow a field keeps only the in-callee check" {
  val f = expandOf(
    "package P\n\npub record R {\n  pub cap: Int\n}\n\npub interface I {\n  func run(self: in Self, n: in Int): Int\n}\n\nimpl I for R {\n  func run(self: in R, n: in Int): Int\n    requires: n <= cap and (match n { case cap -> cap > 0 })\n  {\n    n\n  }\n}\n"
  )
  for name in names(f) {
    assertFalse(name.startsWith(implPrePrefix), name + " should not exist")
  }
}

test "a generic interface's entry is generic over the interface's and the method's type parameters" {
  val f = expandOf(
    "package P\n\npub interface I[T] {\n  func put[U](self: in Self, x: in T, y: in U, n: in Int): Int\n    requires: n > 0\n}\n"
  )
  val pre = funcNamed(f, ifacePreName("I", "put"))
  match pre.generics {
    case Some(g) -> assertEqualInt(g.params.count, 2, "the interface's parameter and the method's")
    case None -> assertTrue(false, "the entry is generic")
  }
  assertEqualInt(pre.params.count, 5, "the parameters and the call site")
}

test "a match arm or block that binds no member name still gets the entry" {
  val f = expandOf(
    "package P\n\npub record R {\n  pub cap: Int\n}\n\npub interface I {\n  func run(self: in Self, n: in Int): Int\n}\n\nimpl I for R {\n  func run(self: in R, n: in Int): Int\n    requires: n <= cap and (match n { case other -> other > 0 }) and { val x = n\n      x > 0 }\n  {\n    n\n  }\n}\n"
  )
  assertEqualInt(requiresCount(funcNamed(f, implPreName("I", "R", "run"))), 1, "the added clause")
}

test "a block binding a member name keeps only the in-callee check" {
  val f = expandOf(
    "package P\n\npub record R {\n  pub cap: Int\n}\n\npub interface I {\n  func run(self: in Self, n: in Int): Int\n}\n\nimpl I for R {\n  func run(self: in R, n: in Int): Int\n    requires: n <= cap and { val cap = n\n      cap > 0 }\n  {\n    n\n  }\n}\n"
  )
  for name in names(f) {
    assertFalse(name.startsWith(implPrePrefix), name + " should not exist")
  }
}
