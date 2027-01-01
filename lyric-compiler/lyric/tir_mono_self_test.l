//! tir_mono_self_test.l - Lyric.Tir.Mono (docs/70 §7.2, D500): monomorphisation on TIR.
//!
//! Each case builds a small package into TIR, runs `monoBundle`, and checks that the output
//! verifies (`Lyric.Tir.Verify`), that nothing generic is left, and that the instances are the ones
//! the calls and constructions name.
@test_module
package Lyric.TirMonoSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Resolve
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Verify
import Lyric.Tir.Mono
import Lyric.Tir.Contracts
import Lyric.Tir.Walk
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.Pipeline
import Lyric.ContractElaborator.{synthesizeInvariantCheckers}

record Mono {
  r: MonoResult
  built: Int
  total: Int
  diagnostics: Int
  interner: DefPathInterner
}

func monoOf(src: in String): Mono {
  monoOfWith(src, false)
}

func monoOfWith(src: in String, functionsOnly: in Bool): Mono {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  Mono(
    r = if functionsOnly {
      monoBundleFunctionsOnly(cr.symbols.interner, bundle)
    } else {
      monoBundle(cr.symbols.interner, bundle)
    },
    built = pb.built,
    total = pb.total,
    diagnostics = cr.diagnostics.count,
    interner = cr.symbols.interner
  )
}

/// `monoOf` with the result type of the one generic function written as `Int`, so an instance whose argument is not an `Int`
/// returns a value its signature does not name: a substitution gone wrong, which the source checker would never accept.
func monoOfRetypedGeneric(src: in String): Mono {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val fns: List[TFnDecl] = newList()
  for f in pb.pkg.funcs {
    if f.typeParams.count > 0 {
      fns.add(f.copy(ret = TPrim(kind = TPInt)))
    } else {
      fns.add(f)
    }
  }
  val broken = PackageBuild(
    pkg = TPackage(
      name = pb.pkg.name,
      symbols = pb.pkg.symbols,
      funcs = fns,
      impls = pb.pkg.impls,
      vals = pb.pkg.vals
    ),
    failed = pb.failed,
    total = pb.total,
    built = pb.built,
    names = pb.names,
    cases = pb.cases,
    uncovered = pb.uncovered,
    sites = pb.sites
  )
  val bundle: List[PackageBuild] = newList()
  bundle.add(broken)
  Mono(
    r = monoBundle(cr.symbols.interner, bundle),
    built = pb.built,
    total = pb.total,
    diagnostics = cr.diagnostics.count,
    interner = cr.symbols.interner
  )
}

func instancesOf(m: in Mono): PackageBuild {
  m.r.pkgs[m.r.pkgs.count - 1]
}

func keyOf(m: in Mono, sym: in SymbolId): String {
  match defPathKeyOf(m.interner, sym) {
    case Some(k) -> k
    case None -> "?"
  }
}

func instanceKeys(m: in Mono): List[String] {
  val ks: List[String] = newList()
  for i in m.r.instances {
    ks.add(keyOf(m, i.inst))
  }
  ks
}

func joinStrings(xs: in List[String], sep: in String): String {
  var s = ""
  for x in xs {
    s = s + x + sep
  }
  s
}

func fnKeys(m: in Mono): List[String] {
  val ks: List[String] = newList()
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      ks.add(keyOf(m, f.sym) + "/" + toString(f.typeParams.count))
    }
  }
  ks
}

func entKeys(m: in Mono): List[String] {
  val ks: List[String] = newList()
  for pb in m.r.pkgs {
    for e in pb.pkg.symbols {
      ks.add(keyOf(m, e.sym) + "/" + toString(e.typeParamCount))
    }
  }
  ks
}

func hasKey(m: in Mono, key: in String): Bool {
  for k in instanceKeys(m) {
    if k == key {
      return true
    }
  }
  false
}

func assertClean(m: in Mono, what: in String): Unit {
  assertCleanWith(m, what, false)
}

/// `assertClean`; `keepsMembers` is for the JVM policy (`MonoFunctionsOnly`), under which a member of a generic type stays one generic
/// (erased) member of its class and is not replaced by instances (D947).
func assertCleanWith(m: in Mono, what: in String, keepsMembers: in Bool): Unit {
  assertEqualInt(m.diagnostics, 0, what + ": the source checks")
  assertTrue(m.total > 0, what + ": the source has bodies")
  assertEqualInt(m.built, m.total, what + ": every body builds")
  assertEqualInt(
    m.r.diags.count,
    0,
    what + ": no mono diagnostic" + (if m.r.diags.count > 0 { " " + m.r.diags[0].message } else { "" })
  )
  val bad = verifyMonoBundle(m.r).failures
  assertEqualInt(bad.count, 0, what + ": verifies" + (if bad.count > 0 { " " + bad[0] } else { "" }))
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      if not (keepsMembers and f.ownerParamCount > 0) {
        assertEqualInt(f.typeParams.count, 0, what + ": no generic function is left")
      }
    }
  }
}

func firstFnNamed(pb: in PackageBuild, m: in Mono, name: in String): Option[TFnDecl] {
  for f in pb.pkg.funcs {
    if keyOf(m, f.sym).startsWith("App::" + name + "(") {
      return Some(value = f)
    }
  }
  None
}

func tailOf(f: in TFnDecl): Option[TExpr] {
  match f.body {
    case Some(b) -> match b.kind { case XBlock(_, t) -> t; case _ -> Some(value = b) }
    case None -> None
  }
}

test "a generic function called at Int has one instance named by its key" {
  val m = monoOf("package App\nfunc id[T](x: in T): T { x }\nfunc main(): Int { id(3) }\n")
  assertClean(m, "id")
  assertEqualInt(m.r.instances.count, 1, "one instance")
  assertTrue(hasKey(m, "App::id[Int](_)"), "the key puts the arguments before the parameter list")
  assertEqualInt(m.r.pkgs.count, 2, "the package and the instances")
  assertEqualInt(m.r.pkgs[0].pkg.funcs.count, 1, "only main stays in App")
  assertEqualInt(instancesOf(m).pkg.funcs.count, 1, "the instance body is in the instances package")
  assertTrue(instancesOf(m).pkg.name == "Lyric.Mono.Instances", "the synthetic package")
}

test "the call names the instance and has no type arguments" {
  val m = monoOf("package App\nfunc id[T](x: in T): T { x }\nfunc main(): Int { id(3) }\n")
  assertClean(m, "id call")
  match firstFnNamed(m.r.pkgs[0], m, "main") {
    case Some(f) -> match tailOf(f) {
      case Some(t) -> match t.kind {
        case XCall(callee, _) -> match callee {
          case Direct(sym, targs) -> {
            assertEqualInt(targs.count, 0, "no type arguments")
            assertTrue(keyOf(m, sym) == "App::id[Int](_)", "the instance symbol")
          }
          case _ -> assertTrue(false, "a direct callee")
        }
        case _ -> assertTrue(false, "a call")
      }
      case None -> assertTrue(false, "a tail")
    }
    case None -> assertTrue(false, "main")
  }
}

test "two calls at one type share an instance and a second type makes another" {
  val m = monoOf(
    "package App\nfunc id[T](x: in T): T { x }\nfunc a(): Int { id(3) + id(4) }\nfunc b(): String { id(\"s\") }\n"
  )
  assertClean(m, "sharing")
  assertEqualInt(m.r.instances.count, 2, "Int and String")
  assertTrue(hasKey(m, "App::id[Int](_)"), "Int")
  assertTrue(hasKey(m, "App::id[String](_)"), "String")
  assertEqualInt(instancesOf(m).pkg.funcs.count, 2, "two bodies")
}

test "a generic function that calls another instantiates it at its own arguments" {
  val m = monoOf(
    "package App\nfunc id[T](x: in T): T { x }\nfunc twice[T](x: in T): T { id(id(x)) }\nfunc main(): Int { twice(5) }\n"
  )
  assertClean(m, "transitive")
  assertTrue(hasKey(m, "App::twice[Int](_)"), "twice at Int")
  assertTrue(hasKey(m, "App::id[Int](_)"), "id at Int, asked for by twice's body")
  assertEqualInt(m.r.instances.count, 2, "no other instance")
}

test "a generic record applied to arguments is an instance with concrete fields" {
  val m = monoOf(
    "package App\nrecord Box[T] { v: T }\nfunc mk(): Box[Int] { Box(v = 3) }\nfunc get(b: in Box[Int]): Int { b.v }\n"
  )
  assertClean(m, "record")
  assertTrue(hasKey(m, "App::Box[Int]"), "the record instance")
  var found = false
  for en in instancesOf(m).pkg.symbols {
    if keyOf(m, en.sym) == "App::Box[Int]" {
      found = true
      assertEqualInt(en.fields.count, 1, "one field")
      assertTrue(tyEq(en.fields[0].ty, tyInt()), "the field is an Int")
      assertEqualInt(en.typeParamCount, 0, "not origin")
    }
  }
  assertTrue(found, "the instance has an entry")
}

test "a generic union is an instance whose cases are instances in declaration order" {
  val m = monoOf(
    "package App\nunion Opt[T] { case Nope\n case Has(v: T) }\nfunc some(): Opt[Int] { Has(v = 3) }\nfunc none(): Opt[Int] { Nope }\nfunc get(o: in Opt[Int]): Int {\n  match o {\n    case Has(v) -> v\n    case Nope -> 0\n  }\n}\n"
  )
  assertClean(m, "union")
  assertTrue(hasKey(m, "App::Opt[Int]"), "the union instance")
  val inst = instancesOf(m)
  var unionSym = SymbolId(id = 0)
  for i in m.r.instances {
    if keyOf(m, i.inst) == "App::Opt[Int]" {
      unionSym = i.inst
    }
  }
  match mapGet(inst.cases, unionSym.id) {
    case Some(cs) -> {
      assertEqualInt(cs.count, 2, "two cases")
      assertTrue(keyOf(m, cs[0]) == "App::Opt[Int]::Nope", "the first case keeps its place")
      assertTrue(keyOf(m, cs[1]) == "App::Opt[Int]::Has", "the second case")
    }
    case None -> assertTrue(false, "the case list of the instance")
  }
}

test "a generic member of a generic record is instantiated at the receiver's arguments" {
  val m = monoOf(
    "package App\nrecord Box[T] {\n  v: T\n  func get(self: in Box[T]): T { self.v }\n}\nfunc fetch(b: in Box[Int]): Int { b.get() }\n"
  )
  assertClean(m, "member")
  assertTrue(
    hasKey(m, "App::Box[Int]"),
    "the record: " + joinStrings(instanceKeys(m), ";") + " funcs " + joinStrings(fnKeys(m), ";") + " ents " +
      joinStrings(entKeys(m), ";")
  )
  var member = false
  for k in instanceKeys(m) {
    if k.startsWith("App::Box::get[Int]") {
      member = true
    }
  }
  assertTrue(member, "the method instance")
}

test "a value-generic parameter becomes the length" {
  val m = monoOf(
    "package App\nfunc size[N: Nat](a: in array[N, Int]): Int {\n  N\n}\nfunc main(): Int {\n  val a: array[3, Int] = [1, 2, 3]\n  size(a)\n}\n"
  )
  assertClean(m, "value origin")
  assertTrue(hasKey(m, "App::size[3](_)") or hasKey(m, "App::size[3](_)"), "the length is the argument")
}

test "every member of a value-generic type's instance is instantiated, called or not (D924)" {
  val m = monoOf(
    "package App\nprotected type Ring[N: Nat] {\n  var buf: array[N, Int]\n  var filled: Int = 0\n  entry push(v: in Int): Unit {\n    filled = filled + 1\n  }\n  func capacity(): Int = N\n  func count(): Int = filled\n}\nfunc main(): Int {\n  val a: array[3, Int] = [0, 0, 0]\n  val r = Ring(buf = a)\n  r.push(1)\n  r.count()\n}\n"
  )
  assertClean(m, "value-generic members")
  var push = false
  var capacity = false
  var count = false
  for k in instanceKeys(m) {
    if k.startsWith("App::Ring::push[3]") {
      push = true
    }
    if k.startsWith("App::Ring::capacity[3]") {
      capacity = true
    }
    if k.startsWith("App::Ring::count[3]") {
      count = true
    }
  }
  assertTrue(push, "the called entry")
  assertTrue(count, "the called function")
  assertTrue(capacity, "a member nothing calls is part of the specialisation: " + joinStrings(instanceKeys(m), ";"))
}

test "a generic function nothing calls leaves no instance" {
  val m = monoOf("package App\nfunc id[T](x: in T): T { x }\nfunc main(): Int { 1 }\n")
  assertClean(m, "uncalled")
  assertEqualInt(m.r.instances.count, 0, "none")
  assertEqualInt(instancesOf(m).pkg.funcs.count, 0, "no body")
}

test "polymorphic recursion ends with a diagnostic" {
  val m = monoOf(
    "package App\nrecord Box[T] { v: T }\nfunc grow[T](x: in T, n: in Int): Int {\n  if n == 0 { 0 } else { grow(Box(v = x), n - 1) }\n}\nfunc main(): Int { grow(1, 3) }\n"
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  var seen = false
  for d in m.r.diags {
    if d.code == "M0010" {
      seen = d.message.contains("App::grow") and d.message.contains("(reached App::grow[")
    }
  }
  assertTrue(seen, "M0010 names the generic and the instantiation that ran away")
}

func monoHas(m: in Mono, code: in String): Bool {
  match monoDiagOf(m, code) {
    case Some(_) -> true
    case None -> false
  }
}

func monoDiagOf(m: in Mono, code: in String): Option[MonoDiag] {
  for d in m.r.diags {
    if d.code == code {
      return Some(value = d)
    }
  }
  None
}

test "an instance whose primitive argument lacks a where-bound marker is M0001 at the call" {
  val m = monoOf(
    "package App\nfunc sub2[T](a: in T, b: in T): T where T: Sub { a - b }\nfunc outer[T](a: in T, b: in T): T where T: Add { sub2(a, b) }\nfunc main(): Int { val s = outer(\"a\", \"b\")\n  0 }\n"
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  match monoDiagOf(m, "M0001") {
    case Some(d) -> {
      assertEqual(
        d.message,
        "generic call 'sub2': type argument 'T = String' does not satisfy 'where T: Sub'",
        "the M0001 message"
      )
      match d.span {
        case Some(sp) -> {
          assertEqualInt(sp.startPos.line, 3, "the line of the inner call")
          assertEqualInt(sp.startPos.column, 51, "the column of the inner call")
        }
        case None -> assertTrue(false, "the call's position")
      }
    }
    case None -> assertTrue(false, "M0001 is reported")
  }
}

test "a user type named like a marker is not a marker (D1310)" {
  val m = monoOf(
    "package App\nrecord Add { v: Int }\nfunc sub2[T](a: in T, b: in T): T where T: Sub { a }\nfunc main(): Int {\n  val r = sub2(Add(v = 1), Add(v = 2))\n  0 }\n"
  )
  assertTrue(not monoHas(m, "M0001"), "a user record named Add is judged by T0108, not as a marker")
  val it = newDefPathInterner()
  val user = TNamed(sym = internDefPathKey(it, "App::Add"), args = newList())
  assertTrue(markerNameOf(it, user) == None, "App::Add is no marker")
  val real = TNamed(sym = markerSymbolOf(it, "Add"), args = newList())
  assertEqual(match markerNameOf(it, real) { case Some(n) -> n; case None -> "" }, "Add", "Lyric.Marker.Add is")
  assertTrue(markerNameOf(it, tyInt()) == None, "a primitive is none")
}

test "a carried generic with a marker bound is checked in the consumer (D1310)" {
  val both = libAndAppOf(
    "package Lib\npub func sub2[T](a: in T, b: in T): T where T: Sub { a - b }\n",
    "package App\nimport Lib\nfunc outer[T](a: in T, b: in T): T where T: Add { sub2(a, b) }\nfunc main(): Int {\n  val s = outer(\"a\", \"b\")\n  0 }\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), providerFrom(both.pbs[0]))
  var seen = false
  for d in r.diags {
    if d.code == "M0001" {
      seen = true
    }
  }
  assertTrue(seen, "M0001 for the carried sub2 at String")
}

test "an instance whose primitive argument holds every marker is not M0001" {
  val m = monoOf(
    "package App\nfunc sub2[T](a: in T, b: in T): T where T: Sub { a - b }\nfunc big[T](a: in T, b: in T): Bool where T: Compare { a > b }\nfunc outer[T](a: in T, b: in T): T where T: Sub { sub2(a, b) }\nfunc main(): Int { val s = outer(5, 3)\n  val b = big(\"a\", \"b\")\n  0 }\n"
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  assertTrue(not monoHas(m, "M0001"), "no M0001")
}

test "an instance whose substituted body is ill formed is M0007 at the call that demanded it (D1388)" {
  val m = monoOfRetypedGeneric("package App\nfunc keep[T](x: in T): T { x }\nfunc main(): Bool { keep(true) }\n")
  assertEqualInt(m.diagnostics, 0, "the source checks")
  var seen = false
  for d in pipeMonoDiagnostics(m.r) {
    if d.code == "M0007" {
      seen = true
      assertTrue(Str.contains(d.message, "cannot specialise 'App::keep[Bool]"), "names the instance: " + d.message)
      assertTrue(
        Str.contains(d.message, "with its type arguments substituted the body does not type-check ("),
        "gives the reason: " + d.message
      )
      assertTrue(d.span.startPos.line > 0, "at the call that demanded it")
    }
  }
  assertTrue(seen, "M0007 names the instance")
}

test "an instance that is well formed is not M0007 (D1388)" {
  val m = monoOf("package App\nfunc keep[T](x: in T): T { x }\nfunc main(): Bool { keep(true) }\n")
  for d in m.r.diags {
    assertTrue(d.code != "M0007", "no M0007: " + d.message)
  }
}

test "the diagnostics of the pass are build errors with their code (D1387)" {
  val m = monoOf(
    "package App\nrecord Box[T] { v: T }\nfunc grow[T](x: in T, n: in Int): Int {\n  if n == 0 { 0 } else { grow(Box(v = x), n - 1) }\n}\nfunc main(): Int { grow(1, 3) }\n"
  )
  val ds = pipeMonoDiagnostics(m.r)
  assertEqualInt(ds.count, m.r.diags.count, "one error for each diagnostic of the pass")
  assertTrue(ds.count > 0, "the runaway instantiation is reported")
  assertEqual(ds[0].code, "M0010", "with the pass's code")
  assertTrue(ds[0].severity == DiagError, "as an error")
  val clean = monoOf("package App\nfunc id[T](x: in T): T { x }\nfunc main(): Int { id(1) }\n")
  assertEqualInt(pipeMonoDiagnostics(clean.r).count, 0, "a clean bundle has none")
}

func implKeys(m: in Mono): List[String] {
  val ks: List[String] = newList()
  for pb in m.r.pkgs {
    for im in pb.pkg.impls {
      ks.add(keyOf(m, im.iface) + " for " + toString(im.ifaceArgs.count) + " args")
    }
  }
  ks
}

test "a call through a generic interface names the interface's instance and its method (D860, slice 2)" {
  val m = monoOf(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord IntBox { v: Int }\nimpl Holder[Int] for IntBox { func get(self: in IntBox): Int = self.v }\nfunc read(h: in Holder[Int]): Int = h.get()\nfunc main(): Int = read(IntBox(v = 3))\n"
  )
  // The checker reports T0217 here (a target that cannot lower a generic interface); the builder does not care.
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.r.diags.count, 0, "no diagnostic")
  assertEqualInt(m.r.unresolved.count, 0, "nothing is left generic: " + joinStrings(mapKeys(m.r.unresolved), "; "))
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
  assertTrue(joinStrings(instanceKeys(m), ",").contains("App::Holder[Int]"), joinStrings(instanceKeys(m), ","))
  val impls = implKeys(m)
  assertEqualInt(impls.count, 1, "the impl block")
  assertTrue(impls[0] == "App::Holder[Int] for 0 args", impls[0])
}

test "a generic impl is instantiated at each instance of its target (D860, slice 2)" {
  val m = monoOf(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord Box[T] { v: T }\nimpl[T] Holder[T] for Box[T] { func get(self: in Box[T]): T = self.v }\nfunc read(h: in Holder[Int]): Int = h.get()\nfunc main(): Int = read(Box(v = 3))\nfunc other(): String = Box(v = \"s\").v\n"
  )
  // The checker reports T0217 here (a target that cannot lower a generic interface); the builder does not care.
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.r.diags.count, 0, "no diagnostic")
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
  val inst = instancesOf(m)
  assertEqualInt(inst.pkg.impls.count, 2, "one impl per instance of Box: Int and String")
  var intImpl = false
  for im in inst.pkg.impls {
    assertEqualInt(im.typeParams.count, 0, "an instance has no parameters")
    assertEqualInt(im.members.count, 1, "its get")
    if keyOf(m, im.iface) == "App::Holder[Int]" {
      intImpl = true
      assertEqualInt(im.ifaceArgs.count, 0, "the interface is its instance")
    }
  }
  assertTrue(
    intImpl,
    "Holder[Int] is implemented at Box[Int]: " + joinStrings(mapKeys(m.r.unresolved), "; ") + " | " +
      joinStrings(instanceKeys(m), ",")
  )
}

test "an impl member with type parameters of its own is instantiated per call (D513 follow-up)" {
  val m = monoOf(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord Box[T] { v: T }\nimpl[T] Holder[T] for Box[T] {\n  func get(self: in Box[T]): T = self.v\n  func pick[U](self: in Box[T], d: in U): U = d\n}\nfunc main(): Int = Box(v = 3).pick(5)\n"
  )
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.r.diags.count, 0, "no diagnostic")
  assertEqualInt(m.r.unresolved.count, 0, "nothing is left generic: " + joinStrings(mapKeys(m.r.unresolved), "; "))
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
  assertTrue(
    joinStrings(instanceKeys(m), ",").contains("pick"),
    "the member is instantiated at its call: " + joinStrings(instanceKeys(m), ",")
  )
  val inst = instancesOf(m)
  for im in inst.pkg.impls {
    assertEqualInt(im.members.count, 1, "only get is an interface method; pick is instantiated per call")
  }
  val keys = instanceKeys(m)
  assertTrue(
    keys.contains("App::Box[T]::$impl[Int,Int](Holder[T])::pick(_,_)"),
    "pick is instantiated at the impl's argument and its own: " + joinStrings(keys, ",")
  )
  assertTrue(
    keys.contains("App::Box[T]::$impl[Int](Holder[T])::get(_)"),
    "get is the impl instance's member: " + joinStrings(keys, ",")
  )
  assertTrue(
    not keys.contains("App::Box[T]::$impl[Int](Holder[T])::pick(_,_)"),
    "pick is not a member of the impl instance, which has only the impl's own arguments: " + joinStrings(keys, ",")
  )
}

func countBuiltinNamed(m: in Mono, name: in String): Int {
  val n: List[Int] = newList()
  n.add(0)
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteBuiltin(name, n, e) },
    preStmt = { st: TStmt -> None }
  )
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      match f.body {
        case Some(b) -> {
          walkExpr(w, b)
        }
        case None -> ()
      }
    }
  }
  n[0]
}

func noteBuiltin(name: in String, n: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XCall(Intrinsic(IoBuiltin(b)), _) -> if b == name { n[0] = n[0] + 1 }
    case _ -> ()
  }
  e
}

val genericDefaultSrc: String = "package App\ntype Level = Int derives Default\n@derive(Default)\nrecord Slot {\n  n: Int = 7\n  label: String\n  level: Level\n}\nfunc zeroOf[T](x: in T): T\n  where T: Default\n{\n  T.default()\n}\nfunc main(): Int {\n  val a = zeroOf(Slot(n = 1, label = \"x\", level = Level.from(2)))\n  val b = zeroOf(\"s\")\n  val c = zeroOf(Level.from(3))\n  val d = zeroOf(5)\n  a.n\n}\n"

test "T.default() at a record, a String and a distinct type is the zero as ordinary nodes; a scalar keeps the built-in (D887)" {
  val m = monoOf(genericDefaultSrc)
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.r.diags.count, 0, "no diagnostic")
  assertEqualInt(m.r.unresolved.count, 0, "nothing is left generic: " + joinStrings(mapKeys(m.r.unresolved), "; "))
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
  assertEqualInt(countBuiltinNamed(m, "default"), 1, "only the Int specialisation keeps the built-in")
}

func genericDefaultOf(recordDecl: in String, arg: in String): Mono {
  monoOf(
    "package App\n@derive(Default)\n" + recordDecl +
      "\nfunc seven(): Int { 7 }\nfunc zeroOf[T](x: in T): T\n  where T: Default\n{\n  T.default()\n}\nfunc main(): Int {\n  val a = zeroOf(" +
      arg +
      ")\n  0\n}\n"
  )
}

test "T.default() at a record with a negated literal default is the construction (D887)" {
  val m = genericDefaultOf("record Neg {\n  n: Int = -1\n}", "Neg(n = 3)")
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(countBuiltinNamed(m, "default"), 0, "the record is constructed, not left as the built-in")
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "T.default() at a record with a non-literal default is the construction with that default (D887, D902)" {
  val m = genericDefaultOf("record Calc {\n  n: Int = seven()\n}", "Calc(n = 3)")
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(countBuiltinNamed(m, "default"), 0, "the record is constructed, not left as the built-in")
  assertTrue(directCallsEnding(m, "App::seven()").count >= 1, "the field's default is the call the declaration names")
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "T.default() at a record whose default is a bare generic union case is the construction (D902)" {
  val m = genericDefaultOf(
    "union Maybe[T] {\n  case Nada\n  case Got(v: T)\n}\nrecord Opt {\n  o: Maybe[Int] = Nada\n  n: Int = seven()\n}",
    "Opt(o = Got(v = 1), n = 2)"
  )
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(countBuiltinNamed(m, "default"), 0, "constructed, not left as the built-in")
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "T.default() at a record mixing a literal default, an expression default and no default (D902)" {
  val m = genericDefaultOf(
    "record Mix {\n  a: Int = 5\n  b: Int = seven()\n  label: String\n  flag: Bool\n}",
    "Mix(a = 1, b = 2, label = \"x\", flag = true)"
  )
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(countBuiltinNamed(m, "default"), 0, "constructed")
  assertEqualInt(directCallsEnding(m, "App::seven()").count, 1, "exactly the one expression default is called")
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

func upcastTargets(m: in Mono): List[String] {
  val acc: List[String] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteUpcast(m, acc, e) },
    preStmt = { st: TStmt -> None }
  )
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      match f.body {
        case Some(b) -> {
          walkExpr(w, b)
        }
        case None -> ()
      }
    }
  }
  acc
}

func noteUpcast(m: in Mono, acc: in List[String], e: in TExpr): TExpr {
  match e.kind {
    case XConvert(CvUpcast(i), _) -> {
      acc.add(keyOf(m, i))
    }
    case _ -> ()
  }
  e
}

test "an upcast to an instance of a generic interface names the instance (D513 follow-up)" {
  val m = monoOf(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord IntBox { v: Int }\nimpl Holder[Int] for IntBox { func get(self: in IntBox): Int = self.v }\nfunc main(): Int {\n  val h: Holder[Int] = IntBox(v = 3)\n  h.get()\n}\n"
  )
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.r.unresolved.count, 0, "nothing is left generic: " + joinStrings(mapKeys(m.r.unresolved), "; "))
  val ups = upcastTargets(m)
  assertTrue(ups.count > 0, "the conversion is there")
  for u in ups {
    assertTrue(u == "App::Holder[Int]", "the upcast names the instance: " + u)
  }
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

func noteDirectEnding(m: in Mono, acc: in List[String], suffix: in String, e: in TExpr): TExpr {
  match e.kind {
    case XCall(Direct(s, _), _) -> {
      val k = keyOf(m, s)
      if k.endsWith(suffix) {
        acc.add(k)
      }
    }
    case _ -> ()
  }
  e
}

/// The keys of the functions the `Direct` calls of the output name, for the callees whose key ends in `suffix`.
func directCallsEnding(m: in Mono, suffix: in String): List[String] {
  val acc: List[String] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteDirectEnding(m, acc, suffix, e) },
    preStmt = { st: TStmt -> None }
  )
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      match f.body {
        case Some(b) -> {
          walkExpr(w, b)
        }
        case None -> ()
      }
    }
  }
  acc
}

func noteRecordEq(acc: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XCall(Intrinsic(op), args) -> {
      val isEq = match op { case IoEq -> true; case IoNeq -> true; case _ -> false }
      if isEq and args.count == 2 {
        match args[0] {
          case TArgIn(v) -> match v.ty { case TNamed(_, _) -> { acc.add(1) }; case _ -> () }
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  e
}

func intrinsicEqCountAtRecord(m: in Mono): Int {
  val acc: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteRecordEq(acc, e) },
    preStmt = { st: TStmt -> None }
  )
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      match f.body {
        case Some(b) -> {
          walkExpr(w, b)
        }
        case None -> ()
      }
    }
  }
  acc.count
}

func noteDoubleEq(acc: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XCall(Intrinsic(op), args) -> {
      val isEq = match op { case IoEq -> true; case IoNeq -> true; case _ -> false }
      if isEq and args.count == 2 {
        match args[0] {
          case TArgIn(v) -> match v.ty { case TPrim(TPDouble) -> { acc.add(1) }; case _ -> () }
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  e
}

func intrinsicEqCountAtDouble(m: in Mono): Int {
  val acc: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteDoubleEq(acc, e) },
    preStmt = { st: TStmt -> None }
  )
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      match f.body {
        case Some(b) -> {
          walkExpr(w, b)
        }
        case None -> ()
      }
    }
  }
  acc.count
}

test "== through a type parameter at a record calls the record's structural __eq (D888)" {
  val m = monoOf(
    "package App\nrecord P { x: Int, y: Int }\nref record Cell { var n: Int }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc differ[T](a: T, b: T): Bool = a != b\nfunc main(): Int {\n  val c = Cell(n = 1)\n  if same(P(x = 1, y = 2), P(x = 1, y = 2)) and differ(P(x = 1, y = 2), P(x = 2, y = 2)) and same(c, c) and same(3, 3) { 1 } else { 0 }\n}\n"
  )
  assertClean(m, "== at a record")
  val ks = fnKeys(m)
  var hasPEq = false
  var hasCellEq = false
  for k in ks {
    if k == "App::__lyric_eq_P(P,P)/0" {
      hasPEq = true
    }
    if k.contains("__lyric_eq_Cell") {
      hasCellEq = true
    }
  }
  assertTrue(hasPEq, "the value record's __eq is in the output: " + joinStrings(ks, "; "))
  assertFalse(hasCellEq, "a record with identity has no __eq")
  val calls = directCallsEnding(m, "App::__lyric_eq_P(P,P)")
  assertEqualInt(calls.count, 2, "== and != at P each call __eq")
  assertEqualInt(intrinsicEqCountAtRecord(m), 1, "only the identity record keeps an IoEq at a record type")
}

test "a record's __eq is added once however many instances call it (D888)" {
  val m = monoOf(
    "package App\nrecord P { x: Int, y: Int }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc other[T](a: T, b: T): Bool = same(a, b)\nfunc main(): Int {\n  if same(P(x = 1, y = 2), P(x = 1, y = 2)) and other(P(x = 1, y = 2), P(x = 1, y = 2)) { 1 } else { 0 }\n}\n"
  )
  assertClean(m, "one __eq")
  var n = 0
  for k in fnKeys(m) {
    if k == "App::__lyric_eq_P(P,P)/0" {
      n = n + 1
    }
  }
  assertEqualInt(n, 1, "one declaration")
}

test "the passes that run before mono keep the record __eq functions (D888)" {
  val src = "package App\nrecord P { x: Int, y: Int }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc main(): Int {\n  if same(P(x = 1, y = 2), P(x = 1, y = 2)) { 1 } else { 0 }\n}\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  assertEqualInt(pb.eqFns.count, 1, "the builder writes P's __eq")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  val elaborated = elaborateBundle(cr.symbols.interner, bundle, true)
  assertEqualInt(elaborated[0].eqFns.count, 1, "the contracts pass keeps it")
  val r = monoBundle(cr.symbols.interner, elaborated)
  var n = 0
  for f in r.pkgs[r.pkgs.count - 1].pkg.funcs {
    if keyOf(Mono(r = r, built = 0, total = 0, diagnostics = 0, interner = cr.symbols.interner), f.sym) == "App::__lyric_eq_P(P,P)" {
      n = n + 1
    }
  }
  assertEqualInt(n, 1, "mono adds it to the instances package")
}

func eqFnKeysContaining(m: in Mono, part: in String): List[String] {
  val res: List[String] = newList()
  for k in fnKeys(m) {
    if k.contains(part) {
      res.add(k)
    }
  }
  res
}

test "the builder writes a generic __lyric_eq_ template for a generic record (D889)" {
  val src = "package App\nrecord Box[T] { value: T }\nfunc main(): Int { 1 }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  assertEqualInt(pb.eqFns.count, 1, "Box has a template")
  for k in mapKeys(pb.eqFns) {
    match mapGet(pb.eqFns, k) {
      case Some(fd) -> assertEqualInt(fd.typeParams.count, 1, "over the record's one parameter")
      case None -> ()
    }
  }
}

test "== through a type parameter at an instance of a generic record calls the instantiated __lyric_eq_ (D889)" {
  val m = monoOf(
    "package App\nrecord Box[T] { value: T }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc main(): Int {\n  if same(Box(value = 1), Box(value = 1)) and same(Box(value = Box(value = 2)), Box(value = Box(value = 2))) and same(Box(value = 1.5), Box(value = 1.5)) { 1 } else { 0 }\n}\n"
  )
  assertClean(m, "== at generic record instances")
  val eqs = eqFnKeysContaining(m, "__lyric_eq_Box__")
  assertEqualInt(eqs.count, 3, "Box[Int], Box[Box[Int]] and Box[Double] have one: " + joinStrings(fnKeys(m), "; "))
  assertEqualInt(intrinsicEqCountAtRecord(m), 0, "no comparison at a record stays an IoEq")
}

test "each instance of a generic record gets its own equality function name (D889)" {
  val m = monoOf(
    "package App\nrecord Box[T] { value: T }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc main(): Int {\n  if same(Box(value = 1), Box(value = 1)) and same(Box(value = 1i64), Box(value = 1i64)) and same(Box(value = \"a\"), Box(value = \"a\")) and same(Box(value = Box(value = 2)), Box(value = Box(value = 2))) { 1 } else { 0 }\n}\n"
  )
  assertClean(m, "four instances")
  val eqs = eqFnKeysContaining(m, "__lyric_eq_Box__")
  assertEqualInt(eqs.count, 4, "one function per instance: " + joinStrings(eqs, "; "))
  val seen: Map[String, Bool] = newMap()
  for k in eqs {
    assertFalse(seen.containsKey(k), "no two instances share a name: " + k)
    seen.add(k, true)
  }
}

test "a Float or Double argument of a generic record is compared with the NaN rule (D172, #9500)" {
  val m = monoOf(
    "package App\nrecord Pair[A, B] { a: A, b: B }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc main(): Int {\n  if same(Pair(a = 1, b = 2.5), Pair(a = 1, b = 2.5)) { 1 } else { 0 }\n}\n"
  )
  assertClean(m, "a Double argument")
  assertEqualInt(eqFnKeysContaining(m, "__lyric_eq_Pair__").count, 1, "Pair[Int, Double] has an equality function")
  assertEqualInt(intrinsicEqCountAtRecord(m), 0, "the comparison at Pair is the function's call")
  assertEqualInt(
    intrinsicEqCountAtDouble(m),
    3,
    "the Double leaf is `a == b or (a != a and b != b)`: three IoEq at Double"
  )
}

test "a generic record with an argument that does not compare plainly keeps IoEq (D889)" {
  val m = monoOf(
    "package App\nrecord Pair[A, B] { a: A, b: B }\nref record Cell { var n: Int }\nrecord Box[T] { value: T }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc main(): Int {\n  val c = Cell(n = 1)\n  if same(Pair(a = 1, b = (1, 2.5)), Pair(a = 1, b = (1, 2.5))) and same(Box(value = c), Box(value = c)) { 1 } else { 0 }\n}\n"
  )
  assertClean(m, "arguments that do not compare plainly")
  assertEqualInt(eqFnKeysContaining(m, "__lyric_eq_Pair__").count, 0, "a tuple argument keeps IoEq at Pair")
  assertEqualInt(eqFnKeysContaining(m, "__lyric_eq_Box__").count, 0, "an identity record argument keeps IoEq at Box")
  assertEqualInt(intrinsicEqCountAtRecord(m), 2, "both comparisons stay IoEq at a record type")
}

func implMethodRows(m: in Mono): List[String] {
  val res: List[String] = newList()
  for r in m.r.implMethodInsts {
    res.add(keyOf(m, r.method) + "[" + r.key + "] -> " + keyOf(m, r.fn))
  }
  res
}

test "an impl method with type parameters of its own is instantiated for each call through the interface (D901)" {
  val m = monoOf(
    "package App\ninterface Mapper { func map[U](self: in Self, d: in U): U }\nrecord A { n: Int }\nrecord B { s: String }\nimpl Mapper for A { func map[U](self: in A, d: in U): U = d }\nimpl Mapper for B { func map[U](self: in B, d: in U): U = d }\nfunc run(m: in Mapper): Int = m.map(5)\nfunc main(): Int = run(A(n = 1))\n"
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  assertEqualInt(m.r.diags.count, 0, "no mono diagnostic")
  val rows = implMethodRows(m)
  assertEqualInt(rows.count, 2, "one row per implementor of the called method at Int: " + joinStrings(rows, "; "))
  for r in m.r.implMethodInsts {
    assertTrue(r.key == "Int", "the row's key is the canonical text of the type arguments: " + r.key)
    assertEqualInt(r.typeArgs.count, 1, "one type argument")
  }
  assertEqualInt(
    verifyMonoBundle(m.r).failures.count,
    0,
    "verifies: " + joinStrings(verifyMonoBundle(m.r).failures, "; ")
  )
}

test "an impl method with type parameters of its own is instantiated for each call through the interface given an explicit type argument (#9517, D903)" {
  val m = monoOf(
    "package App\ninterface Mapper { func map[U](self: in Self, d: in U): U }\nrecord A { n: Int }\nrecord B { s: String }\nimpl Mapper for A { func map[U](self: in A, d: in U): U = d }\nimpl Mapper for B { func map[U](self: in B, d: in U): U = d }\nfunc run(m: in Mapper): Int = m.map[Int](5)\nfunc main(): Int = run(A(n = 1))\n"
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  assertEqualInt(m.r.diags.count, 0, "no mono diagnostic")
  val rows = implMethodRows(m)
  assertEqualInt(rows.count, 2, "one row per implementor of the called method at Int: " + joinStrings(rows, "; "))
  for r in m.r.implMethodInsts {
    assertTrue(r.key == "Int", "the row's key is the canonical text of the type arguments: " + r.key)
    assertEqualInt(r.typeArgs.count, 1, "one type argument")
  }
  assertEqualInt(
    verifyMonoBundle(m.r).failures.count,
    0,
    "verifies: " + joinStrings(verifyMonoBundle(m.r).failures, "; ")
  )
}

test "a call met inside an instantiated impl method adds rows for its own arguments (D901)" {
  val m = monoOf(
    "package App\ninterface Mapper { func map[U](self: in Self, d: in U): U }\nrecord A { n: Int }\nrecord B { s: String }\nfunc other(): Mapper = B(s = \"b\")\nimpl Mapper for A { func map[U](self: in A, d: in U): U {\n  val _ = other().map(\"s\")\n  d\n} }\nimpl Mapper for B { func map[U](self: in B, d: in U): U = d }\nfunc run(m: in Mapper): Int = m.map(5)\nfunc main(): Int = run(A(n = 1))\n"
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  val rows = implMethodRows(m)
  assertEqualInt(rows.count, 4, "A and B at Int and at String: " + joinStrings(rows, "; "))
}

test "functions-only: a generic function is instantiated and a generic record application is kept (D947)" {
  val m = monoOfWith(
    "package App\nrecord Box[T] { v: T }\nfunc id[T](x: in T): T { x }\nfunc mk(): Box[Int] { Box(v = id(3)) }\nfunc get(b: in Box[Int]): Int { b.v }\n",
    true
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  assertEqualInt(m.r.diags.count, 0, "no mono diagnostic")
  assertEqualInt(verifyMonoBundle(m.r).failures.count, 0, "verifies")
  assertTrue(hasKey(m, "App::id[Int](_)"), "the generic function has its instance")
  assertTrue(not hasKey(m, "App::Box[Int]"), "the record is not instantiated")
  var kept = false
  for en in m.r.pkgs[0].pkg.symbols {
    if keyOf(m, en.sym) == "App::Box" {
      kept = true
      assertEqualInt(en.typeParamCount, 1, "still generic")
    }
  }
  assertTrue(kept, "the record entry stays in its package")
  match firstFnNamed(m.r.pkgs[0], m, "mk") {
    case Some(f) -> match f.ret {
      case TNamed(_, targs) -> assertEqualInt(targs.count, 1, "the result is the application Box[Int]")
      case _ -> assertTrue(false, "the result is a named type")
    }
    case None -> assertTrue(false, "mk stays in the package")
  }
}

test "functions-only: a member of a generic record stays one generic member (D947)" {
  val m = monoOfWith(
    "package App\nrecord Box[T] {\n  v: T\n  func get(self: in Box[T]): T { self.v }\n}\nfunc use(b: in Box[Int]): Int { b.get() }\n",
    true
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  assertEqualInt(m.r.diags.count, 0, "no mono diagnostic")
  assertEqualInt(m.r.instances.count, 0, "nothing is instantiated")
  var keptGeneric = 0
  for f in m.r.pkgs[0].pkg.funcs {
    if f.typeParams.count > 0 {
      keptGeneric = keptGeneric + 1
      assertEqualInt(f.ownerParamCount, 1, "its owner's parameter is kept")
    }
  }
  assertEqualInt(keptGeneric, 1, "the member is kept generic")
}

test "functions-only: a generic method of a non-generic impl or record stays one generic member (D1283)" {
  val m = monoOfWith(
    "package App\ninterface Mapper {\n  func apply[T](self: in Self, x: in T): T\n}\nrecord Id {\n  n: Int\n  func pick[T](self: in Id, x: in T): T { x }\n}\nimpl Mapper for Id {\n  func apply[T](self: in Id, x: in T): T { x }\n}\nfunc free[T](x: in T): T { x }\nfunc useIt(i: in Id): Int { i.pick(5) + free(1) }\n",
    true
  )
  assertEqualInt(m.diagnostics, 0, "the source checks")
  assertEqualInt(m.r.diags.count, 0, "no mono diagnostic")
  assertTrue(hasKey(m, "App::free[Int](_)"), "a generic function of the package is instantiated")
  var members = 0
  for f in m.r.pkgs[0].pkg.funcs {
    if f.typeParams.count > 0 {
      members = members + 1
    }
  }
  assertEqualInt(members, 2, "the record's method and the impl's member stay generic, the function does not")
  assertEqualInt(m.r.instances.count, 1, "only the function has an instance")
}

// D1001: an instance is placed in the package that declares its generic.
func placedCount(m: in Map[String, PlacedInstances], pkg: in String): Int {
  match mapGet(m, pkg) {
    case Some(p) -> p.funcs.count
    case None -> 0
  }
}

test "a generic of another package has its instance placed in that package (D1001)" {
  val interner = newDefPathInterner()
  val noIter: Map[String, ExternIterInfo] = newMap()
  val noResolvers: List[ExternIterResolver] = newList()
  val noPkgs: List[ImportedPackage] = newList()
  val libFile = renumberNodeIds(parse("package Lib\npub func ident[T](x: T): T = x\n").file).file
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
  val appFile = renumberNodeIds(parse("package App\nimport Lib\nfunc main(): Int = ident(1)\n").file).file
  val appCr = checkWithImportedPackagesForTargetIterShared(
    appFile,
    pkgs,
    true,
    SMSUnchecked,
    noIter,
    noResolvers,
    interner
  )
  val appPb = buildPackage(newTyConvCtx(appCr.symbols), appCr.symbols, appFile, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(libPb)
  bundle.add(appPb)
  val r = monoBundleFunctionsOnly(interner, bundle)
  assertEqualInt(r.instances.count, 1, "one instance, ident at Int")
  val placed = instancesByPackage(r)
  assertEqualInt(placedCount(placed, "Lib"), 1, "placed in Lib, which declares ident")
  assertEqualInt(placedCount(placed, "App"), 0, "none in App, which only calls it")
}

test "an instance of a generic of the same package is placed in it, and nothing is lost (D1001)" {
  val m = monoOfWith("package App\nfunc twice[T](x: T): T = x\nfunc main(): Int = twice(2)\n", true)
  val placed = instancesByPackage(m.r)
  assertEqualInt(placedCount(placed, "App"), 1, "the instance is in App")
  assertEqualInt(placedCount(placed, instancesPackageName()), 0, "nothing stays in the instances package")
  var total = 0
  for k in mapKeys(placed) {
    total = total + placedCount(placed, k)
  }
  assertEqualInt(total, instancesOf(m).pkg.funcs.count, "every instance function is placed once")
}

test "a member of a generic record that calls a free generic has an instance at the record's parameter under the JVM policy (D1360)" {
  val m = monoOfWith(
    "package App\nfunc ident[A](x: A): A = x\nrecord Box[T] {\n  v: T\n  func echo(self: in Box[T]): T = ident(self.v)\n}\nfunc main(): Int { 0 }\n",
    true
  )
  assertCleanWith(m, "a member calling a generic at the owner's parameter", true)
  var erased = 0
  var closed = 0
  for k in fnKeys(m) {
    if k.contains("ident[param(App::Box::echo(_),0)]") {
      erased = erased + 1
    } else if k.contains("ident[") {
      closed = closed + 1
    }
  }
  assertEqualInt(erased, 1, "one instance at the parameter: " + joinStrings(fnKeys(m), "; "))
  assertEqualInt(closed, 0, "no other instance")
}

func bodyOfMember(m: in Mono, key: in String): Option[Bool] {
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      if keyOf(m, f.sym).startsWith(key) {
        return Some(value = isSome(f.body))
      }
    }
  }
  None
}

test "a member of a generic record that renders its parameter stays one erased member with its body, with or without the layout policy" {
  val m = monoOfWith(
    "package App\nrecord Box[T] {\n  v: T\n  func label(self: in Box[T]): String = toString(self.v)\n  func plain(self: in Box[T]): T = self.v\n}\nfunc main(): String { Box(v = 'x').label() + toString(Box(v = 1).plain()) + Box(v = 2).label() }\n",
    true
  )
  assertCleanWith(m, "a member that renders its parameter", true)
  var members = 0
  for k in fnKeys(m) {
    if k.contains("App::Box::label[") or k.contains("App::Box::plain[") {
      members = members + 1
    }
  }
  assertEqualInt(members, 0, "no per-argument instance of a member: " + joinStrings(fnKeys(m), "; "))
  match bodyOfMember(m, "App::Box::label(") {
    case Some(has) -> assertTrue(has, "the erased label keeps its body")
    case None -> assertTrue(false, "the erased label is still declared")
  }
  match bodyOfMember(m, "App::Box::plain(") {
    case Some(has) -> assertTrue(has, "the erased plain keeps its body")
    case None -> assertTrue(false, "the erased plain is still declared")
  }
}

func ownParamDiag(n: in Int, rule: in String): VerifyDiag {
  VerifyDiag(node = NodeId(id = 0), fnSym = SymbolId(id = n), rule = rule, message = "")
}

test "an instance at the owner's parameter is recognised whichever argument holds it, and only for closed-type (D1389)" {
  val names: Map[Int, String] = newMap()
  names.add(1, "ident[param(App::Box::echo(_),0)]")
  names.add(2, "newMap[String,param(App::Sinks::mapAdd(_),0)]")
  names.add(3, "ident[Int]")
  assertTrue(isOwnParamInstanceDiag(names, ownParamDiag(1, "closed-type")), "the first argument")
  assertTrue(isOwnParamInstanceDiag(names, ownParamDiag(2, "closed-type")), "a later argument")
  assertTrue(
    not isOwnParamInstanceDiag(names, ownParamDiag(3, "closed-type")),
    "a closed instance still fails closed-type"
  )
  assertTrue(not isOwnParamInstanceDiag(names, ownParamDiag(2, "call-arg-type")), "other rules still fire")
}

test "a module value's initialiser is monomorphised with the package (D1035)" {
  val m = monoOf("package App\nfunc ident[T](x: T): T = x\nval ANSWER: Int = ident(42)\nfunc main(): Int { ANSWER }\n")
  assertClean(m, "a module value that calls a generic")
  var vals = 0
  for pb in m.r.pkgs {
    vals = vals + pb.pkg.vals.count
  }
  assertEqualInt(vals, 1, "the value is kept")
  var instances = 0
  for k in fnKeys(m) {
    if k.contains("ident[Int]") {
      instances = instances + 1
    }
  }
  assertEqualInt(instances, 1, "the generic the initialiser calls has its instance: " + joinStrings(fnKeys(m), "; "))
}

test "an async generic function and a generic at an array type each get an instance with a body (D1035)" {
  val m = monoOf(
    "package App\nasync func later(v: Int): Int { v }\nfunc firstOf[T](a: T, b: T, v: Int): T { a }\nasync func firstGenericAwait[T](x: T, y: T): T {\n  firstOf(x, y, await later(1))\n}\nfunc ident[T](x: T): T = x\nasync func run(): Int {\n  val a: array[4, Int] = [1, 2, 3, 4]\n  val b = ident(a)\n  val r = await firstGenericAwait(3, 4)\n  r + b[0]\n}\nfunc main(): Int { 0 }\n"
  )
  assertClean(m, "async generic and array instances")
  var asyncInst = 0
  var arrInst = 0
  for k in fnKeys(m) {
    if k.contains("firstGenericAwait[Int]") and k.endsWith("/0") {
      asyncInst = asyncInst + 1
    }
    if k.contains("ident[array") and k.endsWith("/0") {
      arrInst = arrInst + 1
    }
  }
  assertEqualInt(asyncInst, 1, "one instance of the async generic: " + joinStrings(fnKeys(m), "; "))
  assertEqualInt(arrInst, 1, "one instance of ident at the array type: " + joinStrings(fnKeys(m), "; "))
}

func sharedCheck(
  src: in String, pkgs: in List[ImportedPackage], interner: in DefPathInterner
): (SourceFile, CheckResult) {
  val noIter: Map[String, ExternIterInfo] = newMap()
  val noResolvers: List[ExternIterResolver] = newList()
  val file = renumberNodeIds(parse(src).file).file
  val cr = checkWithImportedPackagesForTargetIterShared(file, pkgs, true, SMSUnchecked, noIter, noResolvers, interner);
  (file, cr)
}

test "two packages that declare a record and a function of the same names keep both functions (D1036)" {
  val interner = newDefPathInterner()
  val none: List[ImportedPackage] = newList()
  val srcA = "package Pa\ninterface AIfc {\n  func value(): Int\n}\npub record Widget { n: Int }\nimpl AIfc for Widget {\n  func value(): Int { self.n + 1 }\n}\npub func run(): Int { Widget(n = 10).value() }\n"
  val srcB = "package Pb\ninterface BIfc {\n  func value(): Int\n}\npub record Widget { n: Int }\nimpl BIfc for Widget {\n  func value(): Int { self.n + 2 }\n}\npub func run(): Int { Widget(n = 10).value() }\n"
  val (fa, ca) = sharedCheck(srcA, none, interner)
  val aPkg = ImportedPackage(name = "Pa", items = fa.items, imports = newList(), wholeImports = newList())
  val seenByB: List[ImportedPackage] = newList()
  seenByB.add(aPkg)
  val (fb, cb) = sharedCheck(srcB, seenByB, interner)
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(aPkg)
  pkgs.add(ImportedPackage(name = "Pb", items = fb.items, imports = newList(), wholeImports = newList()))
  val (fm, cm) = sharedCheck(
    "package App\nimport Pa\nimport Pb\nfunc main(): Int { Pa.run() + Pb.run() }\n",
    pkgs,
    interner
  )
  val bundle: List[PackageBuild] = newList()
  bundle.add(buildPackage(newTyConvCtx(ca.symbols), ca.symbols, fa, "Pa"))
  bundle.add(buildPackage(newTyConvCtx(cb.symbols), cb.symbols, fb, "Pb"))
  bundle.add(buildPackage(newTyConvCtx(cm.symbols), cm.symbols, fm, "App"))
  val r = monoBundle(interner, bundle)
  var keys = ""
  var runs = 0
  for pb in r.pkgs {
    for f in pb.pkg.funcs {
      match mapGet(pb.names, f.sym.id) {
        case Some(k) -> {
          keys = keys + k + "; "
          if k.endsWith("::run()") {
            runs = runs + 1
          }
        }
        case None -> ()
      }
    }
  }
  assertEqualInt(runs, 2, "both run functions are in the output: " + keys)
  for pb in r.pkgs {
    if pb.pkg.name == "Pa" or pb.pkg.name == "Pb" {
      for f in pb.pkg.funcs {
        match mapGet(pb.names, f.sym.id) {
          case Some(k) -> assertTrue(
            k.startsWith(pb.pkg.name + "::"),
            "a function of " + pb.pkg.name + " carries a symbol of that package: " + k
          )
          case None -> ()
        }
      }
    }
  }
}

val genericShowSrc: String = "package App\nrecord P {\n  x: Int\n}\nfunc renderP(x: in P, d: in Int): String { \"P\" }\nfunc showIt[T](v: in T): String {\n  toString(v)\n}\nfunc main(): Int {\n  val a = showIt(P(x = 1))\n  val b = showIt(5)\n  val c = showIt(\"s\")\n  0\n}\n"

func renderSymOf(pbs: in List[PackageBuild], name: in String): Option[SymbolId] {
  for pb in pbs {
    for f in pb.pkg.funcs {
      match mapGet(pb.names, f.sym.id) {
        case Some(k) -> if k.contains("::" + name + "(") { return Some(value = f.sym) }
        case None -> ()
      }
    }
  }
  None
}

test "toString of a parameter-typed value at a record is a request, and the scalar and String instances are not (D1093)" {
  val m = monoOf(genericShowSrc)
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.r.showRequests.count, 1, "one structured type is asked for")
  assertEqualInt(countBuiltinNamed(m, "toString"), 3, "no renderer is known, so each instance keeps the built-in")
  assertTrue(m.r.showRequests[0].key.contains("P"), "the request names the record: " + m.r.showRequests[0].key)
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "toString of a parameter-typed value at a record calls the renderer the pipeline wrote (D1093)" {
  val first = monoOf(genericShowSrc)
  val file = renumberNodeIds(parse(genericShowSrc).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  val renderer = match renderSymOf(bundle, "renderP") { case Some(s) -> s; case None -> panic("renderP is built") }
  val fns: Map[String, SymbolId] = newMap()
  fns.add(first.r.showRequests[0].key, renderer)
  val m = Mono(
    r = monoBundleShown(cr.symbols.interner, bundle, fns),
    built = pb.built,
    total = pb.total,
    diagnostics = cr.diagnostics.count,
    interner = cr.symbols.interner
  )
  assertEqualInt(countBuiltinNamed(m, "toString"), 2, "only the scalar and String instances keep the built-in")
  assertEqualInt(directCallsEnding(m, keyOf(m, renderer)).count, 1, "the record instance calls its renderer")
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
  assertTrue(holdsGenericToString(bundle), "the bundle has a generic toString of a parameter-typed value")
}

func countArrayCopies(m: in Mono): Int {
  val n: List[Int] = newList()
  n.add(0)
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteArrayCopy(n, e) },
    preStmt = { st: TStmt -> None }
  )
  for pb in m.r.pkgs {
    for f in pb.pkg.funcs {
      match f.body {
        case Some(b) -> {
          walkExpr(w, b)
        }
        case None -> ()
      }
    }
  }
  n[0]
}

func noteArrayCopy(n: in List[Int], e: in TExpr): TExpr {
  match e.kind {
    case XArrayCopy(_) -> {
      n[0] = n[0] + 1
    }
    case _ -> ()
  }
  e
}

val genericArrayStoreSrc: String = "package App\nrecord Cell[T] {\n  v: T\n}\nfunc put[T](o: out T, v: in T) {\n  o = v\n}\nfunc first[T](c: in Cell[T]): T {\n  c.v\n}\nfunc pick[T](c: in Bool, a: in T, b: in T): T {\n  if c { a } else { b }\n}\nfunc main(): Int {\n  val src: array[3, Int] = [1, 2, 3]\n  var dst: array[3, Int]\n  put(dst, src)\n  var n = 0\n  put(n, 5)\n  val cell = Cell(v = src)\n  val got = first(cell)\n  val other: array[3, Int] = [4, 5, 6]\n  val chosen = pick(true, src, other)\n  n + got[0] + chosen[0]\n}\n"

test "a value of a parameter type stored at an array instance is copied, and a scalar instance is not (D1152)" {
  val m = monoOf(genericArrayStoreSrc)
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.diagnostics, 0, "the program checks")
  // main's `Cell(v = src)` is the checker's own copy site.  put at array[3, Int] stores a read of `v`, first at array[3, Int]
  // returns a read of a field, and pick at array[3, Int] returns a read in each branch of its `if`; put at Int adds none.
  assertEqualInt(
    countArrayCopies(m),
    5,
    "the checker's site, the store, the returned field and one for each branch of the if"
  )
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

val genericArrayAggregateSrc: String = "package App\nfunc pair[T](a: in T, b: in T): (T, T) {\n  (a, b)\n}\nfunc both[T](a: in T, b: in T): slice[T] {\n  [a, b]\n}\nfunc main(): Int {\n  val x: array[2, Int] = [1, 2]\n  val y: array[2, Int] = [3, 4]\n  val p = pair(x, y)\n  val l = both(x, y)\n  l.length\n}\n"

test "a tuple or list literal built from values of a parameter type that is an array copies each element (D1157)" {
  val m = monoOf(genericArrayAggregateSrc)
  assertEqualInt(m.built, m.total, "every body builds")
  assertEqualInt(m.diagnostics, 0, "the program checks")
  // pair and both at array[2, Int] copy both of their elements; main has the checker's own sites for its `val`s of arrays.
  assertTrue(
    countArrayCopies(m) >= 4,
    "at least one copy per aggregate element at the array instances: " + toString(countArrayCopies(m))
  )
  val v = verifyMonoBundle(m.r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

record LibApp {
  pbs: List[PackageBuild]
  interner: DefPathInterner
  libCr: CheckResult
}

func libAndApp(appSrc: in String): LibApp {
  libAndAppOf("package Lib\npub func ident[T](x: T): T = x\npub func twice[T](x: T): (T, T) = (ident(x), x)\n", appSrc)
}

func libAndAppOf(libSrc: in String, appSrc: in String): LibApp {
  val interner = newDefPathInterner()
  val noIter: Map[String, ExternIterInfo] = newMap()
  val noResolvers: List[ExternIterResolver] = newList()
  val noPkgs: List[ImportedPackage] = newList()
  val libFile = renumberNodeIds(synthesizeInvariantCheckers(parse(libSrc).file)).file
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
  val appPb = buildPackage(newTyConvCtx(appCr.symbols), appCr.symbols, appFile, "App")
  val pbs: List[PackageBuild] = newList()
  pbs.add(libPb)
  pbs.add(appPb)
  LibApp(pbs = pbs, interner = interner, libCr = libCr)
}

func providerFrom(lib: in PackageBuild): (SymbolId, String) -> Option[CarriedBody] {
  { sym: SymbolId, consumer: String ->
    val none: Option[CarriedBody] = None
    var found: Option[CarriedBody] = none
    for f in lib.pkg.funcs {
      if symbolIdEq(f.sym, sym) {
        found = Some(value = CarriedBody(fn = f, entries = lib.pkg.symbols))
      }
    }
    found
  }
}

test "a generic of a package the bundle does not hold is specialised from its carried body (docs/70 section 9.4)" {
  val both = libAndApp("package App\nimport Lib\nfunc main(): Int = ident(1)\n")
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val interner = both.interner
  // Without a provider the call stays generic and is counted.
  val plain = monoBundle(interner, appOnly)
  assertEqualInt(plain.instances.count, 0, "no instance without the declaration")
  assertTrue(plain.unresolved.containsKey("generic callee without a declaration"), "the call is counted unresolved")
  // With one that answers from the dependency's own build, the instance is made, and its body is the carried one.
  val r = monoBundleCarried(interner, appOnly, false, newMap(), providerFrom(both.pbs[0]))
  assertEqualInt(r.instances.count, 1, "ident at Int")
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, "the output verifies")
}

test "a carried generic that calls another carried generic instantiates both, and the instances live in the consumer (D1211)" {
  val both = libAndApp("package App\nimport Lib\nfunc main(): Int {\n  val p = twice(2)\n  1\n}\n")
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, true, newMap(), providerFrom(both.pbs[0]))
  assertEqualInt(r.instances.count, 2, "twice at Int and, inside it, ident at Int")
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  assertEqualInt(verifyMonoBundle(r).failures.count, 0, "the output verifies")
  val placed = instancesByPackage(r)
  assertEqualInt(
    placedCount(placed, "App"),
    2,
    "the instance of the generic main calls and the one it reaches are in App, the consumer (D1349)"
  )
  assertEqualInt(placedCount(placed, "Lib"), 0, "nothing is homed in Lib, which the build does not emit")
}

test "a provider is asked once for a generic it has no body for" {
  val both = libAndApp("package App\nimport Lib\nfunc a(): Int = ident(1)\nfunc b(): Int = ident(2)\n")
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val asked: List[Int] = newList()
  val provide = { sym: SymbolId, consumer: String -> asked.add(sym.id); val none: Option[CarriedBody] = None; none }
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), provide)
  assertEqualInt(r.instances.count, 0, "no instance")
  assertEqualInt(asked.count, 1, "asked once for ident")
}

test "a member of a generic record of a restored package is specialised from its carried body, the record from its entries (D1232)" {
  val both = libAndAppOf(
    "package Lib\npub record Box[T] {\n  v: T\n  func get(self: in Box[T]): T { self.v }\n}\n",
    "package App\nimport Lib\nfunc fetch(b: in Box[Int]): Int { b.get() }\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val plain = monoBundle(both.interner, appOnly)
  assertTrue(plain.unresolved.count > 0, "without a provider the call stays generic")
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), providerFrom(both.pbs[0]))
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  var member = false
  for i in r.instances {
    if (match defPathKeyOf(both.interner, i.inst) { case Some(k) -> k; case None -> "?" }).startsWith("Lib::Box::get[Int]") {
      member = true
    }
  }
  assertTrue(member, "the method instance")
  assertEqualInt(verifyMonoBundle(r).failures.count, 0, "the output verifies")
}

func carriedFromInterface(both: in LibApp): (SymbolId, String) -> Option[CarriedBody] {
  val dep = newDepDefaults()
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIfaceOutcome(both.libCr, newList(), targets) {
    case IOBuilt(b) -> registerInterface(dep, "Lib", b.bytes)
    case IOUnrecordable(rs) -> assertTrue(
      false,
      "the library's interface builds: " + (if rs.count > 0 { rs[0] } else { "?" })
    )
    case _ -> assertTrue(false, "the library's interface builds")
  }
  val cache = newIfaceCache()
  val interner = both.interner
  { sym: SymbolId, consumer: String ->
    val none: Option[CarriedBody] = None
    match defPathKeyOf(interner, sym) {
      case Some(k) -> readCarriedBody(dep, cache, k, interner)
      case None -> none
    }
  }
}

func memberInstanceCount(both: in LibApp, r: in MonoResult, prefix: in String): Int {
  var n = 0
  for i in r.instances {
    match defPathKeyOf(both.interner, i.inst) {
      case Some(k) -> if k.startsWith(prefix) { n = n + 1 }
      case None -> ()
    }
  }
  n
}

test "a member of a generic record is specialised from the body its package's interface carries, with the record from the entries (D1232)" {
  val both = libAndAppOf(
    "package Lib\npub record Box[T] {\n  v: T\n  func get(self: in Box[T]): T { self.v }\n}\n",
    "package App\nimport Lib\nfunc fetch(b: in Box[Int]): Int { b.get() }\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedFromInterface(both))
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  assertEqualInt(memberInstanceCount(both, r, "Lib::Box::get[Int]"), 1, "the method instance")
  assertEqualInt(verifyMonoBundle(r).failures.count, 0, "the output verifies")
}

test "a member of a generic record with parameters of its own is specialised from the interface (D1232)" {
  val both = libAndAppOf(
    "package Lib\npub record Pair[A] {\n  a: A\n  func pairWith[B](self: in Pair[A], b: in B): (A, B) { (self.a, b) }\n}\n",
    "package App\nimport Lib\nfunc g(p: in Pair[Int]): (Int, String) { p.pairWith(\"x\") }\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedFromInterface(both))
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  assertEqualInt(
    memberInstanceCount(both, r, "Lib::Pair::pairWith[Int,String]"),
    1,
    "the member with its own parameter"
  )
  assertEqualInt(verifyMonoBundle(r).failures.count, 0, "the output verifies")
}

test "a member of a generic impl of a restored package is specialised from the interface's carried body (D1232)" {
  val both = libAndAppOf(
    "package Lib\npub record Box[T] {\n  value: T\n  n: Int\n}\npub interface Shows {\n  func first(self: in Self): Int\n}\nimpl[T] Shows for Box[T] {\n  func first(self: in Box[T]): Int { self.n * 2 }\n}\n",
    "package App\nimport Lib\nfunc f(b: in Box[String]): Int { b.first() }\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedFromInterface(both))
  var insts = ""
  for i in r.instances {
    insts = insts + (match defPathKeyOf(both.interner, i.inst) { case Some(k) -> k; case None -> "?" }) + ";"
  }
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved: " + insts)
  assertTrue(r.instances.count > 0, "an instance of the impl member: " + insts)
  assertEqualInt(verifyMonoBundle(r).failures.count, 0, "the output verifies")
}

test "a carried body that calls a hidden generic helper is specialised with the helper, from the interface" {
  val both = libAndAppOf(
    "package Lib\n\nfunc inner[S](x: in S, f: in (S) -> Int): Int {\n  f(x)\n}\n\npub func outer[S](x: in S, f: in (S) -> Int): Int {\n  inner(x, f)\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  outer(5, { n: Int -> n - 5 })\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedFromInterface(both))
  var insts = ""
  for i in r.instances {
    insts = insts + (match defPathKeyOf(both.interner, i.inst) { case Some(k) -> k; case None -> "?" }) + ";"
  }
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved: " + insts)
  assertEqualInt(memberInstanceCount(both, r, "Lib::outer[Int]"), 1, "outer: " + insts)
  assertEqualInt(memberInstanceCount(both, r, "Lib::inner[Int]"), 1, "the hidden generic helper: " + insts)
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "the generic helper a carried instance reaches is placed in the consumer, not in its declaring package (D1349)" {
  val both = libAndAppOf(
    "package Lib\n\nfunc inner[S](x: in S, f: in (S) -> Int): Int {\n  f(x)\n}\n\npub func outer[S](x: in S, f: in (S) -> Int): Int {\n  inner(x, f)\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  outer(5, { n: Int -> n - 5 })\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedFromInterface(both))
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  val placed = instancesByPackage(r)
  assertEqualInt(
    placedCount(placed, "App"),
    2,
    "outer[Int] and the helper inner[Int] it reaches are both in App, the consumer"
  )
  assertEqualInt(placedCount(placed, "Lib"), 0, "nothing is homed in Lib, which the build does not emit")
}

func carriedViaPipeline(
  both: in LibApp, contracts: in Bool, release: in Bool
): (SymbolId, String) -> Option[CarriedBody] {
  val dep = newDepDefaults()
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIfaceOutcome(both.libCr, newList(), targets) {
    case IOBuilt(b) -> registerInterface(dep, "Lib", b.bytes)
    case _ -> assertTrue(false, "the library's interface builds")
  }
  val heldBack: List[HeldBack] = newList()
  pipeCarriedProvider(dep, both.interner, heldBack, contracts, release)
}

func countAssertCalls(f: in TFnDecl): Int {
  val n: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr ->
      match e.kind {
        case XCall(Intrinsic(IoBuiltin(name)), _) -> if name == "assert" { n.add(1) }
        case _ -> ()
      }
      e
    },
    preStmt = { st: TStmt -> None }
  )
  match f.body {
    case Some(b) -> {
      val _ = walkExpr(w, b)
    }
    case None -> ()
  }
  n.count
}

func instanceBody(both: in LibApp, r: in MonoResult, prefix: in String): Option[TFnDecl] {
  for pb in r.pkgs {
    for f in pb.pkg.funcs {
      match defPathKeyOf(both.interner, f.sym) {
        case Some(k) -> if k.startsWith(prefix) { return Some(value = f) }
        case None -> ()
      }
    }
  }
  None
}

test "an instance of a restored generic asserts the clauses its interface carries, quantifiers included (D1237)" {
  val both = libAndAppOf(
    "package Lib\n\npub func pick[T](a: in T, n: in Int): T\n  requires: n > 0 and forall (i: Int) where i > 0 and i < n { i < n }\n  ensures: n > 0\n{\n  a\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  pick(5, 3)\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedViaPipeline(both, true, false))
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  match instanceBody(both, r, "Lib::pick[Int]") {
    case Some(f) -> {
      assertEqualInt(countAssertCalls(f), 2, "the `requires:` and the `ensures:` are asserts in the instance")
    }
    case None -> assertTrue(false, "the instance of pick")
  }
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "a release build keeps the public requires of a carried generic and drops its ensures, and contracts off drop both (D1237)" {
  val both = libAndAppOf(
    "package Lib\n\npub func pick[T](a: in T, n: in Int): T\n  requires: n > 0\n  ensures: n > 0\n{\n  a\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  pick(5, 3)\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val off = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedViaPipeline(both, false, false))
  match instanceBody(both, off, "Lib::pick[Int]") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 0, "contracts off: no asserts")
    case None -> assertTrue(false, "the instance of pick")
  }
  val release = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedViaPipeline(both, true, true))
  match instanceBody(both, release, "Lib::pick[Int]") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 1, "release: the pub requires stays, the ensures goes")
    case None -> assertTrue(false, "the instance of pick")
  }
}

func carriedByConsumer(both: in LibApp, byConsumer: in Map[String, Bool]): (SymbolId, String) -> Option[CarriedBody] {
  val dep = newDepDefaults()
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIfaceOutcome(both.libCr, newList(), targets) {
    case IOBuilt(b) -> registerInterface(dep, "Lib", b.bytes)
    case _ -> assertTrue(false, "the library's interface builds")
  }
  val heldBack: List[HeldBack] = newList()
  pipeCarriedProvider(dep, both.interner, heldBack, true, false, byConsumer)
}

test "a carried instance follows the contract policy of the package that asked for it (D1290)" {
  val both = libAndAppOf(
    "package Lib\n\npub func pick[T](a: in T, n: in Int): T\n  requires: n > 0\n  ensures: n > 0\n{\n  a\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  pick(5, 3)\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val elided: Map[String, Bool] = newMap()
  elided.add("App", true)
  val inRelease = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedByConsumer(both, elided))
  match instanceBody(both, inRelease, "Lib::pick[Int]") {
    case Some(f) -> assertEqualInt(
      countAssertCalls(f),
      1,
      "a release-elided consumer: the pub requires stays, the ensures goes"
    )
    case None -> assertTrue(false, "the instance of pick")
  }
  val other: Map[String, Bool] = newMap()
  other.add("Elsewhere", true)
  val inDebug = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedByConsumer(both, other))
  match instanceBody(both, inDebug, "Lib::pick[Int]") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 2, "another package's policy does not apply: both clauses stay")
    case None -> assertTrue(false, "the instance of pick")
  }
}

test "a carried body that calls a hidden non-generic function leaves the verifier its declaration (D1237)" {
  val both = libAndAppOf(
    "package Lib\n\nfunc hiddenAdd(n: in Int): Int {\n  n + 100\n}\n\npub func viaHidden[T](x: in T): Int {\n  hiddenAdd(1)\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  viaHidden(\"a\")\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedFromInterface(both))
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

func carriedWithBoundary(both: in LibApp, heldBack: in List[HeldBack]): (SymbolId, String) -> Option[CarriedBody] {
  val dep = newDepDefaults()
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIfaceOutcome(both.libCr, newList(), targets) {
    case IOBuilt(b) -> registerInterface(dep, "Lib", b.bytes)
    case _ -> assertTrue(false, "the library's interface builds")
  }
  pipeCarriedProvider(dep, both.interner, heldBack, true, false)
}

test "a carried public generic whose parameter is an invariant type gets the type's checker for its result, written in the consumer (D1238)" {
  val both = libAndAppOf(
    "package Lib\n\npub record Acct {\n  balance: Int\n  invariant: balance >= 0\n}\n\npub func make[T](tag: in T): Acct {\n  Acct(balance = 5)\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  make(1).balance\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val heldBack: List[HeldBack] = newList()
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedWithBoundary(both, heldBack))
  assertEqualInt(heldBack.count, 0, "not held back")
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  match instanceBody(both, r, "Lib::make[Int]") {
    case Some(f) -> assertTrue(
      countCallsOf(both, f, "__lyric_checked_Acct") > 0,
      "the instance checks its result with the checker"
    )
    case None -> assertTrue(false, "the instance of make")
  }
  match instanceBody(both, r, "Lib::__lyric_checked_Acct") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 1, "the checker asserts the clause")
    case None -> assertTrue(false, "the checker is a function of the output")
  }
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
  var checkerPlaced = false
  val placed = instancesByPackage(r)
  for home in mapKeys(placed) {
    match mapGet(placed, home) {
      case Some(pl) -> {
        for f in pl.funcs {
          match defPathKeyOf(both.interner, f.sym) {
            case Some(k) -> if k.startsWith("Lib::__lyric_checked_Acct") { checkerPlaced = true }
            case None -> ()
          }
        }
      }
      case None -> ()
    }
  }
  assertTrue(checkerPlaced, "instancesByPackage places the checker")
}

test "a checker needed by a generic reached from another generic's instance is emitted too (D1238)" {
  val both = libAndAppOf(
    "package Lib\n\npub record Acct {\n  balance: Int\n  invariant: balance >= 0\n}\n\npub func make[T](tag: in T): Acct {\n  Acct(balance = 5)\n}\n\npub func outer[T](tag: in T): Int {\n  make(tag).balance\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  outer(1)\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val heldBack: List[HeldBack] = newList()
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedWithBoundary(both, heldBack))
  assertEqualInt(heldBack.count, 0, "not held back")
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  match instanceBody(both, r, "Lib::make[Int]") {
    case Some(f) -> assertTrue(
      countCallsOf(both, f, "__lyric_checked_Acct") > 0,
      "the inner instance checks its result"
    )
    case None -> assertTrue(false, "the instance of make")
  }
  match instanceBody(both, r, "Lib::__lyric_checked_Acct") {
    case Some(_) -> ()
    case None -> assertTrue(false, "the checker is a function of the output")
  }
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "a carried public generic over a generic invariant type checks it through a generic checker the consumer specialises (D1239)" {
  val both = libAndAppOf(
    "package Lib\n\npub record Box[U] {\n  v: U\n  n: Int\n  invariant: n >= 0\n}\n\npub func make[T](v: in T, n: in Int): Box[T] {\n  Box(v = v, n = n)\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  make(1, 5).n\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val heldBack: List[HeldBack] = newList()
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedWithBoundary(both, heldBack))
  assertEqualInt(heldBack.count, 0, "not held back")
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  match instanceBody(both, r, "Lib::make[Int]") {
    case Some(f) -> assertTrue(
      countCallsOf(both, f, "__lyric_checked_Box") > 0,
      "the instance checks its result with the checker"
    )
    case None -> assertTrue(false, "the instance of make")
  }
  match instanceBody(both, r, "Lib::__lyric_checked_Box[Int]") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 1, "the checker's instance asserts the clause")
    case None -> assertTrue(false, "the checker is specialised at Int")
  }
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "each instantiation of a two-parameter invariant type gets its own specialisation of the generic checker (D1239)" {
  val both = libAndAppOf(
    "package Lib\n\npub record Pair[A, B] {\n  a: A\n  b: B\n  n: Int\n  invariant: n >= 0\n}\n\npub func make[X, Y](a: in X, b: in Y, n: in Int): Pair[X, Y] {\n  Pair(a = a, b = b, n = n)\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  val p = make(1, \"s\", 2)\n  val q = make(\"t\", 3, 4)\n  p.n + q.n\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val heldBack: List[HeldBack] = newList()
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedWithBoundary(both, heldBack))
  assertEqualInt(heldBack.count, 0, "not held back")
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  match instanceBody(both, r, "Lib::__lyric_checked_Pair[Int,String]") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 1, "the checker at (Int, String) asserts the clause")
    case None -> assertTrue(false, "the checker is specialised at (Int, String)")
  }
  match instanceBody(both, r, "Lib::__lyric_checked_Pair[String,Int]") {
    case Some(f) -> assertEqualInt(countAssertCalls(f), 1, "the checker at (String, Int) asserts the clause")
    case None -> assertTrue(false, "the checker is specialised at (String, Int)")
  }
  val v = verifyMonoBundle(r)
  assertEqualInt(v.failures.count, 0, if v.failures.count > 0 { v.failures[0] } else { "verifies" })
}

test "a carried generic over a generic union, an enum and a distinct type is not held back: the interface records they declare no invariants (D1256)" {
  val both = libAndAppOf(
    "package Lib\n\npub union Box[T] {\n  case Full(value: T)\n  case Empty\n}\n\npub enum Colour {\n  case Red\n  case Blue\n}\n\npub type Cents = Int\n\npub func red(): Colour {\n  Red\n}\n\npub func cents(): Cents {\n  Cents(5)\n}\n\npub func makeFull[T](v: in T): Box[T] {\n  Full(value = v)\n}\n\npub func tint[T](b: in Box[T], c: in Colour, n: in Cents): Box[T] {\n  b\n}\n",
    "package App\nimport Lib\nfunc main(): Int {\n  val b = tint(makeFull(1), red(), cents())\n  0\n}\n"
  )
  val appOnly: List[PackageBuild] = newList()
  appOnly.add(both.pbs[1])
  val heldBack: List[HeldBack] = newList()
  val r = monoBundleCarried(both.interner, appOnly, false, newMap(), carriedWithBoundary(both, heldBack))
  assertEqualInt(heldBack.count, 0, if heldBack.count > 0 { heldBack[0].why } else { "not held back" })
  assertEqualInt(r.unresolved.count, 0, "nothing unresolved")
  match instanceBody(both, r, "Lib::tint[Int]") {
    case Some(_) -> ()
    case None -> assertTrue(false, "the instance of tint: " + joinStrings(fnKeysOf(both, r), "; "))
  }
}

func fnKeysOf(both: in LibApp, r: in MonoResult): List[String] {
  val res: List[String] = newList()
  for pb in r.pkgs {
    for f in pb.pkg.funcs {
      match defPathKeyOf(both.interner, f.sym) {
        case Some(k) -> res.add(k)
        case None -> ()
      }
    }
  }
  res
}

func countCopiesIn(pb: in PackageBuild): Int {
  var n = 0
  for f in pb.pkg.funcs {
    match f.body {
      case Some(b) -> {
        val w = Walker(
          pre = { e: TExpr -> None },
          post = { e: TExpr -> match e.kind { case XArrayCopy(_) -> { n = n + 1 }; case _ -> () }; e },
          preStmt = { st: TStmt -> None }
        )
        val _ = walkExpr(w, b)
      }
      case None -> ()
    }
  }
  n
}

test "buffer copies survive monomorphisation, in a plain function and in an instance of a generic (D1246)" {
  val m = monoOf(
    "package App\nimport Std.Buffer\nfunc f(p: in buffer[Int]): Int {\n  var a = p\n  var b = a\n  b[0] = 9\n  a[0]\n}\nfunc g[T](p: in buffer[T]): T {\n  var a = p\n  var b = a\n  a[0]\n}\nfunc h(q: in buffer[Int]): Int {\n  g(q)\n}\n"
  )
  assertEqualInt(m.diagnostics, 0, "checks clean")
  var total = 0
  for pb in m.r.pkgs {
    total = total + countCopiesIn(pb)
  }
  assertTrue(total >= 4, "f has two copies and the instance of g has two: " + toString(total))
}

func countCallsOf(both: in LibApp, f: in TFnDecl, namePrefix: in String): Int {
  val n: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr ->
      match e.kind {
        case XCall(Direct(sym, _), _) -> match defPathKeyOf(both.interner, sym) {
          case Some(k) -> if k.contains(namePrefix) { n.add(1) }
          case None -> ()
        }
        case _ -> ()
      }
      e
    },
    preStmt = { st: TStmt -> None }
  )
  match f.body {
    case Some(b) -> {
      val _ = walkExpr(w, b)
    }
    case None -> ()
  }
  n.count
}

func ownParamMono(src: in String): Mono {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  Mono(
    r = monoBundleFunctionsOnlyOwnParams(cr.symbols.interner, bundle, newMap(), None),
    built = pb.built,
    total = pb.total,
    diagnostics = cr.diagnostics.count,
    interner = cr.symbols.interner
  )
}

test "a member with type parameters of its own gets an instance at closed arguments only under the MSIL policy (D1320)" {
  val src = "package App\nref record Box[T] {\n  var v: T\n  func mapTo[U](self: in Box[T], f: (T) -> U): Box[U] {\n    Box(v = f(self.v))\n  }\n  func same(self: in Box[T], other: in Box[T]): Bool {\n    self.v == other.v\n  }\n}\nfunc main(): Int {\n  val b = Box(v = 4)\n  val c = b.mapTo({ x: Int -> toString(x) })\n  if b.same(Box(v = 4)) { 1 } else { 0 }\n}\n"
  val own = ownParamMono(src)
  var ownInst = 0
  for k in fnKeys(own) {
    if k.contains("mapTo[") and k.contains("Int") and k.contains("String") and k.endsWith("/0") {
      ownInst = ownInst + 1
    }
  }
  assertEqualInt(ownInst, 1, "one instance of mapTo at Int and String: " + joinStrings(fnKeys(own), "; "))
  val plain = monoOfWith(src, true)
  var plainInst = 0
  for k in fnKeys(plain) {
    if k.contains("mapTo[") {
      plainInst = plainInst + 1
    }
  }
  assertEqualInt(plainInst, 0, "the JVM policy keeps the member erased: " + joinStrings(fnKeys(plain), "; "))
}

test "a functions-only build writes the members of a value-generic protected type once per class (D1690)" {
  val src = "package App\nfunc first[N: Nat](a: in array[N, Int]): Int {\n  a[N - 1]\n}\nprotected type Ring[N: Nat] {\n  var buf: array[N, Int]\n  func last(): Int = first(self.buf) + N\n}\nfunc main(): Int {\n  val r: Ring[3] = Ring()\n  r.last()\n}\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  val classes: List[ValueClass] = newList()
  match valueClassOfName("App", "Ring__V3") {
    case Some(c) -> classes.add(c)
    case None -> panic("Ring__V3 is a per-length class")
  }
  val r = monoBundleFunctionsOnlyLayout(cr.symbols.interner, bundle, newMap(), None, true, true, newList(), classes)
  val m = Mono(
    r = r,
    built = pb.built,
    total = pb.total,
    diagnostics = cr.diagnostics.count,
    interner = cr.symbols.interner
  )
  assertTrue(r.diags.count == 0, "no diagnostics: " + joinStrings(fnKeys(m), "; "))
  assertEqualInt(keysContaining(fnKeys(m), "App::Ring__V3::last", "("), 1, "the copy: " + joinStrings(fnKeys(m), "; "))
  assertEqualInt(
    keysContaining(fnKeys(m), "App::Ring::last", "("),
    0,
    "the generic member has no body: " + joinStrings(fnKeys(m), "; ")
  )
  assertEqualInt(keysContaining(fnKeys(m), "App::first[3]", "("), 1, "the callee: " + joinStrings(fnKeys(m), "; "))
}

func layoutMono(src: in String, ownParams: in Bool): Mono {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  val bundle: List[PackageBuild] = newList()
  bundle.add(pb)
  Mono(
    r = monoBundleFunctionsOnlyLayout(cr.symbols.interner, bundle, newMap(), None, ownParams, true),
    built = pb.built,
    total = pb.total,
    diagnostics = cr.diagnostics.count,
    interner = cr.symbols.interner
  )
}

func implTargetKeys(m: in Mono): List[String] {
  val ks: List[String] = newList()
  for pb in m.r.pkgs {
    for im in pb.pkg.impls {
      match im.target {
        case TNamed(sym, _) -> ks.add(keyOf(m, sym))
        case _ -> ks.add("?")
      }
    }
  }
  ks
}

func hasKeyIn(keys: in List[String], key: in String): Bool {
  for k in keys {
    if k == key {
      return true
    }
  }
  false
}

func keysContaining(keys: in List[String], a: in String, b: in String): Int {
  var n = 0
  for k in keys {
    if k.contains(a) and k.contains(b) {
      n = n + 1
    }
  }
  n
}

val layoutShownSrc = "package App\ninterface Shown { func label(self: in Self): String }\nrecord Box[T] { value: T }\nimpl[T] Shown for Box[T] { func label(self: in Box[T]): String = \"<\" + toString(self.value) + \">\" }\nfunc viaIface(s: in Shown): String = s.label()\nfunc main(): Int {\n  val b = Box(value = 3000000000u32)\n  val n = Box(value = 7)\n  if viaIface(b) == \"<3000000000>\" and b.label() == \"<3000000000>\" and n.label() == \"<7>\" { 1 } else { 0 }\n}\n"

test "a layout-sensitive generic type at a UInt argument is a type of its own, at an Int argument it is not (D1525)" {
  var ownIdx = 0
  while ownIdx < 2 {
    val own = ownIdx == 0
    val m = layoutMono(layoutShownSrc, own)
    assertCleanWith(m, "the layout policy, ownParams " + toString(own), true)
    val ents = entKeys(m)
    assertTrue(hasKeyIn(ents, "App::Box[UInt]/0"), "Box[UInt] is an instance: " + joinStrings(ents, "; "))
    assertFalse(hasKeyIn(ents, "App::Box[Int]/0"), "Box[Int] stays the one generic type: " + joinStrings(ents, "; "))
    assertTrue(
      keysContaining(fnKeys(m), "label", "UInt") > 0,
      "the member has an instance for Box[UInt]: " + joinStrings(fnKeys(m), "; ")
    )
    assertTrue(
      hasKeyIn(implTargetKeys(m), "App::Box[UInt]"),
      "the impl of Shown is instantiated for Box[UInt]: " + joinStrings(implTargetKeys(m), "; ")
    )
    ownIdx = ownIdx + 1
  }
}

test "a generic type is not a type of its own at a UInt argument when the layout policy is off (D1525)" {
  val m = monoOfWith(layoutShownSrc, true)
  assertFalse(
    hasKeyIn(entKeys(m), "App::Box[UInt]/0"),
    "no instance without the policy: " + joinStrings(entKeys(m), "; ")
  )
}

test "a generic type no member of which needs a layout stays one type at a UInt argument (D1525)" {
  val m = layoutMono(
    "package App\nrecord Cell[T] { value: T }\nfunc main(): Int {\n  val c = Cell(value = 3000000000u32)\n  if c.value == 3000000000u32 { 1 } else { 0 }\n}\n",
    true
  )
  assertCleanWith(m, "an insensitive type", true)
  assertFalse(hasKeyIn(entKeys(m), "App::Cell[UInt]/0"), "Cell is not sensitive: " + joinStrings(entKeys(m), "; "))
}

test "a generic type holding a sensitive type at its own parameter is sensitive too (D1525)" {
  val m = layoutMono(
    "package App\nrecord Box[T] { value: T\n  func label(self: in Box[T]): String = toString(self.value)\n}\nrecord Wrap[T] { inner: Box[T] }\nfunc main(): Int {\n  val w = Wrap(inner = Box(value = 3000000000u32))\n  if w.inner.label() == \"3000000000\" { 1 } else { 0 }\n}\n",
    true
  )
  assertCleanWith(m, "a wrapper of a sensitive type", true)
  val ents = entKeys(m)
  assertTrue(hasKeyIn(ents, "App::Box[UInt]/0"), "Box[UInt] is an instance: " + joinStrings(ents, "; "))
  assertTrue(hasKeyIn(ents, "App::Wrap[UInt]/0"), "Wrap[UInt] is an instance: " + joinStrings(ents, "; "))
}

test "two impls of a generic interface at Int and UInt are one interface at run time, T0244 (D1525)" {
  val m = layoutMono(
    "package App\ninterface Conv[T] { func get(self: in Self): T }\nrecord P { x: Int }\nimpl Conv[Int] for P { func get(self: in P): Int = self.x }\nimpl Conv[UInt] for P { func get(self: in P): UInt = 3000000000u32 }\nfunc main(): Int { 0 }\n",
    true
  )
  var found = 0
  for d in m.r.diags {
    if d.code == "T0244" {
      found = found + 1
    }
  }
  assertEqualInt(found, 1, "one T0244")
  val off = monoOfWith(
    "package App\ninterface Conv[T] { func get(self: in Self): T }\nrecord P { x: Int }\nimpl Conv[Int] for P { func get(self: in P): Int = self.x }\nimpl Conv[UInt] for P { func get(self: in P): UInt = 3000000000u32 }\nfunc main(): Int { 0 }\n",
    true
  )
  for d in off.r.diags {
    assertTrue(d.code != "T0244", "no T0244 without the layout policy")
  }
}

func entryFor(l: in List[PackageFnList], pkg: in String, frag: in String): Option[FnListEntry] {
  for p in l {
    if p.pkg == pkg {
      for e in p.fns {
        if e.key.contains(frag) {
          return Some(value = e)
        }
      }
    }
  }
  None
}

func isTopLevel(k: in FnOwnerKind): Bool {
  match k {
    case FokTopLevel -> true
    case _ -> false
  }
}

func isTypeMember(k: in FnOwnerKind): Bool {
  match k {
    case FokTypeMember(_) -> true
    case _ -> false
  }
}

test "the function list holds a package's functions with their owner and hidden flags, instances after them (D1304 stage 3)" {
  val m = monoOfWith(
    "package App\nref record Box[T] {\n  var v: T\n  func get(self: in Box[T]): T {\n    self.v\n  }\n}\nfunc ident[T](x: T): T = x\nfunc helper(x: Int): Int = x\nfunc main(): Int {\n  ident(helper(1))\n}\n",
    true
  )
  val l = pipeFunctionList(m.interner, m.r)
  match entryFor(l, "App", "::helper(") {
    case Some(e) -> {
      assertTrue(e.hidden, "a non-pub top-level function is a hidden export")
      assertTrue(isTopLevel(e.ownerKind), "helper is top level")
      assertFalse(e.isInstance, "helper is not an instance")
    }
    case None -> assertTrue(false, "helper is listed")
  }
  match entryFor(l, "App", "::main(") {
    case Some(e) -> assertFalse(e.hidden, "main is not a hidden export")
    case None -> assertTrue(false, "main is listed")
  }
  match entryFor(l, "App", "::Box::get(") {
    case Some(e) -> {
      assertTrue(isTypeMember(e.ownerKind), "a record's method is a type member")
      assertEqualInt(e.ownerParamCount, 1, "the member's owner parameter count")
      assertFalse(e.hidden, "a member is never a hidden export")
    }
    case None -> assertTrue(false, "Box.get is listed")
  }
  var instances = 0
  var lastOwnIndex = -1
  var firstInstanceIndex = -1
  var idx = 0
  for p in l {
    if p.pkg == "App" {
      for e in p.fns {
        if e.isInstance {
          instances = instances + 1
          if firstInstanceIndex < 0 {
            firstInstanceIndex = idx
          }
        } else {
          lastOwnIndex = idx
        }
        idx = idx + 1
      }
    }
  }
  assertEqualInt(instances, 1, "one instance, ident at Int")
  assertTrue(firstInstanceIndex > lastOwnIndex, "instances follow the package's own functions")
}

func isImplMember(k: in FnOwnerKind): Bool {
  match k {
    case FokImplMember(_) -> true
    case _ -> false
  }
}

test "the function list marks a member of an impl and a function the pass added without an instance row (D1331)" {
  val impls = monoOfWith(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord IntBox { v: Int }\nimpl Holder[Int] for IntBox { func get(self: in IntBox): Int = self.v }\nfunc main(): Int = 0\n",
    true
  )
  val l = pipeFunctionList(impls.interner, impls.r)
  var implMembers = 0
  for p in l {
    for e in p.fns {
      if isImplMember(e.ownerKind) {
        implMembers = implMembers + 1
        assertFalse(e.hidden, "an impl member is never a hidden export")
      }
    }
  }
  assertTrue(implMembers > 0, "the impl's member is listed as an impl member")
  val eq = monoOfWith(
    "package App\nrecord P { x: Int, y: Int }\nfunc same[T](a: T, b: T): Bool = a == b\nfunc main(): Int {\n  if same(P(x = 1, y = 2), P(x = 1, y = 2)) { 1 } else { 0 }\n}\n",
    true
  )
  val le = pipeFunctionList(eq.interner, eq.r)
  var tirOnlyFns = 0
  for p in le {
    for e in p.fns {
      if e.tirOnly {
        tirOnlyFns = tirOnlyFns + 1
        assertFalse(e.hidden, "a function the pass added is never a hidden export")
        assertFalse(e.isInstance, "and is not an instance")
      }
    }
  }
  assertTrue(
    tirOnlyFns > 0,
    "the structural equality of P an instance of `same` calls is a function the source never had"
  )
}

test "a refused call of a held-back generic is explained for I0008, any other refusal is not (D1548)" {
  val held: List[HeldBack] = newList()
  held.add(HeldBack(key = "Lib::pick(_,_)", why = "it has no body"))
  match pipeHeldBackRefusal("main: a call of a generic function: Lib::pick(_,_)", held) {
    case Some(m) -> {
      assertTrue(Str.contains(m, "main calls Lib::pick, a generic function of package Lib"), m)
      assertTrue(Str.contains(m, "it has no body"), m)
    }
    case None -> assertTrue(false, "explained")
  }
  assertTrue(
    pipeHeldBackRefusal("main: a call of a generic function: Lib::other(_)", held).isNone(),
    "another generic keeps I0004"
  )
  assertTrue(pipeHeldBackRefusal("main: a lambda", held).isNone(), "another refusal keeps I0004")
}
