//! iface_build_self_test.l - the interface producer (docs/70 §9.2, §9.3, D327).
//!
//! Builds the interface of small checked packages and compares the dump: every
//! declaration kind, generics with bounds, `Self`, ranges, constants, visibility
//! filtering, the round trip through the codec, and agreement of the recorded
//! DefPaths with the resolver's table.
@test_module
package Lyric.IfaceBuildSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.Tir
import Lyric.Tir.Build as TirBuild
import Lyric.ContractElaborator.{synthesizeInvariantCheckers}
import Lyric.TypeChecker

func joinLines(xs: in List[String]): String {
  var s = ""
  for x in xs {
    s = s + x + "\n"
  }
  s
}

func targets(): List[String] {
  val ts: List[String] = newList()
  ts.add("dotnet")
  ts
}

func checked(src: in String): CheckResult {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  var errs = ""
  for d in res.diagnostics {
    errs = errs + d.code + " " + d.message + "; "
  }
  assertEqual(errs, "", "the source checks")
  res
}

func dumpOf(src: in String): String {
  val res = checked(src)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> dumpIface(iface, res.symbols.interner)
    case Err(errs) -> "ERR: " + joinLines(errs)
  }
}

func has(text: in String, line: in String, label: in String) {
  assertTrue(text.contains(line + "\n"), label + ": missing '" + line + "' in\n" + text)
}

test "functions record their signature, modes, async and purity" {
  val text = dumpOf(
    "package P\n\n@pure\npub func add(a: Int, b: Int): Int {\n  a + b\n}\n\npub func fill(buf: inout String, n: Int = 3) {\n}\n\nfunc hidden(): Int {\n  1\n}\n"
  )
  has(text, "  pub func P::add(_,_)(a: in Int, b: in Int): Int @pure", "add")
  assertTrue(text.contains("(buf: inout String, n: in Int = {3 : Int}): Unit"), "fill:\n" + text)
  assertFalse(text.contains("hidden"), "a private function is not recorded:\n" + text)
}

test "stability annotations are recorded on declarations and members (D1573)" {
  val text = dumpOf(
    "package P\n\n@experimental\npub func a(): Int {\n  1\n}\n\n@stable(since = \"1.2\")\npub func b(): Int {\n  2\n}\n\npub func c(): Int {\n  3\n}\n\n@experimental\npub record R {\n  x: Int\n}\n"
  )
  assertTrue(text.contains("stability=experimental"), "experimental:\n" + text)
  assertTrue(text.contains("stability=stable:1.2"), "stable since:\n" + text)
  assertEqualInt(Str.split(text, "stability=").length, 4, "c has none:\n" + text)
}

test "records, unions, enums and constants" {
  val text = dumpOf(
    "package P\n\npub ref record Point {\n  x: Int\n  var label: String = \"p\"\n}\n\npub union Shape {\n  case Circle(radius: Int)\n  case Empty\n}\n\npub enum Color {\n  case Red\n  case Green\n}\n\npub val Max: Int = 100\n"
  )
  has(text, "  pub record P::Point(x: Int, var label: String = {\"p\" : String})", "record")
  has(text, "  pub union P::Shape", "union")
  has(text, "  pub union case P::Shape::Circle(radius: Int)", "case")
  has(text, "  pub enum P::Color", "enum")
  has(text, "  pub enum case P::Color::Red()", "enum case")
  has(text, "  pub val P::Max: Int = 100", "val")
}

test "generics, bounds and Self" {
  val text = dumpOf(
    "package P\n\npub interface Show {\n  func show(self: in Self): String\n}\n\npub func render[T](x: in T): String\n  where T: Show\n{\n  \"\"\n}\n"
  )
  has(text, "  pub interface P::Show", "interface")
  assertTrue(text.contains("render(_)[T: P::Show](x: in param P::render(_)#0): String"), text)
}

test "the imports are recorded as written, without renamed names or extern imports (D1572)" {
  val text = dumpOf(
    "package P\n\nimport Std.Core\nimport Std.String as Str\nimport Std.Collections.{List, newList as fresh}\nimport extern System.DateTime\n\npub val Max: Int = 100\n"
  )
  has(text, "imports: Std.Collections, Std.Core, Std.String", "all")
  has(text, "whole imports: Std.Core", "whole")
  has(text, "selected imports: Std.Collections::List", "selected")
}

test "distinct types carry their range and aliases their target" {
  val text = dumpOf("package P\n\npub type Age = Int range 0 ..= 150\npub alias Name = String\n")
  has(text, "  pub distinct P::Age = Int range 0 ..= 150", "distinct")
  has(text, "  pub alias P::Name = String", "alias")
}

test "the interface round trips and agrees with the resolver" {
  val res = checked(
    "package P\n\npub record Box[T] {\n  value: T\n}\n\npub func make[T](v: in T): Box[T] {\n  Box(value = v)\n}\n\nfunc private1(): Int {\n  1\n}\n"
  )
  match buildIface(res, newList(), targets()) {
    case Err(errs) -> assertTrue(false, joinLines(errs))
    case Ok(iface) -> {
      val it = res.symbols.interner
      match encodeIface(iface, it) {
        case Err(e) -> assertTrue(false, e)
        case Ok(bytes) -> {
          val other = newDefPathInterner()
          match decodeIface(bytes, other) {
            case Err(e) -> assertTrue(false, e)
            case Ok(back) -> assertEqual(dumpIface(back, other), dumpIface(iface, it), "round trip")
          }
        }
      }
      val tbl = res.symbols.resolveCtx[0].tbl
      for d in iface.decls {
        val key = defPathKey(d.path)
        match symbolIdOfKey(it, key) {
          case Some(id) -> assertTrue(mapGet(tbl.byId, toString(id.id)) != None, "the resolver declares " + key)
          case None -> assertTrue(false, "the interner knows " + key)
        }
      }
    }
  }
}

test "methods nest under their type" {
  val text = dumpOf(
    "package P\n\npub record Point {\n  x: Int\n\n  func norm(self: in Point): Int {\n    self.x\n  }\n}\n"
  )
  assertTrue(text.contains("pub method P::Point::norm(_)(self: in P::Point): Int"), text)
}

test "axioms and the package level" {
  val text = dumpOf(
    "package P\n\n@axiom\npub func trusted(x: Int): Int\n\n@proof_required\npub func proven(x: Int): Int {\n  x\n}\n"
  )
  assertTrue(text.contains("pub func P::trusted(_)(x: in Int): Int @axiom\n"), text)
  assertTrue(text.contains("pub func P::proven(_)(x: in Int): Int\n"), text)
}

test "extern types are recorded without a modifier" {
  val text = dumpOf("package P\n\nextern type Sb = \"System.Text.StringBuilder\"\n")
  assertTrue(text.contains("pub extern type extern::System.Text.StringBuilder = System.Text.StringBuilder\n"), text)
}

test "an unannotated pub val takes the type the checker found (#7777)" {
  val text = dumpOf(
    "package P\n\nfunc helper(): Int {\n  41\n}\n\npub val Limit = 5\npub val Name = \"p\"\npub val Ratio = -2.5\npub val Answer = helper() + 1\n"
  )
  assertTrue(text.contains("pub val P::Limit: Int = 5\n"), text)
  assertTrue(text.contains("pub val P::Name: String = \"p\"\n"), text)
  assertTrue(text.contains("pub val P::Ratio: Double = bits:-4610560118520545280\n"), text)
  assertTrue(text.contains("pub val P::Answer: Int\n"), text)
}

test "an unrecordable declaration is T0223 and a failed round trip is I0005" {
  val reasons: List[String] = newList()
  reasons.add("P::f: the type did not resolve")
  val lib = checked("package P\n\npub func f(x: Int): Int {\n  x\n}\n")
  val diags = outcomeDiagnostics(IOUnrecordable(reasons = reasons), lib.file)
  assertEqualInt(diags.count, 1, "one diagnostic per reason")
  assertEqual(diags[0].code, "T0223", "the code")
  assertTrue(diags[0].message.contains("P::f"), "it names the declaration")
  val broken = IORoundTrip(message = "the interface read back differs from the one built")
  assertEqual(outcomeDiagnostics(broken, lib.file)[0].code, "I0005", "the round trip")
}

test "a package with main is an executable" {
  val exe = checked("package P\n\nfunc main(): Int {\n  0\n}\n")
  val lib = checked("package P\n\npub func f(x: Int): Int {\n  x\n}\n")
  assertTrue(isExecutable(exe.file), "main makes an executable")
  assertFalse(isExecutable(lib.file), "no main is a library")
}

test "the outcome carries the bytes and their hash" {
  val res = checked("package P\n\npub func f(x: Int): Int {\n  x\n}\n")
  val outs: List[IfaceOutcome] = newList()
  outs.add(buildIfaceOutcome(res, newList(), targets()))
  match outs[0] {
    case IOBuilt(b) -> assertEqual(b.hash, ifaceHash(b.bytes), "the hash is the hash of the bytes")
    case _ -> assertTrue(false, "the library should build")
  }
  assertTrue(builtBytesOf(outs) != None, "the bytes are reachable")
}

test "Self in a type's methods is the type applied to its own parameters" {
  val text = dumpOf(
    "package P\n\npub record Counter {\n  n: Int\n\n  func bump(self: in Self): Self {\n    self\n  }\n}\n\npub record Acc[T] {\n  value: T\n\n  func withValue(self: in Self, v: in T): Self {\n    self\n  }\n}\n"
  )
  assertTrue(text.contains("pub method P::Counter::bump(_)(self: in P::Counter): P::Counter\n"), text)
  assertTrue(text.contains("(self: in P::Acc[param P::Acc#0], v: in param P::Acc#0): P::Acc[param P::Acc#0]\n"), text)
}

test "a parameter default is recorded as a typed expression and reads back (D460)" {
  val text = dumpOf(
    "package P\n\npub record Pt {\n  x: Int\n  y: Int\n}\n\npub func zero(): Int {\n  0\n}\n\npub func scale(a: Int = zero(), b: Long = 4, c: Pt = Pt(x = 1, y = 2), d: String = \"s\"): Int {\n  a\n}\n"
  )
  assertTrue(text.contains("a: in Int = {call P::zero()[]() : Int}"), "a call default:\n" + text)
  assertTrue(
    text.contains("b: in Long = {4 : Int}"),
    "a literal default keeps its own type; the call widens it:\n" + text
  )
  assertTrue(
    text.contains("c: in P::Pt = {new P::Pt({1 : Int}, {2 : Int}) : P::Pt}"),
    "a construction default:\n" + text
  )
  assertTrue(text.contains("d: in String = {\"s\" : String}"), "a string default:\n" + text)
}

test "a record field default is recorded as a typed expression, a bare [] included" {
  val text = dumpOf("package P\n\npub record Cfg {\n  name: String\n  tags: slice[String] = []\n}\n")
  assertFalse(text.contains("<default>"), "every default carries its expression:\n" + text)
  assertTrue(text.contains("tags: slice[String] = {list [] : slice[String]}"), "an empty slice default:\n" + text)
}

test "a method default is recorded under the method's key" {
  val text = dumpOf(
    "package P\n\npub record Acc {\n  n: Int\n  func add(self: in Acc, k: Int = 1): Int { self.n + k }\n}\n"
  )
  assertTrue(text.contains("k: in Int = {1 : Int}"), "a method default:\n" + text)
}

func roundTripDump(src: in String): String {
  val res = checked(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(_) -> dumpOf(src)
    case IORoundTrip(m) -> "ROUND TRIP: " + m
    case IOUnrecordable(rs) -> "UNRECORDABLE: " + joinLines(rs)
  }
}

test "a function's contract is recorded as typed clauses with its text and level (D1180)" {
  val text = roundTripDump(
    "package P\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n  ensures: result >= 0\n{\n  a - b\n}\n"
  )
  assertFalse(text.startsWith("ROUND TRIP") or text.startsWith("UNRECORDABLE"), text)
  assertTrue(text.contains("level @runtime_checked, unproven"), "level and proof:\n" + text)
  assertTrue(text.contains("requires a >= b = {intrinsic"), "the precondition:\n" + text)
  assertTrue(text.contains("local a"), "parameters print by name:\n" + text)
  assertTrue(text.contains("ensures result >= 0 = {intrinsic"), "the postcondition:\n" + text)
  assertTrue(text.contains("result"), "result is recorded:\n" + text)
  assertFalse(text.contains("contract incomplete"), "complete:\n" + text)
}

test "a function with no clauses has an empty complete contract, an axiom is trusted" {
  val text = roundTripDump(
    "package P\n\n@axiom\npub func ax(a: Int): Int\n  ensures: result > a\n\npub func plain(a: Int): Int {\n  a\n}\n"
  )
  assertFalse(text.startsWith("ROUND TRIP") or text.startsWith("UNRECORDABLE"), text)
  assertTrue(text.contains("level @axiom, axiom"), "an axiom function:\n" + text)
  assertTrue(text.contains("level @runtime_checked, unproven"), "a plain function:\n" + text)
}

test "quantifiers and old() in clauses round trip with their binders" {
  val text = roundTripDump(
    "package P\n\npub func q(n: Int): Int\n  requires: n > 0 and forall (i: Int) where i > 0 and i < n { i < n }\n  ensures: exists (j: Int) { j == result }\n{\n  n\n}\n"
  )
  assertFalse(text.startsWith("ROUND TRIP") or text.startsWith("UNRECORDABLE"), text)
  assertTrue(text.contains("forall i: Int where"), "the universal:\n" + text)
  assertTrue(text.contains("exists j: Int ->"), "the existential:\n" + text)
}

test "a quantified postcondition over a buffer's elements is recorded (#10368)" {
  val text = roundTripDump(
    "package P\n\npub func f(b: in buffer[Int]): buffer[Int]\n  ensures: forall (i: Int) where 0 <= i and i < b.length implies result[i] == b[i]\n{\n  b\n}\n"
  )
  assertFalse(text.startsWith("ROUND TRIP") or text.startsWith("UNRECORDABLE"), text)
  assertTrue(text.contains("ensures forall (i: Int)"), "the universal:\n" + text)
  assertFalse(text.contains("contract incomplete"), "complete:\n" + text)
}

test "a method's contract reads its receiver as the first parameter" {
  val text = roundTripDump(
    "package P\n\npub record Acc {\n  n: Int\n  func take(self: in Acc, k: Int): Int\n    requires: k <= self.n\n  { self.n - k }\n}\n"
  )
  assertFalse(text.startsWith("ROUND TRIP") or text.startsWith("UNRECORDABLE"), text)
  assertTrue(text.contains("requires k <= self.n"), "the precondition:\n" + text)
  assertTrue(text.contains("field n#0"), "a field read:\n" + text)
}

test "a clause the interface cannot record leaves the contract incomplete, never absent" {
  val text = roundTripDump(
    "package P\n\npub func m(x: Int): Int\n  requires: if x > 0 { var a = x; a > 0 } else { false }\n  ensures: result >= 0\n{\n  x\n}\n"
  )
  assertFalse(text.startsWith("ROUND TRIP") or text.startsWith("UNRECORDABLE"), text)
  assertTrue(text.contains("contract incomplete"), "incomplete:\n" + text)
  assertTrue(text.contains("ensures result >= 0"), "the other clause stays:\n" + text)
}

test "an interface written at format version 8 reads back with no contracts and runtime-checked functions" {
  val res = checked("package P\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n{\n  a - b\n}\n")
  match buildIface(res, newList(), targets()) {
    case Err(errs) -> assertTrue(false, joinLines(errs))
    case Ok(iface) -> {
      val v8 = iface.copy(header = iface.header.copy(formatVersion = 8))
      val it = res.symbols.interner
      match encodeIface(v8, it) {
        case Err(e) -> assertTrue(false, e)
        case Ok(bytes) -> {
          val other = newDefPathInterner()
          match decodeIface(bytes, other) {
            case Err(e) -> assertTrue(false, e)
            case Ok(back) -> {
              assertEqual(toString(back.header.formatVersion), "8", "the version is kept")
              for d in back.decls {
                assertTrue(d.contracts == None, "no contract is recorded in version 8")
              }
            }
          }
        }
      }
    }
  }
}

test "the bytes of a contract do not depend on the builder's local numbering" {
  val a = checked("package P\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n{\n  a - b\n}\n")
  val b = checked(
    "package P\n\nfunc pad(x: Int, y: Int): Int {\n  val z = x + y\n  z * z\n}\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n{\n  a - b\n}\n"
  )
  var ha = ""
  var hb = ""
  match buildIfaceOutcome(a, newList(), targets()) {
    case IOBuilt(x) -> {
      ha = x.hash
    }
    case _ -> assertTrue(false, "a builds")
  }
  match buildIfaceOutcome(b, newList(), targets()) {
    case IOBuilt(x) -> {
      hb = x.hash
    }
    case _ -> assertTrue(false, "b builds")
  }
  assertEqual(ha, hb, "an unrelated private function does not change the interface")
}

test "every method of a non-generic interface has a contract, with its clauses and whether all were recorded (D1170)" {
  val res = checked(
    "package P\n\npub interface Stepper {\n  func step(self: in Stepper, k: in Int): Int\n    requires: k > 0\n    ensures: result >= 0\n  func plain(self: in Stepper): Int\n}\n"
  )
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val it = newDefPathInterner()
      match decodeIface(b.bytes, it) {
        case Ok(i) -> {
          var seenStep = false
          var seenPlain = false
          for d in i.decls {
            val key = defPathKey(d.path)
            if Str.startsWith(key, "P::Stepper::step(") {
              seenStep = true
              match d.contracts {
                case Some(c) -> {
                  assertTrue(c.complete and c.postComplete, "complete")
                  assertEqualInt(c.pre.count, 1, "one precondition")
                  assertEqualInt(c.post.count, 1, "one postcondition")
                  assertEqual(c.pre[0].text, "k > 0", "its text")
                }
                case None -> assertTrue(false, "step has a contract")
              }
            }
            if Str.startsWith(key, "P::Stepper::plain(") {
              seenPlain = true
              match d.contracts {
                case Some(c) -> assertTrue(c.pre.count == 0 and c.post.count == 0 and c.complete, "an empty complete contract")
                case None -> assertTrue(false, "plain has an empty contract, not none")
              }
            }
          }
          assertTrue(seenStep and seenPlain, "both methods are in the interface")
        }
        case Err(e) -> assertTrue(false, "decode: " + e)
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

func bodyOf(src: in String, fnPrefix: in String): Option[IfBody] {
  val res = checked(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> match decodeIface(b.bytes, newDefPathInterner()) {
      case Ok(i) -> {
        for d in i.decls {
          if Str.startsWith(defPathKey(d.path), fnPrefix) {
            return d.body
          }
        }
        None
      }
      case Err(e) -> {
        assertTrue(false, "decode: " + e)
        None
      }
    }
    case IOUnrecordable(rs) -> {
      assertTrue(false, "unrecordable: " + joinLines(rs))
      None
    }
    case IORoundTrip(m) -> {
      assertTrue(false, "round trip: " + m)
      None
    }
  }
}

test "a generic function's body is carried and survives the codec (docs/70 section 9.4)" {
  val src = "package P\n\npub func pick[T](a: in T, b: in T, first: in Bool): T {\n  if first {\n    a\n  } else {\n    b\n  }\n}\n\npub func plain(a: in Int): Int {\n  a\n}\n"
  match bodyOf(src, "P::pick(") {
    case Some(b) -> assertEqualInt(b.paramLocals.count, 3, "three parameters")
    case None -> assertTrue(false, "the generic function has a body")
  }
  match bodyOf(src, "P::plain(") {
    case Some(_) -> assertTrue(false, "a non-generic function carries none")
    case None -> ()
  }
}

test "the marker bounds of a carried generic survive the interface (D1310)" {
  val res = checked("package P\n\npub func sub2[T](a: in T, b: in T): T where T: Sub {\n  a - b\n}\n")
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      val it = newDefPathInterner()
      val cache: Map[String, Iface] = newMap()
      var key = ""
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          for d in i.decls {
            if Str.startsWith(defPathKey(d.path), "P::sub2(") {
              key = defPathKey(d.path)
            }
          }
        }
        case Err(e) -> assertTrue(false, e)
      }
      match TirBuild.readCarriedBody(dep, cache, key, it) {
        case Some(cb) -> {
          assertEqualInt(cb.fn.typeParams[0].bounds.count, 1, "the bound is kept")
          assertEqual(
            match markerNameOf(it, cb.fn.typeParams[0].bounds[0]) { case Some(n) -> n; case None -> "" },
            "Sub",
            "and it is the Sub marker in the consumer's interner"
          )
        }
        case None -> assertTrue(false, "the body is read")
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

test "a body with loops, locals, match, lambdas and assignments round trips" {
  val src = "package P\n\npub func total[T](x: in T, f: in (T) -> Int, n: in Int): Int {\n  var sum = 0\n  var i = 0\n  while i < n {\n    val v = f(x)\n    match v {\n      case 0 -> {\n      }\n      case k -> {\n        sum = sum + k\n      }\n    }\n    i = i + 1\n  }\n  val g = { y: Int -> y + sum }\n  g(1)\n}\n"
  match bodyOf(src, "P::total(") {
    case Some(b) -> assertTrue(b.entries.count >= 0, "the body was recorded")
    case None -> assertTrue(false, "the body was recorded")
  }
}

test "a consumer reads a carried body as a function over its own symbols (readCarriedBody)" {
  val res = checked(
    "package P\n\npub func pick[T](a: in T, b: in T, first: in Bool): T {\n  if first {\n    a\n  } else {\n    b\n  }\n}\n"
  )
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      val it = newDefPathInterner()
      val cache: Map[String, Iface] = newMap()
      var key = ""
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          for d in i.decls {
            if Str.startsWith(defPathKey(d.path), "P::pick(") {
              key = defPathKey(d.path)
            }
          }
        }
        case Err(e) -> assertTrue(false, e)
      }
      match TirBuild.readCarriedBody(dep, cache, key, it) {
        case Some(cb) -> {
          assertEqualInt(cb.fn.params.count, 3, "its parameters")
          assertEqualInt(cb.fn.typeParams.count, 1, "its type parameter")
          assertTrue(isSome(cb.fn.body), "its body")
        }
        case None -> assertTrue(false, "the body is read")
      }
      match TirBuild.readCarriedBody(dep, cache, "P::absent()", it) {
        case Some(_) -> assertTrue(false, "an unknown function has none")
        case None -> ()
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

test "the private functions a carried body reaches are hidden exports (docs/70 section 9.4)" {
  val src = "package P\n\nfunc helper[T](a: in T): T {\n  a\n}\n\nfunc plainHelper(n: in Int): Int {\n  n + 1\n}\n\nfunc unreached(n: in Int): Int {\n  n\n}\n\npub func viaHelper[T](a: in T): T {\n  val k = plainHelper(1)\n  helper(a)\n}\n"
  val res = checked(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> match decodeIface(b.bytes, newDefPathInterner()) {
      case Ok(i) -> {
        var hiddenGeneric = false
        var hiddenPlain = false
        var hiddenUnreached = false
        for d in i.decls {
          val key = defPathKey(d.path)
          val isHidden = ifVisCode(d.vis) == ifVisCode(IfHidden)
          if Str.startsWith(key, "P::helper(") {
            hiddenGeneric = isHidden and isSome(d.body)
          }
          if Str.startsWith(key, "P::plainHelper(") {
            hiddenPlain = isHidden and not isSome(d.body)
          }
          if Str.startsWith(key, "P::unreached(") {
            hiddenUnreached = true
          }
        }
        assertTrue(hiddenGeneric, "the private generic helper is hidden and carries its body")
        assertTrue(hiddenPlain, "the private plain helper is hidden with its signature only")
        assertFalse(hiddenUnreached, "a private function no body reaches is not in the interface")
      }
      case Err(e) -> assertTrue(false, "decode: " + e)
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

func hiddenKinds(src: in String): Map[String, Bool] {
  val seen: Map[String, Bool] = newMap()
  match buildIfaceOutcome(checked(src), newList(), targets()) {
    case IOBuilt(b) -> match decodeIface(b.bytes, newDefPathInterner()) {
      case Ok(i) -> {
        for d in i.decls {
          if ifVisCode(d.vis) == ifVisCode(IfHidden) {
            seen.add(defPathKey(d.path), isSome(d.body))
          }
        }
      }
      case Err(e) -> assertTrue(false, "decode: " + e)
    }
    case _ -> assertTrue(false, "the interface builds")
  }
  seen
}

func hiddenWithPrefix(seen: in Map[String, Bool], prefix: in String): Option[Bool] {
  var res: Option[Bool] = None
  for k in mapKeys(seen) {
    if Str.startsWith(k, prefix) {
      res = mapGet(seen, k)
    }
  }
  res
}

test "a private helper used as a value is a hidden export (D1225)" {
  val src = "package P\n\nfunc plainHelper(n: in Int): Int {\n  n + 1\n}\n\npub func viaValue[T](a: in T): T {\n  val f = plainHelper\n  val k = f(1)\n  a\n}\n"
  match hiddenWithPrefix(hiddenKinds(src), "P::plainHelper(") {
    case Some(carriesBody) -> assertFalse(carriesBody, "the plain helper is hidden with its signature only")
    case None -> assertTrue(false, "the helper used as a value is hidden")
  }
}

test "a hidden generic reached only through another hidden generic carries its body (D1225)" {
  val src = "package P\n\nfunc inner[T](a: in T): T {\n  a\n}\n\nfunc outer[T](a: in T): T {\n  inner(a)\n}\n\npub func top[T](a: in T): T {\n  outer(a)\n}\n"
  val seen = hiddenKinds(src)
  match hiddenWithPrefix(seen, "P::outer(") {
    case Some(carriesBody) -> assertTrue(carriesBody, "the first hidden generic carries its body")
    case None -> assertTrue(false, "the first hidden generic is hidden")
  }
  match hiddenWithPrefix(seen, "P::inner(") {
    case Some(carriesBody) -> assertTrue(carriesBody, "the second hidden generic carries its body")
    case None -> assertTrue(false, "the second hidden generic is hidden")
  }
}

test "a private protected type is a hidden declaration, not absent (D1225)" {
  val src = "package P\n\nprotected type Gate {\n  var n: Int = 0\n  entry bump() {\n    n = n + 1\n  }\n}\n\npub func peek[T](a: in T): T {\n  a\n}\n"
  val seen = hiddenKinds(src)
  var found = false
  for k in mapKeys(seen) {
    if Str.startsWith(k, "P::Gate") {
      found = true
    }
  }
  assertTrue(found, "the protected type is hidden, not absent")
}

test "a chain of private callees deeper than the cap is T0223, never a silent truncation (D1225)" {
  val sb: List[String] = newList()
  sb.add("package P\n\n")
  var i = 0
  // deeper than hiddenExportRounds (64), the closure's cap, with margin
  while i < 70 {
    val callee = if i == 69 then "a" else "h" + toString(i + 1) + "(a)"
    sb.add("func h" + toString(i) + "[T](a: in T): T {\n  " + callee + "\n}\n\n")
    i = i + 1
  }
  sb.add("pub func top[T](a: in T): T {\n  h0(a)\n}\n")
  match buildIfaceOutcome(checked(Str.joinList("", sb)), newList(), targets()) {
    case IOUnrecordable(rs) -> assertTrue(rs[0].contains("chain deeper"), "the reason names the chain")
    case _ -> assertTrue(false, "the chain is refused")
  }
}

test "a method of a generic record carries its body, read with its receiver and owner parameters (D1226)" {
  val src = "package P\n\npub record Box[T] {\n  value: T\n  func get(self: in Box[T]): T {\n    self.value\n  }\n  func pairWith[U](self: in Box[T], other: in U): (T, U) {\n    (self.value, other)\n  }\n}\n\npub protected type Cell[T] {\n  var item: T\n  func peek(): T {\n    item\n  }\n}\n"
  val res = checked(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      val it = newDefPathInterner()
      val cache: Map[String, Iface] = newMap()
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          var seen = 0
          for d in i.decls {
            val key = defPathKey(d.path)
            val isMethod = Str.startsWith(key, "P::Box::get(") or Str.startsWith(key, "P::Box::pairWith(") or
              Str.startsWith(key, "P::Cell::peek(")
            if isMethod {
              seen = seen + 1
              match TirBuild.readCarriedBody(dep, cache, key, it) {
                case Some(cb) -> {
                  assertTrue(isSome(cb.fn.body), key + " has a body")
                  val own = if Str.startsWith(key, "P::Box::pairWith(") then 1 else 0
                  assertEqualInt(cb.fn.ownerParamCount, 1, key + " owner parameters")
                  assertEqualInt(cb.fn.typeParams.count, 1 + own, key + " type parameters")
                  assertTrue(cb.fn.params.count >= 1, key + " has its receiver")
                  assertEqual(cb.fn.params[0].local.name, "self", key + " receiver name")
                }
                case None -> assertTrue(false, key + " has a readable body")
              }
            }
          }
          assertEqualInt(seen, 3, "the three methods are declared")
        }
        case Err(e) -> assertTrue(false, "decode: " + e)
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

test "a member of a generic impl carries its body, with the impl's target as its receiver (D1227)" {
  val src = "package P\n\npub interface Sized {\n  func size(self: in Self): Int\n}\n\npub record Box[T] {\n  value: T\n}\n\nimpl[T] Sized for Box[T] {\n  func size(self: in Box[T]): Int {\n    1\n  }\n}\n"
  val res = checked(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      val it = newDefPathInterner()
      val cache: Map[String, Iface] = newMap()
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          var seen = 0
          for d in i.decls {
            val key = defPathKey(d.path)
            if ifKindCode(d.kind) == ifKindCode(IfKMethod) and Str.contains(key, "::size(") and Str.contains(key, "Sized") and not Str.startsWith(key, "P::Sized::") {
              seen = seen + 1
              match TirBuild.readCarriedBody(dep, cache, key, it) {
                case Some(cb) -> {
                  assertEqualInt(cb.fn.ownerParamCount, 1, "the impl's type parameter")
                  assertEqualInt(cb.fn.typeParams.count, 1, "no parameters of its own")
                  assertEqualInt(cb.fn.params.count, 1, "the receiver")
                  assertEqual(cb.fn.params[0].local.name, "self", "receiver name")
                }
                case None -> assertTrue(false, key + " has a readable body")
              }
            }
          }
          assertEqualInt(seen, 1, "the impl member is declared")
        }
        case Err(e) -> assertTrue(false, "decode: " + e)
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

func entryKeysOf(src: in String, fnPrefix: in String): List[String] {
  val keys: List[String] = newList()
  match buildIfaceOutcome(checked(src), newList(), targets()) {
    case IOBuilt(b) -> {
      val it = newDefPathInterner()
      match decodeIface(b.bytes, it) {
        case Ok(i) -> {
          for d in i.decls {
            if Str.startsWith(defPathKey(d.path), fnPrefix) {
              match d.body {
                case Some(body) -> {
                  for en in body.entries {
                    match defPathKeyOf(it, en.sym) {
                      case Some(k) -> keys.add(k)
                      case None -> ()
                    }
                  }
                }
                case None -> ()
              }
            }
          }
        }
        case Err(e) -> assertTrue(false, "decode: " + e)
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
  keys
}

test "a carried body's entries close over the types it names, their fields and the cases of their unions (D1228)" {
  val src = "package P\n\npub record Leaf {\n  n: Int\n}\n\npub record Node {\n  leaf: Leaf\n}\n\npub union Shape {\n  case Circle(r: Int)\n  case Dot\n}\n\npub func total[T](a: in T, n: in Node): T {\n  a\n}\n\npub func shapes[T](a: in T, s: in Shape): T {\n  a\n}\n"
  val totalKeys = entryKeysOf(src, "P::total(")
  assertTrue(totalKeys.contains("P::Node"), "the record the body names")
  assertTrue(totalKeys.contains("P::Leaf"), "the record its field names")
  val shapeKeys = entryKeysOf(src, "P::shapes(")
  assertTrue(shapeKeys.contains("P::Shape"), "the union the body names")
  assertTrue(shapeKeys.contains("P::Shape::Circle"), "its payload case")
  assertTrue(shapeKeys.contains("P::Shape::Dot"), "its nullary case")
}

test "a generic member of a non-generic impl is not carried: the interface declares no method for it (D1227)" {
  val src = "package P\n\npub interface Sized {\n  func size(self: in Self): Int\n}\n\npub record Plain {\n  n: Int\n}\n\nimpl Sized for Plain {\n  func size(self: in Plain): Int {\n    self.n\n  }\n}\n"
  match buildIfaceOutcome(checked(src), newList(), targets()) {
    case IOBuilt(b) -> match decodeIface(b.bytes, newDefPathInterner()) {
      case Ok(i) -> {
        for d in i.decls {
          if ifKindCode(d.kind) == ifKindCode(IfKMethod) and Str.contains(defPathKey(d.path), "Sized") and not Str.startsWith(defPathKey(d.path), "P::Sized::") {
            assertFalse(isSome(d.body), "a member of a non-generic impl carries no body")
          }
        }
      }
      case Err(e) -> assertTrue(false, "decode: " + e)
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

test "a member's signature is renumbered to its own symbol: owner parameters first, then its own (D1226)" {
  val src = "package P\n\npub record Box[T] {\n  value: T\n  func pairWith[U](self: in Box[T], other: in U): (T, U) {\n    (self.value, other)\n  }\n}\n"
  match buildIfaceOutcome(checked(src), newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      val it = newDefPathInterner()
      val cache: Map[String, Iface] = newMap()
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          var seen = 0
          for d in i.decls {
            val key = defPathKey(d.path)
            if Str.startsWith(key, "P::Box::pairWith(") {
              seen = seen + 1
              match TirBuild.readCarriedBody(dep, cache, key, it) {
                case Some(cb) -> {
                  // every type parameter in the signature is owned by the member's own symbol
                  for p in cb.fn.params {
                    assertFalse(tyMentionsOtherOwner(p.local.ty, cb.fn.sym), key + " parameter " + p.local.name + " is renumbered")
                  }
                  assertFalse(tyMentionsOtherOwner(cb.fn.ret, cb.fn.sym), key + " result is renumbered")
                  if Str.startsWith(key, "P::Box::pairWith(") {
                    match cb.fn.params[1].local.ty {
                      case TParam(o, idx) -> assertEqualInt(idx, 1, "the member's own parameter follows the owner's")
                      case _ -> assertTrue(false, "other is a type parameter")
                    }
                  }
                }
                case None -> assertTrue(false, key + " is readable")
              }
            }
          }
          assertEqualInt(seen, 1, "the member is declared")
        }
        case Err(e) -> assertTrue(false, "decode: " + e)
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

/// The key the checker gives a dot-named function, from the key the interface declares it by (`P::Foo::pick(..)` is `P::Foo.pick(..)`).
func calleeKeyOfDotted(declKey: in String, owner: in String, name: in String): String {
  val prefix = "P::" + owner + "::" + name + "!fn"
  "P::" + owner + "." + name + declKey.substring(prefix.length, declKey.length - prefix.length)
}

func carriedDottedAt(src: in String, owner: in String, name: in String): Option[TirBuild.CarriedBody] {
  match buildIfaceOutcome(checked(src), newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          for d in i.decls {
            val declKey = defPathKey(d.path)
            if Str.startsWith(declKey, "P::" + owner + "::" + name + "!fn(") {
              return TirBuild.readCarriedBody(
                dep,
                TirBuild.newIfaceCache(),
                calleeKeyOfDotted(declKey, owner, name),
                newDefPathInterner()
              )
            }
          }
          None
        }
        case Err(_) -> None
      }
    }
    case _ -> None
  }
}

test "a dot-named generic function is carried under the key the checker names it by (D1492)" {
  val src = "package P\n\npub record Foo {\n  n: Int\n}\n\npub func Foo.pick[T](self: in Foo, a: in T, b: in T): T {\n  if self.n > 0 {\n    a\n  } else {\n    b\n  }\n}\n"
  match carriedDottedAt(src, "Foo", "pick") {
    case Some(cb) -> {
      assertEqualInt(cb.fn.params.count, 3, "self and the two values")
      assertEqualInt(cb.fn.typeParams.count, 1, "its own type parameter and no owner's")
      assertEqualInt(cb.fn.ownerParamCount, 0, "it is a function, not a member")
      assertTrue(isSome(cb.fn.body), "its body")
      for p in cb.fn.params {
        assertFalse(
          tyMentionsOtherOwner(p.local.ty, cb.fn.sym),
          "parameter " + p.local.name + " is over the function's own symbol"
        )
      }
      assertFalse(tyMentionsOtherOwner(cb.fn.ret, cb.fn.sym), "the result is over the function's own symbol")
    }
    case None -> assertTrue(false, "the body is read under the checker's key")
  }
}

test "a method of a value-generic record is carried with its clauses (D1492)" {
  val src = "package P\n\npub record Vec[N: Nat] {\n  items: array[N, Int]\n}\n\npub func Vec.at[N: Nat](self: in Vec[N], i: in Int): Int\n  requires: i >= 0\n{\n  self.items[i]\n}\n"
  match carriedDottedAt(src, "Vec", "at") {
    case Some(cb) -> {
      assertEqualInt(cb.fn.typeParams.count, 1, "the length parameter")
      assertEqualInt(cb.fn.preconds.count, 1, "its clause")
    }
    case None -> assertTrue(false, "the body is read under the checker's key")
  }
}

test "a body that reads a field of an opaque type is carried: the consumer's backend reports T0167 or reads through accessors (D1492, #8187)" {
  val src = "package P\n\npub opaque type Opq[T] {\n  v: T\n}\n\npub func Opq.get[T](self: in Opq[T]): T = self.v\n"
  match carriedDottedAt(src, "Opq", "get") {
    case Some(cb) -> assertTrue(isSome(cb.fn.body), "its body")
    case None -> assertTrue(false, "the body is carried")
  }
}

test "a record method and a dot-named function of one signature have their own keys and defaults" {
  val src = "package P\n\npub record Acc {\n  n: Int\n  func scaled(self: in Acc, k: in Int = 7): Int = self.n - k\n}\n\npub func Acc.scaled(self: in Acc, k: in Int = 3): Int = self.n + k\n"
  val dump = dumpOf(src)
  has(
    dump,
    "P::Acc::scaled(_,_)(self: in P::Acc, k: in Int = {7 : Int}): Int",
    "the record method keeps its key and default"
  )
  has(dump, "P::Acc::scaled!fn(_,_)(self: in P::Acc, k: in Int = {3 : Int}): Int", "the function has a key of its own")
}

test "a dot-named generic function of an interface written without the mark is still read (D1563)" {
  val src = "package P\n\npub record Foo {\n  n: Int\n}\n\npub func Foo.pick[T](self: in Foo, a: in T, b: in T): T = a\n"
  match buildIfaceOutcome(checked(src), newList(), targets()) {
    case IOBuilt(b) -> {
      val it = newDefPathInterner()
      match decodeIface(b.bytes, it) {
        case Ok(i) -> {
          val decls: List[IfDecl] = newList()
          var key = ""
          for d in i.decls {
            if d.path.segments.count == 2 {
              key = "P::Foo.pick" + d.path.segments[1].substring("pick!fn".length, d.path.segments[1].length - "pick!fn".length)
              val segs: List[String] = newList()
              segs.add(d.path.segments[0])
              segs.add(d.path.segments[1].replace("!fn", ""))
              decls.add(d.copy(path = DefPath(pkg = d.path.pkg, segments = segs)))
            } else {
              decls.add(d)
            }
          }
          match encodeIface(i.copy(decls = decls), it) {
            case Ok(bytes) -> {
              val dep = TirBuild.newDepDefaults()
              TirBuild.registerInterface(dep, "P", bytes)
              assertTrue(
                isSome(TirBuild.readCarriedBody(dep, TirBuild.newIfaceCache(), key, newDefPathInterner())),
                "the body is read under " + key
              )
            }
            case Err(e) -> assertTrue(false, e)
          }
        }
        case Err(e) -> assertTrue(false, e)
      }
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

test "dottedToMemberKey maps only a dot-named function's key" {
  match TirBuild.dottedToMemberKey("P::Vec.total(Vec[N])") {
    case Some(k) -> assertEqual(k, "P::Vec::total!fn(Vec[N])", "the declaration's key")
    case None -> assertTrue(false, "a dot-named function maps")
  }
  match TirBuild.dottedToMemberKey("Std.Core::Option.orDefault(Option[T],T)") {
    case Some(k) -> assertEqual(k, "Std.Core::Option::orDefault!fn(Option[T],T)", "a dotted package name is left alone")
    case None -> assertTrue(false, "a dot-named function of a dotted package maps")
  }
  assertFalse(isSome(TirBuild.dottedToMemberKey("P::Vec::total(Vec[N])")), "a member's key")
  assertFalse(isSome(TirBuild.dottedToMemberKey("P::total(Vec[N])")), "a plain function's key")
  assertFalse(isSome(TirBuild.dottedToMemberKey("P::f(Std.Core.Foo)")), "a dot in the parameter list")
}

func tyMentionsOtherOwner(t: in Ty, owner: in SymbolId): Bool {
  match t {
    case TParam(o, _) -> o.id != owner.id
    case TNamed(_, args) -> {
      for a in args {
        if tyMentionsOtherOwner(a, owner) {
          return true
        }
      }
      false
    }
    case TTuple(xs) -> {
      for x in xs {
        if tyMentionsOtherOwner(x, owner) {
          return true
        }
      }
      false
    }
    case _ -> false
  }
}

func carriedAnswerOf(src: in String, prefix: in String): TirBuild.CarriedAnswer {
  val res = checked(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val dep = TirBuild.newDepDefaults()
      TirBuild.registerInterface(dep, "P", b.bytes)
      val it = newDefPathInterner()
      var key = ""
      match decodeIface(b.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          for d in i.decls {
            if Str.startsWith(defPathKey(d.path), prefix) {
              key = defPathKey(d.path)
            }
          }
        }
        case Err(e) -> assertTrue(false, e)
      }
      TirBuild.readCarriedBodyForConsumer(dep, TirBuild.newIfaceCache(), key, it)
    }
    case _ -> {
      assertTrue(false, "the interface builds")
      TirBuild.CarriedAbsent
    }
  }
}

test "a carried body that reaches a private helper, directly or through a generic, is complete (D1232, D1548)" {
  val direct = "package P\n\nfunc plainHelper(n: in Int): Int {\n  n + 1\n}\n\npub func viaHelper[T](a: in T): T {\n  val k = plainHelper(1)\n  a\n}\n"
  match carriedAnswerOf(direct, "P::viaHelper(") {
    case TirBuild.CarriedFound(_) -> ()
    case _ -> assertTrue(false, "the declaring package emits its hidden exports")
  }
  val viaGenericSrc = "package P\n\nfunc helper[T](a: in T): T {\n  a\n}\n\npub func viaHelper[T](a: in T): T {\n  helper(a)\n}\n"
  match carriedAnswerOf(viaGenericSrc, "P::viaHelper(") {
    case TirBuild.CarriedFound(_) -> ()
    case _ -> assertTrue(false, "a generic helper is carried with its body")
  }
  match carriedAnswerOf("package P\n\npub func plain(a: in Int): Int {\n  a\n}\n", "P::plain(") {
    case TirBuild.CarriedAbsent -> ()
    case _ -> assertTrue(false, "a non-generic function carries no body")
  }
}

test "a generic whose contract the interface cannot carry is uncarriable, with the reason (D1548)" {
  val src = "package P\n\npub func pick[T](n: in Int, a: in T): T\n  requires: if n > 0 { var b = n; b > 0 } else { false }\n{\n  a\n}\n"
  match carriedAnswerOf(src, "P::pick(") {
    case TirBuild.CarriedUncarriable(why) -> assertTrue(Str.contains(why, "`requires:`"), why)
    case _ -> assertTrue(false, "uncarriable")
  }
}

// As the pipeline checks a package: the invariant checkers are synthesised first.
func checkedWithCheckers(src: in String): CheckResult {
  val res = check(renumberNodeIds(synthesizeInvariantCheckers(parse(src).file)).file)
  var errs = ""
  for d in res.diagnostics {
    errs = errs + d.code + " " + d.message + "; "
  }
  assertEqual(errs, "", "the source checks")
  res
}

func invariantsOf(res: in CheckResult, name: in String): Option[IfInvariants] {
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      for d in iface.decls {
        if d.path.segments.count > 0 and d.path.segments[d.path.segments.count - 1] == name and d.kind != IfKFunc {
          return d.invariants
        }
      }
      None
    }
    case Err(_) -> None
  }
}

test "a type's invariant clauses are recorded as typed expressions over its value (D1217, D1250)" {
  val src = "package Inv\n\npub record Span {\n  lo: Int\n  hi: Int\n  invariant: lo <= hi\n  invariant: lo >= 0\n}\n\npub record Plain {\n  n: Int\n}\n\npub protected type Counter {\n  var n: Int = 0\n  invariant: n >= 0\n  func bump(): Unit {\n    n = n + 1\n  }\n}\n\npub record Box[T] {\n  v: T\n  n: Int\n  invariant: n >= 0\n}\n"
  val res = checkedWithCheckers(src)
  match invariantsOf(res, "Span") {
    case Some(v) -> {
      assertEqualInt(v.clauses.count, 2, "both clauses of the record")
      assertTrue(v.complete, "complete")
      assertTrue(v.clauses[0].text.contains("<="), "the clause text: " + v.clauses[0].text)
    }
    case None -> assertTrue(false, "the record's invariants")
  }
  match invariantsOf(res, "Plain") {
    case Some(v) -> {
      assertEqualInt(v.clauses.count, 0, "no clause")
      assertTrue(v.complete, "a type with none is complete")
    }
    case None -> assertTrue(false, "an entry for a type with no invariant")
  }
  match invariantsOf(res, "Counter") {
    case Some(v) -> {
      assertEqualInt(v.clauses.count, 1, "the protected type's clause")
      assertTrue(v.complete, "complete")
    }
    case None -> assertTrue(false, "the protected type's invariants")
  }
  match invariantsOf(res, "Box") {
    case Some(v) -> {
      assertTrue(v.complete, "a generic type's clauses are recorded (D1251)")
      assertEqualInt(v.clauses.count, 1, "the generic type's clause")
    }
    case None -> assertTrue(false, "an entry for the generic type")
  }
}

test "an interface records an empty, complete invariant set, so a carried generic naming one is not held back (D1379)" {
  val src = "package Inv3\n\npub interface Sink {\n  func send(self: in Self, s: in String): Unit\n}\n\npub interface Source[T] {\n  func next(self: in Self): T\n}\n"
  val res = checkedWithCheckers(src)
  match invariantsOf(res, "Sink") {
    case Some(v) -> {
      assertEqualInt(v.clauses.count, 0, "no clause")
      assertTrue(v.complete, "an interface with none is complete")
    }
    case None -> assertTrue(false, "an entry for the interface")
  }
  match invariantsOf(res, "Source") {
    case Some(v) -> assertTrue(v.complete, "a generic interface is complete too")
    case None -> assertTrue(false, "an entry for the generic interface")
  }
}

test "an interface that records invariants round trips (D1217)" {
  val src = "package Inv2\n\npub record Span {\n  lo: Int\n  hi: Int\n  invariant: lo <= hi\n}\n"
  val res = checkedWithCheckers(src)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(_) -> ()
    case IOUnrecordable(r) -> assertTrue(false, joinLines(r))
    case IORoundTrip(m) -> assertTrue(false, m)
  }
}

test "a backend appends its linkage table to the bytes the build produced (D1544)" {
  val pr = parse("package P\n\npub func f(n: Int): Int {\n  n\n}\n")
  val res = check(renumberNodeIds(pr.file).file)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> {
      val entries: List[IfLink] = newList()
      entries.add(IfLink(key = "P::f(Int)", kind = IfLkFunc, owner = "P.P", name = "f", shape = "(Int) -> Int"))
      val tables: List[IfLinkTable] = newList()
      tables.add(IfLinkTable(target = "dotnet", entries = entries))
      match withLinkageBytes(b.bytes, tables) {
        case Ok(more) -> match decodeIface(more, newDefPathInterner()) {
          case Ok(back) -> match lookupLink(back, "dotnet", IfLkFunc, "P::f(Int)") {
            case Some(e) -> assertEqual(e.owner, "P.P", "the entry's owner")
            case None -> assertTrue(false, "the appended entry is found")
          }
          case Err(msg) -> assertTrue(false, "the result decodes: " + msg)
        }
        case Err(msg) -> assertTrue(false, "the linkage is appended: " + msg)
      }
      assertTrue(
        not isSome(lookupLink(decodedOrFail(b.bytes), "dotnet", IfLkFunc, "P::f(Int)")),
        "the built bytes had no linkage"
      )
    }
    case _ -> assertTrue(false, "the interface builds")
  }
}

func decodedOrFail(bytes: in slice[Byte]): Iface {
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(i) -> i
    case Err(msg) -> {
      assertTrue(false, "decodes: " + msg)
      Iface(
        header = IfHeader(
          formatVersion = 13,
          pkg = "",
          builtAgainst = newList(),
          verification = IfRuntimeChecked,
          consumerAnnotations = newList(),
          targets = newList()
        ),
        decls = newList(),
        reexports = newList()
      )
    }
  }
}

test "a private helper a public function's requires: names is a hidden export" {
  val text = roundTripDump(
    "package P\n\n@pure\nfunc positive(n: Int): Bool {\n  n > 0\n}\n\npub func f(n: Int): Int\n  requires: positive(n)\n{\n  n\n}\n"
  )
  assertTrue(text.contains("hidden func P::positive"), "the helper is exported:\n" + text)
}

test "a private interface a pub generic dispatches on is T0213 (docs/70 §9.3)" {
  val text = roundTripDump(
    "package P\n\ninterface Sized {\n  func size(self: in Self): Int\n}\n\nrecord Box {\n  n: Int\n}\n\n" +
      "impl Sized for Box {\n  func size(self: in Box): Int {\n    self.n\n  }\n}\n\n" +
      "pub func gen[T](x: in T): Int {\n  val s: Sized = Box(n = 3)\n  s.size()\n}\n"
  )
  assertTrue(text.startsWith("UNRECORDABLE") and text.contains("private:Sized"), "T0213:\n" + text)
}

// ── Type declarations read from an interface (#8894) ────────────────────────
func declFieldsText(fs: in List[TFieldDecl]): String {
  var s = ""
  for f in fs {
    s = s + (if s.length > 0 { ", " } else { "" }) + (if f.mutable { "var " } else { "" }) + f.name +
      (if f.hasDefault { "=" } else { "" }) +
      ": " +
      renderTy(f.ty)
  }
  s
}

func declParamsText(ps: in List[TMemberParam]): String {
  var s = ""
  for p in ps {
    s = s + (if s.length > 0 { ", " } else { "" }) + modeName(p.mode) + " " + p.name + ": " + renderTy(p.ty)
  }
  s
}

func boundsText(bs: in List[Ty]): String {
  var s = ""
  for b in bs {
    s = s + " " + renderTy(b)
  }
  s
}

func declTypeParamsText(tps: in List[TTypeParam]): String {
  var s = ""
  for tp in tps {
    s = s + (if s.length > 0 { ", " } else { "" }) + tp.name + "/" + toString(tp.bounds.count) +
      (if tp.valueTy.isSome() { "=" } else { "" }) +
      boundsText(tp.bounds)
  }
  s
}

func declKindText(k: in TTypeKind): String {
  match k {
    case TdRecord(isExposed, isRef, isForeign) -> (if isExposed { "exposed " } else { "" }) +
      (if isRef { "ref " } else { "" }) +
      (if isForeign { "foreign " } else { "" }) +
      "record"
    case TdUnion -> "union"
    case TdEnum -> "enum"
    case TdOpaque(hasBody, isProjectable, nativeDtor) -> "opaque" + (if hasBody { "" } else { " bodiless" }) +
      (if isProjectable { " projectable" } else { "" }) +
      (
        match nativeDtor {
          case Some(s) -> " dtor:" + s
          case None -> ""
        }
      )
    case TdProtected -> "protected"
    case TdInterface -> "interface"
    case TdDistinct(under) -> "distinct " + renderTy(under)
    case TdExtern(host) -> "extern " + host
  }
}

/// A declaration on one line: its kind, name and parameters, then its fields, cases and members in order.
func declText(d: in TTypeDecl): String {
  var s = (if d.isExported { "exported " } else { "" }) + declKindText(d.kind) + " " + d.name + "[" +
    declTypeParamsText(d.typeParams) +
    "] (" +
    declFieldsText(d.fields) +
    ")"
  for c in d.cases {
    s = s + " | " + c.name + "(" + declFieldsText(c.fields) + ")"
  }
  for m in d.members {
    s = s + " ; " + (if m.isEntry { "entry " } else { "" }) + (if m.isAsync { "async " } else { "" }) + m.name + "[" +
      declTypeParamsText(m.typeParams) +
      "](" +
      declParamsText(m.params) +
      ")" +
      ": " +
      renderTy(m.ret) +
      (if m.hasBody { "" } else { " abstract" })
  }
  for x in d.derives {
    s = s + " derives " + x
  }
  s
}

func declsText(ds: in List[TTypeDecl]): String {
  var s = ""
  for d in ds {
    s = s + declText(d) + "\n"
  }
  s
}

test "a type declaration read from an interface is the one the package was built with (#8894)" {
  val res = checked(
    "package P\n\npub interface Shape {\n  func area(self: in Self, k: in Int): Int\n  func name(): String {\n    \"s\"\n  }\n  func twin(): Self\n}\n\n@derive(Hash)\npub ref record Box[T]\n  where T: Shape\n{\n  z: T\n  var a: Int = 3\n  func get(k: in Int): T {\n    self.z\n  }\n  func same(other: in Self, pair: in (Box[T], Self)): Bool {\n    true\n  }\n  func me(): Self {\n    self\n  }\n}\n\npub union U[T] {\n  case Full(value: T, n: Int)\n  case Empty\n}\n\npub enum Color {\n  case Red\n  case Green\n  case Blue\n}\n\npub type Age = Int range 0 ..= 150 derives Compare\n\npub opaque type Tok {\n  raw: Long\n}\n\npub protected type Cell {\n  var v: Int = 0\n  entry put(x: in Int): Unit {\n    v = x\n  }\n  func get(): Int {\n    v\n  }\n}\n\npub exposed record E {\n  y: String\n  x: Color\n}\n\npub func E.extra(e: in E): Int {\n  1\n}\n"
  )
  val it = res.symbols.interner
  val built = TirBuild.buildPackage(TirBuild.newTyConvCtx(res.symbols), res.symbols, res.file, "P")
  match buildIface(res, newList(), targets()) {
    case Err(errs) -> assertTrue(false, joinLines(errs))
    case Ok(iface) -> match encodeIface(iface, it) {
      case Err(e) -> assertTrue(false, e)
      case Ok(bytes) -> match decodeIface(bytes, it) {
        case Err(e) -> assertTrue(false, e)
        case Ok(back) -> match typeDeclsOfIface(back, it) {
          case Err(e) -> assertTrue(false, e)
          case Ok(tds) -> {
            assertEqualInt(tds.types.count, 8, "every type")
            var box = tds.types[0]
            for td in tds.types {
              if td.name == "Box" {
                box = td
              }
            }
            assertEqualInt(box.members.count, 3, "the methods in its body")
            assertTrue(tyEq(box.members[1].params[0].ty, tySelfOf(box.sym)), "a parameter written Self")
            assertTrue(tyEq(box.members[2].ret, tySelfOf(box.sym)), "a result written Self")
            assertEqual(declsText(tds.types), declsText(built.pkg.types), "the same declarations, in source order")
          }
        }
      }
    }
  }
}

test "an interface gives a backend its functions, module values and impls (#8894)" {
  val res = checked(
    "package P\n\npub interface Sized {\n  func size(self: in Self): Int\n}\n\npub record Box {\n  v: Int\n}\n\npub val limit: Int = 8\n\npub func free(n: in Int): Int {\n  n\n}\n\npub func Box.twice(b: in Box): Int {\n  b.v + b.v\n}\n\nimpl Sized for Box {\n  func size(self: in Self): Int {\n    self.v\n  }\n}\n"
  )
  val it = res.symbols.interner
  match buildIface(res, newList(), targets()) {
    case Err(errs) -> assertTrue(false, joinLines(errs))
    case Ok(iface) -> match encodeIface(iface, it) {
      case Err(e) -> assertTrue(false, e)
      case Ok(bytes) -> match decodeIface(bytes, it) {
        case Err(e) -> assertTrue(false, e)
        case Ok(back) -> match typeDeclsOfIface(back, it) {
          case Err(e) -> assertTrue(false, e)
          case Ok(tds) -> {
            val names: List[String] = newList()
            for f in tds.funcs {
              names.add(f.name + "/" + toString(f.params.count))
            }
            assertEqualInt(names.count, 2, "the free and dot-named functions")
            assertTrue(names.contains("free/1"), "the free function")
            assertTrue(names.contains("Box.twice/1"), "the dot-named function")
            assertEqualInt(tds.values.count, 1, "the module value")
            assertEqual(tds.values[0].name, "limit", "its name")
            assertEqualInt(tds.impls.count, 1, "the impl")
            var box = 0
            var sized = 0
            for d in tds.types {
              if d.name == "Box" {
                box = d.sym.id
              }
              if d.name == "Sized" {
                sized = d.sym.id
              }
            }
            assertEqualInt(tds.impls[0].iface.id, sized, "its interface")
            assertTrue(tyEq(tds.impls[0].target, TNamed(sym = tds.types[1].sym, args = newList())), "its target")
            assertEqualInt(tds.types[1].sym.id, box, "the target is the record")
          }
        }
      }
    }
  }
}

test "Self on a signature-only interface member round trips" {
  val text = roundTripDump(
    "package P\n\npub interface Shape {\n  func larger(self: in Self, other: in Self): Self\n}\n\npub record SelfService {\n  n: Int\n\n  func merge(self: in Self, other: in SelfService): Self {\n    self\n  }\n}\n"
  )
  assertTrue(
    text.contains("::larger(_,_)(self: in param P::Shape#-1, other: in param P::Shape#-1): param P::Shape#-1"),
    text
  )
  assertTrue(text.contains("(self: in P::SelfService, other: in P::SelfService): P::SelfService"), text)
  assertTrue(text.contains("returns=Self"), text)
}
