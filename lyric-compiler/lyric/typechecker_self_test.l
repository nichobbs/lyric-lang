//! typechecker_self_test.l — exercises the self-hosted Lyric.TypeChecker library.
//! Run in CI via native `lyric test` (no F# runner shim).
@test_module
package Lyric.TypeCheckerSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Std.Time as Time
import Lyric.Lexer
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds, nodeIdsOf}
import Lyric.ContractElaborator.{mapFileNodes}
import Lyric.TypeChecker
import Lyric.Pipeline
import Lyric.PackageMerge as PM
import Lyric.BareFuncRef as BFR
import Lyric.Weaver as Weaver
import Lyric.WireExpand as WE

// ─────────────────────────────────────────────────────────────────────────────
// Helpers.
// ─────────────────────────────────────────────────────────────────────────────
func parseCheck(src: in String): CheckResult {
  val pr = parse(src)
  check(pr.file)
}

// Checks `src` after docs/58 wire expansion, the order the pipeline runs them.
func parseExpandCheck(src: in String): CheckResult {
  val pr = parse(src)
  val wires: Map[String, WE.CollectedWireTemplate] = newMap()
  val configs: Map[String, WE.CollectedConfigTemplate] = newMap()
  var path = ""
  for seg in pr.file.packageDecl.path.segments {
    path = if path.length == 0 { seg } else { path + "." + seg }
  }
  WE.collectWireTemplates(pr.file.items, path, wires, configs, pr.file.imports)
  check(WE.expandFile(pr.file, wires, configs).file)
}

func diagCount(cr: in CheckResult): Int {
  cr.diagnostics.count
}

// The error diagnostics of `cr` (warnings left out).
func errorCount(cr: in CheckResult): Int {
  var n = 0
  for d in cr.diagnostics {
    match d.severity {
      case DiagError -> {
        n = n + 1
      }
      case DiagWarning -> ()
    }
  }
  n
}

// The symbols the checked source declares: the FFI intrinsic types the
// checker registers itself (`NativePtr`, D158) are not counted.
func symCount(cr: in CheckResult): Int {
  var n = 0
  for sym in cr.symbols.symbols {
    if not cr.symbols.nativeIntrinsicTypes.containsKey(sym.name) {
      n = n + 1
    }
  }
  n
}

func hasDiagCode(cr: in CheckResult, code: in String): Bool {
  var i = 0
  while i < cr.diagnostics.count {
    if cr.diagnostics[i].code == code {
      return true
    }
    i = i + 1
  }
  false
}

// #7545: true when some diagnostic's message contains `needle` — used to
// assert on the slice/List conversion-hint suffix (`typeMismatchHint`)
// without pinning the whole message string.
func diagMessagesContain(cr: in CheckResult, needle: in String): Bool {
  var i = 0
  while i < cr.diagnostics.count {
    if Str.contains(cr.diagnostics[i].message, needle) {
      return true
    }
    i = i + 1
  }
  false
}

// #6540: how many diagnostics carry `code` — used where a fix's whole point
// is that a diagnostic fires EXACTLY ONCE per site (a redundant emission
// path duplicating it would still pass a bare `hasDiagCode` check).
func countDiagCode(cr: in CheckResult, code: in String): Int {
  var i = 0
  var n = 0
  while i < cr.diagnostics.count {
    if cr.diagnostics[i].code == code {
      n = n + 1
    }
    i = i + 1
  }
  n
}

// The message of the first diagnostic with `code`, or "" when absent.
func diagMessageFor(cr: in CheckResult, code: in String): String {
  var i = 0
  while i < cr.diagnostics.count {
    if cr.diagnostics[i].code == code {
      return cr.diagnostics[i].message
    }
    i = i + 1
  }
  ""
}

// #7665: `slice[T].toList()`'s result type must always be the genuine
// stdlib `List[T]` `lowerSliceToListMsil` (`Msil.Codegen`) actually
// constructs at runtime, never a same-named local type — resolving `List`
// by a bare, shadowable name lookup let a local `record List` intercept
// the type-checker's resolution while codegen still built a real BCL
// `List<E>` regardless, so a `val` binding with an incompatible declared
// type silently accepted it (via `typeEquiv`'s `TyError`-equals-anything
// rule) instead of failing to compile, then crashed with
// `InvalidCastException` at runtime.  `isStdCollectionsHostType` fixes
// this by resolving `List` through its owning package
// (`Std.CollectionsHost`) rather than by name, mirroring
// `isStdCoreMonadType`'s precedent for `Std.Core.Result`/`Option`. #7696
// reuses this same fake-stdlib-package harness for the bracket-literal
// (`[...]`) direct-List-typing arms, which switched to the identical
// id-based resolution (see the "list literal ..." tests below).
func stdCollectionsHostPackages(): List[ImportedPackage] {
  // #7737: `Map` and the key/value collections too, so the index/iteration
  // paths that recognise them by identity can be tested against the real
  // declaring package.
  val pkg = parse(
    "package Std.CollectionsHost\nextern type List[T] = \"System.Collections.Generic.List`1\"\n" +
      "extern type Map[K, V] = \"System.Collections.Generic.Dictionary`2\"\n" +
      "extern type MapKeyCollection[K, V] = \"System.Collections.Generic.Dictionary`2+KeyCollection\"\n" +
      "extern type MapValueCollection[K, V] = \"System.Collections.Generic.Dictionary`2+ValueCollection\"\n" +
      "extern type Set[T] = \"System.Collections.Generic.HashSet`1\"\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.CollectionsHost",
      items = pkg.file.items,
      imports = collectImportNames(pkg.file.imports),
      wholeImports = collectWholeImportNames(pkg.file.imports)
    )
  )
  packages
}

func typeExprText(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> joinSegments(path.segments)
    case TGenericApp(head, args) -> {
      var s = joinSegments(head.segments) + "["
      var i = 0
      while i < args.count {
        if i > 0 {
          s = s + ", "
        }
        s = s + match args[i] { case TAType(ty) -> typeExprText(ty); case _ -> "?" }
        i = i + 1
      }
      s + "]"
    }
    case TSlice(element) -> "slice[" + typeExprText(element) + "]"
    case TTuple(types) -> {
      var s = "("
      var i = 0
      while i < types.count {
        if i > 0 {
          s = s + ", "
        }
        s = s + typeExprText(types[i])
        i = i + 1
      }
      s + ")"
    }
    case _ -> "?"
  }
}

func joinSegments(segs: in List[String]): String {
  var s = ""
  var i = 0
  while i < segs.count {
    if i > 0 {
      s = s + "."
    }
    s = s + segs[i]
    i = i + 1
  }
  s
}

// #7702: the package whose type the bare name `name` resolves to in `cr`'s
// symbol table ("" when unresolved).
func bareTypeOrigin(cr: in CheckResult, name: in String): String {
  match symTableTryFindOne(cr.symbols, name) {
    case Some(sym) -> sym.originPackage
    case None -> ""
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests.
// ─────────────────────────────────────────────────────────────────────────────
test "empty source" {
  val cr = parseCheck("")
  assertEqualInt(diagCount(cr), 0, "empty: no diagnostics")
  assertEqualInt(symCount(cr), 0, "empty: no symbols")
}

test "func registered" {
  val src = "package P\nfunc add(x: in Int, y: in Int): Int { x + y }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "func-reg: no diagnostics")
  assertTrue(symCount(cr) > 0, "func-reg: symbol registered")
}

test "func sig resolved" {
  val src = "package P\nfunc double(n: in Int): Int { n + n }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "sig: no diagnostics")
  assertTrue(cr.sigs.containsKey("double"), "sig: bare key present")
  assertTrue(cr.sigs.containsKey("double/1"), "sig: arity key present")
}

test "record registered" {
  val src = "package P\nrecord Point { x: Int; y: Int }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "rec-reg: no diagnostics")
  assertTrue(symCount(cr) > 0, "rec-reg: symbol registered")
}

test "union cases registered" {
  val src = "package P\nunion Color { case Red; case Green; case Blue }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "union-cases: no diagnostics")
  // union + 3 cases = 4 symbols
  assertEqualInt(symCount(cr), 4, "union-cases: 4 symbols")
}

test "duplicate name error" {
  val src = "package P\nrecord A { x: Int }\nrecord A { y: String }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0001"), "dup: T0001 emitted")
}

test "return type mismatch" {
  val src = "package P\nfunc f(): Int { \"hello\" }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "ret-mismatch: T0070 emitted")
}

// #2142 prerequisite: a generic union-case constructor is typed as the parent
// union instantiated from the argument types — `Sm(value: String)` on
// `union Opt[T] { Sm(value: T) … }` is `Opt[String]`, not `TyError`.  The
// distinguishing case: an `Opt[Int]` return with an `Sm(value = "s")` body MUST
// mismatch (T0070) — were the constructor still `TyError`, it would unify.
test "generic union ctor typed" {
  val bad = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\nfunc f(): Opt[Int] { Sm(value = \"s\") }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "union-ctor: Sm(String) is Opt[String], mismatches Opt[Int]")
  val ok = "package P\nunion Opt2[T] {\n  case Sm2(value: T)\n  case Nn2\n}\nfunc g(): Opt2[String] { Sm2(value = \"s\") }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "union-ctor-ok: Sm2(String) matches Opt2[String]")
}

// A no-field case (`Nn` — like `None`) has uninferable type args, so it is the
// parent union with `TyError` args and leniently matches any instantiation.
test "generic union nullary lenient" {
  val src = "package P\nunion Opt3[T] {\n  case Sm3(value: T)\n  case Nn3\n}\nfunc f(): Opt3[Int] { Nn3 }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "union-nullary: Nn3 leniently matches Opt3[Int]")
}

// #2142: a `match` used as a value takes the unified type of its arm bodies,
// with pattern variables bound to their destructured types.  Distinguishing
// case: `case Sm(v) -> v` binds `v : Int` (the case field instantiated against
// `Opt[Int]`), so a `String`-returning function whose other arm is `""` MUST
// mismatch (T0067) — were `v` still `TyError`, the arms would unify silently.
test "match branch destructured mismatch" {
  val src = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\nfunc f(o: in Opt[Int]): String {\n  match o {\n    case Sm(v) -> v\n    case Nn -> \"\"\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0067"), "match-destructure: Sm(v) binds v:Int, mismatches the String arm")
}

// Matching arms unify cleanly: `Sm(v) -> v` (Int) and `Nn -> 0` (Int) → Int.
test "match branch clean" {
  val src = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\nfunc f(o: in Opt[Int]): Int {\n  match o {\n    case Sm(v) -> v\n    case Nn -> 0\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "match-clean: Sm(v:Int) and Nn(0) unify to Int")
}

// A nullary case in pattern position (`case Nn`) must not shadow the `Nn`
// constructor used in the arm body — so the reconstruction round-trips and the
// match types as `Opt[Int]`.
test "match nullary no shadow" {
  val src = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\nfunc f(o: in Opt[Int]): Opt[Int] {\n  match o {\n    case Sm(v) -> Sm(value = v)\n    case Nn -> Nn\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "match-no-shadow: case Nn does not shadow the Nn constructor")
}

// #2514: a concrete record returned where its implemented interface is
// expected upcasts cleanly, including through a generic head — a `match`
// that re-wraps a `Result[Int, String]` into `Result[Conn, DErr]` whose
// `Ok` arm yields `Ok(NC(...))` (NC implements Conn) must NOT mismatch.
// This is the lyric-db `connect(): Result[DbConnection, DbError]` shape.
test "interface upcast in result" {
  // Inline `Res[T, E]` stands in for `Result[T, E]` so the check is
  // self-contained (no Std.Core import).  The `Ok2` arm yields a concrete
  // `NC` where the declared `Res[Conn, DErr]` expects `Conn`; the `Err2`
  // arm fixes `E = DErr`.  Branch unification leaves the body as
  // `Res[NC, <error>]`, so the return-type check must accept it via
  // covariant interface subsumption (NC implements Conn) without a T0070.
  val prelude = "package P\npub interface Conn {\n  func q(): Int\n}\nrecord NC {\n  id: Int\n}\nimpl Conn for NC {\n  func q(): Int { return self.id }\n}\nrecord DErr {\n  msg: String\n}\nunion Res[T, E] {\n  case Ok2(value: T)\n  case Err2(err: E)\n}\n"
  val ok = prelude +
    "func connect(c: in Res[Int, String]): Res[Conn, DErr] {\n  match c {\n    case Ok2(cid) -> Ok2(value = NC(id = cid))\n    case Err2(m) -> Err2(err = DErr(msg = m))\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "iface-upcast: NC upcasts to Conn inside Res")
}

// #2514: Rust-style integer-literal inference — an unsuffixed integer
// literal adopts the concrete integer type required by context, so
// `someLong <= 0`, `someLong + 1`, and a `colLong`-style match whose
// `case _ -> 0` default sits beside `Long` arms all type-check without a
// `0i64` suffix.
test "int literal adopts context" {
  val cmp = "package P\npub func f(x: in Long): Bool {\n  x <= 0\n}\n"
  assertEqualInt(diagCount(parseCheck(cmp)), 0, "int-lit: Long <= 0 type-checks")
  val arith = "package P\npub func g(x: in Long): Long {\n  return x + 1\n}\n"
  assertEqualInt(diagCount(parseCheck(arith)), 0, "int-lit: Long + 1 type-checks")
  val branch = "package P\npub func h(b: in Bool, v: in Long): Long {\n  if b {\n    v\n  } else {\n    0\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(branch)), 0, "int-lit: if-branch Long/0 widens to Long")
}

// D-progress-969: a negated literal adopts the other operand's type like the
// literal itself, and a generic's type parameter takes the wider numeric type
// when a literal argument widens at a bare `T` parameter.
test "negated literal and widening generic argument" {
  val neg = "package P\npub func f(x: in Long): Bool {\n  x == -1\n}\n"
  assertEqualInt(diagCount(parseCheck(neg)), 0, "int-lit: Long == -1 type-checks")
  // A negated literal never adopts a type with no negative values.
  val negU = "package P\npub func f(x: in UInt): Bool {\n  x == -1\n}\n"
  assertTrue(diagCount(parseCheck(negU)) > 0, "int-lit: UInt == -1 is rejected")
  val negN = "package P\npub func f(x: in Nat): Bool {\n  x == -1\n}\n"
  assertTrue(diagCount(parseCheck(negN)) > 0, "int-lit: Nat == -1 is rejected")
  val posU = "package P\npub func f(x: in UInt): Bool {\n  x == 1\n}\n"
  assertEqualInt(diagCount(parseCheck(posU)), 0, "int-lit: UInt == 1 type-checks")
  val gen = "package P\npub union R[T] {\n  case Good(v: T)\n  case Bad\n}\npub func pick[T](r: in R[T], d: in T): T {\n  match r {\n    case Good(v) -> v\n    case Bad -> d\n  }\n}\npub func big(): R[Long] {\n  Good(v = 5000000000i64)\n}\npub func useLong(): Long {\n  pick(big(), 0)\n}\n"
  assertEqualInt(diagCount(parseCheck(gen)), 0, "generic: T binds Long, the Int literal widens")
  val wrong = "package P\npub union R[T] {\n  case Good(v: T)\n  case Bad\n}\npub func pick[T](r: in R[T], d: in T): T {\n  match r {\n    case Good(v) -> v\n    case Bad -> d\n  }\n}\npub func big(): R[Long] {\n  Good(v = 5000000000i64)\n}\npub func useString(): String {\n  val s: String = pick(big(), 0)\n  s\n}\n"
  assertTrue(hasDiagCode(parseCheck(wrong), "T0060"), "generic: a Long result assigned to String is T0060")
}

// Guard branch widening against over-reach: a genuinely incompatible pair
// (String vs Int) must still raise T0067, not silently unify.
test "branch widen still rejects mismatch" {
  val bad = "package P\npub func f(b: in Bool): Int {\n  if b {\n    1\n  } else {\n    \"x\"\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0067"), "branch-widen: Int vs String still T0067")
}

// Guard the assignability relation against over-leniency: a record that
// does NOT implement the expected interface must still mismatch (T0070).
test "unrelated return still mismatches" {
  val bad = "package P\npub interface Conn {\n  func q(): Int\n}\nrecord Other {\n  x: Int\n}\nfunc f(): Conn { Other(x = 1) }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "no-impl: Other does not implement Conn → T0070")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7752: an `if`/`match` in a position with a known expected type is checked
// branch by branch against that type instead of joining its branch types
// bottom-up, and a union-case construction adopts the expected instantiation
// (so `Ok(value = English(…))` is a `Result[Greeter, String]`, not a
// `Result[English, <error>]` whose `E` degraded to a wildcard).
// ─────────────────────────────────────────────────────────────────────────────
func expectedBranchPrelude(): String {
  "package P\npub interface Greeter {\n  func greet(): Int\n}\nrecord En {\n  n: Int\n}\nrecord Fr {\n  n: Int\n}\nrecord Other {\n  n: Int\n}\nimpl Greeter for En {\n  func greet(): Int { return self.n }\n}\nimpl Greeter for Fr {\n  func greet(): Int { return self.n }\n}\nunion Res[T, E] {\n  case Ok2(value: T)\n  case Err2(err: E)\n}\nunion Opt[T] {\n  case Some2(value: T)\n  case None2\n}\nrecord Box[T] {\n  v: T\n}\nfunc useRes(r: in Res[Greeter, String]): Int {\n  match r {\n    case Ok2(g) -> g.greet()\n    case Err2(_) -> 0\n  }\n}\nfunc useG(g: in Greeter): Int { g.greet() }\n"
}

test "expected type: if branches over different records in tail position (#7752)" {
  val src = expectedBranchPrelude() +
    "func mk(c: in Bool, d: in Bool): Res[Greeter, String] {\n  if c {\n    Ok2(value = En(n = 1))\n  } else if d {\n    Ok2(value = Fr(n = 2))\n  } else {\n    Err2(err = \"x\")\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "tail if: Ok2(En)/Ok2(Fr)/Err2 checked against Res[Greeter, String]")
}

test "expected type: match arms over different records in tail position (#7752)" {
  val src = expectedBranchPrelude() +
    "func mk(n: in Int): Res[Greeter, String] {\n  match n {\n    case 0 -> Ok2(value = En(n = 1))\n    case 1 -> Ok2(value = Fr(n = 2))\n    case _ -> Err2(err = \"x\")\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "tail match: arms checked against Res[Greeter, String]")
}

test "expected type: return, annotated bindings, assignment, argument and field positions (#7752)" {
  val ret = expectedBranchPrelude() +
    "func mk(c: in Bool): Res[Greeter, String] {\n  return if c { Ok2(value = En(n = 1)) } else { Ok2(value = Fr(n = 2)) }\n}\n"
  assertEqualInt(diagCount(parseCheck(ret)), 0, "return if")
  val binding = expectedBranchPrelude() +
    "func f(c: in Bool): Int {\n  val r: Res[Greeter, String] = if c { Ok2(value = En(n = 1)) } else { Ok2(value = Fr(n = 2)) }\n  var g: Greeter = match c {\n    case true -> En(n = 3)\n    case false -> Fr(n = 4)\n  }\n  g = if c { Fr(n = 5) } else { En(n = 6) }\n  useRes(r) + g.greet()\n}\n"
  assertEqualInt(diagCount(parseCheck(binding)), 0, "annotated val/var and assignment")
  val arg = expectedBranchPrelude() +
    "func f(c: in Bool): Int {\n  useRes(if c { Ok2(value = En(n = 1)) } else { Ok2(value = Fr(n = 2)) }) + useG(match c {\n    case true -> En(n = 3)\n    case false -> Fr(n = 4)\n  })\n}\n"
  assertEqualInt(diagCount(parseCheck(arg)), 0, "call arguments")
  val field = expectedBranchPrelude() +
    "record Holder {\n  r: Res[Greeter, String]\n  g: Greeter\n}\nfunc f(c: in Bool): Holder {\n  Holder(r = if c { Ok2(value = En(n = 1)) } else { Ok2(value = Fr(n = 2)) }, g = if c { En(n = 3) } else { Fr(n = 4) })\n}\n"
  assertEqualInt(diagCount(parseCheck(field)), 0, "record constructor fields")
  val opt = expectedBranchPrelude() +
    "func f(c: in Bool, d: in Bool): Opt[Greeter] {\n  if c { Some2(value = En(n = 1)) } else if d { Some2(value = Fr(n = 2)) } else { None2 }\n}\n"
  assertEqualInt(diagCount(parseCheck(opt)), 0, "Opt[Greeter] from Some2/None2 branches")
  val plain = expectedBranchPrelude() + "func f(c: in Bool): Greeter {\n  if c { En(n = 1) } else { Fr(n = 2) }\n}\n"
  assertEqualInt(diagCount(parseCheck(plain)), 0, "plain interface from record branches")
}

test "expected type: union-case construction adopts the expected instantiation (#7752)" {
  // Before #7752 both were rejected: the construction typed as
  // `Res[En, <error>]`, which a binding's / argument's (non-covariant)
  // check does not accept for `Res[Greeter, String]`.
  val binding = expectedBranchPrelude() +
    "func f(): Int {\n  val r: Res[Greeter, String] = Ok2(value = En(n = 1))\n  useRes(r)\n}\n"
  assertEqualInt(diagCount(parseCheck(binding)), 0, "annotated val adopts Res[Greeter, String]")
  val arg = expectedBranchPrelude() + "func f(): Int {\n  useRes(Ok2(value = Fr(n = 2)))\n}\n"
  assertEqualInt(diagCount(parseCheck(arg)), 0, "call argument adopts Res[Greeter, String]")
}

test "expected type: a branch that does not fit is still rejected (#7752)" {
  val tail = expectedBranchPrelude() +
    "func f(c: in Bool): Res[Greeter, String] {\n  if c { Ok2(value = En(n = 1)) } else { Ok2(value = Other(n = 2)) }\n}\n"
  val tailCr = parseCheck(tail)
  assertTrue(hasDiagCode(tailCr, "T0067"), "Other does not implement Greeter: T0067")
  assertEqualInt(countDiagCode(tailCr, "T0067"), 1, "exactly one T0067")
  assertTrue(not hasDiagCode(tailCr, "T0070"), "no redundant T0070")
  val plain = expectedBranchPrelude() + "func f(c: in Bool): Greeter {\n  if c { En(n = 1) } else { Other(n = 2) }\n}\n"
  assertTrue(hasDiagCode(parseCheck(plain), "T0067"), "plain interface: Other branch rejected")
  val binding = expectedBranchPrelude() +
    "func f(c: in Bool): Int {\n  val g: Greeter = match c {\n    case true -> En(n = 1)\n    case false -> Other(n = 2)\n  }\n  g.greet()\n}\n"
  assertTrue(hasDiagCode(parseCheck(binding), "T0067"), "annotated val: Other arm rejected")
  val arg = expectedBranchPrelude() + "func f(c: in Bool): Int {\n  useG(if c { En(n = 1) } else { Other(n = 2) })\n}\n"
  assertTrue(hasDiagCode(parseCheck(arg), "T0067"), "call argument: Other branch rejected")
  // All branches agreeing on a type the position does not accept falls back
  // to the consumer's own diagnostic, exactly as before.
  val same = expectedBranchPrelude() +
    "func f(c: in Bool): Greeter {\n  if c { Other(n = 1) } else { Other(n = 2) }\n}\n"
  assertTrue(hasDiagCode(parseCheck(same), "T0070"), "both branches Other: T0070 against Greeter")
}

test "expected type: no closed expectation keeps the bottom-up join (#7752)" {
  // A generic `T` is a wildcard to `typeEquiv`; checking branches against it
  // would accept anything, so the ordinary join (and its T0067) applies.
  val gen = expectedBranchPrelude() + "func f[T](c: in Bool, t: in T): T {\n  if c { 1 } else { \"s\" }\n}\n"
  assertTrue(hasDiagCode(parseCheck(gen), "T0067"), "generic T expectation: Int vs String still T0067")
  val unann = expectedBranchPrelude() +
    "func f(c: in Bool): Int {\n  val g = if c { En(n = 1) } else { Fr(n = 2) }\n  0\n}\n"
  assertTrue(hasDiagCode(parseCheck(unann), "T0067"), "unannotated val: no expectation, En vs Fr T0067")
}

test "expected type: adoption never widens a value or a nested generic argument (#7752, #7774)" {
  // A `Res[En, String]` VALUE is a different runtime instantiation from
  // `Res[Greeter, String]` on a target with reified generics, so it is not
  // adopted as one: it is converted where it flows in (D211).  The flow is
  // recorded for the conversion, and nothing is reported.
  val value = expectedBranchPrelude() +
    "func f(a: in Res[En, String]): Int {\n  val r: Res[Greeter, String] = a\n  useRes(r)\n}\n"
  val valueCr = parseCheck(value)
  assertEqualInt(countDiagCode(valueCr, "T0060"), 0, "a covariant value is accepted: " + diagCodesOf(valueCr))
  assertEqualInt(valueCr.symbols.covariantSites.count, 1, "and recorded for conversion")
  assertEqualInt(valueCr.symbols.covariantHelpers.count, 1, "with one conversion function")
  // A generic type argument (`Box[Greeter]`) is built from the argument's own
  // instantiation by codegen, so a construction is not adopted either, and
  // one whose other type argument nothing fixes cannot be converted.
  val nested = expectedBranchPrelude() +
    "func f(): Int {\n  val r: Res[Box[Greeter], String] = Ok2(value = Box(v = En(n = 1)))\n  0\n}\n"
  assertTrue(hasDiagCode(parseCheck(nested), "T0060"), "Ok2(Box[En]) is not a Res[Box[Greeter], String]")
  // A value of a closed nested type converts, the nested `Box` too.
  val closed = expectedBranchPrelude() +
    "func f(a: in Res[Box[En], String]): Int {\n  val r: Res[Box[Greeter], String] = a\n  0\n}\n"
  val closedCr = parseCheck(closed)
  assertEqualInt(countDiagCode(closedCr, "T0060"), 0, "a nested covariant value is accepted: " + diagCodesOf(closedCr))
  assertEqualInt(closedCr.symbols.covariantHelpers.count, 2, "one conversion function for Res and one for Box")
}

test "union case with an unknown named field is rejected (#7752)" {
  val src = expectedBranchPrelude() + "func f(): Res[Int, String] {\n  Err2(error = \"x\")\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0101"), "Err2 has no field 'error' (its field is 'err'): T0101")
  assertTrue(diagMessagesContain(cr, "'Err2' has no field 'error'"), "T0101 names the case and the field")
  val ok = expectedBranchPrelude() + "func f(): Res[Int, String] {\n  Err2(err = \"x\")\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "correctly named case field")
}

// #1488: a range subtype (`Int range 0 ..= 150`) is numeric and ordered when
// its underlying representation is, so arithmetic and comparison on a
// range-typed value type-check cleanly.  Before `isNumericType`/`isOrderedType`
// unwrapped `TyRefined`, `a + 1` / `a < 100` raised a spurious T0030/T0033.
test "range subtype arithmetic" {
  val src = "package P\nfunc f(a: in Int range 0 ..= 150): Bool {\n  val n = a + 1\n  a < 100\n}\n"
  assertEqualInt(
    diagCount(parseCheck(src)),
    0,
    "range-subtype: arithmetic and comparison on `Int range 0 ..= 150` are clean"
  )
}

// #1488 (B): a generic function's return type is instantiated from the
// argument types at the call site — `unwrapOr(o: Opt[T], d: T): T` called on an
// `Opt[Int]` returns `Int`, not the raw `TyParam("T")`.  A `String`-typed binding
// of the result must mismatch (T0060); were the return still `TyParam`, `typeEquiv`
// would treat it as a wildcard and the binding would pass silently.
test "generic return instantiated mismatch" {
  val src = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\ngeneric[T] func unwrapOr(o: in Opt[T], d: in T): T { d }\nfunc f(o: in Opt[Int]): Unit {\n  val s: String = unwrapOr(o, 0)\n}\n"
  assertTrue(
    hasDiagCode(parseCheck(src), "T0060"),
    "generic-return: unwrapOr(Opt[Int], Int) returns Int, mismatches String"
  )
}

// The complementary clean case: the instantiated `Int` return is usable in an
// `Int` comparison.  Were the return still `TyParam("T")`, `T < 0` would raise
// T0033 (comparison of `T` and `Int`).
test "generic return instantiated clean" {
  val src = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\ngeneric[T] func unwrapOr(o: in Opt[T], d: in T): T { d }\nfunc f(o: in Opt[Int]): Bool {\n  unwrapOr(o, 0) < 0\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "generic-return: instantiated Int return compares cleanly with Int")
}

// D331: a type parameter is rigid.  Inside a generic declaration `T` is equal
// only to itself, never to a concrete type or to another parameter.
test "a type parameter is not a concrete type" {
  val src = "package P\nfunc f[T](x: in T): Int {\n  val n: Int = x\n  n\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0060"), "rigid: val n: Int = x with x: T is T0060")
}

test "a type parameter does not satisfy a concrete parameter" {
  val src = "package P\nfunc take(i: in Int): Unit {\n}\nfunc f[T](x: in T): Unit {\n  take(x)\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "rigid: take(x) with x: T is T0043")
}

test "two distinct type parameters are not the same type" {
  val src = "package P\nfunc f[T, U](x: in T): U {\n  x\n}\n"
  assertTrue(errorCount(parseCheck(src)) > 0, "rigid: returning a T where a U is declared is rejected")
}

test "a type parameter is equal to itself and instantiates at a call" {
  val src = "package P\nfunc id[T](x: in T): T {\n  x\n}\nfunc g(): Int {\n  id(1)\n}\nfunc h[T](y: in T): T {\n  id(y)\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "rigid: identity over T and over Int is clean")
}

// An invariant of a generic type is checked in a scope whose parameters carry
// the type's binder; an explicit type argument in it resolves `T` against it.
test "a generic record invariant names the record's parameter" {
  val src = "package P\nfunc same[U](a: in U, b: in U): Bool {\n  true\n}\ngeneric[T] record H {\n  v: T\n  invariant: forall (k: Byte) { same[T](v, v) }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "owner: T in a record invariant resolves to the record's T")
}

// D337: a type parameter belongs to the declaration that binds it.  Two
// declarations that each bind a `T` do not share it.
test "same-named parameters of different binders are distinct" {
  val a = TyParam(name = "T", owner = "f")
  val b = TyParam(name = "T", owner = "g")
  assertFalse(typeEquiv(a, b), "owner: T of f is not T of g")
  assertTrue(typeEquiv(a, TyParam(name = "T", owner = "f")), "owner: T of f is T of f")
  assertFalse(typeEquiv(a, TyParam(name = "T", owner = "")), "owner: an empty owner is not a wildcard")
}

test "substitution by binder leaves an inner same-named parameter alone" {
  val outerT = TyParam(name = "T", owner = "Box")
  val innerT = TyParam(name = "T", owner = "Box.map")
  val names: List[String] = newList()
  names.add("T")
  val owners: List[String] = newList()
  owners.add("Box")
  val args: List[Type] = newList()
  args.add(TyPrim(pt = PtInt))
  assertTrue(
    typeEquiv(substituteTyParamsOwned(outerT, names, owners, args), TyPrim(pt = PtInt)),
    "owner: the outer T is replaced by its instantiation"
  )
  assertTrue(
    typeEquiv(substituteTyParamsOwned(innerT, names, owners, args), innerT),
    "owner: an inner T of another binder is left alone"
  )
  val both: List[Type] = newList()
  both.add(outerT)
  both.add(innerT)
  val mixed = TyTuple(elems = both)
  match substituteTyParamsOwned(mixed, names, owners, args) {
    case TyTuple(es) -> {
      assertTrue(typeEquiv(es[0], TyPrim(pt = PtInt)), "owner: tuple element of the outer binder is replaced")
      assertTrue(typeEquiv(es[1], innerT), "owner: tuple element of the inner binder is kept")
    }
    case _ -> assertTrue(false, "owner: a tuple stays a tuple")
  }
}

test "a generic function inside a generic call chain keeps its own parameter" {
  val src = "package P\nfunc id[T](x: in T): T {\n  x\n}\nfunc twice[T](x: in T): T {\n  id(id(x))\n}\nfunc rec[T](x: in T): T {\n  rec(x)\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "owner: T of twice flows through id[T] and back")
}

test "a method with its own parameter on a generic record" {
  val src = "package P\nrecord Box[T] {\n  value: T\n  func map[U](f: in (T) -> U): Box[U] {\n    Box(value = f(self.value))\n  }\n}\nfunc g(b: in Box[Int]): Box[String] {\n  b.map({ n -> \"x\" })\n}\n"
  assertEqualInt(errorCount(parseCheck(src)), 0, "owner: Box[T].map[U] instantiates T and U separately")
}

test "a method's own parameter is not replaced by a same-named receiver argument" {
  val src = "package P\nrecord Box[T] {\n  value: T\n  func pass[T](x: in T): T = x\n}\nfunc g(b: in Box[Int]): String {\n  b.pass(\"a\")\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "owner: Box[Int].pass[T] binds its own T to String")
}

test "an interface method's own parameter is not replaced by the impl's interface argument" {
  val src = "package P\ninterface Echo[T] {\n  func echo[T](x: in T): T\n}\nrecord R {}\nimpl Echo[Int] for R {\n  func echo[T](x: in T): T = x\n}\n"
  val cr = parseCheck(src)
  // T0217 (no impls of generic interfaces yet, #7791) is expected; the
  // signatures must still be compared under their own binders.
  assertTrue(countCodeIn(cr.diagnostics, "T0106") == 0, "owner: Echo[Int] keeps the method's T: " + diagCodesOf(cr))
}

// #2228: a generic that occurs in multiple parameter positions resolves
// consistently — `pick(a: T, b: T): T` called with two `Int`s returns `Int`,
// so a `String` binding mismatches (T0060).  (When the occurrences disagree the
// inference falls back to `TyError`; that case is already a T0043 at the
// argument check, so it needs no separate assertion here.)
test "generic multi occurrence consistent" {
  val src = "package P\ngeneric[T] func pick(a: in T, b: in T): T { a }\nfunc f(): Unit {\n  val s: String = pick(1, 2)\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0060"), "generic-multi: pick(Int, Int) returns Int, mismatches String")
}

// #1488 (A): `result` is a contextual keyword.  A user-declared local named
// `result` shadows the contract return-value reference, so its reads take the
// *binding's* type — not the enclosing function's return type.  Here `f`
// returns `Unit` but `result` holds a `String`; reading it into a `String`
// binding must be clean.  Before the fix, `result` typed as `Unit` (the return
// type), producing a spurious T0060.  Mirrors codegen, which already loads the
// `result` slot first (codegen.l:2833).
test "result local shadows keyword" {
  val src = "package P\nfunc f(): Unit {\n  val result = \"hi\"\n  val s: String = result\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "result-local: a `val result` shadows the return-value keyword")
}

// The same shadow with a value type distinct from the return type the other
// way: `f` returns `Int`, `result` holds a `String`, and assigning `result`
// into an `Int` binding must now mismatch (T0060) — proving the read takes the
// String binding type, not the Int return type (which would spuriously pass).
test "result local keeps binding type" {
  val src = "package P\nfunc f(): Int {\n  val result = \"hi\"\n  val n: Int = result\n  n\n}\n"
  assertTrue(
    hasDiagCode(parseCheck(src), "T0060"),
    "result-local: read takes the String binding type, not Int return type"
  )
}

test "val type mismatch" {
  val src = "package P\nfunc f(): Unit {\n  val x: Int = \"oops\"\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0060"), "val-mismatch: T0060 emitted")
}

// D081 / #1943: a value-position `unsafe { … }` block has the type of its
// trailing expression, not the universal `TyError`.  Distinguishing case: an
// `unsafe { 5 }` body (`Int`) in a `String`-returning function MUST mismatch
// (T0070) — were the block still `TyError`, it would unify silently.
test "unsafe block typed" {
  val bad = "package P\nfunc f(): String { unsafe { 5 } }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "unsafe-block: Int trailing expr mismatches String return")
  val ok = "package P\nfunc g(): Int { unsafe { 5 } }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "unsafe-block-ok: Int trailing expr matches Int return")
}

// A block whose final statement is `return` has type `Never` (bottom), so a
// function whose body block diverges does not false-mismatch its return type.
test "diverging block is never" {
  val src = "package P\nfunc f(): Int { unsafe { return 3 } }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "diverging-block: unsafe { return 3 } is Never, no mismatch")
}

// #1943: an `if`/`else` expression takes the unified type of its branches.
test "if branches unify" {
  val ok = "package P\nfunc f(c: in Bool): Int { if c { 1 } else { 2 } }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "if-unify: matching branches type as Int")
  val bad = "package P\nfunc f(c: in Bool): Int { if c { 1 } else { \"x\" } }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0067"), "if-mismatch: Int vs String branches rejected")
}

// An `if` without `else` is `Unit` — binding it to a typed `val` mismatches
// (were it still `TyError`, the binding would unify silently).
test "if without else is unit" {
  val src = "package P\nfunc f(c: in Bool): Unit {\n  val x: String = if c { \"x\" }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0060"), "if-no-else: Unit value mismatches a String val binding")
}

// A diverging branch (`return`) is `Never` and is absorbed — the `if` takes the
// other branch's type, so this is a clean `Int`.
test "if diverging branch absorbed" {
  val src = "package P\nfunc f(c: in Bool): Int { if c { 1 } else { return 0 } }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "if-diverge: else-return is Never, unifies to Int")
}

// When one branch produces no value (`Unit` — here a block ending in a `val`
// statement), the `if` is used statement-like: the branches need not agree and
// the result is `Unit`, so there is no spurious mismatch even though the other
// branch is `Int`.  (A statement-position `if c { x } else { stmt }` where `x`
// is a discarded non-`Unit` value is valid and pervasive — e.g. a branch ending
// in a value-returning call whose result is dropped.)
test "if unit branch no mismatch" {
  val src = "package P\nfunc f(c: in Bool): Unit {\n  if c { 1 } else { val x = 2 }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "if-unit-branch: Int-vs-Unit branches are not a mismatch")
}

// ─────────────────────────────────────────────────────────────────────────────
// #3362: `unifyBranchTypes`'s Unit absorption was position-blind — it
// collapsed an if/match to `Unit` whenever either branch was Unit-typed,
// regardless of whether the if/match's own value was actually consumed
// (value position) or discarded (statement position — the case the test
// directly above, and #3262/#3361's `try` analog further below, cover).  In
// value position a lone Unit branch beside a real value is now a genuine
// T0067 mismatch instead of a silent `Unit` collapse; statement position
// keeps the original lenient absorption unchanged.
// ─────────────────────────────────────────────────────────────────────────────
// Unannotated `val` has no declared type to check the initialiser against, so
// pre-#3362 this silently bound `x : Unit` with zero diagnostics.
test "if value position mixed unit rejected: unannotated val (#3362)" {
  val bad = "package P\nfunc f(c: in Bool): Unit {\n  val x = if c { 1 } else { () }\n}\n"
  assertTrue(
    hasDiagCode(parseCheck(bad), "T0067"),
    "if value-position: unannotated val with Int/Unit if branches now rejected"
  )
}

test "match value position mixed unit rejected: unannotated val (#3362)" {
  val bad = "package P\nfunc f(c: in Bool): Unit {\n  val x = match c { case true -> 1; case false -> () }\n}\n"
  assertTrue(
    hasDiagCode(parseCheck(bad), "T0067"),
    "match value-position: unannotated val with Int/Unit match arms now rejected"
  )
}

// The annotated-`val` form (the issue's own literal example) was already
// accidentally caught before #3362 — not via `unifyBranchTypes`, but via the
// separate strict `argSatisfiesParam` check (T0060) that ran after the
// (wrongly Unit-typed) if-expression was bound, since `Unit` doesn't satisfy
// a declared `Int`.  Post-#3362 the diagnostic source changes: the if itself
// now raises T0067 directly (value position), yielding `TyError` — which
// `argSatisfiesParam`'s `typeEquiv` treats as satisfying any declared type,
// so the old T0060 no longer additionally fires.  Pinned here (asserting the
// new T0067, and that T0060 does NOT double up) so a future refactor cannot
// silently regress this back to leniency, and to confirm #3362's fix does
// not merely re-derive an already-working path under a different code.
test "if value position mixed unit rejected: annotated val (#3362)" {
  val bad = "package P\nfunc f(c: in Bool): Unit {\n  val x: Int = if c { 42 } else { () }\n}\n"
  val cr = parseCheck(bad)
  assertTrue(
    hasDiagCode(cr, "T0067"),
    "if value-position: annotated val with Int/Unit branches rejected by the if itself (T0067)"
  )
  assertTrue(
    not hasDiagCode(cr, "T0060"),
    "if value-position: T0067 alone — TyError satisfies argSatisfiesParam, no redundant T0060"
  )
}

// The sharper #3362 case: a function's trailing-expression return silently
// skipped its own T0070 check whenever the *inferred* body type happened to
// be `Unit` — comparing the body against itself instead of against the
// declared return type.  Fixing `checkFunctionBody`'s guard alone would still
// leave this uncaught without also fixing `unifyBranchTypes`: the if/match
// itself must raise a diagnostic before the (now-unconditional) T0070 check
// ever runs, and a mismatched-branch if/match unifies to the `TyError`
// universal absorber, which `typeAssignable` accepts against any declared
// return type (`typeEquiv` treats `TyError` as equivalent to everything,
// #2099) — so T0067 alone is the diagnostic here, not a redundant T0070.
test "if trailing return mixed unit rejected (#3362)" {
  val bad = "package P\nfunc f(c: in Bool): Int {\n  if c { 42 } else { () }\n}\n"
  val cr = parseCheck(bad)
  assertTrue(hasDiagCode(cr, "T0067"), "if trailing-return: Int/Unit branches now rejected with T0067")
  assertTrue(
    not hasDiagCode(cr, "T0070"),
    "if trailing-return: T0067 alone — TyError absorbs into the declared Int return, no redundant T0070"
  )
}

test "match trailing return mixed unit rejected (#3362)" {
  val bad = "package P\nfunc f(c: in Bool): Int {\n  match c { case true -> 42; case false -> () }\n}\n"
  val cr = parseCheck(bad)
  assertTrue(hasDiagCode(cr, "T0067"), "match trailing-return: Int/Unit arms now rejected with T0067")
  assertTrue(not hasDiagCode(cr, "T0070"), "match trailing-return: T0067 alone, no redundant T0070")
}

// Statement-position regression guards: an if/match whose value is discarded
// must stay exactly as lenient as before #3362, whether both branches are
// Unit or one branch is a discarded non-Unit value.
test "if statement position both unit accepted (#3362)" {
  val ok = "package P\nfunc consume(n: in Int): Unit {}\nfunc f(c: in Bool): Unit {\n  if c { consume(1) } else { consume(2) }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "if statement-position: both-Unit branches stay clean")
}

test "match statement position both unit accepted (#3362)" {
  val ok = "package P\nfunc consume(n: in Int): Unit {}\nfunc f(c: in Bool): Unit {\n  match c { case true -> consume(1); case false -> consume(2) }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "match statement-position: both-Unit arms stay clean")
}

test "if statement position unit vs value accepted (#3362)" {
  val ok = "package P\nfunc f(c: in Bool): Unit {\n  if c { 1 } else { () }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "if statement-position: Int-vs-Unit branches stay clean when discarded")
}

test "match statement position unit vs value accepted (#3362)" {
  val ok = "package P\nfunc f(c: in Bool): Unit {\n  match c { case true -> 1; case false -> () }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "match statement-position: Int-vs-Unit arms stay clean when discarded")
}

// #6730: an else-less `if` always yields Unit regardless of its then-branch,
// even when the whole else-less `if` sits in value position (e.g. as the
// initializer of a `val`). The then-branch's own value is provably
// discarded either way, so a nested if/else inside it must be typed
// leniently (statement position), not spuriously rejected as if the outer
// `if`'s value position propagated all the way down.
test "else-less if in value position types its then-branch leniently (#6730)" {
  val ok = "package P\nfunc f(c: in Bool, d: in Bool): Unit {\n  val x = if c { if d { 1 } else { () } }\n}\n"
  assertEqualInt(
    diagCount(parseCheck(ok)),
    0,
    "else-less if: nested if/else Int-vs-Unit mismatch stays clean when the outer if has no else"
  )
}

test "else-less if with a genuinely bad nested match statement stays clean too (#6730)" {
  val ok = "package P\nfunc f(c: in Bool, d: in Bool): Unit {\n  val x = if c { match d { case true -> 1; case false -> () } }\n}\n"
  assertEqualInt(
    diagCount(parseCheck(ok)),
    0,
    "else-less if: nested match Int-vs-Unit mismatch stays clean when the outer if has no else"
  )
}

// #2127/#2129: a bare UpperCamelCase member-call receiver may name a package
// through an import alias that survived rewriting (`Str.substring(...)` for
// `import Std.String as Str`), so an alias receiver is not T0020; one that
// names no declaration, package, alias or generic parameter at all is, since
// no backend can resolve it either (docs/70 §5.3, D280).
test "uppercase module receiver lenient only when it names something" {
  val unknown = "package P\nfunc f(): Int { Foo.bar() }\n"
  assertTrue(hasDiagCode(parseCheck(unknown), "T0020"), "upper-receiver: unresolved `Foo.bar()` is T0020")
  val aliased = "package P\nimport Std.String as Str\nfunc f(): Int { Str.bar() }\n"
  assertTrue(not hasDiagCode(parseCheck(aliased), "T0020"), "upper-receiver: an import alias receiver is not T0020")
  val prim = "package P\nfunc f(k: in Int): Int { Int.shl(k, 2) }\n"
  assertTrue(not hasDiagCode(parseCheck(prim), "T0020"), "upper-receiver: a primitive type receiver is not T0020")
}

// … but a lowercase receiver is a value, so a typo still surfaces its T0020 —
// the leniency must not swallow real unknown-name errors.
test "lowercase receiver still errors" {
  val src = "package P\nfunc f(): Int { stirng.bar() }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0020"), "lower-receiver: typo'd `stirng.bar()` still errors T0020")
}

// #1901: numeric/character conversion methods are typed as their target
// primitive, not the universal `TyError` unifier.  The distinguishing case:
// a `.toLong()` body in an `Int`-returning function MUST mismatch (T0070) —
// were the conversion still `TyError`, it would unify with `Int` and slip
// through silently.
test "conv method typed as target" {
  val src = "package P\nfunc f(x: in Int): Int { x.toLong() }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "conv-target: Int body of Long conversion is a mismatch")
}

test "conv method widening accepted" {
  val src = "package P\nfunc f(x: in Int): Long { x.toLong() }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "conv-widen: Int.toLong() in a Long context type-checks")
}

test "conv method narrowing accepted" {
  val src = "package P\nfunc g(x: in Long): Int { x.toInt() }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "conv-narrow: Long.toInt() in an Int context type-checks")
}

test "conv method on non numeric rejected" {
  val src = "package P\nfunc f(s: in String): Int { s.toInt() }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0103"), "conv-nonnumeric: String.toInt() rejected with T0103")
}

// #1901 part B: an index expression `recv[i]` carries the receiver's element
// type, not the universal `TyError`.  Distinguishing case: a `slice[Byte]`
// element returned where `Char` is expected MUST mismatch (T0070) — `Byte`
// does not widen to `Char` — whereas `TyError` would have unified silently.
test "index byte element typed" {
  val src = "package P\nfunc f(a: in slice[Byte]): Char { a[0] }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "index-byte: slice[Byte] element is Byte, mismatches Char return")
}

// A returned value initialises the result, so it widens along the lossless
// chains like any initialiser (docs/01 §4.1, #7805).
test "return widens along the lossless chains" {
  val ok = "package P\nfunc f(u: in UInt): ULong { return u }\nfunc g(u: in UInt): ULong { u }\nfunc h(b: in Byte): Int = b\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "return-widen: UInt/Byte widen at return and body value")
  val cross = "package P\nfunc f(i: in Int): ULong { return i }\n"
  assertTrue(hasDiagCode(parseCheck(cross), "T0065"), "return-widen: Int does not widen to ULong")
}

test "slice literal elements widen to the expected element type" {
  val ok = "package P\nfunc f(u: in UInt): slice[ULong] { val xs: slice[ULong] = [u, 1u64]\n xs }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "slice-widen: UInt element in a slice[ULong] literal")
  val bad = "package P\nfunc f(i: in Int): slice[ULong] { val xs: slice[ULong] = [i]\n xs }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0041"), "slice-widen: Int element rejected in a slice[ULong] literal")
}

test "toULong applies only to the unsigned chain" {
  val ok = "package P\nfunc f(u: in UInt, b: in Byte): ULong { u.toULong() + b.toULong() }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "toULong: UInt and Byte receivers")
  val bad = "package P\nfunc f(i: in Int): ULong { i.toULong() }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0103"), "toULong: Int receiver rejected with T0103")
}

test "toUInt applies only to Byte and UInt (#7812)" {
  val ok = "package P\nfunc f(u: in UInt, b: in Byte): UInt { u.toUInt() + b.toUInt() }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "toUInt: UInt and Byte receivers")
  val badI = "package P\nfunc f(i: in Int): UInt { i.toUInt() }\n"
  assertTrue(hasDiagCode(parseCheck(badI), "T0103"), "toUInt: Int receiver rejected with T0103")
  val badL = "package P\nfunc f(l: in ULong): UInt { l.toUInt() }\n"
  assertTrue(hasDiagCode(parseCheck(badL), "T0103"), "toUInt: ULong receiver (a narrowing) rejected with T0103")
}

// #7812: an operand whose checked type is `UInt`/`ULong`, at a position whose
// lowering depends on signedness, is a conversion site (the identity
// `.toUInt()`/`.toULong()`); a suffixed literal already says so, and a signed
// operand or a sign-independent position records nothing.
test "unsigned operands at signedness-sensitive positions are conversion sites (#7812)" {
  val src = "package P\nrecord H {\n  v: ULong\n  u: UInt\n}\nfunc f(h: in H): Bool {\n  println(h.v)\n  println(\"\${h.u}\")\n  h.v > 1u64 and h.u / 2u32 == 1u32\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "unsigned operands type-check")
  assertEqualInt(cr.symbols.argConversionSites.count, 4, "println arg, interpolated segment, > operand and / operand")
  val signed = parseCheck(
    "package P\nrecord H {\n  v: Long\n  u: ULong\n}\nfunc f(h: in H): Bool {\n  println(h.v)\n  h.v > 1 and h.u == 2u64 and h.u + h.u == 4u64\n}\n"
  )
  assertEqualInt(diagCount(signed), 0, "signed and sign-independent operands type-check")
  assertEqualInt(signed.symbols.argConversionSites.count, 0, "no site for a signed operand, ==, or +")
}

// The methods of the conversion sites `cr` recorded, comma-separated.
func conversionMethodsOf(cr: in CheckResult): String {
  val ms: List[String] = newList()
  for k in mapKeys(cr.symbols.argConversionSites) {
    match mapGet(cr.symbols.argConversionSites, k) {
      case Some(site) -> ms.add(site.method)
      case None -> ()
    }
  }
  Str.joinList(",", ms)
}

// #7841: an unsuffixed literal assigned or compound-assigned to a `Byte`,
// `UInt` or `ULong` takes the target's type, as at a binding, and is given
// its suffix; one that does not fit is T0015, not a type mismatch.
test "an unsuffixed literal takes the type of an assignment target (#7841)" {
  for ty in ["Byte", "UInt", "ULong", "Int", "Long"] {
    for op in ["=", "+=", "-=", "*=", "/=", "%="] {
      val src = "package P\nfunc f(x0: in " + ty + "): " + ty + " {\n  var x = x0\n  x " + op + " 7\n  x\n}\n"
      val cr = parseCheck(src)
      assertEqualInt(diagCount(cr), 0, ty + " x " + op + " 7: " + diagCodesOf(cr))
    }
  }
  val u = parseCheck("package P\nfunc f(): UInt {\n  var x: UInt = 10u32\n  x %= 7\n  x\n}\n")
  assertEqualInt(diagCount(u), 0, "UInt %= 7: " + diagCodesOf(u))
  assertEqualInt(u.symbols.argConversionSites.count, 1, "the literal takes the u32 suffix")
  assertEqual(conversionMethodsOf(u), intLiteralSiteMethod(U32), "u32 literal site")
  val b = parseCheck("package P\nfunc f(): Byte {\n  var x: Byte = 1u8\n  x += 200\n  x = 255\n  x\n}\n")
  assertEqualInt(diagCount(b), 0, "Byte += 200 and = 255: " + diagCodesOf(b))
  assertEqual(conversionMethodsOf(b), intLiteralSiteMethod(U8) + "," + intLiteralSiteMethod(U8), "u8 literal sites")
  val ul = parseCheck("package P\nfunc f(): ULong {\n  var x: ULong = 1u64\n  x *= 3000000000\n  x\n}\n")
  assertEqualInt(diagCount(ul), 0, "ULong *= 3000000000: " + diagCodesOf(ul))
  assertEqual(conversionMethodsOf(ul), intLiteralSiteMethod(U64), "u64 literal site")
  val neg = parseCheck("package P\nfunc f(): UInt {\n  var x: UInt = 1u32\n  x += -1\n  x\n}\n")
  assertEqualInt(countDiagCode(neg, "T0015"), 1, "UInt += -1: " + diagCodesOf(neg))
  assertEqualInt(countDiagCode(neg, "T0063"), 0, "an out-of-range literal is not also a type mismatch")
  assertTrue(diagMessagesContain(neg, "literal -1 is out of range for type UInt"), "message")
  val big = parseCheck("package P\nfunc f(): Byte {\n  var x: Byte = 1u8\n  x = 256\n  x\n}\n")
  assertEqualInt(countDiagCode(big, "T0015"), 1, "Byte = 256: " + diagCodesOf(big))
  val binds = parseCheck(
    "package P\nfunc f(): ULong {\n  val a: UInt = 7\n  val b: Byte = 255\n  val c: ULong = 9\n  c + a.toULong() + b.toULong()\n}\n"
  )
  assertEqualInt(diagCount(binds), 0, "annotated bindings: " + diagCodesOf(binds))
  val badBind = parseCheck("package P\nfunc f(): UInt {\n  val a: UInt = -7\n  a\n}\n")
  assertEqualInt(countDiagCode(badBind, "T0015"), 1, "val a: UInt = -7: " + diagCodesOf(badBind))
  val badNeg = parseCheck("package P\nfunc f(): Byte {\n  val a: Byte = -200\n  a\n}\n")
  assertEqualInt(
    countDiagCode(badNeg, "T0015"),
    1,
    "a negated literal outside the type is still T0015 (D881): " + diagCodesOf(badNeg)
  )
  val floatNeg = parseCheck("package P\nfunc f(): Float {\n  val n: Float = -0.1\n  n\n}\n")
  assertEqualInt(
    diagCount(floatNeg),
    0,
    "a negated Float literal under a Float expectation (D881): " + diagCodesOf(floatNeg)
  )
  val arg = parseCheck("package P\nfunc g(u: in UInt): UInt { u }\nfunc f(): UInt { g(7) }\n")
  assertEqualInt(diagCount(arg), 0, "an argument: " + diagCodesOf(arg))
}

// #7842: a literal or range pattern against a `UInt`/`ULong`/`Byte`
// scrutinee is typed against it: an unsuffixed literal or bound takes its
// suffix, a bound of another shape is an unsigned operand, and a literal the
// type cannot hold is T0015.
test "literal and range patterns take an unsigned scrutinee's type (#7842)" {
  val lit = parseCheck(
    "package P\nfunc f(x: in UInt): Int {\n  match x {\n    case 4000000000 -> 1\n    case 3000000000 ..= 3999999999 -> 2\n    case _ -> 3\n  }\n}\n"
  )
  assertEqualInt(diagCount(lit), 0, "UInt patterns: " + diagCodesOf(lit))
  assertEqualInt(lit.symbols.argConversionSites.count, 3, "the literal and both bounds take the u32 suffix")
  assertEqual(
    conversionMethodsOf(lit),
    intLiteralSiteMethod(U32) + "," + intLiteralSiteMethod(U32) + "," + intLiteralSiteMethod(U32),
    "u32 sites"
  )
  val nested = parseCheck(
    "package P\nunion Opt {\n  case Has(n: ULong)\n  case Empty\n}\nfunc f(x: in Opt): Int {\n  match x {\n    case Has(0 ..= 9) -> 1\n    case Has(10) -> 2\n    case _ -> 3\n  }\n}\n"
  )
  assertEqualInt(diagCount(nested), 0, "nested ULong patterns: " + diagCodesOf(nested))
  assertEqualInt(nested.symbols.argConversionSites.count, 3, "nested literal and bounds take the u64 suffix")
  val constBound = parseCheck(
    "package P\nval Hi: UInt = 4000000000u32\nfunc f(x: in UInt): Int {\n  match x {\n    case 1u32 ..= Hi -> 1\n    case _ -> 2\n  }\n}\n"
  )
  assertEqualInt(diagCount(constBound), 0, "a named bound: " + diagCodesOf(constBound))
  assertEqual(conversionMethodsOf(constBound), "toUInt", "a UInt bound of another shape is an unsigned operand")
  val neg = parseCheck(
    "package P\nfunc f(x: in UInt): Int {\n  match x {\n    case -1 -> 1\n    case -5 ..= 3 -> 2\n    case _ -> 3\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(neg, "T0015"), 2, "a negative literal and bound: " + diagCodesOf(neg))
  val byte = parseCheck(
    "package P\nfunc f(x: in Byte): Int {\n  match x {\n    case 200 ..= 255 -> 1\n    case 256 -> 2\n    case _ -> 3\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(byte, "T0015"), 1, "a Byte pattern of 256: " + diagCodesOf(byte))
  val signed = parseCheck(
    "package P\nfunc f(x: in Int): Int {\n  match x {\n    case -1 -> 1\n    case 0 ..= 9 -> 2\n    case _ -> 3\n  }\n}\n"
  )
  assertEqualInt(diagCount(signed), 0, "signed patterns: " + diagCodesOf(signed))
  assertEqualInt(signed.symbols.argConversionSites.count, 0, "no site for a signed scrutinee")
}

// A scalar given to a generic constructor or a tuple element widens to the
// slot the expected type fixes (docs/01 §4.1, #7813); an existing container
// value does not: `Opt[UInt]` and `Opt[ULong]` stay distinct types.
test "generic constructor arguments and tuple elements widen" {
  val ok = "package P\nunion Opt[T] { case Has(value: T); case Gone }\n" + "func f(u: in UInt, i: in Int): Unit {\n" +
    "  val a: Opt[ULong] = Has(u)\n  val b: (ULong, Int) = (u, 1)\n  val c: Opt[(Long, Int)] = Has((i, 1))\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "ctor-widen: Has(u), (u, 1) and Has((i, 1)) widen")
  val cross = "package P\nunion Opt[T] { case Has(value: T); case Gone }\n" +
    "func f(i: in Int): Unit { val a: Opt[ULong] = Has(i) }\n"
  assertTrue(hasDiagCode(parseCheck(cross), "T0060"), "ctor-widen: Int does not widen to ULong")
}

test "an existing container value does not widen" {
  val src = "package P\nunion Opt[T] { case Has(value: T); case Gone }\n" +
    "func f(o: in Opt[UInt], t: in (UInt, Int)): Unit {\n" +
    "  val p: Opt[ULong] = o\n  val q: (ULong, Int) = t\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 2, "container-widen: both bindings rejected")
  assertTrue(hasDiagCode(cr, "T0060"), "container-widen: T0060")
  assertTrue(
    diagMessagesContain(cr, "not the contents of an existing Opt[UInt] value"),
    "container-widen: the hint names the existing value"
  )
  assertTrue(
    diagMessagesContain(cr, "converted explicitly with .toULong()"),
    "container-widen: the hint names the conversion"
  )
}

test "index byte with conversion accepted" {
  val src = "package P\nfunc f(a: in slice[Byte]): Int { a[0].toInt() }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "index-byte-conv: a[0].toInt() type-checks to Int")
}

// String indexing yields `Char`; a `Char` in a `Char`-returning function is
// clean, but in an `Int`-returning function it mismatches.
test "index string element is char" {
  val ok = "package P\nfunc f(s: in String): Char { s[0] }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "index-string-char: s[0] is Char")
  val bad = "package P\nfunc g(s: in String): Int { s[0] }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "index-string-int: Char element mismatches Int return")
}

test "return without value error" {
  val src = "package P\nfunc f(): Int { return }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0064"), "ret-novalue: T0064 emitted")
}

test "range subtype valid" {
  val src = "package P\ntype Age = Int range 0 ..= 150\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "range-valid: no diagnostics")
  assertTrue(symCount(cr) > 0, "range-valid: symbol registered")
}

test "range subtype empty bounds" {
  val src = "package P\ntype Bad = Int range 10 ..= 5\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0090"), "range-empty: T0090 emitted")
}

// #6836: `checkClosed`/`checkClosedFloat`'s `sym` parameter used to do
// double duty as both the diagnostic's display string and the empty-
// bounds predicate selector (`if sym == "..=" {...} else if sym ==
// "..<" {...} else { false }`). Once the formatter's `bareDotDot` field
// (#2280) let a range subtype's `..</..` spelling reach this check as
// `sym == ".."`, that matched neither branch and silently skipped the
// check for the bare-`..` spelling specifically — only `..=` and `..<`
// were covered by the test above, so the gap went unnoticed. Both
// half-open spellings (and a float-backed range) must report T0090
// identically, since the grammar defines them as synonyms.
test "range subtype empty bounds for explicit '..<' spelling" {
  val src = "package P\ntype Bad = Int range 5 ..< 5\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0090"), "range-empty (..<): T0090 emitted")
}

test "range subtype empty bounds for bare '..' spelling (#6836)" {
  val src = "package P\ntype Bad = Int range 5 .. 5\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0090"), "range-empty (bare ..): T0090 emitted")
}

test "range subtype empty bounds for a float-backed bare '..' spelling (#6836)" {
  val src = "package P\ntype Bad = Float range 1.0 .. 1.0\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0090"), "range-empty (float, bare ..): T0090 emitted")
}

// #6661 residual (D-progress-840): `Short`/`UShort`/`UByte` are not real
// Lyric surface types (no `PrimType` case, absent from docs/01 §2.1's
// primitive table) — `isNumericPrimitiveName` used to wrongly admit them,
// so a range subtype declared over one type-checked cleanly and then
// crashed the JVM backend (`Jvm.Lowering.jvmVerifierTypeOfUnderlying`'s
// defense-in-depth panic) instead of failing at compile time. These three
// must now be rejected with T0091, exactly like any other non-numeric
// underlying type.
test "range subtype over UShort rejected (#6661)" {
  val src = "package P\ntype Small = UShort range 0 ..= 100\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0091"), "range-ushort: T0091 emitted, not silently accepted")
}

test "range subtype over UByte rejected (#6661)" {
  val src = "package P\ntype Small = UByte range 0 ..= 100\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0091"), "range-ubyte: T0091 emitted, not silently accepted")
}

test "range subtype over Short rejected (#6661)" {
  val src = "package P\ntype Small = Short range 0 ..= 100\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0091"), "range-short: T0091 emitted, not silently accepted")
}

test "where clause unknown param" {
  val src = "package P\nfunc f[T](x: in T): T where Z: Add { x }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0050"), "where-unknown: T0050 emitted")
}

test "arithmetic type mismatch" {
  // Adding Int and Bool — should produce T0031.
  val src = "package P\nfunc f(x: in Int, b: in Bool): Int { x + b }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0031"), "arith-mismatch: T0031 emitted")
}

test "unknown name" {
  val src = "package P\nfunc f(): Int { noSuchName }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "unknown-name: T0020 emitted")
}

// A `pub alias X = Y` type-alias re-export used in type position must
// resolve to its target (the stdlib's `pub alias Random =
// Std.RandomHost.Random` re-export pattern).  Before the resolver
// followed aliases, the alias symbol carried no SymbolId and produced a
// spurious T0013 "'X' is not a type".
test "type alias resolves" {
  val src = "package P\nrecord Foo { x: Int }\nalias Bar = Foo\nfunc f(b: in Bar): Int { b.x }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0013"), "alias-resolve: no T0013 for aliased type")
  assertTrue(not hasDiagCode(cr, "T0010"), "alias-resolve: no T0010 for aliased type")
  assertEqualInt(diagCount(cr), 0, "alias-resolve: clean type-check")
}

// A multi-hop alias chain (`alias B = Foo`, `alias C = B`) must resolve
// through every hop to the concrete target.
test "type alias chain resolves" {
  val src = "package P\nrecord Foo { x: Int }\nalias B = Foo\nalias C = B\nfunc f(c: in C): Int { c.x }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "alias-chain: clean type-check")
}

// An alias to a generic type instantiation (the `TGenericApp` branch of
// resolveAliasRhs) must resolve to the underlying generic type.
test "type alias to generic resolves" {
  val src = "package P\nrecord Box[T] { value: T }\nalias IntBox = Box[Int]\nfunc f(b: in IntBox): Int { 0 }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0013"), "alias-generic: no T0013")
  assertTrue(not hasDiagCode(cr, "T0017"), "alias-generic: no spurious cycle")
}

// A mutual alias cycle (`alias A = B`, `alias B = A`) must be rejected with
// a clean T0017 diagnostic, not recurse to a stack overflow (#2607).
test "cyclic type alias rejected" {
  val src = "package P\nalias A = B\nalias B = A\nfunc f(a: in A): Int { 0 }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0017"), "alias-cycle: T0017 emitted")
}

// A cycle between another package's aliases is a T0017 at the use, and the
// checker returns to the using package's scope, so a later bare name of that
// package still resolves (#8894).
test "cyclic imported alias is rejected and leaves the caller's scope" {
  val lib = parse("package Lib\npub alias A = B\npub alias B = A\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val src = "package App\nimport Lib\nrecord Mine { n: Int }\nfunc f(a: in A): Int { 0 }\nfunc g(m: in Mine): Int { m.n }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0017"), "imported alias cycle: T0017 emitted")
  assertTrue(not hasDiagCode(cr, "T0010"), "the caller's own type still resolves")
}

// #6418: a diagnostic on an aliased annotation must name the alias the user
// wrote, not just its resolved underlying type. Covers the two "free"
// (no signature-registry plumbing needed) wiring points: a function's
// declared return type (T0070, `checkFunctionBody`'s `fn.ret` + `sig.returnTy`
// co-located) and a local `val` binding's declared type (T0060, `LBVal`'s
// `te` + `declT` co-located). See `docs/03-decision-log.md` D-progress-765
// for the diagnostics covered vs. deferred (call-argument mismatches against
// a registered function signature stay unthreaded — `ResolvedParam` persists
// only `Type`, not the originating `TypeExpr`).
test "T0070 return-type mismatch names the alias the user wrote (#6418)" {
  val src = "package P\nalias Meters = Long\nfunc f(): Meters {\n  \"oops\"\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0070")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "T0070 message names the alias: " + m)
}

test "T0060 val-binding mismatch names the alias the user wrote (#6418)" {
  val src = "package P\nalias UserId = Int\nfunc f(): Unit {\n  val u: UserId = \"nope\"\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0060")
  assertTrue(Str.contains(m, "UserId (aka Int)"), "T0060 message names the alias: " + m)
}

test "multiple items no error" {
  val src = "package P\nrecord A { x: Int }\nrecord B { y: String }\nfunc f(a: in A): String { a.x }\n"
  val pr = parse(src)
  val cr = check(pr.file)
  // f returns String but a.x is Int — T0070 expected; records A and B are fine
  assertTrue(symCount(cr) >= 3, "multi: A, B, f all registered")
}

test "yield outside async" {
  // T0094: yield inside a non-async function body.
  val src = "package P\nfunc f(): Int {\n  yield 1\n  return 0\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0094"), "T0094: yield outside async emits diagnostic")
}

test "async generator flags" {
  // An async func with yield: isAsync=true, isGenerator=true, no T0094.
  val src = "package P\nasync func g(): Int {\n  yield 1\n  yield 2\n}\n"
  val cr = parseCheck(src)
  val noT0094 = not hasDiagCode(cr, "T0094")
  assertTrue(noT0094, "async-gen: no T0094 for valid async generator")
  match mapGet(cr.sigs, "g") {
    case None -> assertTrue(false, "async-gen: sig 'g' not found")
    case Some(sig) -> {
      assertTrue(sig.isAsync, "async-gen: isAsync=true")
      assertTrue(sig.isGenerator, "async-gen: isGenerator=true")
    }
  }
}

test "hot annotation flag" {
  // @hot on a regular async func: isHot=true, isGenerator=false.
  val src = "package P\n@hot\nasync func h(): Int { return 42 }\n"
  val cr = parseCheck(src)
  match mapGet(cr.sigs, "h") {
    case None -> assertTrue(false, "hot: sig 'h' not found")
    case Some(sig) -> {
      assertTrue(sig.isHot, "hot: isHot=true")
      assertTrue(not sig.isGenerator, "hot: isGenerator=false")
    }
  }
}

test "qualified type resolves via import" {
  // `Lib.Point` in a type position should resolve to the same `Point`
  // type registered by checkWithImports — no T0014 "qualified type not
  // resolved".
  val libSrc = "package Lib\npub record Point { x: Int; y: Int }\n"
  val libPr = parse(libSrc)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    importedItems.add(libPr.file.items[i])
    i = i + 1
  }
  val src = "package App\nfunc f(p: Lib.Point): Int { 0 }\n"
  val pr = parse(src)
  val cr = checkWithImports(pr.file, importedItems)
  // Stronger than just `not hasDiagCode T0014` (#924): assert there
  // are no type-resolution diagnostics at all.  The previous form
  // would have passed even if a different type-resolution error
  // (T0010 / T0020 / T0050) had surfaced, masking a regression.
  assertTrue(not hasDiagCode(cr, "T0014"), "qualified-type-import: no T0014 for Lib.Point when Point is imported")
  assertTrue(not hasDiagCode(cr, "T0010"), "qualified-type-import: no T0010 unknown-type for Lib.Point")
  assertTrue(not hasDiagCode(cr, "T0020"), "qualified-type-import: no T0020 unknown-name for Lib.Point")
  assertTrue(not hasDiagCode(cr, "T0050"), "qualified-type-import: no T0050 generic-arity for Lib.Point")
}

// #1488: interface subtyping at argument positions — a value whose type `T`
// has `impl I for T` is accepted where parameter type is the interface `I`.
// `Hello` impls `Greeter`, so `useGreeter(Hello(...))` is clean.
test "interface subtyping accepted" {
  val src = "package P\npub interface Greeter {\n  func greet(): String\n}\nrecord Hello { name: String }\nimpl Greeter for Hello {\n  func greet(): String { \"hi\" }\n}\nfunc useGreeter(g: in Greeter): String { g.greet() }\nfunc f(): Unit {\n  val s = useGreeter(Hello(name = \"x\"))\n}\n"
  assertEqualInt(
    diagCount(parseCheck(src)),
    0,
    "interface-subtyping: Hello (impl Greeter) is accepted where Greeter is expected"
  )
}

// The subtyping is precise: a record that does NOT implement the interface is
// still rejected (T0043), so the relation isn't a blanket "any user type".
test "interface subtyping rejects non impl" {
  val src = "package P\npub interface Greeter {\n  func greet(): String\n}\nrecord Other { x: Int }\nfunc useGreeter(g: in Greeter): String { \"\" }\nfunc f(): Unit {\n  val s = useGreeter(Other(x = 1))\n}\n"
  assertTrue(
    hasDiagCode(parseCheck(src), "T0043"),
    "interface-subtyping: Other (no impl) is rejected where Greeter is expected"
  )
}

// #2303 soundness: conformance is keyed by `SymbolId`, not simple name.  `PkgA`
// and `PkgB` both declare a `Greeter` interface (distinct ids).  `Hello` impls
// `PkgA.Greeter` (the user imports `PkgA`), so passing it to `PkgB.wantB`, whose
// parameter is `PkgB.Greeter`, MUST still be rejected — a simple-name key would
// have wrongly accepted it.
test "interface subtyping cross package sound" {
  val pkgA = parse("package PkgA\npub interface Greeter {\n  func greet(): String\n}\n")
  val pkgB = parse(
    "package PkgB\npub interface Greeter {\n  func greet(): String\n}\npub func wantB(g: in Greeter): String { \"\" }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  // Only `wantB` is imported from PkgB, so the bare `Greeter` means PkgA's.
  val src = "package App\nimport PkgA\nimport PkgB.{wantB}\nrecord Hello { x: Int }\nimpl Greeter for Hello {\n  func greet(): String { \"hi\" }\n}\nfunc f(): Unit {\n  val s = wantB(Hello(x = 1))\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(
    hasDiagCode(cr, "T0043"),
    "interface-subtyping cross-package: impl of PkgA.Greeter does not satisfy a PkgB.Greeter parameter"
  )
}

// #8709: a selective import of one name of a package does not make its other
// names as near as a whole import of another package.  `Facade.{Cell}` lists
// only `Cell`, so the bare `Row` means `Host.Row` and is not ambiguous.
test "a selective import does not make the package's other names direct (#8709)" {
  val host = parse("package Host\npub record Row { v: Int }\n")
  val facade = parse("package Facade\npub record Cell { w: Int }\npub record Row { w: Int }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Host",
      items = host.file.items,
      imports = collectImportNames(host.file.imports),
      wholeImports = collectWholeImportNames(host.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Facade",
      items = facade.file.items,
      imports = collectImportNames(facade.file.imports),
      wholeImports = collectWholeImportNames(facade.file.imports)
    )
  )
  val src = "package App\nimport Facade.{Cell}\nimport Host\nfunc f(c: in Cell): Int {\n  val r = Row(v = 1)\n  r.v + c.w\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(diagCount(cr), 0, "Row is Host's: no T0123, and v is Host.Row's field")
}

// A qualified call reaches a generic function of the named package.  The
// arity-keyed overload slots hold non-generic signatures only, so
// `Ui.Testing.findAll(...)` used to bind to another package's non-generic
// `findAll` of the same arity (found by the browser test for #7836).
test "qualified call binds to the named package's generic function" {
  val xml = parse(
    "package Xml\npub record Node { n: Int }\npub func findAll(node: in Node, name: in String): Node { node }\n"
  )
  val ui = parse(
    "package Ui.Testing\npub record Box[T] { v: T }\npub func findAll[M](v: in Box[M], k: in Int): Box[M] { v }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Xml",
      items = xml.file.items,
      imports = collectImportNames(xml.file.imports),
      wholeImports = collectWholeImportNames(xml.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Ui.Testing",
      items = ui.file.items,
      imports = collectImportNames(ui.file.imports),
      wholeImports = collectWholeImportNames(ui.file.imports)
    )
  )
  val srcs: List[String] = newList()
  srcs.add(
    "package App\nimport Xml\nimport Ui.Testing as UiTest\nimport Ui.Testing.{Box}\nfunc f(b: in Box[Int]): Int {\n  val x: Box[Int] = UiTest.findAll(b, 1)\n  x.v\n}\n"
  )
  srcs.add(
    "package App\nimport Xml\nimport Ui.Testing\nfunc f(b: in Box[Int]): Int {\n  val x: Box[Int] = Ui.Testing.findAll(b, 1)\n  x.v\n}\n"
  )
  for src in srcs {
    val cr = checkWithImportedPackages(pipePrepareForCheck(parse(src).file, false).file, packages)
    assertEqualInt(diagCount(cr), 0, "the generic Ui.Testing.findAll, not Xml.findAll")
  }
  val bad = "package App\nimport Xml\nimport Ui.Testing as UiTest\nimport Ui.Testing.{Box}\nfunc f(b: in Box[Int]): Int {\n  val x: Box[Int] = UiTest.findAll(b, \"one\")\n  x.v\n}\n"
  val badCr = checkWithImportedPackages(pipePrepareForCheck(parse(bad).file, false).file, packages)
  assertTrue(hasDiagCode(badCr, "T0043"), "a wrong argument is reported against Ui.Testing.findAll")
  assertTrue(
    diagMessageFor(badCr, "T0043").contains("parameter type Int"),
    "checked against the Int parameter, not Xml's"
  )
}

// #7512: the same mismatch written as a package-qualified call is reported
// too, against the named package's signature.
test "qualified call: impl of another package's same-named interface is T0043" {
  val pkgA = parse("package PkgA\npub interface Greeter {\n  func greet(): String\n}\n")
  val pkgB = parse(
    "package PkgB\npub interface Greeter {\n  func greet(): String\n}\npub func wantB(g: in Greeter): String { \"\" }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val bad = "package App\nimport PkgA\nimport PkgB\nrecord Hello { x: Int }\nimpl PkgA.Greeter for Hello {\n  func greet(): String { \"hi\" }\n}\nfunc f(): Unit {\n  val s = PkgB.wantB(Hello(x = 1))\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(pipePrepareForCheck(parse(bad).file, false).file, packages), "T0043"),
    "qualified call: impl of PkgA.Greeter does not satisfy a PkgB.Greeter parameter"
  )
  val ok = "package App\nimport PkgA\nimport PkgB\nrecord Hello { x: Int }\nimpl PkgB.Greeter for Hello {\n  func greet(): String { \"hi\" }\n}\nfunc f(): Unit {\n  val s = PkgB.wantB(Hello(x = 1))\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(pipePrepareForCheck(parse(ok).file, false).file, packages), "T0043"),
    0,
    "qualified call: impl of PkgB.Greeter satisfies the PkgB.Greeter parameter"
  )
}

// #6287: a PACKAGE-QUALIFIED union-case constructor honours its qualifier.
// PkgA and PkgB both export `union Signal` with a colliding case name `Ping`
// (different field shapes).  Before the fix, `PkgA.Ping(...)` resolved the
// bare last segment last-registered-wins — PkgB's case won despite the
// explicit qualifier, surfacing as a baffling `T0043 Signal vs Signal`.
test "qualified union case constructor honours package qualifier" {
  val pkgA = parse(
    "package PkgA\npub union Signal {\n  case Ping(code: Int)\n  case Halt\n}\npub func wantA(s: in Signal): Int { 0 }\n"
  )
  val pkgB = parse("package PkgB\npub union Signal {\n  case Ping(label: String)\n  case Halt\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  // Qualified to PkgA — must construct PkgA's Signal and satisfy wantA.
  val okSrc = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int {\n  wantA(PkgA.Ping(code = 7))\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc).file, packages)),
    0,
    "qualified ctor: PkgA.Ping resolves to PkgA's case despite PkgB's collision (registered later)"
  )
  // Qualified to PkgB — the constructed value's cases carry PkgB's field
  // types: binding Ping's String `label` into an Int-typed val must be
  // rejected.  (Not routed through `wantA`'s signature — the flat test
  // shim resolves sig param types leniently, so a cross-union arg check is
  // not enforceable here; the field type IS.)
  val errSrc = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int {\n  match PkgB.Ping(label = \"x\") {\n    case Ping(c) -> {\n      val x: Int = c\n      x\n    }\n    case Halt -> 0\n  }\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(errSrc).file, packages), "T0060"),
    "qualified ctor: PkgB.Ping constructs PkgB's Signal — its Ping binds a String, rejected by an Int val"
  )
  // And the same shape through PkgA stays clean (`code` is Int).
  val okSrc3 = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int {\n  match PkgA.Ping(code = 1) {\n    case Ping(c) -> {\n      val x: Int = c\n      x\n    }\n    case Halt -> 0\n  }\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc3).file, packages)),
    0,
    "qualified ctor: PkgA.Ping's Int field binds cleanly into an Int val"
  )
  // Union-name-qualified with a leading package — `PkgA.Signal.Ping(...)`.
  val okSrc2 = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int {\n  wantA(PkgA.Signal.Ping(code = 7))\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc2).file, packages)),
    0,
    "qualified ctor: PkgA.Signal.Ping resolves through the package-qualified parent union"
  )
}

// #6287 Phase B: a PACKAGE-QUALIFIED union-case PATTERN HEAD must have its
// qualifier validated against the SCRUTINEE's own union, not silently
// ignored.  PkgA and PkgB both export `union Signal` with a colliding case
// name `Ping` (different field shapes).  Before the fix,
// `unionCaseSymbolForScrutinee` extracted only the bare last segment
// ("Ping") and searched for whichever candidate's parent matched the
// scrutinee's own union — silently discarding an explicit (and here,
// WRONG) qualifier and binding the scrutinee's own field type, which then
// surfaced only as a baffling downstream type error at the bind site, not
// at the actual mis-qualified pattern.
test "qualified union case pattern head validates against the scrutinee's own union" {
  val pkgA = parse(
    "package PkgA\npub union Signal {\n  case Ping(code: Int)\n  case Halt\n}\npub func wantA(s: in Signal): Int { 0 }\n"
  )
  val pkgB = parse("package PkgB\npub union Signal {\n  case Ping(label: String)\n  case Halt\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  // A PkgA-typed scrutinee matched with an explicitly PkgB-qualified
  // pattern head must be rejected — PkgB never declares the union being
  // matched.
  val mismatchSrc = "package App\nimport PkgA\nimport PkgB\nfunc f(s: in PkgA.Signal): Int {\n  match s {\n    case PkgB.Ping(c) -> c\n    case Halt -> 0\n  }\n}\n"
  // #6540: EMatch runs both bindPatternTyped and checkConstRefPattern over
  // the same arm pattern; only bindPatternTyped's call should own the
  // T0122 emission, so it must fire EXACTLY ONCE per mismatched pattern
  // (a bare hasDiagCode existence check would miss a duplicate-emission
  // regression like #6540).
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(mismatchSrc).file, packages), "T0122"),
    1,
    "pattern qualifier mismatch: PkgB.Ping against a PkgA-typed scrutinee is rejected exactly once, not silently bound (#6540)"
  )
  // Correctly PkgA-qualified pattern head still resolves and binds the
  // real (Int) field type.
  val correctSrc = "package App\nimport PkgA\nimport PkgB\nfunc f(s: in PkgA.Signal): Int {\n  match s {\n    case PkgA.Ping(c) -> c\n    case Halt -> 0\n  }\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(correctSrc).file, packages)),
    0,
    "pattern qualifier match: PkgA.Ping against a PkgA-typed scrutinee resolves cleanly"
  )
  // A bare (unqualified) pattern head still resolves against the
  // scrutinee's own union, unaffected by the qualifier-validation guard
  // (the #6510/D-progress-785 behaviour this test does not change).
  val bareSrc = "package App\nimport PkgA\nimport PkgB\nfunc f(s: in PkgA.Signal): Int {\n  match s {\n    case Ping(c) -> c\n    case Halt -> 0\n  }\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(bareSrc).file, packages)),
    0,
    "pattern qualifier match: a bare Ping(c) still resolves against the scrutinee's own (PkgA) union"
  )
}

// #6519: a PACKAGE-QUALIFIED record constructor call validates its field
// argument types.  Before the fix, `constructorSymbolOf` only matched a
// single-segment `EPath` callee (`Type(...)`) — a qualified callee
// (`Pkg.Type(...)`, or the nested-`EMember` `Pkg.Sub.Type(...)` form)
// returned `None` unconditionally, so `inferConstruction` never found the
// record symbol and skipped its per-field T0104 check entirely, silently
// accepting a wrong-typed field argument for ANY qualified construction.
test "qualified record constructor validates field argument types" {
  val pkgR = parse("package PkgR\npub record Widget {\n  pub name: String\n  pub count: Int\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgR",
      items = pkgR.file.items,
      imports = collectImportNames(pkgR.file.imports),
      wholeImports = collectWholeImportNames(pkgR.file.imports)
    )
  )
  // Wrong-typed `name` field (Int where String is declared) through a
  // qualified constructor call must be rejected with T0104 — pre-fix this
  // fell through to the lenient generic call-type path and type-checked clean.
  val badSrc = "package App\nimport PkgR\nfunc f(): Unit {\n  val w = PkgR.Widget(name = 7, count = 1)\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(badSrc).file, packages), "T0104"),
    "qualified ctor: PkgR.Widget(name = 7, ...) rejects an Int argument for the String field 'name'"
  )
  // Correctly-typed qualified construction stays clean.
  val okSrc = "package App\nimport PkgR\nfunc f(): Unit {\n  val w = PkgR.Widget(name = \"ok\", count = 1)\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc).file, packages)),
    0,
    "qualified ctor: PkgR.Widget(name = \"ok\", ...) with correctly-typed fields is clean"
  )
}

// #1488 category D: two imported packages can export the same simple type name
// (`Std.Regex.RegexError` {TimedOut, InvalidPattern} vs `Std.RegexSafe.RegexError`
// {TimedOut, RegexBug}).  Through the flat `checkWithImports` shim, every
// imported symbol carries an empty origin package, so package-scoped resolution
// never engages and lookup is last-registered-wins (`symTableTryFindOne` scans
// the table backwards): the package whose items are spread last wins every
// reference to the shared name.  This test pins that flat-shim invariant — the
// scope-aware fix for the collision (D-progress-428) lives behind
// `checkWithImportedPackages` and is covered by
// `testScopedResolutionNoCrossPackageTypeCollision`.  Here, when `LibB`'s `E` is
// registered after `LibA`'s, a `match` over `E` is exhaustive against `LibB`'s
// cases (and `LibA`'s cases are unknown).
test "colliding type name last registered wins" {
  val libA = parse("package LibA\npub union E { case A1(x: Int) }\n")
  val libB = parse("package LibB\npub union E { case B1(x: Int)\n  case B2(y: Int) }\n")
  val importedItems: List[Item] = newList()
  var a = 0
  while a < libA.file.items.count {
    importedItems.add(libA.file.items[a])
    a = a + 1
  }
  var b = 0
  while b < libB.file.items.count {
    importedItems.add(libB.file.items[b])
    b = b + 1
  }
  // `E` resolves to LibB's (registered last); a match over its cases is clean.
  val okSrc = "package App\nfunc f(e: in E): Unit {\n  match e {\n    case B1(_) -> ()\n    case B2(_) -> ()\n  }\n}\n"
  assertEqualInt(
    diagCount(checkWithImports(parse(okSrc).file, importedItems)),
    0,
    "collision: E resolves to the last-registered (LibB) union; B1/B2 match is exhaustive"
  )
  // Matching LibA's `A1` is non-exhaustive against LibB's `E` (missing B1/B2).
  val badSrc = "package App\nfunc g(e: in E): Unit {\n  match e {\n    case A1(_) -> ()\n  }\n}\n"
  assertTrue(
    hasDiagCode(checkWithImports(parse(badSrc).file, importedItems), "T0016"),
    "collision: matching LibA's A1 is non-exhaustive against the last-registered E"
  )
}

// #1488 category C: two imported functions sharing a name and arity but
// differing in parameter type (the `Std.Char.toUpper(Char)` vs
// `Std.String.toUpper(String)` collision) must dispatch by argument type, not
// by first-in-wins.  `mk(String)` returns `Int`; `mk(Int)` returns `String`.
// A `String`-typed argument must select the `Int`-returning overload, so
// binding the call into an `Int` is clean and into a `String` mismatches.
test "overload dispatch by arg type" {
  val libSrc = "package Lib\npub func mk(s: in String): Int { 0 }\npub func mk(n: in Int): String { \"\" }\n"
  val libPr = parse(libSrc)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    importedItems.add(libPr.file.items[i])
    i = i + 1
  }
  // `mk("x")` selects `mk(String): Int`; the `Int` binding is clean.
  val okSrc = "package App\nfunc f(): Unit {\n  val n: Int = mk(\"x\")\n}\n"
  val okPr = parse(okSrc)
  assertEqualInt(
    diagCount(checkWithImports(okPr.file, importedItems)),
    0,
    "overload: mk(String) selects the Int-returning overload"
  )
  // `mk(7)` selects `mk(Int): String`; binding into `Int` must mismatch (T0060),
  // proving the *other* overload was chosen — a first-in-wins map would have
  // returned the same overload for both calls.
  val badSrc = "package App\nfunc f(): Unit {\n  val n: Int = mk(7)\n}\n"
  val badPr = parse(badSrc)
  assertTrue(
    hasDiagCode(checkWithImports(badPr.file, importedItems), "T0060"),
    "overload: mk(Int) selects the String-returning overload (mismatches Int)"
  )
}

test "qualified type unknown emits t0014" {
  // A qualified name whose last segment is not in scope should still
  // emit T0014, not resolve silently.
  val src = "package App\nfunc f(x: Unknown.Pkg.Blorp): Int { 0 }\n"
  val empty: List[Item] = newList()
  val pr = parse(src)
  val cr = checkWithImports(pr.file, empty)
  assertTrue(hasDiagCode(cr, "T0014"), "qualified-unknown: T0014 for Unknown.Pkg.Blorp not in scope")
}

test "qualified type misqualified resolves permissively" {
  // Interim Band 6 behaviour (docs/41 §9, #923): the multi-segment
  // resolver looks up only the LAST segment in the symbol table.
  // `Wrong.Prefix.Point` therefore resolves to the imported `Point`
  // even though the package prefix is wrong, because import-statement
  // resolution is deferred to Track A.  This test pins that
  // permissive behaviour so a future change to the resolver
  // surfaces here intentionally rather than silently flipping the
  // verdict for existing code.
  //
  // Once import resolution lands, replace `assertTrue(not ...)` with
  // `assertTrue(hasDiagCode(cr, "T0014"))` and tighten the test name
  // to `testQualifiedTypeMisqualifiedEmitsT0014`.
  val libSrc = "package Lib\npub record Point { x: Int; y: Int }\n"
  val libPr = parse(libSrc)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    importedItems.add(libPr.file.items[i])
    i = i + 1
  }
  val src = "package App\nfunc f(p: Wrong.Prefix.Point): Int { 0 }\n"
  val pr = parse(src)
  val cr = checkWithImports(pr.file, importedItems)
  assertTrue(
    not hasDiagCode(cr, "T0014"),
    "qualified-misqualified: last-segment lookup currently accepts Wrong.Prefix.Point when Point is imported (Band 6 interim — #923)"
  )
}

func testOpaqueConstructSamePackageWithDuplicateImportedSymbol(): Unit {
  // Regression test for same-package item shadowing in the typechecker.
  // When a package is compiled with imported stdlib items, the current file's
  // declarations appear after the imported items in the symbol table and
  // must therefore take precedence.
  val src = "package P\n" + "opaque type Secret { token: String }\n" +
    "func f(): Unit { val s = Secret(token = \"x\") }\n"
  val pr: ParseResult = parse(src)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < pr.file.items.count {
    importedItems.add(pr.file.items[i])
    i = i + 1
  }
  val cr = checkWithImports(pr.file, importedItems)
  assertTrue(not hasDiagCode(cr, "T0100"), "same-package opaque construction with duplicate imported symbol: no T0100")
}

// #425 item 6: T0031 ("arithmetic operands must have the same type")
// used to render user-defined types as `<#7>` because the renderer
// could not look up declared names.  After the fix, `TyUser` carries
// its declared name from the resolver and `renderType` surfaces it.
// We exercise this with a record type used in a typed-arithmetic
// mismatch (a Bool + Point pair).  T0031's payload must include the
// declared name "Point" rather than the synthetic `<#N>` placeholder.
test "ty user renders declared name" {
  val src = "package P\n" + "record Point { x: Int; y: Int }\n" + "func f(p: in Point, b: in Bool): Int { p + b }\n"
  val cr = parseCheck(src)
  // Pull every diagnostic message and assert at least one mentions
  // "Point" rather than the synthetic `<#…>`.
  var sawName = false
  var sawPlaceholder = false
  var i = 0
  while i < cr.diagnostics.count {
    val m = cr.diagnostics[i].message
    if Str.contains(m, "Point") {
      sawName = true
    }
    if Str.contains(m, "<#") {
      sawPlaceholder = true
    }
    i = i + 1
  }
  assertTrue(sawName, "TyUser render: 'Point' surfaces in a diagnostic")
  assertTrue(not sawPlaceholder, "TyUser render: no `<#…>` placeholder leaked to diagnostics")
}

// #425 item 5: a range bound of `-9223372036854775808` (Long.MinValue)
// must fold cleanly without T0093 (overflow during fold).  Before the
// fix the lexer rejected the inner literal as out-of-range and the
// fold returned FEOverflow; the lexer now stores 9223372036854775808
// as Long.MinValue's bit pattern and the fold recognises the
// PreNeg + literal pair as a single Long.MinValue unit.
test "range bound long min value folds" {
  val src = "package P\n" + "type Limit = Long range -9223372036854775808 ..= 0\n"
  val cr = parseCheck(src)
  // T0093 = "symbolic bound that cannot be folded" — must not fire.
  assertTrue(not hasDiagCode(cr, "T0093"), "Long.MinValue range bound folds without T0093")
  assertEqualInt(diagCount(cr), 0, "Long.MinValue range bound: no diagnostics at all")
}

test "first wins on import func collision" {
  // `addSigsFromItems` is called twice by `checkWithImports`: once
  // with `importedItems`, once with `file.items`.  On the bare name
  // key, first-wins means the imported signature pins the slot, and
  // a user-defined function with the same name + same arity does not
  // overwrite it.  The arity-qualified key (`name/<n>`) is still
  // distinct, so user overloads at a different arity register fine.
  //
  // This test pins both halves of that contract: (a) no
  // Dictionary.Add throw when the user redeclares an imported name
  // at the same arity (would have crashed the typechecker before the
  // first-wins guard); (b) a user overload at a different arity gets
  // its own arity-qualified slot and resolves cleanly.
  val libSrc = "package Lib\n" + "pub func collide(x: in Int): Int { x }\n"
  val libPr = parse(libSrc)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    importedItems.add(libPr.file.items[i])
    i = i + 1
  }
  // (a) same name + same arity: must not crash; check completes.
  val srcSame = "package App\n" + "func collide(x: in Int): Int { x + 1 }\n" + "func consume(): Int { collide(7) }\n"
  val prSame = parse(srcSame)
  val crSame = checkWithImports(prSame.file, importedItems)
  assertTrue(
    diagCount(crSame) == 0,
    "first-wins: same-name same-arity user redeclaration does not crash and emits no diagnostics"
  )

  // (b) same name + different arity: user overload registers on its
  // own arity-qualified key; both calls resolve.
  val srcDiff = "package App2\n" + "func collide(x: in Int, y: in Int): Int { x + y }\n" +
    "func consume(): Int { collide(7, 8) }\n"
  val prDiff = parse(srcDiff)
  val crDiff = checkWithImports(prDiff.file, importedItems)
  assertTrue(diagCount(crDiff) == 0, "first-wins: same-name different-arity user overload registers cleanly")
}

// #1482 (Band-1 foundation): the `Type` union now carries refinement
// (range) bounds via `TyRefined`, populated by the resolver for inline
// refined types (`Int range lo .. hi`).  A binding initialised with an
// integer literal outside those bounds is rejected with T0015.
test "inline refined in bounds" {
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 0 ..= 9 = 5\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0015"), "inline-range in-bounds: no T0015")
  assertEqualInt(diagCount(cr), 0, "inline-range in-bounds: clean")
}

test "inline refined above inclusive" {
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 0 ..= 9 = 10\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0015"), "inline-range above inclusive hi: T0015")
}

test "inline refined at inclusive hi" {
  // `..=` includes the upper endpoint, so 9 is in range.
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 0 ..= 9 = 9\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0015"), "inline-range at inclusive hi: no T0015")
}

test "inline refined half open excludes hi" {
  // `..` is half-open: 10 is excluded from `0 .. 10`.
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 0 .. 10 = 10\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0015"), "inline-range half-open excludes hi: T0015")
}

// #7839: a `ULong` bound or literal above Long.MaxValue is carried as a
// negative 64-bit pattern, so range checks on a `ULong` base order unsigned.
test "ulong range subtype bounds above Long max are ordered unsigned" {
  val ok = parseCheck("package P\ntype Big = ULong range 9223372036854775808u64 ..= 18446744073709551615u64\n")
  assertTrue(not hasDiagCode(ok, "T0090"), "ULong range above Long.Max: no T0090")
  val low = parseCheck("package P\ntype Wide = ULong range 0u64 ..= 18446744073709551615u64\n")
  assertTrue(not hasDiagCode(low, "T0090"), "ULong full range: no T0090")
  val bad = parseCheck("package P\ntype Bad = ULong range 18446744073709551615u64 ..= 9223372036854775808u64\n")
  assertTrue(hasDiagCode(bad, "T0090"), "ULong reversed range: T0090")
  assertTrue(
    diagMessagesContain(bad, "18446744073709551615 ..= 9223372036854775808"),
    "ULong reversed range: bounds shown unsigned"
  )
  val halfOpen = parseCheck("package P\ntype H = ULong range 18446744073709551615u64 ..< 18446744073709551615u64\n")
  assertTrue(hasDiagCode(halfOpen, "T0090"), "ULong empty half-open range: T0090")
}

test "ulong inline refined literal above Long max is ordered unsigned" {
  val inRange = parseCheck(
    "package P\nfunc f(): Unit {\n  val x: ULong range 0u64 ..= 18446744073709551615u64 = 18446744073709551614u64\n}\n"
  )
  assertTrue(not hasDiagCode(inRange, "T0015"), "ULong inline range: 2^64-2 in bounds")
  val above = parseCheck(
    "package P\nfunc f(): Unit {\n  val x: ULong range 0u64 ..= 10u64 = 18446744073709551615u64\n}\n"
  )
  assertTrue(hasDiagCode(above, "T0015"), "ULong inline range: 2^64-1 above 10")
  assertTrue(diagMessagesContain(above, "literal 18446744073709551615 "), "ULong inline range: literal shown unsigned")
  val below = parseCheck(
    "package P\nfunc f(): Unit {\n  val x: ULong range 9223372036854775808u64 ..= 18446744073709551615u64 = 5u64\n}\n"
  )
  assertTrue(hasDiagCode(below, "T0015"), "ULong inline range: 5 below 2^63")
  val plain = parseCheck("package P\nfunc f(): Unit {\n  val x: ULong = 18446744073709551615u64\n}\n")
  assertEqualInt(diagCount(plain), 0, "ULong max literal: clean")
}

// #7847: a signed suffix's minimum is written as a unary minus on the
// magnitude one past its maximum; the pair has the suffix's type.  `i8` is
// an `Int` literal: `Byte` is unsigned and cannot hold -128.
test "signed suffix minimums type as their suffix's type" {
  val src = "package P\nfunc f(): Unit {\n  val a: Int = -128i8\n  val b: Int = -32768i16\n  val c: Int = -2147483648i32\n  val d: Long = -9223372036854775808i64\n  val e: Int = -0x8000_0000i32\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "signed minimums: clean")
}

test "i8 literals are Int not Byte" {
  val asInt = parseCheck("package P\nfunc f(): Int {\n  127i8\n}\n")
  assertEqualInt(diagCount(asInt), 0, "127i8 returned as Int: clean")
  val asByte = parseCheck("package P\nfunc f(): Unit {\n  val b: Byte = 1i8\n}\n")
  assertTrue(diagCount(asByte) > 0, "1i8 bound to Byte: rejected (no implicit narrowing)")
  val u8Byte = parseCheck("package P\nfunc f(): Unit {\n  val b: Byte = 255u8\n}\n")
  assertEqualInt(diagCount(u8Byte), 0, "255u8 bound to Byte: clean")
}

// #7346: an unsuffixed literal outside Int's range is not an Int.
test "int literal out of range for Int is T0015" {
  val cr = parseCheck("package P\nfunc f(): Unit {\n  val x: Int = 2147483648\n}\n")
  assertTrue(hasDiagCode(cr, "T0015"), "2147483648 into Int: T0015")
  assertTrue(not hasDiagCode(cr, "T0060"), "2147483648 into Int: no duplicate T0060")
  val cr2 = parseCheck("package P\nfunc f(): Unit {\n  var y: Int = -2147483649\n}\n")
  assertTrue(hasDiagCode(cr2, "T0015"), "-2147483649 into Int: T0015")
}

test "int literal boundaries and Long defaults" {
  val src = "package P\nfunc f(): Unit {\n  val a: Int = 2147483647\n  val b: Int = -2147483648\n" +
    "  val c: Long = 3000000000\n  val d = 3000000000\n  val e: Long = d\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Int bounds and Long-valued literals are clean")
}

test "an out-of-range literal argument is a type error" {
  val cr = parseCheck("package P\nfunc g(x: in Int): Int = x\nfunc f(): Int = g(2147483648)\n")
  assertTrue(diagCount(cr) > 0, "a Long-valued literal is not an Int argument")
}

// #7361: a compound assignment to a distinct type is rewritten to
// `x = T.from(x.value op y.value)`, so its target must be free of side
// effects.
test "compound assignment to a distinct type needs a path target (T0134)" {
  val ok = parseCheck(
    "package P\ntype C = Long range 0 ..= 9 derives Add\nfunc f(a: in C, b: in C): C {\n  var x = a\n  x += b\n  x\n}\n"
  )
  assertTrue(not hasDiagCode(ok, "T0134"), "a variable target is accepted")
  val bad = parseCheck(
    "package P\ntype C = Long derives Add\nfunc f(xs: inout slice[C], b: in C): Unit {\n  xs[0] += b\n}\n"
  )
  assertTrue(hasDiagCode(bad, "T0134"), "an indexed target is T0134")
}

// #7425: `x op= y` needs the derive `x op y` needs.
test "compound assignment to a distinct type needs its derive (T0030)" {
  val bad = parseCheck(
    "package P\ntype UserId = Long derives Compare, Hash\nfunc f(a: in UserId, b: in UserId): UserId {\n  var x = a\n  x += b\n  x\n}\n"
  )
  assertTrue(hasDiagCode(bad, "T0030"), "+= without derives Add is T0030")
  val sub = parseCheck(
    "package P\ntype C = Long derives Add\nfunc f(a: in C, b: in C): C {\n  var x = a\n  x -= b\n  x\n}\n"
  )
  assertTrue(hasDiagCode(sub, "T0030"), "-= needs derives Sub, not Add")
  val ok = parseCheck(
    "package P\ntype C = Long derives Add, Mul\nfunc f(a: in C, b: in C): C {\n  var x = a\n  x += b\n  x *= b\n  x\n}\n"
  )
  assertTrue(not hasDiagCode(ok, "T0030"), "derived operators are accepted")
}

test "inline refined half open in bounds" {
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 0 .. 10 = 9\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0015"), "inline-range half-open in-bounds: no T0015")
}

test "inline refined below lo" {
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 5 ..= 9 = 1\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0015"), "inline-range below lo: T0015")
}

test "inline refined negative bounds" {
  val ok = "package P\nfunc f(): Unit {\n  val x: Int range -5 ..= 5 = -3\n}\n"
  val bad = "package P\nfunc f(): Unit {\n  val x: Int range -5 ..= 5 = -9\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0015"), "neg-bound in-range: no T0015")
  assertTrue(hasDiagCode(parseCheck(bad), "T0015"), "neg-bound out-of-range: T0015")
}

test "inline refined var and let" {
  val v = "package P\nfunc f(): Unit {\n  var x: Int range 0 ..= 9 = 10\n}\n"
  val l = "package P\nfunc f(): Unit {\n  let x: Int range 0 ..= 9 = 10\n}\n"
  assertTrue(hasDiagCode(parseCheck(v), "T0015"), "var inline-range out-of-range: T0015")
  assertTrue(hasDiagCode(parseCheck(l), "T0015"), "let inline-range out-of-range: T0015")
}

test "inline refined upper open below lo" {
  // Upper-open `range 5 ..`: 3 is below the lower bound — T0015.
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 5 .. = 3\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0015"), "upper-open below lo: T0015")
}

test "inline refined upper open at lo" {
  // Upper-open `range 5 ..`: 5 is at the lower bound, no upper to check.
  val src = "package P\nfunc f(): Unit {\n  val x: Int range 5 .. = 5\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0015"), "upper-open at lo: no T0015")
}

test "inline refined lower open above hi" {
  // Lower-open `range ..= 9`: 12 is above the inclusive upper bound — T0015.
  val src = "package P\nfunc f(): Unit {\n  val x: Int range ..= 9 = 12\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0015"), "lower-open above hi: T0015")
}

test "refinement transparent to equiv" {
  // Gate-safety: a refined type is equivalent to its underlying.  An
  // in-bounds refined binding whose declared type differs only by the
  // refinement layer must produce zero type-equivalence diagnostics
  // (no T0060/T0015) — refinements add no equivalence false positives.
  val src = "package P\n" + "func f(): Unit {\n" + "  val a: Int range 0 ..= 100 = 42\n" + "  val b: Int = a\n" +
    "  val c: Int range 0 ..= 100 = b\n" +
    "}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "refinement transparency: zero diagnostics")
}

test "inline refined non literal not checked" {
  // The inline check only fires for statically-known integer literals;
  // a non-literal initialiser (here a parameter) is not range-checked
  // at compile time (that is runtime / Band-4 construction validation).
  val src = "package P\n" + "func f(n: in Int): Unit {\n" + "  val x: Int range 0 ..= 9 = n\n" + "}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0015"), "non-literal init: no compile-time T0015")
}

// #1483 (Band-1): match exhaustiveness (T0016).  EMatch now infers the
// scrutinee and verifies every possible value is matched, for union / enum /
// Bool / unbounded-scalar scrutinees.  A bare `case Foo` counts as covering
// case `Foo` only when `Foo` names a case of the scrutinee type (matching
// codegen); otherwise it is an irrefutable variable bind (catch-all).
test "match union exhaustive" {
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Square(s: Int); case Tri }\n" +
    "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle(r) -> r; case Square(s) -> s; case Tri -> 0 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0016"), "union all-cases: no T0016")
}

test "match union non exhaustive" {
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Square(s: Int); case Tri }\n" +
    "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle(r) -> r; case Square(s) -> s }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0016"), "union missing case: T0016")
}

test "match union wildcard" {
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Square(s: Int); case Tri }\n" +
    "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle(r) -> r; case _ -> 0 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0016"), "union wildcard: no T0016")
}

test "match union bare name bind" {
  // A bare name that is NOT a case of the scrutinee is a variable bind
  // (catch-all), so the match is exhaustive.
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Square(s: Int); case Tri }\n" +
    "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle(r) -> r; case other -> 0 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0016"), "union bare-name bind catch-all: no T0016")
}

test "match union nullary bare case" {
  // A bare `case Tri` (nullary) covers case Tri — proving bare-name cases are
  // resolved against the scrutinee's case set, not treated as a catch-all.
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Tri }\n" + "func area(sh: in Shape): Int {\n" +
    "  match sh { case Tri -> 0 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0016"), "union bare nullary case covers only Tri -> missing Circle: T0016")
}

test "match union guard does not cover" {
  // A guarded arm never counts toward coverage (the guard may fail).
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Tri }\n" + "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle(r) if r > 0 -> r; case Tri -> 0 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0016"), "guarded Circle arm does not cover -> T0016")
}

test "match generic union exhaustive" {
  // Generic-union scrutinees (`Option[Int]`) should resolve to the union
  // declaration via `symbolIdEq` regardless of type arguments.
  val ok = "package P\nunion Option[T] { case Some(value: T); case None }\n" + "func f(o: in Option[Int]): Int {\n" +
    "  match o { case Some(x) -> x; case None -> 0 }\n" +
    "}\n"
  val bad = "package P\nunion Option[T] { case Some(value: T); case None }\n" + "func f(o: in Option[Int]): Int {\n" +
    "  match o { case Some(x) -> x }\n" +
    "}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0016"), "Option[Int] all cases: no T0016")
  assertTrue(hasDiagCode(parseCheck(bad), "T0016"), "Option[Int] missing None: T0016")
}

test "match or pattern exhaustive" {
  // POr arms enumerate multiple union cases at once.
  val ok = "package P\n" + "union Shape { case Circle; case Square; case Tri }\n" + "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle | Square -> 0; case Tri -> 1 }\n" +
    "}\n"
  val bad = "package P\n" + "union Shape { case Circle; case Square; case Tri }\n" + "func area(sh: in Shape): Int {\n" +
    "  match sh { case Circle | Square -> 0 }\n" +
    "}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0016"), "Or-pattern + Tri: no T0016")
  assertTrue(hasDiagCode(parseCheck(bad), "T0016"), "Or-pattern missing Tri: T0016")
}

test "match at bind exhaustive" {
  // `case x@Circle(r)` should credit `Circle` to the coverage set via the
  // `Some(inner)` branch of `collectCoveredCases`.
  val src = "package P\n" + "union Shape { case Circle(r: Int); case Square(s: Int); case Tri }\n" +
    "func area(sh: in Shape): Int {\n" +
    "  match sh { case x@Circle(r) -> r; case Square(s) -> s; case Tri -> 0 }\n" +
    "}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0016"), "@-bound Circle covers union case: no T0016")
  val bad = "package P\n" + "union Shape { case Circle(r: Int); case Square(s: Int); case Tri }\n" +
    "func area(sh: in Shape): Int {\n" +
    "  match sh { case x@Circle(r) -> r }\n" +
    "}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0016"), "@-bound Circle alone leaves Square/Tri uncovered: T0016")
}

test "match enum exhaustive" {
  val src = "package P\n" + "enum Color { case Red; case Green; case Blue }\n" + "func rank(c: in Color): Int {\n" +
    "  match c { case Red -> 1; case Green -> 2; case Blue -> 3 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0016"), "enum all-cases: no T0016")
}

test "match enum non exhaustive" {
  val src = "package P\n" + "enum Color { case Red; case Green; case Blue }\n" + "func rank(c: in Color): Int {\n" +
    "  match c { case Red -> 1; case Green -> 2 }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0016"), "enum missing Blue: T0016")
}

test "match bool exhaustive" {
  val src = "package P\n" + "func f(b: in Bool): Int { match b { case true -> 1; case false -> 0 } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0016"), "bool true+false: no T0016")
}

test "match bool non exhaustive" {
  val src = "package P\n" + "func f(b: in Bool): Int { match b { case true -> 1 } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0016"), "bool missing false: T0016")
}

test "match scalar needs wildcard" {
  val bad = "package P\nfunc f(n: in Int): Int { match n { case 0 -> 0; case 1 -> 1 } }\n"
  val ok = "package P\nfunc f(n: in Int): Int { match n { case 0 -> 0; case _ -> 1 } }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0016"), "int match no wildcard: T0016")
  assertTrue(not hasDiagCode(parseCheck(ok), "T0016"), "int match with wildcard: no T0016")
}

test "match string needs wildcard" {
  val src = "package P\n" + "func f(s: in String): Int { match s { case \"a\" -> 1; case \"b\" -> 2 } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0016"), "string match no wildcard: T0016")
}

test "propagate result unwrap" {
  val ok = "package P\nunion Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "func f(r: in Result[Int, String]): Unit { val n: Int = r? }\n"
  val bad = "package P\nunion Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "func f(r: in Result[Int, String]): Unit { val s: String = r? }\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0060"), "Result[Int,_]? -> Int: no T0060")
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "Result[Int,_]? used as String: T0060")
}

test "propagate option unwrap" {
  val ok = "package P\nunion Option[T] { case Some(value: T); case None }\n" +
    "func f(o: in Option[Int]): Unit { val n: Int = o? }\n"
  val bad = "package P\nunion Option[T] { case Some(value: T); case None }\n" +
    "func f(o: in Option[Int]): Unit { val s: String = o? }\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0060"), "Option[Int]? -> Int: no T0060")
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "Option[Int]? used as String: T0060")
}

test "propagate non monadic no t0060" {
  val src = "package P\n" + "func f(n: in Int): Unit { val _x = n? }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0060"), "non-monadic ? yields TyError: no T0060 cascade")
}

// #1484: visibility enforcement at use sites.  Per language reference §3.1,
// `pub` and `internal` are visible across packages within a project; an
// unmarked (package-private) symbol is not.  A cross-package reference to a
// package-private imported symbol is rejected with T0097.  (The V0007/V0008
// codes suggested in the issue are already owned by the verifier.)
func importedItemsOf(libSrc: in String): List[Item] {
  val libPr = parse(libSrc)
  val items: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    items.add(libPr.file.items[i])
    i = i + 1
  }
  items
}

test "visibility pub type allowed" {
  val imp = importedItemsOf("package Lib\npub record Widget { x: Int }\n")
  val pr = parse("package App\nfunc f(w: in Widget): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0097"), "pub imported type: no T0097")
}

test "visibility internal type allowed" {
  // `internal` is visible across packages within a project.
  val imp = importedItemsOf("package Lib\ninternal record Widget { x: Int }\n")
  val pr = parse("package App\nfunc f(w: in Widget): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0097"), "internal imported type cross-package: no T0097")
}

test "visibility private type rejected" {
  val imp = importedItemsOf("package Lib\nrecord Widget { x: Int }\n")
  val pr = parse("package App\nfunc f(w: in Widget): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0097"), "package-private imported type referenced cross-package: T0097")
}

test "visibility pub func allowed" {
  val imp = importedItemsOf("package Lib\npub func helper(x: in Int): Int { x }\n")
  val pr = parse("package App\nfunc f(): Int { helper(3) }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0097"), "pub imported func: no T0097")
}

test "visibility private func rejected" {
  val imp = importedItemsOf("package Lib\nfunc helper(x: in Int): Int { x }\n")
  val pr = parse("package App\nfunc f(): Int { helper(3) }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0097"), "package-private imported func referenced cross-package: T0097")
}

// #5374: `symbolToType`'s `DKTypeAlias` arm followed an alias to its RHS
// without ever calling `checkImportedVisibility` on the alias symbol itself
// (only the eventually-resolved concrete type got the check, via
// `concreteAliasTarget`/`resolveAliasPath`) — so a package-private `alias`
// was silently resolvable cross-package with no T0097, unlike every other
// item kind.
test "visibility pub type alias allowed" {
  val imp = importedItemsOf("package Lib\npub alias Handler = (Int) -> Int\n")
  val pr = parse("package App\nfunc f(h: in Handler): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0097"), "pub imported type alias: no T0097")
}

test "visibility private type alias rejected" {
  val imp = importedItemsOf("package Lib\nalias Handler = (Int) -> Int\n")
  val pr = parse("package App\nfunc f(h: in Handler): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0097"), "package-private imported type alias referenced cross-package: T0097")
}

test "visibility extern type allowed" {
  // Extern types are FFI-boundary bindings (no `pub`), but are referenced
  // directly across packages (e.g. `List`/`Map`).  They must not be flagged.
  val imp = importedItemsOf("package Lib\nextern type Box = \"System.Object\"\n")
  val pr = parse("package App\nfunc f(b: in Box): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0097"), "extern type cross-package: no T0097 (FFI boundary)")
}

test "visibility same package unaffected" {
  // A package-private symbol referenced within the same package (not imported)
  // must never be flagged.
  val src = "package P\n" + "record Widget { x: Int }\n" + "func helper(n: in Int): Int { n }\n" +
    "func f(w: in Widget): Int { helper(w.x) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0097"), "same-package private ref: no T0097")
}

// #1486: impl/interface structural conformance — every abstract interface
// method must be implemented (T0098) with matching parameter arity (T0099).
test "impl conforming" {
  val src = "package P\n" + "interface Greeter { func greet(name: in String): String }\n" + "record G {}\n" +
    "impl Greeter for G { func greet(name: in String): String { name } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0098"), "conforming impl: no T0098")
  assertTrue(not hasDiagCode(cr, "T0099"), "conforming impl: no T0099")
}

test "impl missing method" {
  val src = "package P\n" + "interface Greeter { func greet(name: in String): String }\n" + "record G {}\n" +
    "impl Greeter for G {}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0098"), "impl missing abstract method: T0098")
}

test "impl arity mismatch" {
  val src = "package P\n" + "interface Greeter { func greet(name: in String): String }\n" + "record G {}\n" +
    "impl Greeter for G { func greet(): String { \"hi\" } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0099"), "impl method arity mismatch: T0099")
}

test "impl default method optional" {
  // An interface method WITH a body is a default (IMFunc) — an impl need not
  // override it, so omitting it must not produce T0098.
  val src = "package P\n" + "interface Greeter { func greet(name: in String): String { \"hi \" + name } }\n" +
    "record G {}\n" +
    "impl Greeter for G {}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0098"), "default interface method not required: no T0098")
}

// #9471: a default body is checked once, where its interface is declared.
test "a valid default body of a generic interface reports nothing (#9471)" {
  val src = "package P\n" + "interface Holder[T] {\n" + "  func get(self: in Self): T\n" +
    "  func twice(self: in Self): T {\n" +
    "    val a: T = get()\n" +
    "    val b: T = self.get()\n" +
    "    b\n" +
    "  }\n" +
    "  func pick[U](self: in Self, u: in U): U { u }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertEqualInt(cr.diagnostics.count, 0, "a well-typed default of a generic interface: " + diagCodesOf(cr))
}

test "a bad default body is reported with no impl, and once with an inheriting impl (#9471)" {
  val iface = "package P\n" + "interface Named {\n" + "  func label(self: in Self): String\n" +
    "  func tagged(self: in Self, n: in Int): Int {\n" +
    "    val q: Int = label()\n" +
    "    q + n\n" +
    "  }\n" +
    "}\n"
  val alone = parseCheck(iface)
  assertEqualInt(countDiagCode(alone, "T0060"), 1, "no impl: the default is checked where it is declared")
  val inherited = parseCheck(
    iface + "record P { x: Int }\n" +
      "impl Named for P { func label(self: in Self): String { \"p\" } }\n"
  )
  assertEqualInt(
    countDiagCode(inherited, "T0060"),
    1,
    "an inheriting impl does not report the same error again: " + diagCodesOf(inherited)
  )
}

// #6445: a default method's `Self` is the interface itself, which owns no
// fields — but both backends ALSO lower a body-bearing interface member onto
// the interface's own class for interface-typed dispatch (JVM D-progress-676,
// MSIL D-progress-753's DIM caveat), where `self.<field>` cannot resolve.
// Before this test, that body went entirely unchecked and panicked (JVM
// J009) or silently mis-lowered (MSIL). `self.<name>` for a name that is not
// an interface member is now rejected at check time under T0118.
test "default method body field access on self is rejected (#6445)" {
  val src = "package P\n" + "interface Peeker {\n" + "  func peekBase(self: in Self): Int {\n" + "    self.base\n" +
    "  }\n" +
    "}\n" +
    "record Thing { base: Int }\n" +
    "impl Peeker for Thing {}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "self.base in a default body: T0118")
}

// The same shape via a non-receiver `Self`-typed parameter (`other: in
// Self`) hits the identical DIM-lowering gap — `Self` narrows to the
// interface there too, so it owns no fields either.
test "default method body field access on a Self-typed param is rejected (#6445)" {
  val src = "package P\n" + "interface Merger {\n" + "  func score(self: in Self): Int\n" +
    "  func combined(self: in Self, other: in Self): Int {\n" +
    "    other.base\n" +
    "  }\n" +
    "}\n" +
    "record Weighted { base: Int }\n" +
    "impl Merger for Weighted { func score(self: in Self): Int { self.base } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "other.base in a default body: T0118")
}

// A default body calling ANOTHER interface member — via `self.<name>()` or a
// bare `<name>()` — is the whole point of a default method and must stay
// legal; T0118 must not fire for it.
test "default method body calling another interface member via self is accepted (#6445)" {
  val src = "package P\n" + "interface Ranker {\n" + "  func score(self: in Self): Int\n" +
    "  func doubled(self: in Self): Int {\n" +
    "    self.score() * 2\n" +
    "  }\n" +
    "}\n" +
    "record Item { v: Int }\n" +
    "impl Ranker for Item { func score(self: in Self): Int { self.v } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "self.score() calling another interface member: no T0118")
}

test "default method body calling another interface member bare is accepted (#6445)" {
  val src = "package P\n" + "interface Ranker2 {\n" + "  func score(self: in Self): Int\n" +
    "  func doubled(self: in Self): Int {\n" +
    "    score() * 2\n" +
    "  }\n" +
    "}\n" +
    "record Item2 { v: Int }\n" +
    "impl Ranker2 for Item2 { func score(self: in Self): Int { self.v } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "bare score() calling another interface member: no T0118")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6452 — three boundaries of the T0118 name-based check (all fixed together;
// see typechecker_checker.l's T0118 header comment for the design).
// ─────────────────────────────────────────────────────────────────────────────
// Boundary 2 (false positive): a nested block that shadows a `Self`-typed
// parameter name with an unrelated local must NOT trip T0118 — `other`
// inside the `if` is a plain Int, not the outer Self-typed parameter.
test "shadowed Self-typed param name inside a nested block is accepted (#6452)" {
  val src = "package P\n" + "interface Merger {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    if true {\n" +
    "      val other = 5\n" +
    "      other.toString().length\n" +
    "    } else {\n" +
    "      0\n" +
    "    }\n" +
    "  }\n" +
    "}\n" +
    "record Weighted { base: Int }\n" +
    "impl Merger for Weighted {}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "shadowed other.toString(): no T0118")
}

// The shadow must be BLOCK-scoped: after the shadowing block exits, the name
// resolves back to the outer Self-typed parameter, so field access is
// rejected again.
test "access after the shadowing block exits is still rejected (#6452)" {
  val src = "package P\n" + "interface Merger2 {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    if true {\n" +
    "      val other = 5\n" +
    "    }\n" +
    "    other.base\n" +
    "  }\n" +
    "}\n" +
    "record Weighted2 { base: Int }\n" +
    "impl Merger2 for Weighted2 {}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "other.base after the shadowing block exits: T0118")
}

// A match-arm pattern binding shadows for the arm body only; `.toString()`
// on the arm-bound `other` (a plain Int payload) must not trip T0118.
test "match-arm pattern binding shadowing a Self-typed param name is accepted (#6452)" {
  val src = "package P\n" + "interface Merger3 {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    val o: Option[Int] = Some(value = 5)\n" +
    "    match o {\n" +
    "      case Some(other) -> other.toString().length\n" +
    "      case None -> 0\n" +
    "    }\n" +
    "  }\n" +
    "}\n" +
    "record Weighted3 { base: Int }\n" +
    "impl Merger3 for Weighted3 {}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "match-arm-bound other.toString(): no T0118")
}

// A lambda parameter shadows for the lambda body only.
test "lambda parameter shadowing a Self-typed param name is accepted (#6452)" {
  val src = "package P\n" + "interface Merger4 {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    val f: (Int) -> Int = { other: Int -> other.toString().length }\n" +
    "    f(3)\n" +
    "  }\n" +
    "}\n" +
    "record Weighted4 { base: Int }\n" +
    "impl Merger4 for Weighted4 {}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "lambda-param other.toString(): no T0118")
}

// A `for`-loop binding shadows for the loop body only.
test "for-loop binding shadowing a Self-typed param name is accepted (#6452)" {
  val src = "package P\n" + "interface Merger5 {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    var total = 0\n" +
    "    for other in 0 ..< 3 {\n" +
    "      total = total + other.toString().length\n" +
    "    }\n" +
    "    total\n" +
    "  }\n" +
    "}\n" +
    "record Weighted5 { base: Int }\n" +
    "impl Merger5 for Weighted5 {}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "for-bound other.toString(): no T0118")
}

// Boundary 1 (false negative), depth 1: a chained access through a
// `Self`-returning interface member (`self.withX().base`) is rejected —
// `withX` is itself declared `(self: in Self): Self`.
test "chained access through a Self-returning member is rejected, depth 1 (#6452)" {
  val src = "package P\n" + "interface Builder {\n" + "  func withX(self: in Self): Self\n" +
    "  func peekBase(self: in Self): Int {\n" +
    "    self.withX().base\n" +
    "  }\n" +
    "}\n" +
    "record Thing { base: Int }\n" +
    "impl Builder for Thing { func withX(self: in Self): Self { self } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "self.withX().base: T0118")
}

// Depth 2: the chain rule recurses through arbitrarily many Self-returning
// calls before the final non-member access.
test "chained access through a Self-returning member is rejected, depth 2 (#6452)" {
  val src = "package P\n" + "interface Builder2 {\n" + "  func withX(self: in Self): Self\n" +
    "  func peekBase(self: in Self): Int {\n" +
    "    self.withX().withX().base\n" +
    "  }\n" +
    "}\n" +
    "record Thing2 { base: Int }\n" +
    "impl Builder2 for Thing2 { func withX(self: in Self): Self { self } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "self.withX().withX().base: T0118")
}

// Explicitness pin queued from #6466's review: the chain rule
// (`isSelfLikeExpr`) is receiver-generic — it walks any Self-typed binding in
// scope, not just `self` — so it already covers a non-`self` Self-typed
// param (`other`) chained through a Self-returning member. Pin both the
// rejection and the accepted counterpart explicitly (T0118).
test "chained access through a Self-returning member via a non-self param is rejected (T0118)" {
  val src = "package P\n" + "interface Merger8 {\n" + "  func withX(self: in Self): Self\n" +
    "  func score(self: in Self): Int\n" +
    "  func combined(self: in Self, other: in Self): Int {\n" +
    "    other.withX().base\n" +
    "  }\n" +
    "}\n" +
    "record Weighted8 { base: Int }\n" +
    "impl Merger8 for Weighted8 {\n" +
    "  func withX(self: in Self): Self { self }\n" +
    "  func score(self: in Self): Int { self.base }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "other.withX().base: T0118")
}

test "chained call through a non-self param ending in a member call is accepted (T0118)" {
  val src = "package P\n" + "interface Merger9 {\n" + "  func withX(self: in Self): Self\n" +
    "  func score(self: in Self): Int\n" +
    "  func combined(self: in Self, other: in Self): Int {\n" +
    "    other.withX().score()\n" +
    "  }\n" +
    "}\n" +
    "record Weighted9 { base: Int }\n" +
    "impl Merger9 for Weighted9 {\n" +
    "  func withX(self: in Self): Self { self }\n" +
    "  func score(self: in Self): Int { self.base }\n" +
    "}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "other.withX().score(): no T0118")
}

// A chained call through a member that does NOT return `Self` (e.g. `Int`)
// must not be treated as self-like — no false positive from the chain rule.
test "chained call to a non-Self-returning member is accepted (#6452)" {
  val src = "package P\n" + "interface Counter {\n" + "  func count(self: in Self): Int\n" +
    "  func doubled(self: in Self): Int {\n" +
    "    self.count().toString().length\n" +
    "  }\n" +
    "}\n" +
    "record Thing3 { base: Int }\n" +
    "impl Counter for Thing3 { func count(self: in Self): Int { self.base } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "self.count().toString().length: no T0118 from the chain rule")
}

// Boundary 3 (false negative): a parenthesized Self-typed receiver
// (`(other).base`) must be rejected exactly like the bare form.
test "parenthesized Self-typed receiver is rejected (#6452)" {
  val src = "package P\n" + "interface Merger6 {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    (other).base\n" +
    "  }\n" +
    "}\n" +
    "record Weighted6 { base: Int }\n" +
    "impl Merger6 for Weighted6 {}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0118"), "(other).base: T0118")
}

// Sequencing check (#6452's comment): the paren unwrap must not widen the
// shadowing false positive back open — a parenthesized SHADOWED name stays
// accepted.
test "parenthesized shadowed Self-typed param name is accepted (#6452)" {
  val src = "package P\n" + "interface Merger7 {\n" + "  func combined(self: in Self, other: in Self): Int {\n" +
    "    if true {\n" +
    "      val other = 5\n" +
    "      (other).toString().length\n" +
    "    } else {\n" +
    "      0\n" +
    "    }\n" +
    "  }\n" +
    "}\n" +
    "record Weighted7 { base: Int }\n" +
    "impl Merger7 for Weighted7 {}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0118"), "(other).toString() shadowed: no T0118")
}

// #1487 (§5.2): `in` parameters (and `val`/`let`) are immutable and cannot be
// reassigned (T0087); `var` locals and `out`/`inout` params are mutable.
test "in param no rebind" {
  val src = "package P\nfunc f(x: in Int): Unit { x = 5 }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0087"), "reassigning an `in` param: T0087")
}

test "val no reassign" {
  val src = "package P\nfunc f(): Unit {\n  val x = 1\n  x = 2\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0087"), "reassigning a `val`: T0087")
}

test "var reassign ok" {
  val src = "package P\nfunc f(): Unit {\n  var x = 1\n  x = 2\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0087"), "reassigning a `var`: no T0087")
}

test "out param reassign ok" {
  // `out` params are mutable (they must be assigned), so assigning is fine.
  val src = "package P\nfunc f(x: out Int): Unit { x = 5 }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0087"), "assigning an `out` param: no T0087")
}

test "inout param reassign ok" {
  val src = "package P\nfunc f(x: inout Int): Unit { x = 5 }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0087"), "assigning an `inout` param: no T0087")
}

// #1487 (§5.2): an argument bound to an `out`/`inout` parameter must be a
// mutable l-value (T0085); `in` arguments may be any expression.
test "out arg mutable ok" {
  val src = "package P\nfunc g(x: out Int): Unit { x = 5 }\nfunc f(): Unit {\n  var y = 0\n  g(y)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0085"), "out arg is a var: no T0085")
}

test "out arg immutable rejected" {
  val src = "package P\nfunc g(x: out Int): Unit { x = 5 }\nfunc f(): Unit {\n  val y = 0\n  g(y)\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0085"), "out arg is a val: T0085")
}

test "out arg literal rejected" {
  val src = "package P\nfunc g(x: out Int): Unit { x = 5 }\nfunc f(): Unit { g(0) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0085"), "out arg is a literal: T0085")
}

test "inout arg mutable ok" {
  val src = "package P\nfunc g(x: inout Int): Unit { x = 5 }\nfunc f(): Unit {\n  var y = 0\n  g(y)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0085"), "inout arg is a var: no T0085")
}

test "in arg any expr ok" {
  val src = "package P\nfunc g(x: in Int): Unit {}\nfunc f(): Unit { g(0) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0085"), "in arg literal: no T0085")
}

// D183: an `out`/`inout` parameter refers to the caller's place, so the
// argument must be one whatever its type — a String or record argument is
// held to the rule a value-type one always was.
test "a reference-type out/inout argument must be a place (D183)" {
  val valStr = "package P\nfunc g(x: inout String): Unit { x = \"b\" }\nfunc f(): Unit {\n  val s = \"a\"\n  g(s)\n}\n"
  assertTrue(hasDiagCode(parseCheck(valStr), "T0085"), "a val String: T0085")
  val litStr = "package P\nfunc g(x: out String): Unit { x = \"b\" }\nfunc f(): Unit { g(\"a\") }\n"
  assertTrue(hasDiagCode(parseCheck(litStr), "T0085"), "a String literal: T0085")
  val valRec = "package P\nrecord B {\n  n: Int\n}\nfunc g(x: inout B): Unit { x = B(n = 1) }\nfunc f(): Unit {\n  val b = B(n = 0)\n  g(b)\n}\n"
  assertTrue(hasDiagCode(parseCheck(valRec), "T0085"), "a val record: T0085")
  val varRec = "package P\nrecord B {\n  n: Int\n}\nfunc g(x: inout B): Unit { x = B(n = 1) }\nfunc f(): Unit {\n  var b = B(n = 0)\n  g(b)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(varRec), "T0085"), "a var record: no T0085")
  val gen = "package P\nfunc g[T](x: inout T, v: in T): Unit { x = v }\nfunc f(): Unit {\n  val s = \"a\"\n  g(s, \"b\")\n}\n"
  assertTrue(hasDiagCode(parseCheck(gen), "T0085"), "a val passed to a generic inout: T0085")
  val inParam = "package P\nref record B {\n  var n: Int\n}\nfunc g(x: inout B): Unit { x.n = 1 }\nfunc f(b: in B): Unit { g(b) }\n"
  val inDiags = parseCheck(inParam)
  assertTrue(hasDiagCode(inDiags, "T0085"), "an in parameter: T0085")
  assertTrue(diagMessagesContain(inDiags, "D183"), "the message names the rule")
  assertTrue(diagMessagesContain(inDiags, "make that parameter `in`"), "the message suggests an in parameter")
}

// D183: a field passed by reference must be a `var` field, the place class
// assignment requires (T0157's `placeClass`), whatever the receiver's root.
test "an out/inout field argument must be a var field (D183)" {
  val immField = "package P\nrecord Pt {\n  x: Int\n}\nfunc bump(x: inout Int): Unit { x = x + 1 }\nfunc f(): Unit {\n  val p = Pt(x = 1)\n  bump(p.x)\n}\n"
  val immDiags = parseCheck(immField)
  assertTrue(hasDiagCode(immDiags, "T0085"), "a non-var field: T0085, got " + diagCodesOf(immDiags))
  assertTrue(diagMessagesContain(immDiags, "is not `var`"), "the message names the field")
  val varField = "package P\nref record Pt {\n  var x: Int\n}\nfunc bump(x: inout Int): Unit { x = x + 1 }\nfunc f(): Unit {\n  val p = Pt(x = 1)\n  bump(p.x)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(varField), "T0085"), "a var field of a val record: no T0085")
  val nested = "package P\nrecord In {\n  n: Int\n}\nref record Out {\n  var i: In\n}\nfunc bump(x: inout Int): Unit { x = x + 1 }\nfunc f(): Unit {\n  val o = Out(i = In(n = 0))\n  bump(o.i.n)\n}\n"
  assertTrue(hasDiagCode(parseCheck(nested), "T0085"), "a non-var field at the end of a path: T0085")
  val prot = "package P\nfunc bump(x: inout Int): Unit { x = x + 1 }\nprotected type C {\n  var total: Int = 0\n  let cap: Int = 3\n  entry ok(): Unit { bump(total) }\n  entry bad(): Unit { bump(cap) }\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(prot), "T0085"),
    1,
    "a protected `let` field, not its `var` field: " + diagCodesOf(parseCheck(prot))
  )
}

// D183: a lambda captures the value of an enclosing function's `out`/`inout`
// parameter, never the caller's place, so it may read the parameter but not
// assign it (T0087) or pass it on by reference (T0085).
test "a lambda may not write a captured out/inout parameter (D183)" {
  val assign = "package P\nfunc f(x: inout Int): Unit {\n  val k = { -> x = 1 }\n  k()\n}\n"
  val assignDiags = parseCheck(assign)
  assertTrue(hasDiagCode(assignDiags, "T0087"), "assigning: T0087")
  assertTrue(diagMessagesContain(assignDiags, "captures its value"), "assigning: the message says why")
  val outAssign = "package P\nfunc f(x: out Int): Unit {\n  x = 0\n  val k = { -> x += 1 }\n  k()\n}\n"
  assertTrue(hasDiagCode(parseCheck(outAssign), "T0087"), "compound-assigning an out: T0087")
  val pass = "package P\nfunc g(y: inout Int): Unit { y = 2 }\nfunc f(x: inout Int): Unit {\n  val k = { -> g(x) }\n  k()\n}\n"
  val passDiags = parseCheck(pass)
  assertTrue(hasDiagCode(passDiags, "T0085"), "passing by reference: T0085")
  assertTrue(diagMessagesContain(passDiags, "not the caller's place"), "passing: the message says why")
  val nested = "package P\nfunc f(x: inout Int): Unit {\n  val k = { -> { -> x = 1 } }\n  k()\n}\n"
  assertTrue(hasDiagCode(parseCheck(nested), "T0087"), "a nested lambda: T0087")
  val read = "package P\nfunc f(x: inout Int): Int {\n  val k = { -> x + 1 }\n  k()\n}\n"
  assertTrue(parseCheck(read).diagnostics.count == 0, "reading: no diagnostic, got " + diagCodesOf(parseCheck(read)))
  val shadow = "package P\nfunc f(x: inout Int): Int {\n  val k = { -> var x = 1\n    x = 2\n    x }\n  k()\n}\n"
  assertTrue(not hasDiagCode(parseCheck(shadow), "T0087"), "a lambda's own var of the same name: no T0087")
  val outside = "package P\nfunc f(x: inout Int): Unit {\n  val k = { -> 1 }\n  x = k()\n}\n"
  assertTrue(not hasDiagCode(parseCheck(outside), "T0087"), "assigning outside the lambda: no T0087")
}

// #1483 (record-ctor) / #1485 (opaque hiding): a record/opaque construction
// call now yields the constructed type (non-generic records); a named argument
// must reference a real field (T0101); an opaque type cannot be constructed
// outside its declaring package (T0100).
test "ctor returns record type" {
  val ok = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val p: Point = Point(x = 1, y = 2) }\n"
  val bad = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val q: Int = Point(x = 1, y = 2) }\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0060"), "ctor returns the record type: no T0060")
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "record ctor used as Int: T0060")
}

test "ctor unknown field" {
  val src = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val p = Point(z = 3) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0101"), "unknown ctor field: T0101")
}

test "ctor known fields ok" {
  val src = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val p = Point(x = 1, y = 2) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0101"), "known ctor fields: no T0101")
}

test "opaque construct cross package" {
  val imp = importedItemsOf("package Lib\npub opaque type Secret { token: String }\n")
  val pr = parse("package App\nfunc f(): Unit { val s = Secret(token = \"x\") }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0100"), "opaque construction cross-package: T0100")
}

test "opaque construct same package" {
  val src = "package P\nopaque type Secret { token: String }\nfunc f(): Unit { val s = Secret(token = \"x\") }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0100"), "opaque construction same-package: no T0100")
}

// #1485: pattern-matching an opaque type's representation (record/constructor
// pattern) is forbidden outside its declaring package (T0102); binding /
// wildcard arms remain legal.
test "opaque pattern match cross package" {
  val imp = importedItemsOf("package Lib\npub opaque type Box { item: Int }\n")
  val pr = parse("package App\nfunc f(b: in Box): Int { match b { case Box(x) -> 1; case _ -> 0 } }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0102"), "cross-package opaque representation match: T0102")
}

// Reading a field or `.copy` of another package's opaque type, from a package of the same build.
test "opaque field read and copy cross package" {
  val imp = importedItemsOf("package Lib\npub opaque type Box { item: Int }\n")
  val read = parse("package App\nfunc f(b: in Box): Int { b.item }\n")
  assertTrue(hasDiagCode(checkWithImports(read.file, imp), "T0102"), "cross-package opaque field read: T0102")
  val copy = parse("package App\nfunc f(b: in Box): Box { b.copy(item = 2) }\n")
  assertTrue(hasDiagCode(checkWithImports(copy.file, imp), "T0100"), "cross-package opaque copy: T0100")
}

test "opaque field read same package ok" {
  val src = "package P\nopaque type Box { item: Int }\nfunc f(b: in Box): Int { b.item }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0102"), "same-package opaque field read: no T0102")
}

test "opaque binding match cross package ok" {
  val imp = importedItemsOf("package Lib\npub opaque type Box { item: Int }\n")
  val pr = parse("package App\nfunc f(b: in Box): Int { match b { case other -> 0 } }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0102"), "cross-package opaque binding match: no T0102")
}

test "opaque pattern match same package ok" {
  val src = "package P\nopaque type Box { item: Int }\nfunc f(b: in Box): Int { match b { case Box(x) -> 1; case _ -> 0 } }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0102"), "same-package opaque destructure: no T0102")
}

// #1487 (§5.2): an `out` parameter must be assigned before the function
// returns; one never assigned anywhere in the body is rejected (T0086).
test "out assigned ok" {
  val src = "package P\nfunc f(x: out Int): Unit { x = 5 }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "out param assigned: no T0086")
}

test "out never assigned" {
  val src = "package P\nfunc f(x: out Int): Unit { val y = 1 }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0086"), "out param never assigned: T0086")
}

test "out assigned in branches ok" {
  val src = "package P\nfunc f(c: in Bool, x: out Int): Unit { if c { x = 1 } else { x = 2 } }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "out assigned in if-branches: no T0086")
}

// An out param NAMED `result` parses as an ordinary EPath identifier
// outside contract clauses (#5735), so the T0086 collector's EPath arm
// credits it directly (Auth.Kernel.Jvm regression; the old EResult
// carve-out this comment once described was removed in #5753).
test "out param named result assigned ok" {
  val src = "package P\nfunc f(x: in Int, result: out Int): Unit { result = x }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "out param named result assigned: no T0086")
}

test "out param named result never assigned" {
  val src = "package P\nfunc f(x: in Int, result: out Int): Unit { val y = x }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0086"), "out param named result never assigned: T0086")
}

test "out assigned in loop ok" {
  val src = "package P\nfunc f(x: out Int): Unit {\n  var i = 0\n  while i < 3 { x = i; i = i + 1 }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "out assigned in loop body: no T0086")
}

test "in param no out check" {
  val src = "package P\nfunc f(x: in Int): Unit { val y = 1 }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "in param: no T0086")
}

// Scope-aware symbol resolution (cross-package same-named type collision).
//
// `RegexError` is declared by two sibling packages.  Under the old single
// flat last-registered-wins symbol table, whichever `RegexError` was
// registered last won EVERY reference — including the return type inside the
// other package's own function signature.  `checkWithImportedPackages`
// resolves each package's signatures with that package preferred, so the two
// `tryX` functions bind their return type to their OWN package's union.
func sigReturnUserId(cr: in CheckResult, name: in String): Int {
  match mapGet(cr.sigs, name) {
    case None -> 0 - 1
    case Some(sig) -> match sig.returnTy { case TyUser(id, _, _) -> id.id; case _ -> 0 - 1 }
  }
}

func typeSymIdByOrigin(cr: in CheckResult, name: in String, origin: in String): Int {
  var i = 0
  while i < cr.symbols.symbols.count {
    val s = cr.symbols.symbols[i]
    if s.name == name and s.originPackage == origin {
      match symbolTypeIdOpt(s) {
        case Some(tid) -> return tid.id
        case None -> {
        }
      }
    }
    i = i + 1
  }
  0 - 1
}

func regexErrorPkgA(): ParseResult {
  parse("package Pa\n" + "pub union RegexError { case Bad }\n" + "pub func tryA(): RegexError { Bad }\n")
}

func regexErrorPkgB(): ParseResult {
  parse("package Pb\n" + "pub union RegexError { case Worse }\n" + "pub func tryB(): RegexError { Worse }\n")
}

test "scoped resolution no cross package type collision" {
  val pkgA = regexErrorPkgA()
  val pkgB = regexErrorPkgB()
  val imports: List[ImportedPackage] = newList()
  imports.add(
    ImportedPackage(
      name = "Pa",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  imports.add(
    ImportedPackage(
      name = "Pb",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val app = parse("package App\nfunc main(): Int { 0 }\n")
  val cr = checkWithImportedPackages(app.file, imports)

  val idA = sigReturnUserId(cr, "tryA")
  val idB = sigReturnUserId(cr, "tryB")
  assertTrue(idA > 0, "scoped: tryA resolves to a user type")
  assertTrue(idB > 0, "scoped: tryB resolves to a user type")
  assertTrue(idA != idB, "scoped: each package's RegexError resolves to its own union (distinct type ids)")
  // Each return type binds to ITS package's union, not a sibling's.
  assertEqualInt(idA, typeSymIdByOrigin(cr, "RegexError", "Pa"), "scoped: tryA return type is Pa's RegexError")
  assertEqualInt(idB, typeSymIdByOrigin(cr, "RegexError", "Pb"), "scoped: tryB return type is Pb's RegexError")
}

test "flat imports preserve last wins" {
  // The flat `checkWithImports` shim leaves imported symbols with an empty
  // origin package, so scoped resolution's package preference never engages
  // and the historical last-registered-wins behaviour is preserved: both
  // signatures resolve their return type to the SAME (last) RegexError.
  // This pins the back-compat contract — scoped resolution activates only
  // through `checkWithImportedPackages`.
  val pkgA = regexErrorPkgA()
  val pkgB = regexErrorPkgB()
  val flat: List[Item] = newList()
  var ia = 0
  while ia < pkgA.file.items.count {
    flat.add(pkgA.file.items[ia])
    ia = ia + 1
  }
  var ib = 0
  while ib < pkgB.file.items.count {
    flat.add(pkgB.file.items[ib])
    ib = ib + 1
  }
  val app = parse("package App\nfunc main(): Int { 0 }\n")
  val cr = checkWithImports(app.file, flat)
  val idA = sigReturnUserId(cr, "tryA")
  val idB = sigReturnUserId(cr, "tryB")
  assertTrue(idA > 0 and idB > 0, "flat: both signatures resolve to a user type")
  assertEqualInt(idA, idB, "flat imports: last-registered RegexError wins both signatures (back-compat)")
}

// #2282: an imported package's own signatures resolve through ITS declared
// imports (tier 2), not last-registered-wins (tier 3).  `Pa` imports `Pb`
// without declaring its own `Payload`; `Pb` and `Pc` both export one, and `Pc`
// registers last.  Under the old empty-imports scope, tier 1 never fired (no
// local decl) and tier 2 never engaged (empty imports list), so `mk`'s return
// type silently bound to Pc's union.  With `ImportedPackage.imports` threaded,
// tier 2 binds it to Pb's.
test "imported package signature prefers its declared import" {
  val pkgB = parse("package Pb\npub union Payload { case FromB }\n")
  val pkgC = parse("package Pc\npub union Payload { case FromC }\n")
  val pkgA = parse("package Pa\nimport Pb\npub func mk(): Payload { FromB }\n")
  val imports: List[ImportedPackage] = newList()
  imports.add(
    ImportedPackage(
      name = "Pa",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  imports.add(
    ImportedPackage(
      name = "Pb",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  imports.add(
    ImportedPackage(
      name = "Pc",
      items = pkgC.file.items,
      imports = collectImportNames(pkgC.file.imports),
      wholeImports = collectWholeImportNames(pkgC.file.imports)
    )
  )
  val app = parse("package App\nfunc main(): Int { 0 }\n")
  val cr = checkWithImportedPackages(app.file, imports)
  val idMk = sigReturnUserId(cr, "mk")
  val idPb = typeSymIdByOrigin(cr, "Payload", "Pb")
  val idPc = typeSymIdByOrigin(cr, "Payload", "Pc")
  assertTrue(idMk > 0, "import-scope: mk resolves to a user type")
  assertTrue(idPb != idPc, "import-scope: Pb's and Pc's Payload are distinct types")
  assertEqualInt(idMk, idPb, "import-scope: mk's return binds to Pb's Payload (Pa's declared import)")
  assertTrue(idMk != idPc, "import-scope: mk's return is not the last-registered Pc Payload")
}

// A concrete record with `impl Iface for Record` in package A must satisfy an
// `Iface` *parameter* of a free function imported from A when called from a
// consumer package B (the lyric-cache `Cache.get(Cache.inProcess(), …)` shape).
// Same-package this works (registerImplsFromItems keys the relation by SymbolId);
// cross-package it regressed because the impl relation was keyed off TypeIds
// that the consumer's scope re-resolved differently.
test "cross package impl satisfies interface at argument position" {
  val pkgAcme = parse(
    "package Acme\npub interface Store { func get(key: in String): Int }\npub ref record MemStore { var data: Int = 0 }\nimpl Store for MemStore { func get(key: in String): Int { 0 } }\npub func mkStore(): MemStore { MemStore(data = 0) }\npub func lookup(store: in Store, key: in String): Int { store.get(key) }\n"
  )
  val imports: List[ImportedPackage] = newList()
  imports.add(
    ImportedPackage(
      name = "Acme",
      items = pkgAcme.file.items,
      imports = collectImportNames(pkgAcme.file.imports),
      wholeImports = collectWholeImportNames(pkgAcme.file.imports)
    )
  )
  val app = parse("package App\nimport Acme\nfunc run(): Int { lookup(mkStore(), \"k\") }\n")
  val cr = checkWithImportedPackages(app.file, imports)
  assertFalse(hasDiagCode(cr, "T0043"), "cross-package: MemStore satisfies Store parameter (no T0043)")
}

// #1980: `let` bindings are immutable like `val`; reassigning one must emit T0087.
test "let no reassign" {
  val src = "package P\nfunc f(): Unit {\n  let x = 1\n  x = 2\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0087"), "reassigning a `let`: T0087")
  // #3009: the message must name all three immutable binding forms, so a user
  // reassigning a `let` sees their binding kind mentioned.
  assertTrue(Str.contains(diagMessageFor(cr, "T0087"), "`val`/`let`/`in`"), "T0087 message names val/let/in")
}

// #1993: an `inout val` argument must emit T0085.
test "inout arg immutable rejected" {
  val src = "package P\nfunc g(x: inout Int): Unit { x = 5 }\nfunc f(): Unit {\n  val y = 0\n  g(y)\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0085"), "inout arg is a val: T0085")
}

// #1993: an `inout` literal argument must emit T0085.
test "inout arg literal rejected" {
  val src = "package P\nfunc g(x: inout Int): Unit { x = 5 }\nfunc f(): Unit { g(0) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0085"), "inout arg is a literal: T0085")
}

// #1994: forwarding an `out` binding to another `out` param must not emit T0085.
test "out arg forwarded out binding ok" {
  val src = "package P\nfunc g(x: out Int): Unit { x = 5 }\nfunc h(y: out Int): Unit { g(y) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0085"), "forwarding out binding to out param: no T0085")
}

// #2010: exposed-record constructor returns the record type.
test "exposed rec ctor returns type" {
  val ok = "package P\nexposed record Point { x: Int; y: Int }\nfunc f(): Unit { val p: Point = Point(x = 1, y = 2) }\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0060"), "exposed-rec ctor returns the record type: no T0060")
}

// #2030: multiple out params — only the unassigned one emits T0086.
test "out multiple one unassigned" {
  val src = "package P\nfunc f(x: out Int, y: out Int): Unit { x = 1 }\n"
  val diags = parseCheck(src)
  assertTrue(hasDiagCode(diags, "T0086"), "T0086 fires for the unassigned out param")
  var count = 0
  var i = 0
  while i < diags.diagnostics.count {
    if diags.diagnostics[i].code == "T0086" {
      count = count + 1
    }
    i = i + 1
  }
  assertEqualInt(count, 1, "exactly one T0086 for the unassigned param")
}

// #2038: a body-less function (interface/extern signature) with an `out` param
// must not falsely trigger T0086.
test "out body less no false t0086" {
  val src = "package P\ninterface I { func f(x: out Int): Unit }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "body-less interface method: no false T0086")
}

// #2074: array[N, T] element inference returns T, not TyError.
test "index array element typed" {
  val src = "package P\nfunc f(a: in array[10, Long]): Int { a[0] }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "array[N,Long] element is Long, mismatches Int return")
}

// #2074: List[T] element inference returns T.
// #7737: indexing types the element only for the stdlib `List` (by
// identity), so the stdlib package is in scope here rather than a local
// same-named extern.
test "index list element typed" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in List[Long]): Int { xs[0] }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertTrue(hasDiagCode(cr, "T0070"), "List[Long] element is Long, mismatches Int return")
}

// #2079: EResult inside an `ensures:` clause types as the function's return type.
test "result expr typed in ensures" {
  val ok = "package P\nfunc h(x: in Int): Bool ensures: result == true { x > 0 }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "result in ensures: no type error when types agree")
}

// #2025: PParen pattern should trigger T0102 when it wraps a constructor sub-pattern.
test "opaque paren pattern crack rejected" {
  val imp = importedItemsOf("package Lib\npub opaque type Box { item: Int }\n")
  val pr = parse("package App\nfunc f(b: in Box): Int { match b { case (Box(x)) -> 1; case _ -> 0 } }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0102"), "PParen wrapping PConstructor: T0102 for opaque crack")
}

// #2025: POr with a cracking sub-pattern should trigger T0102.
test "opaque or pattern crack rejected" {
  val imp = importedItemsOf("package Lib\npub opaque type Box { item: Int }\n")
  val pr = parse("package App\nfunc f(b: in Box): Int { match b { case Box(x) | _ -> 1 } }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0102"), "POr with PConstructor sub-pattern: T0102 for opaque crack")
}

// #2025: POr with only binding/wildcard sub-patterns should NOT trigger T0102.
test "opaque or binding pattern ok" {
  val imp = importedItemsOf("package Lib\npub opaque type Box { item: Int }\n")
  val pr = parse("package App\nfunc f(b: in Box): Int { match b { case other | _ -> 0 } }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0102"), "POr with bindings only: no T0102")
}

// #2140: then-branch diverging is Never and is absorbed — the if takes the else type.
test "if then diverging branch absorbed" {
  val src = "package P\nfunc f(c: in Bool): Int { if c { return 0 } else { 1 } }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "if then-diverge: then-return is Never, unifies to Int")
}

// #2141: else-if chain unifies arms.
test "else if chain unify" {
  val ok = "package P\nfunc f(a: in Bool, b: in Bool): Int { if a { 1 } else if b { 2 } else { 3 } }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "else-if chain: all Int arms unify")
  val bad = "package P\nfunc f(a: in Bool, b: in Bool): Int { if a { 1 } else if b { \"s\" } else { 3 } }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0067"), "else-if chain: String arm mismatches T0067")
}

// #2202: or-pattern binding does not double-bind (POr processes first alternative only).
test "match or pattern no double bind" {
  val src = "package P\nunion C { case A(n: Int); case B(n: Int) }\nfunc f(c: in C): Int { match c { case A(v) | B(v) -> v } }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "or-pattern: no double-bind, arm body uses v cleanly")
}

// #2208: a parameter named `result` exercises the same code path as a local named `result`.
test "param named result shadows keyword" {
  val src = "package P\nfunc f(result: in String): Unit {\n  val s: String = result\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "param named result: reads as String, not return type")
}

// #2209: EResult in ensures clause still types as return type (no user binding in scope).
test "result in ensures types as return" {
  val ok = "package P\nfunc h(x: in Int): Bool ensures: result == true { x > 0 }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "result in ensures: types as return type Bool")
}

// #1957: internal function cross-package visibility (no T0097).
test "visibility internal func allowed" {
  val imp = importedItemsOf("package Lib\ninternal func helper(x: in Int): Int { x }\n")
  val pr = parse("package App\nfunc f(): Int { helper(3) }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(not hasDiagCode(cr, "T0097"), "internal imported func cross-package: no T0097")
}

// #1957: multi-segment type path to a package-private type emits T0097.
test "visibility multi segment private type rejected" {
  val imp = importedItemsOf("package Lib\nrecord Widget { x: Int }\n")
  val pr = parse("package App\nfunc f(w: in Lib.Widget): Int { 0 }\n")
  val cr = checkWithImports(pr.file, imp)
  assertTrue(hasDiagCode(cr, "T0097"), "package-private type via multi-segment path: T0097")
}

// #2239: slice[T] parameter — findGenericInPair handles TySlice.
test "generic return slice param instantiated" {
  val src = "package P\ngeneric[T] func head(xs: in slice[T]): T { xs[0] }\nfunc f(bs: in slice[Byte]): Char { head(bs) }\n"
  assertTrue(
    hasDiagCode(parseCheck(src), "T0070"),
    "generic slice param: head(slice[Byte]) returns Byte, mismatches Char"
  )
}

// #2220: user function shadows imported function with same name/arity/param type.
test "user func shadows import by return type" {
  val libSrc = "package Lib\npub func mk(s: in String): Int { 0 }\n"
  val libPr = parse(libSrc)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    importedItems.add(libPr.file.items[i])
    i = i + 1
  }
  val src = "package App\nfunc mk(s: in String): Bool { true }\nfunc f(): Unit { val b: Bool = mk(\"x\") }\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(not hasDiagCode(cr, "T0060"), "user mk(String):Bool shadows import mk(String):Int — Bool binding clean")
}

// #2221: empty-literal slice arg selects the correct overload via TyError-wildcard.
test "empty literal selects slice overload" {
  val libSrc = "package Lib\npub func mk(n: in Int, xs: in slice[String]): Int { 0 }\npub func mk(n: in Int, s: in String): Bool { true }\n"
  val libPr = parse(libSrc)
  val importedItems: List[Item] = newList()
  var i = 0
  while i < libPr.file.items.count {
    importedItems.add(libPr.file.items[i])
    i = i + 1
  }
  val src = "package App\nfunc f(): Unit { val n: Int = mk(1, []) }\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(not hasDiagCode(cr, "T0060"), "empty-literal [] arg selects slice[String] overload: Int binding clean")
}

// #2307: cross-package acceptance — impl PkgA.Greeter for Hello, pass Hello to PkgA.Greeter param.
test "interface subtyping cross package acceptance" {
  val pkgA = parse(
    "package PkgA\npub interface Greeter {\n  func greet(): String\n}\npub func useG(g: in Greeter): String { \"\" }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nrecord Hello { x: Int }\nimpl Greeter for Hello {\n  func greet(): String { \"hi\" }\n}\nfunc f(): Unit {\n  val s = useG(Hello(x = 1))\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(
    not hasDiagCode(cr, "T0043"),
    "cross-package impl acceptance: Hello (impl PkgA.Greeter) accepted at PkgA.Greeter param"
  )
}

// #2275: range-typed params comment collapsed to one line — the behaviour unchanged.
test "range subtype arithmetic clean" {
  // range-typed params must be numeric/ordered; TyRefined wraps the base prim.
  val src = "package P\nfunc f(a: in Int range 0 ..= 150): Bool {\n  val n = a + 1\n  a < 100\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "range-subtype: arithmetic and comparison clean")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: ELambda typing.
// ─────────────────────────────────────────────────────────────────────────────
test "lambda annotated params inferred" {
  val src = "package P\nfunc f(): Unit {\n  val fn = { x: Int -> x + 1 }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "lambda with annotated Int param: no errors")
}

test "a lambda bound with no annotation and an unannotated parameter is T0231" {
  val src = "package P\nfunc f(): Unit {\n  val fn = { x -> x }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0231"), "no expected function type fixes the parameter's type")
}

test "a lambda whose parameter types an expected function type gives is not T0231" {
  val src = "package P\nfunc f(): Unit {\n  val fn: (Int) -> Int = { x -> x }\n}\n"
  val cr = parseCheck(src)
  assertFalse(hasDiagCode(cr, "T0231"), "the annotated binding's function type fixes x")
}

test "lambda body type error reported" {
  val src = "package P\nfunc f(): Unit {\n  val fn = { x: Int -> x + true }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0030") or hasDiagCode(cr, "T0031"), "lambda body type mismatch: error reported")
}

// ─────────────────────────────────────────────────────────────────────────────
// A2 (docs/59 §5.1): bidirectional lambda parameter typing — unannotated
// lambda params adopt the expected function type at call-argument and
// annotated-binding positions, so lambda bodies are actually checked.
// ─────────────────────────────────────────────────────────────────────────────
test "unannotated lambda param typed from callee signature" {
  val src = "package P\nfunc apply(f: in (Int) -> Int, x: in Int): Int {\n  f(x)\n}\nfunc g(): Int {\n  apply({ n -> n + 1 }, 3)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "lambda param typed Int from apply's signature: no errors")
}

test "lambda-arg body type error diagnosed via expected param type" {
  // Before A2 the param was TyError so `n + true` passed silently.
  val src = "package P\nfunc apply(f: in (Int) -> Int, x: in Int): Int {\n  f(x)\n}\nfunc g(): Int {\n  apply({ n -> n + true }, 3)\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0030") or hasDiagCode(cr, "T0031"),
    "Int param makes `n + true` a diagnosed arithmetic mismatch"
  )
}

test "lambda-arg return mismatch diagnosed against expected ret" {
  // With the param typed, the body's Int result no longer unifies with the
  // expected `(Int) -> Bool` — the standard argument check reports it.
  val src = "package P\nfunc applyB(f: in (Int) -> Bool, x: in Int): Bool {\n  f(x)\n}\nfunc g(): Bool {\n  applyB({ n -> n + 1 }, 3)\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0043"), "(Int) -> Int lambda at (Int) -> Bool param: T0043")
}

test "annotated binding types unannotated lambda param" {
  val src = "package P\nfunc f(): Unit {\n  val fn: (Int) -> Bool = { x -> x > 0 }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "declared (Int) -> Bool binding types the lambda param: no errors")
}

test "annotated binding lambda return mismatch diagnosed" {
  val src = "package P\nfunc f(): Unit {\n  val fn: (Int) -> Bool = { x -> x + 1 }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0060"), "declared (Int) -> Bool but body yields Int: T0060")
}

test "generic callee lambda param typed by substitution from sibling arg" {
  // T is inferred Int from the second argument; the lambda's expected type
  // becomes (Int) -> Bool after TyParam substitution.
  val src = "package P\nfunc pick[T](f: in (T) -> Bool, x: in T): T {\n  x\n}\nfunc g(): Int {\n  pick({ n -> n > 0 }, 5)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "generic expectation substituted to (Int) -> Bool: no errors")
}

test "generic callee lambda body error diagnosed after substitution" {
  val src = "package P\nfunc pick[T](f: in (T) -> Bool, x: in T): T {\n  x\n}\nfunc g(): Int {\n  pick({ n -> n + true }, 5)\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0030") or hasDiagCode(cr, "T0031"),
    "substituted Int param makes `n + true` a diagnosed mismatch"
  )
}

test "unresolved generic expectation degrades to lenient" {
  // The generic T occurs only in the lambda's own parameter position, so no
  // sibling argument determines it — the leftover TyParam is erased to TyError
  // and the lambda body stays lenient (no false rejection of `n > 0`).  Nothing
  // can fix T, so the call itself is T0224, as for an imported generic (D1380).
  val src = "package P\nfunc only[T](f: in (T) -> Bool): Bool {\n  true\n}\nfunc g(): Bool {\n  only({ n -> n > 0 })\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 1, "one error: the call (" + diagCodesOf(cr) + ")")
  assertTrue(hasDiagCode(cr, "T0224"), "T of `only` is not fixed by anything: T0224")
}

test "arity-mismatched lambda expectation degrades to lenient params" {
  // A two-param lambda at a one-param slot: the expectation is unusable, so
  // params degrade to TyError (no body false positives) and the standard
  // argument check reports the function-shape mismatch.
  val src = "package P\nfunc apply(f: in (Int) -> Int, x: in Int): Int {\n  f(x)\n}\nfunc g(): Int {\n  apply({ a, b -> a }, 3)\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0043"), "two-param lambda at (Int) -> Int param: T0043, not a crash")
}

test "named lambda arg typed via param-name pairing" {
  val src = "package P\nfunc apply(f: in (Int) -> Int, x: in Int): Int {\n  f(x)\n}\nfunc g(): Int {\n  apply(x = 3, f = { n -> n + true })\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0030") or hasDiagCode(cr, "T0031"),
    "named-arg lambda still gets the (Int) -> Int expectation"
  )
}

// A generic call's type arguments are inferred from each argument paired
// with the parameter it names, not the parameter at its source position
// (#8240): `pick(y = 5000000000, x = a)` binds `B` to `Long`, so its result
// is a `Box[Long]`, not a `Box[Int]` holding a `Long`.
test "named arguments out of order bind the type parameters they name" {
  val decls = "package P\nrecord Box[T] { v: T }\nfunc pick[A, B](x: inout A, y: in B): Box[B] = Box(v = y)\n"
  val longs = decls + "func f(): Unit {\n  var a = 1\n  val l: Box[Long] = pick(y = 5000000000, x = a)\n}\n"
  assertEqualInt(diagCount(parseCheck(longs)), 0, "Box[Long]: " + diagCodesOf(parseCheck(longs)))
  val strs = decls + "func f(): Unit {\n  var a = 1\n  val l: Box[String] = pick(y = \"s\", x = a)\n}\n"
  assertEqualInt(diagCount(parseCheck(strs)), 0, "Box[String]: " + diagCodesOf(parseCheck(strs)))
  val wrong = decls + "func f(): Unit {\n  var a = 1\n  val l: Box[Int] = pick(y = \"s\", x = a)\n}\n"
  assertTrue(hasDiagCode(parseCheck(wrong), "T0060"), "a Box[String] is not a Box[Int]")
  val mixed = decls + "func f(): Unit {\n  var a = 1\n  val l: Box[String] = pick(a, y = \"s\")\n}\n"
  assertEqualInt(diagCount(parseCheck(mixed)), 0, "positional then named: " + diagCodesOf(parseCheck(mixed)))
}

test "a dot-named generic method pairs named arguments by name" {
  val src = "package P\nrecord Box { n: Int }\nfunc Box.second[A, B](self: in Box, x: in A, y: in B): B = y\nfunc f(): Unit {\n  val b = Box(n = 1)\n  val s: String = b.second(y = \"s\", x = 1)\n  val t: String = Box.second(b, y = \"s\", x = 1)\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "both call forms: " + diagCodesOf(parseCheck(src)))
}

test "a where bound is checked against the argument its parameter names" {
  val decls = "package P\n@derive(Add)\nrecord Meters { value: Int }\nrecord Plain { value: Int }\nfunc both[A, B](a: in A, b: in B): Unit where B: Add {\n}\n"
  val ok = decls + "func f(): Unit {\n  both(b = Meters(value = 1), a = Plain(value = 2))\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0108"), "B is Meters: no T0108")
  val bad = decls + "func f(): Unit {\n  both(b = Plain(value = 1), a = Meters(value = 2))\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0108"), "B is Plain: T0108")
}

// A method call on a primitive receiver resolves to the primitive's
// dot-named function and is checked against it (#8217): its result type,
// its arity, its argument types, and an `inout` receiver's place.
test "a method call on a primitive resolves to its dot-named function" {
  val decls = "package P\nfunc Int.twice(self: in Int): Int = self * 2\nfunc Int.inc(self: inout Int): Unit {\n  self = self + 1\n}\nfunc String.shout(self: in String, n: in Int): String = self\n"
  val ok = decls +
    "func f(): Unit {\n  var m = 3\n  m.inc()\n  val a: Int = m.twice()\n  val b: String = \"s\".shout(2)\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "well-typed calls: " + diagCodesOf(parseCheck(ok)))
  val ret = decls + "func f(): Unit {\n  val s: String = (3).twice()\n}\n"
  assertTrue(hasDiagCode(parseCheck(ret), "T0060"), "an Int result bound to a String")
  val arity = decls + "func f(): Unit {\n  val n = (3).twice(1)\n}\n"
  assertTrue(hasDiagCode(parseCheck(arity), "T0042"), "one argument too many")
  val argTy = decls + "func f(): Unit {\n  val s = \"s\".shout(\"x\")\n}\n"
  assertTrue(hasDiagCode(parseCheck(argTy), "T0043"), "a String where an Int is expected")
  val place = decls + "func f(): Unit {\n  val k = 3\n  k.inc()\n}\n"
  assertTrue(hasDiagCode(parseCheck(place), "T0166"), "an inout receiver that is a val")
}

test "function-typed local callee threads expectation to lambda arg" {
  val src = "package P\nfunc g(h: in ((Int) -> Int, Int) -> Int): Int {\n  h({ n -> n + true }, 3)\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0030") or hasDiagCode(cr, "T0031"),
    "function-typed value callee: lambda param typed positionally"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: EAssign in expression position.
// ─────────────────────────────────────────────────────────────────────────────
test "assign stmt type mismatch rejected" {
  val src = "package P\nfunc f(): Unit {\n  var x = 0\n  x = true\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0063"), "assignment with type mismatch: T0063")
}

test "assign stmt same type ok" {
  val src = "package P\nfunc f(): Unit {\n  var x = 0\n  x = 5\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0063"), "assignment with same type: no T0063")
}

test "assign stmt immutable binding rejected" {
  val src = "package P\nfunc f(): Unit {\n  val x = 0\n  x = 5\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0087"), "assignment to val: T0087")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: EForall/EExists quantifiers.
// ─────────────────────────────────────────────────────────────────────────────
test "forall quantifier returns bool" {
  val src = "package P\nfunc f(): Bool {\n  forall(x: Int) x >= 0\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "forall quantifier: returns Bool, no errors")
}

test "exists quantifier returns bool" {
  val src = "package P\nfunc f(): Bool {\n  exists(x: Int) x > 0\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "exists quantifier: returns Bool, no errors")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: tuple-destructure sub-bindings.
// ─────────────────────────────────────────────────────────────────────────────
test "tuple destructure sub-bindings typed" {
  // `val (a, b) = (1, true)` — `a` should be typed Int, `b` Bool, so using
  // them in a numeric context must not produce a false T0030.
  val src = "package P\nfunc f(): Int {\n  val (a, b) = (1, true)\n  a + 1\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0030"), "tuple sub-binding a typed as Int: no T0030 on a+1")
}

test "tuple destructure sub-binding type mismatch" {
  // `b` is Bool; using it as Int should fire T0030.
  val src = "package P\nfunc f(): Int {\n  val (a, b) = (1, true)\n  b + 1\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0030"), "tuple sub-binding b typed as Bool: T0030 on b+1")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: record constructor argument type checking (C2).
// ─────────────────────────────────────────────────────────────────────────────
test "ctor named arg type mismatch rejected" {
  val src = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val _ = Point(x = true, y = 2) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0104"), "ctor named arg type mismatch: T0104")
}

test "ctor named arg type match ok" {
  val src = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val _ = Point(x = 1, y = 2) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0104"), "ctor named arg type match: no T0104")
}

test "ctor positional arg type mismatch rejected" {
  val src = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val _ = Point(true, 2) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0104"), "ctor positional arg type mismatch: T0104")
}

test "ctor positional arg too many rejected" {
  val src = "package P\nrecord Point { x: Int; y: Int }\nfunc f(): Unit { val _ = Point(1, 2, 3) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0104"), "ctor positional too many: T0104")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: impl conformance — parameter and return type checking (C11).
// ─────────────────────────────────────────────────────────────────────────────
test "impl param type mismatch rejected" {
  val src = "package P\n" + "interface Adder { func add(x: in Int): Int }\n" + "record R {}\n" +
    "impl Adder for R { func add(x: in String): Int { 0 } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0106"), "impl param type mismatch: T0106")
}

test "impl return type mismatch rejected" {
  val src = "package P\n" + "interface Namer { func name(): String }\n" + "record R {}\n" +
    "impl Namer for R { func name(): Int { 0 } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0107"), "impl return type mismatch: T0107")
}

test "impl param and return match ok" {
  val src = "package P\n" + "interface Adder { func add(x: in Int): Int }\n" + "record R {}\n" +
    "impl Adder for R { func add(x: in Int): Int { 0 } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0106"), "impl param type match: no T0106")
  assertTrue(not hasDiagCode(cr, "T0107"), "impl return type match: no T0107")
}

// #6417: an impl method that mirrors the interface's `self: in Self` spelling
// verbatim must conform — `substitutesSelf` previously ran on the
// INTERFACE side of the C11 comparison only, so an impl-side literal `Self`
// (unsubstituted `TySelf`) could never equal the substituted concrete
// target type, and the impl was rejected even though it matches the
// interface exactly.
test "impl method with Self receiver (matching interface) conforms, no T0106" {
  val src = "package P\n" + "interface Tagger { func tag(self: in Self): Int }\n" + "record R { seed: Int }\n" +
    "impl Tagger for R { func tag(self: in Self): Int { self.seed } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0106"), "impl Self receiver matching interface Self receiver: no T0106")
}

test "impl method with Self in a non-receiver param conforms, no T0106" {
  val src = "package P\n" + "interface Combiner { func combine(self: in Self, other: in Self): Int }\n" +
    "record R { v: Int }\n" +
    "impl Combiner for R { func combine(self: in Self, other: in Self): Int { self.v + other.v } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0106"), "impl Self non-receiver param matching interface Self param: no T0106")
}

test "impl method with Self return type conforms, no T0107" {
  val src = "package P\n" + "interface Cloner { func dup(self: in Self): Self }\n" + "record R { v: Int }\n" +
    "impl Cloner for R { func dup(self: in Self): Self { R(v = self.v) } }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0107"), "impl Self return matching interface Self return: no T0107")
}

test "impl Self receiver still rejects a genuinely wrong param type, T0106" {
  // Self in the receiver conforms, but a mismatched second parameter must
  // still be rejected — the fix substitutes Self on both sides, it does not
  // weaken the underlying comparison.
  val src = "package P\n" + "interface Adder2 { func add(self: in Self, x: in Int): Int }\n" + "record R { v: Int }\n" +
    "impl Adder2 for R { func add(self: in Self, x: in String): Int { self.v } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0106"), "impl Self receiver ok, but String-vs-Int second param still: T0106")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: where T: Marker bound satisfaction (H15).
// ─────────────────────────────────────────────────────────────────────────────
test "where bound satisfied ok" {
  val src = "package P\n@derive(Add)\nrecord Meters { value: Int }\nfunc add2[T](a: in T, b: in T): T where T: Add { default() }\nfunc f(): Meters { add2(Meters(value = 1), Meters(value = 2)) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0108"), "where-bound Add satisfied by @derive(Add): no T0108")
}

// An unsupplied parameter is padded with an inference variable, not the hole:
// it binds nothing, so a later or earlier argument still fixes the type
// parameter and the call's result is the concrete type.
test "a defaulted generic parameter left unsupplied binds nothing" {
  val src = "package P\nunion Option[T] { case Some(value: T); case None }\nfunc pick[T](a: in T, b: in Option[T] = None): T { a }\n" +
    "func f(): Int { pick(5) }\nfunc g(): String { pick(\"x\") }\n"
  assertEqual(diagCodesOf(parseCheck(src)), "", "pick(5) is Int and pick(\"x\") is String")
  val bad = "package P\nunion Option[T] { case Some(value: T); case None }\nfunc pick[T](a: in T, b: in Option[T] = None): T { a }\nfunc f(): String { pick(5) }\n"
  assertTrue(diagCount(parseCheck(bad)) > 0, "pick(5) is not a String")
  val open = "package P\nunion Option[T] { case Some(value: T); case None }\nfunc both[T](a: in Option[T], b: in T): T { b }\n" +
    "func f(): Int { both(None, 5) }\n"
  assertEqual(diagCodesOf(parseCheck(open)), "", "both(None, 5) is Int: the later argument fixes T")
}

// Component-wise derives on records (D155): only Add and Sub, only on a
// non-generic record whose fields share one numeric primitive type and which
// has no invariant (T0152).
test "a homogeneous numeric record may derive Add and Sub" {
  val src = "package P\n@derive(Add, Sub)\nrecord V { x: Float\n y: Float }\nfunc f(a: in V, b: in V): V { a + b - b }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "Vec2-shaped record")
}

test "record arithmetic derives outside the homogeneous numeric shape are T0152" {
  val mixed = "package P\n@derive(Add)\nrecord V { x: Float\n y: Double }\n"
  assertTrue(hasDiagCode(parseCheck(mixed), "T0152"), "mixed field types")
  val nonNumeric = "package P\n@derive(Sub)\nrecord V { x: Int\n name: String }\n"
  assertTrue(hasDiagCode(parseCheck(nonNumeric), "T0152"), "a String field")
  val mul = "package P\n@derive(Mul)\nrecord V { x: Int }\n"
  assertTrue(hasDiagCode(parseCheck(mul), "T0152"), "Mul")
  val generic1 = "package P\n@derive(Add)\nrecord V[T] { x: T }\n"
  assertTrue(hasDiagCode(parseCheck(generic1), "T0152"), "generic record")
  val inv = "package P\n@derive(Add)\nrecord V { x: Int\n invariant: x >= 0 }\n"
  assertTrue(hasDiagCode(parseCheck(inv), "T0152"), "a record with an invariant")
  val empty = "package P\n@derive(Add)\nrecord V { }\n"
  assertTrue(hasDiagCode(parseCheck(empty), "T0152"), "no fields")
}

test "compound arithmetic on a record needs a variable or field target" {
  val src = "package P\n@derive(Add)\nrecord V { x: Int }\nref record W { var v: V }\nfunc g(): W { W(v = V(x = 0)) }\nfunc f(v: in V) { g().v += v }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0134"), "a field of a call result")
}

test "compound arithmetic on a record without the derive is T0030" {
  val plain = "package P\nrecord V { x: Int }\nfunc f(a: in V, b: in V) {\n var r = a\n r += b\n}\n"
  assertTrue(hasDiagCode(parseCheck(plain), "T0030"), "+= without derives Add")
  val sub = "package P\n@derive(Add)\nrecord V { x: Int }\nfunc f(a: in V, b: in V) {\n var r = a\n r -= b\n}\n"
  assertTrue(hasDiagCode(parseCheck(sub), "T0030"), "-= with only derives Add")
  val ok = "package P\n@derive(Add)\nrecord V { x: Int }\nfunc f(a: in V, b: in V) {\n var r = a\n r += b\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0030"), "+= with derives Add")
}

test "== on a record with a function field is T0153" {
  val bad = "package P\nrecord H { f: (Int) -> Int }\nfunc g(a: in H, b: in H): Bool { a == b }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0153"), "a function field")
  val nested = "package P\nrecord Box[T] { value: T }\nrecord H { f: (Int) -> Int }\nfunc g(a: in Box[Box[H]], b: in Box[Box[H]]): Bool { a == b }\n"
  assertTrue(hasDiagCode(parseCheck(nested), "T0153"), "a function field under a generic record nested in itself")
  val mutable = "package P\nref record H { var f: (Int) -> Int }\nfunc g(a: in H, b: in H): Bool { a == b }\n"
  assertTrue(not hasDiagCode(parseCheck(mutable), "T0153"), "a mutable record keeps identity")
}

// The `Plain` marker (D155, docs/67 §4.5): computed from structure, valid in
// `where` clauses only, and a T0108 says which part of the type defeats it.
func plainSrc(decls: in String, arg: in String): String {
  "package P\n" + decls + "func need[T](x: in T): Unit where T: Plain {\n}\nfunc f(v: in " + arg +
    "): Unit {\n  need(v)\n}\n"
}

test "Plain accepts scalars, enums, value records, distinct types and arrays of them" {
  val decls = "record Vec3 { x: Float\n y: Float\n z: Float }\nrecord Seg { a: Vec3\n b: Vec3 }\nenum Color {\n  case Red\n  case Green\n}\ntype Meters = Float\n"
  for arg in ["Int", "Float", "Double", "Bool", "Byte", "Char", "Vec3", "Seg", "Color", "Meters", "array[4, Vec3]"] {
    val cr = parseCheck(plainSrc(decls, arg))
    assertTrue(not hasDiagCode(cr, "T0108"), arg + " is Plain: " + diagCodesOf(cr))
  }
}

test "Plain rejects references, range subtypes, invariants, var fields and opaque types" {
  val decls = "type Age = Int range 0 ..= 150\nrecord Pos { n: Int\n invariant: n >= 0 }\nref record Cell { var n: Int }\nrecord Named { name: String }\nopaque type Secret { token: Int }\nunion Shape {\n  case Dot\n}\n"
  for arg in ["String", "Age", "Pos", "Cell", "Named", "Secret", "Shape", "array[2, String]", "slice[Int]"] {
    val cr = parseCheck(plainSrc(decls, arg))
    assertTrue(hasDiagCode(cr, "T0108"), arg + " is not Plain: " + diagCodesOf(cr))
  }
}

test "a Plain violation names the offending part" {
  val decls = "record Named { name: String }\nrecord Outer { inner: Named }\ntype Age = Int range 0 ..= 150\n"
  val nested = parseCheck(plainSrc(decls, "Outer"))
  assertTrue(
    diagMessagesContain(nested, "field 'inner' of 'Outer'"),
    "path to the field: " + diagMessageFor(nested, "T0108")
  )
  assertTrue(
    diagMessagesContain(nested, "'String' is a reference"),
    "the leaf reason: " + diagMessageFor(nested, "T0108")
  )
  val range = parseCheck(plainSrc(decls, "Age"))
  assertTrue(diagMessagesContain(range, "tryFrom"), "the range-subtype hint: " + diagMessageFor(range, "T0108"))
}

test "Plain is satisfied inside a generic caller that is itself Plain-bounded" {
  val src = "package P\nfunc need[T](x: in T): Unit where T: Plain {\n}\nfunc outer[U](x: in U): Unit where U: Plain {\n  need(x)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0108"), "an unresolved type parameter passes through")
}

test "Plain cannot be derived" {
  val src = "package P\n@derive(Plain)\nrecord V { x: Int }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0172"), "T0172")
}

// The `spawn` rules (D404): what crosses a `spawn` must be `Send` (T0225), and
// a spawned call must not reach a non-`Send` module-level value (T0226).
func spawnSrc(decls: String, body: String): String {
  "package P\nimport Std.CollectionsHost\nimport Std.Core\n" + decls + "async func run(): Unit {\n  scope {\n" + body +
    "  }\n}\n"
}

func checkSpawn(decls: String, body: String): CheckResult {
  checkWithImportedPackages(parse(spawnSrc(decls, body)).file, stdCtorPackages())
}

test "T0225: a List argument of a spawned call" {
  val r = checkSpawn(
    "async func fill(xs: in List[Int]): Unit {\n}\n",
    "    val xs: List[Int] = newList()\n    val t = spawn fill(xs)\n    await t\n"
  )
  assertTrue(hasDiagCode(r, "T0225"), "a List is not Send: " + diagCodesOf(r))
  assertTrue(diagMessagesContain(r, "argument 'xs'"), "names the argument: " + diagMessageFor(r, "T0225"))
  assertTrue(diagMessagesContain(r, "protected type"), "says how to share it: " + diagMessageFor(r, "T0225"))
}

test "Send arguments of a spawned call are accepted" {
  val decls = "protected type Total {\n  var sum: Int = 0\n  entry add(n: in Int) {\n    sum = sum + n\n  }\n}\n" +
    "record Pt { x: Int\n y: Int }\nunion Shape { case Dot(p: Pt)\n case Empty }\n" +
    "async func use(t: in Total, s: in slice[Int], p: in Pt, o: in Option[Shape], name: in String): Unit {\n  t.add(s.length)\n}\n"
  val body = "    val t = Total()\n    val h = spawn use(t, [1, 2], Pt(x = 1, y = 2), Some(value = Empty), \"n\")\n    await h\n"
  val r = checkSpawn(decls, body)
  assertTrue(not hasDiagCode(r, "T0225"), "protected, slice, value record, union, String: " + diagCodesOf(r))
}

test "T0225: a record with a var field, a nested List, and an inout argument" {
  val ref = checkSpawn(
    "record Cell { var n: Int }\nasync func bump(c: in Cell): Unit {\n}\n",
    "    val h = spawn bump(Cell(n = 1))\n    await h\n"
  )
  assertTrue(diagMessagesContain(ref, "'var' field"), "a var field gives identity: " + diagMessageFor(ref, "T0225"))
  val nested = checkSpawn(
    "record Bag { items: List[Int] }\nasync func look(b: in Bag): Unit {\n}\n",
    "    val h = spawn look(Bag(items = newList()))\n    await h\n"
  )
  assertTrue(diagMessagesContain(nested, "field 'items'"), "the leaf field: " + diagMessageFor(nested, "T0225"))
  val io = checkSpawn(
    "async func set(n: inout Int): Unit {\n  n = 2\n}\n",
    "    var n = 1\n    val h = spawn set(n)\n    await h\n"
  )
  assertTrue(diagMessagesContain(io, "'inout'"), "an inout argument: " + diagCodesOf(io))
}

test "T0225: a type parameter needs a Send bound" {
  val bad = "package P\nasync func work[T](x: in T): Unit {\n}\nasync func run[T](x: in T): Unit {\n  scope {\n    val h = spawn work(x)\n    await h\n  }\n}\n"
  val r = parseCheck(bad)
  assertTrue(diagMessagesContain(r, "where T: Send"), "suggests the bound: " + diagCodesOf(r))
  val good = "package P\nasync func work[T](x: in T): Unit where T: Send {\n}\nasync func run[T](x: in T): Unit where T: Send {\n  scope {\n    val h = spawn work(x)\n    await h\n  }\n}\n"
  val g = parseCheck(good)
  assertTrue(not hasDiagCode(g, "T0225") and not hasDiagCode(g, "T0051"), "a Send bound: " + diagCodesOf(g))
  val inst = "package P\nimport Std.CollectionsHost\nfunc need[T](x: in T): Unit where T: Send {\n}\nfunc f(): Unit {\n  val xs: List[Int] = newList()\n  need(xs)\n}\n"
  val ir = checkWithImportedPackages(parse(inst).file, stdCtorPackages())
  assertTrue(hasDiagCode(ir, "T0108"), "a List does not satisfy Send: " + diagCodesOf(ir))
}

test "Send cannot be derived" {
  val src = "package P\n@derive(Send)\nrecord V { x: Int }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0172"), "T0172")
}

test "T0226: a spawned call that reaches a module-level Map" {
  val decls = "val cache: Map[String, Int] = newMap()\nfunc size(m: in Map[String, Int]): Int = 0\nfunc remember(k: in String): Int {\n  size(cache)\n}\nasync func work(k: in String): Unit {\n  if remember(k) > 0 {\n  }\n}\n"
  val r = checkSpawn(decls, "    val h = spawn work(\"a\")\n    await h\n")
  assertTrue(hasDiagCode(r, "T0226"), "the Map is reached: " + diagCodesOf(r))
  assertTrue(diagMessagesContain(r, "work -> remember"), "the chain: " + diagMessageFor(r, "T0226"))
  val safe = "val limit: Int = 3\nval names: slice[String] = [\"a\"]\nasync func work(k: in String): Unit {\n  if limit > names.length {\n  }\n}\n"
  val s = checkSpawn(safe, "    val h = spawn work(\"a\")\n    await h\n")
  assertTrue(not hasDiagCode(s, "T0226"), "Send module values are fine: " + diagCodesOf(s))
  val shadow = "val xs: Map[String, Int] = newMap()\nasync func work(k: in String): Unit {\n  val xs = 3\n  if xs > 1 {\n  }\n}\n"
  val sh = checkSpawn(shadow, "    val h = spawn work(\"a\")\n    await h\n")
  assertTrue(not hasDiagCode(sh, "T0226"), "a local that shadows the value: " + diagCodesOf(sh))
}

test "@sendable needs an axiom, and applies only to extern types, records and opaque types (T0227)" {
  val bare = parseCheck("package P\n@sendable\nrecord Cell { var n: Int }\n")
  assertTrue(diagMessagesContain(bare, "@axiom"), "no axiom: " + diagCodesOf(bare))
  val onFunc = parseCheck("package P\n@axiom(\"x\")\n@sendable\nfunc f(): Int = 1\n")
  assertTrue(hasDiagCode(onFunc, "T0227"), "a function: " + diagCodesOf(onFunc))
  val ok = "@axiom(\"Cell guards n with a lock\")\n@sendable\nref record Cell {\n  var n: Int\n}\nasync func bump(c: in Cell): Unit {\n}\n"
  val r = checkSpawn(ok, "    val h = spawn bump(Cell(n = 1))\n    await h\n")
  assertTrue(not hasDiagCode(r, "T0227") and not hasDiagCode(r, "T0225"), "an asserted type is Send: " + diagCodesOf(r))
}

// The receiver of a spawned method call and named arguments are labelled by
// what they bind, whichever way the call is written.
test "T0225: receivers and named arguments of a spawned call" {
  val inBody = checkSpawn(
    "record Cell {\n  var n: Int\n  async func get(self: in Cell): Int {\n    self.n\n  }\n}\n",
    "    val c = Cell(n = 1)\n    val h = spawn c.get()\n    await h\n"
  )
  assertTrue(hasDiagCode(inBody, "T0225"), "a method declared in the type: " + diagCodesOf(inBody))
  assertTrue(diagMessagesContain(inBody, "the receiver"), "names the receiver: " + diagMessageFor(inBody, "T0225"))
  val ufcs = checkSpawn(
    "record Cell { var n: Int }\nasync func Cell.peek(c: in Cell, k: in Int): Int {\n  k\n}\n",
    "    val c = Cell(n = 1)\n    val h = spawn c.peek(2)\n    await h\n"
  )
  assertTrue(
    diagMessagesContain(ufcs, "the receiver"),
    "a dot-named function called as a method: " + diagMessageFor(ufcs, "T0225")
  )
  assertTrue(
    not diagMessagesContain(ufcs, "argument 'k'"),
    "the Int argument is Send: " + diagMessageFor(ufcs, "T0225")
  )
  val valueRecv = checkSpawn(
    "record Pt {\n  x: Int\n  async func norm(self: in Pt): Int {\n    self.x\n  }\n}\n",
    "    val p = Pt(x = 3)\n    val h = spawn p.norm()\n    await h\n"
  )
  assertTrue(not hasDiagCode(valueRecv, "T0225"), "a value receiver is Send: " + diagCodesOf(valueRecv))
  val named = checkSpawn(
    "async func two(a: in Int, xs: in List[Int]): Unit {\n}\n",
    "    val l: List[Int] = newList()\n    val h = spawn two(xs = l, a = 1)\n    await h\n"
  )
  assertTrue(
    diagMessagesContain(named, "argument 'xs'"),
    "a named argument out of order: " + diagMessageFor(named, "T0225")
  )
  assertTrue(
    not diagMessagesContain(named, "argument 'a'"),
    "the Int stays unflagged: " + diagMessageFor(named, "T0225")
  )
}

test "T0225: a spawned call of a function value" {
  val src = "package P\nasync func run(f: in () -> Int): Unit {\n  scope {\n    val h = spawn f()\n    await h\n  }\n}\n"
  val r = parseCheck(src)
  assertTrue(diagMessagesContain(r, "function value"), "a closure's captures are unknown: " + diagCodesOf(r))
}

// `buffer[T]` (D185): a built-in type whose elements must be `Plain` (T0173),
// indexed and written like an array (T0157), with a runtime `.length`.
test "buffer[T] resolves, indexes and has a length" {
  val src = "package P\nfunc f(b: in buffer[Int]): Int {\n  b[0] + b.length\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "reads: " + diagCodesOf(parseCheck(src)))
  val rec = "package P\nrecord V { x: Float\n y: Float }\nfunc f(b: in buffer[V]): Float {\n  b[1].y\n}\n"
  assertEqualInt(diagCount(parseCheck(rec)), 0, "a record element: " + diagCodesOf(parseCheck(rec)))
  val loop = "package P\nfunc f(b: in buffer[Int]): Int {\n  var t = 0\n  for x in b {\n    t = t + x\n  }\n  t\n}\n"
  assertEqualInt(diagCount(parseCheck(loop)), 0, "for: " + diagCodesOf(parseCheck(loop)))
}

// docs/67 §9 (#8395): a buffer copied out of another place and written by the
// loop right after it.
test "W0030: a buffer copy written by the loop right after it" {
  val head = "package P\nfunc f(a: in buffer[Int]): Int {\n"
  val tail = "  b[0]\n}\n"
  val forLoop = head + "  var b = a\n  for i in 0 ..< 3 {\n    b[i] = i\n  }\n" + tail
  assertEqualInt(countDiagCode(parseCheck(forLoop), "W0030"), 1, "for: " + diagCodesOf(parseCheck(forLoop)))
  val nested = head +
    "  var b: buffer[Int] = a\n  var i = 0\n  while i < 3 {\n    if i > 0 {\n      b[i] += 1\n    }\n    i = i + 1\n  }\n" +
    tail
  val nestedBad = head + "  var b: buffer[Int] = a\n  while true {\n    if true {\n      b[0] += 1\n    }\n  }\n" + tail
  assertEqualInt(countDiagCode(parseCheck(nestedBad), "W0030"), 1, "while + if: " + diagCodesOf(parseCheck(nestedBad)))
  assertEqualInt(countDiagCode(parseCheck(nested), "W0030"), 0, "loop not directly after the var")
}

test "W0030 stays silent when the copy is not followed by a writing loop" {
  val head = "package P\nimport Std.Buffer\nfunc f(a: in buffer[Int]): Int {\n"
  val tail = "  b[0]\n}\n"
  val fresh = head + "  var b = filled(3, 0)\n  for i in 0 ..< 3 {\n    b[i] = i\n  }\n" + tail
  assertEqualInt(countDiagCode(parseCheck(fresh), "W0030"), 0, "a fresh buffer is not a copy")
  val readOnly = head + "  var b = a\n  var t = 0\n  for i in 0 ..< 3 {\n    t = t + b[i]\n  }\n" + tail
  assertEqualInt(countDiagCode(parseCheck(readOnly), "W0030"), 0, "a read-only loop")
  val otherTarget = head + "  var b = a\n  var c = filled(3, 0)\n  for i in 0 ..< 3 {\n    c[i] = i\n  }\n" + tail
  assertEqualInt(countDiagCode(parseCheck(otherTarget), "W0030"), 0, "the loop writes another buffer")
  val valBinding = head + "  val b = a\n  for i in 0 ..< 3 {\n    var c = filled(1, 0)\n    c[0] = i\n  }\n" + tail
  assertEqualInt(countDiagCode(parseCheck(valBinding), "W0030"), 0, "a val never writes")
}

test "a buffer element must be Plain: T0173" {
  for arg in ["String", "array[2, String]", "slice[Int]"] {
    val src = "package P\nimport Std.Collections\nfunc f(b: in buffer[" + arg + "]): Unit {\n}\n"
    assertTrue(hasDiagCode(parseCheck(src), "T0173"), arg + ": " + diagCodesOf(parseCheck(src)))
  }
  val range = "package P\ntype Age = Int range 0 ..= 150\nfunc f(b: in buffer[Age]): Unit {\n}\n"
  assertTrue(
    diagMessagesContain(parseCheck(range), "tryFrom"),
    "range subtype: " + diagMessageFor(parseCheck(range), "T0173")
  )
  val genericSrc = "package P\nfunc f[T](b: in buffer[T]): Unit {\n}\n"
  assertTrue(not hasDiagCode(parseCheck(genericSrc), "T0173"), "an unresolved parameter is checked where it is bound")
}

test "a slice element is never written in place: T0157 (docs/01 §2.7)" {
  val plain = parseCheck("package P\nfunc f(xs: in slice[Int]): Int {\n  var s = xs\n  s[0] = 1\n  s[0]\n}\n")
  assertEqualInt(countDiagCode(plain, "T0157"), 1, "a var slice: " + diagCodesOf(plain))
  val compound = parseCheck("package P\nfunc f(xs: inout slice[Int]) {\n  xs[0] += 1\n}\n")
  assertEqualInt(countDiagCode(compound, "T0157"), 1, "an inout slice, compound: " + diagCodesOf(compound))
  val rebind = parseCheck("package P\nfunc f(xs: inout slice[Int]) {\n  xs = xs.append(1)\n}\n")
  assertTrue(not hasDiagCode(rebind, "T0157"), "rebinding a slice is not an element write: " + diagCodesOf(rebind))
  val arr = parseCheck("package P\nfunc f(): Int {\n  var a: array[2, Int] = [1, 2]\n  a[0] = 5\n  a[0]\n}\n")
  assertTrue(not hasDiagCode(arr, "T0157"), "an array var: " + diagCodesOf(arr))
  // A slice reached through an array element shares its storage too.
  val nested = parseCheck("package P\nfunc f(): Unit {\n  var a: array[2, slice[Int]]\n  a[0][1] = 5\n}\n")
  assertEqualInt(countDiagCode(nested, "T0157"), 1, "a slice element of an array var: " + diagCodesOf(nested))
}

test "a buffer element is written through a writable place: T0157" {
  val bad = "package P\nfunc f(b: in buffer[Int]): Unit {\n  b[0] = 1\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0157"), "an in parameter: " + diagCodesOf(parseCheck(bad)))
  val ok = "package P\nfunc f(b: inout buffer[Int]): Unit {\n  b[0] = 1\n}\nfunc g(): Unit {\n  var b: buffer[Int] = h()\n  b[0] = 1\n}\nfunc h(): buffer[Int] {\n  h()\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0157"), "inout and var: " + diagCodesOf(parseCheck(ok)))
}

test "a buffer is indexed through a stable receiver: T0174" {
  val bad = "package P\nfunc make(): buffer[Int] {\n  make()\n}\nfunc f(): Int {\n  make()[0]\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0174"), "a call result: " + diagCodesOf(parseCheck(bad)))
  val ok = "package P\nrecord R { b: buffer[Int] }\nfunc f(r: in R, i: in Int): Int {\n  r.b[i]\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0174"), "a field path: " + diagCodesOf(parseCheck(ok)))
}

test "a buffer has only length, indexing and for: T0113" {
  val src = "package P\nfunc f(b: in buffer[Int]): Int {\n  b.count\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0113"), diagCodesOf(parseCheck(src)))
}

test "withPointer and withMutPointer exist only on native: T0175" {
  val src = "package P\nfunc f(b: inout buffer[Byte]): Int {\n  b.withMutPointer({ p: NativePtr[Byte] -> 1 })\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0175"), diagCodesOf(parseCheck(src)))
}

test "the buffer bridge members are usable only inside Std.Buffer" {
  val src = "package P\nfunc f(b: in buffer[Int]): Int {\n  val l = b.__lyric_buffer_as_list()\n  0\n}\n"
  val cr = parseCheck(src)
  assertTrue(diagCount(cr) > 0, "rejected outside Std.Buffer: " + diagCodesOf(cr))
  assertTrue(diagMessagesContain(cr, "__lyric_buffer_as_list"), "the diagnostic names the member")
}

test "a record holding a buffer cannot derive Equals: T0159" {
  val src = "package P\n@derive(Equals)\nrecord R { b: buffer[Int] }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0159"), diagCodesOf(parseCheck(src)))
}

test "where bound not satisfied rejected" {
  val src = "package P\nrecord Plain { value: Int }\nfunc add2[T](a: in T, b: in T): T where T: Add { default() }\nfunc f(): Plain { add2(Plain(value = 1), Plain(value = 2)) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0108"), "where-bound Add not satisfied by Plain: T0108")
}

// ─────────────────────────────────────────────────────────────────────────────
// Front-end soundness: numeric widening (M6).
// ─────────────────────────────────────────────────────────────────────────────
test "int plus long widens to long" {
  val src = "package P\nfunc f(a: in Int, b: in Long): Long { a + b }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Int + Long widens to Long: no errors")
}

test "int less than long widens" {
  val src = "package P\nfunc f(a: in Int, b: in Long): Bool { a < b }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Int < Long widens: no errors")
}

test "float plus double widens to double" {
  val src = "package P\nfunc f(a: in Float, b: in Double): Double { a + b }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Float + Double widens to Double: no errors")
}

test "int plus string still rejected" {
  val src = "package P\nfunc f(a: in Int, b: in String): Unit { val _ = a + b }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0031"), "Int + String still rejected: T0031")
}

test "int plus bool still rejected" {
  val src = "package P\nfunc f(a: in Int, b: in Bool): Unit { val _ = a + b }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0031") or hasDiagCode(cr, "T0030"), "Int + Bool still rejected")
}

test "int literal in long ctor field ok" {
  val src = "package P\nrecord R { id: Long }\nfunc f(): R { R(id = 0) }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Int literal widened to Long in ctor field")
}

test "long in int ctor field rejected" {
  val src = "package P\nrecord R { id: Int }\nfunc f(v: in Long): R { R(id = v) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0104"), "Long does not narrow to Int in ctor field")
}

test "slice literal in list ctor field ok" {
  // #7696: the literal-typed-as-List rule now keys on `List`'s SymbolId
  // (`isStdCollectionsHostType`), not its bare name — so this needs the
  // GENUINE `Std.CollectionsHost.List` in scope (`stdCollectionsHostPackages`)
  // rather than a locally-declared same-named record. See the "user record
  // named List" test below for what changed.
  val src = "package P\nimport Std.CollectionsHost\nrecord R { items: List[Int] }\nfunc f(): R { R(items = [1, 2, 3]) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "a list literal types directly as List[Int] in a ctor field")
}

// #7696: a package's own unrelated `record List[T]` (never importing the
// real `Std.CollectionsHost.List`) must NOT get list-literal typing — before
// the id-based fix above, this test's bracket literal type-checked
// vacuously AND codegen would have built a genuine BCL `List<T>`/`ArrayList`
// at the construction site regardless, ignoring the user's own record
// entirely (the same checker/codegen split #7665 fixed for `.toList()`).
test "a user record named List does not accept a bracket literal as if it were Std List (#7696)" {
  val src = "package P\nrecord List[T] { }\nrecord R { items: List[Int] }\nfunc f(): R { R(items = [1, 2, 3]) }\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0104"),
    "a bracket literal does not construct an arbitrary same-named user record via ctor-field typing"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #7545: `slice[T]` and `List[T]` have distinct runtime representations on
// every backend and are no longer mutually assignable — only the explicit
// `.toList()`/`.toArray()` conversion (docs/01 §2.7) bridges them. A bracket
// LITERAL used directly where a `List[T]` is expected is the one exception
// (it is typed as `List[T]` up front, never as `slice[T]`), since both
// backends' own literal codegen already builds whichever representation the
// context calls for.
// ─────────────────────────────────────────────────────────────────────────────
test "slice VALUE (not a literal) rejected as a List ctor field argument" {
  val src = "package P\nrecord List[T] { }\nrecord R { items: List[Int] }\nfunc f(xs: in slice[Int]): R { R(items = xs) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0104"), "a slice[Int]-typed parameter does not satisfy a List[Int] ctor field")
}

test "slice VALUE (not a literal) rejected as a List call argument" {
  val src = "package P\nrecord List[T] { }\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(xs: in slice[Int]): Int { g(xs) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0043"), "a slice[Int]-typed argument does not satisfy a List[Int] parameter")
}

test "List VALUE rejected as a slice call argument (reverse direction)" {
  val src = "package P\nrecord List[T] { }\nfunc g(xs: in slice[Int]): Int { 0 }\nfunc f(xs: in List[Int]): Int { g(xs) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0043"), "a List[Int]-typed argument does not satisfy a slice[Int] parameter")
}

test "slice-typed val rejected against a List[T]-annotated binding" {
  val src = "package P\nrecord List[T] { }\nfunc f(xs: in slice[Int]): Unit { val ys: List[Int] = xs }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0060"), "a slice[Int] value does not satisfy a List[Int]-annotated val binding")
}

// #7696: this source raises TWO independent diagnostics — the `var ys:
// List[Int] = xs` initialiser is the VAR-binding check (T0061, not the
// val-binding T0060 this test originally asserted; `ys` is declared `var`),
// and the subsequent `ys = xs` plain assignment is separately rejected by
// the assignment check (T0063). Pinned precisely (both codes, and that
// T0060 — which cannot fire for a `var` binding — never does) rather than an
// "either" disjunction, so a future regression in either check is caught.
test "slice-typed value rejected on assignment to a List[T]-typed var" {
  val src = "package P\nrecord List[T] { }\nfunc f(xs: in slice[Int]): Unit { var ys: List[Int] = xs; ys = xs }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0061"), "the `var ys: List[Int] = xs` initialiser is rejected by the var-binding check")
  assertTrue(hasDiagCode(cr, "T0063"), "the subsequent `ys = xs` assignment is independently rejected too")
  assertTrue(not hasDiagCode(cr, "T0060"), "T0060 is the val-binding code; this source never binds with val/let")
}

test "slice-typed value rejected against a List[T] declared return type" {
  val src = "package P\nrecord List[T] { }\nfunc f(xs: in slice[Int]): List[Int] { xs }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "a slice[Int] value does not satisfy a List[Int] declared return type")
}

// #7696: return position now matches every other List[T]-expected position
// (docs/decisions/D-progress-1026-return-position-list-literals.md) — a
// bracket literal as the block's trailing/implicit value types directly as
// List[Int], same as a `val`/ctor-field/call-argument literal already did.
// This supersedes the old "still needs .toList()" pre-#7696 behaviour this
// test used to pin.
test "a list literal in List[T] return position (block trailing value) types directly as List[T] (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(): List[Int] { [1, 2, 3] }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "the block's trailing bracket literal types directly as List[Int]")
}

test "a list literal in List[T] return position (explicit `return`) types directly as List[T] (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(): List[Int] { return [1, 2, 3] }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "`return [1, 2, 3]` against a declared List[Int] return type type-checks")
}

test "a list literal in List[T] return position (expression-bodied function) types directly as List[T] (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(): List[Int] = [1, 2]\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "an expression-bodied function's literal body types directly as List[Int]")
}

test "a list literal in List[T] return position (if arm) types directly as List[T] (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(c: in Bool): List[Int] {\n  if c { [1, 2, 3] } else { [4, 5, 6] }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "both if-arms' bracket literals type directly as List[Int]")
}

test "a list literal in List[T] return position (match arm, bare-expr body) types directly as List[T] (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(c: in Bool): List[Int] {\n  match c {\n    case true -> [1, 2, 3]\n    case false -> [4, 5, 6]\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "both bare-expr match-arm bracket literals type directly as List[Int]")
}

// A `slice[T]` VALUE (not a literal) must still be rejected at every one of
// the return-position forms above — #7696 only extends the LITERAL's
// direct-List-typing to return position; it does not resurrect #7545's
// removed slice-satisfies-List exemption for a genuine value.
test "a slice VALUE is still rejected via explicit `return` against a List[T] return type (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in slice[Int]): List[Int] { return xs }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertTrue(hasDiagCode(cr, "T0065"), "a slice[Int] value passed to `return` does not satisfy a List[Int] return type")
}

test "a slice VALUE is still rejected in an expression-bodied function against a List[T] return type (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in slice[Int]): List[Int] = xs\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertTrue(hasDiagCode(cr, "T0070"), "a slice[Int] value does not satisfy an expression-bodied List[Int] return type")
}

test "a slice VALUE is still rejected in an if return-position arm against a List[T] return type (#7696)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(c: in Bool, xs: in slice[Int]): List[Int] {\n  if c { xs } else { xs }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertTrue(hasDiagCode(cr, "T0070"), "a slice[Int] if-arm value does not satisfy a List[Int] return type")
}

// #7737: `.toList()` builds the stdlib `List`, so the hint is only offered
// against that type (by identity); see the "user record named List" hint
// tests further down for the shadowed case.
test "slice/List mismatch diagnostics suggest the explicit conversion" {
  val src = "package P\nimport Std.CollectionsHost\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(xs: in slice[Int]): Int { g(xs) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "a slice[Int] value does not satisfy the stdlib List[Int]")
  assertTrue(diagMessagesContain(cr, ".toList()"), "the T0043 message suggests .toList()")
  assertEqual(bareTypeOrigin(cr, "List"), "Std.CollectionsHost", "the parameter's List is the stdlib one")
}

// #7702: `.toList()`'s result type is the stdlib `Std.CollectionsHost.List`,
// which only exists with that package in scope. Under the bare `parseCheck`
// harness (no stdlib) it degraded to `TyError`, which every parameter accepts,
// so the zero-diagnostic assertion held vacuously. The recorded call type pins
// the real resolution, and the negative case below would pass vacuously too if
// it did not resolve.
test ".toList() bridges a slice value into a List[T] parameter" {
  val src = "package P\nimport Std.CollectionsHost\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(xs: in slice[Int]): Int { g(xs.toList()) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, ".toList() converts slice[Int] to List[Int] at a call argument")
}

test ".toList() of a slice[String] is rejected by a List[Int] parameter (#7702)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(xs: in slice[String]): Int { g(xs.toList()) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "List[String] from .toList() does not satisfy a List[Int] parameter")
}

test "a list literal in a plain (non-ctor) call argument still types as List[T]" {
  val src = "package P\nimport Std.CollectionsHost\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(): Int { g([1, 2, 3]) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "a bracket literal call argument types directly as List[Int]")
}

test "a list literal in a List[T]-annotated val binding still type-checks" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(): Unit { val xs: List[Int] = [1, 2, 3] }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "a bracket literal binding initialiser types directly as List[Int]")
}

// #7702: this case used to run under the bare `parseCheck` harness with a
// local `record List[T]`, and passed only because `argSatisfiesParam`'s
// empty-literal exemption matched any type NAMED `List`. That accepted `[]`
// for a user's own record while codegen built a stdlib collection there
// instead. The exemption is now id-based, so with the stdlib `List` in scope
// this passes only when `[]` is accepted as the genuine
// `Std.CollectionsHost.List`, and the local-record form below is rejected.
test "an empty list literal still satisfies a List[T] ctor field" {
  val src = "package P\nimport Std.CollectionsHost\nrecord R { items: List[Int] }\nfunc f(): R { R(items = []) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "[] still satisfies a List[Int] ctor field")
  assertEqual(bareTypeOrigin(cr, "List"), "Std.CollectionsHost", "the field's List is the stdlib one")
}

test "an empty list literal does not satisfy a user record named List (#7702)" {
  val src = "package P\nrecord List[T] { }\nrecord R { items: List[Int] }\nfunc f(): R { R(items = []) }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0104"), 1, "[] is not a same-named user record List[Int]")
}

test "a list literal with the wrong element type is rejected by a List[Int] ctor field (#7702)" {
  val src = "package P\nimport Std.CollectionsHost\nrecord R { items: List[Int] }\nfunc f(): R { R(items = [\"a\", \"b\"]) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0104"), 1, "a slice[String] literal does not satisfy a List[Int] ctor field")
}

// ─────────────────────────────────────────────────────────────────────────────
// #1228: declaration-position type references are validated (no silent
// degradation to Object for unknown type names in declarations).
// ─────────────────────────────────────────────────────────────────────────────
test "record field unknown type emits T0010" {
  val src = "package P\nrecord H { a: Nonexistent }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0010"), "record field unknown type: T0010")
}

test "union case field unknown type emits T0010" {
  val src = "package P\nunion U { case A(payload: Nonexistent) case B }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0010"), "union case field unknown type: T0010")
}

test "interface method unknown return type emits T0010" {
  val src = "package P\ninterface I { func get(): Nonexistent }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0010"), "interface return unknown type: T0010")
}

test "type alias unknown target emits T0010" {
  val src = "package P\nalias A2 = Nonexistent\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0010"), "alias target unknown type: T0010")
}

test "module val unknown annotation emits T0010" {
  val src = "package P\nval g: Nonexistent = 1\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0010"), "module val unknown annotation: T0010")
}

test "generic record field referencing its type param ok" {
  val src = "package P\nrecord Box[T] { value: T }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Box[T] field T resolves to the type param")
}

test "recursive record field referencing own type ok" {
  val src = "package P\nrecord Node { name: String }\nrecord Tree { root: Node }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "sibling record reference resolves")
}

test "interface method Self return ok" {
  val src = "package P\ninterface Cloneable { func clone(): Self }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Self in interface return resolves")
}

// ─────────────────────────────────────────────────────────────────────────────
// `Never` (bottom) function subtyping: a lambda whose body diverges types as
// `() -> Never` and must satisfy a `() -> Unit` (or any-return) function
// parameter — the assertPanics shape from #1854's acceptance test.
// ─────────────────────────────────────────────────────────────────────────────
test "never-returning lambda satisfies unit-function param" {
  val src = "package P\nfunc run(fn: in () -> Unit): Unit { fn() }\nfunc f(): Unit { run({ -> panic(\"x\") }) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0043"), "() -> Never satisfies () -> Unit")
}

test "never-returning lambda satisfies int-function param" {
  val src = "package P\nfunc pick(fn: in () -> Int): Int { fn() }\nfunc f(): Int { pick({ -> panic(\"x\") }) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0043"), "() -> Never satisfies () -> Int")
}

test "param-count mismatch still rejected for never lambda" {
  val src = "package P\nfunc run(fn: in (Int) -> Unit): Unit { fn(1) }\nfunc f(): Unit { run({ -> panic(\"x\") }) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0043"), "arity mismatch keeps T0043")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2707: T0109 for value-expression-as-type-argument (distinct from T0012).
// ─────────────────────────────────────────────────────────────────────────────
test "value expr as type arg emits T0109 not T0012" {
  val src = "package P\nimport Std.Collections\nfunc f(): Unit { val _ : List[1] = newList() }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0109"), "value as type arg: T0109")
  assertTrue(not hasDiagCode(cr, "T0012"), "value as type arg: not T0012")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2708: match-arm guard must be Bool (T0066 symmetry with if-condition).
// ─────────────────────────────────────────────────────────────────────────────
test "match arm guard string rejected with T0066" {
  val src = "package P\nfunc f(x: in Int): Int { match x { case _ if \"bad\" -> 1; case _ -> 0 } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0066"), "match guard non-Bool: T0066")
}

test "match arm guard bool ok" {
  val src = "package P\nfunc f(x: in Int): Int { match x { case _ if x > 0 -> 1; case _ -> 0 } }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "match guard Bool: no errors")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2955: SAssign uses argSatisfiesParam so M6 widening applies.
// ─────────────────────────────────────────────────────────────────────────────
test "assign int to long target ok" {
  val src = "package P\nfunc f(): Unit { var x: Long = 0i64; x = 42 }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "assign Int to Long: no errors")
}

test "assign string to int target rejected" {
  val src = "package P\nfunc f(): Unit { var x: Int = 0; x = \"bad\" }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0063"), "assign wrong type: T0063")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2009: generic record constructor emits T0110 when a type parameter cannot be
// inferred from the supplied arguments.  A phantom type parameter (one that
// appears in no field) is genuinely uninferable — T0110 must fire.
// A constructor where all type params appear in fields (e.g. Pair[A,B]) is
// inferable and must NOT fire T0110.
// ─────────────────────────────────────────────────────────────────────────────
test "generic record constructor emits T0110 for uninferable type param" {
  val src = "package P\nrecord Tagged[T, Phantom] { value: T }\nfunc f(): Unit { val _ = Tagged(value = 1) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0110"), "phantom type param: T0110")
}

test "generic record constructor with inferable type params does not emit T0110" {
  val src = "package P\nrecord Pair[A, B] { first: A; second: B }\nfunc f(): Unit { val _ = Pair(first = 1, second = \"x\") }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0110"), "inferable generic ctor: no T0110")
}

// #7844: an argument that leaves a type parameter open (a nullary case of a
// generic union, like `None`) does not hide what a later argument fixes, in a
// record or union-case constructor and in a generic function call.
test "a generic constructor binds a type parameter past an open argument (#7844)" {
  val decls = "package P\nunion Opt[T] { case Nada; case Has(v: T) }\n" +
    "record Holder[T] { value: Opt[T]; fallback: T }\nunion Shape[T] { case Pair(first: Opt[T], second: T); case Solo(only: T) }\n" +
    "func pick[T](a: in Opt[T], b: in T): T { b }\n"
  val src = decls + "func f(): Unit {\n  val h = Holder(value = Nada, fallback = 5)\n  val i: Int = h.fallback\n" +
    "  val p = Holder(Nada, 6)\n  val s: Shape[Int] = Pair(second = 7, first = Nada)\n  val n: Int = pick(Nada, 5)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Nada first, then a fixing argument: clean (" + diagCodesOf(cr) + ")")
  val bad = decls + "func f(): Unit {\n  val h = Holder(value = Nada, fallback = 5)\n  val s: String = h.fallback\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "Holder(value = Nada, fallback = 5) is a Holder[Int]: T0060")
}

// #7844: a receiver evaluated before an `await` in the arguments is hoisted to
// a local; when neither it, the other arguments nor the expected result type
// fixes its type arguments, the program must annotate it (T0154).
test "a hoisted receiver whose type nothing fixes is T0154 (#7844)" {
  val decls = "package P\nimport Std.CollectionsHost\nunion Opt[T] { case Nada; case Has(v: T) }\n" +
    "record Box[T] {\n  v: Opt[T]\n  func size(self: in Box[T], k: in Int): Int { k }\n" +
    "  func orDefault(self: in Box[T], d: in T): T { d }\n  func peek(self: in Box[T], k: in Int): Opt[T] { self.v }\n}\n" +
    "func emptyBox[T](): Box[T] { Box(v = Nada) }\nasync func five(): Int { 5 }\n"
  val bad = decls + "async func f(): Int {\n  emptyBox().size(await five())\n}\n"
  val badCr = checkWithImportedPackages(parse(bad).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(badCr, "T0154"), 1, "nothing fixes T: one T0154 (" + diagCodesOf(badCr) + ")")
  val fromArg = decls + "async func f(): Int {\n  emptyBox().orDefault(await five())\n}\n"
  val argCr = checkWithImportedPackages(parse(fromArg).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(argCr), 0, "the argument fixes T: clean (" + diagCodesOf(argCr) + ")")
  val fromResult = decls + "async func f(): Opt[Int] {\n  val r: Opt[Int] = emptyBox().peek(await five())\n  r\n}\n"
  val resCr = checkWithImportedPackages(parse(fromResult).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(resCr), 0, "the expected result fixes T: clean (" + diagCodesOf(resCr) + ")")
  val coll = decls + "async func f(): Unit {\n  newList().add(await five())\n}\n"
  val collCr = checkWithImportedPackages(parse(coll).file, stdCollectionsHostPackages())
  assertEqualInt(
    countDiagCode(collCr, "T0154"),
    0,
    "List.add's element fixes the list's: no T0154 (" + diagCodesOf(collCr) + ")"
  )
  val noAwait = decls + "func f(): Int {\n  emptyBox().size(5)\n}\n"
  val noAwaitCr = checkWithImportedPackages(parse(noAwait).file, stdCollectionsHostPackages())
  // #8038: the same typing applies with no `await`, since the former AST monomorphiser could not
  // build the receiver at an open instantiation either (M0002).
  assertEqualInt(
    countDiagCode(noAwaitCr, "T0154"),
    1,
    "no await, nothing fixes T: one T0154 (" + diagCodesOf(noAwaitCr) + ")"
  )
  assertTrue(
    diagMessagesContain(noAwaitCr, "neither the receiver, the arguments nor the type expected"),
    "message without await"
  )
  val noAwaitArg = decls + "func f(): Int {\n  emptyBox().orDefault(5)\n}\n"
  val noAwaitArgCr = checkWithImportedPackages(parse(noAwaitArg).file, stdCollectionsHostPackages())
  assertEqualInt(
    diagCount(noAwaitArgCr),
    0,
    "no await, the argument fixes T: clean (" + diagCodesOf(noAwaitArgCr) + ")"
  )
  val noAwaitResult = decls + "func f(): Opt[Int] {\n  val r: Opt[Int] = emptyBox().peek(1)\n  r\n}\n"
  val noAwaitResultCr = checkWithImportedPackages(parse(noAwaitResult).file, stdCollectionsHostPackages())
  assertEqualInt(
    diagCount(noAwaitResultCr),
    0,
    "no await, the expected result fixes T: clean (" + diagCodesOf(noAwaitResultCr) + ")"
  )
}

// The start offset of each expression node of the checked file, by node id.
func exprStartsOf(cr: in CheckResult): Map[Int, Int] {
  val starts: Map[Int, Int] = newMap()
  mapFileNodes(
    cr.file,
    { e: Expr -> starts.add(e.nodeId, e.span.startPos.offset); e },
    { s: Statement -> s },
    { p: Pattern -> p }
  )
  starts
}

// #8181: the fallback instantiation of the still-open `?` operand starting at
// `operandText` in `src` (`SymbolTable.openPropagateOperands`), or "".
func fallbackOperandType(cr: in CheckResult, src: in String, operandText: in String): String {
  val start = Str.indexOfRaw(src, operandText)
  if start < 0 {
    return ""
  }
  val starts = exprStartsOf(cr)
  for k in mapKeys(cr.symbols.openPropagateOperands) {
    if mapGet(starts, k) == Some(value = start) {
      match mapGet(cr.symbols.openPropagateOperands, k) {
        case Some(t) -> return match t { case TyError(_) -> ""; case _ -> renderType(t) }
        case None -> ()
      }
    }
  }
  ""
}

// #8181: the type recorded for the operand starting at `operandText` in
// `src` (`SymbolTable.hoistOperandTypeSites`), or "" when none is.
func recordedOperandType(cr: in CheckResult, src: in String, operandText: in String): String {
  val start = Str.indexOfRaw(src, operandText)
  if start < 0 {
    return ""
  }
  for k in mapKeys(cr.symbols.hoistOperandTypeSites) {
    match mapGet(cr.symbols.hoistOperandTypeSites, k) {
      case Some(site) -> if site.startOffset == start { return site.rendered }
      case None -> ()
    }
  }
  ""
}

// #8181: the operand of `?` has the enclosing function's error type and the
// success type its position takes, so a construction that would otherwise be
// built at an instantiation inferred from its context is recorded with it.
test "a `?` operand built from context records its type (#8181)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "union Option[T] { case Some(value: T); case None }\n"
  val okSrc = "package P\n" + monads + "func two(a: in String, b: in String): Int { a.length + b.length }\n" +
    "func f(): Result[Int, String] {\n  val n = two(\"a\", Ok(value = \"bb\")?)\n  Ok(value = n)\n}\n"
  val okCr = parseCheck(okSrc)
  assertEqualInt(diagCount(okCr), 0, "Ok operand: clean (" + diagCodesOf(okCr) + ")")
  assertEqual(recordedOperandType(okCr, okSrc, "Ok(value = \"bb\")"), "Result[String, String]", "Ok operand")

  val errSrc = "package P\n" + monads +
    "func f(): Result[Int, String] {\n  val s: String = Err(error = \"x\")?\n  Ok(value = s.length)\n}\n"
  val errCr = parseCheck(errSrc)
  assertEqualInt(diagCount(errCr), 0, "Err operand: clean (" + diagCodesOf(errCr) + ")")
  assertEqual(
    recordedOperandType(errCr, errSrc, "Err(error = \"x\")"),
    "Result[String, String]",
    "the position gives T"
  )

  val someSrc = "package P\n" + monads +
    "func f(): Option[Int] {\n  val s = Some(value = \"abc\")?\n  Some(value = s.length)\n}\n"
  val someCr = parseCheck(someSrc)
  assertEqualInt(diagCount(someCr), 0, "Some operand: clean (" + diagCodesOf(someCr) + ")")
  assertEqual(recordedOperandType(someCr, someSrc, "Some(value = \"abc\")"), "Option[String]", "closed Some operand")

  val noneSrc = "package P\n" + monads +
    "func f(): Option[Int] {\n  val s: String = None?\n  Some(value = s.length)\n}\n"
  val noneCr = parseCheck(noneSrc)
  assertEqualInt(diagCount(noneCr), 0, "None operand: clean (" + diagCodesOf(noneCr) + ")")
  assertEqual(recordedOperandType(noneCr, noneSrc, "None?"), "Option[String]", "the position gives T")

  val genSrc = "package P\n" + monads +
    "func f[T](x: in T): Result[T, String] {\n  val m = Ok(value = 1)?\n  Ok(value = x)\n}\n"
  val genCr = parseCheck(genSrc)
  assertEqualInt(diagCount(genCr), 0, "generic function: clean (" + diagCodesOf(genCr) + ")")
  assertEqual(recordedOperandType(genCr, genSrc, "Ok(value = 1)"), "Result[Int, String]", "generic function")

  // An arm that fixes no success type takes the type the arms join to.
  val armSrc = "package P\n" + monads +
    "func f(n: in Int): Result[Int, String] {\n  val s = match n {\n    case 0 -> Err(error = \"z\")?\n" +
    "    case _ -> \"many\"\n  }\n  Ok(value = s.length)\n}\n"
  val armCr = parseCheck(armSrc)
  assertEqualInt(diagCount(armCr), 0, "match arm: clean (" + diagCodesOf(armCr) + ")")
  assertEqual(
    recordedOperandType(armCr, armSrc, "Err(error = \"z\")"),
    "Result[String, String]",
    "the arms' join gives T"
  )

  // Nothing gives a statement its success type: none is recorded (the value
  // is never produced).
  val stmtSrc = "package P\n" + monads +
    "func f(c: in Bool): Result[Int, String] {\n  if c {\n    Err(error = \"q\")?\n  }\n" +
    "  Ok(value = 1)\n}\n"
  val stmtCr = parseCheck(stmtSrc)
  assertEqualInt(diagCount(stmtCr), 0, "statement: clean (" + diagCodesOf(stmtCr) + ")")
  assertEqual(recordedOperandType(stmtCr, stmtSrc, "Err(error = \"q\")"), "", "a statement: not recorded")

  // A call's result has its declared type: nothing to record.
  val callSrc = "package P\n" + monads + "func g(): Result[String, String] { Ok(value = \"s\") }\n" +
    "func f(): Result[Int, String] {\n  val s = g()?\n  Ok(value = s.length)\n}\n"
  val callCr = parseCheck(callSrc)
  assertEqualInt(diagCount(callCr), 0, "call operand: clean (" + diagCodesOf(callCr) + ")")
  assertEqual(recordedOperandType(callCr, callSrc, "g()?"), "", "a call operand is not recorded")
}

// D-progress-1055: bracket literals in unannotated bindings.
test "unannotated bindings of bracket literals check cleanly (D-progress-1055)" {
  val src = "package P\nfunc mk(n: in Int): String { \"m\" }\n" + "func f(n: in Int): Int {\n" +
    "  val a = [\"a\", mk(n)]\n" +
    "  var b = [1, 2]\n" +
    "  val c = if n > 0 then [\"x\", mk(n)] else [\"y\"]\n" +
    "  val d = match n {\n    case 7 -> [\"p\", mk(n)]\n    case _ -> [\"q\"]\n  }\n" +
    "  val e: slice[String] = [\"z\", mk(n)]\n" +
    "  0\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "clean (" + diagCodesOf(cr) + ")")
}

// Bracket literals with non-literal elements in positions other than a
// binding's initializer.
test "unhinted bracket literals with non-literal elements check cleanly" {
  val src = "package P\nrecord Box[T] { v: T }\nfunc mk(n: in Int): String { \"m\" }\n" + "func f(n: in Int): Int {\n" +
    "  val g = { -> [\"l\", mk(n)] }\n" +
    "  val t = ([\"t\", mk(n)], 1)\n" +
    "  val b = Box(v = [\"b\", mk(n)])\n" +
    "  val r = [\"r\", mk(n)].length\n" +
    "  val xs = [[\"i\", mk(n)]]\n" +
    "  val plain = [\"p\", \"q\"].length\n" +
    "  val num = [1, -2].length\n" +
    "  val e: slice[String] = [\"z\", mk(n)]\n" +
    "  val h: (slice[String], Int) = ([\"h\", mk(n)], 1)\n" +
    "  0\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "clean (" + diagCodesOf(cr) + ")")
}

// #8191, #8192, #8193: a bracket literal argument where a `List` is expected
// is that `List`, a generic callee's type parameters bound by the other
// arguments.
test "a bracket literal argument for a List parameter types as that List (#8191, #8192, #8193)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n"
  val defs = "package P\nimport Std.CollectionsHost\n" + monads + "func g(): Result[Int, String] { Ok(value = 1) }\n"
  val src = defs + "func size[T](xs: in List[T]): Int { 0 }\n" + "func f(): Int { size([1, 2, 3]) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "List[T]: clean (" + diagCodesOf(cr) + ")")
  val keys = mapKeys(cr.symbols.genericCallTypeArgSites)
  assertEqualInt(keys.count, 1, "the call's type arguments are recorded")
  match mapGet(cr.symbols.genericCallTypeArgSites, keys[0]) {
    case Some(site) -> assertEqual(typeExprText(site.typeArgs[0]), "Int", "T is bound to Int by the literal's elements")
    case None -> assertTrue(false, "site present")
  }

  val pickSrc = defs + "func pick[T](a: in T, b: in T, v: in Int): Int { v }\n" +
    "func h(base: in List[Int]): Result[Int, String] {\n" +
    "  Ok(value = pick(base, [1, 2], g()?))\n}\n"
  val pickCr = checkWithImportedPackages(parse(pickSrc).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(pickCr), 0, "bare T beside a List: clean (" + diagCodesOf(pickCr) + ")")
  assertEqual(recordedOperandType(pickCr, pickSrc, "[1, 2]"), "List[Int]", "the hoisted literal is the List")

  val nestSrc = defs + "func count(xs: in List[slice[Int]]): Int { 0 }\n" + "func k(): Int { count([[1], [5, 6]]) }\n" +
    "func m(): List[slice[Long]] { [[7], [8, 9]] }\n"
  val nestCr = checkWithImportedPackages(parse(nestSrc).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(nestCr), 0, "List of slices: clean (" + diagCodesOf(nestCr) + ")")

  val boxSrc = defs + "record GBox[T] { items: List[T] }\n" +
    "func n(): Int {\n  val b = GBox(items = [1, 2])\n  0\n}\n"
  val boxCr = checkWithImportedPackages(parse(boxSrc).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(boxCr), 0, "generic record List field: clean (" + diagCodesOf(boxCr) + ")")
}

// #8191, #8193: a literal that does not fit the parameter the other
// arguments (and the literals before it) instantiate is T0043 (T0104 for a
// field), and two arguments binding one type parameter to unrelated types
// are T0043; a numeric binding that widens, and a literal at an unbound
// bare `T`, are not.
test "conflicting type-parameter bindings across arguments are reported (#8191, #8193)" {
  val defs = "package P\nimport Std.CollectionsHost\n" + "func k[T](xs: in List[T], ys: in List[T]): Int { 0 }\n" +
    "func f[T](xs: in List[T], y: in T): Int { 0 }\n" +
    "func pick[T](a: in T, b: in T): Int { 0 }\n" +
    "record Two[T] { a: List[T]\n b: List[T] }\n"
  val lits = defs + "func g(base: in List[String]): Int { k([1], [\"s\"]) + f([\"a\"], 1) + pick(base, [1, 2]) }\n"
  val litsCr = checkWithImportedPackages(parse(lits).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(litsCr, "T0043"), 3, "each mismatched literal is T0043 (" + diagCodesOf(litsCr) + ")")
  assertTrue(diagMessagesContain(litsCr, "is List[Int] here"), "the message names the instantiated parameter")
  val vals = defs + "func h(a: in List[Int], c: in List[String]): Int { k(a, c) }\n"
  val valsCr = checkWithImportedPackages(parse(vals).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(valsCr, "T0043"), 1, "values binding T to Int and String (" + diagCodesOf(valsCr) + ")")
  assertTrue(diagMessagesContain(valsCr, "binds type parameter 'T' to Int"), "the message names both bindings")
  match valsCr.diagnostics.count {
    case 0 -> assertTrue(false, "a diagnostic")
    case _ -> assertEqualInt(
      valsCr.diagnostics[0].span.startPos.offset,
      Str.indexOfRaw(vals, "k(a, c)") + 5,
      "the diagnostic is on the conflicting argument"
    )
  }
  val ctor = defs + "func m(): Int {\n  val t = Two(a = [1], b = [\"s\"])\n  0\n}\n"
  val ctorCr = checkWithImportedPackages(parse(ctor).file, stdCollectionsHostPackages())
  assertTrue(
    hasDiagCode(ctorCr, "T0104"),
    "a generic record's field literal that does not fit is T0104 (" + diagCodesOf(ctorCr) + ")"
  )
  val ok = defs +
    "func w(a: in List[Long], n: in Int, l: in Long): Int { k(a, [1, 2]) + pick(n, l) + pick([1], [2, 3]) }\n"
  val okCr = checkWithImportedPackages(parse(ok).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(okCr), 0, "widening bindings and unbound literals are clean (" + diagCodesOf(okCr) + ")")
}

// #8190: a literal bound to a temporary ahead of a `?` is recorded at the
// shape its position gives it (an array, a widened slice, a tuple holding an
// array, a branch whose value is one), whatever its element type; an operand
// that is no such literal is left to its own type.  A tuple's elements are
// bound one by one, so its annotation is the position of the first two.
test "a literal its position shapes records that shape ahead of a `?` (#8190)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n"
  val defs = "package P\n" + monads + "func g(): Result[Int, String] { Ok(value = 1) }\n" +
    "func arr(xs: in array[2, Int], v: in Int): Int { xs[0] + v }\n" +
    "func mk(): array[2, Int] { [1, 2] }\n"
  val src = defs + "func f(c: in Bool): Result[Int, String] {\n" + "  val a = arr([7, 8], g()?)\n" +
    "  val b: (slice[Long], Int) = ([3, 4], g()?)\n" +
    "  val d: ((array[2, Int], Int), Int) = (([5, 6], 9), g()?)\n" +
    "  val e = arr(if c { [1, 1] } else { [2, 2] }, g()?)\n" +
    "  val h = arr(mk(), g()?)\n" +
    "  Ok(value = a + e + h)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "clean (" + diagCodesOf(cr) + ")")
  assertEqual(recordedOperandType(cr, src, "[7, 8]"), "array[2, Int]", "array literal")
  assertEqual(recordedOperandType(cr, src, "[3, 4]"), "slice[Long]", "widened slice literal")
  assertEqual(recordedOperandType(cr, src, "([5, 6], 9)"), "(array[2, Int], Int)", "tuple holding an array literal")
  assertEqual(recordedOperandType(cr, src, "if c"), "array[2, Int]", "if whose value is an array literal")
  assertEqual(recordedOperandType(cr, src, "mk()"), "", "a call operand is not recorded")

  // An element of the enclosing function's type parameter (`array[2, T]`).
  val genSrc = defs + "func first[T](xs: in array[2, T], v: in Int): T { xs[v] }\n" +
    "func h[T](x: in T, y: in T): Result[T, String] {\n" +
    "  val p: (array[2, T], Int) = ([x, y], g()?)\n" +
    "  val q = first([y, x], g()?)\n" +
    "  Ok(value = q)\n}\n"
  val genCr = parseCheck(genSrc)
  assertEqualInt(diagCount(genCr), 0, "generic: clean (" + diagCodesOf(genCr) + ")")
  assertEqual(recordedOperandType(genCr, genSrc, "[x, y]"), "array[2, T]", "tuple element of array[2, T]")
  assertEqual(recordedOperandType(genCr, genSrc, "[y, x]"), "array[2, T]", "argument of a generic callee")

  // Explicit type arguments give the parameter its element type (#8279).
  val taSrc = defs + "func first[T](xs: in array[2, T], v: in Int): T { xs[v] }\n" +
    "func k(): Result[Long, String] {\n" +
    "  val q = first[Long]([7, 8], g()?)\n" +
    "  Ok(value = q)\n}\n"
  val taCr = parseCheck(taSrc)
  assertEqualInt(diagCount(taCr), 0, "explicit type arguments: clean (" + diagCodesOf(taCr) + ")")
  assertEqual(recordedOperandType(taCr, taSrc, "[7, 8]"), "array[2, Long]", "explicit type argument")

  // An index of a value is not a type application, whether the value is a
  // parameter or a module-level `val`.
  val ixSrc = defs + "func inc(x: in Int): Int { x + 1 }\n" + "val table: array[2, (Int) -> Int] = [inc, inc]\n" +
    "func viaParam(fs: in array[2, (Int) -> Int]): Result[Int, String] {\n" +
    "  Ok(value = fs[0](g()?))\n}\n" +
    "func viaVal(): Result[Int, String] {\n" +
    "  Ok(value = table[1](g()?))\n}\n"
  val ixCr = parseCheck(ixSrc)
  assertEqualInt(diagCount(ixCr), 0, "indexed values: clean (" + diagCodesOf(ixCr) + ")")

  // The callee's name resolves as written: a `val` of a package the file
  // does not import does not hide the file's own generic function, and an
  // imported `val` is a value.
  val lib2 = parse("package Lib2\npub val pick: Int = 1\n")
  val lib = parse(
    "package Lib\npub func inc(x: in Int): Int { x + 1 }\npub val fns: array[2, (Int) -> Int] = [inc, inc]\n"
  )
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(
    ImportedPackage(
      name = "Lib2",
      items = lib2.file.items,
      imports = collectImportNames(lib2.file.imports),
      wholeImports = collectWholeImportNames(lib2.file.imports)
    )
  )
  pkgs.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val ownSrc = "package App\n" + monads + "func g(): Result[Int, String] { Ok(value = 1) }\n" +
    "func pick[T](xs: in array[2, T], v: in Int): T { xs[v] }\n" +
    "func k(): Result[Int, String] {\n" +
    "  val q = pick[Int]([7, 8], g()?)\n" +
    "  Ok(value = 0)\n}\n"
  val ownCr = checkWithImportedPackages(parse(ownSrc).file, pkgs)
  assertEqualInt(diagCount(ownCr), 0, "own generic beside an unimported val: clean (" + diagCodesOf(ownCr) + ")")
  val impSrc = "package App\nimport Lib\n" + monads + "func g(): Result[Int, String] { Ok(value = 1) }\n" +
    "func k(): Result[Int, String] {\n" +
    "  Ok(value = fns[1](g()?))\n}\n"
  val impCr = checkWithImportedPackages(parse(impSrc).file, pkgs)
  assertEqualInt(diagCount(impCr), 0, "imported val: clean (" + diagCodesOf(impCr) + ")")
}

// D339: a call to an imported generic whose type argument nothing fixes is T0224
// from the checker; the call's expected type, another argument or a written
// type argument fixes it.
func unsolvedLib(): List[ImportedPackage] {
  val lib = parse(
    "package Lib\npub union Option[T] { case Some(value: T); case None }\n" +
      "pub union Res[T, E] { case Ok2(value: T); case Err2(error: E) }\n" +
      "pub func none[T](): Option[T] { None }\n" +
      "pub func isNone[T](o: in Option[T]): Bool { true }\n" +
      "pub func orElse[T](o: in Option[T], d: in T): T { d }\n" +
      "pub func wrap[T](o: in Option[T]): Option[T] { o }\n" +
      "pub record Bx[T] { v: T }\n" +
      "pub func Bx.conv[T, U](self: in Bx[T]): Option[U] { None }\n" +
      "pub func Bx.get[T](self: in Bx[T]): T { self.v }\n" +
      "@externTarget(\"Host.Make..ctor\")\n" +
      "pub func mk[T](): Option[T] = ()\n"
  )
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  pkgs
}

func unsolvedErrors(body: in String): Int {
  val src = "package App\nimport Lib\n" + body
  val cr = checkWithImportedPackages(parse(src).file, unsolvedLib())
  var n = 0
  for d in cr.diagnostics {
    if d.code == "T0224" {
      n = n + 1
    }
  }
  n
}

test "an imported generic call nothing fixes is T0224 (D339)" {
  assertEqualInt(unsolvedErrors("func f(): Bool { isNone(none()) }\n"), 2, "neither none() nor isNone(...) is fixed")
  assertEqualInt(unsolvedErrors("func f(): Bool { isNone(none[Int]()) }\n"), 0, "written type arguments fix both")
}

// D1380: the same rule for a generic declared in the package being checked.
func localUnsolvedErrors(body: in String): Int {
  val src = "package App\nunion Opt[T] { case Some2(value: T); case None2 }\n" + "func none[T](): Opt[T] { None2 }\n" +
    "func isNone[T](o: in Opt[T]): Bool { true }\n" +
    "func orElse[T](o: in Opt[T], d: in T): T { d }\n" +
    "record Bx[T] {\n  v: Opt[T]\n  func orDefault(self: in Bx[T], d: in T): T { d }\n}\n" +
    "func emptyBx[T](): Bx[T] { Bx(v = None2) }\n" +
    body
  val pkgs: List[ImportedPackage] = newList()
  val cr = checkWithImportedPackages(parse(src).file, pkgs)
  var n = 0
  for d in cr.diagnostics {
    if d.code == "T0224" {
      n = n + 1
    }
  }
  n
}

test "a same-package generic call nothing fixes is T0224 (D1380)" {
  assertEqualInt(
    localUnsolvedErrors("func f(): Bool { isNone(none()) }\n"),
    2,
    "neither none() nor isNone(...) is fixed"
  )
  assertEqualInt(localUnsolvedErrors("func f(): Bool { isNone(None2) }\n"), 1, "a bare case carries no type")
}

test "a same-package generic whose result mentions T is T0224 unless a later use fixes it (D1381)" {
  assertEqualInt(localUnsolvedErrors("func f(): Unit {\n  val b = none()\n}\n"), 1, "a binding nothing ever fixes")
  assertEqualInt(localUnsolvedErrors("func f(): Unit {\n  emptyBx()\n}\n"), 1, "a bare call nothing fixes")
  assertEqualInt(
    localUnsolvedErrors("func f(): Int { emptyBx().orDefault(5) }\n"),
    0,
    "a method call's argument fixes the receiver"
  )
  assertEqualInt(localUnsolvedErrors("func f(): Opt[Int] { none() }\n"), 0, "the declared result type")
  assertEqualInt(localUnsolvedErrors("func f(): Unit {\n  val b: Opt[Int] = none()\n}\n"), 0, "a val annotation")
}

// D1401: a package restored once for each of its packages from one assembly is in the symbol table more than once, and a record's
// fields are read from its one declaration.
test "a record of a package imported twice has its fields once (D1401)" {
  val lib = parse("package Lib\npub record Bx[T] {\n  v: T\n}\npub record Pair {\n  a: Int\n  b: Int\n}\n")
  val pkgs: List[ImportedPackage] = newList()
  var k = 0
  while k < 2 {
    pkgs.add(
      ImportedPackage(
        name = "Lib",
        items = lib.file.items,
        imports = collectImportNames(lib.file.imports),
        wholeImports = collectWholeImportNames(lib.file.imports)
      )
    )
    k = k + 1
  }
  val src = "package App\nimport Lib\nfunc f(): Int {\n  val p = Pair(a = 1, b = 2)\n  p.a\n}\n" +
    "func g(): Int {\n  val b = Bx(v = 3)\n  b.v\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, pkgs)
  assertEqualInt(
    diagCount(cr),
    0,
    "constructing the records over the twice-imported package is clean (" + diagCodesOf(cr) + ")"
  )
  for name in ["Pair", "Bx"] {
    match symTableTryFindOne(cr.symbols, name) {
      case Some(sym) -> match sym.kind {
        case DKRecord(did, _) -> assertEqualInt(
          fieldsOfRecord(cr.symbols, did).count,
          if name == "Pair" { 2 } else { 1 },
          "the fields of " + name + " are read once"
        )
        case _ -> assertTrue(false, name + " is a record")
      }
      case None -> assertTrue(false, name + " resolves")
    }
  }
}

test "an expected type, another argument or a written type argument fixes a same-package call (D1380)" {
  assertEqualInt(localUnsolvedErrors("func f(): Bool { isNone(none[Int]()) }\n"), 0, "written type arguments")
  assertEqualInt(
    localUnsolvedErrors("func f(): Bool { isNone[Int](None2) }\n"),
    0,
    "a written type argument for the bare case"
  )
  assertEqualInt(localUnsolvedErrors("func f(): Opt[Int] { none() }\n"), 0, "the declared result type")
  assertEqualInt(localUnsolvedErrors("func f(): Int { orElse(none(), 5) }\n"), 0, "a later argument fixes the other")
  assertEqualInt(
    localUnsolvedErrors("func take(o: in Opt[Int]): Bool { true }\nfunc f(): Bool { take(none()) }\n"),
    0,
    "a parameter type"
  )
  assertEqualInt(
    localUnsolvedErrors("func f(x: in Int): Bool { isNone(Some2(value = x)) }\n"),
    0,
    "the argument's own type"
  )
}

test "an expected type, another argument or a written type argument fixes the call (D339)" {
  assertEqualInt(unsolvedErrors("func f(): Option[Int] { none() }\n"), 0, "the declared result type")
  assertEqualInt(
    unsolvedErrors("func f(): Option[Int] {\n  val x: Option[Int] = none()\n  x\n}\n"),
    0,
    "a val annotation"
  )
  assertEqualInt(unsolvedErrors("func f(): Int { orElse(none(), 5) }\n"), 0, "a later argument fixes the other")
  assertEqualInt(unsolvedErrors("func f(): Bool { isNone(none[Int]()) }\n"), 0, "written type arguments")
  assertEqualInt(
    unsolvedErrors("func take(o: in Option[Int]): Bool { true }\nfunc f(): Bool { take(none()) }\n"),
    0,
    "a parameter type"
  )
}

test "a package-qualified imported generic call nothing fixes is T0224 (D383)" {
  assertEqualInt(unsolvedErrors("func f(): Bool { Lib.isNone(Lib.none()) }\n"), 2, "neither qualified call is fixed")
  assertEqualInt(
    unsolvedErrors("func f(): Bool { Lib.isNone(Lib.none[Int]()) }\n"),
    0,
    "written type arguments fix both"
  )
  assertEqualInt(unsolvedErrors("func f(): Lib.Option[Int] { Lib.none() }\n"), 0, "the declared result type")
  assertEqualInt(unsolvedErrors("func f(): Int { Lib.orElse(Lib.none(), 5) }\n"), 0, "a later argument fixes the other")
}

test "a method or UFCS imported generic call nothing fixes is T0224 (D383)" {
  assertEqualInt(
    unsolvedErrors("func g(b: in Bx[Int]): Bool {\n  val o = b.conv()\n  true\n}\n"),
    1,
    "a method type argument no argument or receiver fixes"
  )
  assertEqualInt(
    unsolvedErrors("func g(b: in Bx[Int]): Option[String] { b.conv() }\n"),
    0,
    "the declared result type fixes it"
  )
  assertEqualInt(
    unsolvedErrors("func g(b: in Bx[Int]): Int { b.get() }\n"),
    0,
    "the receiver fixes the type's parameter"
  )
}

test "an @externTarget generic call is judged like any other, and its expected-type solution is recorded (D356)" {
  assertEqualInt(
    unsolvedErrors("func f(): Bool { isNone(mk()) }\n"),
    2,
    "neither an extern nor a plain generic call is exempt"
  )
  assertEqualInt(unsolvedErrors("func f(): Bool { isNone(mk[Int]()) }\n"), 0, "written type arguments fix it")
  val src = "package App\nimport Lib\nrecord R { o: Option[Int] }\nfunc f(): R { R(o = mk()) }\n"
  val cr = checkWithImportedPackages(parse(src).file, unsolvedLib())
  assertEqualInt(diagCount(cr), 0, "a constructor field fixes it (" + diagCodesOf(cr) + ")")
  assertEqualInt(
    cr.symbols.genericCallTypeArgSites.count,
    1,
    "the field's solution is recorded for the monomorphiser, which has no view of constructor fields"
  )
}

test "a generic @externTarget function of the package itself is judged too (D356)" {
  val body = "package App\nimport Lib\n@externTarget(\"Host.Make..ctor\")\nfunc mkLocal[T](): Option[T] = ()\n"
  val bad = checkWithImportedPackages(parse(body + "func f(): Bool { isNone(mkLocal()) }\n").file, unsolvedLib())
  var n = 0
  for d in bad.diagnostics {
    if d.code == "T0224" {
      n = n + 1
    }
  }
  assertEqualInt(n, 2, "the local extern call and isNone are both unfixed")
  val ok = checkWithImportedPackages(
    parse(body + "record R { o: Option[Int] }\nfunc f(): R { R(o = mkLocal()) }\n").file,
    unsolvedLib()
  )
  assertEqualInt(diagCount(ok), 0, "a constructor field fixes it (" + diagCodesOf(ok) + ")")
  assertEqualInt(ok.symbols.genericCallTypeArgSites.count, 1, "and its solution is recorded")
}

test "more positions that fix a call, and the cases the checker cannot decide (D339)" {
  assertEqualInt(
    unsolvedErrors("func f(): Option[Int] { wrap(none()) }\n"),
    0,
    "a nested call takes its parameter, solved from the outer result"
  )
  assertEqualInt(
    unsolvedErrors("func g(b: Bool, y: in Option[Int]): Option[Int] {\n  val r = if b { y } else { none() }\n  r\n}\n"),
    0,
    "a branch takes the type the branches join to"
  )
  assertEqualInt(
    unsolvedErrors("record R { o: Option[Int] }\nfunc f(): R { R(o = none()) }\n"),
    0,
    "a constructor field"
  )
  assertEqualInt(
    unsolvedErrors("func f(): Option[Int] {\n  var v: Option[Int] = none[Int]()\n  v = none()\n  v\n}\n"),
    0,
    "an assignment target"
  )
  assertEqualInt(unsolvedErrors("func h[U](): Option[U] { none() }\n"), 0, "the caller's own generic solves it")
  assertEqualInt(
    unsolvedErrors("func f(): Bool { isNone(none()) }\n"),
    2,
    "still reported when nothing fixes either call"
  )
}

test "a type parameter one argument binds to an interface is solved though another binds a record (D339)" {
  val lib = parse(
    "package Lib\npub union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
      "pub func unwrapResultOr[T, E](r: in Result[T, E], default: in T): T { default }\n"
  )
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val src = "package App\nimport Lib\ninterface Shape { func area(self: in Self): Int }\nrecord Square { side: Int }\n" +
    "impl Shape for Square { func area(self: in Self): Int { self.side } }\n" +
    "func sq(): Result[Shape, String] { return Ok(Square(side = 4)) }\n" +
    "func f(): Int {\n  val r = sq()\n  val s = unwrapResultOr(r, Square(side = 0))\n  s.area()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, pkgs)
  assertEqual(diagCodesOf(cr), "", "unwrapResultOr(r, Square(...)) over a Result[Shape, String]")
}

// D350: a declaration of the package that hides a name a file imports.
func shadowLib(): List[ImportedPackage] {
  val lib = parse(
    "package Lib\npub func twice(x: in Int): Int { x + x }\npub record Box { v: Int }\npub func other(x: in Int): Int { x }\n"
  )
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  pkgs
}

func shadowWarnings(src: in String): List[String] {
  val cr = checkWithImportedPackages(parse(src).file, shadowLib())
  val msgs: List[String] = newList()
  for d in cr.diagnostics {
    if d.code == "W0037" {
      msgs.add(d.message)
    }
  }
  msgs
}

test "a package function that shadows an imported one is W0037 (D350)" {
  val w = shadowWarnings("package App\nimport Lib\nfunc twice(x: in Int): Int { x * 2 }\nfunc f(): Int { twice(2) }\n")
  assertEqualInt(w.count, 1, "one warning")
  assertTrue(w[0].contains("'Lib'"), "names the imported package: " + w[0])
  assertTrue(w[0].contains("import Lib"), "names the import: " + w[0])
}

test "a selective import is shadowed too, and a type shadows a type (D350)" {
  assertEqualInt(
    shadowWarnings("package App\nimport Lib.{twice}\nfunc twice(x: in Int): Int { x }\n").count,
    1,
    "selective"
  )
  assertEqualInt(shadowWarnings("package App\nimport Lib\nrecord Box { w: Int }\n").count, 1, "a type")
}

test "no W0037 without an import, for a different name, or across kinds (D350)" {
  assertEqualInt(shadowWarnings("package App\nfunc twice(x: in Int): Int { x }\n").count, 0, "not imported")
  assertEqualInt(
    shadowWarnings("package App\nimport Lib\nfunc mine(x: in Int): Int { x }\n").count,
    0,
    "different name"
  )
  assertEqualInt(
    shadowWarnings("package App\nimport Lib.{other}\nfunc twice(x: in Int): Int { x }\n").count,
    0,
    "an unlisted name"
  )
  assertEqualInt(
    shadowWarnings("package App\nimport Lib\nrecord twice { w: Int }\n").count,
    0,
    "a type against a function"
  )
}

test "a call fed by a read of an open-typed value is not judged, a construction is (D339)" {
  val lib = parse(
    "package Lib\npub record Handler[M] { name: String }\npub func nameOf[M](h: in Handler[M]): String { h.name }\n" +
      "pub union Option[T] { case Some(value: T); case None }\npub func isNone[T](o: in Option[T]): Bool { true }\n"
  )
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val count = { src: String ->
    val cr = checkWithImportedPackages(parse("package App\nimport Lib\n" + src).file, pkgs)
    var n = 0
    for d in cr.diagnostics {
      if d.code == "T0224" {
        n = n + 1
      }
    }
    n
  }
  assertEqualInt(
    count(
      "func f[M](hs: in List[Handler[M]]): Int {\n  var n = 0\n  for h in hs {\n    n = n + nameOf(h).length\n  }\n  n\n}\n"
    ),
    0,
    "a loop variable of a generic body"
  )
  assertEqualInt(count("func f(): Bool { isNone(None) }\n"), 1, "a bare case construction is still judged")
}

func unsolvedCtorErrors(body: in String): Int {
  val src = "package App\nimport Lib\n" + body
  val cr = checkWithImportedPackages(parse(src).file, unsolvedLib())
  var n = 0
  for d in cr.diagnostics {
    if d.code == "T0224" {
      n = n + 1
    }
  }
  n
}

test "a union-case construction nothing fixes is T0224 (D353, D381)" {
  assertEqualInt(
    unsolvedCtorErrors("func f(): Int {\n  val r = Ok2(value = 7)\n  1\n}\n"),
    1,
    "E of Ok2(value = 7) is unsolved and the binding is never used"
  )
  assertEqualInt(unsolvedCtorErrors("func f(): Int {\n  val r = Some(value = 7)\n  1\n}\n"), 0, "T is the argument")
}

test "an expected type or a later use fixes a union-case construction (D353)" {
  assertEqualInt(
    unsolvedCtorErrors("func f(): Int {\n  val r: Res[Int, String] = Ok2(value = 7)\n  1\n}\n"),
    0,
    "an annotated binding"
  )
  assertEqualInt(unsolvedCtorErrors("func f(): Res[Int, String] { Ok2(value = 7) }\n"), 0, "the declared result")
  assertEqualInt(
    unsolvedCtorErrors("func take(r: in Res[Int, String]): Int { 1 }\nfunc f(): Int { take(Ok2(value = 7)) }\n"),
    0,
    "a parameter type"
  )
}

test "the join of a try body and its catch fixes a construction (D380)" {
  assertEqualInt(
    unsolvedCtorErrors(
      "func g(): Int { 1 }\nfunc f(): Int {\n  match try { g(); Ok2(value = 1) } catch Bug as b { Err2(error = \"x\") } {\n    case Ok2(_) -> 1\n    case Err2(_) -> 2\n  }\n}\n"
    ),
    0,
    "try as a match scrutinee"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "func g(): Int { 1 }\nfunc f(): Int {\n  val r = try { g(); Ok2(value = 1) } catch Bug as b { Err2(error = \"x\") }\n  1\n}\n"
    ),
    0,
    "try as a binding initialiser"
  )
}

test "contexts that already fix a construction are not T0224 (D380)" {
  assertEqualInt(
    unsolvedCtorErrors(
      "func c[S](x: in S): Res[Option[S], String] {\n  val body: (Int) -> Res[Option[S], String] = { d: Int ->\n    if d == 0 { return Err2(error = \"x\") }\n    Ok2(value = Some(value = x))\n  }\n  body(0)\n}\n"
    ),
    0,
    "a return in a generic lambda"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "record Game[S] { init: (Int) -> S }\nrecord Rendered[S] { state: S; width: Int }\nfunc c[S](game: Game[S]): Res[Rendered[S], String] {\n  val body: (Int) -> Res[Rendered[S], String] = { d: Int ->\n    val cur = game.init(1)\n    match d { case 0 -> Ok2(value = Rendered(state = cur, width = 1)); case _ -> Err2(error = \"x\") }\n  }\n  body(0)\n}\n"
    ),
    0,
    "a generic lambda whose tail is a match over constructions"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "record Game[S] { init: (Int) -> S }\nrecord Rendered[S] { state: S; width: Int }\nfunc c[S](game: Game[S]): Res[Rendered[S], String] {\n  val body: (Int) -> Res[Rendered[S], String] = { d: Int ->\n    val cur = game.init(1)\n    if d == 0 { Ok2(value = Rendered(state = cur, width = 1)) } else { Err2(error = \"x\") }\n  }\n  body(0)\n}\n"
    ),
    0,
    "a generic lambda whose tail is an if over constructions"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "func g[S](x: in S): Res[Option[S], String] {\n  val body: () -> Res[Option[S], String] = { -> match true { case true -> Ok2(value = Some(value = x)); case false -> Err2(error = \"e\") } }\n  body()\n}\n"
    ),
    0,
    "a lambda whose tail is a match"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "func f(c: in Bool): Int {\n  val l = [Ok2(value = 1), Err2(error = \"ab\"), Ok2(value = 3)]\n  l.count\n}\n"
    ),
    0,
    "list literal"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "func f(c: in Bool): Res[Int, String] {\n  val s = (if c { Err2(error = \"a\") } else { Err2(error = \"b\") })?\n  Ok2(value = 1)\n}\n"
    ),
    0,
    "branches of a ? operand"
  )
  assertEqualInt(
    unsolvedCtorErrors(
      "func take(o: in Option[Res[Int, String]]): Int { 1 }\nfunc f(): Int { take(Some(value = Ok2(value = 7))) }\n"
    ),
    0,
    "nested constructor argument"
  )
}

// #8181: an `if`/`match` operand whose first branch fixes no success type
// takes it from the later branch; an operand that fixes none takes the type
// of the position consuming it.
test "a `?` operand's open success type comes from its branches or its consumer (#8181)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "union Option[T] { case Some(value: T); case None }\n"
  val ifSrc = "package P\n" + monads + "func f(c: in Bool): Result[Int, String] {\n" +
    "  val s = (if c { Err(error = \"z\") } else { Ok(value = \"abc\") })?\n  Ok(value = s.length)\n}\n"
  val ifCr = parseCheck(ifSrc)
  assertEqualInt(diagCount(ifCr), 0, "Err-first if: clean (" + diagCodesOf(ifCr) + ")")
  assertEqual(recordedOperandType(ifCr, ifSrc, "(if c"), "Result[String, String]", "the later branch gives T")

  val noneSrc = "package P\n" + monads + "func f(c: in Bool): Option[Int] {\n" +
    "  val s = (match c { case true -> None; case false -> Some(value = \"abc\") })?\n  Some(value = s.length)\n}\n"
  val noneCr = parseCheck(noneSrc)
  assertEqualInt(diagCount(noneCr), 0, "None-first match: clean (" + diagCodesOf(noneCr) + ")")
  assertEqual(recordedOperandType(noneCr, noneSrc, "(match c"), "Option[String]", "the later arm gives T")

  val argSrc = "package P\n" + monads + "func two(a: in String, b: in String): Int { a.length + b.length }\n" +
    "func f(): Result[Int, String] {\n  Ok(value = two(\"a\", Err(error = \"q\")?))\n}\n"
  val argCr = parseCheck(argSrc)
  assertEqualInt(diagCount(argCr), 0, "call argument: clean (" + diagCodesOf(argCr) + ")")
  assertEqual(
    recordedOperandType(argCr, argSrc, "Err(error = \"q\")"),
    "Result[String, String]",
    "the parameter gives T"
  )

  val fieldSrc = "package P\n" + monads + "record Label { text: String }\n" +
    "func f(): Result[Int, String] {\n  val l = Label(text = Err(error = \"q\")?)\n  Ok(value = l.text.length)\n}\n"
  val fieldCr = parseCheck(fieldSrc)
  assertEqualInt(diagCount(fieldCr), 0, "record field: clean (" + diagCodesOf(fieldCr) + ")")
  assertEqual(
    recordedOperandType(fieldCr, fieldSrc, "Err(error = \"q\")"),
    "Result[String, String]",
    "the field gives T"
  )

  val binSrc = "package P\n" + monads + "func f(): Result[Int, String] {\n" +
    "  if Err(error = \"q\")? == \"s\" { return Ok(value = 1) }\n  Ok(value = 0)\n}\n"
  val binCr = parseCheck(binSrc)
  assertEqualInt(diagCount(binCr), 0, "binary operand: clean (" + diagCodesOf(binCr) + ")")
  assertEqual(
    recordedOperandType(binCr, binSrc, "Err(error = \"q\")"),
    "Result[String, String]",
    "the other operand gives T"
  )

  val discardSrc = "package P\n" + monads + "func f(c: in Bool): Result[Int, String] {\n" +
    "  if c {\n    val _ = Err(error = \"q\")?\n  }\n  Ok(value = 1)\n}\n"
  val discardCr = parseCheck(discardSrc)
  assertEqualInt(diagCount(discardCr), 0, "val _: clean (" + diagCodesOf(discardCr) + ")")
  assertEqual(recordedOperandType(discardCr, discardSrc, "Err(error = \"q\")"), "", "discarded: not recorded")
}

// #8181: an operand that fixes no success type, where nothing gives it one,
// never yields a value and is accepted with no recorded type (no guess); the
// typed IR takes the enclosing function's own instantiation.  A
// generic parameter takes the type the call's expected result binds.
test "a `?` operand nothing gives a success type is not guessed (#8181)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "union Option[T] { case Some(value: T); case None }\n"
  val tupSrc = "package P\n" + monads + "func f(): Result[Int, String] {\n" +
    "  val (s, n) = (Err(error = \"t\")?, 1)\n  Ok(value = n)\n}\n"
  val tupCr = parseCheck(tupSrc)
  assertEqualInt(diagCount(tupCr), 0, "a tuple element: clean (" + diagCodesOf(tupCr) + ")")
  assertEqual(recordedOperandType(tupCr, tupSrc, "Err(error = \"t\")"), "", "a tuple element: not recorded")
  assertEqual(fallbackOperandType(tupCr, tupSrc, "Err(error = \"t\")"), "Result[Int, String]", "the fallback")
  val bindSrc = "package P\n" + monads + "func f(): Option[Int] {\n  val s = None?\n  Some(value = 1)\n}\n"
  val bindCr = parseCheck(bindSrc)
  assertEqualInt(diagCount(bindCr), 0, "an unannotated binding: clean (" + diagCodesOf(bindCr) + ")")
  assertEqual(recordedOperandType(bindCr, bindSrc, "None?"), "", "an unannotated binding: not recorded")
  val genSrc = "package P\n" + monads + "func gen[T](x: in T): T { x }\n" +
    "func f(): Result[Int, String] {\n  val s: String = gen(Err(error = \"g\")?)\n  Ok(value = s.length)\n}\n"
  val genCr = parseCheck(genSrc)
  assertEqualInt(diagCount(genCr), 0, "a generic argument: clean (" + diagCodesOf(genCr) + ")")
  assertEqual(
    recordedOperandType(genCr, genSrc, "Err(error = \"g\")"),
    "Result[String, String]",
    "the expected result binds the generic parameter"
  )
  val nestedSrc = "package P\n" + monads + "func id[T](x: in T): T { x }\nfunc lenOf(s: in String): Int { s.length }\n" +
    "func f(): Result[Int, String] {\n  Ok(value = lenOf(id(Err(error = \"n\")?)))\n}\n"
  val nestedCr = parseCheck(nestedSrc)
  assertEqualInt(diagCount(nestedCr), 0, "a nested generic argument: clean (" + diagCodesOf(nestedCr) + ")")
  assertEqual(
    recordedOperandType(nestedCr, nestedSrc, "Err(error = \"n\")"),
    "Result[String, String]",
    "the outer parameter binds the inner generic call's result"
  )
  val openGenSrc = "package P\n" + monads + "func id[T](x: in T): T { x }\n" +
    "func f(): Result[Int, String] {\n  val s = id(Err(error = \"o\")?)\n  Ok(value = 1)\n}\n"
  val openGenCr = parseCheck(openGenSrc)
  assertEqualInt(diagCount(openGenCr), 0, "an open generic argument: clean (" + diagCodesOf(openGenCr) + ")")
  assertEqual(
    recordedOperandType(openGenCr, openGenSrc, "Err(error = \"o\")"),
    "",
    "an open generic argument: not recorded"
  )
  assertEqual(
    fallbackOperandType(openGenCr, openGenSrc, "Err(error = \"o\")"),
    "",
    "an open generic argument: no fallback"
  )
}

// #8181: a nest of calls around a `?` is checked once, not once per
// enclosing call: depth 20 checks in time linear in the depth (it took
// minutes when each level re-checked its argument).
func nestedPassSource(depth: in Int, operand: in String, genericPass: in Bool): String {
  var open = ""
  var close = ""
  var i = 0
  while i < depth {
    open = open + "pass("
    close = close + ")"
    i = i + 1
  }
  val passDecl = if genericPass {
    "func pass[T](x: in T): T { x }\n"
  } else {
    "func pass(s: in String): String { s }\n"
  }
  "package P\n" + "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" + passDecl +
    "func f(r: in Result[String, String]): Result[Int, String] {\n  val s: String = " +
    open +
    operand +
    close +
    "\n  Ok(value = s.length)\n}\n"
}

test "a `?` nested in depth-20 calls checks in linear time (#8181)" {
  val start = Time.nowEpochMillis()
  val srcs: List[String] = newList()
  srcs.add(nestedPassSource(20, "r?", false))
  srcs.add(nestedPassSource(20, "Err(error = \"e\")?", false))
  srcs.add(nestedPassSource(20, "r?", true))
  srcs.add(nestedPassSource(20, "Err(error = \"e\")?", true))
  for src in srcs {
    val cr = parseCheck(src)
    assertEqualInt(diagCount(cr), 0, "a depth-20 nest: clean (" + diagCodesOf(cr) + ")")
  }
  val genErr = nestedPassSource(20, "Err(error = \"e\")?", true)
  assertEqual(
    recordedOperandType(parseCheck(genErr), genErr, "Err(error = \"e\")"),
    "Result[String, String]",
    "the expected result reaches the innermost generic call"
  )
  val elapsed = Time.nowEpochMillis() - start
  assertTrue(elapsed < 30000i64, "depth-20 nests checked in " + toString(elapsed) + " ms")
}

// #8181: `?` re-wraps the operand's error in the function's `Err`, so the
// operand must be of the function's monad, with an error type assignable to
// the function's; one that widens is converted.
test "a `?` operand of another error type or monad is T0169 (#8181)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "union Option[T] { case Some(value: T); case None }\n"
  val errSrc = "package P\n" + monads +
    "func f(): Result[Int, String] {\n  val x: Int = Err(error = 5)?\n  Ok(value = x)\n}\n"
  val errCr = parseCheck(errSrc)
  assertEqualInt(
    countDiagCode(errCr, "T0169"),
    1,
    "Err of Int in a Result[_, String] function (" + diagCodesOf(errCr) + ")"
  )
  val callSrc = "package P\n" + monads + "func g(): Result[Int, Int] { Ok(value = 1) }\n" +
    "func f(): Result[Int, String] {\n  val x = g()?\n  Ok(value = x)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(callSrc), "T0169"), 1, "a call's Result of another error type")
  val monadSrc = "package P\n" + monads + "func g(): Option[Int] { Some(value = 1) }\n" +
    "func f(): Result[Int, String] {\n  val x = g()?\n  Ok(value = x)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(monadSrc), "T0169"), 1, "an Option in a Result function")
  val sameSrc = "package P\n" + monads + "func g(): Result[String, String] { Ok(value = \"s\") }\n" +
    "func f(): Result[Int, String] {\n  val x = g()?\n  Ok(value = x.length)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(sameSrc), "T0169"), 0, "the same error type")
  val genSrc = "package P\n" + monads +
    "func f[E](r: in Result[Int, E]): Result[Int, E] {\n  val x = r?\n  Ok(value = x)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(genSrc), "T0169"), 0, "the function's own type parameter")
  val wideSrc = "package P\n" + monads +
    "func f(): Result[Int, Long] {\n  val s: String = Err(error = 5)?\n  Ok(value = s.length)\n}\n"
  val wideCr = parseCheck(wideSrc)
  assertEqualInt(countDiagCode(wideCr, "T0169"), 0, "an error type that widens (" + diagCodesOf(wideCr) + ")")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2954: unknown constraint name in where-clause emits T0111 warning.
// T0111 fires at the call site (checkBoundsSatisfied); T0051 fires at the
// definition site.  A call to f(42) is needed to trigger the call-site path.
// ─────────────────────────────────────────────────────────────────────────────
test "unknown constraint emits T0111 warning" {
  val src = "package P\nfunc f[T](x: in T): T where T: Addd { x }\nfunc g(): Int { f(42) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0111"), "unknown constraint: T0111")
}

// #5549 / D-progress-807: T0051 (declaration site) and T0111 (call site)
// are two INDEPENDENT diagnostics that both fire for the same malformed
// where-clause once it is actually called — not two severities chosen
// between for one situation.  T0051 alone needs no call at all.
test "unknown constraint at declaration alone (no call) emits T0051, no T0111" {
  val src = "package P\nfunc f[T](x: in T): T where T: Addd { x }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0051"), "unknown constraint, uncalled: T0051 at declaration")
  assertTrue(not hasDiagCode(cr, "T0111"), "unknown constraint, uncalled: no T0111 (no call site to check)")
}

test "unknown constraint, once called, emits BOTH T0051 and T0111" {
  val src = "package P\nfunc f[T](x: in T): T where T: Addd { x }\nfunc g(): Int { f(42) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0051"), "unknown constraint, called: T0051 still fires at declaration")
  assertTrue(hasDiagCode(cr, "T0111"), "unknown constraint, called: T0111 also fires at the call site")
}

// #5549 / D-progress-807: `Copyable` was speced (D034) but never
// implemented in the self-hosted checker — dropped from the practical
// marker vocabulary (docs/01 §generics).  It now behaves exactly like
// any other unrecognised where-clause name: T0051 at declaration.
test "Copyable where-bound is an unknown constraint, T0051" {
  val src = "package P\nfunc f[T](x: in T): T where T: Copyable { x }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0051"), "Copyable dropped from the marker vocabulary: T0051")
}

// #5549 / D-progress-807: `hasDerive` gained a `TyPrim` arm mirroring
// `mono.l`'s `primitiveSatisfiesMarker` — a primitive type argument must
// satisfy a capability marker bound without any `derives` clause (it has
// none to opt into).  Previously `hasDerive` returned `false` for every
// `TyPrim`, so this call wrongly raised T0108.
test "primitive type argument satisfies a capability marker where-bound, no T0108" {
  val src = "package P\nfunc add2[T](a: in T, b: in T): T where T: Add { default() }\nfunc f(): Int { add2(1, 2) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0108"), "Int satisfies where T: Add: no T0108")
}

test "primitive type argument satisfies Compare/Equals/Hash/Default where-bounds, no T0108" {
  val src = "package P\nfunc cmp[T](a: in T, b: in T): T where T: Compare + Equals + Hash + Default { a }\nfunc f(): Int { cmp(1, 2) }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0108"), "Int satisfies Compare/Equals/Hash/Default: no T0108")
}

test "String satisfies Add where-bound via concatenation, no T0108" {
  val src = "package P\nfunc cat[T](a: in T, b: in T): T where T: Add { default() }\nfunc f(): String { cat(\"a\", \"b\") }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0108"), "String satisfies where T: Add (concatenation): no T0108")
}

test "primitive type argument still rejects a non-arithmetic capability, T0108" {
  // Bool has no Add/Sub/Mul/Div/Mod capability -- confirms the TyPrim arm
  // is a real capability table, not a blanket "primitives always satisfy".
  val src = "package P\nfunc add2[T](a: in T, b: in T): T where T: Add { default() }\nfunc f(): Bool { add2(true, false) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0108"), "Bool does not satisfy where T: Add: T0108")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2179: inferGenericArgs handles nested generic positions (e.g. Seq[T] fields).
// Uses a locally-defined generic wrapper so stdlib is not needed during the
// single-file parseCheck (check() has no imported packages).
// ─────────────────────────────────────────────────────────────────────────────
test "union case with nested generic field infers parent type" {
  val src = "package P\nrecord Seq[T] { head: T }\nunion Box[T] { case Wrap(items: Seq[T]) }\nfunc f(xs: in Seq[Int]): Box[Int] { Wrap(items = xs) }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "nested Seq[T] field: type inferred correctly, no errors")
}

// ─────────────────────────────────────────────────────────────────────────────
// #3157: named constructor args may be supplied in any order — the type
// checker must pair each named arg's type with its declared field by name,
// not positionally.  Pair[A, B] { first: A; second: B } constructed as
// Pair(second = "x", first = 1) must infer A=Int, B=String, not A=String, B=Int.
// ─────────────────────────────────────────────────────────────────────────────
test "generic ctor named args in reverse order infer correct type args" {
  val src = "package P\nrecord Pair[A, B] { first: A; second: B }\nfunc f(): Pair[Int, String] { Pair(second = \"x\", first = 1) }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "named args in reverse order: no errors")
}

test "generic ctor named args in declaration order also work" {
  val src = "package P\nrecord Pair[A, B] { first: A; second: B }\nfunc f(): Pair[Int, String] { Pair(first = 1, second = \"x\") }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "named args in declaration order: no errors")
}

// ─────────────────────────────────────────────────────────────────────────────
// #3156: missing a required field on a generic constructor should emit T0105
// (missing required field), not T0110 (cannot infer type arguments).
// ─────────────────────────────────────────────────────────────────────────────
test "generic ctor missing required field emits T0105 not T0110" {
  val src = "package P\nrecord Pair[A, B] { first: A; second: B }\nfunc f(): Unit { val _ = Pair(first = 1) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0105"), "missing required field: T0105")
  assertTrue(not hasDiagCode(cr, "T0110"), "missing required field: not T0110")
}

// #6739: the #3156 missing-field check above was scoped only to the generic
// constructor path — a non-generic record silently type-checked an
// all-named-args construction that omitted a required (no-default) field,
// then emitted invalid IL at codegen (InvalidProgramException at runtime).
test "non-generic ctor missing required field emits T0105" {
  val src = "package P\nrecord Three { a: String; b: String; c: String }\nfunc f(): Unit { val _ = Three(a = \"x\", b = \"y\") }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0105"), "non-generic missing required field: T0105")
}

test "non-generic ctor missing field with default is not reported" {
  val src = "package P\nrecord Three { a: String; b: String; c: String = \"z\" }\nfunc f(): Unit { val _ = Three(a = \"x\", b = \"y\") }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0105"), "non-generic missing defaulted field: no T0105")
}

test "non-generic ctor all required fields supplied is clean" {
  val src = "package P\nrecord Three { a: String; b: String; c: String }\nfunc f(): Unit { val _ = Three(a = \"x\", b = \"y\", c = \"z\") }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "non-generic all fields supplied: no errors")
}

// ─────────────────────────────────────────────────────────────────────────────
// #3066: function-call named args are validated against their named parameter,
// not positionally.  `foo(b = 2, a = "x")` for `foo(a: String, b: Int = 0)`
// is clean; `foo(b = "x", a = 2)` mismatches both parameters (T0043).
// ─────────────────────────────────────────────────────────────────────────────
test "named args reversed heterogeneous clean" {
  val src = "package P\nfunc foo(a: in String, b: in Int = 0): Unit {}\nfunc f(): Unit { foo(b = 2, a = \"x\") }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "named args reversed: types align by name, no T0043")
}

test "named args reversed wrong types rejected" {
  val src = "package P\nfunc foo(a: in String, b: in Int = 0): Unit {}\nfunc f(): Unit { foo(b = \"x\", a = 2) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "named args reversed with wrong types: T0043")
}

// #3066: the T0085 l-value check pairs an out-of-order named `out` argument
// with its declared parameter — a `var` supplied by name is accepted, a `val`
// supplied by name is rejected.
test "named out arg out of order aligned" {
  val ok = "package P\nfunc g(x: out Int, label: in String): Unit { x = 5 }\nfunc f(): Unit {\n  var y = 0\n  g(label = \"L\", x = y)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0085"), "named out arg (var) out of order: no T0085")
  val bad = "package P\nfunc g(x: out Int, label: in String): Unit { x = 5 }\nfunc f(): Unit {\n  val y = 0\n  g(label = \"L\", x = y)\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0085"), "named out arg (val) out of order: T0085")
}

// ─────────────────────────────────────────────────────────────────────────────
// #3160: a value expression used as a type argument in an alias RHS is T0109
// (not the misleading T0012 "primitive does not take type arguments").
// ─────────────────────────────────────────────────────────────────────────────
test "alias rhs value type arg emits T0109" {
  val src = "package P\nimport Std.Collections\nalias Bad = List[1]\nfunc f(x: in Bad): Unit {}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0109"), "alias RHS value type-arg: T0109")
  assertTrue(not hasDiagCode(cr, "T0012"), "alias RHS value type-arg: not T0012")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2611: an alias target resolves with scope priority — when the current
// package declares `record Random` and an imported package also exports a
// `Random`, `alias R = Random` must bind to the current-package type, so a
// body constructing the local `Random` satisfies an `R` return cleanly.
// ─────────────────────────────────────────────────────────────────────────────
test "alias target prefers current package over import" {
  val dep = parse("package Q\npub record Random {\n  q: Int\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Q",
      items = dep.file.items,
      imports = collectImportNames(dep.file.imports),
      wholeImports = collectWholeImportNames(dep.file.imports)
    )
  )
  val src = "package P\nimport Q\nrecord Random {\n  x: Int\n}\nalias R = Random\nfunc f(): R { Random(x = 1) }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(errorCount(cr), 0, "alias target: current-package Random wins over imported Q.Random")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2355: a value-position `try` handler that can produce a value must be
// compatible with the try body type (both feed one shared temp).  A diverging
// (`panic`/throw → Never) handler stays accepted.
// ─────────────────────────────────────────────────────────────────────────────
test "try value handler type mismatch rejected" {
  val bad = "package P\nfunc f(): Int {\n  val x: Int = try {\n    1\n  } catch Bug as b {\n    \"error\"\n  }\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0067"), "try value: String handler vs Int body: T0067")
}

test "try value diverging handler accepted" {
  val ok = "package P\nfunc f(): Int {\n  val x: Int = try {\n    1\n  } catch Bug as b {\n    panic(\"boom\")\n  }\n  x\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0067"), "try value: Never handler is compatible with any body")
}

test "try value matching handler accepted" {
  val ok = "package P\nfunc f(): Int {\n  val x: Int = try {\n    1\n  } catch Bug as b {\n    0\n  }\n  x\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0067"), "try value: Int handler matches Int body")
}

// Statement-position try whose value is discarded: a Unit handler beside a
// value-producing body must stay accepted (the shared temp is never read).
test "try statement unit handler accepted" {
  val ok = "package P\nfunc consume(n: in Int): Unit {}\nfunc f(): Unit {\n  try {\n    1\n  } catch Bug as b {\n    consume(0)\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0067"), "try statement: Unit handler absorbed, no T0067")
}

// #3262: a *value-position* try with a non-Unit body and a Unit handler must
// raise T0067.  If the catch fires, the shared codegen temp the value binds to
// is left unassigned, so silently absorbing the Unit handler (as the earlier
// blanket Unit leniency did) was unsound.
test "try value unit handler rejected" {
  val bad = "package P\nfunc f(): Int {\n  val x: Int = try {\n    42\n  } catch Bug as b {\n    ()\n  }\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0067"), "try value: Unit handler vs Int body: T0067")
}

// #3262 companion: the statement-position counterpart of the case above stays
// clean — the trailing `try` is a Unit-returning function body, so its value is
// discarded and a Unit handler beside a value-producing body is fine.
test "try statement unit handler with value body accepted" {
  val ok = "package P\nfunc f(): Unit {\n  try {\n    42\n  } catch Bug as b {\n    ()\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0067"), "try statement: Unit handler beside Int body absorbed, no T0067")
}

// #3361: a *non-trailing* try inside a value-position block discards its value,
// so a Unit handler beside a non-Unit body must stay absorbed even when the
// enclosing function returns Int.  The `tryValuePos = valuePos and (i == last)`
// guard makes the non-trailing case statement-position; this pins it so a
// future isLast refactor cannot silently regress it back to a spurious T0067.
test "try non-trailing value-position block stays clean" {
  val ok = "package P\nfunc f(): Int {\n  try {\n    42\n  } catch Bug as b {\n    ()\n  }\n  99\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0067"), "non-trailing try: Unit handler discarded, no T0067")
}

// ─────────────────────────────────────────────────────────────────────────────
// PR #6547 review findings #6602-#6605: four regressions introduced by the
// #3362 value-position-aware `unifyBranchTypes` fix, all in the same
// diverging-trailing-statement / value-position-threading area.  These pin
// the fixes so a future revert of any one of them is caught by CI.
// ─────────────────────────────────────────────────────────────────────────────
// #3362 regression guard: the generalized else-if/braced-block Unit-absorption
// shape stays diagnostic-free in both its sugared `else if` form and its
// fully-braced `else { if ... }` twin.
test "else if braced Unit absorption stays clean" {
  val sugared = "package P\nfunc consume(n: in Int): Unit {}\nfunc f(c: in Bool, d: in Bool): Unit {\n  if c { consume(1) } else if d { 2 } else { () }\n}\n"
  assertEqualInt(diagCount(parseCheck(sugared)), 0, "else-if sugar: mixed value/Unit arms absorbed, no diagnostics")
  val braced = "package P\nfunc consume(n: in Int): Unit {}\nfunc f(c: in Bool, d: in Bool): Unit {\n  if c { consume(1) } else { if d { 2 } else { () } }\n}\n"
  assertEqualInt(
    diagCount(parseCheck(braced)),
    0,
    "else-if braced twin: mixed value/Unit arms absorbed, no diagnostics"
  )
}

// #6602: an unconditional `do { }` loop (the language's unlabelled-`loop`
// form) that only exits via `return` diverges — its type is `Never`, so it
// satisfies a non-Unit declared return type instead of false-firing T0070.
test "unconditional do loop diverges no T0070" {
  val src = "package P\nfunc c(): Bool { true }\nfunc f(): Int {\n  do {\n    if c() { return 1 }\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "do-loop-only-return trailing statement: no spurious T0070")
}

// #6602: `while true { }` is the same unconditional-loop shape for divergence.
test "while true diverges no T0070" {
  val src = "package P\nfunc c(): Bool { true }\nfunc f(): Int {\n  while true {\n    if c() { return 1 }\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "while-true-only-return trailing statement: no spurious T0070")
}

// #6602 regression guard: a `do` loop that CAN exit via an escaping `break`
// is not unconditionally-divergent — it can still fall through with `Unit`.
// `checkFunctionBody`'s isUnit/isNever leniency absorbs a bare Unit-typed
// trailing statement either way, so this is pinned through a value-position
// consumer (a `val` binding) where Unit and Never are NOT interchangeable:
// wrongly typing the loop as `Never` here would silently swallow a real
// T0060 mismatch.
test "do loop with escaping break not divergent" {
  val src = "package P\nfunc f(c: in Bool): Unit {\n  val x: Int = {\n    do {\n      if c { break }\n    }\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0060"), "do-loop with an escaping break: still Unit-typed, T0060 fires")
}

// #6651: `breakTargetsLoop`'s `nested` parameter was threaded through
// `blockMayEscapeLoop`/`exprMayEscapeLoop`/`stmtMayEscapeLoop` but never
// actually consulted, so a bare `break` inside a NESTED inner loop was
// misclassified as escaping the OUTER loop under analysis.  Here the outer
// `do` loop's only `break` is scoped to the inner `for` loop, so the `do`
// loop itself never escapes and diverges (its only way out is `return`, of
// which there is none, so it's an infinite loop) — its type is `Never`,
// satisfying the declared `Int` return without a spurious T0070.  Before the
// fix, `breakTargetsLoop` ignored `nested` and unconditionally returned
// `true`, so the inner `break` was wrongly counted as escaping the `do`
// loop, typing it `Unit` and false-firing T0070.
test "nested loop break does not escape outer loop diverges no T0070" {
  val src = "package P\nfunc c(): Bool { true }\nfunc f(): Int {\n  do {\n    for i in 0 ..< 3 {\n      if c() { break }\n    }\n  }\n}\n"
  assertEqualInt(
    diagCount(parseCheck(src)),
    0,
    "do-loop whose only break is scoped to a nested for-loop: outer loop still diverges, no spurious T0070"
  )
}

// #6651 correct-positive companion: a bare `break` that sits directly in the
// OUTER loop's own body (beside, not inside, a nested inner loop) must still
// be recognised as escaping that outer loop — confirms the `nested` fix
// didn't overcorrect into never detecting a genuine escape.  Value-position
// pinning matches "do loop with escaping break not divergent" above.
test "outer loop direct break still escapes beside nested inner loop" {
  val src = "package P\nfunc c(): Bool { true }\nfunc f(cond: in Bool): Unit {\n  val x: Int = {\n    do {\n      for i in 0 ..< 3 {\n        if c() { break }\n      }\n      if cond { break }\n    }\n  }\n}\n"
  assertTrue(
    hasDiagCode(parseCheck(src), "T0060"),
    "do-loop with a direct escaping break beside a nested loop: still Unit-typed, T0060 fires"
  )
}

// #6603: `scope { }`'s checked body type (`Never`, when every path through it
// diverges) must propagate to the enclosing block instead of defaulting to
// `Unit` — the trailing statement here is `SExpr(EIf)`, not `SReturn`, so
// only capturing `checkBlock`'s actual result (not the syntax-only
// `statementDiverges`) catches this.
test "scope trailing if else diverges no T0070" {
  val src = "package P\nfunc g(): Int { 1 }\nfunc f(c: in Bool): Int {\n  scope {\n    if c { return g() } else { return 0 }\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "scope with fully-diverging if/else body: no spurious T0070")
}

// #6603: the simpler single-statement `scope { return g() }` shape.
test "scope return stays clean" {
  val src = "package P\nfunc g(): Int { 1 }\nfunc f(): Int {\n  scope {\n    return g()\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "scope { return g() }: no spurious T0070")
}

// #6681: `scope { }` is a `Unit`-typed construct at runtime — its own
// non-diverging trailing-expression value must never leak into the
// enclosing block's checked type. Before the fix, `checkBlock`'s `SScope`
// arm assigned `lastExprType` to the scope body's checked value type
// unconditionally, so `scope { 42 }` inside an `Int`-returning function
// passed `typeAssignable(Int, Int)` with zero diagnostics even though
// codegen never materializes a value for `scope { }` (msil `lowerBlockMsil`,
// jvm `05_stmts.l`) — an unverifiable-IL / garbage-return silent miscompile.
test "trailing scope leaking its value type is rejected with T0070 (#6681)" {
  val src = "package P\nfunc f(): Int {\n  scope {\n    42\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0070"),
    "scope { 42 } in an Int-returning function: T0070 (scope discards its value, is Unit)"
  )
}

// Companion to #6681: a `Unit`-returning function with a trailing
// `scope { 42 }` must still compile clean — once the fix correctly
// discards the scope's leaked value type, only the enclosing `Unit`
// return type is checked against the (now-Unit) scope type.
test "trailing scope in a Unit function stays clean (#6681)" {
  val src = "package P\nfunc f(): Unit {\n  scope {\n    42\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "scope { 42 } in a Unit-returning function: no spurious T0070")
}

// #6604: `inferLambda` threads the lambda's expected return type the same way
// `checkFunctionBody` threads `bodyValuePos` — a `Unit`-expected lambda whose
// trailing statement is a discarded mixed-type `if` must stay clean, not
// reintroduce the leniency regression #3362 fixed one layer up.
test "unit lambda mixed if body stays clean" {
  val src = "package P\nfunc compute(): Int { 1 }\nfunc each(f: in (Bool) -> Unit): Unit { f(true) }\nfunc g(): Unit {\n  each((c) -> { if c { compute() } else { () } })\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "Unit-returning lambda with discarded mixed-type if: no spurious T0067")
}

// #6604 regression guard: a stronger pin that actually distinguishes
// value-position from statement-position inside a lambda body (unlike the
// mixed-`if` shape above, whose Unit-absorption is already position-blind) —
// a trailing `try` whose non-Unit body sits beside a Unit handler is only
// safe to absorb when the lambda's expected return type is `Unit`.  Reverting
// `inferLambda`'s hardcoded `valuePos = true` reintroduces this exact T0067.
test "unit lambda try unit handler stays clean" {
  val src = "package P\nfunc each(f: in (Bool) -> Unit): Unit { f(true) }\nfunc g(): Unit {\n  each((c) -> {\n    try {\n      42\n    } catch Bug as b {\n      ()\n    }\n  })\n}\n"
  assertTrue(
    not hasDiagCode(parseCheck(src), "T0067"),
    "Unit-expected lambda: try body/Unit handler absorbed in statement position, no T0067"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #3187: a refutable `for` pattern is rejected by the type checker (T0112) —
// codegen has no failure path for a non-matching element, so accepting it
// produced a broken binary behind an F0021 println.  Irrefutable tuple
// patterns stay accepted.
// ─────────────────────────────────────────────────────────────────────────────
test "for refutable pattern rejected" {
  val bad = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\nfunc f(xs: in slice[Opt[Int]]): Unit {\n  for Sm(v) in xs {\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0112"), "for over constructor pattern: T0112")
}

test "for tuple pattern accepted" {
  val ok = "package P\nfunc f(xs: in slice[(Int, String)]): Int {\n  var total = 0\n  for (n, s) in xs {\n    total = total + n\n  }\n  total\n}\n"
  val cr = parseCheck(ok)
  assertTrue(not hasDiagCode(cr, "T0112"), "for over tuple pattern: no T0112")
  assertEqualInt(diagCount(cr), 0, "for over tuple pattern: clean")
}

// ─────────────────────────────────────────────────────────────────────────────
// #2993: config block well-formedness (D046 / docs/25-config-blocks.md).
// Field types outside Bool/Int/Long/Float/Double/String are rejected with
// G0009; non-literal or kind-mismatched defaults with G0010; duplicate field
// names with G0013.  Before this guard, a Float/Long config field silently
// miscompiled (zero-filled default, invalid IL on the env-parse path).
// ─────────────────────────────────────────────────────────────────────────────
test "config field type guard" {
  val bad = "package P\nconfig S { c: Char }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "G0009"), "config: Char field rejected with G0009")
  val badList = "package P\nconfig S { xs: slice[String] }\n"
  assertTrue(hasDiagCode(parseCheck(badList), "G0009"), "config: list field rejected with G0009")
  val ok = "package P\nconfig S2 { a: Bool = true; b: Int = 1; c: Long = 2; d: Float = 0.5; e: Double = 1.5; f: String = \"x\"; g: Int }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "config: full v1 type set accepted")
}

test "config default literal guard" {
  val bad = "package P\nconfig S3 { p: Int = \"oops\" }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "G0010"), "config: kind-mismatched default rejected with G0010")
  val nonLit = "package P\nconfig S5 { p: Int = f() }\nfunc f(): Int { 1 }\n"
  assertTrue(hasDiagCode(parseCheck(nonLit), "G0010"), "config: non-literal default rejected with G0010")
  val neg = "package P\nconfig S4 { off: Int = -1; r: Float = -0.5; w: Long = -9000000000; d: Double = -2.5 }\n"
  assertEqualInt(diagCount(parseCheck(neg)), 0, "config: negated numeric defaults accepted")
  val widen = "package P\nconfig S6 { cap: Long = 5; rate: Float = 2; scale: Double = 3 }\n"
  assertEqualInt(diagCount(parseCheck(widen)), 0, "config: Int literal widens to Long/Float/Double")
}

// #7229: a config field may be a range of Int / Long / Float / Double with
// literal, non-empty bounds; its default must lie inside the range.
test "config range fields" {
  val ok = "package P\nconfig R1 { port: Int range 1 ..= 65535 = 8080; ttl: Long range 1 .. = 60; ratio: Double range 0.0 ..< 1.0 = 0.5; cap: Int range ..= 100; neg: Int range -10 ..= -1 = -5 }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "config: range fields with in-range defaults accepted")
  val outside = "package P\nconfig R2 { port: Int range 1 ..= 65535 = 0 }\n"
  assertTrue(hasDiagCode(parseCheck(outside), "G0010"), "config: default below the range is G0010")
  val exclusive = "package P\nconfig R3 { ratio: Double range 0.0 ..< 1.0 = 1.0 }\n"
  assertTrue(hasDiagCode(parseCheck(exclusive), "G0010"), "config: default at an exclusive upper bound is G0010")
  val nonLit = "package P\nval lo = 1\nconfig R4 { port: Int range lo ..= 10 }\n"
  assertTrue(hasDiagCode(parseCheck(nonLit), "G0009"), "config: a non-literal bound is G0009")
  val empty = "package P\nconfig R5 { n: Int range 10 ..= 1 }\n"
  assertTrue(hasDiagCode(parseCheck(empty), "G0009"), "config: an empty range is G0009")
  val floatBound = "package P\nconfig R6 { n: Int range 0 ..= 1.5 }\n"
  assertTrue(hasDiagCode(parseCheck(floatBound), "G0009"), "config: a float bound on an Int field is G0009")
  val wide = "package P\nconfig R7 { n: Int range 0 ..= 3000000000 }\n"
  assertTrue(hasDiagCode(parseCheck(wide), "G0009"), "config: an Int bound outside Int is G0009")
  val str = "package P\nconfig R8 { s: String range 1 ..= 2 }\n"
  assertTrue(hasDiagCode(parseCheck(str), "G0009"), "config: a range of String is G0009")
}

// #7229: an aspect's own ranged config field is checked like a config block's.
test "aspect config range fields" {
  val bad = "package P\naspect Twice {\n  matches: name in { work }\n  config {\n    times: Int range 1 ..= 5 = 9\n  }\n  around(call) -> ret {\n    ret = call.proceed()\n  }\n}\nfunc work(x: in Int): Int = x\n"
  assertTrue(hasDiagCode(parseCheck(bad), "G0010"), "aspect config: default outside the range is G0010")
  val ok = "package P\naspect Twice {\n  matches: name in { work }\n  config {\n    times: Int range 1 ..= 5 = 2\n  }\n  around(call) -> ret {\n    ret = call.proceed()\n  }\n}\nfunc work(x: in Int): Int = x\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "G0010"), "aspect config: in-range default accepted")
  val str = "package P\naspect Twice {\n  matches: name in { work }\n  config {\n    s: String range 1 ..= 2 = \"a\"\n  }\n  around(call) -> ret {\n    ret = call.proceed()\n  }\n}\nfunc work(x: in Int): Int = x\n"
  assertTrue(hasDiagCode(parseCheck(str), "G0009"), "aspect config: a range of String is G0009")
}

test "config duplicate field" {
  val dup = "package P\nconfig S7 { p: Int = 1; p: Int = 2 }\n"
  assertTrue(hasDiagCode(parseCheck(dup), "G0013"), "config: duplicate field rejected with G0013")
}

// #3261: the refutability check must recurse into tuple elements — a
// constructor pattern nested inside an otherwise-irrefutable tuple is
// still refutable and must be rejected.
test "for tuple-of-refutable pattern rejected" {
  val bad = "package P\nunion Opt[T] {\n  case Sm(value: T)\n  case Nn\n}\nfunc f(xs: in slice[(Int, Opt[Int])]): Unit {\n  for (n, Sm(v)) in xs {\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0112"), "for tuple containing constructor: T0112")
}

test "for nested tuple pattern accepted" {
  val ok = "package P\nfunc f(xs: in slice[(Int, (Int, String))]): Int {\n  var total = 0\n  for (a, (b, s)) in xs {\n    total = total + a + b\n  }\n  total\n}\n"
  val cr = parseCheck(ok)
  assertTrue(not hasDiagCode(cr, "T0112"), "for over nested tuple pattern: no T0112")
  assertEqualInt(diagCount(cr), 0, "for over nested tuple pattern: clean")
}

// ─────────────────────────────────────────────────────────────────────────────
// docs/59 A1: `for`-loop element typing over ranges and List.  Before this a
// range-driven loop variable was `TyError` (universal wildcard), so the loop
// body was effectively unchecked, and the range bounds themselves were never
// visited by the checker at all.
// ─────────────────────────────────────────────────────────────────────────────
test "for range binds Int" {
  val ok = "package P\nfunc f(n: in Int): Int {\n  var total = 0\n  for i in 0 ..< n {\n    total = total + i\n  }\n  total\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "range-for: Int loop var in arithmetic is clean")
  val bad = "package P\nfunc g(n: in Int): Unit {\n  for i in 0 ..< n {\n    val s: String = i\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "range-for: String binding of an Int loop var is T0060")
}

test "for range binds Long" {
  val ok = "package P\nfunc f(): Long {\n  var total: Long = 0\n  for i in 1i64 ..= 3i64 {\n    total = total + i\n  }\n  total\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "range-for: Long bounds bind a Long loop var")
  val bad = "package P\nfunc g(): Unit {\n  for i in 1i64 ..= 3i64 {\n    val n: Int = i\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "range-for: Int binding of a Long loop var is T0060")
}

test "for range bound exprs are checked" {
  val bad = "package P\nfunc h(k: in Int): Int { k }\nfunc f(): Unit {\n  for i in 0 ..< h(\"s\") {\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0043"), "range-for: a bad call inside a bound is now caught (T0043)")
}

// Known-mismatched bound widths (Int lo, Long hi) have no working lowering on
// either backend (the JVM counting-for panics; MSIL emits width-mismatched IL),
// so the checker degrades the binding to the lenient wildcard rather than
// claiming a type — no new rejections for a shape codegen owns.
test "for range mixed-width bounds degrade" {
  val src = "package P\nfunc f(n: in Long): Unit {\n  for i in 0 ..< n {\n    val s: String = i\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "range-for: mixed Int/Long bounds keep the lenient wildcard")
}

test "for over List binds element type" {
  val ok = "package P\nextern type List[T] = \"System.Collections.Generic.List`1\"\nfunc f(xs: in List[String]): Int {\n  var n = 0\n  for s in xs {\n    n = n + s.length\n  }\n  n\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "list-for: String element member access is clean")
  val bad = "package P\nextern type List[T] = \"System.Collections.Generic.List`1\"\nfunc g(xs: in List[String]): Unit {\n  for s in xs {\n    val i: Int = s\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "list-for: Int binding of a String element is T0060")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6720: D-progress-818 broadened the `SFor` single-type-param generic
// fallback to type ANY single-param generic's element (motivated by the
// extern phantom-type-param collection idiom, e.g. `Set[T]`/
// `JHttpStringCollection[T]`), but that also silently typed the loop element
// for genuinely non-iterable single-param generics like a Lyric-native
// `Option[T]`-shaped union, with no diagnostic — codegen's index-loop
// fallback (`.Count`/`get_Item`) then fails at runtime.  T0126 rejects a
// `for` over a single-type-param generic that is NOT `List`/an extern type.
// ─────────────────────────────────────────────────────────────────────────────
test "for over a non-iterable Lyric-native single-param generic emits T0126" {
  val src = "package P\nunion Box[T] {\n  case Full(value: T)\n  case Empty\n}\nfunc f(b: in Box[Int]): Unit {\n  for x in b {\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0126"), "for over Box[T] (non-iterable union): T0126")
}

// ─────────────────────────────────────────────────────────────────────────────
// `for` over an extern type of no type parameters or of two or more (#7809,
// D302).  The element type is what the backend bridge read out of the host
// type's metadata and passed in `externIterElems`.
// ─────────────────────────────────────────────────────────────────────────────
func parseCheckIter(src: in String, iter: in Map[String, ExternIterInfo]): CheckResult {
  val pr = parse(src)
  val noPkgs: List[ImportedPackage] = newList()
  val noResolver: List[ExternIterResolver] = newList()
  checkWithImportedPackagesExternIter(pr.file, noPkgs, false, iter, noResolver)
}

func iterInfoOf(clrName: in String, info: in ExternIterInfo): Map[String, ExternIterInfo] {
  val m: Map[String, ExternIterInfo] = newMap()
  m.add(clrName, info)
  m
}

val bagSrc: String = "extern type Bag = \"System.Collections.ArrayList\"\n"

test "for over an arity-0 extern typed by IEnumerable<string> binds a String (#7809)" {
  val iter = iterInfoOf("System.Collections.ArrayList", EIIElem(elem = EIEPrim(name = "String")))
  val ok = parseCheckIter(
    "package P\n" + bagSrc +
      "func f(b: in Bag): Int {\n  var n = 0\n  for s in b {\n    val t: String = s\n    n = n + 1\n  }\n  n\n}\n",
    iter
  )
  assertEqualInt(diagCount(ok), 0, "a String loop variable binds to a String")
  val bad = parseCheckIter(
    "package P\n" + bagSrc + "func f(b: in Bag): Int {\n  for s in b {\n    val n: Int = s\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(
    countDiagCode(bad, "T0060"),
    1,
    "an error on the loop variable in the body is reported, not suppressed"
  )
}

test "for over an arity-2 extern binds the element its host protocol yields (#7809)" {
  val iter = iterInfoOf("java.util.concurrent.ConcurrentHashMap$KeySetView`2", EIIElem(elem = EIEArg(index = 0)))
  val decl = "extern type Keys[K, V] = \"java.util.concurrent.ConcurrentHashMap$KeySetView\"\n"
  val ok = parseCheckIter(
    "package P\n" + decl +
      "func f(b: in Keys[String, Int]): Int {\n  for k in b {\n    val s: String = k\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(diagCount(ok), 0, "the first type argument is the element")
  val bad = parseCheckIter(
    "package P\n" + decl +
      "func f(b: in Keys[String, Int]): Int {\n  for k in b {\n    val n: Int = k\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(countDiagCode(bad, "T0060"), 1, "the element is String, not the second type argument")
}

test "for over an arity-2 extern whose elements are a host struct binds its extern type (#7809)" {
  val clr = "System.Collections.Concurrent.ConcurrentDictionary`2"
  val elem = EIEHost(
    hostName = "System.Collections.Generic.KeyValuePair",
    args = [EIEArg(index = 0), EIEArg(index = 1)]
  )
  val iter = iterInfoOf(clr, EIIElem(elem = elem))
  val decls = "extern type Dict[K, V] = \"" + clr +
    "\"\nextern type Pair[K, V] = \"System.Collections.Generic.KeyValuePair`2\"\n"
  val ok = parseCheckIter(
    "package P\n" + decls +
      "func f(d: in Dict[String, Int]): Int {\n  for kv in d {\n    val p: Pair[String, Int] = kv\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(diagCount(ok), 0, "the loop variable is Pair[String, Int]")
  val bad = parseCheckIter(
    "package P\n" + decls +
      "func f(d: in Dict[String, Int]): Int {\n  for kv in d {\n    val p: Pair[Int, Int] = kv\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(countDiagCode(bad, "T0060"), 1, "the loop variable is not Pair[Int, Int]")
}

test "for over an extern whose host element has no extern type in scope emits T0220 (#7809)" {
  val clr = "System.Collections.Concurrent.ConcurrentDictionary`2"
  val elem = EIEHost(
    hostName = "System.Collections.Generic.KeyValuePair",
    args = [EIEArg(index = 0), EIEArg(index = 1)]
  )
  val iter = iterInfoOf(clr, EIIElem(elem = elem))
  val cr = parseCheckIter(
    "package P\nextern type Dict[K, V] = \"" + clr +
      "\"\nfunc f(d: in Dict[String, Int]): Int {\n  for kv in d {\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(countDiagCode(cr, "T0220"), 1, "the host element type needs an extern type")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0220"), "System.Collections.Generic.KeyValuePair"),
    "T0220 names the host type"
  )
}

test "for over a non-generically enumerable extern binds the extern Object (#7809)" {
  val iter = iterInfoOf("System.Collections.ArrayList", EIIObject)
  val src = "package P\n" + bagSrc +
    "extern type Obj = \"System.Object\"\nfunc f(b: in Bag): Int {\n  for o in b {\n    val p: Obj = o\n  }\n  0\n}\n"
  assertEqualInt(diagCount(parseCheckIter(src, iter)), 0, "the elements are Obj")
  val noObj = parseCheckIter("package P\n" + bagSrc + "func f(b: in Bag): Int {\n  for o in b {\n  }\n  0\n}\n", iter)
  assertEqualInt(countDiagCode(noObj, "T0220"), 1, "no extern Object in scope is T0220, not an untyped variable")
}

test "for over an extern whose host type is not enumerable emits T0126 (#7809)" {
  val iter = iterInfoOf("System.Text.StringBuilder", EIINone)
  val cr = parseCheckIter(
    "package P\nextern type Sb = \"System.Text.StringBuilder\"\nfunc f(b: in Sb): Int {\n  for c in b {\n  }\n  0\n}\n",
    iter
  )
  assertEqualInt(countDiagCode(cr, "T0126"), 1, "StringBuilder is not iterable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0126"), "implements neither IEnumerable nor Iterable"),
    "the message says why"
  )
}

test "a checker-typed host loop checks cleanly (#7809)" {
  val iter = iterInfoOf("System.Collections.ArrayList", EIIObject)
  val hostSrc = "package P\n" + bagSrc +
    "extern type Obj = \"System.Object\"\nfunc f(b: in Bag): Int {\n  for o in b {\n  }\n  0\n}\n"
  val pr = parse(hostSrc)
  val noPkgs: List[ImportedPackage] = newList()
  val noResolver: List[ExternIterResolver] = newList()
  val cr = checkWithImportedPackagesExternIter(pr.file, noPkgs, false, iter, noResolver)
  assertEqualInt(diagCount(cr), 0, "clean (" + diagCodesOf(cr) + ")")
}

test "for over an extern the bridge has no answer for leaves the variable unchecked (#7809)" {
  val none: Map[String, ExternIterInfo] = newMap()
  val cr = parseCheckIter(
    "package P\n" + bagSrc + "func f(b: in Bag): Int {\n  for s in b {\n    val n: Int = s\n  }\n  0\n}\n",
    none
  )
  assertEqualInt(diagCount(cr), 0, "a check with no host references stays lenient")
}

test "for over a non-iterable Lyric-native single-param generic record emits T0126" {
  val src = "package P\nrecord Wrap[T] {\n  value: T\n}\nfunc f(w: in Wrap[Int]): Unit {\n  for x in w {\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0126"), "for over Wrap[T] (non-iterable record): T0126")
}

// D-progress-1006: a `String` is not iterable — its elements would have to be
// UTF-16 code units, and a surrogate half is not a `Char` — so `for c in s`
// is T0126 with a message naming the code-point and code-unit views (before,
// it type-checked as `TyError` and failed at runtime on both backends).
test "for over a String emits T0126 naming codePoints" {
  val src = "package P\nfunc f(s: in String): Unit {\n  for c in s {\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0126"), "for over String: T0126")
  assertTrue(Str.contains(diagMessageFor(cr, "T0126"), "codePoints"), "T0126 names Std.String.codePoints")
}

test "for over a String-yielding async generator does not emit T0126" {
  val src = "package P\nasync func words(): String {\n  yield \"a\"\n}\nfunc f(): Unit {\n  for w in words() {\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0126"), "generator call iterates its yields, not a String")
}

// #7781: only single-type-parameter Lyric-native generics were T0126; a
// record/union/enum of any other arity fell through to a silent `TyError`
// loop element, which then masked every diagnostic about the loop variable
// in the body.  Each non-iterable type is now exactly one T0126, whatever its
// arity, and a valid iteration still types its element.
test "for over a two-param user record is exactly one T0126 (#7781)" {
  val src = "package P\nrecord Pair[A, B] {\n  a: A\n  b: B\n}\nfunc f(p: in Pair[Int, String]): Unit {\n  for x in p {\n    val s: String = x\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0126"), 1, "a two-param record is not iterable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0126"), "Pair[Int, String]"),
    "T0126 names the iterated type: " + diagMessageFor(cr, "T0126")
  )
}

test "for over a three-param user record is exactly one T0126 (#7781)" {
  val src = "package P\nrecord Triple[A, B, C] {\n  a: A\n  b: B\n  c: C\n}\nfunc f(t: in Triple[Int, Int, Int]): Unit {\n  for x in t {\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0126"), 1, "a three-param record is not iterable")
}

test "for over a user MapValueCollection[K, V] record is exactly one T0126 (#7781)" {
  val src = "package P\nrecord MapValueCollection[K, V] {\n  v: V\n}\nfunc f(vs: in MapValueCollection[String, Int]): Unit {\n  for v in vs {\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0126"), 1, "a user MapValueCollection is not the stdlib one")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0126"), "only shares its name with the stdlib MapValueCollection"),
    "T0126 says the collection is not the stdlib one: " + diagMessageFor(cr, "T0126")
  )
}

test "for over a non-generic record is exactly one T0126 (#7781)" {
  val src = "package P\nrecord Point {\n  x: Int\n}\nfunc f(p: in Point): Unit {\n  for x in p {\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0126"), 1, "a non-generic record is not iterable")
}

test "for over a two-param union is exactly one T0126 (#7781)" {
  val src = "package P\nunion Either[L, R] {\n  case Left(l: L)\n  case Right(r: R)\n}\nfunc f(e: in Either[Int, String]): Unit {\n  for x in e {\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0126"), 1, "a two-param union is not iterable")
}

test "for over an enum is exactly one T0126 (#7781)" {
  val src = "package P\nenum Color {\n  case Red\n  case Green\n}\nfunc f(c: in Color): Unit {\n  for x in c {\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0126"), 1, "an enum is not iterable")
}

test "for over a distinct type is T0126 naming its value (#7781)" {
  val src = "package P\ntype Ids = slice[Int]\nfunc f(ids: in Ids): Unit {\n  for x in ids {\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0126"), 1, "a distinct type is not iterable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0126"), "`.value`"),
    "T0126 points at `.value`: " + diagMessageFor(cr, "T0126")
  )
}

test "for over an Int or a tuple is exactly one T0126 (#7781)" {
  val src = "package P\nfunc f(n: in Int, t: in (Int, Int)): Unit {\n  for x in n {\n  }\n  for y in t {\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0126"), 2, "an Int and a tuple are not iterable")
}

test "for over the stdlib Map is T0126 naming mapKeys (#7781)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(m: in Map[String, Int]): Unit {\n  for k in m {\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0126"), 1, "a bare Map has no iteration lowering")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0126"), "mapKeys"),
    "T0126 names mapKeys: " + diagMessageFor(cr, "T0126")
  )
}

test "a non-iterable for whose iterator already failed adds no T0126 (#7781)" {
  val src = "package P\nfunc f(): Unit {\n  for x in missing {\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "the unknown iterator is reported")
  assertEqualInt(countDiagCode(cr, "T0126"), 0, "an already-failed iterator is not also T0126")
}

test "a valid for still reports a mistyped use of its element (#7781)" {
  val src = "package P\nfunc f(xs: in slice[Int]): Unit {\n  for x in xs {\n    val s: String = x\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0126"), 0, "a slice is iterable")
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "the element is Int, so a String binding of it is rejected")
}

// #7771: whether a `for` iterates a generator call is decided by the
// signature the call binds to, not the callee's bare name + arity.  Every
// case below pairs a generator `each` with a non-generator reached under the
// same name and arity; the loop variable must take the type of whichever the
// call actually calls.  `diagCodesOf` names the codes in each failure message.
func diagCodesOfList(ds: in List[Diagnostic]): String {
  var acc = ""
  var i = 0
  while i < ds.count {
    acc = acc + ds[i].code + ": " + ds[i].message + "; "
    i = i + 1
  }
  acc
}

func diagCodesOf(cr: in CheckResult): String {
  diagCodesOfList(cr.diagnostics)
}

func genEachPackage(src: in String, name: in String): List[ImportedPackage] {
  val pkg = parse(src)
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = name,
      items = pkg.file.items,
      imports = collectImportNames(pkg.file.imports),
      wholeImports = collectWholeImportNames(pkg.file.imports)
    )
  )
  packages
}

test "for over a package-local non-generator sharing an imported generator's name and arity" {
  val gen = genEachPackage(
    "package Gen\npub async func each(xs: in slice[Int]): Int {\n  for x in xs {\n    yield x\n  }\n}\n",
    "Gen"
  )
  val src = "package App\nimport Gen\nfunc each(xs: in slice[Int]): slice[Int] { xs }\n" +
    "func f(xs: in slice[Int]): Int {\n  var s = 0\n  for v in each(xs) {\n    val y: Int = v\n    s = s + y\n  }\n  s\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, gen)
  assertEqualInt(errorCount(cr), 0, "local non-generator each: loop variable is Int; " + diagCodesOf(cr))
}

test "for over a qualified non-generator sharing a local generator's name and arity" {
  val lists = genEachPackage("package Lists\npub func each(xs: in slice[Int]): slice[Int] { xs }\n", "Lists")
  val src = "package App\nimport Lists\n" +
    "async func each(xs: in slice[Int]): Int {\n  for x in xs {\n    yield x\n  }\n}\n" +
    "func f(xs: in slice[Int]): Int {\n  var s = 0\n  for v in Lists.each(xs) {\n    s = s + v\n  }\n  for g in each(xs) {\n" +
    "    s = s + g\n  }\n  s\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, lists)
  assertEqualInt(errorCount(cr), 0, "Lists.each(xs) iterates its slice[Int]; " + diagCodesOf(cr))
}

test "for over a method named like a generator types the loop variable from the method" {
  val src = "package P\nasync func each(n: in Int): Int {\n  yield n\n}\n" +
    "interface Scaler {\n  func each(n: in Int): slice[Int]\n}\nrecord Scale { ks: slice[Int] }\n" +
    "impl Scaler for Scale {\n  func each(n: in Int): slice[Int] { self.ks }\n}\n" +
    "record Bag { items: slice[Int] }\nfunc Bag.each(self: in Bag, n: in Int): slice[Int] { self.items }\n" +
    "func f(sc: in Scale, b: in Bag): Int {\n  var s = 0\n  for v in sc.each(2) {\n    s = s + v\n  }\n" +
    "  for w in b.each(3) {\n    s = s + w\n  }\n  s\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "impl method / type-associated each iterate their slice[Int]; " + diagCodesOf(cr))
}

test "for over a local function value shadowing a generator types the loop variable from the value" {
  val src = "package P\nasync func each(n: in Int): Int {\n  yield n\n}\n" +
    "func f(xs: in slice[Int]): Int {\n  val each = { (n: Int) -> xs }\n" +
    "  var s = 0\n  for v in each(3) {\n    s = s + v\n  }\n  s\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "the shadowing lambda's slice[Int] is iterated; " + diagCodesOf(cr))
}

test "for over a type-associated generator types the loop variable as its element" {
  val src = "package P\nrecord Bag { n: Int }\nasync func Bag.values(self: in Bag): Int {\n  yield self.n\n}\n" +
    "func f(b: in Bag): Unit {\n  for v in b.values() {\n    val t: String = v\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0060"), "b.values() yields Int, so binding it as String is rejected; " + diagCodesOf(cr))
}

test "s.codeUnitAt types as Int and checks its argument" {
  val ok = "package P\nfunc f(s: in String): Int {\n  s.codeUnitAt(0) + 1\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0043"), "codeUnitAt(Int): Int")
  val bad = "package P\nfunc f(s: in String): Int {\n  s.codeUnitAt(\"0\")\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0043"), "codeUnitAt(String): T0043")
}

test "for over an extern single-param generic collection does not emit T0126" {
  val src = "package P\nextern type Set[T] = \"System.Collections.Generic.HashSet`1\"\nfunc f(xs: in Set[String]): Int {\n  var n = 0\n  for s in xs {\n    n = n + s.length\n  }\n  n\n}\n"
  assertTrue(
    not hasDiagCode(parseCheck(src), "T0126"),
    "for over extern Set[T]: no T0126 (phantom-type-param idiom, #6565)"
  )
}

// #6565's actual motivating shape imports the extern generic collection from
// a separate package rather than declaring it locally — pin down that
// `symTableIsExternTypeId`'s linear scan over `tbl.symbols` sees imported
// `DKExternType` symbols too, not just same-file ones.
test "for over a cross-package imported extern single-param generic collection does not emit T0126" {
  val pkgKernel = parse("package Web.Kernel\npub extern type JHttpStringCollection[T] = \"java.util.Collection\"\n")
  val imports: List[ImportedPackage] = newList()
  imports.add(
    ImportedPackage(
      name = "Web.Kernel",
      items = pkgKernel.file.items,
      imports = collectImportNames(pkgKernel.file.imports),
      wholeImports = collectWholeImportNames(pkgKernel.file.imports)
    )
  )
  val app = parse(
    "package App\nimport Web.Kernel\nfunc f(xs: in Web.Kernel.JHttpStringCollection[String]): Int {\n  var n = 0\n  for s in xs {\n    n = n + s.length\n  }\n  n\n}\n"
  )
  val cr = checkWithImportedPackages(app.file, imports)
  assertTrue(
    not hasDiagCode(cr, "T0126"),
    "for over cross-package imported extern JHttpStringCollection[T]: no T0126 (#6565)"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// docs/59 A3: generic record field access keeps the receiver's instantiation —
// `b.value` on `Box[Int]` is `Int`, mirroring the union path
// (`caseFieldTypesInstantiated`).  Before this the field type resolved under an
// empty generic context to a swallowed `TyError`, so anything flowed.
// ─────────────────────────────────────────────────────────────────────────────
test "generic record field instantiated" {
  val ok = "package P\nrecord Box[T] { value: T }\nfunc f(): Int {\n  val b = Box(value = 41)\n  b.value + 1\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "box-field: Box[Int].value flows into arithmetic cleanly")
  val bad = "package P\nrecord Box[T] { value: T }\nfunc g(): Int {\n  val b = Box(value = \"s\")\n  b.value\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "box-field: Box[String].value mismatches Int return (T0070)")
}

test "generic record field from annotated param" {
  val bad = "package P\nrecord Box[T] { value: T }\nfunc f(b: in Box[String]): Int {\n  b.value\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "box-param: Box[String].value mismatches Int return (T0070)")
  val badBind = "package P\nrecord Box[T] { value: T }\nfunc g(b: in Box[String]): Unit {\n  val n: Int = b.value\n}\n"
  assertTrue(hasDiagCode(parseCheck(badBind), "T0060"), "box-param: Int binding of a String field is T0060")
}

// A non-generic record's fields are unaffected, and a field declared as the
// record's own type parameter, read through an instance at the enclosing
// generic's type parameter, is that type parameter (#8018).
test "generic record field is the enclosing type parameter (#8018)" {
  val bad = "package P\nrecord Box[T] { value: T }\nfunc f[T](b: in Box[T]): Int {\n  val n: Int = b.value\n  n\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bad), "T0060"), 1, "a T field is not an Int")
  val ok = "package P\nrecord Box[T] { value: T }\nfunc f[T](b: in Box[T]): T {\n  val n: T = b.value\n  n\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "a T field is a T")
  val plain = "package P\nrecord Point { x: Int }\nfunc g(p: in Point): Int {\n  p.x + 1\n}\n"
  assertEqualInt(diagCount(parseCheck(plain)), 0, "plain record field access unchanged")
}

// ─────────────────────────────────────────────────────────────────────────────
// Const patterns (docs/46, D101).  checkConstRefPattern diagnostics; the
// positive runtime behaviour lives in const_pattern_self_test.l.  #3485.
// ─────────────────────────────────────────────────────────────────────────────
test "const pattern: undefined name rejected (T0072)" {
  val bad = "package P\nfunc f(x: in Int): Int {\n  match x {\n    case @NOPE -> 1\n    case _ -> 0\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0072"), "const pattern @NOPE (undefined): T0072")
}

test "const pattern: non-val name rejected (T0072)" {
  val bad = "package P\nfunc g(): Int { 1 }\nfunc f(x: in Int): Int {\n  match x {\n    case @g -> 1\n    case _ -> 0\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0072"), "const pattern @g (a func): T0072")
}

test "const pattern: non-literal val rejected (T0069)" {
  val bad = "package P\nfunc now(): Int { 1 }\nval DYN = now()\nfunc f(x: in Int): Int {\n  match x {\n    case @DYN -> 1\n    case _ -> 0\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0069"), "const pattern @DYN (dynamic init): T0069")
}

test "const pattern: type mismatch rejected (T0068)" {
  val bad = "package P\nval NAME = \"hi\"\nfunc f(x: in Int): Int {\n  match x {\n    case @NAME -> 1\n    case _ -> 0\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0068"), "const pattern @NAME (String const, Int scrutinee): T0068")
}

test "const pattern: matching type accepted (no diagnostics)" {
  val ok = "package P\nval WIRE = 2\nfunc f(x: in Int): Int {\n  match x {\n    case @WIRE -> 1\n    case _ -> 0\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "const pattern @WIRE (Int const, Int scrutinee): clean")
}

// #3488: Bool exhaustiveness must resolve const patterns, not just literals.
test "const pattern: Bool match over both consts is exhaustive (no T0016)" {
  val ok = "package P\nval ON = true\nval OFF = false\nfunc f(b: in Bool): Int {\n  match b {\n    case @ON -> 1\n    case @OFF -> 0\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0016"), "Bool match over @ON/@OFF: no false non-exhaustive")
}

test "const pattern: Bool match missing a const arm is non-exhaustive (T0016)" {
  val bad = "package P\nval ON = true\nfunc f(b: in Bool): Int {\n  match b {\n    case @ON -> 1\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0016"), "Bool match over only @ON: T0016 missing false")
}

// #3510: a type-annotated Bool const (`val ON: Bool = true`) must also be
// resolved by the Bool-exhaustiveness check.  The annotation lives in the
// val's declared type, not its initializer expression, so `constBoolOfExpr`
// still sees a bare `ELiteral(LBool(_))` — confirm no false T0016.
test "const pattern: annotated Bool consts are exhaustive (no T0016) (#3510)" {
  val ok = "package P\nval ON: Bool = true\nval OFF: Bool = false\nfunc f(b: in Bool): Int {\n  match b {\n    case @ON -> 1\n    case @OFF -> 0\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0016"), "annotated Bool consts @ON/@OFF: no false non-exhaustive")
}

// #3509: T0071 (generic-typed const pattern) is a defensive arm in
// checkConstRefPattern that is unreachable from well-formed source: a
// module-level `val`/`const` cannot carry a free type variable, so such a
// declaration fails earlier with T0010 (unknown type name) — and a generic
// container const is rejected as non-literal (T0069) before T0071 is ever
// reached.  There is therefore no positive parse-check that isolates T0071;
// the closest source form (`val EMPTY: Box[T] = Wrap(0)`) emits T0010 + T0069.
test "const pattern: generic container const rejected before T0071 (#3509)" {
  val bad = "package P\nunion Box[T] {\n  case Wrap(v: T)\n}\nval EMPTY: Box[T] = Wrap(0)\nfunc f(x: in Box[Int]): Int {\n  match x {\n    case @EMPTY -> 1\n    case _ -> 0\n  }\n}\n"
  val cr = parseCheck(bad)
  assertTrue(hasDiagCode(cr, "T0010"), "generic-typed const: T0010 unknown type 'T' fires first")
  assertTrue(hasDiagCode(cr, "T0069"), "generic container const is also rejected as non-literal (T0069)")
  // Pin the invariant directly: T0071 must NOT be reachable here, so a future
  // refactor that accidentally made it reachable would fail this test (#3517).
  assertTrue(not hasDiagCode(cr, "T0071"), "T0071 is not reached: T0010/T0069 fire first")
}

// ─────────────────────────────────────────────────────────────────────────────
// W0006 — extern-boundary leak lint (`checkExternBoundaryLeaks` /
// `checkExternLeakType`, #3943).  Previously untested (#3957).
// ─────────────────────────────────────────────────────────────────────────────
// Reuses `importedItemsOf` (defined above, §1484) to collect the imported
// package's items into a list suitable for `checkWithImports`, so every item
// registers with `isImported = true` — the precondition W0006 requires
// before it will fire on a leaked type.
test "extern boundary leak fires for imported nested extern type" {
  val importedItems = importedItemsOf(
    "package Kernel\npub extern type ArrayEnum = \"System.Text.Json.JsonElement+ArrayEnumerator\"\n"
  )
  val src = "package App\npub func f(x: in ArrayEnum): Unit {\n}\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(hasDiagCode(cr, "W0006"), "extern-leak: public fn exposing imported nested extern type triggers W0006")
}

// A kernel file that declares the nested extern type *locally* (not
// imported) is exempt — the FFI boundary is meant to live in that file.
test "extern boundary leak exempts kernel-local declaration" {
  val src = "package Kernel\nextern type ArrayEnum = \"System.Text.Json.JsonElement+ArrayEnumerator\"\npub func f(x: in ArrayEnum): Unit {\n}\n"
  assertTrue(
    not hasDiagCode(parseCheck(src), "W0006"),
    "extern-leak: kernel-local (non-imported) extern type is exempt"
  )
}

test "extern boundary leak does not fire for non-pub top-level function" {
  val importedItems = importedItemsOf(
    "package Kernel\npub extern type ArrayEnum = \"System.Text.Json.JsonElement+ArrayEnumerator\"\n"
  )
  val src = "package App\nfunc f(x: in ArrayEnum): Unit {\n}\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(not hasDiagCode(cr, "W0006"), "extern-leak: non-pub top-level function does not trigger W0006")
}

// #3961: the lint must also catch an `impl` block method, not just
// top-level `IFunc` items.  Unlike a top-level function, an impl-block
// method carries no `pub`/`internal` modifier at all (grammar:
// `ImplMember` is always a bare `FunctionDecl`), so every impl method is
// checked unconditionally.
test "extern boundary leak fires for impl block method" {
  val importedItems = importedItemsOf(
    "package Kernel\npub extern type ArrayEnum = \"System.Text.Json.JsonElement+ArrayEnumerator\"\n"
  )
  val src = "package App\npub interface Scanner {\n  func scan(x: in ArrayEnum): Unit\n}\nrecord S { }\nimpl Scanner for S {\n  func scan(x: in ArrayEnum): Unit {\n  }\n}\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(
    hasDiagCode(cr, "W0006"),
    "extern-leak: impl-block method exposing imported nested extern type triggers W0006"
  )
}

// #3964: a leak nested inside a generic type argument (e.g. `Box[ArrayEnum]`)
// must also be caught, not just a bare reference to the extern type.
test "extern boundary leak fires through generic type argument" {
  val importedItems = importedItemsOf(
    "package Kernel\npub extern type ArrayEnum = \"System.Text.Json.JsonElement+ArrayEnumerator\"\n"
  )
  val src = "package App\nunion Box[T] { case BoxOf(value: T) }\npub func f(x: in Box[ArrayEnum]): Unit {\n}\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(
    hasDiagCode(cr, "W0006"),
    "extern-leak: nested generic type argument exposing imported nested extern type triggers W0006"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// docs/59 A4: method-style calls on user types are arity/argument-checked.
// ─────────────────────────────────────────────────────────────────────────────
test "record body method call: valid call has no diagnostics" {
  val src = "package P\nrecord Counter {\n  n: Int\n  func bump(by: in Int): Int { self.n + by }\n}\nfunc consume(c: in Counter): Int { c.bump(2) }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "valid record method call: no diagnostics")
}

test "record body method call: wrong arg type is T0043" {
  val src = "package P\nrecord Counter {\n  n: Int\n  func bump(by: in Int): Int { self.n + by }\n}\nfunc consume(c: in Counter): Int { c.bump(\"x\") }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "method arg type mismatch: T0043")
}

test "impl method call: wrong arity is T0042" {
  val src = "package P\ninterface Greeter {\n  func greet(name: in String): String\n}\nrecord G {\n  z: Int\n}\nimpl Greeter for G {\n  func greet(name: in String): String { name }\n}\nfunc consume(g: in G): String { g.greet(\"a\", \"b\") }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0042"), "impl method wrong arity: T0042")
}

test "static-form call of a body method is argument-checked (#8104)" {
  val decl = "package P\nrecord Acc {\n  n: Int\n  func add(self: in Acc, k: in Int): Int { self.n + k }\n}\n"
  val missing = decl + "func f(a: in Acc): Int { Acc.add(a) }\n"
  assertTrue(
    hasDiagCode(parseCheck(missing), "T0042"),
    "static form missing k: T0042: " + diagCodesOf(parseCheck(missing))
  )
  val extra = decl + "func f(a: in Acc): Int { Acc.add(a, 1, 2) }\n"
  assertTrue(hasDiagCode(parseCheck(extra), "T0042"), "static form extra argument: T0042")
  val ok = decl + "func f(a: in Acc): Int { Acc.add(a, 1) }\n"
  assertEqualInt(
    diagCount(parseCheck(ok)),
    0,
    "static form with receiver and k is accepted: " + diagCodesOf(parseCheck(ok))
  )
}

test "method return type flows onward" {
  val src = "package P\nrecord Named {\n  tag: Int\n  func name(): String { \"n\" }\n}\nfunc wantInt(x: in Int): Int { x }\nfunc consume(n: in Named): Int { wantInt(n.name()) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "String method result into Int param: T0043 (return type known)")
}

test "generic record method call: owner generics substituted from receiver" {
  val src = "package P\nrecord Box[T] {\n  v: T\n  func get(): T { self.v }\n}\nfunc consume(b: in Box[Int]): String { b.get() }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0070"), "Box[Int].get(): Int returned where String declared: T0070")
}

test "interface method call: arg types checked" {
  val src = "package P\ninterface Speaker {\n  func speak(volume: in Int): String\n}\nfunc consume(s: in Speaker): String { s.speak(\"loud\") }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "interface method arg mismatch: T0043")
}

test "dot-named type-associated function callable method-style with typed return" {
  val src = "package P\nrecord Wrap {\n  v: Int\n}\nfunc Wrap.unwrap(w: in Wrap): Int { w.v }\nfunc consume(x: in Wrap): String { x.unwrap() }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0113"), "dot-named method-style call resolves: no T0113")
  assertTrue(hasDiagCode(cr, "T0070"), "dot-named call result Int where String declared: T0070")
}

// ─────────────────────────────────────────────────────────────────────────────
// docs/59 A5: unknown members on member-complete receivers are T0113.
// ─────────────────────────────────────────────────────────────────────────────
test "unknown member on known record is T0113" {
  val src = "package P\nrecord Point {\n  x: Int\n}\nfunc consume(p: in Point): Int { p.nope }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0113"), "unknown field on local record: T0113")
  assertTrue(diagMessageFor(cr, "T0113").contains("Point"), "T0113 names the receiver type")
}

// #7439: a distinct type is nominal (docs/01 §2.3).  `.value` reads the
// underlying value, typed as the underlying type; any other member read is
// T0113 pointing at `.value` (it used to type-check unchecked and miscompile).
test "field read through a distinct type over a record is T0113" {
  val src = "package P\nrecord Widget {\n  n: Int\n}\ntype Wid = Widget\nfunc get(w: in Wid): Int { w.n }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0113"), "w.n on a distinct type: T0113")
  assertTrue(diagMessageFor(cr, "T0113").contains(".value"), "T0113 points at .value")
}

test "value on a distinct type has the underlying type" {
  val ok = "package P\nrecord Widget {\n  n: Int\n}\ntype Wid = Widget\nfunc get(w: in Wid): Int { w.value.n }\n"
  assertEqualInt(countDiagCode(parseCheck(ok), "T0113"), 0, "w.value.n: no T0113")
  assertEqualInt(countDiagCode(parseCheck(ok), "T0070"), 0, "w.value.n: Int")
  val bad = "package P\ntype UserId = Long\nfunc f(u: in UserId): String {\n  val s: String = u.value\n  s\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0060"), "UserId.value is a Long, not a String: T0060")
}

test "unknown method call on known record is T0113" {
  val src = "package P\nrecord Point {\n  x: Int\n}\nfunc consume(p: in Point): Int { p.frobnicate(1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0113"), "unknown method on local record: T0113")
}

test "typo'd chained member path is T0113" {
  val src = "package P\nrecord Inner {\n  v: Int\n}\nrecord Outer {\n  inner: Inner\n}\nfunc consume(o: in Outer): Int { o.inner.typo }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0113"), "typo on chained member path: T0113")
}

test "toString on a record stays lenient" {
  val src = "package P\nrecord Point {\n  x: Int\n}\nfunc consume(p: in Point): String { p.toString() }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0113"), "toString is a universal codegen intrinsic: no T0113")
}

test "derive-synthesised method names stay lenient before the derive pass" {
  val src = "package P\n@derive(Equals)\nrecord Point {\n  x: Int\n}\nfunc consume(a: in Point, b: in Point): Bool { a.equals(b) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0113"), "equals resolves post-check via the derive pass: no T0113")
}

test "unknown member on a union receiver stays lenient" {
  val src = "package P\nunion U {\n  case A\n}\nfunc consume(u: in U): Int { u.whatever }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0113"), "unions are not member-complete: no T0113")
}

// #7575: an imported record's member surface is known too (its contract repr
// carries body methods since #6440), so an unknown field read on it is T0113
// instead of an unreported `TyError` that reached codegen as invalid IL.
test "unknown field on an imported record is T0113" {
  val importedItems = importedItemsOf("package Dep\npub record Widget {\n  w: Int\n}\n")
  val src = "package App\nimport Dep\nfunc consume(x: in Widget): Int { x.mystery }\n"
  val cr = checkWithImports(parse(src).file, importedItems)
  assertTrue(hasDiagCode(cr, "T0113"), "unknown field on imported record: T0113")
  assertTrue(diagMessageFor(cr, "T0113").contains("Widget"), "T0113 names the imported receiver type")
}

test "unknown method on an imported record is T0113" {
  val importedItems = importedItemsOf("package Dep\npub record Widget {\n  w: Int\n}\n")
  val src = "package App\nimport Dep\nfunc consume(x: in Widget): Int { x.mystery() }\n"
  assertTrue(
    hasDiagCode(checkWithImports(parse(src).file, importedItems), "T0113"),
    "unknown method on imported record: T0113"
  )
}

test "imported record members resolve without T0113" {
  val dep = "package Dep\npub record Widget {\n  w: Int\n  func twice(self: in Widget): Int { self.w * 2 }\n}\npub func Widget.half(x: in Widget): Int { x.w / 2 }\npub interface Sized {\n  func size(): Int\n}\nimpl Sized for Widget {\n  func size(): Int { 1 }\n}\n"
  val src = "package App\nimport Dep\nfunc consume(x: in Widget): Int { x.w + x.twice() + x.half() + x.size() }\n"
  val cr = checkWithImports(parse(src).file, importedItemsOf(dep))
  assertEqualInt(countDiagCode(cr, "T0113"), 0, "field, body method, dot-named function and impl method all resolve")
}

test "unknown method on an imported interface is T0113" {
  val importedItems = importedItemsOf("package Dep\npub interface Sized {\n  func size(): Int\n}\n")
  val src = "package App\nimport Dep\nfunc consume(x: in Sized): Int { x.width() }\n"
  assertTrue(
    hasDiagCode(checkWithImports(parse(src).file, importedItems), "T0113"),
    "unknown method on imported interface: T0113"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #5603: a concrete non-Unit function must have a value-producing body.
// ─────────────────────────────────────────────────────────────────────────────
test "non-Unit function with absent body is T0114" {
  val src = "package P\nfunc f(): Int\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0114"), "absent body on non-Unit func: T0114")
}

test "non-Unit function with empty block body is T0114" {
  val src = "package P\nfunc f(): Int {\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0114"), "empty block body on non-Unit func: T0114")
}

test "@axiom body-less function stays accepted" {
  val src = "package P\n@axiom\nfunc f(): Int\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0114"), "@axiom body-less: no T0114")
}

test "@externTarget body-less function stays accepted" {
  val src = "package P\n@externTarget(\"System.Math::Abs\")\nfunc abs(x: in Int): Int\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0114"), "@externTarget body-less: no T0114")
}

test "interface method signature stays accepted" {
  val src = "package P\ninterface I {\n  func m(): Int\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0114"), "interface method sig: no T0114")
}

test "Unit function with absent body stays accepted" {
  val src = "package P\nfunc f(): Unit\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0114"), "Unit body-less func: no T0114")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6361: a qualified call into a fully-known Lyric package (an import, not an
// extern type) whose trailing segment doesn't exist anywhere in that package
// must be a compile-time T0020, not a silently-swallowed `TyError` that lets
// codegen (or nothing at all) decide what the call means at runtime.  The call
// is written through a bare `import Std.Char`.
// ─────────────────────────────────────────────────────────────────────────────
test "unknown qualified name on a known package is T0020, not silently swallowed (#6361)" {
  val pkg = ImportedPackage(
    name = "Std.Char",
    items = importedItemsOf("package Std.Char\npub func isUpper(c: in Char): Bool { true }\n"),
    imports = newList(),
    wholeImports = newList()
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(pkg)
  val src = "package App\nimport Std.Char\nfunc consume(): Bool { Std.Char.isUpperCase('a') }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0020"), "typo'd qualified stdlib call ('isUpperCase' vs 'isUpper'): T0020")
  assertTrue(diagMessageFor(cr, "T0020").contains("Std.Char.isUpperCase"), "T0020 names the full qualified path")
}

// A call-callee chain may be ANY segment depth (e.g. `CloudAgents.SessionStore.getSessions`),
// not just one alias hop. `resolveExprPath`'s T0020 gate
// (`pi < path.segments.count - 1`) is written segment-count-agnostic, but
// the #6361 self-tests above only exercise a 2-segment package (`Std.Char`)
// — this closes the coverage gap for a 3-segment package name so a deeper
// qualified typo is confirmed to still raise T0020 naming the full chain.
test "unknown qualified name on a 3-segment package is T0020 (#6361 deep-chain coverage)" {
  val pkg = ImportedPackage(
    name = "CloudAgents.Kernel.SessionStore",
    items = importedItemsOf("package CloudAgents.Kernel.SessionStore\npub func getSessions(): Int { 1 }\n"),
    imports = newList(),
    wholeImports = newList()
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(pkg)
  val src = "package App\nimport CloudAgents.Kernel.SessionStore\nfunc consume(): Int { CloudAgents.Kernel.SessionStore.getSession() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0020"), "typo'd 3-segment qualified call ('getSession' vs 'getSessions'): T0020")
  assertTrue(
    diagMessageFor(cr, "T0020").contains("CloudAgents.Kernel.SessionStore.getSession"),
    "T0020 names the full 3-segment qualified path"
  )
}

test "correctly-spelled qualified name on a known package has no T0020 (#6361 regression guard)" {
  val pkg = ImportedPackage(
    name = "Std.Char",
    items = importedItemsOf("package Std.Char\npub func isUpper(c: in Char): Bool { true }\n"),
    imports = newList(),
    wholeImports = newList()
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(pkg)
  val src = "package App\nimport Std.Char\nfunc consume(): Bool { Std.Char.isUpper('a') }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(not hasDiagCode(cr, "T0020"), "correctly-spelled qualified call: no T0020")
}

// `Lib.Build` registered twice in one check, as a package reached both as a
// restored dependency and from source is.  Both registrations are the same
// declaration, so they intern to one SymbolId (docs/70 §4.2).
func twiceRegisteredLibBuild(): List[ImportedPackage] {
  val libSrc = "package Lib.Build\npub record Choice { value: String }\npub func label(c: in Choice): String { c.value }\n"
  val packages: List[ImportedPackage] = newList()
  var i = 0
  while i < 2 {
    val items: List[Item] = newList()
    pipeAddCrossPackageItems(parse(libSrc).file, items)
    packages.add(ImportedPackage(name = "Lib.Build", items = items, imports = newList(), wholeImports = newList()))
    i = i + 1
  }
  packages
}

test "an alias-qualified type and constructor name the same type when its package is registered twice" {
  // `import Lib.Build as B` alone leaves `Choice` invisible bare, so the type
  // `B.Choice` resolves by its owner. It took the oldest registration while
  // the constructor `B.Choice(...)` and `label`'s parameter took the newest.
  val typed = "package App\nimport Lib.Build as B\nfunc f(): String {\n  val c: B.Choice = B.Choice(value = \"a\")\n  B.label(c)\n}\n"
  val cr = checkWithImportedPackages(parse(typed).file, twiceRegisteredLibBuild())
  assertEqualInt(
    countDiagCode(cr, "T0060"),
    0,
    "the constructor's value fits the annotation: " + diagMessageFor(cr, "T0060")
  )
  assertEqualInt(
    countDiagCode(cr, "T0043"),
    0,
    "the annotated value fits the parameter: " + diagMessageFor(cr, "T0043")
  )
}

test "a type registered twice has one SymbolId, interned from its DefPath" {
  val src = "package App\nimport Lib.Build\nrecord Local { n: Int }\nfunc f(c: in Choice): String { label(c) }\n"
  val cr = checkWithImportedPackages(parse(src).file, twiceRegisteredLibBuild())
  val ids: List[Int] = newList()
  for sym in cr.symbols.symbols {
    if sym.name == "Choice" and sym.originPackage == "Lib.Build" {
      match symbolTypeIdOpt(sym) {
        case Some(id) -> ids.add(id.id)
        case None -> ()
      }
    }
  }
  assertEqualInt(ids.count, 2, "both registrations are in the table")
  assertEqualInt(ids[0], ids[1], "and share one id")
  match symTableDefPathKeyOf(cr.symbols, SymbolId(id = ids[0])) {
    case Some(key) -> assertEqual(key, "Lib.Build::Choice", "the id's DefPath")
    case None -> assertTrue(false, "the id has a DefPath")
  }
  match symTableTryFindInPackage(cr.symbols, "App", "Local") {
    case Some(local) -> match symbolTypeIdOpt(local) {
      case Some(lid) -> {
        assertTrue(lid.id != ids[0], "another type has another id")
        assertEqual(unwrapOr(symTableDefPathKeyOf(cr.symbols, lid), ""), "App::Local", "the user type's DefPath")
      }
      case None -> assertTrue(false, "Local is a type")
    }
    case None -> assertTrue(false, "Local is registered")
  }
}

test "same-named types of different packages have different ids" {
  val tbl = newSymbolTable()
  val a = symTableTypeSymbolId(tbl, "PkgA", "Foo")
  val b = symTableTypeSymbolId(tbl, "PkgB", "Foo")
  val a2 = symTableTypeSymbolId(tbl, "PkgA", "Foo")
  assertTrue(not symbolIdEq(a, b), "A::Foo and B::Foo are different types")
  assertTrue(symbolIdEq(a, a2), "A::Foo is one type")
  assertEqual(unwrapOr(symTableDefPathKeyOf(tbl, b), ""), "PkgB::Foo", "its key")
}

test "an extern type is identified by its host name" {
  val tbl = newSymbolTable()
  val a = symTableInternDefPath(tbl, externTypeDefPath("System.Collections.Generic.List`1"))
  val b = symTableInternDefPath(tbl, externTypeDefPath("System.Collections.Generic.List`1"))
  val c = symTableInternDefPath(tbl, typeDefPath("Std.CollectionsHost", "List"))
  assertTrue(symbolIdEq(a, b), "one host name is one id")
  assertTrue(not symbolIdEq(a, c), "a Lyric type of the same short name is another")
  assertEqual(unwrapOr(symTableDefPathKeyOf(tbl, a), ""), "extern::System.Collections.Generic.List`1", "its key")
  val f1 = symTableFreshSymbolId(tbl)
  val f2 = symTableFreshSymbolId(tbl)
  assertTrue(not symbolIdEq(f1, f2), "fresh ids are distinct")
  assertTrue(not isSome(symTableDefPathKeyOf(tbl, f1)), "and name no DefPath")
}

// A qualified call into an `extern package { ... }` block member, addressed
// through the ENCLOSING file's own package path (the real-world shape:
// `lyric-grpc`'s `grpc.l` calls `Grpc.Kernel.Net.netOpenChannel(...)`, a
// sibling in-project package's `_kernel/` file whose body-less signature
// lives inside such a block). `registerItem`'s `IExtern` arm never adds
// these to `symbols` — they're resolved by codegen, not the ordinary call
// path — so this exercises the same #6361 tightening from the other side:
// the checker must recognise the block member as legitimate (via
// `symTableHasExternBlockMember`), not just typos as illegitimate. Uses
// `Lyric.Pipeline.pipeAddCrossPackageItems` to build `items` exactly as the
// real MSIL/JVM bridges do, so an `extern package` block reaches the
// consumer's `registerItem` pass only if it survives that same filter.
test "qualified call into a cross-package extern-package-block member has no T0020 (#6361)" {
  // `other` guarantees `symTablePackageHasAnySymbol(tbl, "Lib.Kernel")` is
  // true via an ordinary registered symbol, so the assertion below actually
  // exercises `symTableHasExternBlockMember` for `doThing` rather than
  // vacuously passing because the package looked entirely unknown.
  val kernelSrc = "package Lib.Kernel\n" + "pub func other(): Int { 1 }\n" + "@axiom(\"test axiom\")\n" +
    "extern package Foo.Bar {\n" +
    "  pub func doThing(): Int\n" +
    "}\n"
  val kernelItems: List[Item] = newList()
  pipeAddCrossPackageItems(parse(kernelSrc).file, kernelItems)
  val pkg = ImportedPackage(name = "Lib.Kernel", items = kernelItems, imports = newList(), wholeImports = newList())
  val packages: List[ImportedPackage] = newList()
  packages.add(pkg)
  val src = "package App\nimport Lib.Kernel\nfunc consume(): Int { Lib.Kernel.doThing() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(
    not hasDiagCode(cr, "T0020"),
    "qualified call into a sibling package's extern-package-block member: no T0020"
  )
}

// #6378: a package whose file is NOTHING BUT one or more `extern package
// { ... }` blocks (no ordinary `pub func`/`pub val`/etc. at all — the real
// shape of `AwsXRay.Kernel.Net` in `lyric-aws-xray/src/_kernel/xray_kernel_jvm.l`)
// never adds anything to `tbl.symbols`, so `symTablePackageHasAnySymbol`
// alone can't distinguish "package known, name typo'd" from "package never
// resolved at all" — reopening #6361's exact silent-TyError gap for this one
// package shape. `symTablePackageHasAnyExternBlockMember` closes it. Unlike
// the `Lib.Kernel` case above, this kernel package has NO `other()` helper —
// the whole point is that `tbl.symbols` never gets an entry for it at all.
test "typo'd qualified call into an all-extern-package-block package is T0020 (#6378)" {
  val kernelSrc = "package Lib.OnlyExtern\n" + "@axiom(\"test axiom\")\n" + "extern package Foo.Bar {\n" +
    "  pub func doThing(): Int\n" +
    "}\n"
  val kernelItems: List[Item] = newList()
  pipeAddCrossPackageItems(parse(kernelSrc).file, kernelItems)
  val pkg = ImportedPackage(name = "Lib.OnlyExtern", items = kernelItems, imports = newList(), wholeImports = newList())
  val packages: List[ImportedPackage] = newList()
  packages.add(pkg)
  val src = "package App\nimport Lib.OnlyExtern\nfunc consume(): Int { Lib.OnlyExtern.doThingTypo() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(
    hasDiagCode(cr, "T0020"),
    "typo'd qualified call into an all-extern-package-block package: T0020, not silently swallowed"
  )
  assertTrue(diagMessageFor(cr, "T0020").contains("Lib.OnlyExtern.doThingTypo"), "T0020 names the full qualified path")
}

test "correctly-spelled qualified call into an all-extern-package-block package has no T0020 (#6378 regression guard)" {
  val kernelSrc = "package Lib.OnlyExtern\n" + "@axiom(\"test axiom\")\n" + "extern package Foo.Bar {\n" +
    "  pub func doThing(): Int\n" +
    "}\n"
  val kernelItems: List[Item] = newList()
  pipeAddCrossPackageItems(parse(kernelSrc).file, kernelItems)
  val pkg = ImportedPackage(name = "Lib.OnlyExtern", items = kernelItems, imports = newList(), wholeImports = newList())
  val packages: List[ImportedPackage] = newList()
  packages.add(pkg)
  val src = "package App\nimport Lib.OnlyExtern\nfunc consume(): Int { Lib.OnlyExtern.doThing() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(
    not hasDiagCode(cr, "T0020"),
    "correctly-spelled qualified call into an all-extern-package-block package: no T0020"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #6362: field-style access (`e.message`, no call parens) to a name that
// exists ONLY as a D037 dot-named (UFCS) function — never as a real record
// field or union field — silently typed as `TyError` with no diagnostic
// (the `sigs.containsKey(tname + "." + name)` leniency in
// `maybeUnknownMemberDiag` was written for the CALL arm's `resolveMethodCallPick`
// fallback, but `inferMember`'s field-access arm reused the same helper and
// inherited the same leniency for a receiver shape it was never meant to
// cover). Reached codegen as a `TyError`-typed member read and produced
// `InvalidProgramException` at runtime. The exact repro is the stdlib's own
// `IOError.message` (`lyric-stdlib/std/errors.l`), a cross-package union —
// `inferMember` now checks `sigs` for a dot-named match BEFORE falling back to
// `maybeUnknownMemberDiag`, so this fires regardless of whether the receiver
// type is locally declared or imported (dot-named signatures are known
// globally, unlike record-field enumeration, which `T0113`/`memberCompleteTypes`
// restricts to locally-declared types — see docs/59 A5).
// ─────────────────────────────────────────────────────────────────────────────
test "field-style access to a UFCS-only function on an imported union is T0116 (#6362)" {
  val imp = importedItemsOf(
    "package Std.Errors\npub union IOError {\n  case NotFound(path: String)\n}\npub func IOError.message(e: in IOError): String {\n  match e {\n    case NotFound(path) -> \"not found: \" + path\n  }\n}\n"
  )
  val src = "package App\nimport Std.Errors\nfunc consume(e: in IOError): String { e.message }\n"
  val cr = checkWithImports(parse(src).file, imp)
  assertTrue(hasDiagCode(cr, "T0116"), "field-style access to UFCS-only 'message' on IOError: T0116")
  assertTrue(diagMessageFor(cr, "T0116").contains("IOError"), "T0116 names the receiver type")
  assertTrue(diagMessageFor(cr, "T0116").contains("message"), "T0116 names the field")
}

test "call-style access to the same UFCS function still compiles cleanly (#6362 regression guard)" {
  val imp = importedItemsOf(
    "package Std.Errors\npub union IOError {\n  case NotFound(path: String)\n}\npub func IOError.message(e: in IOError): String {\n  match e {\n    case NotFound(path) -> \"not found: \" + path\n  }\n}\n"
  )
  val src = "package App\nimport Std.Errors\nfunc consume(e: in IOError): String { e.message() }\n"
  val cr = checkWithImports(parse(src).file, imp)
  assertTrue(not hasDiagCode(cr, "T0116"), "call-style e.message(): no T0116")
  assertTrue(not hasDiagCode(cr, "T0113"), "call-style e.message(): no T0113")
  assertEqualInt(diagCount(cr), 0, "call-style e.message(): no diagnostics at all")
}

test "field-style access to a real record field alongside an unrelated UFCS function stays clean (#6362 regression guard)" {
  val src = "package P\nrecord Point {\n  x: Int\n}\nfunc Point.length(p: in Point): Int { p.x }\nfunc consume(p: in Point): Int { p.x }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0116"), "real field 'x' access: no T0116 even though 'Point.length' exists")
  assertEqualInt(diagCount(cr), 0, "real field access: no diagnostics at all")
}

test "field-style access to a record field bound through a union case pattern stays clean (#6362 regression guard)" {
  val src = "package P\nrecord Point {\n  x: Int\n}\nunion Wrapper {\n  case Wrap(inner: Point)\n}\nfunc consume(w: in Wrapper): Int {\n  match w {\n    case Wrap(inner) -> inner.x\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0116"), "field access on a union-case-bound record: no T0116")
  assertEqualInt(diagCount(cr), 0, "field access on a union-case-bound record: no diagnostics at all")
}

// `lyric-stdlib/std/app.l`'s real shape: an opaque type whose accessor UFCS
// function shares its wrapped field's name and reads it field-style inside
// its own body. Opaque fields aren't enumerated by `fieldsOfRecord` (they're
// visible only within the declaring package, via the construction-only
// `ctorAllFields` path), so `inferMemberBase` always returns `TyError` for
// them — the #6362 fix's dot-named check must not treat that as proof the
// name is UFCS-only, or this exact stdlib pattern misfires T0116.
test "field-style access to an opaque type's own field, inside its same-named accessor, stays clean (#6362 regression guard)" {
  val src = "package P\nopaque type Config {\n  path: String\n}\nfunc Config.path(config: in Config): String {\n  config.path\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0116"), "opaque field read inside its own same-named accessor: no T0116")
  assertEqualInt(diagCount(cr), 0, "opaque field read inside its own same-named accessor: no diagnostics at all")
}

// #6382 (review follow-up on #6362): the same-package opaque exemption above
// must NOT extend to an IMPORTED opaque type's own accessor. Outside its
// declaring package, an opaque type's representation is never legitimately
// readable field-style at all (that's the whole point of `opaque` — see this
// repo's glossary), so `cfg.path` here can only mean the UFCS function
// `Config.path`, exactly like the union case above. Confirmed end-to-end
// against the real `Std.App.Config` shape before this fix: compiled cleanly
// and crashed at runtime with `InvalidProgramException`, the exact bug class
// #6362 exists to close.
test "field-style access to an imported opaque type's accessor is T0116, not exempted like the local case (#6382)" {
  val imp = importedItemsOf(
    "package Lib\npub opaque type Config {\n  path: String\n}\npub func Config.path(config: in Config): String {\n  return config.path\n}\n"
  )
  val src = "package App\nimport Lib\nfunc consume(cfg: in Config): String { cfg.path }\n"
  val cr = checkWithImports(parse(src).file, imp)
  assertTrue(hasDiagCode(cr, "T0116"), "field-style access to an imported opaque type's UFCS-only accessor: T0116")
  assertTrue(diagMessageFor(cr, "T0116").contains("Config"), "T0116 names the receiver type")
  assertTrue(diagMessageFor(cr, "T0116").contains("path"), "T0116 names the field")
}

test "call-style access to the same imported opaque accessor still compiles cleanly (#6382 regression guard)" {
  val imp = importedItemsOf(
    "package Lib\npub opaque type Config {\n  path: String\n}\npub func Config.path(config: in Config): String {\n  return config.path\n}\n"
  )
  val src = "package App\nimport Lib\nfunc consume(cfg: in Config): String { cfg.path() }\n"
  val cr = checkWithImports(parse(src).file, imp)
  assertTrue(not hasDiagCode(cr, "T0116"), "call-style cfg.path(): no T0116")
  assertEqualInt(diagCount(cr), 0, "call-style cfg.path(): no diagnostics at all")
}

// #6383 (second review follow-up on #6362): the local-opaque exemption must
// be scoped to the field's OWN name, not "any name on a local opaque type."
// `isOpaqueOwnFieldName` checks the accessed name against `ctorAllFields`
// (the same, only-visible-in-declaring-package field list) rather than
// exempting every field-style read on a local opaque receiver — an
// unrelated dot-named function sharing the type stays subject to T0116
// exactly like it would on a record or union.
test "field-style access to an unrelated UFCS function on a local opaque type is T0116, not exempted (#6383)" {
  val src = "package P\nopaque type Config {\n  path: String\n}\nfunc Config.summary(c: in Config): String {\n  return \"config\"\n}\nfunc consume(c: in Config): String {\n  c.summary\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0116"), "field-style access to an unrelated UFCS function on a local opaque type: T0116")
  assertTrue(diagMessageFor(cr, "T0116").contains("Config"), "T0116 names the receiver type")
  assertTrue(diagMessageFor(cr, "T0116").contains("summary"), "T0116 names the field")
}

test "call-style access to the same unrelated local-opaque UFCS function still compiles cleanly (#6383 regression guard)" {
  val src = "package P\nopaque type Config {\n  path: String\n}\nfunc Config.summary(c: in Config): String {\n  return \"config\"\n}\nfunc consume(c: in Config): String {\n  c.summary()\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0116"), "call-style c.summary(): no T0116")
  assertEqualInt(diagCount(cr), 0, "call-style c.summary(): no diagnostics at all")
}

// #6467: T0064/T0065 (early `return` inside a function body) now render the
// alias the user wrote too, matching T0070/T0114 — `checkStatement` receives
// `returnTyExpr: Option[TypeExpr]` threaded alongside `returnTy`, seeded from
// `fn.ret` at `checkFunctionBody`'s `newScopeForFunction` call. The early
// return sits inside an `if` block so the assertion also proves the thread
// survives a nested `checkBlock` recursion, not just the function's own
// top-level block.
test "T0065 early-return mismatch names the alias the user wrote (#6467)" {
  val src = "package P\nalias Meters = Long\nfunc f(b: in Bool): Meters {\n  if b {\n    return \"oops\"\n  }\n  return 0i64\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0065")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "T0065 message names the alias: " + m)
}

// No-alias control: a plain `Long`-returning function's early-return
// mismatch renders unchanged (bare type name, no "aka").
test "T0065 early-return mismatch with no alias renders unchanged (#6467)" {
  val src = "package P\nfunc f(b: in Bool): Long {\n  if b {\n    return \"oops\"\n  }\n  return 0i64\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0065")
  assertTrue(Str.contains(m, "Long") and not Str.contains(m, "aka"), "T0065 message has no alias: " + m)
}

// T0064 (return-without-value mismatch) shares the same `returnTyExpr`
// thread as T0065 — cover it too so both SReturn arms are pinned.
test "T0064 return-without-value mismatch names the alias the user wrote (#6467)" {
  val src = "package P\nalias Meters = Long\nfunc f(): Meters {\n  return\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0064")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "T0064 message names the alias: " + m)
}

// #6467 family 2: call-argument-vs-declared-parameter mismatches (T0043) also
// render the alias — `ResolvedParam` gains a `tyExpr: Option[TypeExpr] = None`
// field (defaulted, so the three construction sites that don't have a source
// `TypeExpr` in hand are untouched), populated at `resolveFunctionSig` /
// `resolveMethodSigParts` from the same alias-resolved `p.ty` that seeds
// `Scope.returnTyExpr`.  `substituteMethodSig` threads it through unchanged.
test "T0043 call-argument mismatch names the alias the user wrote (#6467)" {
  val src = "package P\nalias Meters = Long\nfunc takesMeters(m: in Meters): Unit {\n}\nfunc f(): Unit {\n  takesMeters(\"oops\")\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0043")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "T0043 message names the alias: " + m)
}

test "T0043 call-argument mismatch with no alias renders unchanged (#6467)" {
  val src = "package P\nfunc takesLong(m: in Long): Unit {\n}\nfunc f(): Unit {\n  takesLong(\"oops\")\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0043")
  assertTrue(Str.contains(m, "Long") and not Str.contains(m, "aka"), "T0043 message has no alias: " + m)
}

// #6467 family 2: impl-vs-interface signature mismatches (T0106/T0107) don't
// need any `ResolvedParam`/`ResolvedSignature` plumbing at all —
// `checkImplConformance` already compares the raw `sig.params[pi].ty` /
// `fn.params[pi].ty` (and `sig.ret` / `fn.ret`) `TypeExpr`s directly, so this
// is a `renderTypeExpr`/`renderOptTypeExpr` call-site swap only.
test "T0106 impl param type mismatch names the interface's alias (#6467)" {
  val src = "package P\nalias Meters = Long\ninterface Sizer {\n  func size(m: in Meters): Int\n}\nrecord Box {\n  n: Int\n}\nimpl Sizer for Box {\n  func size(m: in String): Int {\n    0\n  }\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0106")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "T0106 message names the interface's alias: " + m)
}

test "T0107 impl return type mismatch names the interface's alias (#6467)" {
  val src = "package P\nalias Meters = Long\ninterface Namer {\n  func name(): Meters\n}\nrecord Box {\n  n: Int\n}\nimpl Namer for Box {\n  func name(): String {\n    \"x\"\n  }\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0107")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "T0107 message names the interface's alias: " + m)
}

// ─────────────────────────────────────────────────────────────────────────────
// #6481: protected-type entry/func bodies are now type-checked (D-progress-772).
// `checkProtectedDeclTypes` only ever resolved an entry/func member's
// param/return TYPE REFERENCES — the body itself silently compiled unchecked
// until now.  Covers the exact #6476 repro shape (a well-typed-looking `?`
// unwrap whose trailing value doesn't match the declared `Result` return),
// the alias-aware T0070 rendering (mirrors the #6467 family above, now also
// reachable from a protected-type member), an unknown bare name inside an
// entry body, a well-typed control (a bare-name write to a `var` field must
// stay clean), an immutable `let` field write (reuses the ordinary
// `LocalBinding.isMutable` -> T0087 path, no new mode-checker rule), a
// wrong-type call argument inside an entry body, and the `PMFunc` (protected
// `func` member) analog — the same gap existed there and is fixed the same
// way.
test "protected entry body: #6476 repro shape rejected with T0070" {
  val src = "package P\nunion Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "protected type Bag {\n  var count: Int = 0\n  entry f(r: in Result[Int, String]): Result[Int, String] {\n    val v = r?\n    v\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0070"),
    "entry body: #6476 repro shape (Int trailing value vs Result[Int,String] return) rejected with T0070"
  )
}

test "protected entry body: T0070 names the alias the user wrote (#6481, mirrors #6467)" {
  val src = "package P\nalias Meters = Long\nprotected type Bag {\n  var count: Int = 0\n  entry f(): Meters {\n    \"oops\"\n  }\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0070")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "entry body T0070 message names the alias: " + m)
}

test "protected entry body: unknown name rejected with T0020" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  entry f(): Unit {\n    count = unknownName\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "entry body: unknown bare name rejected with T0020")
}

test "protected entry body: well-typed write to a var field stays clean (control)" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  entry inc(): Unit {\n    count = count + 1\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "entry body: well-typed var-field write has no diagnostics")
}

test "protected entry body: write to an immutable let field rejected with T0087" {
  val src = "package P\nprotected type Bag {\n  let capacity: Int = 10\n  entry f(): Unit {\n    capacity = 5\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0087"), "entry body: bare-name write to a `let` field rejected with T0087")
}

test "protected entry body: wrong-type call argument rejected with T0043" {
  val src = "package P\nfunc takesInt(n: in Int): Unit {\n}\nprotected type Bag {\n  var count: Int = 0\n  entry f(): Unit {\n    takesInt(\"oops\")\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0043"), "entry body: wrong-type call argument rejected with T0043")
}

test "protected func member body: ill-typed trailing expression rejected with T0070" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  func bad(): Int {\n    val v: String = \"x\"\n    v\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "func member body: ill-typed trailing expr rejected with T0070")
}

// #6485: the `self.`-spelling twin of the #6481 matrix above.  `self` is a
// keyword — every occurrence parses to the dedicated `ESelf` AST node, never
// `EPath(["self"])` — so it never went through the `extraLocals`/
// `scopeTryFind` machinery #6481 seeded for the bare-name spelling: `self.x`
// typed as the placeholder `TySelf`, which `inferMemberBase` cannot resolve
// to a field, and silently degraded to `TyError` with no diagnostic at all
// (the exact bug in #6485 — `entry f(): Unit { self.count = "oops" }`
// compiled clean). `checkFunctionBody`'s new `selfFields` map (built from the
// SAME `extraLocals` list #6481 already threads in) closes this for reads,
// writes, and unknown names.
//
// Mutability enforcement for the `self.`-prefixed write spelling is
// deliberately NOT duplicated here: it is already the mode checker's job
// (V0015, `checkFieldWriteTarget`'s `ESelf` arm, shipped for protected types
// by #6203 — see `modechecker_self_test.l`'s "protected-type entry
// self-field write to a non-var field is V0015 (#6203)"). The type checker's
// T0087 assignment-target-mutability check only ever matches a bare-name
// `EPath` target (see `checkFunctionBody`'s header comment and the T0087
// call sites in `typechecker_exprs.l`/`typechecker_stmts.l`) — it was never
// extended to `EMember` targets, on purpose, so a `self.<letField> = v`
// write is rejected by exactly one pass (the control test below proves the
// type checker stays silent on it, so the two passes never double-report).
test "protected entry body: self.count write-type mismatch rejected (#6485)" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  entry f(): Unit {\n    self.count = \"oops\"\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0063"), "entry body: self.count = \"oops\" write-type mismatch rejected with T0063")
}

test "protected entry body: unknown self field rejected with T0020 (#6485)" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  entry f(): Int {\n    self.nope\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "entry body: self.nope (unknown field) rejected with T0020")
}

test "protected entry body: well-typed self.count write and read stay clean (#6485 control)" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  entry inc(): Unit {\n    self.count = self.count + 1\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "entry body: well-typed self.count write+read has no diagnostics")
}

test "protected entry body: self.<letField> write is not double-reported by the type checker (#6485)" {
  // V0015 (mode checker) already rejects this write; the type checker must
  // stay silent so the two passes report it exactly once between them.
  val src = "package P\nprotected type Bag {\n  let capacity: Int = 10\n  entry f(): Unit {\n    self.capacity = 5\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(
    diagCount(cr),
    0,
    "entry body: self.<letField> write has no type-checker diagnostics (V0015 owns mutability)"
  )
}

// #6486 review: the read-case unknown-field test above (#6485) has no
// WRITE-side twin — `self.nope = 5` reaches the exact same `EMember(ESelf,
// name)` branch via `SAssign`'s target-type inference (`checkStatement`
// infers `target` with the general `inferExpr`, so there is only one
// resolution path for both reads and writes), so this closes the matrix
// without any production-code change.
test "protected entry body: self.nope write (unknown field) rejected with T0020 (#6486 review)" {
  val src = "package P\nprotected type Bag {\n  var count: Int = 0\n  entry f(): Unit {\n    self.nope = 5\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "entry body: self.nope = 5 (unknown field write) rejected with T0020")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6487: `RMFunc` (record-body method) and `IMplFunc` (impl-block method)
// bodies are now type-checked (D-progress-774) — the larger sibling of
// #6481/#6485's protected-member body-checking above. Neither member kind
// was ever routed through `checkFunctionBody` at all (not even ordinary
// arg/return-type checks), so `func doubled(self: in Thing): Int { "oops" }`
// and `impl Scorer for Thing { func score(self: in Self): Int { "oops" } }`
// both compiled with zero diagnostics — the exact issue repro. `self.field`
// resolves via the SAME `sc.selfFields`/`sc.selfChecked` machinery #6485
// built, seeded from the record's own fields (record methods) or the impl
// target's fields substituted through the impl's own generics (impl
// methods, `implTargetFieldLocals`) — but WITHOUT the bare-name spelling
// protected members get (`self.field` is the only spelling either member
// kind supports; codegen never desugars a bare identifier for `RMFunc`/
// `IMplFunc`, only for protected `entry`/`func`).
test "record body method: String body for Int method rejected with T0070 (#6487 repro)" {
  val src = "package P\nrecord Thing {\n  n: Int\n  func doubled(self: in Thing): Int {\n    \"oops-record-method\"\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0070"),
    "record method body: String trailing expr vs declared Int return rejected with T0070"
  )
}

test "impl method: String body for Int method rejected with T0070 (#6487 repro)" {
  val src = "package P\ninterface Scorer {\n  func score(self: in Self): Int\n}\nrecord Thing {\n  n: Int\n}\nimpl Scorer for Thing {\n  func score(self: in Self): Int {\n    \"oops-impl-method\"\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    hasDiagCode(cr, "T0070"),
    "impl method body: String trailing expr vs declared Int return rejected with T0070"
  )
}

test "record body method: unknown name in body rejected with T0020 (#6487)" {
  val src = "package P\nrecord Thing {\n  n: Int\n  func bad(): Int {\n    unknownName\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "record method body: unresolved bare name rejected with T0020")
}

test "impl method: unknown name in body rejected with T0020 (#6487)" {
  val src = "package P\ninterface Scorer {\n  func score(): Int\n}\nrecord Thing {\n  n: Int\n}\nimpl Scorer for Thing {\n  func score(): Int {\n    unknownName\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "impl method body: unresolved bare name rejected with T0020")
}

test "record body method: self.field read+write well-typed stays clean (#6487 control)" {
  val src = "package P\nref record Box {\n  var n: Int\n  func setN(v: in Int): Unit {\n    self.n = v\n  }\n  func getN(): Int {\n    self.n\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(
    diagCount(cr),
    0,
    "record method body: well-typed self.n write+read has no diagnostics: " + diagCodesOf(cr)
  )
}

test "record body method: self.field write-type mismatch rejected with T0063 (#6487)" {
  val src = "package P\nrecord Box {\n  n: Int\n  func bad(): Unit {\n    self.n = \"oops\"\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0063"), "record method body: self.n = \"oops\" write-type mismatch rejected with T0063")
}

test "record body method: unknown self field rejected with T0020 (#6487)" {
  val src = "package P\nrecord Box {\n  n: Int\n  func bad(): Int {\n    self.nope\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "record method body: self.nope (unknown field) rejected with T0020")
}

test "impl method: self.field read well-typed stays clean (#6487 control)" {
  val src = "package P\ninterface Scorer {\n  func score(): Int\n}\nrecord Thing {\n  n: Int\n}\nimpl Scorer for Thing {\n  func score(): Int {\n    self.n\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "impl method body: well-typed self.n read has no diagnostics")
}

test "impl method: self.field write-type mismatch rejected with T0063 (#6487)" {
  val src = "package P\ninterface Setter {\n  func setN(v: in Int): Unit\n}\nrecord Thing {\n  n: Int\n}\nimpl Setter for Thing {\n  func setN(v: in Int): Unit {\n    self.n = \"oops\"\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0063"), "impl method body: self.n = \"oops\" write-type mismatch rejected with T0063")
}

test "impl method: unknown self field rejected with T0020 (#6487)" {
  val src = "package P\ninterface Scorer {\n  func score(): Int\n}\nrecord Thing {\n  n: Int\n}\nimpl Scorer for Thing {\n  func score(): Int {\n    self.nope\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "impl method body: self.nope (unknown field) rejected with T0020")
}

test "generic record method body: self.field types as the owner's own type param, no diagnostics (#6487)" {
  val src = "package P\nrecord Box[T] {\n  v: T\n  func get(): T {\n    self.v\n  }\n}\nfunc consume(b: in Box[Int]): Int {\n  b.get()\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "generic record method body: well-typed self.v: T has no diagnostics")
}

// Deliberately NOT a "self.v (T) vs a concrete declared return is T0070"
// case: `typeEquiv` (typechecker_types.l) treats an unconstrained `TyParam`
// as universally equivalent to anything on either side (the same wildcard
// leniency `TyError` gets), a pre-existing rule that predates #6487 and
// applies to every generic-bodied function, not just record/impl methods —
// so `self.v: T` never conflicts with a concrete declared return inside the
// owning generic method itself (the CALL SITE is where a closed `Box[Int]`
// substitutes `T` and a real mismatch becomes T0070, already covered by the
// docs/59 A4 test above, "generic record method call: owner generics
// substituted from receiver"). This test instead proves the generic-owner
// case doesn't accidentally widen `selfFields` lookup into leniency too — an
// unknown field on a generic record's own method body still rejects.
test "generic record method body: unknown self field still rejected with T0020 (#6487)" {
  val src = "package P\nrecord Box[T] {\n  v: T\n  func bad(): T {\n    self.nope\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "generic record method body: self.nope (unknown field) rejected with T0020")
}

test "record body method: T0070 names the alias the user wrote (#6487, mirrors #6481/#6467)" {
  val src = "package P\nalias Meters = Long\nrecord Box {\n  n: Int\n  func bad(): Meters {\n    \"oops\"\n  }\n}\n"
  val cr = parseCheck(src)
  val m = diagMessageFor(cr, "T0070")
  assertTrue(Str.contains(m, "Meters (aka Long)"), "record method body T0070 message names the alias: " + m)
}

// #6483: protected-type `entry`/`func` members register into the method-sig
// space, so a sibling member called by bare name (or through `self.`) from
// another member body resolves — and a genuinely-unknown bare name in the
// same position still gets its T0020.
test "protected member: bare sibling entry/func calls resolve (#6483)" {
  val src = "package P\nprotected type Counter {\n  var total: Int = 0\n  entry add(n: in Int): Unit {\n    total = total + n\n  }\n  func doubled(): Int {\n    total * 2\n  }\n  entry bumpAndDouble(n: in Int): Int {\n    add(n)\n    doubled()\n  }\n  entry viaSelf(n: in Int): Int {\n    self.add(n)\n    self.doubled()\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0020"), "protected member body: bare + self. sibling calls resolve (no T0020)")
}

test "protected member: unknown bare call still rejected with T0020 (#6483)" {
  val src = "package P\nprotected type Counter {\n  var total: Int = 0\n  entry bump(): Unit {\n    nosuch()\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "unknown bare call inside a protected member body: T0020 still fires")
}

// #6488 review: a cross-compile-unit `impl` whose target record arrives as
// an IMPORTED item (the restored-package preamble shape — a consumer package
// writing `impl Iface for RestoredRecord`) must resolve `self.field` through
// `implTargetFieldLocals`/`findRecordDeclByTypeId` exactly like a same-file
// impl, and still reject an unknown field.
test "impl over an imported record: self.field resolves (#6488)" {
  val libPr = parse("package Lib\npub record Counter {\n  n: Int\n}\npub interface Scorer {\n  func score(): Int\n}\n")
  val pr = parse("package App\nimpl Scorer for Counter {\n  func score(): Int {\n    self.n\n  }\n}\n")
  val cr = checkWithImports(pr.file, libPr.file.items)
  assertTrue(not hasDiagCode(cr, "T0020"), "imported-record impl body: self.n resolves (no T0020)")
  assertTrue(not hasDiagCode(cr, "T0070"), "imported-record impl body: Int field matches Int return (no T0070)")
}

test "impl over an imported record: unknown self field still rejected (#6488)" {
  val libPr = parse("package Lib\npub record Counter {\n  n: Int\n}\npub interface Scorer {\n  func score(): Int\n}\n")
  val pr = parse("package App\nimpl Scorer for Counter {\n  func score(): Int {\n    self.nope\n  }\n}\n")
  val cr = checkWithImports(pr.file, libPr.file.items)
  assertTrue(hasDiagCode(cr, "T0020"), "imported-record impl body: self.nope rejected with T0020")
}

// #6488 review: checker-level pins for the ECall bare-sibling fallback
// (#1722/#6435): a bare call to a sibling method of the enclosing type
// resolves through the implicit `self`, while a genuinely-unknown bare
// name in the same position still gets its T0020.
test "record method: bare sibling-method call resolves through implicit self (#6488)" {
  val src = "package P\nrecord Counter {\n  n: Int\n  func base(): Int {\n    self.n\n  }\n  func viaBare(): Int {\n    base()\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0020"), "bare sibling-method call inside a record method body: no T0020")
}

test "record method: unknown bare call still rejected with T0020 (#6488)" {
  val src = "package P\nrecord Counter {\n  n: Int\n  func viaBare(): Int {\n    nosuch()\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0020"), "unknown bare call inside a record method body: T0020 still fires")
}

// #6488 review: inside a checked member body a whole-`self` read has the
// concrete receiver type — a record method passing `self` to a sibling UFCS
// function (the lyric-cache `evictKey(self, key)` shape) must not T0043.
test "record method: self as call argument matches the concrete receiver type (#6488)" {
  val src = "package P\nrecord Store {\n  n: Int\n  func poke(): Int {\n    sibling(self)\n  }\n}\nfunc sibling(s: in Store): Int {\n  s.n\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0043"), "self as call argument: no T0043 against the concrete parameter type")
}

test "impl method: self as call argument matches the concrete receiver type (#6488)" {
  val src = "package P\ninterface Poker {\n  func poke(): Int\n}\nrecord Store {\n  n: Int\n}\nimpl Poker for Store {\n  func poke(): Int {\n    sibling(self)\n  }\n}\nfunc sibling(s: in Store): Int {\n  s.n\n}\n"
  val cr = parseCheck(src)
  assertTrue(
    not hasDiagCode(cr, "T0043"),
    "impl-body self as call argument: no T0043 against the concrete parameter type"
  )
}

// #6488 review: forwarding an `out` param through a call that assigns it
// (`writeVia(dst: out Int) { writeRaw(dst) }`) must not T0086 — the
// syntax-only collector credits bare-variable call arguments (deliberate
// false-negative trade-off, same as the ELambda carve-out).
test "out param forwarded through a call: no T0086 (#6488)" {
  val src = "package P\nfunc writeRaw(dst: out Int): Unit { dst = 7 }\nfunc writeVia(dst: out Int): Unit { writeRaw(dst) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "out param forwarded via call argument: no T0086")
}

test "impl method out param forwarded via bare sibling call: no T0086 (#6488)" {
  val src = "package P\ninterface W {\n  func writeRaw(dst: out Int): Unit\n  func writeVia(dst: out Int): Unit\n}\nrecord S {\n  v: Int\n}\nimpl W for S {\n  func writeRaw(dst: out Int): Unit {\n    dst = self.v\n  }\n  func writeVia(dst: out Int): Unit {\n    writeRaw(dst)\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0086"), "impl-body out param forwarded via bare sibling call: no T0086")
}

test "out param never mentioned still fires T0086 after the call-argument credit (#6488)" {
  val src = "package P\nfunc helper(v: in Int): Unit { val _ = v }\nfunc f(x: out Int): Unit { helper(1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0086"), "out param never mentioned anywhere: T0086 still fires")
}

// #4775: `null` has no meaning as a pattern (the language has no null
// literal or null pattern, D107) — the lexer treats it as an ordinary
// identifier, so `case null -> ...` silently parsed as a catch-all binding
// named `null` and matched every value, null or not.  Reject it with a hard
// diagnostic instead.
test "case null: T0073 fires, null pattern rejected (#4775)" {
  val src = "package P\nfunc f(x: in Int): Int {\n  match x {\n    case null -> 1\n    case _ -> 2\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0073"), "case null: T0073 fires")
}

test "case null as a non-first arm still fires T0073 (#4775)" {
  val src = "package P\nfunc f(x: in Int): Int {\n  match x {\n    case 0 -> 1\n    case null -> 2\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0073"), "non-first-arm case null: T0073 still fires")
}

test "nested case null (inside a constructor pattern) still fires T0073 (#4775)" {
  val src = "package P\nimport Std.Core\nfunc f(x: in Option[Int]): Int {\n  match x {\n    case Some(null) -> 1\n    case None -> 2\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0073"), "nested case Some(null): T0073 fires")
}

test "an ordinary identifier binding pattern does not fire T0073 (#4775)" {
  val src = "package P\nfunc f(x: in Int): Int {\n  match x {\n    case n -> n\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0073"), "ordinary binding pattern: no T0073")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6287 Phase B: bare-name cross-package ambiguity (T0123) and
// reject-unimported-resolution.
// ─────────────────────────────────────────────────────────────────────────────
// A bare (unqualified) `pub val` name declared by TWO imported packages is
// genuinely ambiguous — before this fix `symTableTryFindOne` silently picked
// whichever was registered last, with no diagnostic at all.
test "bare val name ambiguous across two imported packages is T0123" {
  val pkgA = parse("package PkgA\npub val GREETING: String = \"hi from A\"\n")
  val pkgB = parse("package PkgB\npub val GREETING: String = \"hi from B\"\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nimport PkgB\nfunc f(): String { GREETING }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0123"),
    1,
    "bare GREETING ambiguous between PkgA and PkgB: T0123 fires exactly once"
  )
}

// Same ambiguity, but through a bare (unqualified) union-case CONSTRUCTOR
// CALL — the shape the issue's own `Ping`/`Signal` example was framed around.
// Reuses the PkgA/PkgB `Signal { case Ping }` collision fixture the qualified-
// reference tests above already establish, but this time calls `Ping(...)`
// with NO qualifier at all.
test "bare union case constructor call ambiguous across two imported packages is T0123" {
  val pkgA = parse("package PkgA\npub union Signal {\n  case Ping(code: Int)\n  case Halt\n}\n")
  val pkgB = parse("package PkgB\npub union Signal {\n  case Ping(label: String)\n  case Halt\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int {\n  val s = Ping(code = 1)\n  0\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0123"),
    1,
    "bare Ping(...) ambiguous between PkgA's and PkgB's Signal: T0123 fires exactly once"
  )
}

func libPickPackage(): List[ImportedPackage] {
  val lib = parse("package Lib\npub func pick(a: in Int, b: in Int): Int { a + b }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  packages
}

// #7527, #7923: a local function shadows an import only at its own arity, so
// a bare function VALUE cannot pick between a local `pick(a)` and an imported
// `pick(a, b)`.  The checker reports it, so no backend reaches a codegen panic.
test "a function value naming a local and an imported function of different arities is T0123" {
  val src = "package App\nimport Lib\nfunc pick(a: in Int): Int { a }\n" +
    "func apply(f: in (Int) -> Int, x: in Int): Int { f(x) }\n" +
    "func main(): Int { apply(pick, 3) }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libPickPackage()), "T0123"),
    1,
    "pick as a value is ambiguous between App.pick/1 and Lib.pick/2"
  )
}

test "a function value naming a function declared at several arities in one package is T0123" {
  val src = "package App\nfunc pick(a: in Int): Int { a }\nfunc pick(a: in Int, b: in Int): Int { a + b }\n" +
    "func apply(f: in (Int) -> Int, x: in Int): Int { f(x) }\n" +
    "func main(): Int { apply(pick, 3) }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, newList()), "T0123"),
    1,
    "pick as a value is ambiguous between pick/1 and pick/2"
  )
}

test "calling a local function that shadows an import at its own arity, and passing it as a value, is not T0123" {
  val src = "package App\nimport Lib\nfunc pick(a: in Int, b: in Int): Int { a * b }\n" +
    "func apply(f: in (Int, Int) -> Int, x: in Int): Int { f(x, x) }\n" +
    "func main(): Int { apply(pick, 3) + pick(2, 3) }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libPickPackage()), "T0123"),
    0,
    "a same-arity local shadows the import, so the value is unambiguous"
  )
  val callOnly = "package App\nimport Lib\nfunc pick(a: in Int): Int { a }\nfunc main(): Int { pick(1) + pick(1, 2) }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(callOnly).file, libPickPackage()), "T0123"),
    0,
    "calls pick by arity, never as a value"
  )
}

// Same ambiguity again, but through a bare (unqualified) FUNCTION reference —
// #6652 review: `sigs`'s first-in-wins insertion policy for imported
// functions (typechecker_checker.l, "Sig-map insertion policy") let a bare
// function call resolve above the `checkBareNameAmbiguity` gate, silently
// picking whichever package's `IFunc` was collected first, with no T0123 at
// all — the exact last/first-registered-wins hazard #6287 was filed to
// eliminate, just never closed for plain function names.
test "bare function name ambiguous across two imported packages is T0123" {
  val pkgA = parse("package PkgA\npub func helper(): Int { 1 }\n")
  val pkgB = parse("package PkgB\npub func helper(): Int { 2 }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int { helper() }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0123"),
    1,
    "bare helper() ambiguous between PkgA and PkgB: T0123 fires exactly once"
  )
}

// Importing a colliding name from only ONE of the two packages is NOT
// ambiguous — this is the ordinary single-import case the fix must leave
// alone (no false positives).
test "bare val name imported from only one package is not ambiguous" {
  val pkgA = parse("package PkgA\npub val GREETING: String = \"hi from A\"\n")
  val pkgB = parse("package PkgB\npub val GREETING: String = \"hi from B\"\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nfunc f(): String { GREETING }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(src).file, packages)),
    0,
    "GREETING imported only via PkgA (App does not import PkgB): resolves cleanly, no T0123"
  )
}

// A same-package (same-file) declaration always wins outright over any
// import-level collision — declaring the SAME name locally must not trip
// the ambiguity check even when two OTHER imported packages also collide
// on it (tier 1 always wins, per `symTableAmbiguousImportPackages`'s guard).
test "local declaration shadows an ambiguous import collision, no T0123" {
  val pkgA = parse("package PkgA\npub val GREETING: String = \"hi from A\"\n")
  val pkgB = parse("package PkgB\npub val GREETING: String = \"hi from B\"\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nimport PkgB\nval GREETING: String = \"local\"\nfunc f(): String { GREETING }\n"
  assertEqualInt(
    errorCount(checkWithImportedPackages(parse(src).file, packages)),
    0,
    "App's own GREETING wins outright over the PkgA/PkgB collision: no T0123"
  )
}

// docs/01 §9.2 (#7463, closing #6703): a bare name resolves only through the
// file's own imports.  A whole import (`import P`) makes every name of `P`
// visible, and transitively the names of the packages `P` imports; a
// selective import (`import P.{f}`) only the listed names; an aliased import
// (`import P as Q`) none, since they are reached as `Q.f`.  A name that exists
// but is hidden this way is T0020 with a hint saying how to import it.
func importRulePackages(): List[ImportedPackage] {
  val pkgX = parse("package PkgX\npub func siblingHelper(): Int { 1 }\n")
  val pkgY = parse("package PkgY\npub func fromY(): Int { 2 }\npub func otherY(): Int { 3 }\npub val LIMIT: Int = 4\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgX",
      items = pkgX.file.items,
      imports = collectImportNames(pkgX.file.imports),
      wholeImports = collectWholeImportNames(pkgX.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgY",
      items = pkgY.file.items,
      imports = collectImportNames(pkgY.file.imports),
      wholeImports = collectWholeImportNames(pkgY.file.imports)
    )
  )
  packages
}

test "a bare name from a package the file never imports is T0020 with an import hint (#6703)" {
  val src = "package App\nimport PkgY\nfunc f(): Int { siblingHelper() }\n"
  val cr = checkWithImportedPackages(parse(src).file, importRulePackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "siblingHelper (PkgX, never imported): T0020")
  assertTrue(
    diagMessageFor(cr, "T0020").contains("declared in PkgX; add import PkgX or import PkgX.{siblingHelper}"),
    "the hint names the declaring package: " + diagMessageFor(cr, "T0020")
  )
  val okSrc = "package App\nimport PkgY\nfunc f(): Int { fromY() }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc).file, importRulePackages())),
    0,
    "fromY (imported whole) resolves"
  )
}

test "a selective import makes only its listed names visible bare" {
  val src = "package App\nimport PkgY.{fromY}\nfunc f(): Int { fromY() }\nfunc g(): Int { otherY() }\nfunc h(): Int { LIMIT }\n"
  val cr = checkWithImportedPackages(parse(src).file, importRulePackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 2, "otherY and LIMIT are not listed: T0020 twice, fromY resolves")
  assertTrue(
    diagMessageFor(cr, "T0020").contains("import PkgY.{"),
    "the hint suggests listing the name: " + diagMessageFor(cr, "T0020")
  )
}

test "an aliased import makes no name visible bare; the qualified form resolves" {
  val src = "package App\nimport PkgY as Y\nfunc f(): Int { fromY() }\n"
  val cr = checkWithImportedPackages(parse(src).file, importRulePackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "bare fromY through an aliased import: T0020")
  assertTrue(
    diagMessageFor(cr, "T0020").contains("imported as Y; write Y.fromY"),
    "the hint names the alias: " + diagMessageFor(cr, "T0020")
  )
  // `Y.fromY()` expands to this package-qualified call.
  val qualSrc = "package App\nimport PkgY as Y\nfunc f(): Int { PkgY.fromY() }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(qualSrc).file, importRulePackages())),
    0,
    "PkgY.fromY resolves"
  )
}

test "a name hidden by an aliased import does not make a whole import's name ambiguous" {
  val pkgA = parse("package PkgA\npub val GREETING: String = \"hi from A\"\n")
  val pkgB = parse("package PkgB\npub val GREETING: String = \"hi from B\"\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA as A\nimport PkgB\nfunc f(): String { GREETING }\n"
  assertEqualInt(diagCount(checkWithImportedPackages(parse(src).file, packages)), 0, "GREETING means PkgB's: no T0123")
}

test "a selectively imported union type makes its cases visible in patterns and constructors" {
  val lib = parse(
    "package PkgS\npub union Shape {\n  case Square(side: Int)\n  case Dot\n}\npub func unit(): Shape { Dot }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgS",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val src = "package App\nimport PkgS.{Shape}\nfunc side(s: in Shape): Int {\n  match s {\n    case Square(n) -> n\n    case Dot -> 0\n  }\n}\nfunc mk(): Shape { Square(side = 2) }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(src).file, packages)),
    0,
    "Square and Dot resolve through Shape"
  )
}

test "a bare case pattern resolves through the scrutinee's type behind an aliased import" {
  val lib = parse("package PkgE\npub enum Colour {\n  case Red\n  case Green\n}\npub func pick(): Colour { Red }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgE",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val src = "package App\nimport PkgE as E\nfunc code(c: in PkgE.Colour): Int {\n  match c {\n    case Red -> 1\n    case Green -> 2\n  }\n}\n"
  assertEqualInt(diagCount(checkWithImportedPackages(parse(src).file, packages)), 0, "Red and Green are Colour's cases")
  val exprSrc = "package App\nimport PkgE as E\nfunc mk(): PkgE.Colour { Red }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(exprSrc).file, packages), "T0020"),
    1,
    "a hidden case in an expression is T0020"
  )
}

// The kernel/host re-export idiom used throughout `lyric-stdlib/std/_kernel/`
// (e.g. `Std.Collections` importing `Std.CollectionsHost`, which declares
// `List`/`Map`) depends on TRANSITIVE reachability: a consumer that only
// imports the wrapper package (`PkgWrap`) must still resolve a name declared
// by the wrapper's own import (`PkgHost`), even though the consumer never
// names `PkgHost` in its own `import` list (docs/01 §9.2).
test "bare name reachable only via a transitive import still resolves (kernel/host idiom)" {
  val pkgHost = parse("package PkgHost\npub func hostFn(): Int { 42 }\n")
  val pkgWrap = parse("package PkgWrap\nimport PkgHost\npub func wrapFn(): Int { hostFn() }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgHost",
      items = pkgHost.file.items,
      imports = collectImportNames(pkgHost.file.imports),
      wholeImports = collectWholeImportNames(pkgHost.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgWrap",
      items = pkgWrap.file.items,
      imports = collectImportNames(pkgWrap.file.imports),
      wholeImports = collectWholeImportNames(pkgWrap.file.imports)
    )
  )
  val src = "package App\nimport PkgWrap\nfunc f(): Int { hostFn() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  // PkgWrap imports PkgHost without re-exporting it, so App does not see
  // hostFn (docs/70 §4.3, D311); the hint names the package to import.
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "hostFn is not visible through PkgWrap's import")
  assertTrue(diagMessageFor(cr, "T0020").contains("declared in PkgHost"), diagMessageFor(cr, "T0020"))
}

func rulePkg(name: in String, src: in String): ImportedPackage {
  val f = parse(src).file
  ImportedPackage(
    name = name,
    items = f.items,
    imports = collectImportNames(f.imports),
    wholeImports = collectWholeImportNames(f.imports),
    reexports = collectReexportNames(f.imports)
  )
}

// A package-private function reached through a selective or a whole import is
// T0097 at its use, not an unknown name: the resolver finds it hidden and the
// checker reports where it is used.
test "a package-private name reached through an import is T0097, not unknown" {
  val packages: List[ImportedPackage] = newList()
  packages.add(rulePkg("Lib", "package Lib\nfunc secret(): Int { 1 }\npub func open(): Int { 2 }\n"))
  val selective = "package App\nimport Lib.{secret}\nfunc f(): Int { secret() }\n"
  val whole = "package App\nimport Lib\nfunc f(): Int { secret() }\n"
  assertTrue(hasDiagCode(checkWithImportedPackages(parse(selective).file, packages), "T0097"), "selective import")
  assertTrue(hasDiagCode(checkWithImportedPackages(parse(whole).file, packages), "T0097"), "whole import")
}

// #8219: a dot-named function another package declares for a type (an
// extension) is a candidate for a method call only where the file's imports
// reach that package, the nearest import level winning; two packages at that
// level are T0123.  The type's own functions, from its declaring package, are
// bound first when one takes the call's arguments.
func extensionPackages(ownExtra: in Bool): List[ImportedPackage] {
  val packages: List[ImportedPackage] = newList()
  // ExtA's own functions return a `String` where the extensions return an
  // `Int`, so the type a call has says which one it bound.
  val own = if ownExtra { "pub func Bag.extra(self: in Bag): String = \"own\"\n" } else { "" }
  packages.add(
    rulePkg(
      "ExtA",
      "package ExtA\npub record Bag {\n  n: Int\n  func get(self: in Bag): String = \"own\"\n}\npub func Bag.tag(self: in Bag, s: in String): String = s\n" +
        own
    )
  )
  packages.add(
    rulePkg(
      "ExtB",
      "package ExtB\nimport ExtA\npub func Bag.extra(self: in Bag): Int = self.n + 2\npub func Int.twice(self: in Int): Int = self * 2\npub func Bag.get(self: in Bag): Int = 1\npub func Bag.tag(self: in Bag, k: in Int): Int = k\npub func Bag.cfg(self: in Bag, a: in Int = 1): Int = a\npub func viaB(): Int { 0 }\n"
    )
  )
  packages.add(
    rulePkg(
      "ExtC",
      "package ExtC\nimport ExtA\npub func Bag.extra(self: in Bag): Int = self.n + 3\npub func Bag.cfg(self: in Bag): Int = 2\n"
    )
  )
  packages.add(rulePkg("ExtD", "package ExtD\nimport ExtC\npub func viaD(): Int { 0 }\n"))
  packages
}

func checkExtensionCall(imports: in String, body: in String, ownExtra: in Bool): CheckResult {
  val src = "package App\n" + imports + "func f(b: in Bag): Int {\n  " + body + "\n}\n"
  checkWithImportedPackages(parse(src).file, extensionPackages(ownExtra))
}

test "a method call two imported packages' extensions could bind is T0123" {
  val both = "import ExtA\nimport ExtB\nimport ExtC\n"
  assertTrue(hasDiagCode(checkExtensionCall(both, "b.extra()", false), "T0123"), "method syntax")
  assertTrue(hasDiagCode(checkExtensionCall(both, "Bag.extra(b)", false), "T0123"), "through the type")
  val msg = diagMessageFor(checkExtensionCall(both, "b.extra()", false), "T0123")
  assertTrue(Str.contains(msg, "'ExtB'") and Str.contains(msg, "'ExtC'"), "names both packages: " + msg)
  val qualified = checkExtensionCall(both, "ExtB.Bag.extra(b)", false)
  assertEqualInt(diagCount(qualified), 0, "through its package: " + diagCodesOf(qualified))
}

test "an extension resolves through the file's imports" {
  val one = checkExtensionCall("import ExtA\nimport ExtB\n", "b.extra()", false)
  assertEqualInt(diagCount(one), 0, "one imported extension: " + diagCodesOf(one))
  val nearer = checkExtensionCall("import ExtA\nimport ExtB\nimport ExtD\n", "b.extra() + Bag.extra(b)", false)
  assertEqualInt(diagCount(nearer), 0, "a direct import beats one reached through ExtD: " + diagCodesOf(nearer))
  val hidden = checkExtensionCall("import ExtA\n", "b.extra()", false)
  assertTrue(
    hasDiagCode(hidden, "T0113"),
    "an extension of a package not imported is no method: " + diagCodesOf(hidden)
  )
  assertTrue(Str.contains(diagMessageFor(hidden, "T0113"), "'ExtB'"), "the message names ExtB")
  val prim = checkExtensionCall("import ExtA\nimport ExtB\n", "b.n.twice()", false)
  assertEqualInt(diagCount(prim), 0, "an imported primitive extension: " + diagCodesOf(prim))
  val hiddenPrim = checkExtensionCall("import ExtA\n", "b.n.twice()", false)
  assertTrue(
    hasDiagCode(hiddenPrim, "T0113"),
    "a primitive extension of a package not imported: " + diagCodesOf(hiddenPrim)
  )
}

test "the type's own applicable function is bound before an imported extension, in both call forms" {
  val all = "import ExtA\nimport ExtB\nimport ExtC\n"
  val dot = checkExtensionCall(all, "val s: String = b.extra() + Bag.extra(b)\n  0", true)
  assertEqualInt(diagCount(dot), 0, "ExtA's dot-named extra, a String: " + diagCodesOf(dot))
  val body = checkExtensionCall(all, "val s: String = b.get() + Bag.get(b)\n  0", false)
  assertEqualInt(diagCount(body), 0, "the get in Bag's body, a String, not ExtB's Int: " + diagCodesOf(body))
}

test "an own function that does not take the arguments leaves the call to an extension" {
  val imports = "import ExtA\nimport ExtB\n"
  val ext = checkExtensionCall(imports, "val i: Int = b.tag(5) + Bag.tag(b, 6)\n  i", false)
  assertEqualInt(diagCount(ext), 0, "ExtB's tag(Int): " + diagCodesOf(ext))
  val own = checkExtensionCall(imports, "val s: String = b.tag(\"x\") + Bag.tag(b, \"y\")\n  0", false)
  assertEqualInt(diagCount(own), 0, "ExtA's tag(String): " + diagCodesOf(own))
}

test "an extension with a defaulted parameter takes part in the ambiguity" {
  val cr = checkExtensionCall("import ExtA\nimport ExtB\nimport ExtC\n", "b.cfg()", false)
  assertTrue(hasDiagCode(cr, "T0123"), "ExtB's cfg(a = 1) and ExtC's cfg(): " + diagCodesOf(cr))
  val one = checkExtensionCall("import ExtA\nimport ExtB\n", "b.cfg() + b.cfg(a = 3)", false)
  assertEqualInt(diagCount(one), 0, "ExtB's alone: " + diagCodesOf(one))
}

test "an extension imported under an alias is bound by a method call (D1530)" {
  val cr = checkExtensionCall("import ExtA\nimport ExtB as EB\n", "b.extra()", false)
  assertEqualInt(diagCount(cr), 0, "method syntax through an aliased import: " + diagCodesOf(cr))
  val via = checkExtensionCall("import ExtA\nimport ExtB as EB\n", "EB.Bag.extra(b)", false)
  assertEqualInt(diagCount(via), 0, "through the alias: " + diagCodesOf(via))
  val both = checkExtensionCall("import ExtA\nimport ExtB as EB\nimport ExtC\n", "b.extra()", false)
  assertTrue(hasDiagCode(both, "T0123"), "an aliased and a whole import tie: " + diagCodesOf(both))
  val prim = checkExtensionCall("import ExtA\nimport ExtB as EB\n", "b.n.twice()", false)
  assertEqualInt(diagCount(prim), 0, "a primitive extension through an alias: " + diagCodesOf(prim))
}

test "an extension imported only selectively is not bound by a method call" {
  val cr = checkExtensionCall("import ExtA\nimport ExtB.{viaB}\n", "b.extra()", false)
  assertTrue(hasDiagCode(cr, "T0113"), "not bound by a method call: " + diagCodesOf(cr))
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0113"), "ExtB.Bag.extra("),
    "the message names ExtB.Bag.extra: " + diagMessageFor(cr, "T0113")
  )
}

// T0170 (a warning): an extension that duplicates one of the type's own
// functions is never bound by a method call or a call through the type.
test "an extension duplicating a type's own function is T0170" {
  val dup = "package App\nimport ExtA\nfunc Bag.get(self: in Bag): String = \"mine\"\nfunc Bag.tag(self: in Bag, s: in String): String = s\n"
  val cr = checkWithImportedPackages(parse(dup).file, extensionPackages(false))
  assertEqualInt(countDiagCode(cr, "T0170"), 2, "the body method get and the dot-named tag: " + diagCodesOf(cr))
  val other = "package App\nimport ExtA\nfunc Bag.get(self: in Bag, k: in Int): Int = k\nfunc Bag.tag(self: in Bag, k: in Int): Int = k\n"
  val ok = checkWithImportedPackages(parse(other).file, extensionPackages(false))
  assertEqualInt(countDiagCode(ok, "T0170"), 0, "other parameters: " + diagCodesOf(ok))
}

// A dot-named function declared through an alias is the aliased type's
// (#8217), through a chain too; an alias of a generic instance is T0171.
test "a dot-named function declared through an alias is the aliased type's" {
  val chain = "package P\nalias Num = Int\nalias N2 = Num\nfunc N2.dbl(self: in N2): N2 = self * 2\nfunc f(k: in Int): Int { k.dbl() + N2.dbl(k) + Num.dbl(k) + Int.dbl(k) }\n"
  assertEqualInt(diagCount(parseCheck(chain)), 0, "an alias chain: " + diagCodesOf(parseCheck(chain)))
  val inst = "package P\nrecord Box[T] { v: T }\nalias IB = Box[Int]\nfunc IB.get(self: in IB): Int = self.v\n"
  assertTrue(hasDiagCode(parseCheck(inst), "T0171"), "an alias of a generic instance: " + diagCodesOf(parseCheck(inst)))
  assertTrue(
    diagMessagesContain(parseCheck(inst), "func Box.get(self: in Box[Int]"),
    "the message names the working declaration: " + diagMessageFor(parseCheck(inst), "T0171")
  )
}

// A type's package may declare both a method in the type's body and a
// dot-named function of the same name; both are the type's own.  A method
// call binds the body method first, falling back to the dot-named function
// when it does not take the arguments; a call through the type names the
// dot-named function, never the body method (D181, #8097).  The body method
// returns an `Int` and the dot-named function a `String`, so the type a call
// has says which bound.
test "a body method beside a dot-named function of the same package" {
  val decls = "record Acc {\n  n: Int\n  func scaled(self: in Acc, k: in Int = 7): Int = self.n - k\n}\nfunc Acc.scaled(self: in Acc, k: in Int = 3): String = \"dot\"\n"
  val both = "package P\n" + decls +
    "func f(a: in Acc): Unit {\n  val viaType: String = Acc.scaled(a)\n  val viaPkg: String = P.Acc.scaled(a, k = 2)\n  val viaMethod: Int = a.scaled()\n  val viaMethodK: Int = a.scaled(1)\n}\n"
  val cr = parseCheck(both)
  assertEqualInt(diagCount(cr), 0, "each form binds its own: " + diagCodesOf(cr))
  assertEqualInt(countDiagCode(cr, "T0170"), 0, "no T0170 for the type's own package")
  assertEqualInt(asMethodSiteCount(cr), 0, "the calls through the type are not written as method calls")
  // A method call falls back to the dot-named function; a call through the
  // type does not fall back to the body method.
  val pick = "package P\nrecord Acc {\n  n: Int\n  func pick(self: in Acc, k: in Int): Int = k\n}\nfunc Acc.pick(self: in Acc, s: in String): String = s\n"
  val fallback = pick +
    "func f(a: in Acc): Unit {\n  val viaMethodStr: String = a.pick(\"s\")\n  val viaTypeStr: String = Acc.pick(a, \"t\")\n}\n"
  val fr = parseCheck(fallback)
  assertEqualInt(diagCount(fr), 0, "a method call falls back to the dot-named function: " + diagCodesOf(fr))
  val noFallback = pick + "func f(a: in Acc): Int = Acc.pick(a, 1)\n"
  assertTrue(diagCount(parseCheck(noFallback)) > 0, "a call through the type names the dot-named function")
  val required = "package P\nrecord Acc {\n  n: Int\n  func trim(self: in Acc, k: in Int = 2): Int = self.n - k\n}\nfunc Acc.trim(self: in Acc, k: in Int): Int = self.n + k\nfunc f(a: in Acc): Int = Acc.trim(a)\n"
  assertTrue(
    hasDiagCode(parseCheck(required), "T0042"),
    "the dot-named function's required parameter stays required: " + diagCodesOf(parseCheck(required))
  )
  val requiredPkg = required.replace("Acc.trim(a)\n", "P.Acc.trim(a)\n")
  assertTrue(
    hasDiagCode(parseCheck(requiredPkg), "T0042"),
    "through the type's package too: " + diagCodesOf(parseCheck(requiredPkg))
  )
  // From another package, the same order holds.
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(rulePkg("RdLib", "package RdLib\npub " + decls.replace("func Acc.scaled", "pub func Acc.scaled")))
  val app = "package App\nimport RdLib\nfunc f(a: in Acc): Unit {\n  val viaType: String = Acc.scaled(a)\n  val viaPkg: String = RdLib.Acc.scaled(a)\n  val viaMethod: Int = a.scaled()\n}\n"
  val ar = checkWithImportedPackages(parse(app).file, pkgs)
  assertEqualInt(diagCount(ar), 0, "from another package: " + diagCodesOf(ar))
  val trimPkgs: List[ImportedPackage] = newList()
  trimPkgs.add(
    rulePkg(
      "ALib",
      "package ALib\npub record Acc {\n  n: Int\n  func trim(self: in Acc, k: in Int = 2): Int = self.n - k\n}\npub func Acc.trim(self: in Acc, k: in Int): Int = self.n + k\n"
    )
  )
  for call in ["Acc.trim(a)", "ALib.Acc.trim(a)"] {
    val tr = checkWithImportedPackages(
      parse("package App\nimport ALib\nfunc f(a: in Acc): Int = " + call + "\n").file,
      trimPkgs
    )
    assertTrue(hasDiagCode(tr, "T0042"), call + " from another package: " + diagCodesOf(tr))
  }
}

func asMethodSiteCount(cr: in CheckResult): Int {
  var n = 0
  for k in mapKeys(cr.symbols.byRefDotCallSites) {
    match mapGet(cr.symbols.byRefDotCallSites, k) {
      case Some(site) -> if site.asMethod { n = n + 1 }
      case None -> ()
    }
  }
  n
}

// A call through the type of a body method, the type named directly or
// through its own package, is written as the method call (D181).
test "a body method called through its type, named through its own package" {
  val src = "package Main\nrecord Bag {\n  n: Int\n  func two(self: in Bag, x: in Int, y: in Int): Int = self.n + x + y\n}\nfunc f(b: in Bag): Int = Bag.two(b, 1, 2) + Main.Bag.two(b, 1, 2) + Main.Bag.two(b, y = 2, x = 1)\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "checks: " + diagCodesOf(cr))
  assertEqualInt(asMethodSiteCount(cr), 3, "each call is written as the method call")
}

// A method call on a primitive or a distinct type that names nothing it has
// is T0113 at check time (#8217); a `String`'s methods stay open-ended.
test "an unknown method on a primitive or a distinct type is T0113" {
  assertTrue(hasDiagCode(parseCheck("package P\nfunc f(k: in Int): Int { k.nosuch() }\n"), "T0113"), "Int")
  assertTrue(
    hasDiagCode(parseCheck("package P\ntype Age = Int\nfunc f(a: in Age): Int { a.nosuch() }\n"), "T0113"),
    "a distinct type"
  )
  val under = "package P\ntype Age = Int\nfunc Int.twice(self: in Int): Int = self * 2\n"
  assertTrue(
    hasDiagCode(parseCheck(under + "func f(a: in Age): Int { a.twice() }\n"), "T0113"),
    "the underlying type's method"
  )
  assertEqualInt(diagCount(parseCheck(under + "func f(a: in Age): Int { a.value.twice() }\n")), 0, "through .value")
  assertEqualInt(
    diagCount(parseCheck("package P\nfunc f(k: in Int): Long { k.toLong() + k.shl(1).toLong() }\n")),
    0,
    "built-ins"
  )
  assertTrue(not hasDiagCode(parseCheck("package P\nfunc f(s: in String): Int { s.nosuch() }\n"), "T0113"), "String")
}

// #7555: only a whole import reaches further.  A package's selective or
// aliased imports are its own business; a file that imports it whole does
// not see those packages' names.
test "transitive visibility follows only the intermediate package's whole imports" {
  val packages: List[ImportedPackage] = newList()
  packages.add(rulePkg("PkgH1", "package PkgH1\npub func viaAlias(): Int { 1 }\n"))
  packages.add(rulePkg("PkgH2", "package PkgH2\npub func listed(): Int { 2 }\npub func unlisted(): Int { 3 }\n"))
  packages.add(
    rulePkg(
      "PkgMid",
      "package PkgMid\nimport PkgH1 as H\nimport PkgH2.{listed}\npub func mid(): Int { H.viaAlias() + listed() }\n"
    )
  )
  val aliasSrc = "package App\nimport PkgMid\nfunc f(): Int { viaAlias() }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(aliasSrc).file, packages), "T0020"),
    1,
    "PkgMid imports PkgH1 only through an alias: viaAlias is not visible"
  )
  val selSrc = "package App\nimport PkgMid\nfunc f(): Int { listed() + unlisted() }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(selSrc).file, packages), "T0020"),
    2,
    "PkgMid imports PkgH2 selectively: neither name reaches App"
  )
}

// #7556: two packages reached only through re-exports collide like two
// direct imports; a direct import still shadows every re-exported candidate.
test "a bare name declared by two transitively reached packages is T0123" {
  val packages: List[ImportedPackage] = newList()
  packages.add(rulePkg("PkgC", "package PkgC\npub func foo(): Int { 1 }\n"))
  packages.add(rulePkg("PkgD", "package PkgD\npub func foo(): Int { 2 }\n"))
  packages.add(rulePkg("PkgTa", "package PkgTa\npub use PkgC\npub func useA(): Int { foo() }\n"))
  packages.add(rulePkg("PkgTb", "package PkgTb\npub use PkgD\npub func useB(): Int { foo() }\n"))
  val src = "package App\nimport PkgTa\nimport PkgTb\nfunc run(): Int { foo() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(countDiagCode(cr, "T0123"), 1, "foo is reached through PkgTa and PkgTb: T0123")
  assertTrue(
    diagMessageFor(cr, "T0123").contains("reached through this file's imports"),
    "the message says the packages are reached transitively: " + diagMessageFor(cr, "T0123")
  )
  val directSrc = "package App\nimport PkgTa\nimport PkgD\nfunc run(): Int { foo() }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(directSrc).file, packages)),
    0,
    "a direct import of PkgD shadows PkgC's transitive foo"
  )
}

// #7567: a directly imported function shadows one reached only
// transitively, even when the transitive one registered first.
test "a bare call binds a direct import's function over a transitive one" {
  val packages: List[ImportedPackage] = newList()
  packages.add(rulePkg("PkgFc", "package PkgFc\npub func foo(): String { \"c\" }\n"))
  packages.add(rulePkg("PkgFt", "package PkgFt\nimport PkgFc\npub func useT(): Int { 1 }\n"))
  packages.add(rulePkg("PkgFd", "package PkgFd\npub func foo(): Int { 2 }\n"))
  val src = "package App\nimport PkgFt\nimport PkgFd\nfunc run(): Int { foo() }\nfunc value(): Int {\n  val f = foo\n  f()\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(src).file, packages)),
    0,
    "foo is PkgFd's Int function, not PkgFc's"
  )
}

// #7458: a same-named function declared by a sibling PROJECT package that
// the file neither imports directly nor reaches transitively must never
// win over the directly-imported package's own declaration — regardless of
// registration order in `importedPackages`. This is the exact shape of the
// lyric-i18n regression: `I18n` and `I18n.Kernel` are unrelated sibling
// packages in the same manifest, both declaring `pub func loadFromPath`
// with different return types; a consumer that imports only `I18n.Kernel`
// must resolve the bare call to `I18n.Kernel`'s signature. Before D141 (the
// docs/01 §9.2 import-scoping enforcement, PR #7535) a bare call with no
// import rule installed picked the first-registered candidate whose params
// matched, which on the JVM bridge (unlike MSIL's per-package-first
// ordering at the time) put the never-imported sibling ahead of the
// directly-imported one, so `text` in `case Ok(text) -> …` bound to the
// wrong package's success type and a `val textStr: String = text` binding
// failed with T0060 on `--target jvm` alone.
// `checkWithImportedPackages` has no implicit prelude, so `Result` comes
// from a shared package. Without it both signatures would degrade to the
// error type and the binding below would type-check whichever function won
// (#7655); the control case proves the check can fail.
func resultPkgFor7458(): ImportedPackage {
  rulePkg("PkgRes7458", "package PkgRes7458\npub union Result[T, E] { case Ok(value: T); case Err(error: E) }\n")
}

func loadPathPackagesFor7458(): List[ImportedPackage] {
  val pkgRec = rulePkg(
    "PkgRecSibling",
    "package PkgRecSibling\nimport PkgRes7458\npub record Store { x: Int }\npub func loadPath(path: in String): Result[Store, String] { Ok(value = Store(x = 1)) }\n"
  )
  val pkgStr = rulePkg(
    "PkgStrDirect",
    "package PkgStrDirect\nimport PkgRes7458\npub func loadPath(path: in String): Result[String, String] { Ok(value = path) }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(resultPkgFor7458())
  // `PkgRecSibling` registers FIRST — the never-imported sibling — so a
  // registration-order-dependent fallback (the pre-D141 bug) would pick it.
  packages.add(pkgRec)
  packages.add(pkgStr)
  packages
}

func loadPathConsumerFor7458(importPkg: in String): String {
  "package App\nimport PkgRes7458\nimport " + importPkg +
    "\nfunc f(path: in String): String {\n  match loadPath(path) {\n    case Ok(text) -> {\n      val textStr: String = text\n      textStr\n    }\n    case Err(_) -> \"\"\n  }\n}\n"
}

test "a same-named function declared only by a never-imported sibling package never wins (#7458)" {
  val cr = checkWithImportedPackages(parse(loadPathConsumerFor7458("PkgStrDirect")).file, loadPathPackagesFor7458())
  assertEqualInt(diagCount(cr), 0, "loadPath means PkgStrDirect's (the only import): no T0060 binding text to String")
}

test "control: importing the Store-returning package makes the same binding T0060 (#7458, #7655)" {
  val cr = checkWithImportedPackages(parse(loadPathConsumerFor7458("PkgRecSibling")).file, loadPathPackagesFor7458())
  assertTrue(hasDiagCode(cr, "T0060"), "text is a Store here, so binding it to String is T0060")
}

// #7579: the lowest tier that declares the name decides; a matching
// function reached only transitively does not answer for a direct import's
// mismatched one.
test "a bare call reports a mismatch against the direct import, not a transitive match" {
  val packages: List[ImportedPackage] = newList()
  packages.add(rulePkg("PkgPt", "package PkgPt\npub func parse(n: in Int): Int { n }\n"))
  packages.add(rulePkg("PkgPr", "package PkgPr\nimport PkgPt\npub func viaR(): Int { 1 }\n"))
  packages.add(rulePkg("PkgPd", "package PkgPd\npub func parse(s: in String): Int { 0 }\n"))
  val src = "package App\nimport PkgPr\nimport PkgPd\nfunc f(): Int { parse(5) }\n"
  assertTrue(
    diagCount(checkWithImportedPackages(parse(src).file, packages)) > 0,
    "parse(5) is checked against PkgPd.parse(String)"
  )
  val okSrc = "package App\nimport PkgPr\nimport PkgPd\nfunc f(): Int { parse(\"5\") }\n"
  assertEqualInt(diagCount(checkWithImportedPackages(parse(okSrc).file, packages)), 0, "parse(\"5\") is PkgPd's")
}

// #7564: `import P.{f as g}` makes `g` a bare name for `P.f`; the checker
// expands each use of `g` that no local hides.
func checkRenamed(src: in String): CheckResult {
  checkWithImportedPackages(parse(src).file, importRulePackages())
}

test "a renamed selective import is usable under its new name only (#7564)" {
  assertEqualInt(
    diagCount(checkRenamed("package App\nimport PkgY.{fromY as g}\nfunc f(): Int { g() + 1 }\n")),
    0,
    "g() is PkgY.fromY()"
  )
  val cr = checkRenamed("package App\nimport PkgY.{fromY as g}\nfunc f(): Int { fromY() }\n")
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "the original name is not visible bare")
}

test "a parameter or a later local named like the rename hides it only in its scope (#7564)" {
  val param = checkRenamed("package App\nimport PkgY.{fromY as g}\nfunc f(g: in Int): Int { g + 1 }\n")
  assertEqualInt(diagCount(param), 0, "the parameter g is an Int")
  val later = checkRenamed(
    "package App\nimport PkgY.{fromY as g}\nfunc f(): Int {\n  val a = g()\n  val g = 5\n  a + g\n}\n"
  )
  assertEqualInt(diagCount(later), 0, "g() before the local is the import; g after it is the local")
  val lambda = checkRenamed(
    "package App\nimport PkgY.{fromY as g}\nfunc f(): Int {\n  val h = { g: Int -> g * 2 }\n  h(g())\n}\n"
  )
  assertEqualInt(diagCount(lambda), 0, "the lambda's g is its parameter; the argument's g() is the import")
}

test "a renamed import that collides with another name is T0148 (#7564)" {
  val own = checkRenamed("package App\nimport PkgY.{fromY as g}\nfunc g(): Int { 1 }\n")
  assertEqualInt(countDiagCode(own, "T0148"), 1, "this package declares g")
  val twice = checkRenamed("package App\nimport PkgY.{fromY as otherY, otherY}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(twice, "T0148"), 1, "otherY is also imported as itself")
  assertTrue(diagMessageFor(twice, "T0148").contains("choose another name"), diagMessageFor(twice, "T0148"))
}

// #7928: `g.member` reads as a use of the rename `g`,
// so a rename sharing a package alias or a package path's head must be
// reported, never silently resolved to the renamed item.
test "a rename that is also a package alias or path head is T0148 (#7928)" {
  val alias = checkRenamed("package App\nimport PkgX as g\nimport PkgY.{fromY as g}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(alias, "T0148"), 1, "g is also PkgX's alias")
  assertTrue(diagMessageFor(alias, "T0148").contains("alias of PkgX"), diagMessageFor(alias, "T0148"))
  val head = checkRenamed("package App\nimport PkgX\nimport PkgY.{fromY as PkgX}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(head, "T0148"), 1, "PkgX also begins an imported package's path")
}

test "two renames to one name are both T0148 (#7928)" {
  val cr = checkRenamed("package App\nimport PkgY.{fromY as g, otherY as g}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(cr, "T0148"), 2, "each rename is reported")
}

// #7926: a selective import of a name the package does not declare is an error
// at the import item, renamed or not, with a did-you-mean hint for a near name.
test "a selective import of an undeclared name is T0210 (#7926)" {
  val plain = checkRenamed("package App\nimport PkgY.{fromZ}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(plain, "T0210"), 1, "fromZ (" + diagCodesOf(plain) + ")")
  assertTrue(diagMessageFor(plain, "T0210").contains("did you mean 'fromY'"), diagMessageFor(plain, "T0210"))
  val far = checkRenamed("package App\nimport PkgY.{nope}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(far, "T0210"), 1, "nope")
  assertTrue(not diagMessageFor(far, "T0210").contains("did you mean"), diagMessageFor(far, "T0210"))
  val renamed = checkRenamed("package App\nimport PkgY.{nope as n}\nfunc f(): Int { 1 }\n")
  assertEqualInt(countDiagCode(renamed, "T0210"), 1, "a renamed item is checked too (" + diagCodesOf(renamed) + ")")
  val one = checkRenamed("package App\nimport PkgY.{fromY, nope, LIMIT}\nfunc f(): Int { fromY() + LIMIT }\n")
  assertEqualInt(countDiagCode(one, "T0210"), 1, "only the undeclared name of a group is reported")
}

test "a did-you-mean hint also draws on names re-exported through the package (#7926)" {
  val packages: List[ImportedPackage] = importRulePackages()
  val reexport = parse("package PkgR\nimport PkgY\npub func own(): Int { 1 }\n")
  packages.add(
    ImportedPackage(
      name = "PkgR",
      items = reexport.file.items,
      imports = collectImportNames(reexport.file.imports),
      wholeImports = collectWholeImportNames(reexport.file.imports)
    )
  )
  val viaR = checkWithImportedPackages(parse("package App\nimport PkgR.{fromZ}\nfunc f(): Int { 1 }\n").file, packages)
  assertEqualInt(countDiagCode(viaR, "T0210"), 1, "fromZ (" + diagCodesOf(viaR) + ")")
  assertTrue(diagMessageFor(viaR, "T0210").contains("did you mean 'fromY'"), diagMessageFor(viaR, "T0210"))
  assertTrue(not diagMessageFor(viaR, "T0210").contains("public"), diagMessageFor(viaR, "T0210"))
}

test "a selective import of a declared or re-exported name, or of an unknown package, is clean (#7926)" {
  assertEqualInt(
    diagCount(
      checkRenamed("package App\nimport PkgY.{fromY, otherY, LIMIT}\nfunc f(): Int { fromY() + otherY() + LIMIT }\n")
    ),
    0,
    "declared names"
  )
  val packages: List[ImportedPackage] = importRulePackages()
  val reexport = parse("package PkgR\nimport PkgY\npub func own(): Int { 1 }\n")
  packages.add(
    ImportedPackage(
      name = "PkgR",
      items = reexport.file.items,
      imports = collectImportNames(reexport.file.imports),
      wholeImports = collectWholeImportNames(reexport.file.imports)
    )
  )
  val viaR = checkWithImportedPackages(
    parse("package App\nimport PkgR.{own, fromY}\nfunc f(): Int { own() }\n").file,
    packages
  )
  assertEqualInt(
    countDiagCode(viaR, "T0210"),
    0,
    "fromY is reachable through PkgR's own import (" + diagCodesOf(viaR) + ")"
  )
  val unknown = checkWithImportedPackages(
    parse("package App\nimport Elsewhere.{anything}\nfunc f(): Int { 1 }\n").file,
    packages
  )
  assertEqualInt(countDiagCode(unknown, "T0210"), 0, "a package the checker has no source for is not checked")
}

// #7929: every bare `Circle` (constructions and pattern heads) would mean
// the renamed import, so a rename sharing this
// package's own case name is reported.
test "a rename that is a case of this package's union is T0148 (#7929)" {
  val src = "package App\nimport PkgY.{fromY as Circle}\nunion Shape {\n  case Circle(r: Int)\n  case Dot\n}\nfunc f(): Int { 1 }\n"
  val cr = checkRenamed(src)
  assertEqualInt(countDiagCode(cr, "T0148"), 1, "Circle is also Shape's case")
  assertTrue(diagMessageFor(cr, "T0148").contains("declares the case 'Circle'"), diagMessageFor(cr, "T0148"))
}

test "a rename that is a case of a selectively imported union is T0148 (#7967)" {
  val packages = importRulePackages()
  packages.add(rulePkg("PkgU", "package PkgU\npub union Shape {\n  case Dot\n  case Box(w: Int)\n}\n"))
  val src = "package App\nimport PkgU.{Shape}\nimport PkgY.{fromY as Box}\nfunc f(): Int { 1 }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(countDiagCode(cr, "T0148"), 1, "Box is also a case of the listed PkgU.Shape")
  assertTrue(diagMessageFor(cr, "T0148").contains("a case of PkgU.Shape"), diagMessageFor(cr, "T0148"))
}

test "a rename that is a case of a whole-imported union is T0148 (#7928)" {
  val packages = importRulePackages()
  packages.add(rulePkg("PkgU", "package PkgU\npub union Shape {\n  case Dot\n  case Box(w: Int)\n}\n"))
  val src = "package App\nimport PkgU\nimport PkgY.{fromY as Dot}\nfunc f(): Int { 1 }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(countDiagCode(cr, "T0148"), 1, "Dot is also PkgU.Shape's case")
}

// #7552: the `sigs` slots keep one function per name, first registered; when
// the import rule hides it, a bare reference takes the visible declaration,
// generic or of another arity, rather than typing against the hidden one.
test "a bare call types against the visible function, not a hidden first-registered one" {
  val packages: List[ImportedPackage] = newList()
  packages.add(
    rulePkg(
      "PkgHid",
      "package PkgHid\npub func pick(x: in Int): String { \"hidden\" }\npub func arity(x: in Int): Int { x }\n"
    )
  )
  packages.add(
    rulePkg(
      "PkgVis",
      "package PkgVis\npub func pick[T](x: in T): T { x }\npub func arity(x: in Int, y: in Int): Int { x + y }\n"
    )
  )
  val okSrc = "package App\nimport PkgHid as H\nimport PkgVis\nfunc f(): Int { pick(5) }\nfunc g(): Int { arity(1, 2) }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc).file, packages)),
    0,
    "pick is PkgVis's generic, arity PkgVis's two-argument function"
  )
  val badSrc = "package App\nimport PkgHid as H\nimport PkgVis\nfunc f(): String { pick(5) }\n"
  assertTrue(
    diagCount(checkWithImportedPackages(parse(badSrc).file, packages)) > 0,
    "pick(5) is an Int through PkgVis, not PkgHid's String"
  )
  val aritySrc = "package App\nimport PkgHid as H\nimport PkgVis\nfunc g(): Int { arity(1) }\n"
  assertTrue(
    diagCount(checkWithImportedPackages(parse(aritySrc).file, packages)) > 0,
    "no visible one-argument arity: PkgHid's is hidden"
  )
}

// #7553: an alias target and a type-position name resolve only through what
// the file may name bare, and a qualified alias target in its own package.
test "type resolution fallbacks honour the import rule" {
  val packages: List[ImportedPackage] = newList()
  packages.add(rulePkg("PkgTa1", "package PkgTa1\npub record Thing {\n  a: Int\n}\n"))
  packages.add(rulePkg("PkgTb1", "package PkgTb1\npub record Thing {\n  b: Int\n}\n"))
  val hiddenSrc = "package App\nimport PkgTa1 as PA\nalias X = Thing\nfunc f(t: in X): Int { 1 }\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(hiddenSrc).file, packages), "T0010"),
    "alias X = Thing with Thing hidden behind an alias: T0010"
  )
  val qualSrc = "package App\nimport PkgTa1 as PA\nimport PkgTb1\nalias X = PkgTa1.Thing\nfunc f(t: in X): Int { t.a }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(qualSrc).file, packages)),
    0,
    "alias X = PkgTa1.Thing is PkgTa1's Thing (field a), not the visible PkgTb1.Thing"
  )
  val clash: List[ImportedPackage] = newList()
  clash.add(rulePkg("PkgTok", "package PkgTok\npub union Tok {\n  case Token\n}\n"))
  clash.add(rulePkg("PkgRec", "package PkgRec\npub record Token {\n  n: Int\n}\n"))
  val clashSrc = "package App\nimport PkgTok\nimport PkgRec as R\nfunc f(t: in Token): Int { 1 }\n"
  val clashCr = checkWithImportedPackages(parse(clashSrc).file, clash)
  assertTrue(
    hasDiagCode(clashCr, "T0010") or hasDiagCode(clashCr, "T0013"),
    "Token in type position is PkgTok's case, not the hidden PkgRec.Token"
  )
}

// #7554: a selectively imported val's and record's own types are written in
// the declaring package's scope; the importing file need not list them.
test "a selectively imported val and record resolve their types in the declaring package" {
  val packages: List[ImportedPackage] = newList()
  packages.add(
    rulePkg(
      "PkgIn",
      "package PkgIn\npub record Inner {\n  n: Int\n}\npub record Rec {\n  field: Inner\n}\npub val defaultInner: Inner = Inner(n = 1)\npub func makeInner(): Inner { Inner(n = 2) }\npub val inferred = makeInner()\n"
    )
  )
  val okSrc = "package App\nimport PkgIn.{Rec, defaultInner, inferred}\nfunc f(r: in Rec): Int { r.field.n }\nfunc g(): Int { defaultInner.n + inferred.n }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc).file, packages)),
    0,
    "Inner and makeInner are PkgIn's own names"
  )
  val badSrc = "package App\nimport PkgIn.{Rec}\nfunc f(r: in Rec): String { r.field.n }\n"
  assertTrue(
    diagCount(checkWithImportedPackages(parse(badSrc).file, packages)) > 0,
    "r.field is a typed Inner, so returning its Int as a String is an error"
  )
}

// #7345: a dotted type-associated-function call (docs/49) on a type declared
// by a stdlib/ecosystem package the file never imports — `RestClient.create(
// "...")` with no `import Std.Rest` — used to type-check with no diagnostic
// at all and fail only at run time (MSIL: "unsupported method 'create' on
// the receiver type…"; JVM: `NoClassDefFoundError`).  `RestClient` resolves
// permissively (tier 3 of `symTableTryFindOne`, #6287) to the `Widget`-shaped
// symbol below regardless of import, and the checker's existing leniency for
// a bare uppercase call receiver (it is a type name, never a value; codegen
// owns the actual dispatch) discarded any diagnostic from that lookup. This
// pins the fix: the receiver names a real type, but one declared by a
// package that is not reachable from `App`'s own import closure, so it must
// be flagged (T0020) rather than silently deferred to codegen.
test "unimported stdlib-shaped type as call receiver is T0020 (#7345)" {
  val pkgRest = parse(
    "package PkgRest\npub opaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgRest",
      items = pkgRest.file.items,
      imports = collectImportNames(pkgRest.file.imports),
      wholeImports = collectWholeImportNames(pkgRest.file.imports)
    )
  )
  val src = "package App\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Widget.create(...) is exactly one T0020")
  val msg = diagMessageFor(cr, "T0020")
  assertTrue(msg.contains("Widget"), "T0020 names the unresolved type: " + msg)
  assertTrue(msg.contains("PkgRest"), "T0020 names the declaring package: " + msg)
  assertTrue(msg.contains("import PkgRest"), "T0020 suggests the fix: " + msg)
}

// Control: once `App` imports `PkgRest`, the same call resolves cleanly —
// this fix is purely additive for the out-of-scope case above.
test "imported stdlib-shaped type as call receiver resolves cleanly (#7345)" {
  val pkgRest = parse(
    "package PkgRest\npub opaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgRest",
      items = pkgRest.file.items,
      imports = collectImportNames(pkgRest.file.imports),
      wholeImports = collectWholeImportNames(pkgRest.file.imports)
    )
  )
  val src = "package App\nimport PkgRest\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0020"),
    0,
    "Widget.create(...) with `import PkgRest`: no T0020"
  )
}

// The kernel/host re-export idiom (#6287, mirrored above for a bare
// function name) must keep working for a type-receiver call too: a type
// declared only in a package the directly imported package re-exports
// (`pub use`) resolves without a diagnostic; one it only imports does not
// reach the file (docs/70 §4.3, D311).
test "type receiver reachable only via a transitive import resolves cleanly (#7345)" {
  val pkgRest = parse(
    "package PkgRest\npub opaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\n"
  )
  val pkgWrap = parse("package PkgWrap\npub use PkgRest\npub func wrapFn(): Int { 1 }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgRest",
      items = pkgRest.file.items,
      imports = collectImportNames(pkgRest.file.imports),
      wholeImports = collectWholeImportNames(pkgRest.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgWrap",
      items = pkgWrap.file.items,
      imports = collectImportNames(pkgWrap.file.imports),
      wholeImports = collectWholeImportNames(pkgWrap.file.imports),
      reexports = collectReexportNames(pkgWrap.file.imports)
    )
  )
  val src = "package App\nimport PkgWrap\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0020"),
    0,
    "Widget (PkgRest) resolves through PkgWrap's re-export of PkgRest"
  )
  val importing: List[ImportedPackage] = newList()
  importing.add(packages[0])
  importing.add(reachPackage("package PkgWrap\nimport PkgRest\npub func wrapFn(): Int { 1 }\n"))
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(src).file, importing), "T0020"),
    "PkgWrap only imports PkgRest: Widget is not visible"
  )
}

// A type declared in the SAME package as the call site needs no import.
test "same-package type as call receiver resolves cleanly (#7345)" {
  val src = "package App\npub opaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "Widget declared in the same package as its use: no diagnostic")
}

// #7495: the fully package-qualified spelling of the #7345 call —
// `Lib.Rest.Widget.create(...)` (a multi-segment package, like
// `Std.Rest.RestClient.create(...)`) with no `import Lib.Rest` — must be
// rejected the same way the bare-receiver form is (docs/01 §9.2: a package
// outside the file's import closure is not nameable, qualified or not).
// `Lyric.Pipeline` loads every stdlib package's signatures whatever the file
// imports, so the package is "known" to the checker; only reachability can
// tell the two apart.
func libRestPackages(): List[ImportedPackage] {
  val pkgRest = parse(
    "package Lib.Rest\npub opaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\npub func ping(): Int { 1 }\n"
  )
  val pkgWrap = parse("package Lib.Wrap\nimport Lib.Rest\npub func wrapFn(): Int { 1 }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Rest",
      items = pkgRest.file.items,
      imports = collectImportNames(pkgRest.file.imports),
      wholeImports = collectWholeImportNames(pkgRest.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Lib.Wrap",
      items = pkgWrap.file.items,
      imports = collectImportNames(pkgWrap.file.imports),
      wholeImports = collectWholeImportNames(pkgWrap.file.imports)
    )
  )
  packages
}

test "unimported package-qualified type receiver is T0020 (#7495)" {
  val src = "package App\nfunc f(): Unit {\n  val w = Lib.Rest.Widget.create(\"x\")\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Lib.Rest.Widget.create(...) is exactly one T0020")
  val msg = diagMessageFor(cr, "T0020")
  assertTrue(msg.contains("Lib.Rest.Widget"), "T0020 names the qualified reference: " + msg)
  assertTrue(msg.contains("import Lib.Rest"), "T0020 suggests the fix: " + msg)
}

test "unimported package-qualified function call is T0020 (#7495)" {
  val src = "package App\nfunc f(): Int {\n  Lib.Rest.ping()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Lib.Rest.ping() is exactly one T0020")
  assertTrue(diagMessageFor(cr, "T0020").contains("import Lib.Rest"), "T0020 suggests `import Lib.Rest`")
}

test "imported package-qualified references resolve cleanly (#7495)" {
  val src = "package App\nimport Lib.Rest\nfunc f(): Int {\n  val w = Lib.Rest.Widget.create(\"x\")\n  Lib.Rest.ping()\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libRestPackages()), "T0020"),
    0,
    "qualified references into an imported package: no T0020"
  )
}

// #7799: the backends resolve a qualified callee from the file's own imports,
// so naming a package reached only through an imported package's imports in a
// value or call path is T0020 (it was accepted here, a T0115 on MSIL).
test "package-qualified call reachable only transitively needs its own import (#7799)" {
  val src = "package App\nimport Lib.Wrap\nfunc f(): Int {\n  Lib.Rest.ping()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "Lib.Rest is not imported by the file: T0020")
  assertTrue(diagMessagesContain(cr, "add `import Lib.Rest`"), "the message advises the import")
  val withImport = "package App\nimport Lib.Wrap\nimport Lib.Rest\nfunc f(): Int {\n  Lib.Rest.ping()\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(withImport).file, libRestPackages()), "T0020"),
    0,
    "with the import: no T0020"
  )
}

test "package-qualified Std.Core prelude reference needs no import (#7495)" {
  val pkgCore = parse("package Std.Core\npub func preludeFn(): Int { 7 }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.Core",
      items = pkgCore.file.items,
      imports = collectImportNames(pkgCore.file.imports),
      wholeImports = collectWholeImportNames(pkgCore.file.imports)
    )
  )
  val src = "package App\nfunc f(): Int {\n  Std.Core.preludeFn()\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0020"),
    0,
    "Std.Core is the implicit prelude: a qualified reference needs no import"
  )
}

test "local whose field chain spells a package name is not a package reference (#7495)" {
  val pkgRec = parse(
    "package Lib.Shape\npub record Inner {\n  pub Widget: Int\n}\npub record Outer {\n  pub Rest: Inner\n}\n"
  )
  val packages = libRestPackages()
  packages.add(
    ImportedPackage(
      name = "Lib.Shape",
      items = pkgRec.file.items,
      imports = collectImportNames(pkgRec.file.imports),
      wholeImports = collectWholeImportNames(pkgRec.file.imports)
    )
  )
  val src = "package App\nimport Lib.Shape\nfunc f(o: in Outer): Int {\n  val Lib = o\n  Lib.Rest.Widget\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0020"),
    0,
    "a local named `Lib` wins over the unimported package `Lib.Rest`"
  )
}

// The same checks for a three-segment package (`Lib.Net.Rest`): nothing in
// them depends on the package path's length, and these pin that down.
func libNetRestPackages(): List[ImportedPackage] {
  val pkgRest = parse(
    "package Lib.Net.Rest\npub opaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\npub func ping(): Int { 1 }\n"
  )
  val pkgPriv = parse(
    "package Lib.Net.Priv\nopaque type Gadget {\n  name: String\n}\npub func Gadget.create(name: in String): Gadget {\n  Gadget(name = name)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Net.Rest",
      items = pkgRest.file.items,
      imports = collectImportNames(pkgRest.file.imports),
      wholeImports = collectWholeImportNames(pkgRest.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Lib.Net.Priv",
      items = pkgPriv.file.items,
      imports = collectImportNames(pkgPriv.file.imports),
      wholeImports = collectWholeImportNames(pkgPriv.file.imports)
    )
  )
  packages
}

test "unimported three-segment package-qualified references are T0020 (#7495)" {
  val src = "package App\nfunc f(): Int {\n  val w = Lib.Net.Rest.Widget.create(\"x\")\n  Lib.Net.Rest.ping()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libNetRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 2, "each unimported Lib.Net.Rest reference is one T0020")
  assertTrue(diagMessageFor(cr, "T0020").contains("import Lib.Net.Rest"), "T0020 suggests `import Lib.Net.Rest`")
}

test "imported three-segment package-qualified references resolve cleanly (#7495)" {
  val src = "package App\nimport Lib.Net.Rest\nfunc f(): Int {\n  val w = Lib.Net.Rest.Widget.create(\"x\")\n  Lib.Net.Rest.ping()\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libNetRestPackages()), "T0020"),
    0,
    "raw AST: no T0020"
  )
}

test "three-segment package-qualified private type receiver is T0097 (#7499)" {
  val src = "package App\nimport Lib.Net.Priv\nfunc f(): Unit {\n  val g = Lib.Net.Priv.Gadget.create(\"x\")\n}\n"
  val raw = checkWithImportedPackages(parse(src).file, libNetRestPackages())
  assertEqualInt(countDiagCode(raw, "T0097"), 1, "raw AST: exactly one T0097")
  assertEqualInt(countDiagCode(raw, "T0020"), 0, "raw AST: not T0020")
}

// #7499: a `pub func Widget.create(...)` on a package-private `Widget` is not
// callable from another package: the receiver type is not nameable there, so
// the call is T0097 (adding an import cannot fix it), never T0020.
func privateWidgetPackages(): List[ImportedPackage] {
  val pkgPriv = parse(
    "package PkgPriv\nopaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgPriv",
      items = pkgPriv.file.items,
      imports = collectImportNames(pkgPriv.file.imports),
      wholeImports = collectWholeImportNames(pkgPriv.file.imports)
    )
  )
  packages
}

test "package-private type receiver from an importing package is T0097 (#7499)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateWidgetPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "private Widget.create(...) across packages is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type")
  assertTrue(diagMessageFor(cr, "T0097").contains("Widget"), "T0097 names the private type")
}

test "package-private type receiver without the import is still T0097 (#7499)" {
  val src = "package App\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateWidgetPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "private Widget.create(...), unimported: T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "unimported private type: T0097 wins over T0020")
}

test "package-qualified private type receiver is T0097 (#7499)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Unit {\n  val w = PkgPriv.Widget.create(\"x\")\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateWidgetPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "PkgPriv.Widget.create(...) across packages is exactly one T0097")
}

test "two-segment imported qualified references resolve cleanly (#7495)" {
  val src = "package App\nimport Lib.Rest\nfunc f(): Int {\n  val w = Lib.Rest.Widget.create(\"x\")\n  Lib.Rest.ping()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "qualified references into an imported package: no T0020")
}

test "same-package private type receiver resolves cleanly (#7499)" {
  val src = "package App\nopaque type Widget {\n  name: String\n}\npub func Widget.create(name: in String): Widget {\n  Widget(name = name)\n}\nfunc f(): Unit {\n  val w = Widget.create(\"x\")\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "a private type used inside its own package: no diagnostic")
}

// #7548: the #7495/#7499 rules (qualified references need a reachable
// import; a package-private type is T0097 regardless) apply to TYPE
// POSITION the same way they already apply to a qualified expression path
// — a parameter/field/return type, not just a call receiver.
test "unimported package-qualified type in param position is T0020 (#7548)" {
  val src = "package App\nfunc f(w: in Lib.Rest.Widget): Unit {}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Lib.Rest.Widget param type is exactly one T0020")
  val msg = diagMessageFor(cr, "T0020")
  assertTrue(msg.contains("Lib.Rest.Widget"), "T0020 names the qualified type: " + msg)
  assertTrue(msg.contains("import Lib.Rest"), "T0020 suggests the fix: " + msg)
}

test "unimported package-qualified type in return position is T0020 (#7548)" {
  val src = "package App\nfunc f(): Lib.Rest.Widget { panic(\"unreachable\") }\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Lib.Rest.Widget return type is exactly one T0020")
}

test "unimported package-qualified type as a generic type argument is T0020 (#7548)" {
  val src = "package App\nfunc f(xs: in List[Lib.Rest.Widget]): Unit {}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Lib.Rest.Widget generic arg is exactly one T0020")
}

test "imported package-qualified type position resolves cleanly (#7548)" {
  val src = "package App\nimport Lib.Rest\nfunc f(w: in Lib.Rest.Widget): Lib.Rest.Widget { w }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libRestPackages()), "T0020"),
    0,
    "qualified type position into an imported package: no T0020"
  )
}

test "package-qualified type position reachable only transitively is T0020 (#7548, D311)" {
  // A qualified reference names a package the file imports itself (docs/70
  // §4.3): one an import merely imports cannot be named.
  val src = "package App\nimport Lib.Wrap\nfunc f(w: in Lib.Rest.Widget): Unit {}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libRestPackages()), "T0020"),
    1,
    "Lib.Rest is only Lib.Wrap's import: T0020"
  )
}

test "package-qualified Std.Core type position needs no import (#7548)" {
  val pkgCore = parse("package Std.Core\npub record Thing {\n  x: Int\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.Core",
      items = pkgCore.file.items,
      imports = collectImportNames(pkgCore.file.imports),
      wholeImports = collectWholeImportNames(pkgCore.file.imports)
    )
  )
  val src = "package App\nfunc f(t: in Std.Core.Thing): Unit {}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0020"),
    0,
    "Std.Core is the implicit prelude in type position too: no T0020"
  )
}

test "unimported three-segment package-qualified type position is T0020 (#7548)" {
  val src = "package App\nfunc f(w: in Lib.Net.Rest.Widget): Unit {}\n"
  val cr = checkWithImportedPackages(parse(src).file, libNetRestPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "unimported Lib.Net.Rest.Widget type position is exactly one T0020")
  assertTrue(diagMessageFor(cr, "T0020").contains("import Lib.Net.Rest"), "T0020 suggests `import Lib.Net.Rest`")
}

test "imported three-segment package-qualified type position resolves cleanly (#7548)" {
  val src = "package App\nimport Lib.Net.Rest\nfunc f(w: in Lib.Net.Rest.Widget): Unit {}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libNetRestPackages()), "T0020"),
    0,
    "imported three-segment type position: no T0020"
  )
}

// A package-private type used in type position is T0097 (never T0020),
// whether or not its declaring package is imported — mirroring the
// call-receiver rule (#7499) but for a plain type reference. This also
// pins that the checker does not DOUBLE-report: `symbolToType` already
// calls `checkImportedVisibility` for every type this path resolves to.
test "package-qualified private type in type position is exactly one T0097 (#7548)" {
  val src = "package App\nimport PkgPriv\nfunc f(w: in PkgPriv.Widget): Unit {}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateWidgetPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "PkgPriv.Widget in type position is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type")
}

test "package-qualified private type in type position without the import is still T0097 (#7548)" {
  val src = "package App\nfunc f(w: in PkgPriv.Widget): Unit {}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateWidgetPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "unimported PkgPriv.Widget in type position: T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "unimported private type in type position: T0097 wins over T0020")
}

test "same-package type position resolves cleanly (#7548)" {
  val src = "package App\nopaque type Widget {\n  name: String\n}\nfunc f(w: in Widget): Unit {}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "a private type used in its own package's type position: no diagnostic")
}

// #7548: the same rules for PATTERN HEADS — `unionCaseSymbolForScrutinee`'s
// tier A/B qualifier check (#6287 Phase B) validates a qualified pattern
// head STRUCTURALLY against the scrutinee's own union, but `Lyric.Pipeline`
// preloads every stdlib package's signatures whatever the file imports
// (D-progress-1011), so a structural match alone doesn't mean the union's
// own package is reachable. A realistic program can't get a scrutinee of an
// unreachable type without ALSO naming that package somewhere reachable
// (typing the parameter/return that produces it) — so a qualified,
// unimported pattern head fires T0020 both there and in the pattern itself,
// which this pins down as a combined regression (unlike the type-position
// tests above, which isolate a single T0020).
func libRestKindPackages(): List[ImportedPackage] {
  val pkgRest = parse("package Lib.Rest\npub union Kind {\n  case A(x: Int)\n  case B\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Rest",
      items = pkgRest.file.items,
      imports = collectImportNames(pkgRest.file.imports),
      wholeImports = collectWholeImportNames(pkgRest.file.imports)
    )
  )
  packages
}

test "unimported package-qualified pattern head is T0020 (#7548)" {
  val src = "package App\nfunc f(k: in Lib.Rest.Kind): Int {\n  match k {\n    case Lib.Rest.Kind.A(x) -> x\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestKindPackages())
  assertTrue(countDiagCode(cr, "T0020") >= 1, "unimported Lib.Rest.Kind.A pattern head fires T0020")
  val msg = diagMessageFor(cr, "T0020")
  assertTrue(msg.contains("Lib.Rest"), "T0020 names the unreachable package: " + msg)
  assertTrue(msg.contains("import Lib.Rest"), "T0020 suggests the fix: " + msg)
}

test "imported package-qualified pattern head resolves cleanly (#7548)" {
  val src = "package App\nimport Lib.Rest\nfunc f(k: in Lib.Rest.Kind): Int {\n  match k {\n    case Lib.Rest.Kind.A(x) -> x\n    case _ -> 0\n  }\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, libRestKindPackages()), "T0020"),
    0,
    "imported package-qualified pattern head: no T0020"
  )
}

// The isolated pattern-only counterpart: a `pub` wrapper function CAN
// legally return a package-private type with no diagnostic at its own
// declaration OR at a bare (unqualified) call site — visibility is
// enforced at the use site that NAMES the type (docs/01 §3.1) — so
// matching that call's result with an explicitly-qualified pattern head is
// the first point a private union's case gets named, and is where T0097
// must fire.
func privateKindPackages(): List[ImportedPackage] {
  val pkgPriv = parse(
    "package PkgPriv\nunion Kind {\n  case A(x: Int)\n  case B\n}\npub func mkKind(): Kind {\n  Kind.A(x = 1)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgPriv",
      items = pkgPriv.file.items,
      imports = collectImportNames(pkgPriv.file.imports),
      wholeImports = collectWholeImportNames(pkgPriv.file.imports)
    )
  )
  packages
}

test "package-private union case in a qualified pattern head is T0097 (#7548)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Int {\n  match mkKind() {\n    case PkgPriv.Kind.A(x) -> x\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateKindPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "PkgPriv.Kind.A(...) pattern head is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type's case")
  assertTrue(
    diagMessageFor(cr, "T0097").contains("'A'"),
    "T0097 names the private union's case: " + diagMessageFor(cr, "T0097")
  )
}

// #6700 regression guard: the unresolvable-scrutinee fallback (an unknown
// scrutinee, so tier A/B above never runs at all) must still not fire a
// spurious diagnostic from this new check — it is entered only from inside
// the tier A/B success branches.
test "qualified pattern head against an unresolvable scrutinee has no T0020 for the pattern (#7548)" {
  // `undefinedScrutinee` is itself an unknown identifier and fires its OWN
  // (unrelated) T0020 — the point of this test is that the PATTERN doesn't
  // ALSO fire one for `Lib.Rest`, since it never reaches the tier A/B
  // branches this new check lives in.
  val src = "package App\nfunc f(): Int {\n  match undefinedScrutinee {\n    case Lib.Rest.Kind.A(x) -> x\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libRestKindPackages())
  var sawPkgDiag = false
  var i = 0
  while i < cr.diagnostics.count {
    if cr.diagnostics[i].code == "T0020" and cr.diagnostics[i].message.contains("Lib.Rest") {
      sawPkgDiag = true
    }
    i = i + 1
  }
  assertTrue(not sawPkgDiag, "an unresolvable scrutinee never reaches the tier A/B branches this check lives in")
}

// #6700: `unionCaseSymbolForScrutinee`'s fallback (reached when the scrutinee
// type doesn't resolve — here, an unknown identifier types as `TyError`, so
// the DKUnionCase/DKEnumCase scrutinee-based tiers above never fire) must NOT
// treat an already-QUALIFIED pattern head as bare.  `pat2fnExpr` always wraps
// the pattern head as a flat `EPath` regardless of segment count, so before
// this fix the fallback took ONLY the last segment of `PkgA.Ping` (discarding
// the `PkgA` qualifier) and ran it through `checkBareNameAmbiguity`, firing a
// nonsensical T0123 ("'Ping' is ambiguous … qualify the reference, e.g.
// 'PkgA.Ping'") even though the pattern was already qualified exactly that
// way.  A qualified head must fall through unchecked here.
test "qualified pattern head against an unresolvable scrutinee is not T0123 (#6700)" {
  val pkgA = parse("package PkgA\npub union Signal {\n  case Ping(code: Int)\n  case Halt\n}\n")
  val pkgB = parse("package PkgB\npub union Signal {\n  case Ping(label: String)\n  case Halt\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "PkgB",
      items = pkgB.file.items,
      imports = collectImportNames(pkgB.file.imports),
      wholeImports = collectWholeImportNames(pkgB.file.imports)
    )
  )
  val src = "package App\nimport PkgA\nimport PkgB\nfunc f(): Int {\n  match undefinedScrutinee {\n    case PkgA.Ping(n) -> n\n    case _ -> 0\n  }\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, packages), "T0123"),
    0,
    "PkgA.Ping is already qualified — falling through to the unresolvable-scrutinee fallback must not fire T0123 for 'Ping'"
  )
}

// #6838: constructing a union by its TYPE NAME (`DbError(message = "…")`)
// rather than through one of its cases has no constructor. The type checker
// used to accept it silently (the callee `DbError` types as `TyError`, and the
// ECall fallback's `case TyError -> TyError` arm swallowed the call with no
// diagnostic), leaving codegen to either miscompile it to a bogus
// `(DbError)(object)<arg>` conversion (≤0.5.0) or panic with a baffling T0123
// "no function token" at emit time (≥0.6.x, once codegen stopped papering over
// unresolved callees). It is now a clear, early T0125 type error.
test "constructing a union by its type name is a T0125 error (#6838)" {
  val src = "package P\nunion DbError {\n  case OpenFailed(message: String)\n  case ExecFailed(sql: String, message: String)\n}\nfunc f(): DbError { DbError(message = \"x\") }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0125"), "union-by-type-name construction fires T0125")
  assertEqualInt(countDiagCode(cr, "T0123"), 0, "and never the codegen-level T0123")
  val m = diagMessageFor(cr, "T0125")
  assertTrue(Str.contains(m, "OpenFailed"), "T0125 lists the constructible cases: " + m)
  assertTrue(Str.contains(m, "ExecFailed"), "T0125 lists every case: " + m)
}

// The exact #6838 shape: a QUALIFIED, cross-package union-type-name construction
// (`Pkg.DbError(message = "…")`) — the form the cloud-agents project hit at
// scale. Must be the same clear T0125, never the T0123 codegen panic.
test "constructing a qualified cross-package union by its type name is T0125, not T0123 (#6838)" {
  val lib = parse(
    "package Lib\npub union DbError {\n  case OpenFailed(message: String)\n  case ExecFailed(sql: String, message: String)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val src = "package App\nimport Lib\nfunc f(): Lib.DbError { Lib.DbError(message = \"x\") }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0125"), "qualified union-by-type-name construction fires T0125")
  assertEqualInt(countDiagCode(cr, "T0123"), 0, "and never the codegen-level T0123 panic")
}

// Regression guard: constructing an actual union CASE (the correct spelling)
// stays clean — the new T0125 arm runs only after `unionCaseSymbolOf` misses.
test "constructing a real union case is still clean (#6838 guard)" {
  val src = "package P\nunion DbError {\n  case OpenFailed(message: String)\n  case ExecFailed(sql: String, message: String)\n}\nfunc f(): DbError { OpenFailed(message = \"x\") }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "OpenFailed(message = …) is a valid case construction")
}

// The same guard extends to enums: constructing an enum by its type name is
// T0125 too (an enum value is a case, not the type).
test "constructing an enum by its type name is a T0125 error (#6838)" {
  val src = "package P\nenum Color {\n  case Red\n  case Green\n}\nfunc f(): Color { Color(x = 1) }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0125"), "enum-by-type-name construction fires T0125")
}

// ─────────────────────────────────────────────────────────────────────────────
// Record `.copy(field = value)` (docs/01 §2.4): named field arguments only
// (T0127), each a real field (T0101) given at most once (T0127), with a value
// assignable to the field (T0104, as for a constructor argument).  A valid copy has the receiver's type.
// ─────────────────────────────────────────────────────────────────────────────
test "record copy type-checks and has the receiver's type" {
  val src = "package P\nrecord Pt { x: Int; y: Int }\nfunc f(p: in Pt): Pt { p.copy(x = 1) }\n"
  val cr = parseCheck(src)
  assertTrue(cr.diagnostics.count == 0, "valid copy: no diagnostics")
}

test "record copy rejects positional arguments with T0127" {
  val src = "package P\nrecord Pt { x: Int; y: Int }\nfunc f(p: in Pt): Pt { p.copy(1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0127"), "positional copy argument: T0127")
}

test "record copy rejects an unknown field with T0101" {
  val src = "package P\nrecord Pt { x: Int; y: Int }\nfunc f(p: in Pt): Pt { p.copy(z = 1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0101"), "unknown copy field: T0101")
}

test "record copy rejects a repeated field with T0127" {
  val src = "package P\nrecord Pt { x: Int; y: Int }\nfunc f(p: in Pt): Pt { p.copy(x = 1, x = 2) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0127"), "repeated copy field: T0127")
}

test "record copy rejects a mistyped value with T0104" {
  val src = "package P\nrecord Pt { x: Int; y: Int }\nfunc f(p: in Pt): Pt { p.copy(x = \"one\") }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0104"), "mistyped copy value: T0104")
}

test "a user-declared copy method takes precedence over record copy" {
  val src = "package P\nrecord Pt {\n  x: Int\n  func copy(self: in Pt, n: in Int): Int { n }\n}\nfunc f(p: in Pt): Int { p.copy(3) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0127"), "user copy method: no T0127")
}

// ─────────────────────────────────────────────────────────────────────────────
// A generic record constructor whose field initializers leave a type parameter
// unbound takes it from an expected instantiation of the same record (a
// binding annotation), as union-case constructors already did.
// ─────────────────────────────────────────────────────────────────────────────
test "generic record constructor infers a type parameter from the binding annotation" {
  val src = "package P\nrecord Box[A, B] { left: List[A]; right: Option[B] }\nfunc f(xs: in List[Int]): Unit { val _b: Box[Int, String] = Box(left = xs, right = None) }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0110"), "expected type fills B: no T0110")
}

// A qualified function value whose qualifier matches several packages
// (`Lib.Bar`, `Other.Bar`) binds the imported one rather than reporting an
// overload ambiguity (D-progress-963).
test "qualified function value prefers the imported package among same-suffix packages" {
  val libBar = parse("package Lib.Bar\npub func parse(s: in String): Int { 1 }\n")
  val otherBar = parse("package Other.Bar\npub func parse(s: in String): Int { 2 }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Bar",
      items = libBar.file.items,
      imports = collectImportNames(libBar.file.imports),
      wholeImports = collectWholeImportNames(libBar.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Other.Bar",
      items = otherBar.file.items,
      imports = collectImportNames(otherBar.file.imports),
      wholeImports = collectWholeImportNames(otherBar.file.imports)
    )
  )
  val src = "package App\nimport Lib.Bar\nfunc g(): Int {\n  val f: (String) -> Int = Bar.parse\n  f(\"x\")\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(src).file, packages)),
    0,
    "Bar.parse binds Lib.Bar.parse, the imported package"
  )
  val bad = "package App\nimport Lib.Bar\nfunc g(): Unit {\n  val f: String = Bar.parse\n}\n"
  assertTrue(
    diagCount(checkWithImportedPackages(parse(bad).file, packages)) > 0,
    "the qualified value is resolved: a mismatched annotation is reported"
  )
}

// A call through a function value carries out each widening with a
// conversion method (D-progress-964): `.toULong()` for a widening to `ULong`
// (#7805), `.toUInt()` to `UInt` (#7812), and `.toDouble()` for a `Float`
// argument to a `Double` parameter (D155; before that, `Float` had no
// conversion methods and the call was T0043).
test "function-value call converts unsigned and Float widenings" {
  val okU = "package P\npub func g(f: (UInt) -> UInt, b: in Byte): UInt {\n  f(b)\n}\n"
  assertEqualInt(diagCount(parseCheck(okU)), 0, "Byte into a (UInt) -> UInt value widens")
  val okL = "package P\npub func g(f: (ULong) -> ULong, b: in Byte, u: in UInt): ULong {\n  f(b) + f(u)\n}\n"
  assertEqualInt(diagCount(parseCheck(okL)), 0, "Byte and UInt into a (ULong) -> ULong value widen")
  val okF = "package P\npub func g(f: (Double) -> Double, x: in Float): Double {\n  f(x)\n}\n"
  assertEqualInt(diagCount(parseCheck(okF)), 0, "Float into a (Double) -> Double value widens")
  val ok = "package P\npub func g(f: (Long) -> Long, i: in Int): Long {\n  f(i)\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "Int into a (Long) -> Long value still widens")
}

// A function value can stand only for another package's non-generic,
// synchronous function whose parameters are all `in`; anything else is T0128
// instead of reaching the backend as a bare path (D-progress-963).
test "a function value naming an unrepresentable cross-package function is T0128" {
  val lib = parse(
    "package Lib\npub func bump(n: inout Int): Unit { n = n + 1 }\npub async func fetch(s: in String): Int { 1 }\npub func ident[T](x: in T): T { x }\npub func plain(s: in String): Int { 2 }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val inoutSrc = "package App\nimport Lib\nfunc g(): Unit {\n  val f = Lib.bump\n}\n"
  assertTrue(hasDiagCode(checkWithImportedPackages(parse(inoutSrc).file, packages), "T0128"), "inout parameter: T0128")
  val asyncSrc = "package App\nimport Lib\nfunc g(): Unit {\n  val f = Lib.fetch\n}\n"
  assertTrue(hasDiagCode(checkWithImportedPackages(parse(asyncSrc).file, packages), "T0128"), "async function: T0128")
  val genSrc = "package App\nimport Lib\nfunc g(): Unit {\n  val f = Lib.ident\n}\n"
  assertTrue(hasDiagCode(checkWithImportedPackages(parse(genSrc).file, packages), "T0128"), "generic function: T0128")
  val bareSrc = "package App\nimport Lib.{bump}\nfunc g(): Unit {\n  val f = bump\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(bareSrc).file, packages), "T0128"),
    "bare inout reference: T0128"
  )
  val okSrc = "package App\nimport Lib\nfunc g(): Int {\n  val f: (String) -> Int = Lib.plain\n  f(\"x\")\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(okSrc).file, packages)),
    0,
    "plain function value: no diagnostic"
  )
  // A call with explicit type arguments is a call, not a function value.
  val tyAppSrc = "package App\nimport Lib\nfunc g(): Int {\n  Lib.ident[Int](3)\n}\n"
  assertTrue(
    not hasDiagCode(checkWithImportedPackages(parse(tyAppSrc).file, packages), "T0128"),
    "qualified generic call with type arguments: no T0128"
  )
  val bareTyAppSrc = "package App\nimport Lib.{ident}\nfunc g(): Int {\n  ident[Int](3)\n}\n"
  assertTrue(
    not hasDiagCode(checkWithImportedPackages(parse(bareTyAppSrc).file, packages), "T0128"),
    "bare generic call with type arguments: no T0128"
  )
  // Control: the qualified path is really resolved, so a mismatched
  // annotation is reported and the zero-diagnostic case is not vacuous.
  val badSrc = "package App\nimport Lib\nfunc g(): Unit {\n  val f: String = Lib.plain\n}\n"
  assertTrue(
    diagCount(checkWithImportedPackages(parse(badSrc).file, packages)) > 0,
    "mismatched annotation on a qualified function value is reported"
  )
}

// A function value naming an overloaded package function cannot pick an
// overload: T0123, bare and qualified (D-progress-963). The declaration order
// puts the two-parameter overload first so a silent pick of either overload
// would not type-check the annotation by accident.
test "overloaded function value is T0123, bare and qualified" {
  val other = parse(
    "package Ovl.Other\npub func pad(s: in String, n: in Int): String { s }\npub func pad(s: in String): String { s }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Ovl.Other",
      items = other.file.items,
      imports = collectImportNames(other.file.imports),
      wholeImports = collectWholeImportNames(other.file.imports)
    )
  )
  val bareSrc = "package Ovl.App\nimport Ovl.Other.{pad}\nfunc g(): Unit {\n  val f: (String) -> String = pad\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(bareSrc).file, packages), "T0123"),
    "bare overloaded function value: T0123"
  )
  val qualSrc = "package Ovl.App\nimport Ovl.Other\nfunc g(): Unit {\n  val f: (String) -> String = Other.pad\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(qualSrc).file, packages), "T0123"),
    "qualified overloaded function value: T0123"
  )
}

// The forwarding lambda names a parameter type by its bare name only when
// that name denotes the same type at the use site (#7371). An extern type
// (codegen resolves it by bare name) whose name the consumer reuses has no
// faithful spelling: T0128. Without the clash the bare name is used.
test "a function value over an extern type whose name the use site reuses is T0128" {
  val host = parse("package Std.UuidHost\nextern type Uuid = \"System.Guid\"\n")
  val lib = parse("package Lib\npub use Std.UuidHost\npub func show(u: in Uuid): String { \"\" }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.UuidHost",
      items = host.file.items,
      imports = collectImportNames(host.file.imports),
      wholeImports = collectWholeImportNames(host.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports),
      reexports = collectReexportNames(lib.file.imports)
    )
  )
  val clash = "package App\nimport Lib\nrecord Uuid {\n  n: Int\n}\nfunc g(): Unit {\n  val f = Lib.show\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(clash).file, packages), "T0128"),
    "extern parameter type shadowed at the use site: T0128"
  )
  val plain = "package App\nimport Lib\nfunc g(): Unit {\n  val f = Lib.show\n}\n"
  assertTrue(
    not hasDiagCode(checkWithImportedPackages(parse(plain).file, packages), "T0128"),
    "no clash: the bare extern name is used"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// A union- or enum-case pattern must belong to the scrutinee's own type
// (T0129).  `case Some(i)` against an `Int`, or `case Ok(v)` against an
// `Option`, used to type-check and then silently miscompile.
// ─────────────────────────────────────────────────────────────────────────────
test "a constructor pattern with fewer sub-patterns than the case has fields is T0229" {
  val src = "package P\nunion U { case A(n: Int, m: Int); case B }\nfunc f(u: in U): Int { match u { case A(k) -> k; case B -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0229"), "A(k) against a two-field case: T0229")
}

test "a constructor pattern with more sub-patterns than the case has fields is T0229" {
  val src = "package P\nunion U { case A(n: Int); case B }\nfunc f(u: in U): Int { match u { case A(k, j) -> k; case B -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0229"), "A(k, j) against a one-field case: T0229")
}

test "a constructor pattern in a val with fewer sub-patterns than the case has fields is T0229" {
  val src = "package P\nunion U { case A(n: Int, m: Int) }\nfunc f(u: in U): Int {\n  val A(k) = u\n  k\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0229"), "val A(k) against a two-field case: T0229")
}

test "a constructor pattern in a for with fewer sub-patterns than the case has fields is T0229" {
  val src = "package P\nunion U { case A(n: Int, m: Int) }\nfunc f(us: in slice[U]): Int {\n  var t = 0\n  for A(k) in us {\n    t = t + k\n  }\n  t\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0229"), "for A(k) over two-field cases: T0229")
}

test "an enum case written with parentheses and a sub-pattern is T0229" {
  val src = "package P\nenum Color { case Red; case Blue }\nfunc f(c: in Color): Int { match c { case Red(x) -> 1; case Blue -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0229"), "Red(x) against a field-less enum case: T0229")
}

test "a constructor pattern naming every field, with wildcards, is accepted" {
  val src = "package P\nunion U { case A(n: Int, m: Int); case B }\nfunc f(u: in U): Int { match u { case A(k, _) -> k; case B -> 0 } }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0229"), "A(k, _) names both fields")
}

test "a union-case pattern against a primitive scrutinee is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nfunc f(n: in Int): Int { match n { case A(k) -> k; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "A(k) against Int: T0129")
}

test "a bare nullary case pattern against a primitive scrutinee is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nfunc f(n: in Int): Int { match n { case B -> 1; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "B against Int: T0129")
}

test "a case of another union against a union scrutinee is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nunion V { case C(n: Int); case D }\nfunc f(u: in U): Int { match u { case C(k) -> k; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "C(k) against U: T0129")
}

test "a case of the scrutinee's own union is not T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nfunc f(u: in U): Int { match u { case A(k) -> k; case B -> 0 } }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0129"), "own cases: no T0129")
}

// #9024: a constructor pattern whose head is a record (`P(0, b)`) or an unknown name
// bound its names untyped, and a later stage failed on them; it is T0129 now.
test "a record named as a constructor pattern is T0129 with a record-pattern hint" {
  val src = "package P\nrecord R { x: Int; y: Int }\nfunc f(r: in R): Int { match r { case R(0, b) -> b; case R(a, _) -> a } }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0129"), "R(0, b) against R: T0129")
}

test "an unknown name as a constructor pattern against a union is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nfunc f(u: in U): Int { match u { case Nope(k) -> k; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "Nope(k) against U: T0129")
}

// #10417: a case of a union or enum can never match a record or another enum.
test "a union case pattern against a record is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nrecord R { n: Int }\nfunc f(r: in R): Int { match r { case A(k) -> k; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "A(k) against R: T0129")
}

test "a nullary union case pattern against a record is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\nrecord R { n: Int }\nfunc f(r: in R): Int { match r { case B -> 1; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "B against R: T0129")
}

test "a case of another enum is T0129" {
  val src = "package P\nenum E { case X; case Y }\nenum F { case Z }\nfunc f(e: in E): Int { match e { case Z -> 1; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "Z against E: T0129")
}

test "a union case pattern against an interface is T0129" {
  val src = "package P\nunion U { case A(n: Int); case B }\ninterface I { func f(self: in Self): Int }\nfunc g(i: in I): Int { match i { case A(k) -> k; case _ -> 0 } }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0129"), "A(k) against an interface: T0129")
}

test "a range subtype over an alias of a numeric type checks its bounds against it" {
  val ok = "package P\nalias N = Long\nalias M = N\ntype Age = M range 0 ..= 150\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "range over an alias chain: no errors")
  val text = "package P\nalias S = String\ntype Age = S range 0 ..= 150\n"
  assertTrue(hasDiagCode(parseCheck(text), "T0091"), "range over an alias of String: T0091")
}

test "a record pattern and a case of the scrutinee's union are not T0129" {
  val src = "package P\nrecord R { x: Int; y: Int }\nunion U { case A(n: Int); case B }\nfunc f(r: in R): Int { match r { case R { x = 0, y } -> y; case R { x, y = _ } -> x } }\nfunc g(u: in U): Int { match u { case A(k) -> k; case B -> 0 } }\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0129"), "valid record and case patterns: no T0129")
}

// #7119: `reportMissingCtorFields` (#6739/#3156) was only wired into
// `inferConstruction`'s record/opaque paths — `inferUnionCaseConstruction`
// never called it, so a union-case construction omitting a required named
// field from an all-named-args call reached codegen silently (the same
// invalid-IL hazard #6739 fixed for records, left open for unions).
test "union case missing required field emits T0105" {
  val src = "package P\nunion DbError {\n  case ExecFailed(sql: String, message: String)\n}\nfunc f(): DbError { ExecFailed(sql = \"select 1\") }\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0105"), "union case missing required field: T0105")
}

test "union case all required fields supplied is clean" {
  val src = "package P\nunion DbError {\n  case ExecFailed(sql: String, message: String)\n}\nfunc f(): DbError { ExecFailed(sql = \"select 1\", message = \"boom\") }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "union case all fields supplied: no errors")
}

// A positional-arg union case construction is exempt (mirrors the record
// precedent's `hasPositional` guard — mixed positional/named under-application
// is out of scope): `ExecFailed("select 1")` under-applies with a positional
// arg, which should surface as the ordinary arity/type mismatch, not T0105.
test "union case positional construction does not fire T0105" {
  val src = "package P\nunion DbError {\n  case ExecFailed(sql: String, message: String)\n}\nfunc f(): DbError { ExecFailed(\"select 1\") }\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0105"), "union case positional under-application: no T0105")
}

// A bare, no-fields union case reference (a genuinely nullary case, not a
// call) must stay clean — this exercises the same `checkMissingFields = false`
// placeholder-inference path the field-having-case regression guard above
// depends on, just for the case that previously already worked (#6838).
test "nullary union case bare reference is still clean" {
  val src = "package P\nunion DbError {\n  case ConnLost\n  case ExecFailed(sql: String, message: String)\n}\nfunc f(): DbError { ConnLost }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "nullary case bare reference: no errors")
}

// ─────────────────────────────────────────────────────────────────────────────
// Loop labels (#7349): `break`/`continue` must sit in a loop and a label must
// name an enclosing one (T0130); a nested loop may not reuse an enclosing
// loop's label (T0131).  Lambdas and `defer` bodies start with no loops.
// ─────────────────────────────────────────────────────────────────────────────
test "labelled loops parse and resolve" {
  val src = "package P\nfunc f(xs: in List[Int]): Int {\n  var n = 0\n  outer: for x in xs {\n    inner: while n < x {\n      n = n + 1\n      if n > 5 { break outer }\n      if n > 3 { continue inner }\n    }\n    do { break }\n  }\n  n\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "P0050"), "label prefix parses")
  assertTrue(not hasDiagCode(cr, "T0130"), "labels resolve: no T0130")
  assertTrue(not hasDiagCode(cr, "T0131"), "distinct labels: no T0131")
}

test "a break naming no enclosing loop is T0130" {
  val src = "package P\nfunc f(xs: in List[Int]): Unit {\n  outer: for x in xs { }\n  for y in xs { break outer }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0130"), "outer is a sibling, not an enclosing loop")
}

test "a continue with an unknown label is T0130" {
  val src = "package P\nfunc f(xs: in List[Int]): Unit {\n  for y in xs { continue nope }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0130"), "unknown label")
}

test "a break outside any loop is T0130" {
  val src = "package P\nfunc f(n: in Int): Unit {\n  if n > 0 { break }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0130"), "break outside a loop")
}

test "a break in a lambda cannot target the enclosing loop" {
  val src = "package P\nfunc f(xs: in List[Int]): Unit {\n  outer: for x in xs {\n    val g = { () -> break outer }\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0130"), "lambda body starts with no loops")
}

test "a break in a defer body cannot target the enclosing loop" {
  val src = "package P\nfunc f(xs: in List[Int]): Unit {\n  for x in xs {\n    defer { break }\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0130"), "defer body starts with no loops")
}

test "a nested loop reusing an enclosing label is T0131" {
  val src = "package P\nfunc f(xs: in List[Int]): Unit {\n  outer: for x in xs {\n    outer: for y in xs { break outer }\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0131"), "shadowed label")
}

test "sibling loops may share a label" {
  val src = "package P\nfunc f(xs: in List[Int]): Unit {\n  scan: for x in xs { break scan }\n  scan: for y in xs { continue scan }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0131"), "siblings: no T0131")
  assertTrue(not hasDiagCode(cr, "T0130"), "siblings: no T0130")
}

// ─────────────────────────────────────────────────────────────────────────────
// Contract clauses are type-checked (#7228): a requires/ensures/when clause
// and a loop invariant must be Bool (T0132),
// and names inside a clause resolve like the function body's.
// ─────────────────────────────────────────────────────────────────────────────
test "a non-Bool requires clause is T0132" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: x + 1\n{\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0132"), "Int-typed requires")
}

// #8322: a quantifier's body and `where` guard are propositions.
test "a non-Bool quantifier body or where guard is T0132" {
  val lam = "package P\nfunc f(): Unit\n  requires: forall (k: Byte) implies { k == k }\n{\n}\n"
  assertTrue(not hasDiagCode(parseCheck(lam), "T0132"), "implies { k == k } is a Bool block")
  val intBody = "package P\nfunc f(): Unit\n  requires: forall (k: Byte) k + 1u8\n{\n}\n"
  assertTrue(hasDiagCode(parseCheck(intBody), "T0132"), "Byte-typed forall body")
  assertTrue(diagMessagesContain(parseCheck(intBody), "a forall body must be Bool"), "forall body message")
  val existsBody = "package P\nfunc f(): Unit\n  ensures: exists (k: Byte) where k > 0u8 { k }\n{\n}\n"
  assertTrue(hasDiagCode(parseCheck(existsBody), "T0132"), "Byte-typed braced exists body")
  val guard = "package P\nfunc f(): Unit\n  requires: forall (k: Byte) where k + 1u8 implies k == k\n{\n}\n"
  assertTrue(diagMessagesContain(parseCheck(guard), "a forall where guard must be Bool"), "Byte-typed where guard")
  val ok = "package P\nfunc f(): Unit\n  requires: forall (k: Byte) where k > 0u8 implies { k == k } and exists (j: Byte) j == 1u8\n{\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0132"), "Bool bodies and guards")
}

// #8322: a record's or opaque type's invariant conjunct with a quantifier is
// not part of its runtime construction checker, so the checker checks it at
// the clause.
test "a quantified record or opaque invariant conjunct is type-checked" {
  val rec = "package P\nrecord Bag {\n  n: Int\n  invariant: n > 0 and forall (k: Byte) where k > 0u8 { k + 1u8 }\n}\n"
  val cr = parseCheck(rec)
  assertEqualInt(countDiagCode(cr, "T0132"), 1, "the quantified conjunct's Byte body, once")
  assertTrue(diagMessagesContain(cr, "a forall body must be Bool (got Byte)"), "record invariant: forall body message")
  val fieldRef = "package P\nrecord Bag {\n  n: Int\n  invariant: forall (k: Byte) where k > 0u8 { n > 0 }\n}\n"
  assertEqualInt(diagCount(parseCheck(fieldRef)), 0, "a field read by bare name in a quantified conjunct")
  val opq = "package P\nopaque type Box {\n  n: Int\n  invariant: exists (k: Byte) k + 1u8\n}\n"
  assertTrue(diagMessagesContain(parseCheck(opq), "an exists body must be Bool (got Byte)"), "opaque invariant")
  val unknown = "package P\nrecord Bag {\n  n: Int\n  invariant: forall (k: Byte) k == nope\n}\n"
  assertTrue(hasDiagCode(parseCheck(unknown), "T0020"), "an unknown name in a quantified conjunct")
}

test "an ensures clause is checked with result as the return type" {
  val ok = "package P\nfunc f(x: in Int): Int\n  ensures: result >= x\n{\n  x\n}\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0132"), "result >= x is Bool")
  val bad = "package P\nfunc f(x: in Int): String\n  ensures: result\n{\n  \"a\"\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0132"), "String-typed ensures")
}

test "an unknown name in a clause is reported by the type checker" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: x > nope\n{\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0020"), "nope is unknown")
}

test "a mismatched comparison in a clause is reported" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: x == \"a\"\n{\n  x\n}\n"
  assertTrue(diagCount(parseCheck(src)) > 0, "Int == String")
}

test "a non-Bool loop invariant is T0132" {
  val src = "package P\nfunc f(n: in Int): Int {\n  var i = 0\n  while i < n\n    invariant: i\n  {\n    i = i + 1\n  }\n  i\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0132"), "Int-typed invariant")
}

test "old() and quantifiers in clauses type-check" {
  val src = "package P\nfunc f(xs: inout List[Int]): Unit\n  ensures: xs.count == old(xs.count) + 1\n  ensures: forall (i: Int) where i >= 0 and i < xs.count { xs[i] >= 0 }\n{\n  xs.add(0)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0132"), "well-typed old/forall clauses")
}

// `old(...)` is valid only in an `ensures:` clause (T0080, #7731,
// docs/08-contract-semantics.md §3, §4.4).
test "old() in a function ensures clause is accepted" {
  val src = "package P\nfunc bump(x: inout Int): Unit\n  ensures: x == old(x) + 1\n{\n  x = x + 1\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(not hasDiagCode(parseCheck(src), "T0080"), "ensures is old()'s home")
}

test "old() inside a quantifier inside ensures is accepted" {
  val src = "package P\nfunc f(xs: inout List[Int]): Unit\n  ensures: forall (i: Int) where i >= 0 and i < old(xs.count) { xs[i] >= 0 }\n{\n  xs.add(0)\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(not hasDiagCode(parseCheck(src), "T0080"), "a quantifier inside ensures stays in ensures")
}

test "old() inside a lambda inside ensures is accepted" {
  val src = "package P\nfunc apply(g: in (Int) -> Int): Int { g(0) }\nfunc f(x: in Int): Int\n  ensures: result == apply({ y: Int -> y + old(x) })\n{\n  x\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(not hasDiagCode(parseCheck(src), "T0080"), "a lambda inside ensures stays in ensures")
}

test "old() in method, interface, protected and aspect ensures is accepted" {
  val src = "package P\n" +
    "record Ctr {\n  n: Int\n  func next(k: in Int): Int\n    ensures: result == old(k) + 1\n  {\n    k + 1\n  }\n}\n" +
    "pub interface Stepper {\n  func step(x: in Int): Int\n    ensures: result > old(x)\n}\n" +
    "protected type Acc {\n  var total: Int = 0\n  entry add(d: in Int): Int\n    ensures: result == old(d)\n  {\n    total = total + d\n    d\n  }\n}\n" +
    "aspect Keep {\n  matches: name like \"keep*\"\n  ensures: args.v == old(args.v)\n  around(args) -> ret {\n    ret = proceed(args)\n  }\n}\n" +
    "func keepOne(v: in Int): Int { v }\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertEqualInt(countDiagCode(parseCheck(src), "T0080"), 0, "every ensures: form admits old()")
}

test "old() in a function body is T0080" {
  val src = "package P\nfunc f(x: in Int): Int {\n  old(x)\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "body old()")
  assertTrue(diagMessagesContain(cr, "not in a function body"), "the message names the position")
}

test "old() in an expression-bodied function and a lambda is T0080" {
  val src = "package P\nfunc f(x: in Int): Int = old(x)\nfunc g(x: in Int): Int {\n  val h = { y: Int -> y + old(x) }\n  h(1)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0080"), 2, "expression body and lambda body")
}

test "old() in a requires clause is T0080" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: old(x) > 0\n{\n  x\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "requires old()")
  assertTrue(diagMessagesContain(cr, "`requires:` clause"), "names requires:")
}

test "old() inside a quantifier inside requires is T0080" {
  val src = "package P\nfunc f(xs: in List[Int]): Int\n  requires: forall (i: Int) where i >= 0 and i < xs.count { xs[i] >= old(xs[0]) }\n{\n  0\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0080"), "requires quantifier old()")
}

test "old() in a loop invariant is T0080" {
  val src = "package P\nfunc f(n: in Int): Int {\n  var i = 0\n  while i < n\n    invariant: i >= old(n) - n\n  {\n    i = i + 1\n  }\n  i\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "loop invariant old()")
  assertTrue(diagMessagesContain(cr, "loop `invariant:`"), "names the loop invariant")
}

test "old() in a type invariant is T0080" {
  val src = "package P\nrecord R {\n  x: Int\n  invariant: x >= old(x)\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "record invariant old()")
  assertTrue(diagMessagesContain(cr, "type `invariant:`"), "names the type invariant")
}

test "old() in a when barrier and an entry body is T0080" {
  val src = "package P\nprotected type Slot {\n  var full: Bool = false\n  entry put(x: in Int): Unit\n    when: not old(full)\n  {\n    full = old(full)\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0080"), 2, "barrier and entry body")
  assertTrue(diagMessagesContain(cr, "`when:` barrier"), "names the barrier")
}

test "old() in an aspect requires clause and around body is T0080" {
  val src = "package P\naspect Guard {\n  matches: name like \"g*\"\n  requires: old(args.v) > 0\n  around(args) -> ret {\n    val o = old(1)\n    ret = proceed(args)\n  }\n}\nfunc gOne(v: in Int): Int { v }\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0080"), 2, "aspect requires and around body")
}

test "old() in a module val, a field default, a parameter default and a test is T0080" {
  val src = "package P\nval k = old(1)\nrecord R {\n  x: Int = old(0)\n}\nfunc f(y: in Int = old(3)): Int { y }\ntest \"t\" {\n  val z = old(2)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0080"), 4, "val, field default, parameter default and test body")
  assertTrue(diagMessagesContain(cr, "a field default"), "names the field default")
}

test "nested old(old(x)) is T0080" {
  val src = "package P\nfunc bump(x: inout Int): Unit\n  ensures: x == old(old(x)) + 1\n{\n  x = x + 1\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0080"), 1, "one nested old")
  assertTrue(diagMessagesContain(cr, "nested inside another"), "names the nesting")
}

test "result inside old() is T0080" {
  val src = "package P\nfunc f(x: in Int): Int\n  ensures: old(result) == x\n{\n  x\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "old(result)")
  assertTrue(diagMessagesContain(cr, "`result` cannot appear inside"), "names result")
}

// #7749 review: extern and wire members carry expression positions too.
test "old() in an extern func parameter default is T0080" {
  val src = "package P\nextern func f(x: Int = old(1)): Int = \"f\"\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(hasDiagCode(parseCheck(src), "T0080"), "extern func parameter default")
}

test "old() in an extern package opaque field default and invariant is T0080" {
  val src = "package P\n\nextern package Host.X {\n  pub opaque type Bar {\n    x: Int = old(1)\n    invariant: x > old(0)\n  }\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertEqualInt(countDiagCode(parseCheck(src), "T0080"), 2, "opaque field default and invariant")
}

test "old() in an extern package range subtype bound is T0080" {
  val src = "package P\n\nextern package Host.X {\n  pub type Age = Int range 0 ..= old(150)\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(hasDiagCode(parseCheck(src), "T0080"), "extern range bound")
}

test "old() in a wire include adjustment is T0080" {
  val src = "package P\n\nwire W {\n  include Some.Template {\n    someName = old(1)\n  }\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(hasDiagCode(parseCheck(src), "T0080"), "include adjustment")
}

test "old() in a loop invariant inside an ensures lambda is T0080" {
  val src = "package P\nfunc apply(g: in (Int) -> Int): Int { g(0) }\nfunc f(x: in Int): Int\n  ensures: result == apply({ y: Int ->\n    var i = 0\n    while i < y\n      invariant: i >= old(x) - x\n    {\n      i = i + 1\n    }\n    i\n  })\n{\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0080"), "a loop invariant never admits old(), even inside ensures")
}

// #7749 second review: aspect config blocks, type annotations and patterns.
test "old() in an aspect config default is T0080" {
  val src = "package P\n\naspect Tap {\n  config {\n    timeoutMs: Int = old(5000)\n  }\n  matches: name like \"run*\"\n  around(call) -> ret {\n    ret = call.proceed()\n  }\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "aspect config default")
  assertTrue(diagMessagesContain(cr, "config field default"), "names the config default")
}

test "old() in a range refinement of a parameter type is T0080" {
  val src = "package P\nfunc f(a: in Int range 0 ..= old(150)): Int {\n  a\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "refinement bound in a parameter type")
  assertTrue(diagMessagesContain(cr, "type annotation"), "names the type annotation")
}

test "old() in a range pattern is T0080" {
  val src = "package P\nfunc f(n: in Int): Int {\n  match n {\n    case 0 ..= old(10) -> 1\n    case _ -> 0\n  }\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0080"), "range pattern bound")
  assertTrue(diagMessagesContain(cr, "a pattern"), "names the pattern")
}

test "old() in a quantifier binder's refinement inside ensures is T0080" {
  val src = "package P\nfunc f(xs: inout List[Int]): Unit\n  ensures: forall (i: Int range 0 ..= old(3)) { i >= 0 }\n{\n  xs.add(0)\n}\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  assertTrue(hasDiagCode(parseCheck(src), "T0080"), "types never admit old(), even in ensures")
}

// #7756: a module-level `val`'s pattern is an expression position too, like
// a local `val`'s.
test "old() in a module val tuple pattern's range bound is T0080 (#7756)" {
  val src = "package P\nval (a, 0 ..= old(9)) = (1, 2)\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0080"), 1, "range pattern bound in a module val")
  assertTrue(diagMessagesContain(cr, "a pattern"), "names the pattern")
}

test "old() in a module val type-test pattern's refinement is T0080 (#7756)" {
  val src = "package P\nval n is Int range 0 ..= old(9) = 3\n"
  assertEqualInt(parse(src).diagnostics.count, 0, "parses cleanly")
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0080"), 1, "refinement bound in a module val pattern")
  assertTrue(diagMessagesContain(cr, "type annotation"), "names the type annotation")
}

// #7756: the types of a `raises:` clause are type positions.  The parser
// never produces `CCRaises` (D007 dropped `raises:`; the grammar keeps it
// reserved), so the clause is built directly on a parsed function.
test "old() in a raises: clause type is T0080 (#7756)" {
  val tySrc = "package P\nval v: Int range 0 ..= old(9) = 0\n"
  val raisedTy = match parse(tySrc).file.items[0].kind { case IVal(vd) -> vd.ty; case _ -> None }
  val fnSrc = "package P\nfunc f(): Unit {\n}\n"
  val pf = parse(fnSrc).file
  assertEqualInt(countDiagCode(check(pf), "T0080"), 0, "control: no raises clause")
  val it = pf.items[0]
  match it.kind {
    case IFunc(fn) -> match raisedTy {
      case Some(te) -> {
        val types: List[TypeExpr] = newList()
        types.add(te)
        val cs: List[ContractClause] = newList()
        cs.add(CCRaises(types = types, span = fn.span))
        val withRaises = FunctionDecl(
          docComments = fn.docComments,
          annotations = fn.annotations,
          visibility = fn.visibility,
          isAsync = fn.isAsync,
          name = fn.name,
          generics = fn.generics,
          params = fn.params,
          ret = fn.ret,
          whereClause = fn.whereClause,
          contracts = cs,
          body = fn.body,
          span = fn.span
        )
        val items: List[Item] = newList()
        items.add(
          Item(
            docComments = it.docComments,
            annotations = it.annotations,
            visibility = it.visibility,
            kind = IFunc(decl = withRaises),
            span = it.span
          )
        )
        val file = SourceFile(
          moduleDoc = pf.moduleDoc,
          files = pf.files,
          fileAnnotations = pf.fileAnnotations,
          packageDecl = pf.packageDecl,
          imports = pf.imports,
          items = items,
          span = pf.span
        )
        val cr = check(file)
        assertEqualInt(countDiagCode(cr, "T0080"), 1, "refinement bound in a raises: type")
        assertTrue(diagMessagesContain(cr, "type annotation"), "names the type annotation")
      }
      case None -> assertTrue(false, "the val's type annotation parsed")
    }
    case _ -> assertTrue(false, "the function parsed")
  }
}

// A contract clause or loop invariant may call only @pure functions (T0133,
// #7228, language reference §6.3).
test "a clause calling a non-@pure function is T0133" {
  val src = "package P\nfunc check(x: in Int): Bool { x > 0 }\nfunc f(x: in Int): Int\n  requires: check(x)\n{\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0133"), "check is not @pure")
}

test "a clause calling a @pure function is accepted" {
  val src = "package P\n@pure\nfunc check(x: in Int): Bool { x > 0 }\nfunc f(x: in Int): Int\n  requires: check(x)\n  ensures: check(result)\n{\n  x\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0133"), "check is @pure")
}

test "a non-@pure call in the body is not T0133" {
  val src = "package P\nfunc check(x: in Int): Bool { x > 0 }\nfunc f(x: in Int): Bool\n  requires: x > 0\n{\n  check(x)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0133"), "body calls are unrestricted")
}

test "a loop invariant calling a non-@pure function is T0133" {
  val src = "package P\nfunc ok(i: in Int): Bool { i >= 0 }\nfunc f(n: in Int): Int {\n  var i = 0\n  while i < n\n    invariant: ok(i)\n  {\n    i = i + 1\n  }\n  i\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0133"), "invariant calls ok")
}

test "a clause calling a @pure record method is accepted (#7383)" {
  val src = "package P\nrecord Box {\n  v: Int\n  @pure\n  func positive(self: in Box): Bool { self.v > 0 }\n}\nfunc f(b: in Box): Int\n  requires: b.positive()\n{\n  b.v\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0133"), "positive is @pure")
}

test "a clause calling a non-@pure record method is T0133 (#7383)" {
  val src = "package P\nrecord Box {\n  v: Int\n  func positive(self: in Box): Bool { self.v > 0 }\n}\nfunc f(b: in Box): Int\n  requires: b.positive()\n{\n  b.v\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0133"), "positive is not @pure")
}

test "a clause calling a @pure impl method is accepted (#7383)" {
  val src = "package P\nrecord Box {\n  v: Int\n}\ninterface Signed {\n  func positive(): Bool\n}\nimpl Signed for Box {\n  @pure\n  func positive(): Bool { self.v > 0 }\n}\nfunc f(b: in Box): Int\n  requires: b.positive()\n{\n  b.v\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0133"), "the impl method is @pure")
}

test "a clause calling a @pure interface method is accepted (#7410)" {
  val pureSrc = "package P\ninterface Signed {\n  @pure\n  func positive(): Bool\n}\nfunc f(s: in Signed): Int\n  requires: s.positive()\n{\n  1\n}\n"
  assertTrue(not hasDiagCode(parseCheck(pureSrc), "T0133"), "a @pure interface method is callable in a clause")
  val impureSrc = "package P\ninterface Signed {\n  func positive(): Bool\n}\nfunc f(s: in Signed): Int\n  requires: s.positive()\n{\n  1\n}\n"
  assertTrue(hasDiagCode(parseCheck(impureSrc), "T0133"), "an interface method without @pure is still T0133")
}

test "an interface clause's self call and bare call bind to the interface method (#10566)" {
  val head = "package P\n@pure\nfunc limit(): Int { 0 }\ninterface L {\n"
  val tail = "  func limit(self: in Self): Int\n  func get(self: in Self): Int\n    ensures: result >= "
  val bare = head + tail + "limit()\n}\n"
  val viaSelf = head + tail + "self.limit()\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bare), "T0133"), 1, "a bare call is the method, not the @pure free function")
  assertEqualInt(countDiagCode(parseCheck(viaSelf), "T0133"), 1, "self.limit() is the same call")
  val pureBare = head + "  @pure\n" + tail + "limit()\n}\n"
  assertEqualInt(diagCount(parseCheck(pureBare)), 0, "a @pure interface method is accepted")
}

test "an impl of a @pure interface method must be @pure (#7410)" {
  val bad = "package P\nrecord Box {\n  v: Int\n}\ninterface Signed {\n  @pure\n  func positive(): Bool\n}\nimpl Signed for Box {\n  func positive(): Bool { self.v > 0 }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bad), "T0192"), 1, "an impure impl is T0192")
  val good = "package P\nrecord Box {\n  v: Int\n}\ninterface Signed {\n  @pure\n  func positive(): Bool\n}\nimpl Signed for Box {\n  @pure\n  func positive(): Bool { self.v > 0 }\n}\n"
  assertEqualInt(diagCount(parseCheck(good)), 0, "a @pure impl is accepted")
  val plain = "package P\nrecord Box {\n  v: Int\n}\ninterface Signed {\n  func positive(): Bool\n}\nimpl Signed for Box {\n  func positive(): Bool { self.v > 0 }\n}\n"
  assertEqualInt(diagCount(parseCheck(plain)), 0, "an interface without @pure imposes nothing")
}

test "an async or method-generic protected func is T0135 (#7384)" {
  val asyncSrc = "package P\nprotected type C {\n  var n: Int = 0\n  async func get(): Int {\n    n\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(asyncSrc), "T0135"), "async func")
  val genSrc = "package P\nprotected type C {\n  var n: Int = 0\n  func pick[T](a: in T): T {\n    a\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(genSrc), "T0135"), "method-generic func")
  val okSrc = "package P\nprotected type C {\n  var n: Int = 0\n  func get(): Int {\n    n\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(okSrc), "T0135"), "a plain func is accepted")
}

// #7457: an impl method on a protected type becomes one of the type's locked
// members, so it sees the fields like an entry does and inherits the
// protected-func shape rules; shapes the move cannot represent are T0136.
test "an impl method on a protected type sees the type's fields (#7457)" {
  val src = "package P\ninterface Counter {\n  func bump(by: in Int): Int\n  func current(): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nimpl Counter for C {\n  func bump(by: in Int): Int {\n    n = n + by\n    n\n  }\n  func current(): Int {\n    self.n\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0020"), "bare and self. field references resolve")
  assertTrue(not hasDiagCode(cr, "T0136"), "a non-clashing impl is accepted")
}

test "an impl method that clashes with a protected member is T0136 (#7457)" {
  val src = "package P\ninterface Store {\n  func get(): Int\n}\nprotected type C {\n  var n: Int = 0\n  func get(): Int {\n    n\n  }\n}\nimpl Store for C {\n  func get(): Int {\n    self.get()\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0136"), "impl get clashes with the member get")
}

test "two impls for a protected type with a shared method name are T0136 (#7547)" {
  val src = "package P\ninterface Reader {\n  func get(): Int\n}\ninterface Source {\n  func get(): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nimpl Reader for C {\n  func get(): Int {\n    n\n  }\n}\nimpl Source for C {\n  func get(): Int {\n    n + 1\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0136"), "Source.get clashes with Reader.get")
  val okSrc = "package P\ninterface Reader {\n  func get(): Int\n}\ninterface Source {\n  func next(): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nimpl Reader for C {\n  func get(): Int {\n    n\n  }\n}\nimpl Source for C {\n  func next(): Int {\n    n + 1\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(okSrc), "T0136"), "disjoint method names are accepted")
}

// #7550: `Self` in an impl method signature on a protected type is accepted
// — the contract elaborator keeps `Self` in the moved entry's signature
// unsubstituted, so MSIL/JVM erase it to `object`/`Object` exactly as they
// erase the interface slot; no T0136 rejection is needed.  (Previously
// rejected; see the removed test this replaces.)
test "Self in an impl method signature on a protected type is accepted (#7550)" {
  val topSrc = "package P\ninterface M {\n  func merge(other: in Self): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nimpl M for C {\n  func merge(other: in Self): Int {\n    n\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(topSrc), "T0136"), "Self parameter")
  val retSrc = "package P\ninterface M2 {\n  func fresh(): Self\n}\nprotected type C2 {\n  var n: Int = 0\n}\nimpl M2 for C2 {\n  func fresh(): Self {\n    self\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(retSrc), "T0136"), "Self return")
  val nestedSrc = "package P\nimport Std.Collections\ninterface M3 {\n  func pool(): List[Self]\n}\nprotected type C3 {\n  var n: Int = 0\n}\nimpl M3 for C3 {\n  func pool(): List[Self] {\n    newList()\n  }\n}\n"
  val nestedCr = parseCheck(nestedSrc)
  assertTrue(not hasDiagCode(nestedCr, "T0136"), "Self nested in a return type is not T0136")
  assertTrue(hasDiagCode(nestedCr, "T0236"), "it is T0236, at the interface (D1488)")
}

// T0236 (D1488): `Self` nested in a type argument of an interface method's parameter or result, at any depth, is rejected at the interface
// declaration, once, whatever the impls are; a bare `Self` is accepted.
test "Self nested in a type argument of an interface method is T0236 (D1488)" {
  val head = "package P\nimport Std.Collections\n"
  val listRet = head + "interface S1 {\n  func snapshot(): List[Self]\n}\n"
  val listRetCr = parseCheck(listRet)
  assertTrue(hasDiagCode(listRetCr, "T0236"), "List[Self] as a result")
  var n = 0
  for d in listRetCr.diagnostics {
    if d.code == "T0236" {
      n = n + 1
    }
  }
  assertTrue(n == 1, "reported once, at the interface method")
  val mapParam = head + "interface S2 {\n  func put(m: in Map[String, Self]): Int\n}\n"
  assertTrue(hasDiagCode(parseCheck(mapParam), "T0236"), "Map[String, Self] as a parameter")
  val optRet = head + "interface S3 {\n  func next(): Option[Self]\n}\n"
  assertTrue(hasDiagCode(parseCheck(optRet), "T0236"), "Option[Self] as a result")
  val deep = head + "interface S4 {\n  func pairs(): List[Option[Self]]\n}\n"
  assertTrue(hasDiagCode(parseCheck(deep), "T0236"), "Self at depth two")
  val withImpl = head +
    "interface S5 {\n  func snapshot(): List[Self]\n}\nrecord R {\n  n: Int\n}\nimpl S5 for R {\n  func snapshot(): List[Self] {\n    newList()\n  }\n}\n"
  var m = 0
  for d in parseCheck(withImpl).diagnostics {
    if d.code == "T0236" {
      m = m + 1
    }
  }
  assertTrue(m == 1, "an impl of the interface adds no second T0236")
  val bare = head + "interface S6 {\n  func merge(other: in Self): Self\n  func ok(): List[Int]\n}\n"
  assertTrue(not hasDiagCode(parseCheck(bare), "T0236"), "a bare Self parameter and result are accepted")
}

test "an impl for an alias of a protected type is T0136 (#7547)" {
  val src = "package P\ninterface Store {\n  func size(): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nalias D = C\nimpl Store for D {\n  func size(): Int {\n    n\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0136"), "the target must name C directly")
}

test "an impl for a generic protected type is T0136 (#7457)" {
  val src = "package P\ninterface Store {\n  func size(): Int\n}\nprotected type C[T] {\n  var n: Int = 0\n}\nimpl[T] Store for C[T] {\n  func size(): Int {\n    n\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0136"), "generic protected target")
}

test "an impl for a generic record has its type parameters in scope (#7704)" {
  val src = "package P\ninterface Counted {\n  func countWith(extra: in Int): Int\n}\ninterface Pick {\n  func pick(other: in Self): Self\n  func twice(other: in Self): Self\n}\nrecord Box[T] {\n  value: T\n}\nimpl[T] Counted for Box[T] {\n  func countWith(extra: in Int): Int {\n    val y: T = self.value\n    var z: T = y\n    z = value\n    extra\n  }\n}\nimpl[T] Pick for Box[T] {\n  func pick(other: in Self): Self {\n    val v: T = other.value\n    Box(value = v)\n  }\n  func twice(other: in Self): Self {\n    pick(other)\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0010"), "T resolves in the impl target and bodies")
  assertTrue(not hasDiagCode(cr, "T0145"), "impl[T] ... for Box[T] is well-formed")
  assertTrue(not hasDiagCode(cr, "T0106"), "Self parameter conforms")
  assertTrue(not hasDiagCode(cr, "T0107"), "Self return conforms")
}

test "an impl whose target arguments are not its own type parameters is T0145 (#7704)" {
  val iface = "package P\ninterface Counted {\n  func size(): Int\n}\nrecord Box[T] {\n  value: T\n}\nrecord Two[A, B] {\n  a: A\n  b: B\n}\n"
  val concrete = iface + "impl Counted for Box[Int] {\n  func size(): Int = 1\n}\n"
  assertTrue(hasDiagCode(parseCheck(concrete), "T0145"), "a concrete instantiation")
  val repeated = iface + "impl[T] Counted for Two[T, T] {\n  func size(): Int = 2\n}\n"
  assertTrue(hasDiagCode(parseCheck(repeated), "T0145"), "a parameter named twice")
  val unused = iface + "impl[T, U] Counted for Box[T] {\n  func size(): Int = 1\n}\n"
  assertTrue(hasDiagCode(parseCheck(unused), "T0145"), "an impl parameter the target never names")
  val swapped = iface + "impl[A, B] Counted for Two[B, A] {\n  func size(): Int = 2\n}\n"
  assertTrue(not hasDiagCode(parseCheck(swapped), "T0145"), "parameters in any order")
}

test "an async protected func with a when: barrier is T0135, so the native lowering never sees one (#9588)" {
  val src = "package P\nprotected type C {\n  var n: Int = 0\n  async func get(): Int when: n > 0 {\n    n\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0135"), "async func with a barrier")
}

test "an async impl method on a protected type is T0135 (#7457)" {
  val src = "package P\ninterface Store {\n  async func size(): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nimpl Store for C {\n  async func size(): Int {\n    n\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0135"), "async impl method runs under the lock")
}

test "an impl for a record is not subject to the protected rules (#7457)" {
  val src = "package P\ninterface Store {\n  func get(): Int\n}\nrecord R {\n  n: Int\n}\nimpl Store for R {\n  func get(): Int {\n    n\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(not hasDiagCode(cr, "T0136"), "record target")
  assertTrue(not hasDiagCode(cr, "T0135"), "record target")
}

// #7626/#7627: no backend can compile a non-protected impl target that
// declares the same method name reachable twice directly on it — MSIL/JVM
// both fail codegen with a duplicate-member error, and native (#7600) has
// no ambiguity diagnostic to fall back on. This generalizes the T0136
// "duplicate method name on a shared target" detection (protected types)
// to every other impl target under a new code, T0139.
test "a record's own-body method and a same-named impl method are T0139 (#7626)" {
  val src = "package P\ninterface Shape {\n  func area(): Int\n}\nrecord Square {\n  side: Int\n  func area(): Int {\n    self.side + 1\n  }\n}\nimpl Shape for Square {\n  func area(): Int {\n    100\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0139"), "impl area() clashes with the record's own area()")
}

test "two impls for a record with a shared method name are T0139 (#7627)" {
  val src = "package P\ninterface Shape {\n  func area(): Int\n}\ninterface Other {\n  func area(): Int\n}\nrecord Square {\n  side: Int\n}\nimpl Shape for Square {\n  func area(): Int {\n    self.side * self.side\n  }\n}\nimpl Other for Square {\n  func area(): Int {\n    100\n  }\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0139"), "Other.area clashes with Shape.area")
}

test "an impl method with a distinct name from the record's own methods and other impls is accepted" {
  val src = "package P\ninterface Shape {\n  func area(): Int\n}\ninterface Other {\n  func perimeter(): Int\n}\nrecord Square {\n  side: Int\n  func label(): String {\n    \"square\"\n  }\n}\nimpl Shape for Square {\n  func area(): Int {\n    self.side * self.side\n  }\n}\nimpl Other for Square {\n  func perimeter(): Int {\n    self.side * 4\n  }\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0139"), "distinct names never clash")
}

// #7508: a non-`Std.*` package cannot redeclare one of the true
// language-builtin names (`println`, `toString`, `panic`, `assert`,
// `default`, `expect`, `format1`-`format4`, `hashCode`,
// `__lyric_protected_wait`/`__lyric_protected_notify`) — every backend's
// `lowerBuiltinOrStaticCall{Msil,}`/`lowerCallEx` dispatcher intercepts
// these names unconditionally, so a same-named user declaration would be
// silently uncallable rather than genuinely shadowing the builtin.
test "a non-Std package declaring 'println' is T0140" {
  val src = "package P\nfunc println(n: in Int): Unit {\n  ()\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0140"), "println is a reserved built-in name")
}

test "a non-Std package declaring 'toString' is T0140" {
  val src = "package P\nfunc toString(n: in Int): String {\n  \"n\"\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0140"), "toString is a reserved built-in name")
}

test "a non-Std package declaring 'hashCode' is T0140" {
  val src = "package P\nfunc hashCode(n: in Int): Int {\n  n\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0140"), "hashCode is a reserved built-in name")
}

test "a non-Std package declaring an extern func named like a built-in is T0140 (#7682)" {
  val src = "package P\nextern func println(s: String): Unit = \"puts\"\n" +
    "extern func toString(n: Int): String = \"ts\"\nextern func hashCode(n: Int): Int = \"hc\"\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0140"), 3, "each reserved extern func is T0140")
  val ok = "package P\nextern func putsLine(s: String): Unit = \"puts\"\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0140"), "an ordinary extern func name is accepted")
}

test "every codegen builtin name is a reserved built-in name (#7682)" {
  val names = ["println", "print", "toString", "format1", "format2", "format3", "format4"]
  for n in names {
    val src = "package P\nfunc " + n + "(n: in Int): Int {\n  n\n}\n"
    assertTrue(hasDiagCode(parseCheck(src), "T0140"), n + " is reserved")
  }
}

test "a Std.* package may declare a reserved name" {
  val src = "package Std.Foo\npub func println(s: in String): Unit {\n  ()\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0140"), "Std.* keeps the isCodegenBuiltinName-style exemption")
}

test "a non-Std package declaring a stdlib-kernel name like 'newList' is accepted (not reserved)" {
  val src = "package P\nfunc newList(n: in Int): Int {\n  n\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0140"), "newList is not a reserved language builtin")
}

test "protected types still report the clash as T0136, not T0139 (#7626/#7627)" {
  val ownSrc = "package P\ninterface Store {\n  func get(): Int\n}\nprotected type C {\n  var n: Int = 0\n  func get(): Int {\n    n\n  }\n}\nimpl Store for C {\n  func get(): Int {\n    self.get()\n  }\n}\n"
  val ownCr = parseCheck(ownSrc)
  assertTrue(hasDiagCode(ownCr, "T0136"), "protected own-member clash is still T0136")
  assertTrue(not hasDiagCode(ownCr, "T0139"), "not double-reported as T0139")
  val twoImplSrc = "package P\ninterface Reader {\n  func get(): Int\n}\ninterface Source {\n  func get(): Int\n}\nprotected type C {\n  var n: Int = 0\n}\nimpl Reader for C {\n  func get(): Int {\n    n\n  }\n}\nimpl Source for C {\n  func get(): Int {\n    n + 1\n  }\n}\n"
  val twoImplCr = parseCheck(twoImplSrc)
  assertTrue(hasDiagCode(twoImplCr, "T0136"), "protected two-impl clash is still T0136")
  assertTrue(not hasDiagCode(twoImplCr, "T0139"), "not double-reported as T0139")
}

// #10512: impl targets are compared by type, not by simple name.
test "a local type and another package's type of the same name are two impl targets" {
  val pr = parse("package Al.Lib\npub record Tag { pub label: String }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Al.Lib",
      items = pr.file.items,
      imports = collectImportNames(pr.file.imports),
      wholeImports = collectWholeImportNames(pr.file.imports)
    )
  )
  val app = parse(
    "package App\nimport Al.Lib\nrecord Tag { n: Int }\ninterface Greeter { func greet(): String }\nimpl Greeter for Al.Lib.Tag { func greet(): String = self.label }\nimpl Greeter for Tag { func greet(): String = toString(self.n) }\n"
  )
  val ds = checkWithImportedPackages(app.file, packages).diagnostics
  assertEqualInt(countCodeIn(ds, "T0139"), 0, "two different types")
}

test "a free function sharing an impl method's name is accepted (T0139 targets impl/own-body clashes only)" {
  val src = "package P\ninterface Shape {\n  func area(): Int\n}\nrecord Square {\n  side: Int\n}\nimpl Shape for Square {\n  func area(): Int {\n    self.side * self.side\n  }\n}\nfunc area(x: in Int): Int {\n  x + 3\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0139"), "a free function is not a member of Square")
}

test "built-in members in a clause are not calls to check" {
  val src = "package P\nfunc f(xs: in List[Int], s: in String): Int\n  requires: xs.count > 0 and s.length > 0\n{\n  xs[0]\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0133"), "count/length")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7335: the documented `String` host-method surface (docs/01 §12.1) types
// as a real `TyFunction`, not the `TyError` every one of these fell through
// to before. `TyError` unifies with everything, so a call through one of
// these methods used to hide every downstream type error (the repro below).
// ─────────────────────────────────────────────────────────────────────────────
test "#7335 repro: substring result feeds indexOf, whose Int/Option mismatch is now caught" {
  // No `import Std.String`, so `.indexOf` keeps the raw `Int` (-1 sentinel)
  // binding — matching it against `Some`/`None` is a real scrutinee/pattern
  // type mismatch. Before this fix `.substring` typed `TyError`, which
  // unified with the `match` scrutinee leniently and let this compile clean.
  // `Option` is defined inline (`parseCheck` checks one isolated file, same
  // as the other T0129 tests above) rather than via `import Std.Core`.
  val src = "package Idx\nunion Option[T] { case Some(value: T); case None }\nfunc main(): Unit {\n  val s = \"ab:c\"\n  val t = s.substring(0, 2)\n  match t.indexOf(\":\") {\n    case Some(i) -> ()\n    case None -> ()\n  }\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0129"), "Some/None patterns can never match an Int scrutinee (#7335's exact repro)")
}

test "s.substring(start) types as (String) with a String result" {
  val src = "package P\nfunc f(s: in String): String { s.substring(1) }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "1-arg substring: no diagnostics")
}

test "s.substring(start, count) types as (Int, Int) -> String" {
  val src = "package P\nfunc f(s: in String): String { s.substring(1, 2) }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "2-arg substring: no diagnostics")
}

test "s.substring(start, count) with a wrong argument type is T0043" {
  val src = "package P\nfunc f(s: in String): String { s.substring(\"x\", 2) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "substring's start must be Int")
}

test "a user member named substring keeps its full arity" {
  val src = "package P\nrecord R { substring: (Int, Int, Int) -> String }\nfunc f(r: in R): String {\n  r.substring(1, 2)\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0042"), "the optional-count rule applies only to String receivers")
}

test "s.substring(start) result used as Int is T0043 (return type known)" {
  val src = "package P\nfunc wantInt(x: in Int): Int { x }\nfunc f(s: in String): Int { wantInt(s.substring(0)) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "substring returns String, not Int")
}

test "s.toLower() types as () -> String" {
  val src = "package P\nfunc f(s: in String): String { s.toLower() }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "toLower: no diagnostics")
}

test "s.toLower() called with an argument is T0042 (wrong arity)" {
  val src = "package P\nfunc f(s: in String): String { s.toLower(\"x\") }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0042"), "toLower takes no arguments")
}

test "s.toUpper() result used as Int is T0043" {
  val src = "package P\nfunc wantInt(x: in Int): Int { x }\nfunc f(s: in String): Int { wantInt(s.toUpper()) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "toUpper returns String, not Int")
}

test "s.trim()/trimStart()/trimEnd() type as () -> String" {
  val src = "package P\nfunc f(s: in String): String { s.trim() }\nfunc g(s: in String): String { s.trimStart() }\nfunc h(s: in String): String { s.trimEnd() }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "trim family: no diagnostics")
}

test "s.replace(old, new) types as (String, String) -> String" {
  val src = "package P\nfunc f(s: in String): String { s.replace(\"a\", \"b\") }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "replace: no diagnostics")
}

test "s.replace with a non-String argument is T0043" {
  val src = "package P\nfunc f(s: in String): String { s.replace(\"a\", 1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "replace's new value must be String")
}

test "s.split(sep) types as (String) -> slice[String]" {
  val src = "package P\nfunc f(s: in String): Int { s.split(\",\").length }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "split result has slice methods (.length)")
}

test "s.split with a non-String separator is T0043" {
  val src = "package P\nfunc f(s: in String): slice[String] { s.split(1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "split's separator must be String")
}

test "s.startsWith(prefix)/endsWith(suffix)/contains(sub) type as (String) -> Bool" {
  val src = "package P\nfunc f(s: in String): Bool { s.startsWith(\"a\") }\nfunc g(s: in String): Bool { s.endsWith(\"a\") }\nfunc h(s: in String): Bool { s.contains(\"a\") }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "startsWith/endsWith/contains: no diagnostics")
}

test "s.startsWith with a non-String argument is T0043" {
  val src = "package P\nfunc f(s: in String): Bool { s.startsWith(1) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0043"), "startsWith's prefix must be String")
}

test "s.isNormalized() types as () -> Bool; s.normalize() as () -> String" {
  val src = "package P\nfunc f(s: in String): Bool { s.isNormalized() }\nfunc g(s: in String): String { s.normalize() }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "isNormalized/normalize: no diagnostics")
}

test "chained String host methods still type-check end to end" {
  val src = "package P\nfunc f(s: in String): Bool { s.trim().toLower().startsWith(\"a\") }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "chained calls resolve real types at each step")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7584: record-pattern head validation.  `PRecord`'s own `head: ModulePath`
// used to be discarded entirely by both `bindPatternTyped` and
// `checkConstRefPattern` — fields were resolved purely from the scrutinee's
// own type, so a head naming a different record, a union case, an
// unimported package, or a package-private type type-checked silently.
// Mirrors the #7548 tests just above for `PConstructor` pattern heads
// (`unionCaseSymbolForScrutinee`), but for `checkRecordPatternHead`.
// ─────────────────────────────────────────────────────────────────────────────
test "a bare record-pattern head matching the scrutinee resolves cleanly (#7584)" {
  val src = "package P\nrecord Point {\n  x: Int\n  y: Int\n}\nfunc f(p: in Point): Int {\n  match p {\n    case Point { x = a, y = b } -> a + b\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0137"), 0, "bare Point head against a Point scrutinee: no T0137")
}

test "a record-pattern head naming a different record than the scrutinee is T0137 (#7584)" {
  val src = "package P\nrecord Point {\n  x: Int\n  y: Int\n}\nrecord Blob {\n  z: Int\n}\nfunc f(p: in Point): Int {\n  match p {\n    case Blob { z = a } -> a\n    case _ -> 0\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0137"), 1, "Blob head against a Point scrutinee: exactly one T0137")
  assertTrue(
    diagMessageFor(cr, "T0137").contains("Blob"),
    "T0137 names the mismatched head: " + diagMessageFor(cr, "T0137")
  )
}

test "a record-pattern head naming a union case (not a record) is T0137 (#7584)" {
  val src = "package P\nrecord Point {\n  x: Int\n  y: Int\n}\nunion Kind {\n  case A(x: Int)\n}\nfunc f(p: in Point): Int {\n  match p {\n    case A { x = a } -> a\n    case _ -> 0\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0137"), 1, "a union-case head against a record scrutinee: exactly one T0137")
}

test "a bare record-pattern head against a generic record instantiation resolves cleanly (#7584)" {
  val src = "package P\nrecord Box[T] {\n  value: T\n}\nfunc f(b: in Box[Int]): Int {\n  match b {\n    case Box { value } -> value\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0137"), 0, "bare Box head against a Box[Int] scrutinee: no T0137")
}

test "record-pattern head against an unresolvable scrutinee has no T0137 (#7584)" {
  // `undefinedScrutinee` is itself an unknown identifier and fires its OWN
  // (unrelated) diagnostic — the point of this test is that the pattern
  // head check never ALSO fires T0137, since an unresolved (`TyError`)
  // scrutinee never reaches the `TyUser` branch `checkRecordPatternHead`
  // lives in.
  val src = "package P\nrecord Point {\n  x: Int\n  y: Int\n}\nfunc f(): Int {\n  match undefinedScrutinee {\n    case Point { x = a, y = b } -> a + b\n    case _ -> 0\n  }\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(src), "T0137"),
    0,
    "an unresolvable scrutinee never reaches the record-pattern head check"
  )
}

func libGeoPointPackages(): List[ImportedPackage] {
  val pkgGeo = parse("package Lib.Geo\npub record Point {\n  x: Int\n  y: Int\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Geo",
      items = pkgGeo.file.items,
      imports = collectImportNames(pkgGeo.file.imports),
      wholeImports = collectWholeImportNames(pkgGeo.file.imports)
    )
  )
  packages
}

// #7591: like `libGeoPointPackages`, but `Point`'s call-site accessor is a
// `pub` wrapper function (`mkGeoPoint`), so a consumer never has to write
// `Lib.Geo.Point` anywhere at all — the type is genuinely never named,
// mirroring the exact shape from the issue's repro (a `pub` function
// returning a package-private OR (as here) public type from another
// package, with no import needed to see it via a bare pattern head).
func libGeoPointWrapperPackages(): List[ImportedPackage] {
  val pkgGeo = parse(
    "package Lib.Geo\npub record Point {\n  x: Int\n  y: Int\n}\npub func mkGeoPoint(): Point {\n  Point(x = 1, y = 2)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Geo",
      items = pkgGeo.file.items,
      imports = collectImportNames(pkgGeo.file.imports),
      wholeImports = collectWholeImportNames(pkgGeo.file.imports)
    )
  )
  packages
}

test "unimported package-qualified record-pattern head is T0020 (#7584)" {
  val src = "package App\nfunc f(p: in Lib.Geo.Point): Int {\n  match p {\n    case Lib.Geo.Point { x = a, y = b } -> a + b\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libGeoPointPackages())
  assertTrue(countDiagCode(cr, "T0020") >= 1, "unimported Lib.Geo.Point record-pattern head fires T0020")
  val msg = diagMessageFor(cr, "T0020")
  assertTrue(msg.contains("Lib.Geo"), "T0020 names the unreachable package: " + msg)
  assertTrue(msg.contains("import Lib.Geo"), "T0020 suggests the fix: " + msg)
}

test "imported package-qualified record-pattern head resolves cleanly (#7584)" {
  val src = "package App\nimport Lib.Geo\nfunc f(p: in Lib.Geo.Point): Int {\n  match p {\n    case Lib.Geo.Point { x = a, y = b } -> a + b\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libGeoPointPackages())
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "imported package-qualified record-pattern head: no T0020")
  assertEqualInt(countDiagCode(cr, "T0137"), 0, "imported package-qualified record-pattern head: no T0137")
}

func privatePointPackages(): List[ImportedPackage] {
  val pkgPriv = parse(
    "package PkgPriv\nrecord Point {\n  x: Int\n  y: Int\n}\npub func mkPoint(): Point {\n  Point(x = 1, y = 2)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgPriv",
      items = pkgPriv.file.items,
      imports = collectImportNames(pkgPriv.file.imports),
      wholeImports = collectWholeImportNames(pkgPriv.file.imports)
    )
  )
  packages
}

test "package-private record in a qualified pattern head is T0097 (#7584)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Int {\n  match mkPoint() {\n    case PkgPriv.Point { x = a, y = b } -> a + b\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privatePointPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "PkgPriv.Point {...} pattern head is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type")
  assertTrue(
    diagMessageFor(cr, "T0097").contains("'Point'"),
    "T0097 names the private record: " + diagMessageFor(cr, "T0097")
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #7591: a BARE pattern head (no package qualifier at all) that names
// another package's package-private record/union/enum case must be T0097,
// exactly like the qualified form above. Before this fix, the privacy check
// in `checkRecordPatternHead` and `unionCaseSymbolForScrutinee` lived only
// inside the `segs.count >= 2` / `flatSegs.count >= 2` branch, so a `pub`
// wrapper function returning a package-private type — the caller never
// names the type at all — let a bare pattern head silently name it with no
// diagnostic. A same-package private type, and a public type from another
// package, are unaffected: the fix adds only the privacy check, not a
// reachability (T0020) check, for the bare form — D141 already resolves a
// bare pattern head through the scrutinee's own type whatever the file's
// imports, so a bare head's package is reachable by construction once it is
// not private.
// ─────────────────────────────────────────────────────────────────────────────
test "bare pattern head naming another package's private record is T0097 (#7591)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Int {\n  match mkPoint() {\n    case Point { x = a, y = _ } -> a\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privatePointPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "bare Point {...} pattern head is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type")
  assertTrue(
    diagMessageFor(cr, "T0097").contains("'Point'"),
    "T0097 names the private record: " + diagMessageFor(cr, "T0097")
  )
}

test "bare pattern head naming another package's private union case is T0097 (#7591)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Int {\n  match mkKind() {\n    case A(x) -> x\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateKindPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "bare A(...) pattern head is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type's case")
  assertTrue(
    diagMessageFor(cr, "T0097").contains("'A'"),
    "T0097 names the private union's case: " + diagMessageFor(cr, "T0097")
  )
}

// #7591: a bare NULLARY case pattern (`case B ->`, no parens) parses as a
// `PBinding` and is disambiguated to a case constructor by
// `checkBareCasePatternScrutinee` — an entirely different code path from
// `unionCaseSymbolForScrutinee`'s `PConstructor` handling that the
// `case A(x) ->` test just above exercises. Needs its own privacy check.
func privateKindBPackages(): List[ImportedPackage] {
  val pkgPriv = parse(
    "package PkgPriv\nunion Kind {\n  case A(x: Int)\n  case B\n}\npub func mkKindB(): Kind {\n  Kind.B\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgPriv",
      items = pkgPriv.file.items,
      imports = collectImportNames(pkgPriv.file.imports),
      wholeImports = collectWholeImportNames(pkgPriv.file.imports)
    )
  )
  packages
}

test "bare NULLARY pattern head naming another package's private union case is T0097 (#7591)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Int {\n  match mkKindB() {\n    case B -> 1\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateKindBPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "bare nullary B pattern head is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type's case")
  assertTrue(
    diagMessageFor(cr, "T0097").contains("'B'"),
    "T0097 names the private union's case: " + diagMessageFor(cr, "T0097")
  )
}

func privateStatusPackages(): List[ImportedPackage] {
  val pkgPriv = parse(
    "package PkgPriv\nenum Status { case Active; case Done }\npub func mkStatus(): Status {\n  Active\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgPriv",
      items = pkgPriv.file.items,
      imports = collectImportNames(pkgPriv.file.imports),
      wholeImports = collectWholeImportNames(pkgPriv.file.imports)
    )
  )
  packages
}

test "bare pattern head naming another package's private enum case is T0097 (#7591)" {
  val src = "package App\nimport PkgPriv\nfunc f(): Int {\n  match mkStatus() {\n    case Active -> 1\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, privateStatusPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "bare Active pattern head is exactly one T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "not T0020: an import cannot fix a private type's case")
  assertTrue(
    diagMessageFor(cr, "T0097").contains("'Active'"),
    "T0097 names the private enum's case: " + diagMessageFor(cr, "T0097")
  )
}

// #7608: an enum scrutinee's bare nullary case must be resolved against the
// scrutinee's OWN enum before the privacy check runs. Another loaded package
// declaring a public case with the same bare name (`Active` here) must not
// stand in for the private one, whichever package the symbol table lists
// first.
func publicActivePackage(name: in String): ImportedPackage {
  val pkg = parse("package " + name + "\npub enum Mode { case Active; case Idle }\n")
  ImportedPackage(
    name = name,
    items = pkg.file.items,
    imports = collectImportNames(pkg.file.imports),
    wholeImports = collectWholeImportNames(pkg.file.imports)
  )
}

func privateStatusWithPublicCollision(publicFirst: in Bool): List[ImportedPackage] {
  val packages: List[ImportedPackage] = newList()
  if publicFirst {
    packages.add(publicActivePackage("PubModes"))
  }
  val priv = privateStatusPackages()
  packages.add(priv[0])
  if not publicFirst {
    packages.add(publicActivePackage("PubModes"))
  }
  packages
}

test "bare private enum case is T0097 even when a public enum elsewhere has a same-named case (#7608)" {
  val src = "package App\nimport PkgPriv\nimport PubModes\nfunc f(): Int {\n  match mkStatus() {\n    case Active -> 1\n    case _ -> 0\n  }\n}\n"
  val before = checkWithImportedPackages(parse(src).file, privateStatusWithPublicCollision(true))
  assertEqualInt(countDiagCode(before, "T0097"), 1, "public same-named case listed first: still one T0097")
  val after = checkWithImportedPackages(parse(src).file, privateStatusWithPublicCollision(false))
  assertEqualInt(countDiagCode(after, "T0097"), 1, "public same-named case listed last: still one T0097")
  assertTrue(
    diagMessageFor(before, "T0097").contains("'Active'"),
    "T0097 names the private enum's case: " + diagMessageFor(before, "T0097")
  )
}

test "bare case of a public enum is clean when a private enum elsewhere has a same-named case (#7608)" {
  val src = "package App\nimport PkgPriv\nimport PubModes\nfunc g(m: in PubModes.Mode): Int {\n  match m {\n    case Active -> 1\n    case _ -> 0\n  }\n}\n"
  val first = checkWithImportedPackages(parse(src).file, privateStatusWithPublicCollision(false))
  assertEqualInt(countDiagCode(first, "T0097"), 0, "private same-named case listed first: no T0097")
  val last = checkWithImportedPackages(parse(src).file, privateStatusWithPublicCollision(true))
  assertEqualInt(countDiagCode(last, "T0097"), 0, "private same-named case listed last: no T0097")
}

test "bare pattern head naming a SAME-package private record has no T0097 (#7591)" {
  val src = "package P\nrecord Point {\n  x: Int\n  y: Int\n}\nfunc mkPoint(): Point {\n  Point(x = 1, y = 2)\n}\nfunc f(): Int {\n  match mkPoint() {\n    case Point { x = a, y = _ } -> a\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0097"), 0, "same-package private record: no T0097")
}

test "bare pattern head naming a SAME-package private union case has no T0097 (#7591)" {
  val src = "package P\nunion Kind {\n  case A(x: Int)\n  case B\n}\nfunc mkKind(): Kind {\n  Kind.A(x = 1)\n}\nfunc f(): Int {\n  match mkKind() {\n    case A(x) -> x\n    case B -> 0\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0097"), 0, "same-package private union case: no T0097")
}

test "bare pattern head naming a SAME-package private enum case has no T0097 (#7591)" {
  val src = "package P\nenum Status { case Active; case Done }\nfunc mkStatus(): Status {\n  Active\n}\nfunc f(): Int {\n  match mkStatus() {\n    case Active -> 1\n    case Done -> 0\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0097"), 0, "same-package private enum case: no T0097")
}

test "bare pattern head naming a public record from another package has no diagnostics (#7591)" {
  // `App` never writes `Lib.Geo.Point` anywhere — `mkGeoPoint()` is called
  // bare (through the whole `import Lib.Geo`) and the pattern head is bare
  // too, mirroring the issue's exact shape but for a PUBLIC record: a bare
  // head naming a public type from another package must stay clean, with
  // no T0097 (it isn't private) and no T0020 (D141: a bare pattern head
  // resolves through the scrutinee's own type regardless of import).
  val src = "package App\nimport Lib.Geo\nfunc f(): Int {\n  match mkGeoPoint() {\n    case Point { x = a, y = b } -> a + b\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libGeoPointWrapperPackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 0, "public record, bare head: no T0097")
  assertEqualInt(countDiagCode(cr, "T0020"), 0, "public record, bare head: no T0020")
  assertEqualInt(countDiagCode(cr, "T0137"), 0, "public record, bare head: no T0137")
}

// The "right record name, wrong qualifier" branch of `checkRecordPatternHead`
// (T0137, the qualifier text does not equal the record's own `originPackage`)
// had no self-test (#7591, raised in review of #7590/#7584).
test "record-pattern head with the right record name but the wrong qualifier is T0137 (#7591)" {
  val src = "package App\nimport Lib.Geo\nfunc f(p: in Lib.Geo.Point): Int {\n  match p {\n    case Wrong.Point { x = a, y = b } -> a + b\n    case _ -> 0\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, libGeoPointPackages())
  assertEqualInt(
    countDiagCode(cr, "T0137"),
    1,
    "Wrong.Point head against a reachable Lib.Geo.Point scrutinee: exactly one T0137"
  )
  assertTrue(
    diagMessageFor(cr, "T0137").contains("Wrong"),
    "T0137 names the wrong qualifier: " + diagMessageFor(cr, "T0137")
  )
}

test "slice.toList() resolves the genuine stdlib List even with a local shadow (#7665)" {
  // `App`'s own `record List` shadows the stdlib's `List` for an ordinary
  // bare-name type reference (the DECLARED type of `lst` below resolves to
  // this local record) — but `xs.toList()`'s inferred type must still be
  // the genuine stdlib `List[Int]`, so the mismatch is now a compile-time
  // T0060, not a silent accept.
  val src = "package App\nimport Std.CollectionsHost\nrecord List {\n  tag: Int\n}\nfunc f(): Unit {\n  val xs: slice[Int] = [1, 2, 3]\n  val lst: List = xs.toList()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(
    countDiagCode(cr, "T0060"),
    1,
    "a local record List shadowing the stdlib List must not let .toList() silently satisfy it"
  )
}

test "slice.toList() type-checks cleanly with no shadowing type in scope (#7665)" {
  val src = "package App\nimport Std.CollectionsHost\nfunc f(): Unit {\n  val xs: slice[Int] = [1, 2, 3]\n  val lst: List[Int] = xs.toList()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "no shadow, matching declared type: toList() must type-check clean")
}

// `&` (cloud-agents docs/lyric/gotchas.md "& is NOT bitwise-and"): neither
// backend implements it (MSIL silently passed the operand through
// unchanged, native panics with "function references (&f) are not yet
// supported"), and it has no infix form — it's `PrefixExpr`-only
// (`docs/grammar.ebnf`). Before this diagnostic, `x & y` parsed as `x`
// (a complete expression, since `&` never continues a binary chain)
// followed by a silently re-entered, silently accepted `&y` statement,
// discarding `y` with no diagnostic anywhere. `&<expr>` is now rejected
// unconditionally with T0141, turning that silent data loss into a
// compile-time error at the `&` site itself.
test "'&' prefix expression is T0141" {
  val src = "package P\nfunc f(x: in Int, y: in Int): Unit {\n  val z = &y\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0141"), "bare '&y' is rejected")
}

test "'x & y' (the bitwise-and landmine) is now a compile error, not a silent no-op" {
  // Before the fix this compiled clean: `val z = x` (a complete
  // statement, since `&` isn't a recognized infix operator) followed by
  // a silently re-entered `&y` expression statement that discarded `y`.
  val src = "package P\nfunc f(x: in Int, y: in Int): Int {\n  val z = x & y\n  z\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0141"), "'x & y' now fails to compile instead of silently discarding y")
}

test "real bitwise methods are unaffected by the '&' rejection" {
  val src = "package P\nfunc f(x: in Int, y: in Int): Int {\n  x.and(y)\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0141"), ".and()/.or()/.xor()/.shl()/.shr() remain unaffected")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7729: T0142 — a generator cannot suspend inside a `catch`, `finally` or
// `defer` body (§7.2); a `yield` in the protected `try` body itself is fine.
// ─────────────────────────────────────────────────────────────────────────────
test "yield inside a catch block is T0142 (#7729)" {
  val src = "package P\nasync func g(): Int {\n  try {\n    yield 1\n  } catch Bug as e {\n    yield 2\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0142"), 1, "one T0142 for the catch block")
  assertTrue(
    diagMessageFor(cr, "T0142").contains("catch"),
    "T0142 names the catch block: " + diagMessageFor(cr, "T0142")
  )
}

test "yield inside a finally block is T0142 (#7729)" {
  val src = "package P\nasync func g(): Int {\n  try {\n    yield 1\n  } finally {\n    if true {\n      yield 2\n    }\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0142"), 1, "one T0142 for the finally block")
  assertTrue(
    diagMessageFor(cr, "T0142").contains("finally"),
    "T0142 names the finally block: " + diagMessageFor(cr, "T0142")
  )
}

test "yield inside a defer block is T0142 (#7729)" {
  val src = "package P\nasync func g(): Int {\n  defer {\n    yield 0\n  }\n  yield 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0142"), 1, "one T0142 for the defer block")
}

test "yield inside a try body with catch and finally is accepted (#7729)" {
  val src = "package P\nasync func g(): Int {\n  try {\n    yield 1\n    try {\n      yield 2\n    } finally {\n      println(\"x\")\n    }\n  } catch Bug as e {\n    println(\"caught\")\n  } finally {\n    println(\"done\")\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0142"), 0, "no T0142 for yields in try bodies")
}

// #7737: every semantic "is this the stdlib collection / monad?" check keys on
// the stdlib type's identity, never its bare name. A package's own `record
// List[T]` used to be iterated, indexed and given `.count`/`.toArray()` as if
// it were the stdlib `List` (compiling, then failing at runtime on both
// backends), and a package's own `union Result`/`Option` typed
// `Age.tryFrom(...)`/`s.indexOf(...)`, whose values are always the stdlib
// unions. Each case below pairs the shadowed form with the genuine stdlib form
// (`stdCollectionsHostPackages`/`stdCorePackages`), and the genuine form
// proves its element/result type is real (a mismatching binding is rejected),
// so neither side can pass vacuously through `TyError`.
// ─────────────────────────────────────────────────────────────────────────────
func stdCorePackages(): List[ImportedPackage] {
  val core = parse(
    "package Std.Core\npub union Option[T] {\n  case Some(value: T)\n  case None\n}\n" +
      "pub union Result[T, E] {\n  case Ok(value: T)\n  case Err(error: E)\n}\n"
  )
  val str = parse("package Std.String\npub func strLen(s: in String): Int { 0 }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.Core",
      items = core.file.items,
      imports = collectImportNames(core.file.imports),
      wholeImports = collectWholeImportNames(core.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Std.String",
      items = str.file.items,
      imports = collectImportNames(str.file.imports),
      wholeImports = collectWholeImportNames(str.file.imports)
    )
  )
  packages
}

test "for over a user record named List is T0126, not stdlib iteration (#7737)" {
  val src = "package P\nrecord List[T] {\n  items: slice[T]\n}\nfunc f(l: in List[Int]): Unit {\n  for x in l {\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0126"), 1, "a user record List is not iterable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0126"), "only shares its name with the stdlib List"),
    "T0126 says the List is not the stdlib one: " + diagMessageFor(cr, "T0126")
  )
}

test "for over the stdlib List still binds its element type (#7737)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in List[Int]): Unit {\n  for x in xs {\n    val s: String = x\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0126"), 0, "the stdlib List is iterable")
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "the loop element is Int (a String binding of it is rejected)")
  assertEqual(bareTypeOrigin(cr, "List"), "Std.CollectionsHost", "the iterated List is the stdlib one")
}

test "for over the stdlib MapKeyCollection binds the key type; a same-named record does not (#7737)" {
  val ok = "package P\nimport Std.CollectionsHost\nfunc f(ks: in MapKeyCollection[String, Int]): Unit {\n  for k in ks {\n    val n: Int = k\n  }\n}\n"
  val crOk = checkWithImportedPackages(parse(ok).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(crOk, "T0060"), 1, "the key element is String (an Int binding of it is rejected)")
  val shadow = "package P\nrecord MapKeyCollection[K, V] {\n  k: K\n}\nfunc f(ks: in MapKeyCollection[String, Int]): Unit {\n  for k in ks {\n    val n: Int = k\n  }\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(shadow), "T0060"),
    0,
    "a same-named user record gets no key element type (it is not the stdlib collection)"
  )
  assertEqualInt(countDiagCode(parseCheck(shadow), "T0126"), 1, "a same-named user record is not iterable (#7781)")
}

test "indexing a user record named List is T0143 (#7737)" {
  val src = "package P\nrecord List[T] {\n  items: slice[T]\n}\nfunc f(l: in List[Int]): Int {\n  l[0]\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0143"), 1, "a user record List is not indexable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0143"), "a record is not indexable"),
    "T0143 names the receiver kind: " + diagMessageFor(cr, "T0143")
  )
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0143"), "only shares its name with the stdlib List"),
    "T0143 says the List is not the stdlib one"
  )
}

test "indexing a Lyric-native union or enum is T0143 (#7737)" {
  val src = "package P\nunion U {\n  case A\n  case B\n}\nenum E {\n  case X\n}\nfunc f(u: in U, e: in E): Unit {\n  val a = u[0]\n  val b = e[0]\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0143"), 2, "a union and an enum are not indexable")
}

test "indexing the stdlib List and Map types the element and value (#7737)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in List[Int], m: in Map[String, Int]): Unit {\n  val a: String = xs[0]\n  val b: String = m[\"k\"]\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0143"), 0, "the stdlib List and Map are indexable")
  assertEqualInt(countDiagCode(cr, "T0060"), 2, "xs[0] and m[k] are Int (String bindings of them are rejected)")
}

// #7765: the stdlib collection checks resolve `Std.CollectionsHost` ids
// through a per-table memo.  Each pair below puts a user type of the same
// name in the SAME table as the stdlib one (the user type shadows the bare
// name; the stdlib one is spelled qualified), so a memo that confused the two
// -- or cached a lookup made before the stdlib package was registered --
// would classify both the same way.
test "for over the stdlib MapValueCollection binds the value type; a same-named record in the same table does not (#7765)" {
  val src = "package P\nimport Std.CollectionsHost\nrecord MapValueCollection[K, V] {\n  v: V\n}\n" +
    "func f(hosted: in Std.CollectionsHost.MapValueCollection[String, Int], mine: in MapValueCollection[String, Int]): Unit {\n" +
    "  for a in hosted {\n    val s: String = a\n  }\n  for b in mine {\n    val t: String = b\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(
    countDiagCode(cr, "T0060"),
    1,
    "only the stdlib collection's loop binds its Int value (a String binding of it is rejected)"
  )
}

test "indexing a same-named MapValueCollection record is T0143; the stdlib one keeps its lenient indexing (#7765)" {
  val src = "package P\nimport Std.CollectionsHost\nrecord MapValueCollection[K, V] {\n  v: V\n}\n" +
    "func f(hosted: in Std.CollectionsHost.MapValueCollection[String, Int], mine: in MapValueCollection[String, Int]): Unit {\n" +
    "  val a = hosted[0]\n  val b = mine[0]\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0143"), 1, "only the user record is rejected as not indexable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0143"), "only shares its name with the stdlib MapValueCollection"),
    "T0143 says the MapValueCollection is not the stdlib one: " + diagMessageFor(cr, "T0143")
  )
}

test "indexing a same-named Map record is T0143; the stdlib Map types its value (#7765)" {
  val src = "package P\nimport Std.CollectionsHost\nrecord Map[K, V] {\n  k: K\n}\n" +
    "func f(hosted: in Std.CollectionsHost.Map[String, Int], mine: in Map[String, Int]): Unit {\n" +
    "  val a: String = hosted[\"k\"]\n  val b = mine[\"k\"]\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "hosted[k] is the stdlib Map's Int value")
  assertEqualInt(countDiagCode(cr, "T0143"), 1, "only the user record Map is rejected as not indexable")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0143"), "only shares its name with the stdlib Map"),
    "T0143 says the Map is not the stdlib one: " + diagMessageFor(cr, "T0143")
  )
}

test "indexing a slice, a String, and an extern type is not T0143 (#7737)" {
  val src = "package P\nextern type Bag[T] = \"System.Collections.Generic.List`1\"\nfunc f(s: in slice[Int], t: in String, b: in Bag[Int]): Unit {\n  val a: Int = s[0]\n  val c: Char = t[0]\n  val d = b[0]\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0143"), 0, "slices, strings and extern receivers keep their indexing")
  assertEqualInt(diagCount(cr), 0, "no other diagnostics")
}

test "count and toArray on a user record named List are unknown members (#7737)" {
  val src = "package P\nrecord List[T] {\n  items: slice[T]\n}\nfunc f(l: in List[Int]): Unit {\n  val n: Int = l.count\n  val a: slice[Int] = l.toArray()\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0113"), 2, "neither count nor toArray exists on a user record List")
  assertTrue(
    diagMessagesContain(cr, "only shares its name with the stdlib List"),
    "T0113 says the List is not the stdlib one"
  )
}

test "count and toArray on the stdlib List are typed (#7737)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in List[Int]): Unit {\n  val n: String = xs.count\n  val a: slice[String] = xs.toArray()\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0113"), 0, "count and toArray exist on the stdlib List")
  assertEqualInt(
    countDiagCode(cr, "T0060"),
    2,
    "count is Int and toArray() is slice[Int] (mismatching bindings rejected)"
  )
}

test "a slice passed to a user record named List gets no .toList() hint (#7737)" {
  val src = "package P\nrecord List[T] { }\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(xs: in slice[Int]): Int { g(xs) }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "a slice does not satisfy a user record List")
  assertTrue(not diagMessagesContain(cr, "use .toList()"), ".toList() builds the stdlib List, so it is not suggested")
  assertTrue(
    diagMessagesContain(cr, "only shares its name with the stdlib List"),
    "the message says this List is not the stdlib one: " + diagMessageFor(cr, "T0043")
  )
}

test "a user record named List passed to a slice gets no .toArray() hint (#7737)" {
  val src = "package P\nrecord List[T] { }\nfunc g(xs: in slice[Int]): Int { 0 }\nfunc f(xs: in List[Int]): Int { g(xs) }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "a user record List does not satisfy a slice")
  assertTrue(not diagMessagesContain(cr, ".toArray()"), "a user record List has no .toArray()")
}

test "the stdlib List passed to a slice still suggests .toArray() (#7737)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc g(xs: in slice[Int]): Int { 0 }\nfunc f(xs: in List[Int]): Int { g(xs) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "a List[Int] value does not satisfy slice[Int]")
  assertTrue(diagMessagesContain(cr, "use .toArray()"), "the T0043 message suggests .toArray()")
}

test "a slice with the wrong element type gets no .toList() hint against the stdlib List (#7737)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc g(xs: in List[Int]): Int { 0 }\nfunc f(xs: in slice[String]): Int { g(xs) }\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "slice[String] does not satisfy List[Int]")
  assertTrue(not diagMessagesContain(cr, "use .toList()"), ".toList() would give List[String], so it is not suggested")
}

test "a non-empty list literal for a user record named List has an accurate message (#7737)" {
  val src = "package P\nrecord List[T] { }\nrecord R { items: List[Int] }\nfunc f(): R { R(items = [1, 2]) }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0104"), 1, "the literal does not construct a user record List")
  val msg = diagMessageFor(cr, "T0104")
  assertTrue(Str.contains(msg, "has type slice[Int]"), "the literal's own type is named: " + msg)
  assertTrue(not Str.contains(msg, "use .toList()"), "no .toList() advice for a literal: " + msg)
  assertTrue(
    Str.contains(msg, "a list literal or .toList() only builds the stdlib List"),
    "the message explains the name clash: " + msg
  )
}

test "an empty list literal for a user record named List reads as an empty literal (#7737)" {
  val src = "package P\nrecord List[T] { }\nrecord R { items: List[Int] }\nfunc f(): R { R(items = []) }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0104"), 1, "[] does not construct a user record List")
  val msg = diagMessageFor(cr, "T0104")
  assertTrue(
    Str.startsWith(msg, "argument for field 'items' is an empty list literal but field expects List[Int]"),
    "the empty literal is described as such: " + msg
  )
  assertTrue(not Str.contains(msg, "<error>"), "no <error> element type in the message: " + msg)
  assertTrue(not Str.contains(msg, "use .toList()"), "no .toList() advice for a literal: " + msg)
}

test "an empty list literal for a non-List field, binding, argument and return reads as an empty literal (#7737)" {
  val src = "package P\nrecord R { n: Int }\nfunc g(x: in Int): Int { x }\nfunc h(): Int {\n  return []\n}\nfunc f(): Unit {\n  val r = R(n = [])\n  val p = R([])\n  val v: Int = []\n  val c = g([])\n}\n"
  val cr = parseCheck(src)
  assertEqual(
    diagMessageFor(cr, "T0104"),
    "argument for field 'n' is an empty list literal but field expects Int",
    "named ctor field"
  )
  assertTrue(
    diagMessagesContain(cr, "positional argument 1 is an empty list literal but field 'n' expects Int"),
    "positional ctor field"
  )
  assertEqual(
    diagMessageFor(cr, "T0060"),
    "val binding declared as Int but initialiser is an empty list literal",
    "val initialiser"
  )
  assertEqual(
    diagMessageFor(cr, "T0043"),
    "argument (an empty list literal) does not match parameter type Int",
    "call argument"
  )
  assertEqual(
    diagMessageFor(cr, "T0065"),
    "returned value (an empty list literal) does not match declared return type Int",
    "return value"
  )
  assertTrue(not diagMessagesContain(cr, "<error>"), "no message renders the literal as slice[<error>]")
}

test "a non-empty list literal for a non-List field keeps its element type in the message (#7737)" {
  val src = "package P\nrecord R { n: Int }\nfunc f(): R { R(n = [1, 2]) }\n"
  assertEqual(
    diagMessageFor(parseCheck(src), "T0104"),
    "argument for field 'n' has type slice[Int] but field expects Int",
    "a non-empty literal is described by its inferred slice type, with no conversion hint"
  )
}

test "tryFrom on a range subtype returns the stdlib Result even with a local union Result (#7737)" {
  val shadow = "package App\nunion Result[T, E] {\n  case Ok(value: T)\n  case Err(error: E)\n}\ntype Age = Int range 0 ..= 150\nfunc f(): Unit {\n  val r: Result[Age, String] = Age.tryFrom(5)\n}\n"
  val crShadow = checkWithImportedPackages(parse(shadow).file, stdCorePackages())
  assertEqualInt(countDiagCode(crShadow, "T0060"), 1, "the stdlib Result tryFrom returns is not the local union Result")
  assertTrue(
    Str.contains(
      diagMessageFor(crShadow, "T0060"),
      "these are two different types named 'Result': the value is Std.Core.Result, the target is App.Result"
    ),
    "the identically-rendered types are told apart by package: " + diagMessageFor(crShadow, "T0060")
  )
  val ok = "package App\ntype Age = Int range 0 ..= 150\nfunc f(): Unit {\n  val r: Result[Age, String] = Age.tryFrom(5)\n  val bad: Result[Int, String] = Age.tryFrom(5)\n}\n"
  val cr = checkWithImportedPackages(parse(ok).file, stdCorePackages())
  assertEqualInt(
    countDiagCode(cr, "T0060"),
    1,
    "tryFrom is Result[Age, String]: only the Result[Int, String] binding fails"
  )
  assertEqual(bareTypeOrigin(cr, "Result"), "Std.Core", "the Result is Std.Core's")
}

test "String indexOf returns the stdlib Option even with a local union Option (#7737)" {
  val shadow = "package App\nimport Std.String\nunion Option[T] {\n  case Some(value: T)\n  case None\n}\nfunc f(): Unit {\n  val r: Option[Int] = \"abc\".indexOf(\"b\")\n}\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(shadow).file, stdCorePackages()), "T0060"),
    1,
    "the stdlib Option indexOf returns is not the local union Option"
  )
  val ok = "package App\nimport Std.String\nfunc f(): Unit {\n  val r: Option[Int] = \"abc\".indexOf(\"b\")\n  val bad: Option[String] = \"abc\".indexOf(\"b\")\n}\n"
  val cr = checkWithImportedPackages(parse(ok).file, stdCorePackages())
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "indexOf is Option[Int]: only the Option[String] binding fails")
  assertEqual(bareTypeOrigin(cr, "Option"), "Std.Core", "the Option is Std.Core's")
}

// ─── Module-level destructuring `val` (#7763) ─────────────────────────────────
// The grammar's `ValDecl` takes a pattern; each name an irrefutable module
// `val` pattern binds is a module value, and a refutable one is T0144.
test "a module-level tuple val binds each name (#7763)" {
  val src = "package P\nval (a, b) = (1, \"x\")\nfunc f(): Int { a }\nfunc g(): String { b }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "a and b resolve with their element types")
  val bad = "package P\nval (a, b) = (1, \"x\")\nfunc f(): String { a }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "a is Int, not String")
}

test "a module-level tuple val over a call binds each name (#7763)" {
  val src = "package P\nfunc pair(): (Int, String) { (1, \"x\") }\nval (n, s) = pair()\n" +
    "func f(): Int { n }\nfunc g(): String { s }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "names projected out of the call's tuple")
  val bad = "package P\nfunc pair(): (Int, String) { (1, \"x\") }\nval (n, s) = pair()\nfunc f(): Int { s }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "s is String, not Int")
}

test "nested, wildcard, @-binding and annotated module vals bind their names (#7763)" {
  val src = "package P\nfunc pair(): (Int, Bool) { (1, true) }\n" + "val (a, (b, _)) = (1, (true, \"z\"))\n" +
    "val whole @ (x, y) = pair()\n" +
    "val (lo, hi): (Int, Long) = (1, 2)\n" +
    "val (_, only) = pair()\n" +
    "func f(): Int { a + x + lo }\nfunc g(): Bool { b and y and only }\nfunc h(): Long { hi }\n" +
    "func k(): (Int, Bool) { whole }\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "every bound name resolves with its type")
}

test "a refutable module val pattern is T0144 naming the form (#7763)" {
  val ctor = parseCheck("package P\nval Some(x) = Some(1)\n")
  assertTrue(hasDiagCode(ctor, "T0144"), "constructor pattern")
  assertTrue(diagMessagesContain(ctor, "a constructor pattern"), "names the constructor form")
  val tyTest = parseCheck("package P\nval n is Int = 3\n")
  assertTrue(hasDiagCode(tyTest, "T0144"), "type-test pattern")
  assertTrue(diagMessagesContain(tyTest, "a type-test pattern"), "names the type-test form")
  assertTrue(diagMessagesContain(tyTest, "val <name>: <Type> = ..."), "suggests an annotation")
  val nested = parseCheck("package P\nval (a, 0) = (1, 0)\n")
  assertTrue(diagMessagesContain(nested, "a literal pattern"), "a refutable element inside a tuple")
  assertEqualInt(countDiagCode(parseCheck("package P\nval (a, _) = (1, 0)\n"), "T0144"), 0, "irrefutable: no T0144")
}

test "a pub destructuring val is visible to an importing package (#7763)" {
  val packages: List[ImportedPackage] = newList()
  packages.add(
    rulePkg(
      "Lib",
      "package Lib\npub val (lo, hi): (Int, Int) = (1, 9)\npub val (name, _) = (\"n\", 0)\n" +
        "pub func pair(): (Int, String) { (2, \"p\") }\npub val (pn, ps) = pair()\n"
    )
  )
  val src = "package App\nimport Lib\nfunc f(): Int { lo + hi + pn }\nfunc g(): String { name + ps }\n"
  assertEqualInt(diagCount(checkWithImportedPackages(parse(src).file, packages)), 0, "lo, hi, name, pn and ps resolve")
  val bad = "package App\nimport Lib\nfunc f(): Int { ps }\n"
  assertTrue(hasDiagCode(checkWithImportedPackages(parse(bad).file, packages), "T0070"), "ps is a String")
}

func itemValName(it: in Item): String {
  match it.kind {
    case IVal(vd) -> match vd.pattern.kind { case PBinding(n, None) -> n; case _ -> "<pattern>" }
    case _ -> "<item>"
  }
}

func itemIsPub(it: in Item): Bool {
  match it.visibility {
    case Some(VisPub(_)) -> true
    case _ -> false
  }
}

test "desugaring splits a tuple literal and projects anything else through one private temp (#7763)" {
  val lit = desugarModuleValPatterns(parse("package P\npub val (a, b) = (1, 2)\n").file)
  assertEqualInt(lit.file.items.count, 2, "tuple literal: one val per element, no temp")
  assertEqual(itemValName(lit.file.items[0]), "a", "first element")
  assertEqual(itemValName(lit.file.items[1]), "b", "second element")
  assertTrue(itemIsPub(lit.file.items[1]), "keeps pub")
  val call = desugarModuleValPatterns(
    parse("package P\nfunc pair(): (Int, Int) { (1, 2) }\npub val (a, b) = pair()\n").file
  )
  assertEqualInt(call.file.items.count, 4, "call: the function, one temp, then a and b")
  assertEqual(itemValName(call.file.items[1]), "__lyric_modval_0", "temp holds the value once")
  assertTrue(itemIsPub(call.file.items[1]), "temp has the declaration's visibility")
  assertEqual(itemValName(call.file.items[2]), "a", "a after the temp")
  assertTrue(itemIsPub(call.file.items[3]), "b keeps pub")
  val again = desugarModuleValPatterns(call.file)
  assertEqualInt(again.file.items.count, 4, "idempotent")
}

// ─── Wire member initialisers (#8539) ─────────────────────────────────────────
// Wire expansion runs before checking, so the checker sees the expanded
// members: every `singleton`/`bind`/local initialiser, and the entries and
// collections `contributes` turns into typed locals, is checked against its
// declared type.
test "a wire singleton initialiser is checked against its type (#8539)" {
  val bad = parseExpandCheck("package P\nwire W {\n  singleton x: Int = \"s\"\n  expose x\n}\n")
  assertEqualInt(countDiagCode(bad, "T0060"), 1, "a String initialiser for an Int member")
  assertTrue(diagMessagesContain(bad, "wire member 'x'"), "names the member")
  val ok = parseExpandCheck("package P\nwire W {\n  singleton x: Int = 4\n  expose x\n}\n")
  assertEqualInt(diagCount(ok), 0, "a matching initialiser is clean")
}

test "wire members read one another in any order (#8539)" {
  val src = "package P\nwire W {\n  @provided base: Int\n  singleton later: Int = early + 1\n" +
    "  singleton early: Int = base * 2\n  val inferred = later + 1\n  singleton top: Int = inferred\n  expose top\n}\n"
  assertEqualInt(diagCount(parseExpandCheck(src)), 0, "forward references, @provided and unannotated locals resolve")
  val bad = parseExpandCheck(
    "package P\nwire W {\n  singleton a: Int = b\n  singleton b: String = \"s\"\n  expose a\n}\n"
  )
  assertEqualInt(countDiagCode(bad, "T0060"), 1, "a sibling of the wrong type is a mismatch")
}

test "a wire bind provider is checked against its interface (#8539)" {
  val src = "package P\ninterface Greeter { func hi(): String }\nrecord En { x: Int }\nimpl Greeter for En { func hi(): String { \"hi\" } }\n" +
    "wire W {\n  bind Greeter -> En(x = 1)\n  expose Greeter\n}\n"
  assertEqualInt(diagCount(parseExpandCheck(src)), 0, "an implementing record is accepted")
  val bad = "package P\ninterface Greeter { func hi(): String }\nrecord En { x: Int }\nimpl Greeter for En { func hi(): String { \"hi\" } }\n" +
    "wire W {\n  bind Greeter -> 42\n  expose Greeter\n}\n"
  assertTrue(countDiagCode(parseExpandCheck(bad), "T0060") >= 1, "an Int is not a Greeter")
}

test "a wildcard module val of a literal keeps its annotations and docs (#7780)" {
  val bare = desugarModuleValPatterns(parse("package P\nval _ = 3\n").file)
  assertEqualInt(bare.file.items.count, 0, "an unannotated literal wildcard is dropped")
  val annotated = desugarModuleValPatterns(parse("package P\n@deprecated\nval _ = 3\n").file)
  assertEqualInt(annotated.file.items.count, 1, "an annotated literal wildcard is kept")
  assertEqualInt(annotated.file.items[0].annotations.count, 1, "the annotation survives on the temporary")
  val documented = desugarModuleValPatterns(parse("package P\n/// note\nval _ = 3\n").file)
  assertEqualInt(documented.file.items.count, 1, "a documented literal wildcard is kept")
  assertEqualInt(documented.file.items[0].docComments.count, 1, "the doc comment survives")
  val call = desugarModuleValPatterns(parse("package P\nfunc five(): Int { 5 }\n@deprecated\nval _ = five()\n").file)
  assertEqualInt(call.file.items[1].annotations.count, 1, "a non-literal wildcard keeps its annotation too")
}

test "a module val tuple pattern its initializer's type cannot match is T0144 (#7763)" {
  val notTuple = parseCheck("package P\nfunc five(): Int { 5 }\nval (a, b) = five()\n")
  assertEqualInt(countDiagCode(notTuple, "T0144"), 1, "tuple pattern over an Int, reported once")
  assertTrue(
    diagMessagesContain(notTuple, "2-element tuple pattern is bound to a value of type Int"),
    "names the shapes"
  )
  val arity = parseCheck("package P\nval (a, b) = (1, 2, 3)\n")
  assertEqualInt(countDiagCode(arity, "T0144"), 1, "arity mismatch")
  val nested = parseCheck("package P\nval (a, (b, c)) = (1, 2)\n")
  assertEqualInt(countDiagCode(nested, "T0144"), 1, "nested shape mismatch")
}

test "each projected module val is recorded with its checked type (#7763)" {
  val cr = parseCheck("package P\nfunc pair(): (Int, String) { (1, \"x\") }\nval (n, s) = pair()\n")
  assertEqualInt(diagCount(cr), 0, "checks cleanly")
  assertTrue(cr.symbols.moduleValTypes.containsKey("n"), "n typed")
  assertTrue(cr.symbols.moduleValTypes.containsKey("s"), "s typed")
  assertTrue(cr.symbols.moduleValTypes.containsKey("__lyric_modval_0"), "temp typed")
  match mapGet(cr.symbols.moduleValTypes, "s") {
    case Some(te) -> assertEqual(typeExprText(te), "String", "s is a String")
    case None -> assertTrue(false, "s has no recorded type")
  }
}

// #7801: an unannotated binding is open (#7788) only when its initializer
// resolved to one of the stdlib's evidence-free constructors -- a
// `Std.CollectionsHost` `newList`/`newListWithCapacity`/`newMap`, or the
// stdlib `Option`'s `None` -- never because the callee or case is spelled
// that way.
func openSiteCount(cr: in CheckResult): Int {
  cr.symbols.openBindingSites.count
}

func stdCtorPackages(): List[ImportedPackage] {
  val host = parse(
    "package Std.CollectionsHost\nextern type List[T] = \"System.Collections.Generic.List`1\"\n" +
      "extern type Map[K, V] = \"System.Collections.Generic.Dictionary`2\"\n" +
      "pub func newList[T](): List[T] = ()\npub func newListWithCapacity[T](capacity: in Int): List[T] = ()\n" +
      "pub func newMap[K, V](): Map[K, V] = ()\n"
  )
  val core = parse("package Std.Core\npub union Option[T] {\n  case Some(value: T)\n  case None\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.CollectionsHost",
      items = host.file.items,
      imports = collectImportNames(host.file.imports),
      wholeImports = collectWholeImportNames(host.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Std.Core",
      items = core.file.items,
      imports = collectImportNames(core.file.imports),
      wholeImports = collectWholeImportNames(core.file.imports)
    )
  )
  packages
}

test "a package's own newList is not an open binding (#7801)" {
  val src = "package P\nrecord MyBag[T] {\n  items: slice[T]\n}\nfunc newList[T](): MyBag[T] {\n  MyBag(items = [])\n}\n" +
    "func f(): Unit {\n  val b = newList()\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0224"), 1, "a user newList whose binding nothing fixes is T0224 (D1381)")
  assertEqualInt(openSiteCount(cr), 0, "a user newList builds no open binding")
}

test "a local union's None case is not an open binding (#7801)" {
  val src = "package P\nunion Maybe[T] {\n  case Just(value: T)\n  case None\n}\nfunc f(): Unit {\n  val m = None\n}\n"
  assertEqualInt(openSiteCount(parseCheck(src)), 0, "a local None builds no open binding")
}

test "the stdlib newList, newListWithCapacity, newMap and None are open bindings (#7801)" {
  val src = "package P\nimport Std.CollectionsHost\nimport Std.Core\nfunc f(): Unit {\n  val xs = newList()\n" +
    "  val ys = newListWithCapacity(4)\n  val m = newMap()\n  val o = None\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCtorPackages())
  assertEqualInt(openSiteCount(cr), 4, "each stdlib evidence-free initializer is open")
}

// #7863: the open-tuple inference (#7855) reaches a name bound to a nested
// sub-tuple, a type parameter fixed through a pattern-bound name, and a
// tuple literal matched directly.
func localBindingTypesText(cr: in CheckResult): String {
  val keys = mapKeys(cr.symbols.localBindingTypeSites)
  var acc = ""
  var i = 0
  while i < keys.count {
    match mapGet(cr.symbols.localBindingTypeSites, keys[i]) {
      case Some(te) -> {
        acc = acc + typeExprText(te) + "; "
      }
      case None -> ()
    }
    i = i + 1
  }
  acc
}

func localBindingTypeRecorded(cr: in CheckResult, text: in String): Bool {
  val keys = mapKeys(cr.symbols.localBindingTypeSites)
  var i = 0
  while i < keys.count {
    match mapGet(cr.symbols.localBindingTypeSites, keys[i]) {
      case Some(te) -> if typeExprText(te) == text { return true }
      case None -> ()
    }
    i = i + 1
  }
  false
}

test "a name bound to a nested sub-tuple fixes its open elements (#7863)" {
  val src = "package P\nimport Std.CollectionsHost\nimport Std.Core\n" +
    "func take(p: in (Option[Int], Int)): Int {\n  0\n}\n" +
    "func f(): Int {\n  val t = ((None, 1), 2)\n  val (inner, n) = t\n  take(inner)\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCtorPackages())
  assertEqualInt(diagCount(cr), 0, "checks cleanly")
  assertTrue(
    localBindingTypeRecorded(cr, "((Option[Int], Int), Int)"),
    "the tuple is typed from the use of inner: " + localBindingTypesText(cr)
  )
}

test "a type parameter fixed through a pattern-bound name is spelled (#7863)" {
  val src = "package P\nimport Std.CollectionsHost\nimport Std.Core\n" +
    "func f[T](x: in T): Unit {\n  val t = (newList(), 1)\n  val (xs, n) = t\n  xs.add(x)\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCtorPackages())
  assertEqualInt(diagCount(cr), 0, "checks cleanly")
  assertTrue(localBindingTypeRecorded(cr, "(List[T], Int)"), "the tuple is typed over T")
}

test "a tuple literal matched directly is typed from its arms (#7863)" {
  val src = "package P\nimport Std.CollectionsHost\nimport Std.Core\n" +
    "func take(o: in Option[Int], n: in Int): Int {\n  n\n}\n" +
    "func f(): Int {\n  match (None, 5) {\n    case (o, n) -> take(o, n)\n  }\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCtorPackages())
  assertEqualInt(diagCount(cr), 0, "checks cleanly")
  assertTrue(
    localBindingTypeRecorded(cr, "(Option[Int], Int)"),
    "the scrutinee is typed from o's use: " + localBindingTypesText(cr)
  )
}

// #7778: a local `val` destructures its initializer with no failure path, so
// a pattern that cannot match every value of the initializer's type is T0146
// (the local counterpart of the module-level T0144, #7763).
test "val (a, b) = 5 is T0146 (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (a, b) = 5\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 1, "a tuple pattern over an Int")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0146"), "2-element tuple pattern is bound to a value of type Int"),
    "T0146 names the arity and the type: " + diagMessageFor(cr, "T0146")
  )
}

test "a tuple pattern of the wrong arity is T0146 (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (a, b) = (1, 2, 3)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "a 2-element pattern over a 3-tuple")
}

test "a nested tuple pattern of the wrong arity is T0146 (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (a, (b, c)) = (1, (2, 3, 4))\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "the inner pattern is a 2-element one over a 3-tuple")
}

test "an annotated tuple pattern checks against the annotation (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (a, b): Int = 5\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "a tuple pattern declared Int")
}

test "a rejected local pattern does not cascade (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (a, b) = 5\n  val s: String = a\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 1, "the pattern is reported")
  assertEqualInt(countDiagCode(cr, "T0060"), 0, "its names are not typed against a shape they do not have")
}

test "a correct nested tuple pattern types its names (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (a, (b, _)) = (1, (\"x\", 2.5))\n  val n: Int = b\n  val m: Int = a\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 0, "the shapes agree")
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "b is a String, so an Int binding of it is rejected; a is an Int")
}

test "a constructor pattern over a two-case union is T0146 (#7778)" {
  val src = "package P\nunion Maybe {\n  case Just(value: Int)\n  case Nothing\n}\nfunc f(m: in Maybe): Unit {\n  val Just(v) = m\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 1, "Just matches only one case")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0146"), "`match`"),
    "T0146 suggests a match: " + diagMessageFor(cr, "T0146")
  )
}

test "a literal inside a local tuple pattern is T0146 (#7778)" {
  val src = "package P\nfunc f(): Unit {\n  val (1, b) = (1, 2)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "a literal pattern can fail")
}

// #7808: codegen casts a local record pattern's initializer to the head's
// record and reads every field, shorthand ones included, unconditionally.
test "a record pattern over a non-record is T0146 (#7808)" {
  val src = "package P\nrecord Pt {\n  x: Int\n  y: Int\n}\nfunc f(n: in Int): Unit {\n  val Pt { x, y } = n\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 1, "a shorthand-only record pattern over an Int")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0146"), "record pattern (`Pt { ... }`) is bound to a value of type Int"),
    "T0146 names the head and the type: " + diagMessageFor(cr, "T0146")
  )
}

test "a record pattern naming another record is T0146 (#7808)" {
  val src = "package P\nrecord Pt {\n  x: Int\n}\nrecord Qt {\n  x: Int\n}\n" +
    "func f(q: in Qt): Unit {\n  val Pt { x } = q\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "Pt is not the initializer's record")
}

test "a record pattern naming a missing field is T0146 (#7808)" {
  val src = "package P\nrecord Pt {\n  x: Int\n}\nfunc f(p: in Pt): Unit {\n  val Pt { x, z } = p\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 1, "Pt has no field z")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0146"), "field `z`"),
    "T0146 names the field: " + diagMessageFor(cr, "T0146")
  )
}

test "a nested record pattern over the wrong type is T0146 (#7808)" {
  val src = "package P\nrecord Pt {\n  x: Int\n}\nfunc f(p: in Pt): Unit {\n  val (Pt { x }, b) = (1, p)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "the first element is an Int")
}

test "a constructor pattern over a non-union is T0146 (#7808)" {
  val src = "package P\nunion Boxed {\n  case Box(value: Int)\n}\nfunc f(n: in Int): Unit {\n  val Box(v) = n\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 1, "an Int has no cases")
}

test "a record pattern with a named field pattern is irrefutable locally (#7808)" {
  val src = "package P\nrecord Pt {\n  x: Int\n  y: Int\n}\nfunc f(p: in Pt): Unit {\n  val Pt { x = a, y } = p\n" +
    "  val n: Int = a + y\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0146"), 0, "the head names the record and both fields exist")
  assertEqualInt(countDiagCode(cr, "T0060"), 0, "a and y are Ints")
}

test "a sole-case constructor, a record pattern and @ are irrefutable locally (#7778)" {
  val src = "package P\nunion Boxed {\n  case Box(value: Int)\n}\nrecord Pt {\n  x: Int\n  y: Int\n}\n" +
    "func f(b: in Boxed, p: in Pt): Unit {\n  val Box(v) = b\n  val Pt { x, y } = p\n  val whole @ (l, r) = (1, 2)\n" +
    "  val (_, q) = (p, b)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0146"), 0, "every pattern matches every value of its type")
}

// #7811: a module-level `val`'s initialiser, a field's default and a
// parameter's default are checked against the declared type like a local
// binding's initialiser, in the declaring package, once each.
test "a module val initialiser that mismatches its declared type is T0060 (#7811)" {
  val cr = parseCheck("package P\nval g: Long = \"str\"\nfunc f(): Long { g + g }\n")
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "reported once, not again at each read")
  assertTrue(diagMessagesContain(cr, "val binding declared as Long but initialiser has type String"), "message")
  val oor = parseCheck("package P\nval g: Int = 3000000000\n")
  assertEqualInt(countDiagCode(oor, "T0015"), 1, "an out-of-range literal is T0015")
  assertEqualInt(countDiagCode(oor, "T0060"), 0, "and not T0060 as well")
  val unknown = parseCheck("package P\nval g: Int = nope\n")
  assertTrue(hasDiagCode(unknown, "T0020"), "an unknown name in the initialiser is reported")
}

test "a field default that mismatches its field type is T0060 (#7811)" {
  val rec = parseCheck("package P\nrecord R {\n  v: Long = \"str\"\n}\n")
  assertEqualInt(countDiagCode(rec, "T0060"), 1, "record field")
  assertTrue(diagMessagesContain(rec, "field 'R.v' declared as Long but its default has type String"), "message")
  val exposedRec = parseCheck("package P\nexposed record E {\n  w: Int = \"s\"\n}\n")
  assertEqualInt(countDiagCode(exposedRec, "T0060"), 1, "exposed record field")
  val opaqueTy = parseCheck("package P\nopaque type O {\n  w: Int = true\n}\n")
  assertEqualInt(countDiagCode(opaqueTy, "T0060"), 1, "opaque field")
  val prot = parseCheck("package P\nprotected type C {\n  var n: Long = \"s\"\n  func get(): Long { n }\n}\n")
  assertEqualInt(countDiagCode(prot, "T0060"), 1, "protected field")
}

test "a parameter default that mismatches its parameter type is T0060 (#7811)" {
  val fn = parseCheck("package P\nfunc d(x: in Long = \"s\"): Long { x }\n")
  assertEqualInt(countDiagCode(fn, "T0060"), 1, "function parameter")
  assertTrue(
    diagMessagesContain(fn, "parameter 'x' of 'd' declared as Long but its default has type String"),
    "message"
  )
  val method = parseCheck("package P\nrecord R {\n  n: Int\n  func m(self: in R, x: in Int = \"s\"): Int { x }\n}\n")
  assertEqualInt(countDiagCode(method, "T0060"), 1, "record method parameter")
  val iface = parseCheck("package P\ninterface I {\n  func m(x: in Long = \"s\"): Unit\n}\n")
  assertEqualInt(countDiagCode(iface, "T0060"), 1, "interface member parameter")
  val implM = parseCheck(
    "package P\ninterface I {\n  func m(x: in Long): Long\n}\nrecord R {\n  n: Int\n}\nimpl I for R {\n  func m(self: in R, x: in Long = false): Long { x }\n}\n"
  )
  assertEqualInt(countDiagCode(implM, "T0060"), 1, "impl method parameter")
}

test "a declared initialiser that widens records its conversion (#7811)" {
  val ok = parseCheck(
    "package P\nval u: UInt = 4000000000u32\nval g: ULong = u\nval i: Int = 1\nval l: Long = i\nrecord R {\n  v: ULong = u\n}\nfunc d(x: in ULong = u): ULong { x }\n"
  )
  assertEqualInt(diagCount(ok), 0, "lossless widenings are accepted")
  assertEqualInt(ok.symbols.argConversionSites.count, 3, "each UInt to ULong widening is a conversion site")
}

// #7777: a module value's initialiser is checked once, at its declaration,
// whether the value is used or not; a read never re-reports its errors.
test "a module val initialiser's errors are reported once, at the declaration (#7777)" {
  val unused = parseCheck("package P\nval x: Int = \"s\"\n")
  assertEqualInt(countDiagCode(unused, "T0060"), 1, "unused annotated val")
  val used = parseCheck("package P\nval x: Int = \"s\"\nfunc f(): Int { x }\nfunc g(): Int { x + x }\n")
  assertEqualInt(countDiagCode(used, "T0060"), 1, "used annotated val, still once")
  val unusedBare = parseCheck("package P\nval y = nope\n")
  assertEqualInt(countDiagCode(unusedBare, "T0020"), 1, "unused unannotated val")
  val usedBare = parseCheck("package P\nval y = nope\nfunc f(): Unit {\n  val a = y\n  val b = y\n}\n")
  assertEqualInt(countDiagCode(usedBare, "T0020"), 1, "used unannotated val, still once")
  val destructured = parseCheck("package P\nfunc pair(): (Int, String) { (1, \"x\") }\nval (n, s) = pair()\n")
  assertEqualInt(diagCount(destructured), 0, "a destructuring val checks its initialiser once, cleanly")
}

// #7820: arguments pair with parameters by name, then in order; a named
// argument naming no parameter, or a parameter with no default left without
// an argument, is T0042 for a function and a method alike.
test "an unpaired call argument or unsupplied required parameter is T0042 (#7820)" {
  val fnSrc = "package P\nfunc f(a: in Int, b: in Int = 0): Int { a + b }\n"
  val missing = parseCheck(fnSrc + "func g(): Int { f(b = 2) }\n")
  assertEqualInt(countDiagCode(missing, "T0042"), 1, "f(b = 2) leaves `a` without an argument")
  assertTrue(diagMessagesContain(missing, "missing argument for parameter 'a', which has no default"), "message")
  val unknown = parseCheck(fnSrc + "func g(): Int { f(1, q = 2) }\n")
  assertEqualInt(countDiagCode(unknown, "T0042"), 1, "f(1, q = 2) names no parameter")
  assertTrue(diagMessagesContain(unknown, "no parameter named 'q'"), "message")
  val fine = parseCheck(fnSrc + "func g(): Int { f(1) + f(b = 2, a = 1) + f(1, b = 2) }\n")
  assertEqualInt(countDiagCode(fine, "T0042"), 0, "defaulted and named forms are accepted")
  val recSrc = "package P\nrecord A {\n  n: Int\n  func m(self: in A, a: in Int, b: in Int = 1): Int { a + b }\n}\n"
  val mMissing = parseCheck(recSrc + "func g(x: in A): Int { x.m(b = 2) }\n")
  assertEqualInt(countDiagCode(mMissing, "T0042"), 1, "a method call leaving `a` without an argument")
  val mFine = parseCheck(recSrc + "func g(x: in A): Int { x.m(1) + x.m(b = 2, a = 1) }\n")
  assertEqualInt(countDiagCode(mFine, "T0042"), 0, "a method's defaulted and named forms are accepted")
}

// #7846: a parameter given twice, by name or by name after a leading
// positional argument already took it, is T0042 at the repeated argument;
// the same for a constructor's or union case's field is T0104.
test "a function or method parameter given more than once is T0042 (#7846)" {
  val fnSrc = "package P\nfunc f(a: in Int, b: in Int = 0): Int { a + b }\n"
  val twice = parseCheck(fnSrc + "func g(): Int { f(a = 1, a = 2) }\n")
  assertEqualInt(countDiagCode(twice, "T0042"), 1, "f(a = 1, a = 2): " + diagCodesOf(twice))
  assertTrue(diagMessagesContain(twice, "parameter 'a' is given more than once"), "message")
  val posThenNamed = parseCheck(fnSrc + "func g(): Int { f(1, a = 2) }\n")
  assertEqualInt(countDiagCode(posThenNamed, "T0042"), 1, "f(1, a = 2): " + diagCodesOf(posThenNamed))
  assertTrue(
    diagMessagesContain(
      posThenNamed,
      "parameter 'a' is given more than once (positional argument 1 already supplies it)"
    ),
    "message"
  )
  val fine = parseCheck(fnSrc + "func g(): Int { f(b = 2, 1) + f(1, b = 2) + f(a = 1, b = 2) }\n")
  assertEqualInt(diagCount(fine), 0, "each parameter given once: " + diagCodesOf(fine))
  val recSrc = "package P\nrecord A {\n  n: Int\n  func m(self: in A, a: in Int, b: in Int = 1): Int { a + b }\n}\n"
  val mTwice = parseCheck(recSrc + "func g(x: in A): Int { x.m(a = 1, a = 2) }\n")
  assertEqualInt(countDiagCode(mTwice, "T0042"), 1, "x.m(a = 1, a = 2): " + diagCodesOf(mTwice))
  val mPos = parseCheck(recSrc + "func g(x: in A): Int { x.m(1, a = 2) }\n")
  assertEqualInt(countDiagCode(mPos, "T0042"), 1, "x.m(1, a = 2): " + diagCodesOf(mPos))
  val implSrc = "package P\ninterface S {\n  func area(self: in Self, k: in Int, j: in Int = 0): Int\n}\n" +
    "record Q {\n  s: Int\n}\nimpl S for Q {\n  func area(self: in Q, k: in Int, j: in Int = 0): Int { self.s * k + j }\n}\n"
  val viaImpl = parseCheck(implSrc + "func g(q: in Q): Int { q.area(k = 1, k = 2) }\n")
  assertEqualInt(countDiagCode(viaImpl, "T0042"), 1, "impl method: " + diagCodesOf(viaImpl))
  val viaIface = parseCheck(implSrc + "func g(s: in S): Int { s.area(1, k = 2) }\n")
  assertEqualInt(countDiagCode(viaIface, "T0042"), 1, "interface member: " + diagCodesOf(viaIface))
  val ext = parseCheck(externAbsSrc("  cAbs(x = 1, x = 2)\n"))
  assertTrue(diagMessagesContain(ext, "parameter 'x' is given more than once"), "extern func: " + diagCodesOf(ext))
}

// A repeated argument is one mistake: it is reported once, not again as an
// arity mismatch or once per extra repetition (PR #8011 review).
test "a parameter repeated past the arity is one T0042" {
  val fnSrc = "package P\nfunc f(a: in Int, b: in Int): Int { a + b }\n"
  val thrice = parseCheck(fnSrc + "func g(): Int { f(a = 1, a = 2, a = 3) }\n")
  assertEqualInt(countDiagCode(thrice, "T0042"), 1, "f(a = 1, a = 2, a = 3): " + diagCodesOf(thrice))
  assertTrue(diagMessagesContain(thrice, "parameter 'a' is given more than once"), "message")
  val recSrc = "package P\nrecord A {\n  n: Int\n  func m(self: in A, a: in Int): Int { a }\n}\n"
  val mThrice = parseCheck(recSrc + "func g(x: in A): Int { x.m(a = 1, a = 2, a = 3) }\n")
  assertEqualInt(countDiagCode(mThrice, "T0042"), 1, "x.m(a = 1, a = 2, a = 3): " + diagCodesOf(mThrice))
  // Checks that do not depend on pairing the repeated name still run: a name
  // that names no parameter, and an argument named exactly once.
  val unknown = parseCheck(fnSrc + "func g(): Int { f(a = 1, a = 2, zzz = 3) }\n")
  assertEqualInt(countDiagCode(unknown, "T0042"), 2, "f(a = 1, a = 2, zzz = 3): " + diagCodesOf(unknown))
  assertTrue(diagMessagesContain(unknown, "parameter 'a' is given more than once"), "the repeat")
  assertTrue(diagMessagesContain(unknown, "no parameter named 'zzz'"), "the unknown name")
  assertFalse(diagMessagesContain(unknown, "expected 2 argument(s)"), "no arity mismatch")
  val badType = parseCheck(fnSrc + "func g(): Int { f(a = 1, a = 2, b = \"s\") }\n")
  assertEqualInt(countDiagCode(badType, "T0042"), 1, "f(a = 1, a = 2, b = \"s\"): " + diagCodesOf(badType))
  assertEqualInt(countDiagCode(badType, "T0043"), 1, "the argument named once is still type-checked")
  // A positional argument before the first named one pairs with the
  // parameter at its position whatever the call repeats (PR #8023 review).
  val leading = parseCheck(fnSrc + "func g(): Int { f(\"s\", b = 1, b = 2) }\n")
  assertEqualInt(countDiagCode(leading, "T0042"), 1, "f(\"s\", b = 1, b = 2): " + diagCodesOf(leading))
  assertEqualInt(countDiagCode(leading, "T0043"), 1, "the leading positional argument is still type-checked")
}

test "a constructor or union-case field given more than once is T0104 (#7846)" {
  val recSrc = "package P\nrecord Pt {\n  x: Int\n  y: Int\n}\n"
  val twice = parseCheck(recSrc + "func g(): Pt { Pt(x = 1, x = 2, y = 3) }\n")
  assertEqualInt(countDiagCode(twice, "T0104"), 1, "Pt(x = 1, x = 2, y = 3): " + diagCodesOf(twice))
  assertTrue(diagMessagesContain(twice, "field 'x' is given more than once"), "message")
  val posThenNamed = parseCheck(recSrc + "func g(): Pt { Pt(1, x = 2) }\n")
  assertEqualInt(countDiagCode(posThenNamed, "T0104"), 1, "Pt(1, x = 2): " + diagCodesOf(posThenNamed))
  assertTrue(
    diagMessagesContain(posThenNamed, "field 'x' is given more than once (positional argument 1 already supplies it)"),
    "message"
  )
  val fine = parseCheck(recSrc + "func g(): Pt { Pt(y = 2, 1) }\nfunc h(): Pt { Pt(1, y = 2) }\n")
  assertEqualInt(diagCount(fine), 0, "each field given once: " + diagCodesOf(fine))
  val genSrc = "package P\nrecord Box[T] {\n  v: T\n  w: Int\n}\n"
  val gen = parseCheck(genSrc + "func g(): Box[Int] { Box(v = 1, v = 2, w = 3) }\n")
  assertEqualInt(countDiagCode(gen, "T0104"), 1, "generic record: " + diagCodesOf(gen))
  val unSrc = "package P\nunion U {\n  case C(a: Int, b: Int)\n  case D\n}\n"
  val caseTwice = parseCheck(unSrc + "func g(): U { C(a = 1, a = 2, b = 3) }\n")
  assertEqualInt(countDiagCode(caseTwice, "T0104"), 1, "C(a = 1, a = 2, b = 3): " + diagCodesOf(caseTwice))
  val casePos = parseCheck(unSrc + "func g(): U { C(1, a = 2) }\n")
  assertEqualInt(countDiagCode(casePos, "T0104"), 1, "C(1, a = 2): " + diagCodesOf(casePos))
  val caseFine = parseCheck(unSrc + "func g(): U { C(1, b = 2) }\n")
  assertEqualInt(diagCount(caseFine), 0, "each case field given once: " + diagCodesOf(caseFine))
}

test "a concrete-typed call resolves through the impl method's own parameters (#7820)" {
  val src = "package P\ninterface S {\n  func area(self: in Self, k: in Int = 2): Int\n}\nrecord Q {\n  s: Int\n}\n" +
    "impl S for Q {\n  func area(self: in Q, k: in Int): Int { self.s * k }\n}\n"
  val concrete = parseCheck(src + "func g(q: in Q): Int { q.area() }\n")
  assertEqualInt(countDiagCode(concrete, "T0042"), 1, "the impl method declares no default for `k`")
  val viaIface = parseCheck(src + "func g(s: in S): Int { s.area() }\n")
  assertEqualInt(countDiagCode(viaIface, "T0042"), 0, "the interface member's default applies through the interface")
}

// #7829 review: a list literal's element type is the join of its elements'
// types for fixed-size arrays too.  An `array[2, Opt[T]]` element whose `T`
// nothing fixes takes `Int` from a sibling `array[2, Opt[Int]]` (#7818's join
// had no `TyArray` arm, so the literal kept the first element's open type).
test "list literal joins array element types" {
  val src = "package P\nunion Opt[T] {\n  case Yes(v: T)\n  case No\n}\nfunc holes[T](): array[2, Opt[T]] {\n  [No, No]\n}\nfunc f(a: in array[2, Opt[Int]]): Int {\n  [holes(), a]\n}\n"
  val cr = parseCheck(src)
  assertTrue(hasDiagCode(cr, "T0070"), "the literal is not an Int")
  assertTrue(diagMessagesContain(cr, "slice[array[2, Opt[Int]]]"), "joined element type Opt[Int]")
}

// #7865: a lambda checked where a function type is expected takes its return
// type: the body's value, each branch and each `return` widen to it along the
// lossless chains, recorded as conversion sites, exactly as a function body's
// value does.  Narrowing stays rejected (`val b: Byte = 300` is T0015).
test "a lambda body widens to the expected return type (#7865)" {
  val lit = parseCheck("package P\nfunc f(): Long {\n  val g: () -> Long = { -> 5 }\n  g()\n}\n")
  assertEqualInt(diagCount(lit), 0, "{ -> 5 } is a () -> Long")
  assertEqualInt(lit.symbols.argConversionSites.count, 1, "the literal is widened explicitly")
  val arg = parseCheck("package P\nfunc call(f: in () -> Long): Long { f() }\nfunc g(): Long { call({ -> 5 }) }\n")
  assertEqualInt(diagCount(arg), 0, "a zero-parameter lambda argument takes the parameter's return type")
  val branches = parseCheck(
    "package P\nfunc f(): Long {\n  val g: (Bool) -> Long = { c -> if c { 1 } else { 2 } }\n  g(true)\n}\n"
  )
  assertEqualInt(diagCount(branches), 0, "if branches widen")
  assertEqualInt(branches.symbols.argConversionSites.count, 2, "each branch is widened explicitly")
  val ret = parseCheck(
    "package P\nfunc f(): Long {\n  val g: (Bool) -> Long = { c ->\n    if c {\n      return 1\n    }\n    2\n  }\n  g(true)\n}\n"
  )
  assertEqualInt(diagCount(ret), 0, "a nested return widens")
  assertEqualInt(ret.symbols.argConversionSites.count, 2, "the return and the trailing value are widened")
  val unsigned = parseCheck("package P\nfunc f(): ULong {\n  val g: () -> ULong = { -> 7u32 }\n  g()\n}\n")
  assertEqualInt(diagCount(unsigned), 0, "UInt to ULong")
  val narrow = parseCheck("package P\nfunc f(): Byte {\n  val g: () -> Byte = { -> 300 }\n  g()\n}\n")
  assertEqualInt(countDiagCode(narrow, "T0060"), 1, "an Int literal a Byte cannot hold is not a Byte, as at a binding")
  val wrong = parseCheck("package P\nfunc f(): Long {\n  val g: () -> Long = { -> \"s\" }\n  g()\n}\n")
  assertEqualInt(countDiagCode(wrong, "T0060"), 1, "a String body is still rejected")
  val wrongRet = parseCheck(
    "package P\nfunc f(): Long {\n  val g: (Bool) -> Long = { c ->\n    if c {\n      return \"s\"\n    }\n    2\n  }\n  g(true)\n}\n"
  )
  assertEqualInt(countDiagCode(wrongRet, "T0065"), 1, "a mismatched return is checked against the lambda")
}

// #7865: a `return` nested in a branch of a lambda body is checked against the
// lambda's return type, never the enclosing function's.
test "a nested return in a lambda is not checked against the enclosing function (#7865)" {
  val cr = parseCheck(
    "package P\nfunc f(): Int {\n  val g: (Int) -> String = { n ->\n    if n > 0 {\n      return \"pos\"\n    }\n    \"neg\"\n  }\n  g(1).length\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, "return \"pos\" belongs to the String lambda")
  val bare = parseCheck(
    "package P\nfunc f(): Int {\n  val g = { n: Int ->\n    if n > 0 {\n      return \"pos\"\n    }\n    \"neg\"\n  }\n  g(1).length\n}\n"
  )
  assertEqualInt(countDiagCode(bare, "T0065"), 0, "an unannotated lambda's return is not the function's either")
}

// #7865: the type checker records each generic call's resolved type
// arguments, keyed by the callee's span, for the former AST monomorphiser to fall back to.
test "a generic call's resolved type arguments are recorded (#7865)" {
  val src = "package P\nval B = 9u8\nfunc applyT[T](f: in () -> T): T { f() }\nfunc g(): Byte { applyT({ -> B }) }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "clean")
  val keys = mapKeys(cr.symbols.genericCallTypeArgSites)
  assertEqualInt(keys.count, 1, "one generic call")
  match mapGet(cr.symbols.genericCallTypeArgSites, keys[0]) {
    case Some(site) -> {
      assertFalse(site.conflicting, "not conflicting")
      assertEqualInt(site.typeArgs.count, 1, "one type argument")
      assertEqual(site.typeParams[0], "T", "for T")
      assertEqual(typeExprText(site.typeArgs[0]), "Byte", "bound to Byte")
    }
    case None -> assertTrue(false, "site present")
  }
  val openCall = parseCheck(
    "package P\nfunc applyT[T](f: in () -> T): T { f() }\nfunc g[U](u: in U): U { applyT({ -> u }) }\n"
  )
  // A type argument naming the enclosing generic's type parameter is recorded
  // by its name and flagged, for a pass that substitutes it (#8301); the former AST monomorphiser
  // does not read such a site.
  val openKeys = mapKeys(openCall.symbols.genericCallTypeArgSites)
  assertEqualInt(openKeys.count, 1, "a type argument naming a type parameter is recorded")
  match mapGet(openCall.symbols.genericCallTypeArgSites, openKeys[0]) {
    case Some(site) -> {
      assertTrue(site.mentionsVars, "flagged as naming a type parameter")
      assertEqual(typeExprText(site.typeArgs[0]), "U", "spelled by the parameter's name")
    }
    case None -> assertTrue(false, "open site present")
  }
  match mapGet(cr.symbols.genericCallTypeArgSites, keys[0]) {
    case Some(closedSite) -> assertFalse(closedSite.mentionsVars, "a closed site is not flagged")
    case None -> assertTrue(false, "closed site present")
  }
}

// #7865: a lambda's unannotated parameters take the expected function type.
test "a lambda's unannotated parameters take the expected types (#7865)" {
  val cr = parseCheck(
    "package P\nfunc f(): Long {\n  val g: (Int, String) -> Long = { i, s: String -> i.toLong() }\n  g(1, \"x\")\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, "clean")
}

// #7854: unary minus on an unsigned operand (`Byte`, `UInt`, `ULong`) is
// T0147.  It used to type as the unsigned type and wrap at runtime
// (`-(5u8)` was the Byte 251).
func negSrc(body: in String): String {
  "package P\n" + body
}

func assertNegRejected(src: in String, label: in String): Unit {
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0147"), 1, label + ": T0147 (" + diagCodesOf(cr) + ")")
  assertEqualInt(diagCount(cr), 1, label + ": no other diagnostic (" + diagCodesOf(cr) + ")")
}

test "unary minus on a Byte is T0147 (#7854)" {
  assertNegRejected(negSrc("func f(b: in Byte): Byte {\n  -b\n}\n"), "-b")
  assertNegRejected(negSrc("func f(): Byte {\n  -(5u8)\n}\n"), "-(5u8)")
  assertNegRejected(negSrc("func f(): Byte {\n  -5u8\n}\n"), "-5u8")
  assertNegRejected(negSrc("func f(b: in Byte): Byte {\n  -((b))\n}\n"), "-((b))")
  val cr = parseCheck(negSrc("func f(b: in Byte): Byte {\n  -b\n}\n"))
  val msg = diagMessageFor(cr, "T0147")
  assertTrue(Str.contains(msg, "Byte"), "the message names the operand type: " + msg)
  assertTrue(Str.contains(msg, "-(x.toInt())"), "the message suggests a signed conversion: " + msg)
}

test "unary minus on a UInt is T0147 (#7854)" {
  assertNegRejected(negSrc("func f(u: in UInt): UInt {\n  -u\n}\n"), "-u")
  assertNegRejected(negSrc("func f(): UInt {\n  -(7u32)\n}\n"), "-(7u32)")
  assertNegRejected(negSrc("func f(): UInt {\n  -(7u16)\n}\n"), "-(7u16)")
  assertNegRejected(negSrc("func f(u: in UInt): UInt {\n  -(u + 1u32)\n}\n"), "-(u + 1u32)")
}

test "unary minus on a ULong is T0147 (#7854)" {
  assertNegRejected(negSrc("func f(u: in ULong): ULong {\n  -u\n}\n"), "-u")
  assertNegRejected(negSrc("func f(): ULong {\n  -(18446744073709551615u64)\n}\n"), "-(2^64-1 u64)")
  val cr = parseCheck(negSrc("func f(u: in ULong): ULong {\n  -u\n}\n"))
  assertTrue(Str.contains(diagMessageFor(cr, "T0147"), "ULong"), "the message names ULong")
}

test "unary minus on an unsigned range or distinct type is rejected (#7854)" {
  assertNegRejected(negSrc("func f(u: in UInt range 0 ..= 10): UInt range 0 ..= 10 {\n  -u\n}\n"), "inline UInt range")
  assertNegRejected(negSrc("func f(b: in Byte range 1 ..= 9): Int {\n  val n = -b\n  0\n}\n"), "inline Byte range")
  val byteRange = parseCheck(negSrc("func f(b: in Byte range 1 ..= 9): Int {\n  val n = -b\n  0\n}\n"))
  assertTrue(Str.contains(diagMessageFor(byteRange, "T0147"), "-(x.toInt())"), "a Byte range keeps the Byte hint")
  val uintRange = parseCheck(negSrc("func f(u: in UInt range 0 ..= 10): UInt range 0 ..= 10 {\n  -u\n}\n"))
  assertTrue(not Str.contains(diagMessageFor(uintRange, "T0147"), "-(x.toInt())"), "a UInt range has no Byte hint")
  // A distinct type has no unary minus whatever its base (docs/01 §2.3).
  val cr = parseCheck(negSrc("type Port = UInt range 0 ..= 65535\nfunc f(p: in Port): Port {\n  -p\n}\n"))
  assertEqualInt(countDiagCode(cr, "T0036"), 1, "distinct Port: T0036 (" + diagCodesOf(cr) + ")")
  assertEqualInt(diagCount(cr), 1, "distinct Port: one diagnostic (" + diagCodesOf(cr) + ")")
}

test "a negated unsigned constant is not folded (#7854)" {
  assertNegRejected(negSrc("val K = -(5u8)\n"), "module val -(5u8)")
  assertNegRejected(negSrc("val B: Byte = 5u8\nval K = -B\n"), "module val -B")
  assertNegRejected(negSrc("type Small = Int range -(1u8) ..= 5\n"), "range bound -(1u8)")
  assertNegRejected(negSrc("val B: Byte = 5u8\ntype Small = Int range -B ..= 5\n"), "range bound -B")
  assertNegRejected(negSrc("val B = 5u32\ntype Small = Long range -(B * 2u32) ..= 5\n"), "range bound -(B * 2u32)")
  assertNegRejected(negSrc("func f(): Unit {\n  val n: Int range -(2u8) ..= 5 = 3\n}\n"), "inline local range bound")
  assertNegRejected(negSrc("func f(x: in Int range 0 ..= -(2u16)): Unit {\n}\n"), "inline parameter range bound")
  val byteConst = diagMessageFor(parseCheck(negSrc("val K = -(5u8)\n")), "T0147")
  assertTrue(Str.contains(byteConst, "(got Byte)"), "a Byte constant names Byte: " + byteConst)
  assertTrue(Str.contains(byteConst, "-(x.toInt())"), "a Byte constant gets the Byte hint: " + byteConst)
  val uintBound = diagMessageFor(parseCheck(negSrc("type Small = Int range -(1u32) ..= 5\n")), "T0147")
  assertTrue(Str.contains(uintBound, "(got UInt)"), "a UInt bound names UInt: " + uintBound)
  assertTrue(not Str.contains(uintBound, "-(x.toInt())"), "a UInt bound has no Byte hint: " + uintBound)
  // Through a constant, the negation is reported once, at the constant.
  val viaConst = parseCheck(negSrc("val K = -(5u8)\ntype Small = Int range K ..= 5\n"))
  assertEqualInt(countDiagCode(viaConst, "T0147"), 1, "via a constant: one T0147 (" + diagCodesOf(viaConst) + ")")
}

test "unary minus on a signed operand stays clean (#7854)" {
  val src = negSrc(
    "val M = -(5i8)\ntype Small = Int range -(5) ..= 5\nfunc f(b: in Byte, i: in Int, l: in Long, d: in Double): Long {\n  val x = -(b.toInt())\n  val y = -(b.toLong()) + -l\n  val z = -d\n  val w = -i + x + -2147483648\n  y + w.toLong()\n}\n"
  )
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "signed negation: clean (" + diagCodesOf(cr) + ")")
}

// #7901: a `Nat` is non-negative, so unary minus on one is T0147 as on the
// unsigned types.
test "unary minus on a Nat is T0147 (#7901)" {
  assertNegRejected(negSrc("func f(n: in Nat): Nat {\n  -n\n}\n"), "-n")
  assertNegRejected(negSrc("func f(n: in Nat range 0 ..= 9): Long {\n  val m = -n\n  0i64\n}\n"), "Nat range")
  val msg = diagMessageFor(parseCheck(negSrc("func f(n: in Nat): Nat {\n  -n\n}\n")), "T0147")
  assertTrue(Str.contains(msg, "Nat"), "the message names Nat: " + msg)
  assertTrue(Str.contains(msg, "-(n.toLong())"), "the message suggests a signed conversion: " + msg)
}

test "a ULong converts to Long, Double and Float (#8450)" {
  for m in ["toLong", "toDouble", "toFloat"] {
    val cr = parseCheck(negSrc("func f(w: in ULong): Unit {\n  val v = w." + m + "()\n}\n"))
    assertEqualInt(diagCount(cr), 0, "ULong." + m + ": clean (" + diagCodesOf(cr) + ")")
  }
}

test "UInt and Byte convert by value, ULong truncates with toInt (#7901)" {
  val ok = parseCheck(
    negSrc(
      "func f(u: in UInt, w: in ULong, b: in Byte): Unit {\n  val a = u.toLong()\n  val c = u.toDouble()\n  val d = w.toInt()\n  val e = b.toLong()\n}\n"
    )
  )
  assertEqualInt(diagCount(ok), 0, "UInt and Byte convert, ULong truncates: clean (" + diagCodesOf(ok) + ")")
  val hint = diagMessageFor(parseCheck(negSrc("func f(u: in UInt): UInt {\n  -u\n}\n")), "T0147")
  assertTrue(Str.contains(hint, "-(x.toLong())"), "the UInt negation hint names toLong: " + hint)
}

// #7900: a range bound must fit the base type.
func assertBoundRejected(src: in String, label: in String): Unit {
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0190"), 1, label + ": T0190 (" + diagCodesOf(cr) + ")")
  assertEqualInt(diagCount(cr), 1, label + ": no other diagnostic (" + diagCodesOf(cr) + ")")
}

test "a range bound outside the base type is T0190 (#7900)" {
  assertBoundRejected(negSrc("type P = UInt range -1 ..= 5\n"), "negative UInt bound")
  assertBoundRejected(negSrc("type B = Byte range 0 ..= 300\n"), "Byte bound above 255")
  assertBoundRejected(negSrc("type B = Byte range -1 ..= 5\n"), "negative Byte bound")
  assertBoundRejected(negSrc("type U = UInt range 0 ..= 4294967296\n"), "UInt bound above 2^32 - 1")
  assertBoundRejected(negSrc("type I = Int range 0 ..= 2147483648\n"), "Int bound above 2^31 - 1")
  assertBoundRejected(negSrc("type I = Int range -2147483649 ..= 0\n"), "Int bound below -2^31")
  assertBoundRejected(negSrc("type N = Nat range -1 ..= 5\n"), "negative Nat bound")
  assertBoundRejected(negSrc("type L = ULong range -1 ..= 18446744073709551615u64\n"), "negative ULong bound")
  assertBoundRejected(negSrc("type B = Byte range 0 ..< 257\n"), "Byte exclusive bound two past the maximum")
  assertBoundRejected(negSrc("func f(x: in Byte range 0 ..= 300): Unit {\n}\n"), "inline parameter bound")
  assertBoundRejected(negSrc("func f(): Unit {\n  val n: UInt range -1 ..= 5 = 3u32\n}\n"), "inline local bound")
  assertBoundRejected(negSrc("val Big: Int = 300\ntype B = Byte range 0 ..= Big\n"), "constant bound above 255")
  val msg = diagMessageFor(parseCheck(negSrc("type B = Byte range 0 ..= 300\n")), "T0190")
  assertTrue(
    Str.contains(msg, "300") and Str.contains(msg, "Byte") and Str.contains(msg, "0 ..= 255"),
    "names the bound, base and range: " + msg
  )
}

test "range bounds that fit the base type stay clean (#7900)" {
  val src = negSrc(
    "type A = Byte range 0 ..= 255\ntype B = Byte range 0 ..< 256\ntype C = UInt range 0 ..= 4294967295\ntype D = Int range -2147483648 ..= 2147483647\ntype E = ULong range 0 ..= 18446744073709551615u64\ntype F = Long range -9223372036854775807 ..= 9223372036854775807\ntype G = Nat range 0 ..= 100\ntype H = Float range -1.0 ..= 1.0\nfunc f(x: in Byte range 1 ..= 9): Unit {\n}\n"
  )
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "bounds within the base type: clean (" + diagCodesOf(cr) + ")")
}

// #8226: a variable whose type has no valid zero default must be assigned
// before it is read.
func assertUnassignedRead(body: in String, label: in String): Unit {
  val cr = parseCheck(negSrc(body))
  assertEqualInt(countDiagCode(cr, "T0191"), 1, label + ": T0191 (" + diagCodesOf(cr) + ")")
}

func assertAssignedClean(body: in String, label: in String): Unit {
  val cr = parseCheck(negSrc(body))
  assertEqualInt(countDiagCode(cr, "T0191"), 0, label + ": no T0191 (" + diagCodesOf(cr) + ")")
}

test "an unassigned range-typed var that is read is T0191 (#8226)" {
  assertUnassignedRead("func h(): Bool {\n  var y: Int range 5 ..= 10\n  y >= 5\n}\n", "inline range")
  assertUnassignedRead("type R = Int range 5 ..= 10\nfunc h(): Int {\n  var x: R\n  x.toInt()\n}\n", "named range")
  assertUnassignedRead(
    "func h(c: in Bool): Int {\n  var y: Int range 5 ..= 10\n  if c {\n    y = 6\n  }\n  y\n}\n",
    "assigned on only one branch"
  )
  assertUnassignedRead(
    "func h(n: in Int): Int {\n  var y: Int range 5 ..= 10\n  var i = 0\n  while i < n {\n    y = 7\n    i = i + 1\n  }\n  y\n}\n",
    "assigned only inside a loop that may not run"
  )
  assertUnassignedRead("func h(): Int {\n  var y: Int range 5 ..= 10\n  y += 1\n  y\n}\n", "compound assignment reads")
  assertUnassignedRead("func h(): Double {\n  var p: Double range 0.5 ..= 1.0\n  p\n}\n", "float range excluding zero")
  val cr = parseCheck(negSrc("func h(): Bool {\n  var y: Int range 5 ..= 10\n  y >= 5\n}\n"))
  assertTrue(Str.contains(diagMessageFor(cr, "T0191"), "'y'"), "the message names the variable")
}

test "a range-typed var assigned before every read stays clean (#8226)" {
  assertAssignedClean("func h(): Int {\n  var y: Int range 5 ..= 10\n  y = 6\n  y\n}\n", "plain assignment")
  assertAssignedClean(
    "func h(c: in Bool): Int {\n  var y: Int range 5 ..= 10\n  if c {\n    y = 6\n  } else {\n    y = 7\n  }\n  y\n}\n",
    "both branches assign"
  )
  assertAssignedClean(
    "func h(c: in Bool): Int {\n  var y: Int range 5 ..= 10\n  if c {\n    return 0\n  } else {\n    y = 7\n  }\n  y\n}\n",
    "the other branch returns"
  )
  assertAssignedClean(
    "func h(c: in Bool): Int {\n  var y: Int range 5 ..= 10\n  match c {\n    case true -> { y = 6 }\n    case false -> { y = 8 }\n  }\n  y\n}\n",
    "every match arm assigns"
  )
  assertAssignedClean(
    "func h(): Int {\n  var y: Int range 5 ..= 10\n  do {\n    y = 9\n    break\n  }\n  y\n}\n",
    "assigned before the break of a loop"
  )
  assertAssignedClean(
    "func fill(v: out Int range 5 ..= 10): Unit {\n  v = 6\n}\nfunc h(): Int {\n  var y: Int range 5 ..= 10\n  fill(y)\n  y\n}\n",
    "an out argument assigns"
  )
  assertAssignedClean(
    "func h(): Int {\n  var y: Int range 0 ..= 10\n  y\n}\n",
    "a range that includes zero has a valid default"
  )
  assertAssignedClean("func h(): Int {\n  var y: Int\n  y\n}\n", "an unconstrained Int")
  assertAssignedClean("func h(): Int {\n  var y: Int range 5 ..= 10\n  0\n}\n", "never read")
}

// #8331: an interface method's `requires:`/`ensures:` clauses are
// type-checked like a function's.
func ifaceSrc(clauses: in String): String {
  "package P\ninterface Store {\n  func get(k: in String): Int\n" + clauses + "}\n"
}

test "an interface method contract clause that is not Bool is T0132 (#8331)" {
  val cr = parseCheck(ifaceSrc("    ensures: 7\n"))
  assertEqualInt(countDiagCode(cr, "T0132"), 1, "ensures: 7 (" + diagCodesOf(cr) + ")")
  val req = parseCheck(ifaceSrc("    requires: k.length\n"))
  assertEqualInt(countDiagCode(req, "T0132"), 1, "requires: k.length (" + diagCodesOf(req) + ")")
  val quant = parseCheck(ifaceSrc("    ensures: forall (i: Int) i\n"))
  assertEqualInt(countDiagCode(quant, "T0132"), 1, "a non-Bool quantifier body (" + diagCodesOf(quant) + ")")
}

test "an interface method contract clause naming an unknown name is reported (#8331)" {
  val cr = parseCheck(ifaceSrc("    requires: missing > 0\n"))
  assertTrue(diagCount(cr) > 0, "an unknown name in a requires clause: (" + diagCodesOf(cr) + ")")
}

test "an interface method contract clause is checked with result bound (#8331)" {
  val ok = parseCheck(ifaceSrc("    requires: k.length > 0\n    ensures: result >= 0\n"))
  assertEqualInt(diagCount(ok), 0, "valid clauses: clean (" + diagCodesOf(ok) + ")")
  val badResult = parseCheck(ifaceSrc("    ensures: result\n"))
  assertEqualInt(
    countDiagCode(badResult, "T0132"),
    1,
    "result is the declared Int, not Bool (" + diagCodesOf(badResult) + ")"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Native FFI intrinsics (#7910): typed only by a `--target native` check.
// ─────────────────────────────────────────────────────────────────────────────
func stdCoreOptionPackages(): List[ImportedPackage] {
  val pkg = parse("package Std.Core\npub union Option[T] {\n  case Some(value: T)\n  case None\n}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.Core",
      items = pkg.file.items,
      imports = collectImportNames(pkg.file.imports),
      wholeImports = collectWholeImportNames(pkg.file.imports)
    )
  )
  packages
}

val nativeIntrinsicsSrc: String = "package T\n" + "record Node {\n  n: Int\n}\n" + "@unsafe_ffi\n" + "func addr(): Int {\n" + "  var x: Long = 0\n" + "  val p: NativePtr[Long] = nativeAddrOf(x)\n" + "  var q: NativePtr[Byte] = nativeNullPtr()\n" + "  val pq: NativePtr[NativePtr[Byte]] = nativeAddrOf(q)\n" + "  0\n" + "}\n" + "func weakN(node: in Node): Int {\n" + "  val w: NativeWeak[Node] = NativeWeak(node)\n" + "  match w.upgrade() {\n" + "    case Some(strong) -> strong.n\n" + "    case None -> 0\n" + "  }\n" + "}\n"

test "the native FFI intrinsics type in a native check (#7910)" {
  val cr = checkWithImportedPackagesForNative(parse(nativeIntrinsicsSrc).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(cr), 0, "native check: clean (" + diagCodesOf(cr) + ")")
}

test "the native-only intrinsics are unknown to a managed-target check (#7910)" {
  val cr = checkWithImportedPackages(parse(nativeIntrinsicsSrc).file, stdCoreOptionPackages())
  assertTrue(hasDiagCode(cr, "T0010"), "NativeWeak: T0010 (" + diagCodesOf(cr) + ")")
  assertTrue(hasDiagCode(cr, "T0020"), "nativeAddrOf: T0020 (" + diagCodesOf(cr) + ")")
}

// D158: C bindings run on every target, so NativePtr and nativeNullPtr
// type everywhere; an extern func needs @library off native.
val cBindingSrc: String = "package T\n@library(\"c\")\nextern func cMalloc(n: Long): NativePtr[Byte] = \"malloc\"\n" + "@library(\"c\")\nextern func cFree(p: NativePtr[Byte]): Unit = \"free\"\n" + "@unsafe_ffi\nfunc f(): Int {\n  val p: NativePtr[Byte] = cMalloc(8)\n  cFree(p)\n  cFree(nativeNullPtr())\n  0\n}\n"

test "a C binding with NativePtr checks clean on a managed target (D158)" {
  val cr = checkWithImportedPackages(parse(cBindingSrc).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(cr), 0, "managed check: clean (" + diagCodesOf(cr) + ")")
}

test "an extern func without @library is T0149 off native only (D158)" {
  val src = "package T\nextern func f(x: Int): Int = \"f\"\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(src).file, stdCoreOptionPackages()), "T0149"),
    1,
    "managed: T0149"
  )
  assertEqualInt(
    countDiagCode(checkWithImportedPackagesForNative(parse(src).file, stdCoreOptionPackages()), "T0149"),
    0,
    "native links the symbol itself"
  )
}

test "a malformed or repeated @library is T0150 (D158)" {
  val empty = "package T\n@library(\"\")\nextern func f(x: Int): Int = \"f\"\n"
  assertEqualInt(countDiagCode(parseCheck(empty), "T0150"), 1, "empty library name")
  val twice = "package T\n@library(\"a\")\n@library(\"b\")\nextern func f(x: Int): Int = \"f\"\n"
  assertEqualInt(countDiagCode(parseCheck(twice), "T0150"), 1, "two libraries")
}

test "a type that cannot cross a C binding is T0151 (D158)" {
  val src = "package T\n@library(\"c\")\nextern func f(s: String, b: Bool): Unit = \"f\"\n" +
    "@library(\"c\")\nextern func g(x: Int): Unit = \"g\"\n" +
    "@library(\"c\")\nextern func h(x: Int): Double = \"h\"\n" +
    "@library(\"c\")\nextern func k(x: Float): Float = \"k\"\n"
  assertEqualInt(
    countDiagCode(parseCheck(src), "T0151"),
    2,
    "String and Bool parameters; Unit, Double and Float results and a Float parameter are fine (#7966)"
  )
}

test "a native intrinsic's type is checked like any other (#7910)" {
  val src = "package T\n" + "@unsafe_ffi\n" + "func f(): Int {\n" + "  var x: Long = 0\n" +
    "  val p: NativePtr[Byte] = nativeAddrOf(x)\n" +
    "  val q: NativePtr[Byte] = nativeNullPtr(x)\n" +
    "  0\n" +
    "}\n"
  val cr = checkWithImportedPackagesForNative(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(
    countDiagCode(cr, "T0060"),
    1,
    "NativePtr[Long] bound as NativePtr[Byte]: T0060 (" + diagCodesOf(cr) + ")"
  )
  assertEqualInt(countDiagCode(cr, "T0042"), 1, "nativeNullPtr takes no argument: T0042 (" + diagCodesOf(cr) + ")")
}

test "the byte intrinsics check clean on every target (D161)" {
  val src = "package T\n@unsafe_ffi\nfunc f(p: NativePtr[Byte]): Byte {\n" + "  nativeStoreByte(p, 0, 7u8)\n" +
    "  nativeStoreByte(p, 1i64, nativeLoadByte(p, 0))\n" +
    "  nativeLoadByte(p, 1)\n" +
    "}\n"
  val managed = checkWithImportedPackages(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(managed), 0, "managed: clean (" + diagCodesOf(managed) + ")")
  val native = checkWithImportedPackagesForNative(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(native), 0, "native: clean (" + diagCodesOf(native) + ")")
}

test "the byte intrinsics check their arguments (D161)" {
  val src = "package T\n@unsafe_ffi\nfunc f(p: NativePtr[Byte], q: NativePtr[Long]): Unit {\n" +
    "  val a = nativeLoadByte(p)\n" +
    "  nativeStoreByte(p, 0)\n" +
    "  val b = nativeLoadByte(q, 0)\n" +
    "  val c = nativeLoadByte(p, \"x\")\n" +
    "  nativeStoreByte(p, 0, 300)\n" +
    "}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(countDiagCode(cr, "T0042"), 2, "load and store arity: T0042 (" + diagCodesOf(cr) + ")")
  assertEqualInt(
    countDiagCode(cr, "T0043"),
    3,
    "a NativePtr[Long], a String offset and an Int value: T0043 (" + diagCodesOf(cr) + ")"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Calls to an `extern func` (#7921) are checked against its declared
// signature, exactly like a call to a Lyric function.  `@library` makes the
// binding valid on the managed target these tests check for (D158, T0149).
// ─────────────────────────────────────────────────────────────────────────────
func externAbsSrc(body: in String): String {
  "package T\n" + "@library(\"c\")\nextern func cAbs(x: Int): Int = \"abs\"\n" + "func f(): Int {\n" + body + "}\n"
}

test "a correct extern func call is clean and its result type flows on (#7921)" {
  val src = externAbsSrc("  val y = cAbs(-3)\n  val z: Int = cAbs(x = y)\n  y + z + 1\n")
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "correct extern call: clean (" + diagCodesOf(cr) + ")")
  val typed = parseCheck(externAbsSrc("  val b: Bool = cAbs(-3)\n  0\n"))
  assertTrue(
    Str.contains(diagMessageFor(typed, "T0060"), "initialiser has type Int"),
    "cAbs(-3) types as the declared Int (" + diagMessageFor(typed, "T0060") + ")"
  )
}

test "an extern func argument of the wrong type is T0043 (#7921)" {
  val cr = parseCheck(externAbsSrc("  cAbs(\"hi\")\n"))
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "String passed for Int: T0043 (" + diagCodesOf(cr) + ")")
}

test "an extern func call with the wrong number of arguments is T0042 (#7921)" {
  val cr = parseCheck(externAbsSrc("  cAbs(1, 2)\n"))
  assertEqualInt(countDiagCode(cr, "T0042"), 1, "two arguments for one parameter: T0042 (" + diagCodesOf(cr) + ")")
  val none = parseCheck(externAbsSrc("  cAbs()\n"))
  assertEqualInt(countDiagCode(none, "T0042"), 1, "no arguments for one parameter: T0042 (" + diagCodesOf(none) + ")")
}

test "an extern func call with an unknown named argument is rejected (#7921)" {
  val cr = parseCheck(externAbsSrc("  cAbs(y = 1)\n"))
  assertTrue(diagCount(cr) > 0, "unknown named argument: rejected")
}

test "an extern func result flows into a binding and a later expression (#7921)" {
  val bound = parseCheck(externAbsSrc("  val s: String = cAbs(3)\n  0\n"))
  assertEqualInt(countDiagCode(bound, "T0060"), 1, "Int bound as String: T0060 (" + diagCodesOf(bound) + ")")
  val later = parseCheck(externAbsSrc("  val y = cAbs(3)\n  val s: String = y\n  0\n"))
  assertEqualInt(
    countDiagCode(later, "T0060"),
    1,
    "inferred Int later bound as String: T0060 (" + diagCodesOf(later) + ")"
  )
  val returned = parseCheck(
    "package T\n" + "extern func cAbs(x: Int): Int = \"abs\"\n" + "func f(): String {\n" + "  cAbs(3)\n" +
      "}\n"
  )
  assertTrue(diagCount(returned) > 0, "Int returned as String: rejected")
}

test "an extern func parameter default is checked against its type (#7921)" {
  val cr = parseCheck("package P\nextern func f(x: Int = \"s\"): Int = \"f\"\n")
  assertEqualInt(countDiagCode(cr, "T0060"), 1, "String default for an Int parameter: T0060 (" + diagCodesOf(cr) + ")")
}

val externPtrSrc: String = "package T\n" + "extern func strlen(s: NativePtr[Byte]): Long = \"strlen\"\n" + "@unsafe_ffi\n" + "func ok(): Long {\n" + "  strlen(nativeNullPtr())\n" + "}\n" + "@unsafe_ffi\n" + "func bad(): Long {\n" + "  var x: Long = 0\n" + "  strlen(nativeAddrOf(x))\n" + "}\n"

test "an extern func with a NativePtr parameter is checked in a native check (#7921)" {
  val cr = checkWithImportedPackagesForNative(parse(externPtrSrc).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(cr), 1, "one mismatch only (" + diagCodesOf(cr) + ")")
  assertEqualInt(
    countDiagCode(cr, "T0043"),
    1,
    "NativePtr[Long] passed for NativePtr[Byte]: T0043 (" + diagCodesOf(cr) + ")"
  )
  val typedSrc = "package T\n" + "extern func strlen(s: NativePtr[Byte]): Long = \"strlen\"\n" + "@unsafe_ffi\n" +
    "func f(): Int {\n" +
    "  val b: Bool = strlen(nativeNullPtr())\n" +
    "  0\n" +
    "}\n"
  val typed = checkWithImportedPackagesForNative(parse(typedSrc).file, stdCoreOptionPackages())
  assertTrue(
    Str.contains(diagMessageFor(typed, "T0060"), "initialiser has type Long"),
    "strlen types as the declared Long (" + diagMessageFor(typed, "T0060") + ")"
  )
}

test "a record argument for an extern NativePtr[Byte] parameter is T0043 (#7624)" {
  val src = "package T\nrecord R { n: Int }\nextern func free(p: NativePtr[Byte]): Unit = \"free\"\n" +
    "@unsafe_ffi\nfunc f(r: in R): Unit {\n  free(r)\n}\n"
  val cr = checkWithImportedPackagesForNative(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "record for NativePtr[Byte]: T0043 (" + diagCodesOf(cr) + ")")
}

test "NativePtr[Byte] (the null pointer, C's void*) passes for any typed pointer, a typed pointer does not pass for another" {
  val src = "package T\n" + "extern func fill(p: NativePtr[Int]): Unit = \"fill\"\n" + "@unsafe_ffi\n" +
    "func ok(): Unit {\n" +
    "  fill(nativeNullPtr())\n" +
    "}\n" +
    "@unsafe_ffi\n" +
    "func bad(): Unit {\n" +
    "  var x: Long = 0\n" +
    "  fill(nativeAddrOf(x))\n" +
    "}\n"
  val cr = checkWithImportedPackagesForNative(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(
    countDiagCode(cr, "T0043"),
    1,
    "only the NativePtr[Long] argument is rejected (" + diagCodesOf(cr) + ")"
  )
  assertEqualInt(diagCount(cr), 1, "and nothing else (" + diagCodesOf(cr) + ")")
}

func externKernelPackages(): List[ImportedPackage] {
  val kernel = parse("package K\npub extern func cAbs(x: Int): Int = \"abs\"\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "K",
      items = kernel.file.items,
      imports = collectImportNames(kernel.file.imports),
      wholeImports = collectWholeImportNames(kernel.file.imports)
    )
  )
  packages
}

test "a call to an imported package's extern func is checked (#7921)" {
  val good = "package T\nimport K\nfunc f(): Int {\n  val y = K.cAbs(-3)\n  y + 1\n}\n"
  val goodCr = checkWithImportedPackages(parse(good).file, externKernelPackages())
  assertEqualInt(diagCount(goodCr), 0, "imported extern call: clean (" + diagCodesOf(goodCr) + ")")
  val typed = "package T\nimport K\nfunc f(): Int {\n  val b: Bool = K.cAbs(-3)\n  0\n}\n"
  val typedCr = checkWithImportedPackages(parse(typed).file, externKernelPackages())
  assertTrue(
    Str.contains(diagMessageFor(typedCr, "T0060"), "initialiser has type Int"),
    "K.cAbs(-3) types as the declared Int (" + diagMessageFor(typedCr, "T0060") + ")"
  )
  val bad = "package T\nimport K\nfunc f(): Int {\n  K.cAbs(\"hi\")\n}\n"
  val badCr = checkWithImportedPackages(parse(bad).file, externKernelPackages())
  assertEqualInt(
    countDiagCode(badCr, "T0043"),
    1,
    "imported extern, String for Int: T0043 (" + diagCodesOf(badCr) + ")"
  )
  val arity = "package T\nimport K\nfunc f(): Int {\n  K.cAbs(1, 2)\n}\n"
  val arityCr = checkWithImportedPackages(parse(arity).file, externKernelPackages())
  assertEqualInt(
    countDiagCode(arityCr, "T0042"),
    1,
    "imported extern, wrong arity: T0042 (" + diagCodesOf(arityCr) + ")"
  )
}

func externTargetSrc(body: in String): String {
  "package T\n" + "@externTarget(\"System.Math.Abs\")\n" + "func mAbs(x: in Int): Int\n" + "func f(): Int {\n" + body +
    "}\n"
}

test "an @externTarget function call is checked against its declared signature (#7921)" {
  val good = externTargetSrc("  val y = mAbs(-3)\n  y + 1\n")
  val goodCr = parseCheck(good)
  assertEqualInt(diagCount(goodCr), 0, "correct @externTarget call: clean (" + diagCodesOf(goodCr) + ")")
  val ty = parseCheck(externTargetSrc("  mAbs(\"hi\")\n"))
  assertEqualInt(countDiagCode(ty, "T0043"), 1, "String passed for Int: T0043 (" + diagCodesOf(ty) + ")")
  val arity = parseCheck(externTargetSrc("  mAbs(1, 2)\n"))
  assertEqualInt(countDiagCode(arity, "T0042"), 1, "wrong arity: T0042 (" + diagCodesOf(arity) + ")")
  val bound = parseCheck(externTargetSrc("  val s: String = mAbs(3)\n  0\n"))
  assertEqualInt(countDiagCode(bound, "T0060"), 1, "Int bound as String: T0060 (" + diagCodesOf(bound) + ")")
}

// The native extern-call adaptation (docs/01 §11.6, N4.5): a callback
// parameter takes the closure of its signature without the trailing
// userdata slot, and that closure also passes as the `NativePtr[Byte]`
// userdata itself.
func externCallbackSrc(body: in String): String {
  "package T\n" +
    "extern func startThread(start: (NativePtr[Byte]) -> NativePtr[Byte], arg: NativePtr[Byte]): Int = \"start_thread\"\n" +
    "@unsafe_ffi\n" +
    "func f(): Int {\n" +
    body +
    "}\n"
}

func checkExternCallback(body: in String): CheckResult {
  checkWithImportedPackagesForNative(parse(externCallbackSrc(body)).file, stdCoreOptionPackages())
}

test "an extern callback parameter takes the closure without its userdata slot (#7921)" {
  val bound = checkExternCallback("  val w: () -> NativePtr[Byte] = { -> nativeNullPtr() }\n  startThread(w, w)\n")
  assertEqualInt(diagCount(bound), 0, "bound closure as callback and userdata: clean (" + diagCodesOf(bound) + ")")
  val literal = checkExternCallback("  startThread({ -> nativeNullPtr() }, nativeNullPtr())\n")
  assertEqualInt(diagCount(literal), 0, "closure literal as callback: clean (" + diagCodesOf(literal) + ")")
}

test "an extern callback parameter rejects a closure of the full C signature (#7921)" {
  val cr = checkExternCallback(
    "  val w: (NativePtr[Byte]) -> NativePtr[Byte] = { p: NativePtr[Byte] -> p }\n  startThread(w, nativeNullPtr())\n"
  )
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "full-arity closure as callback: T0043 (" + diagCodesOf(cr) + ")")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0043"), "takes a closure of type () -> NativePtr[Byte]"),
    "the T0043 names the closure type: " + diagMessageFor(cr, "T0043")
  )
}

test "an extern NativePtr[Byte] parameter rejects a non-pointer, non-closure value (#7921)" {
  val w = "  val w: () -> NativePtr[Byte] = { -> nativeNullPtr() }\n"
  val intArg = checkExternCallback(w + "  startThread(w, 7)\n")
  assertEqualInt(countDiagCode(intArg, "T0043"), 1, "Int as NativePtr[Byte]: T0043 (" + diagCodesOf(intArg) + ")")
  val strArg = checkExternCallback(w + "  startThread(w, \"s\")\n")
  assertEqualInt(countDiagCode(strArg, "T0043"), 1, "String as NativePtr[Byte]: T0043 (" + diagCodesOf(strArg) + ")")
}

// #7969: an element-taking member of the stdlib `List`, `Map` or `Set` checks
// its argument against the receiver's element, key or value type, under the
// rules of an ordinary call argument.
func checkCollectionCall(params: in String, body: in String): CheckResult {
  val src = "package P\nimport Std.CollectionsHost\n" + "record Item { n: Int }\n" + "record Box[T] { v: T }\n" +
    "interface Shape { func area(): Int }\n" +
    "record Square { side: Int }\n" +
    "impl Shape for Square { func area(): Int = self.side }\n" +
    "func f(" +
    params +
    "): Unit {\n  " +
    body +
    "\n}\n"
  checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
}

func assertCollectionCallClean(params: in String, body: in String, what: in String): Unit {
  val cr = checkCollectionCall(params, body)
  assertEqualInt(diagCount(cr), 0, what + ": clean (" + diagCodesOf(cr) + ")")
}

func assertCollectionCallMismatch(params: in String, body: in String, needle: in String, what: in String): Unit {
  val cr = checkCollectionCall(params, body)
  assertEqualInt(countDiagCode(cr, "T0043"), 1, what + ": one T0043 (" + diagCodesOf(cr) + ")")
  assertTrue(
    Str.contains(diagMessageFor(cr, "T0043"), needle),
    what + ": names '" + needle + "': " + diagMessageFor(cr, "T0043")
  )
}

test "a stdlib collection's clear() is recorded as a built-in member, not left as a host call (D461)" {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in List[Int], m: in Map[Int, Int], s: in Set[Int]): Unit {\n  xs.clear()\n  m.clear()\n  s.clear()\n}\n"
  val cr = checkWithImportedPackages(renumberNodeIds(parse(src).file).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(cr), 0, "clean (" + diagCodesOf(cr) + ")")
  var lists = 0
  var maps = 0
  var sets = 0
  for k in mapKeys(cr.symbols.builtinByNode) {
    match mapGet(cr.symbols.builtinByNode, k) {
      case Some(n) -> {
        if n == "List.clear" {
          lists = lists + 1
        }
        if n == "Map.clear" {
          maps = maps + 1
        }
        if n == "Set.clear" {
          sets = sets + 1
        }
      }
      case None -> ()
    }
  }
  assertEqualInt(lists, 1, "List.clear")
  assertEqualInt(maps, 1, "Map.clear")
  assertEqualInt(sets, 1, "Set.clear")
}

test "List.add checks its argument against the element type (#7969)" {
  assertCollectionCallClean("xs: in List[Item], it: in Item", "xs.add(it)", "List[Item].add(Item)")
  assertCollectionCallMismatch(
    "xs: in List[Item], s: in String",
    "xs.add(s)",
    "does not match List[Item]'s element type Item",
    "List[Item].add(String)"
  )
  assertCollectionCallClean("xs: in List[Long], i: in Int", "xs.add(i)", "List[Long].add(Int) widens")
  assertCollectionCallMismatch(
    "xs: in List[Int], l: in Long",
    "xs.add(l)",
    "element type Int",
    "List[Int].add(Long) narrows"
  )
  assertCollectionCallMismatch(
    "xs: in List[Double], i: in Int",
    "xs.add(i)",
    "element type Double",
    "List[Double].add(Int) crosses the widening chains"
  )
  assertCollectionCallClean("xs: in List[Byte]", "xs.add(0)", "List[Byte].add(an Int literal a Byte holds) (#7841)")
  assertCollectionCallMismatch(
    "xs: in List[Byte]",
    "xs.add(256)",
    "element type Byte",
    "List[Byte].add(an Int literal no Byte holds)"
  )
  assertCollectionCallClean("xs: in List[Byte]", "xs.add(0u8)", "List[Byte].add(a Byte literal)")
  assertCollectionCallClean("xs: in List[Shape], sq: in Square", "xs.add(sq)", "List[Shape].add(an implementor)")
  assertCollectionCallClean("xs: in List[List[Int]]", "xs.add([1, 2])", "List[List[Int]].add(a bracket literal)")
}

test "two-argument List.add checks the index and the element (#7969)" {
  assertCollectionCallClean("xs: in List[Item], it: in Item", "xs.add(0, it)", "List[Item].add(Int, Item)")
  assertCollectionCallClean("xs: in List[Long]", "xs.add(0, 5)", "List[Long].add(0, 5) widens the element")
  assertCollectionCallMismatch(
    "xs: in List[Item], s: in String",
    "xs.add(0, s)",
    "element type Item",
    "List[Item].add(Int, String)"
  )
  assertCollectionCallMismatch(
    "xs: in List[Item], it: in Item",
    "xs.add(\"0\", it)",
    "the index type Int",
    "List[Item].add(String, Item)"
  )
}

test "List element lookups check their argument against the element type (#7969)" {
  val members = ["contains", "indexOf", "lastIndexOf", "remove"]
  for m in members {
    assertCollectionCallClean("xs: in List[Item], it: in Item", "val _ = xs." + m + "(it)", "List[Item]." + m + "(Item)")
    assertCollectionCallClean(
      "xs: in List[Long], i: in Int",
      "val _ = xs." + m + "(i)",
      "List[Long]." + m + "(Int) widens"
    )
    assertCollectionCallMismatch(
      "xs: in List[Item], s: in String",
      "val _ = xs." + m + "(s)",
      "'." + m + "' does not match List[Item]'s element type Item",
      "List[Item]." + m + "(String)"
    )
  }
  assertCollectionCallClean("xs: in List[Item], i: in Int", "xs.removeAt(i)", "List.removeAt(Int)")
  assertCollectionCallMismatch(
    "xs: in List[Item], it: in Item",
    "xs.removeAt(it)",
    "the index type Int",
    "List.removeAt(Item)"
  )
}

test "Map members check keys and values against the receiver's type arguments (#7969)" {
  assertCollectionCallClean(
    "m: in Map[String, Item], it: in Item",
    "m.add(\"k\", it)",
    "Map[String, Item].add(String, Item)"
  )
  assertCollectionCallClean("m: in Map[Long, Long], i: in Int", "m.add(i, i)", "Map[Long, Long].add(Int, Int) widens")
  assertCollectionCallMismatch(
    "m: in Map[String, Item]",
    "m.add(\"k\", \"v\")",
    "does not match Map[String, Item]'s value type Item",
    "Map[String, Item].add(String, String)"
  )
  assertCollectionCallMismatch(
    "m: in Map[String, Item], it: in Item",
    "m.add(1, it)",
    "does not match Map[String, Item]'s key type String",
    "Map[String, Item].add(Int, Item)"
  )
  for m in ["containsKey", "remove"] {
    assertCollectionCallClean("m: in Map[String, Item]", "val _ = m." + m + "(\"k\")", "Map." + m + "(String)")
    assertCollectionCallMismatch(
      "m: in Map[String, Item], it: in Item",
      "val _ = m." + m + "(it)",
      "key type String",
      "Map." + m + "(Item)"
    )
  }
}

test "Set members check their argument against the element type (#7969)" {
  for m in ["add", "contains", "remove"] {
    assertCollectionCallClean("s: in Set[Item], it: in Item", "val _ = s." + m + "(it)", "Set[Item]." + m + "(Item)")
    assertCollectionCallMismatch(
      "s: in Set[Item], x: in String",
      "val _ = s." + m + "(x)",
      "does not match Set[Item]'s element type Item",
      "Set[Item]." + m + "(String)"
    )
  }
}

test "a collection member call in a generic body checks against the type parameter (#7969)" {
  val ok = "package P\nimport Std.CollectionsHost\nrecord Box[T] { v: T }\n" +
    "func f[T](xs: in List[T], x: in T, bs: in List[Box[T]]): Unit {\n  xs.add(x)\n  bs.add(Box(v = x))\n  val _ = xs.contains(x)\n}\n"
  val okCr = checkWithImportedPackages(parse(ok).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(okCr), 0, "List[T] and List[Box[T]] take T and Box[T]: clean (" + diagCodesOf(okCr) + ")")
  val bad = "package P\nimport Std.CollectionsHost\nrecord Box[T] { v: T }\n" +
    "func f[T](bs: in List[Box[T]], s: in String): Unit {\n  bs.add(s)\n}\n"
  val badCr = checkWithImportedPackages(parse(bad).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(badCr, "T0043"), 1, "List[Box[T]].add(String): one T0043 (" + diagCodesOf(badCr) + ")")
  assertTrue(
    Str.contains(diagMessageFor(badCr, "T0043"), "element type Box[T]"),
    "the T0043 names Box[T]: " + diagMessageFor(badCr, "T0043")
  )
}

test "a lambda added to a list of functions is typed by the element type (#7969)" {
  assertCollectionCallClean("fs: in List[(Int) -> Int]", "fs.add({ n -> n + 1 })", "an (Int) -> Int lambda")
  assertCollectionCallMismatch(
    "fs: in List[(Int) -> Int]",
    "fs.add({ n -> n == 1 })",
    "element type (Int) -> Int",
    "an (Int) -> Bool lambda"
  )
}

test "a same-named local List is not checked as the stdlib collection (#7969)" {
  val src = "package P\nrecord List[T] { }\nfunc f(xs: in List[Int], s: in String): Unit {\n  xs.add(s)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0043"), 0, "a local record List's add is not the stdlib member")
}

// ── The built-in `Task[T]` handle (docs/68 §3) ───────────────────────────────
func taskProgram(body: in String): String {
  "package P\nasync func g(): Int { 1 }\nasync func u(): Unit { }\n" + body
}

test "spawn of an async call is a Task[R], and annotating it as such is clean" {
  val cr = parseCheck(
    taskProgram("func f(): Unit {\n  val t: Task[Int] = spawn g()\n  val k: Task[Unit] = spawn u()\n}\n")
  )
  assertEqualInt(diagCount(cr), 0, "spawn g(): Task[Int], spawn u(): Task[Unit]")
}

test "a spawn handle is not its result: it does not satisfy an Int" {
  val cr = parseCheck(taskProgram("func f(): Unit {\n  val n: Int = spawn g()\n}\n"))
  assertTrue(diagCount(cr) > 0, "Task[Int] is not an Int")
  assertTrue(diagMessagesContain(cr, "Task[Int]"), "the diagnostic names the handle type: " + diagCodesOf(cr))
}

test "await of a Task[R] yields R" {
  val ok = parseCheck(taskProgram("func f(): Unit {\n  val t = spawn g()\n  val n: Int = await t\n}\n"))
  assertEqualInt(diagCount(ok), 0, "await t: Int")
  val bad = parseCheck(taskProgram("func f(): Unit {\n  val t = spawn g()\n  val s: String = await t\n}\n"))
  assertTrue(diagCount(bad) > 0, "await t is not a String")
}

test "await spawn and a direct async call both give the callee's result" {
  val cr = parseCheck(
    taskProgram(
      "func f(): Unit {\n  val a: Int = await spawn g()\n  val b: Int = await g()\n  val c: Int = g()\n}\n"
    )
  )
  assertEqualInt(diagCount(cr), 0, "await spawn g(), await g() and g() are Int")
}

test "a generic over a Task[T] infers T from the handle" {
  val cr = parseCheck(
    taskProgram(
      "func unwrap[T](t: in Task[T]): T { await t }\nfunc f(): Unit {\n  val n: Int = unwrap(spawn g())\n}\n"
    )
  )
  assertEqualInt(diagCount(cr), 0, "unwrap(spawn g()): Int, T bound to Int through Task[T]")
}

test "a Task[R] handle satisfies the bare Task extern, and the bare Task satisfies Task[Unit]" {
  val src = taskProgram(
    "extern type Task = \"System.Threading.Tasks.Task\"\n" + "func waitOn(t: in Task): Unit { }\n" +
      "func back(b: in Task): Task[Unit] { b }\n" +
      "func f(): Unit {\n  val t = spawn g()\n  waitOn(t)\n  waitOn(spawn u())\n}\n"
  )
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "handle to bare Task parameter, bare Task to Task[Unit]: " + diagCodesOf(cr))
}

test "a package's own generic Task type wins over the built-in" {
  val cr = parseCheck("package P\nrecord Task[T] {\n  v: T\n}\nfunc f(t: in Task[Int]): Int { t.v }\n")
  assertEqualInt(diagCount(cr), 0, "the user's Task[T] record resolves and has its own field: " + diagCodesOf(cr))
}

test "a spawn handle is not recorded as a source type for the middle end" {
  val cr = parseCheck(
    taskProgram(
      "func w[T](t: in T, n: in Int): Int { n }\nfunc f(): Unit {\n  val t = spawn g()\n  val r = w(t, 1)\n}\n"
    )
  )
  assertEqualInt(diagCount(cr), 0, "a generic called with a handle checks clean")
  assertEqualInt(
    cr.symbols.genericCallTypeArgSites.count,
    0,
    "no type-argument site names the handle type: no backend can spell Task[Int]"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// array[N, T] (D167).
// ─────────────────────────────────────────────────────────────────────────────
test "an array's length is part of its type" {
  val same = "package P\nfunc f(a: in array[3, Int]): array[3, Int] { a }\n"
  assertEqualInt(diagCount(parseCheck(same)), 0, "same length: clean (" + diagCodesOf(parseCheck(same)) + ")")
  val diff = "package P\nfunc f(a: in array[3, Int]): array[4, Int] { a }\n"
  assertTrue(
    hasDiagCode(parseCheck(diff), "T0070"),
    "a differing length does not match the return type (" + diagCodesOf(parseCheck(diff)) + ")"
  )
  val named = "package P\nval SIZE: Int = 3\nfunc f(a: in array[SIZE, Int]): array[3, Int] { a }\n"
  assertEqualInt(diagCount(parseCheck(named)), 0, "a constant length folds (" + diagCodesOf(parseCheck(named)) + ")")
}

test "a bracket literal builds an array of exactly N elements (T0155)" {
  val ok = "package P\nfunc f(): array[3, Int] {\n  val a: array[3, Int] = [1, 2, 3]\n  a\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "three elements: clean (" + diagCodesOf(parseCheck(ok)) + ")")
  val few = "package P\nfunc f(): Int {\n  val a: array[3, Int] = [1, 2]\n  a[0]\n}\n"
  assertEqualInt(countDiagCode(parseCheck(few), "T0155"), 1, "two elements for array[3, Int]")
  val many = "package P\nfunc f(): array[2, Int] { [1, 2, 3] }\n"
  assertEqualInt(countDiagCode(parseCheck(many), "T0155"), 1, "a return value")
  val arg = "package P\nfunc g(a: in array[3, Int]): Int { a[0] }\nfunc f(): Int { g([1, 2, 3, 4]) }\n"
  assertEqualInt(countDiagCode(parseCheck(arg), "T0155"), 1, "an argument")
  val field = "package P\nrecord R { a: array[2, Int] }\nfunc f(): R { R(a = [1, 2, 3]) }\n"
  assertEqualInt(countDiagCode(parseCheck(field), "T0155"), 1, "a field")
  val nested = "package P\nfunc f(): array[2, array[2, Int]] { [[1, 2], [3]] }\n"
  assertEqualInt(countDiagCode(parseCheck(nested), "T0155"), 1, "a nested row")
  val elem = "package P\nfunc f(): array[2, Int] { [1, \"x\"] }\n"
  assertTrue(hasDiagCode(parseCheck(elem), "T0041"), "an element of the wrong type")
}

test "a declaration without an initializer needs an element type with a zero (T0156)" {
  val ok = "package P\nenum M {\n  case A\n  case B\n}\nrecord V { x: Float\n y: Int = 2 }\ntype C = Int range 0 ..= 9\nfunc f() {\n  var a: array[2, Int]\n  var b: array[2, Float]\n  var c: array[2, M]\n  var d: array[2, V]\n  var e: array[2, array[2, Bool]]\n  var g: array[2, C]\n  a[0] = 1\n}\n"
  assertEqualInt(
    diagCount(parseCheck(ok)),
    0,
    "scalars, enums, records, nested arrays, ranges holding 0: clean (" + diagCodesOf(parseCheck(ok)) + ")"
  )
  val str = "package P\nfunc f() {\n  var a: array[2, String]\n  a[0] = \"x\"\n}\n"
  assertEqualInt(countDiagCode(parseCheck(str), "T0156"), 1, "a String has no zero")
  val union = "package P\nunion U {\n  case X\n  case Y(n: Int)\n}\nfunc f() {\n  var a: array[2, U]\n  a[0] = X\n}\n"
  assertEqualInt(countDiagCode(parseCheck(union), "T0156"), 1, "a union has no zero")
  val range = "package P\ntype C = Int range 1 ..= 9\nfunc f() {\n  var a: array[2, C]\n  a[0] = C.from(3)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(range), "T0156"), 1, "a range excluding zero has no zero")
  val field = "package P\nrecord R { a: array[2, String] }\n"
  assertEqualInt(countDiagCode(parseCheck(field), "T0156"), 1, "a field with no default")
  val withDefault = "package P\nrecord R { a: array[2, String] = [\"a\", \"b\"] }\n"
  assertEqualInt(
    diagCount(parseCheck(withDefault)),
    0,
    "a default makes the zero unnecessary (" + diagCodesOf(parseCheck(withDefault)) + ")"
  )
  val initialized = "package P\nfunc f() {\n  var a: array[2, String] = [\"a\", \"b\"]\n  a[0] = \"c\"\n}\n"
  assertEqualInt(
    diagCount(parseCheck(initialized)),
    0,
    "an initializer makes it unnecessary (" + diagCodesOf(parseCheck(initialized)) + ")"
  )
}

test "an element is written through a var local, an out or inout parameter or a var field (T0157)" {
  val ok = "package P\nref record R { var a: array[2, Int] }\nfunc f(p: inout array[2, Int], q: out array[2, Int], r: in R) {\n  var l: array[2, Int] = [1, 2]\n  l[0] = 1\n  p[0] = 2\n  q = [0, 0]\n  q[1] = 3\n  r.a[0] = 4\n  l[1] += 1\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "writable places: clean (" + diagCodesOf(parseCheck(ok)) + ")")
  val valLocal = "package P\nfunc f() {\n  val l: array[2, Int] = [1, 2]\n  l[0] = 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(valLocal), "T0157"), 1, "a val local")
  val inParam = "package P\nfunc f(p: in array[2, Int]) {\n  p[0] = 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(inParam), "T0157"), 1, "an in parameter")
  val valField = "package P\nrecord R { a: array[2, Int] = [1, 2] }\nfunc f(r: in R) {\n  r.a[0] = 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(valField), "T0157"), 1, "a field that is not var")
  val compound = "package P\nfunc f(p: in array[2, Int]) {\n  p[0] += 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(compound), "T0157"), 1, "a compound assignment")
  val call = "package P\nfunc g(): array[2, Int] { [1, 2] }\nfunc f() {\n  g()[0] = 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(call), "T0157"), 1, "a call result")
  val nested = "package P\nfunc f(p: in array[2, array[2, Int]]) {\n  p[0][1] = 1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(nested), "T0157"), 1, "an element of a nested array through an in parameter")
  val argToInout = "package P\nfunc g(p: inout array[2, Int]) {\n  p[0] = 1\n}\nfunc f() {\n  val l: array[2, Int] = [1, 2]\n  g(l)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(argToInout), "T0085"), 1, "a val array passed to inout")
}

test "an array is indexed by an integer or an integer range subtype (T0158)" {
  val ok = "package P\ntype Slot = Int range 0 ..= 1\nfunc f(a: in array[2, Int], s: in Slot, i: in Int): Int { a[s] + a[i] + a[0] }\n"
  assertEqualInt(
    diagCount(parseCheck(ok)),
    0,
    "Int, a range subtype, a literal: clean (" + diagCodesOf(parseCheck(ok)) + ")"
  )
  val str = "package P\nfunc f(a: in array[2, Int]): Int { a[\"x\"] }\n"
  assertEqualInt(countDiagCode(parseCheck(str), "T0158"), 1, "a String index")
  val flt = "package P\nfunc f(a: in array[2, Int], i: in Float): Int { a[i] }\n"
  assertEqualInt(countDiagCode(parseCheck(flt), "T0158"), 1, "a Float index")
  val wideOk = "package P\nalias Idx = Int\ntype Wide = Long range 0 ..= 1\nfunc f(a: in array[2, Int], l: in Long, b: in Byte, n: in Idx, w: in Wide): Int { a[l] + a[b] + a[n] + a[w] + a[1i64] + a[1u8] }\n"
  assertEqualInt(
    diagCount(parseCheck(wideOk)),
    0,
    "Long, Byte, an alias of Int, a Long-based range subtype, suffixed literals (" + diagCodesOf(parseCheck(wideOk)) +
      ")"
  )
}

test "a collection element is not a writable array place (T0157)" {
  val list = "package P\nfunc f(xs: in slice[array[2, Int]]) {\n  xs[0][1] = 5\n}\n"
  assertEqualInt(countDiagCode(parseCheck(list), "T0157"), 1, "an element of a slice of arrays")
  // An element of a writable array is a place (#8180); one of an `in` array is not.
  val byRef = "package P\nfunc g(p: inout array[2, Int]) {\n  p[0] = 1\n}\nfunc f(xs: inout array[2, array[2, Int]]) {\n  g(xs[0])\n}\n"
  assertEqualInt(
    diagCount(parseCheck(byRef)),
    0,
    "an element of a writable array (" + diagCodesOf(parseCheck(byRef)) + ")"
  )
  val inElem = "package P\nfunc g(p: inout array[2, Int]) {\n  p[0] = 1\n}\nfunc f(xs: in array[2, array[2, Int]]) {\n  g(xs[0])\n}\n"
  assertEqualInt(countDiagCode(parseCheck(inElem), "T0157"), 1, "an element of an `in` array")
  val sliceElem = "package P\nfunc g(p: inout array[2, Int]) {\n  p[0] = 1\n}\nfunc f(xs: in slice[array[2, Int]]) {\n  g(xs[0])\n}\n"
  assertEqualInt(countDiagCode(parseCheck(sliceElem), "T0157"), 1, "an element of a slice of arrays")
  val okInout = "package P\nref record R { var a: array[2, Int] }\nfunc g(p: inout array[2, Int]) {\n  p[0] = 1\n}\nfunc f(r: in R, q: inout array[2, Int]) {\n  g(r.a)\n  g(q)\n}\n"
  assertEqualInt(
    diagCount(parseCheck(okInout)),
    0,
    "a field and an inout parameter (" + diagCodesOf(parseCheck(okInout)) + ")"
  )
}

test "an array has no members but length and toSlice (T0113)" {
  val bad = "package P\nfunc f(a: in array[2, Int]) {\n  a.add(1)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bad), "T0113"), 1, "a method call")
  val field = "package P\nfunc f(a: in array[2, Int]): Int { a.size }\n"
  assertEqualInt(countDiagCode(parseCheck(field), "T0113"), 1, "a field")
}

test "== on arrays compares element by element and rejects function elements (T0153)" {
  val ok = "package P\nfunc f(a: in array[2, Int], b: in array[2, Int]): Bool { a == b and a != b }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "clean (" + diagCodesOf(parseCheck(ok)) + ")")
  val fns = "package P\nfunc f(a: in array[2, (Int) -> Int], b: in array[2, (Int) -> Int]): Bool { a == b }\n"
  assertEqualInt(countDiagCode(parseCheck(fns), "T0153"), 1, "an array of functions has no ==")
  val mismatch = "package P\nfunc f(a: in array[2, Int], b: in array[3, Int]): Bool { a == b }\n"
  assertEqualInt(countDiagCode(parseCheck(mismatch), "T0032"), 1, "arrays of different lengths")
}

test ".length and .toSlice() on an array" {
  val src = "package P\nfunc f(a: in array[5, Int]): Int {\n  val s = a.toSlice()\n  a.length + s.length\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "clean (" + diagCodesOf(parseCheck(src)) + ")")
  val bad = "package P\nfunc f(a: in array[5, Int]): slice[String] { a.toSlice() }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0070"), "toSlice yields slice[Int] (" + diagCodesOf(parseCheck(bad)) + ")")
}

test "a type with an array field derives no equals, hash, show or ordering (T0159)" {
  val bad = "package P\n@derive(Equals)\nrecord R { a: array[2, Int] }\n"
  assertEqualInt(
    countDiagCode(parseCheck(bad), "T0159"),
    1,
    "a record deriving Equals (" + diagCodesOf(parseCheck(bad)) + ")"
  )
  val union = "package P\n@derive(Show)\nunion U {\n  case A(a: array[2, Int])\n  case B\n}\n"
  assertEqualInt(countDiagCode(parseCheck(union), "T0159"), 1, "a union deriving Show")
  val ok = "package P\nrecord R { a: array[2, Int] }\nfunc f(x: in R, y: in R): Bool { x == y }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "== needs no derive (" + diagCodesOf(parseCheck(ok)) + ")")
  val nested = "package P\nrecord Inner { a: array[2, Int] }\n@derive(Equals)\nrecord Outer { i: Inner }\n"
  assertEqualInt(countDiagCode(parseCheck(nested), "T0159"), 1, "an array reached through a nested record")
  val viaSlice = "package P\n@derive(Equals)\nrecord R { a: slice[array[2, Int]] }\n"
  assertEqualInt(countDiagCode(parseCheck(viaSlice), "T0159"), 1, "an array inside a slice")
  val viaTuple = "package P\n@derive(Equals)\nrecord R { a: (Int, array[2, Int]) }\n"
  assertEqualInt(countDiagCode(parseCheck(viaTuple), "T0159"), 1, "an array inside a tuple")
  val viaAlias = "package P\nalias Row = array[2, Int]\n@derive(Equals)\nrecord R { a: Row }\n"
  assertEqualInt(countDiagCode(parseCheck(viaAlias), "T0159"), 1, "an array behind an alias")
}

test "a zero value is not built for a record with an invariant (T0156)" {
  val bad = "package P\nrecord Inv { x: Int\n invariant: x >= 0 }\nfunc f() {\n  var a: array[2, Inv]\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bad), "T0156"), 1, "a record with an invariant")
  val ok = "package P\nrecord Plain { x: Int }\nfunc f() {\n  var a: array[2, Plain]\n}\n"
  assertEqualInt(
    diagCount(parseCheck(ok)),
    0,
    "a record without one is zero filled (" + diagCodesOf(parseCheck(ok)) + ")"
  )
}

test "a value-generic array length is bound per call and checked per specialisation" {
  val body = "package P\nfunc f[N: Nat](a: in array[N, Int], b: in array[N, Int]): Int {\n  var c = a\n  c[0] = b[0]\n  var t = 0\n  for x in c {\n    t = t + x\n  }\n  if a == b {\n    t = t + N\n  }\n  t + a.length\n}\n"
  val bodyCr = parseCheck(body)
  assertEqualInt(diagCount(bodyCr), 0, "a value-generic body is clean (" + diagCodesOf(bodyCr) + ")")
  val call = "package P\nfunc f[N: Nat](a: in array[N, Int]): array[N, Int] = a\nfunc g(): Int {\n  val a: array[3, Int] = [1, 2, 3]\n  val r: array[3, Int] = f(a)\n  r.length\n}\n"
  val callCr = parseCheck(call)
  assertEqualInt(diagCount(callCr), 0, "the result has the bound length (" + diagCodesOf(callCr) + ")")
  val clash = "package P\nfunc f[N: Nat](a: in array[N, Int], b: in array[N, Int]): Int = 0\nfunc g(): Int {\n  val a: array[3, Int] = [1, 2, 3]\n  val b: array[4, Int] = [1, 2, 3, 4]\n  f(a, b)\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(clash), "T0043"),
    1,
    "two lengths for one N (" + diagCodesOf(parseCheck(clash)) + ")"
  )
  val nonConst = "package P\nfunc size(): Int = 3\nval M: Int = size()\nfunc first(a: in array[M, Int]): Int = 0\n"
  assertEqualInt(
    countDiagCode(parseCheck(nonConst), "T0160"),
    1,
    "a length that is neither a constant nor a value generic parameter (" + diagCodesOf(parseCheck(nonConst)) + ")"
  )
}

test "an explicit value-generic length is checked against the arguments" {
  val ok = "package P\nfunc f[N: Nat](a: in array[N, Int]): array[N, Int] = a\nfunc g(): Int {\n  val a: array[3, Int] = [1, 2, 3]\n  val r: array[3, Int] = f[3](a)\n  r.length\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "a matching explicit length (" + diagCodesOf(okCr) + ")")
  val bad = "package P\nfunc f[N: Nat](a: in array[N, Int]): Int = 0\nfunc g(): Int {\n  val a: array[5, Int] = [1, 2, 3, 4, 5]\n  f[3](a)\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0043"), 1, "an argument of another length (" + diagCodesOf(badCr) + ")")
  assertTrue(Str.contains(diagCodesOf(badCr), "'N' = 3"), "the message names the explicit length")
}

test "a value-generic length no argument gives is T0110" {
  val src = "package P\nfunc make[N: Nat](): array[N, Int] {\n  var r: array[N, Int]\n  r\n}\nfunc g(): Int {\n  val m = make()\n  0\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0110"), 1, "the length cannot be inferred (" + diagCodesOf(cr) + ")")
  val explicit = "package P\nfunc make[N: Nat](): array[N, Int] {\n  var r: array[N, Int]\n  r\n}\nfunc g(): Int {\n  val m = make[4]()\n  m.length\n}\n"
  val ecr = parseCheck(explicit)
  assertEqualInt(diagCount(ecr), 0, "an explicit length (" + diagCodesOf(ecr) + ")")
}

test "a record's value generic parameter sizes its array fields" {
  val src = "package P\nref record FixedVec[T, N: Nat] {\n  var items: array[N, T]\n  func last(self: in FixedVec[T, N]): T = self.items[N - 1]\n}\nfunc g(): Int {\n  val a: array[3, Int] = [1, 2, 3]\n  val v = FixedVec(items = a)\n  val z: FixedVec[String, 2] = FixedVec(items = [\"a\", \"b\"])\n  v.items.length + v.last()\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "a record with a length parameter (" + diagCodesOf(cr) + ")")
  assertEqualInt(
    cr.symbols.valueRecordCtorSites.count,
    2,
    "each construction's lengths are recorded for the middle end"
  )
  val nonConst = "package P\nfunc g(): Int {\n  val n = 4\n  var a: array[n, Int]\n  a.length\n}\n"
  assertFalse(
    Str.contains(diagCodesOf(parseCheck(nonConst)), "#8149"),
    "a non-constant length is not blamed on a type's value parameter (" + diagCodesOf(parseCheck(nonConst)) + ")"
  )
}

test "an instance's length comes from a field, the expected type or a constant" {
  val src = "package P\nval Width = 4\nref record Grid[W: Nat] {\n  var cells: array[W, Int]\n}\nfunc g(): Int {\n  val a: Grid[Width] = Grid()\n  val b: Grid[2] = Grid()\n  a.cells.length + b.cells.length\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "zero filled at the expected length (" + diagCodesOf(cr) + ")")
  assertEqualInt(cr.symbols.valueTypeArgSites.count, 1, "a constant length argument is recorded with its value")
  val mismatch = "package P\nref record Grid[W: Nat] {\n  var cells: array[W, Int]\n}\nfunc g(): Int {\n  val a: array[3, Int] = [1, 2, 3]\n  val b: Grid[4] = Grid(cells = a)\n  0\n}\n"
  assertTrue(diagCount(parseCheck(mismatch)) > 0, "two instances of different lengths are different types")
}

test "two fields giving a record's length different values is T0043" {
  val src = "package P\nrecord Two[N: Nat] {\n  a: array[N, Int]\n  b: array[N, Int]\n}\nfunc g(): Int {\n  val x: array[2, Int] = [1, 2]\n  val y: array[3, Int] = [1, 2, 3]\n  val t = Two(a = x, b = y)\n  0\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "the conflict is reported (" + diagCodesOf(cr) + ")")
  assertEqualInt(countDiagCode(cr, "T0110"), 0, "and not as an uninferable parameter")
}

test "a length argument of the wrong kind is T0163" {
  val src = "package P\nrecord FixedVec[T, N: Nat] {\n  items: array[N, T]\n}\nfunc f(v: in FixedVec[Int, String]): Int = 0\nfunc g(v: in FixedVec[3, 3]): Int = 0\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0163"), 2, "a type for a length and a length for a type (" + diagCodesOf(cr) + ")")
}

test "a union's, opaque type's or protected type's value parameter sizes an array" {
  val u = "package P\nunion Shape[N: Nat] {\n  case Poly(pts: array[N, Float])\n  case Dot\n}\nfunc f(s: in Shape[3]): Int = 0\nfunc g(): Int {\n  val a: array[2, Float] = [1.0, 2.0]\n  f(Poly(pts = a))\n}\n"
  val ucr = parseCheck(u)
  assertEqualInt(countDiagCode(ucr, "T0160"), 0, "a union case field (" + diagCodesOf(ucr) + ")")
  assertEqualInt(countDiagCode(ucr, "T0043"), 1, "a Shape[2] where a Shape[3] is expected (" + diagCodesOf(ucr) + ")")
  val o = "package P\nopaque type Buf[N: Nat] {\n  bytes: array[N, Byte]\n}\n"
  assertEqualInt(parseCheck(o).diagnostics.count, 0, "an opaque type's field (" + diagCodesOf(parseCheck(o)) + ")")
  val p = "package P\nprotected type Ring[N: Nat] {\n  var slots: array[N, Int]\n  entry size(): Int {\n    0\n  }\n}\n"
  val pcr = parseCheck(p)
  assertEqualInt(pcr.diagnostics.count, 0, "a protected type's field and member (" + diagCodesOf(pcr) + ")")
  val pubP = "package P\npub protected type Ring[N: Nat] {\n  var slots: array[N, Int]\n  entry size(): Int {\n    0\n  }\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(pubP), "T0168"),
    1,
    "a pub protected type with a length (" + diagCodesOf(parseCheck(pubP)) + ")"
  )
}

test "a protected invariant is type-checked" {
  val bad = "package P\nprotected type Gauge {\n  var level: Float = 0.1f32\n  invariant: level <= \"x\"\n  entry read(): Float {\n    level\n  }\n}\n"
  val badCr = parseCheck(bad)
  assertTrue(diagCount(badCr) > 0, "comparing a Float field with a String is an error (" + diagCodesOf(badCr) + ")")
  val notBool = "package P\nprotected type Gauge {\n  var level: Int = 1\n  invariant: level + 1\n  entry read(): Int {\n    level\n  }\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(notBool), "T0132"),
    1,
    "an invariant that is not Bool (" + diagCodesOf(parseCheck(notBool)) + ")"
  )
  val ok = "package P\nprotected type Gauge {\n  var level: Float = 0.1f32\n  invariant: level <= 0.1 and level >= 0.0\n  entry read(): Float {\n    level\n  }\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "fields by bare name and Float literals (" + diagCodesOf(okCr) + ")")
}

test "a protected type's array field follows the zero-fill rule" {
  val ok = "package P\nprotected type T {\n  var hits: array[3, Int]\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "a zeroable element (" + diagCodesOf(okCr) + ")")
  val ctor = "package P\nopaque type B {\n  xs: array[2, Int]\n}\nprotected type T {\n  var hits: array[3, Int]\n}\nfunc mk(): Int {\n  val b = B()\n  val t = T()\n  0\n}\n"
  val ctorCr = parseCheck(ctor)
  assertEqualInt(
    countDiagCode(ctorCr, "T0105"),
    0,
    "a zero-filled field is not a required argument (" + diagCodesOf(ctorCr) + ")"
  )
  val bad = "package P\nprotected type T {\n  var names: array[2, String]\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(bad), "T0156"),
    1,
    "an element with no zero (" + diagCodesOf(parseCheck(bad)) + ")"
  )
}

test "a generic record's array field is zero filled per construction (#8042)" {
  val decl = "package P\nref record Box[T] {\n  var data: array[2, T]\n  tag: Int\n}\n"
  val ok = decl + "func mk(): Int {\n  val b: Box[Int] = Box(tag = 1)\n  b.data[0]\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "an Int element has a zero (" + diagCodesOf(okCr) + ")")
  assertEqualInt(okCr.symbols.arrayCtorZeroArgs.count, 1, "the construction passes the zero")
  val noZero = decl + "func mk(): Int {\n  val b: Box[String] = Box(tag = 1)\n  b.tag\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(noZero), "T0105"),
    1,
    "a String element has no zero (" + diagCodesOf(parseCheck(noZero)) + ")"
  )
  val lit = decl + "func mk(): Int {\n  val b = Box(data = [1, 2], tag = 0)\n  b.data[1]\n}\n"
  val litCr = parseCheck(lit)
  assertEqualInt(diagCount(litCr), 0, "a bracket literal binds T (" + diagCodesOf(litCr) + ")")
  val given = decl + "func mk(): Int {\n  val b = Box(data = [1, 2], tag = 0)\n  b.tag\n}\n"
  assertEqualInt(parseCheck(given).symbols.arrayCtorZeroArgs.count, 0, "a given field is not filled")
}

test "toSlice on an array is called, not referenced" {
  val bare = "package P\nfunc f(a: in array[3, Int]): Int {\n  val g = a.toSlice\n  0\n}\n"
  val cr = parseCheck(bare)
  assertEqualInt(countDiagCode(cr, "T0113"), 1, "a bare toSlice (" + diagCodesOf(cr) + ")")
  assertTrue(Str.contains(diagCodesOf(cr), "is called, not referenced"), "the message says to call it")
  val wrapped = "package P\nfunc f(a: in array[3, Int]): Int {\n  val g = { -> a.toSlice() }\n  g().length\n}\n"
  val wcr = parseCheck(wrapped)
  assertEqualInt(diagCount(wcr), 0, "a lambda that calls it (" + diagCodesOf(wcr) + ")")
}

test "an array element passed to out or inout needs a writable array" {
  val bad = "package P\nfunc bump(x: inout Int) {\n  x = x + 10\n}\nfunc f(p: in array[2, Int]) {\n  bump(p[0])\n}\nfunc g() {\n  val a: array[2, Int] = [1, 2]\n  bump(a[1])\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bad), "T0157"), 2, "an element of an in parameter and of a val")
  val ok = "package P\nfunc bump(x: inout Int) {\n  x = x + 10\n}\nfunc f(p: inout array[2, Int]) {\n  bump(p[0])\n  var a: array[2, Int] = [1, 2]\n  bump(a[1])\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "an inout parameter and a var local (" + diagCodesOf(okCr) + ")")
}

test "an array is found at any depth and a recursive shape is T0160" {
  val deep = "package P\nrecord F {\n  arr: array[2, Int]\n}\nrecord E {\n  f: (Int, (Int, (Int, (Int, (Int, (Int, (Int, (Int, (Int, F)))))))))\n}\n@derive(Equals)\nrecord R {\n  e: (Int, (Int, (Int, E)))\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(deep), "T0159"),
    1,
    "an array twelve levels down (" + diagCodesOf(parseCheck(deep)) + ")"
  )
  val plain = "package P\nrecord G {\n  x: Int\n}\n@derive(Equals)\nrecord R {\n  g: (Int, (Int, (Int, (Int, (Int, (Int, (Int, (Int, (Int, (Int, G))))))))))\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(plain), "T0159"),
    0,
    "no array at any depth (" + diagCodesOf(parseCheck(plain)) + ")"
  )
  val rec = "package P\nunion Tree {\n  case Leaf(a: array[2, Int])\n  case Node(l: Tree, r: Tree)\n}\nfunc same(x: in Tree, y: in Tree): Bool {\n  x == y\n}\n"
  assertEqualInt(
    countDiagCode(parseCheck(rec), "T0160"),
    1,
    "== on a recursive union holding an array (" + diagCodesOf(parseCheck(rec)) + ")"
  )
}

test "== on a union, tuple or option that holds an array is built element by element" {
  val ok = "package P\nunion U {\n  case A(a: array[2, Int])\n  case B\n}\nfunc f(x: in U, y: in U, p: in (Int, array[2, Int]), q: in (Int, array[2, Int])): Bool {\n  x == y and p != q\n}\n"
  val cr = parseCheck(ok)
  assertEqualInt(diagCount(cr), 0, "clean (" + diagCodesOf(cr) + ")")
  assertEqualInt(cr.symbols.wrapEqSites.count, 2, "both comparisons are recorded")
  val fns = "package P\nfunc f(p: in (array[2, (Int) -> Int], Int), q: in (array[2, (Int) -> Int], Int)): Bool { p == q }\n"
  assertEqualInt(countDiagCode(parseCheck(fns), "T0153"), 1, "a function inside is still T0153")
}

// #7828: a method call that leaves out a defaulted argument records the
// parameter count of the overload it resolved to, so every backend binds the
// same overload; an overload taking exactly the written arguments wins over
// one that fills the rest from defaults, as for a free function.
// The DefPath key of the declaration each call resolved to (`Pkg::name(params)`, receiver included),
// which the typed IR binds the call to.
func calleeKeys(cr: in CheckResult): List[String] {
  val acc: List[String] = newList()
  for node in mapKeys(cr.symbols.calleeByNode) {
    match mapGet(cr.symbols.calleeByNode, node) {
      case Some(id) -> match defPathKeyOf(cr.symbols.interner, id) { case Some(k) -> acc.add(k); case None -> () }
      case None -> ()
    }
  }
  acc
}

// The number of callees taking `n` parameters, receiver included.
func calleesTaking(cr: in CheckResult, n: in Int): Int {
  var count = 0
  for k in calleeKeys(cr) {
    if defPathParamCount(k) == n {
      count = count + 1
    }
  }
  count
}

test "a method call omitting a default records the resolved overload (#7828)" {
  val exactSrc = "package P\nrecord O {\n  n: Int\n  func m(self: in O, x: in Int, y: in Int = 2): Int { x + y }\n" +
    "  func m(self: in O, x: in Int): Int { x }\n}\nfunc g(o: in O): Int { o.m(1) }\n"
  val exact = parseCheck(exactSrc)
  assertEqualInt(diagCount(exact), 0, "clean: " + diagCodesOf(exact))
  assertEqualInt(calleesTaking(exact, 2), 1, "o.m(1) resolves to m(x), which takes exactly the written argument")
  assertEqualInt(calleesTaking(exact, 3), 0, "not to m(x, y)")
  val typedSrc = "package P\nrecord O {\n  n: Int\n  func m(self: in O, x: in String): Int { 0 }\n" +
    "  func m(self: in O, x: in Int, y: in Int = 2): Int { x + y }\n" +
    "  func viaSibling(self: in O): Int { m(1) }\n}\nfunc g(o: in O): Int { o.m(1) }\n"
  val typed = parseCheck(typedSrc)
  assertEqualInt(diagCount(typed), 0, "clean: " + diagCodesOf(typed))
  assertEqualInt(calleesTaking(typed, 3), 2, "o.m(1) and the bare m(1) both resolve past m(x: String)")
}

// #8098: a call resolved to a dot-named function binds that function, not the
// receiver type's same-named method, whether or not the call leaves out a
// default.
test "a method call resolved to a dot-named function records it (#8098)" {
  val src = "package P\nrecord O {\n  n: Int\n  func m(self: in O, x: in Int): Int { x }\n}\n" +
    "func O.m(o: in O, x: in Int, y: in Int): Int { x + y }\n" +
    "record E {\n  n: Int\n  func m(self: in E, x: in Int, y: in Int = 2): Int { x + y }\n}\n" +
    "func E.m(e: in E, x: in Int): Int { x }\n" +
    "func g(o: in O, e: in E): Int { o.m(1) + o.m(1, 2) + e.m(1) + e.m(1, 5) }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "clean: " + diagCodesOf(cr))
  var dotNamed = 0
  for k in calleeKeys(cr) {
    if Str.contains(k, "O.m(") or Str.contains(k, "E.m(") {
      dotNamed = dotNamed + 1
    }
  }
  assertEqualInt(dotNamed, 2, "o.m(1, 2) and e.m(1) resolve to the dot-named functions")
}

// #7828: an impl method whose default differs from the interface member's,
// or which only one of the two declares, is T0161 (a warning) at the impl
// method's parameter; equal defaults are not.
func ifaceDefaultSrc(ifaceParam: in String, implParam: in String): String {
  "package P\ninterface Shape {\n  func area(self: in Self, " + ifaceParam + "): Int\n" +
    "  func label(self: in Self, p: in String = \"s\"): String { p }\n}\n" +
    "record Sq { s: Int }\nimpl Shape for Sq {\n  func area(self: in Sq, " +
    implParam +
    "): Int { self.s * k }\n}\n"
}

test "an impl default that differs from the interface's is T0161 (#7828)" {
  val differ = parseCheck(ifaceDefaultSrc("k: in Int = 2", "k: in Int = 3"))
  assertEqualInt(countDiagCode(differ, "T0161"), 1, "different defaults: " + diagCodesOf(differ))
  assertEqualInt(diagCount(differ), 1, "a warning only")
  assertTrue(diagMessagesContain(differ, "has a different default from the one interface 'Shape' declares"), "message")
  val implOnly = parseCheck(ifaceDefaultSrc("k: in Int", "k: in Int = 3"))
  assertEqualInt(countDiagCode(implOnly, "T0161"), 1, "only the impl declares one: " + diagCodesOf(implOnly))
  assertTrue(diagMessagesContain(implOnly, "has a default that interface 'Shape' does not declare"), "message")
  val ifaceOnly = parseCheck(ifaceDefaultSrc("k: in Int = 2", "k: in Int"))
  assertEqualInt(countDiagCode(ifaceOnly, "T0161"), 1, "only the interface declares one: " + diagCodesOf(ifaceOnly))
  assertTrue(diagMessagesContain(ifaceOnly, "has no default, but interface 'Shape' declares one"), "message")
  val same = parseCheck(ifaceDefaultSrc("k: in Int = (1 + 1)", "k: in Int = 1 + 1"))
  assertEqualInt(countDiagCode(same, "T0161"), 0, "the same default written alike: " + diagCodesOf(same))
  val none = parseCheck(ifaceDefaultSrc("k: in Int", "k: in Int"))
  assertEqualInt(diagCount(none), 0, "no defaults at all: " + diagCodesOf(none))
}

test "an impl overriding an interface default method with another default is T0161 (#7828)" {
  val src = "package P\ninterface Shape {\n  func label(self: in Self, p: in String = \"s\"): String { p }\n}\n" +
    "record Sq { s: Int }\nimpl Shape for Sq {\n  func label(self: in Sq, p: in String = \"q\"): String { p }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0161"), 1, "overridden default method: " + diagCodesOf(cr))
  val sameSrc = "package P\ninterface Shape {\n  func label(self: in Self, p: in String = \"s\"): String { p }\n}\n" +
    "record Sq { s: Int }\nimpl Shape for Sq {\n  func label(self: in Sq, p: in String = \"s\"): String { p }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(sameSrc), "T0161"), 0, "the same default")
}

// A default of a restored package the interface does not carry at hand is the `panic(uncarriedDefaultText())` mark,
// which is not compared with another default; a one-sided default still is.
test "T0161 does not compare a default the interface does not carry" {
  val mark = "panic(\"__lyric_uncarried_default\")"
  val src = "package P\n" + "interface Shape {\n  func area(self: in Self, k: in Int = " + mark + "): Int\n}\n" +
    "record Sq { s: Int }\nimpl Shape for Sq {\n  func area(self: in Sq, k: in Int = 3): Int { self.s * k }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0161"), 0, "not compared: " + diagCodesOf(cr))
  val oneSided = "package P\n" + "interface Shape {\n  func area(self: in Self, k: in Int = " + mark + "): Int\n}\n" +
    "record Sq { s: Int }\nimpl Shape for Sq {\n  func area(self: in Sq, k: in Int): Int { self.s * k }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(oneSided), "T0161"), 1, "the impl declares none")
}

// #8085: two methods of one name in one record, interface or impl must
// differ in their number of parameters, as two functions must (T0001);
// overloads of different counts stay valid.
test "same-name methods with one parameter count are T0162 (#8085)" {
  val rec = parseCheck(
    "package P\nrecord R {\n  n: Int\n  func scale(self: in R, x: in Int, f: in Int = 1): Int { x * f }\n" +
      "  func scale(self: in R, x: in String, f: in Int = 2): Int { f }\n}\n"
  )
  assertEqualInt(countDiagCode(rec, "T0162"), 1, "record: " + diagCodesOf(rec))
  assertTrue(diagMessagesContain(rec, "method 'scale' of 'R' has the same number of parameters (3)"), "message")
  val iface = parseCheck(
    "package P\ninterface I {\n  func m(self: in Self, x: in Int): Int\n  func m(self: in Self, x: in String): Int\n}\n"
  )
  assertEqualInt(countDiagCode(iface, "T0162"), 1, "interface: " + diagCodesOf(iface))
  val implSrc = parseCheck(
    "package P\ninterface I {\n  func m(self: in Self, x: in Int): Int\n}\nrecord Q { q: Int }\n" +
      "impl I for Q {\n  func m(self: in Q, x: in Int): Int { x }\n  func m(self: in Q, x: in String): Int { 0 }\n}\n"
  )
  assertEqualInt(countDiagCode(implSrc, "T0162"), 1, "impl: " + diagCodesOf(implSrc))
  val ok = parseCheck(
    "package P\nrecord R {\n  n: Int\n  func scale(self: in R, x: in Int): Int { x }\n" +
      "  func scale(self: in R, x: in Int, f: in Int = 2): Int { x * f }\n}\n"
  )
  assertEqualInt(countDiagCode(ok, "T0162"), 0, "different counts: " + diagCodesOf(ok))
}

// #8282: a call under explicit type arguments is checked against the
// signature they instantiate; it used to reach codegen unchecked (T0120).
test "an explicit type-argument call is checked against its signature (#8282)" {
  val head = "package P\nrecord Box[T] { v: T }\nfunc firstOf[T](b: in Box[T], k: in Int): T { b.v }\n"
  val tooMany = parseCheck(head + "func main(): Unit { val b = Box(v = 1); val _ = firstOf[Int](b, 1, 3) }\n")
  assertEqualInt(countDiagCode(tooMany, "T0042"), 1, "too many: " + diagCodesOf(tooMany))
  val wrongTy = parseCheck(head + "func main(): Unit { val b = Box(v = 1); val _ = firstOf[Int](b, \"s\") }\n")
  assertEqualInt(countDiagCode(wrongTy, "T0043"), 1, "wrong type: " + diagCodesOf(wrongTy))
  val wrongArg = parseCheck(head + "func main(): Unit { val b = Box(v = \"x\"); val _ = firstOf[Int](b, 1) }\n")
  assertEqualInt(countDiagCode(wrongArg, "T0043"), 1, "type argument contradicts the box: " + diagCodesOf(wrongArg))
  val ok = parseCheck(head + "func main(): Unit { val b = Box(v = 1); val _ = firstOf[Int](b, 1) }\n")
  assertEqualInt(diagCount(ok), 0, "well-formed: " + diagCodesOf(ok))
}

// #7791: an impl of a generic interface is compared against the interface's
// signatures with its type parameters replaced by the impl's arguments (it was
// an unresolvable T0010), and is then reported as not yet supported by the code
// generators (T0217) instead of failing in them.
test "an impl of a generic interface is conformance-checked, then T0217 (#7791)" {
  val head = "package P\ninterface Holder[T] { func get(self: in Self): T }\nrecord IntBox { v: Int }\n"
  val good = parseCheck(head + "impl Holder[Int] for IntBox { func get(self: in IntBox): Int = self.v }\n")
  assertEqualInt(countDiagCode(good, "T0010"), 0, "no T0010: " + diagCodesOf(good))
  assertEqualInt(countDiagCode(good, "T0107"), 0, "conforms: " + diagCodesOf(good))
  assertEqualInt(countDiagCode(good, "T0217"), 1, "unsupported: " + diagCodesOf(good))
  val bad = parseCheck(head + "impl Holder[Int] for IntBox { func get(self: in IntBox): String = \"x\" }\n")
  assertEqualInt(countDiagCode(bad, "T0107"), 1, "return mismatch: " + diagCodesOf(bad))
  val arity = parseCheck(head + "impl Holder[Int, Int] for IntBox { func get(self: in IntBox): Int = self.v }\n")
  assertEqualInt(countDiagCode(arity, "T0216"), 1, "argument count: " + diagCodesOf(arity))
}

// #7791: a default method of a generic interface called on an implementor takes the
// impl's interface arguments (`Named[Int].tagged(x: T)` is `tagged(x: Int)`), also through
// a generic impl at the receiver's own arguments.
test "a default method of a generic interface is instantiated at the impl's arguments (#7791)" {
  val head = "package P\ninterface Named[T] {\n  func label(self: in Self): String\n  func tagged(self: in Self, x: in T): String = label()\n}\n"
  val concrete = parseCheck(
    head +
      "record L { s: String }\nimpl Named[Int] for L { func label(self: in L): String = self.s }\nfunc f(l: in L): String = l.tagged(1)\n"
  )
  assertEqualInt(countDiagCode(concrete, "T0043"), 0, "concrete impl: " + diagCodesOf(concrete))
  val wrong = parseCheck(
    head +
      "record L { s: String }\nimpl Named[Int] for L { func label(self: in L): String = self.s }\nfunc f(l: in L): String = l.tagged(\"x\")\n"
  )
  assertEqualInt(countDiagCode(wrong, "T0043"), 1, "wrong argument type: " + diagCodesOf(wrong))
  val genericImpl = parseCheck(
    head +
      "record B[T] { v: T }\nimpl[T] Named[T] for B[T] { func label(self: in B[T]): String = \"b\" }\nfunc f(b: in B[String]): String = b.tagged(\"s\")\nfunc g(b: in B[Int]): String = b.tagged(2)\n"
  )
  assertEqualInt(countDiagCode(genericImpl, "T0043"), 0, "generic impl: " + diagCodesOf(genericImpl))
}

// #7791: a value is a `Holder[Int]` only when an impl of `Holder` for its type gives `Int`: a record
// that implements `Holder[Long]` is not accepted where a `Holder[Int]` is expected, nor is a
// `Box[String]` of `impl[T] Holder[T] for Box[T]`.
test "an implementor is accepted only at the interface arguments its impl gives (#7791)" {
  val head = "package P\ninterface Holder[T] { func get(self: in Self): T }\nrecord LongBox { v: Long }\nimpl Holder[Long] for LongBox { func get(self: in LongBox): Long = self.v }\nrecord Box[T] { v: T }\nimpl[T] Holder[T] for Box[T] { func get(self: in Box[T]): T = self.v }\nfunc readInt(h: in Holder[Int]): Int = h.get()\n"
  val wrong = parseCheck(head + "func f(b: in LongBox): Int = readInt(b)\n")
  assertEqualInt(countDiagCode(wrong, "T0043"), 1, "Holder[Long] as Holder[Int]: " + diagCodesOf(wrong))
  val wrongGeneric = parseCheck(head + "func f(b: in Box[String]): Int = readInt(b)\n")
  assertEqualInt(countDiagCode(wrongGeneric, "T0043"), 1, "Box[String] as Holder[Int]: " + diagCodesOf(wrongGeneric))
  val ok = parseCheck(head + "func f(b: in Box[Int]): Int = readInt(b)\n")
  assertEqualInt(countDiagCode(ok, "T0043"), 0, "Box[Int] as Holder[Int]: " + diagCodesOf(ok))
}

// #7791: a `where` bound naming a generic interface is T0233, not a type error in the body.
test "a where bound naming a generic interface is T0233 (#7791)" {
  val head = "package P\ninterface Holder[T] { func get(self: in Self): T }\ninterface Plain { func n(self: in Self): Int }\n"
  val bad = parseCheck(head + "func f[X](x: in X): Int where X: Holder[Int] { 0 }\n")
  assertEqualInt(countDiagCode(bad, "T0233"), 1, "generic interface bound: " + diagCodesOf(bad))
  val ok = parseCheck(head + "func f[X](x: in X): Int where X: Plain { x.n() }\n")
  assertEqualInt(countDiagCode(ok, "T0233"), 0, "plain interface bound: " + diagCodesOf(ok))
}

// #7791: an impl method may rename the interface method's own type parameter.
test "an impl method renames the interface method's type parameter (#7791)" {
  val ok = parseCheck(
    "package P\ninterface Echo { func id[U](self: in Self, x: in U): U }\nrecord R { n: Int }\nimpl Echo for R { func id[V](self: in R, x: in V): V = x }\n"
  )
  assertEqualInt(diagCount(ok), 0, "renamed: " + diagCodesOf(ok))
}

// #8241: a record method's own type parameter is erased, so one taken by
// reference is T0214; by value, in a result or inside a collection it is fine.
test "a by-reference parameter of a method-level type parameter is T0214 (#8241)" {
  val viaInout = parseCheck("package P\nrecord R {\n  n: Int\n  func bump[U](self: in R, x: inout U): U { x }\n}\n")
  assertEqualInt(countDiagCode(viaInout, "T0214"), 1, "inout: " + diagCodesOf(viaInout))
  assertTrue(diagMessagesContain(viaInout, "parameter 'x' of method 'bump' of 'R'"), "message")
  val viaOut = parseCheck("package P\nrecord R {\n  n: Int\n  func fill[U](self: in R, x: out List[U]): Unit { }\n}\n")
  assertEqualInt(countDiagCode(viaOut, "T0214"), 1, "out: " + diagCodesOf(viaOut))
  val ok = parseCheck(
    "package P\nrecord R {\n  n: Int\n  func keep[U](self: in R, x: in U): U { x }\n  func fixed(self: in R, x: inout Int): Int { x }\n}\n"
  )
  assertEqualInt(countDiagCode(ok, "T0214"), 0, "by value / concrete: " + diagCodesOf(ok))
}

// #8085 review: T0161 compares every expression form, so an interpolated or
// an `if` default written the same way in both places is not reported.
test "identical interpolated and if defaults are not T0161 (#8085)" {
  val interp = parseCheck(
    ifaceDefaultSrc("k: in String = \"a\${1 + 1}b\"", "k: in String = \"a\${1 + 1}b\"").replace(
      "self.s * k",
      "self.s"
    )
  )
  assertEqualInt(countDiagCode(interp, "T0161"), 0, "interpolated: " + diagCodesOf(interp))
  val cond = parseCheck(ifaceDefaultSrc("k: in Int = if true { 2 } else { 3 }", "k: in Int = if true { 2 } else { 3 }"))
  assertEqualInt(countDiagCode(cond, "T0161"), 0, "if: " + diagCodesOf(cond))
  val condDiff = parseCheck(
    ifaceDefaultSrc("k: in Int = if true { 2 } else { 3 }", "k: in Int = if true { 2 } else { 4 }")
  )
  assertEqualInt(countDiagCode(condDiff, "T0161"), 1, "a different if: " + diagCodesOf(condDiff))
}

// #8100: T0161 compares what the two defaults mean, not how they are written.
// Equal constants written differently are the same default; the same name for
// different constants of two packages is not.
test "T0161 compares defaults by folded value and resolved name (#8100)" {
  val folded = parseCheck(ifaceDefaultSrc("k: in Int = 1 + 1", "k: in Int = 2"))
  assertEqualInt(countDiagCode(folded, "T0161"), 0, "1 + 1 is 2: " + diagCodesOf(folded))
  val foldedDiffer = parseCheck(ifaceDefaultSrc("k: in Int = 1 + 1", "k: in Int = 3"))
  assertEqualInt(countDiagCode(foldedDiffer, "T0161"), 1, "1 + 1 is not 3: " + diagCodesOf(foldedDiffer))
  val viaConst = parseCheck(
    "package P\nval Two: Int = 2\n" +
      ifaceDefaultSrc("k: in Int = Two", "k: in Int = 1 + 1").replace("package P\n", "")
  )
  assertEqualInt(countDiagCode(viaConst, "T0161"), 0, "a constant and its value: " + diagCodesOf(viaConst))

  val pkgA = parse(
    "package PkgA\npub val LIMIT: Int = 1\npub interface Shape {\n  func area(self: in Self, k: in Int = LIMIT): Int\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgA",
      items = pkgA.file.items,
      imports = collectImportNames(pkgA.file.imports),
      wholeImports = collectWholeImportNames(pkgA.file.imports)
    )
  )
  val implSrc = "package App\nimport PkgA\nval LIMIT: Int = 2\nrecord Sq { s: Int }\n" +
    "impl Shape for Sq {\n  func area(self: in Sq, k: in Int = LIMIT): Int { self.s * k }\n}\n"
  val different = checkWithImportedPackages(parse(implSrc).file, packages)
  assertEqualInt(
    countDiagCode(different, "T0161"),
    1,
    "same name, different constants of two packages: " + diagCodesOf(different)
  )
  val equalValues = checkWithImportedPackages(parse(implSrc.replace("LIMIT: Int = 2", "LIMIT: Int = 1")).file, packages)
  assertEqualInt(
    countDiagCode(equalValues, "T0161"),
    0,
    "same name, constants of equal value: " + diagCodesOf(equalValues)
  )
}

// #8173: a call through the type name to a generic dot-named function
// (`Box.get(b)`) is checked against the function's signature: before, its
// callee was typed as an error with no diagnostic, so a wrong argument count
// or type compiled.
test "a type-qualified call to a generic dot-named function checks its arguments (#8173)" {
  val decls = "package P\nrecord Box[T] {\n  v: T\n}\nfunc Box.get[T](self: in Box[T]): T = self.v\n"
  val ok = parseCheck(decls + "func f(): Int = Box.get(Box(v = 1))\n")
  assertEqualInt(ok.diagnostics.count, 0, "a well-formed call: " + diagCodesOf(ok))
  val arity = parseCheck(decls + "func f(): Int = Box.get(Box(v = 1), 2, 3)\n")
  assertEqualInt(countDiagCode(arity, "T0042"), 1, "too many arguments: " + diagCodesOf(arity))
  val ty = parseCheck(decls + "func f(): String = Box.get(Box(v = 1))\n")
  assertTrue(ty.diagnostics.count > 0, "the result is an Int: " + diagCodesOf(ty))
}

// #8179: a method's receiver is `in` or `inout`.  The build's pre-check
// rewrites (`pipePrepareForCheck`) turn a record method with an `inout`
// receiver into the dot-named function it stands for, so these sources are
// checked as the build checks them.
func preparedCheck(src: in String): CheckResult {
  check(pipePrepareForCheck(parse(src).file, false).file)
}

func inoutRecvSrc(body: in String): String {
  "package P\nrecord R {\n  x: Int\n\n  func reset(self: inout R): Unit {\n    self = R(x = 0)\n  }\n\n" +
    "  func get(self: in R): Int = x\n}\n" +
    body
}

test "a well-formed `inout` receiver checks clean (#8179)" {
  val cr = preparedCheck(
    inoutRecvSrc(
      "ref record H {\n  var r: R\n}\nfunc f(q: inout R): Int {\n  var p = R(x = 1)\n  p.reset()\n  R.reset(p)\n" +
        "  var h = H(r = p)\n  h.r.reset()\n  q.reset()\n  p.get() + h.r.get()\n}\n"
    )
  )
  assertEqualInt(cr.diagnostics.count, 0, "no diagnostics: " + diagCodesOf(cr))
}

test "an `out` receiver is T0165 (#8179)" {
  val rec = preparedCheck(
    "package P\nrecord R {\n  x: Int\n\n  func init(self: out R): Unit {\n    self = R(x = 0)\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(rec, "T0165"), 1, "record method: " + diagCodesOf(rec))
  val dotted = preparedCheck(
    "package P\nrecord R {\n  x: Int\n}\nfunc R.init(self: out R): Unit {\n  self = R(x = 0)\n}\n"
  )
  assertEqualInt(countDiagCode(dotted, "T0165"), 1, "dot-named function: " + diagCodesOf(dotted))
}

test "an interface or impl method's receiver cannot be `inout`: T0165 (#8179)" {
  val iface = preparedCheck("package P\ninterface I {\n  func m(self: inout Self): Unit\n}\n")
  assertEqualInt(countDiagCode(iface, "T0165"), 1, "interface signature: " + diagCodesOf(iface))
  val implCr = preparedCheck(
    "package P\ninterface I {\n  func m(self: in Self): Unit\n}\nrecord R {\n  x: Int\n}\n" +
      "impl I for R {\n  func m(self: inout R): Unit {\n    ()\n  }\n}\n"
  )
  assertTrue(hasDiagCode(implCr, "T0165"), "impl method: " + diagCodesOf(implCr))
}

test "the receiver of an `inout` method must be a writable place: T0166 (#8179)" {
  val immutable = preparedCheck(inoutRecvSrc("func f(): Unit {\n  val p = R(x = 1)\n  p.reset()\n}\n"))
  assertEqualInt(countDiagCode(immutable, "T0166"), 1, "a `val` receiver: " + diagCodesOf(immutable))
  assertTrue(Str.contains(diagMessageFor(immutable, "T0166"), "declare it `var`"), "the message says how to fix it")
  val ufcs = preparedCheck(inoutRecvSrc("func f(): Unit {\n  val p = R(x = 1)\n  R.reset(p)\n}\n"))
  assertEqualInt(countDiagCode(ufcs, "T0166"), 1, "a `val` receiver through the type: " + diagCodesOf(ufcs))
  val temp = preparedCheck(inoutRecvSrc("func mk(): R = R(x = 1)\nfunc f(): Unit {\n  mk().reset()\n}\n"))
  assertEqualInt(countDiagCode(temp, "T0166"), 1, "a call result: " + diagCodesOf(temp))
  val inSelf = preparedCheck(
    "package P\nrecord R {\n  x: Int\n\n  func reset(self: inout R): Unit {\n    self = R(x = 0)\n  }\n\n" +
      "  func clear(self: in R): Unit {\n    self.reset()\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(inSelf, "T0166"), 1, "an `in` receiver passed on: " + diagCodesOf(inSelf))
  val elem = preparedCheck(inoutRecvSrc("func f(): Unit {\n  var xs = [R(x = 1)]\n  xs[0].reset()\n}\n"))
  assertEqualInt(countDiagCode(elem, "T0166"), 1, "a slice element: " + diagCodesOf(elem))
  assertTrue(
    Str.contains(diagMessageFor(elem, "T0166"), "only an element of an `array[N, T]`"),
    "the message says which elements are places"
  )
  val valArr = preparedCheck(inoutRecvSrc("func f(): Unit {\n  val xs: array[1, R] = [R(x = 1)]\n  xs[0].reset()\n}\n"))
  assertEqualInt(countDiagCode(valArr, "T0166"), 1, "an element of a `val` array: " + diagCodesOf(valArr))
}

// #8180: an element of an array is a place, so it may be passed to an
// `out`/`inout` parameter or be an `inout` receiver when its array may be
// written; an element of a `List`, `Map` or slice is not a place (docs/01
// §2.7) and is T0085 (T0166 as a receiver).
test "an array element passed by reference checks clean (#8180)" {
  val cr = preparedCheck(
    inoutRecvSrc(
      "ref record H {\n  var a: array[2, Int]\n}\nfunc zap(x: inout Int): Unit {\n  x = 0\n}\n" +
        "func put(x: out Int): Unit {\n  x = 1\n}\nfunc row(r: inout array[2, Int]): Unit {\n  r[0] = 5\n}\n" +
        "func f(q: inout array[2, Int]): Unit {\n  var xs: array[2, R] = [R(x = 1), R(x = 2)]\n  xs[1].reset()\n" +
        "  R.reset(xs[0])\n  var a: array[3, Int] = [1, 2, 3]\n  zap(a[1])\n  put(a[2])\n  zap(q[0])\n" +
        "  var h = H(a = [1, 2])\n  zap(h.a[1])\n  var m: array[2, array[2, Int]] = [[1, 2], [3, 4]]\n  zap(m[1][0])\n" +
        "  row(m[0])\n}\n"
    )
  )
  assertEqualInt(cr.diagnostics.count, 0, "no diagnostics: " + diagCodesOf(cr))
}

test "an element of a List, Map or slice passed by reference is T0085 (#8180)" {
  val pre = "package P\nimport Std.CollectionsHost\nfunc zap(x: inout Int): Unit {\n  x = 0\n}\n"
  val list = checkWithImportedPackages(
    parse(pre + "func f(xs: in List[Int]): Unit {\n  zap(xs[0])\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqualInt(countDiagCode(list, "T0085"), 1, "a List element: " + diagCodesOf(list))
  assertTrue(
    Str.contains(diagMessageFor(list, "T0085"), "only an element of an `array[N, T]`"),
    "the message says which elements are places"
  )
  val map = checkWithImportedPackages(
    parse(pre + "func f(m: in Map[String, Int]): Unit {\n  zap(m[\"a\"])\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqualInt(countDiagCode(map, "T0085"), 1, "a Map value: " + diagCodesOf(map))
  val slice = parseCheck(pre + "func f(): Unit {\n  var s = [1, 2]\n  zap(s[0])\n}\n")
  assertEqualInt(countDiagCode(slice, "T0085"), 1, "a slice element: " + diagCodesOf(slice))
  val valArr = parseCheck(pre + "func f(): Unit {\n  val a: array[2, Int] = [1, 2]\n  zap(a[0])\n}\n")
  assertEqualInt(countDiagCode(valArr, "T0157"), 1, "an element of a `val` array: " + diagCodesOf(valArr))
}

test "assigning an `in` receiver is T0087 (#8179)" {
  val cr = preparedCheck(
    "package P\nrecord R {\n  x: Int\n\n  func clear(self: in R): Unit {\n    self = R(x = 0)\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(cr, "T0087"), 1, "self = ... with an `in` receiver: " + diagCodesOf(cr))
}

test "a module-level binding or a call result is not a writable receiver: T0166 (#8179)" {
  val modVal = preparedCheck(inoutRecvSrc("val gp = R(x = 1)\nfunc f(): Unit {\n  gp.reset()\n}\n"))
  assertEqualInt(countDiagCode(modVal, "T0166"), 1, "a module-level val receiver: " + diagCodesOf(modVal))
  assertTrue(
    Str.contains(diagMessageFor(modVal, "T0166"), "module-level"),
    "the message names the module-level binding"
  )
  val modUfcs = preparedCheck(inoutRecvSrc("val gp = R(x = 1)\nfunc f(): Unit {\n  R.reset(gp)\n}\n"))
  assertEqualInt(countDiagCode(modUfcs, "T0166"), 1, "a module-level val through the type: " + diagCodesOf(modUfcs))
  val callRoot = preparedCheck(
    inoutRecvSrc(
      "ref record H {\n  var r: R\n}\nfunc mk(): H = H(r = R(x = 1))\nfunc f(): Unit {\n  mk().r.reset()\n}\n"
    )
  )
  assertEqualInt(countDiagCode(callRoot, "T0166"), 1, "a field of a call result: " + diagCodesOf(callRoot))
  val valRoot = preparedCheck(
    inoutRecvSrc(
      "ref record H {\n  var r: R\n}\nfunc f(): Int {\n  val h = H(r = R(x = 1))\n  h.r.reset()\n  h.r.get()\n}\n"
    )
  )
  assertEqualInt(
    valRoot.diagnostics.count,
    0,
    "a field of a `val` local is written through it: " + diagCodesOf(valRoot)
  )
}

test "a module-level binding passed to an `inout` parameter is T0085 (#8179)" {
  val cr = preparedCheck(
    inoutRecvSrc(
      "val gp = R(x = 1)\nfunc zap(q: inout R): Unit {\n  q = R(x = 0)\n}\nfunc f(): Unit {\n  zap(gp)\n}\n"
    )
  )
  assertEqualInt(countDiagCode(cr, "T0085"), 1, "a module-level val argument: " + diagCodesOf(cr))
  assertTrue(Str.contains(diagMessageFor(cr, "T0085"), "module-level"), "the message names the module-level binding")
}

test "a protected-type member's receiver cannot be `inout`: T0165 (#8179)" {
  val cr = preparedCheck(
    "package P\nprotected type Acc {\n  var n: Int\n\n  func bump(self: inout Acc): Unit {\n    n = n + 1\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(cr, "T0165"), 1, "protected func: " + diagCodesOf(cr))
  assertTrue(Str.contains(diagMessageFor(cr, "T0165"), "protected"), "the message names the protected type")
}

test "a record method with an `inout` receiver is not woven, like any record method (#8179)" {
  val src = "package P\naspect Trace {\n  matches: name like \"*\"\n  around(call) -> ret {\n    ret = proceed()\n  }\n}\n" +
    "record R {\n  x: Int\n\n  func reset(self: inout R): Unit {\n    self = R(x = 0)\n  }\n}\nfunc f(): Int = 1\n"
  val woven = Weaver.weaveFile(pipePrepareForCheck(parse(src).file, false).file)
  var hoistedTarget = 0
  var freeTarget = 0
  for it in woven.items {
    match it.kind {
      case IFunc(fd) -> {
        if fd.name == "R.reset__aspect_target" {
          hoistedTarget = hoistedTarget + 1
        }
        if fd.name == "f__aspect_target" {
          freeTarget = freeTarget + 1
        }
      }
      case _ -> ()
    }
  }
  assertEqualInt(hoistedTarget, 0, "the hoisted method is not woven")
  assertEqualInt(freeTarget, 1, "a free function is woven")
}

test "a field of a module-level binding is a receiver place, as it is an argument (#8179)" {
  val decls = "ref record H {\n  var r: R\n}\nval gh = H(r = R(x = 5))\nfunc zap(q: inout R): Unit {\n  q = R(x = 0)\n}\n"
  val cr = preparedCheck(inoutRecvSrc(decls + "func f(): Unit {\n  zap(gh.r)\n  gh.r.reset()\n  R.reset(gh.r)\n}\n"))
  assertEqualInt(cr.diagnostics.count, 0, "argument, method and type-qualified forms: " + diagCodesOf(cr))
}

// A name in a `val` destructure binds at the case field's type, even when it
// is spelled like a case of an enum in scope (#8264); it used to bind as
// `TyError`, which silenced every diagnostic that involved it.
test "a val constructor pattern binds its names at the case's field types (#8264)" {
  val decls = "package P\nenum Color {\n  case red\n  case green\n}\nunion Pair {\n  case Only(n: Int, c: Color)\n}\n"
  val caseNamed = parseCheck(
    decls + "func f(p: in Pair): Int {\n  val Only(n, red) = p\n  val s: String = red\n  n\n}\n"
  )
  assertTrue(hasDiagCode(caseNamed, "T0060"), "a case-named binding is the Color field: " + diagCodesOf(caseNamed))
  val plain = parseCheck(decls + "func f(p: in Pair): Int {\n  val Only(n, c) = p\n  val s: String = n\n  0\n}\n")
  assertTrue(hasDiagCode(plain, "T0060"), "an ordinary binding is the Int field")
  val ok = parseCheck(decls + "func f(p: in Pair): Color {\n  val Only(n, red) = p\n  val m: Int = n\n  red\n}\n")
  assertEqualInt(diagCount(ok), 0, "well-typed uses of both bindings: " + diagCodesOf(ok))
}

// #8308: a `test` body is type-checked as the body of a parameterless Unit
// function in the module's scope, as `lyric test` compiles it, so every
// command reports its errors.  A fixture reads as the module-level `val`
// `lyric test` makes it.
test "a test block body is type-checked" {
  val bad = "@test_module\npackage P\nfunc dbl(x: in Int): Int { x * 2 }\ntest \"bad\" {\n  val y: Int = dbl(\"x\")\n}\n"
  val cr = parseCheck(bad)
  assertTrue(diagCount(cr) > 0, "String argument to an Int parameter in a test body")
  assertEqualInt(cr.diagnostics[0].span.startPos.line, 5, "reported at the call's line in the test body")
  val unknown = "@test_module\npackage P\ntest \"t\" {\n  nope()\n}\n"
  assertTrue(hasDiagCode(parseCheck(unknown), "T0020"), "unknown name in a test body")
  val ok = "@test_module\npackage P\nfunc dbl(x: in Int): Int { x * 2 }\nfixture base: Int = 21\nfixture other = dbl(base)\ntest \"ok\" {\n  val y: Int = dbl(base) + other\n  if y != 84 {\n    panic(\"wrong\")\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "a well-typed test reading fixtures")
  val badFixture = "@test_module\npackage P\nfixture base: Int = \"x\"\ntest \"t\" {\n  val y = base\n}\n"
  assertTrue(hasDiagCode(parseCheck(badFixture), "T0060"), "a fixture's initialiser is checked as a val's")
  val valueTail = "@test_module\npackage P\ntest \"t\" {\n  val y = 1\n}\n"
  assertEqualInt(diagCount(parseCheck(valueTail)), 0, "a test body ending in a binding")
}

// `foreign record` (D188): a C-layout struct of `Plain` values, `NativePtr[T]`,
// arrays and other foreign records, written in place through a `var`.
func foreignDecl(): String {
  "package P\nforeign record Inner {\n  a: Int\n  b: Float\n}\nforeign record Desc {\n  w: Int\n  scale: Double\n  flags: array[4, Byte]\n  inner: Inner\n  user: NativePtr[Byte]\n}\n"
}

test "foreign record accepts C-layout fields" {
  val cr = parseCheck(foreignDecl())
  assertEqualInt(diagCount(cr), 0, "well-formed: " + diagCodesOf(cr))
}

test "foreign record is Plain, so it can be a buffer element" {
  val cr = parseCheck(foreignDecl() + "func f(b: in buffer[Desc]): Int {\n  b[0].w\n}\n")
  assertEqualInt(diagCount(cr), 0, "buffer[Desc]: " + diagCodesOf(cr))
}

test "foreign record shape rules are T0178" {
  val genericRec = parseCheck("package P\nforeign record R[T] {\n  a: Int\n}\n")
  assertTrue(hasDiagCode(genericRec, "T0178"), "genericRec: " + diagCodesOf(genericRec))
  val mutField = parseCheck("package P\nforeign record R {\n  var a: Int\n}\n")
  assertTrue(hasDiagCode(mutField, "T0178"), "var field: " + diagCodesOf(mutField))
  val dflt = parseCheck("package P\nforeign record R {\n  a: Int = 1\n}\n")
  assertTrue(hasDiagCode(dflt, "T0178"), "default: " + diagCodesOf(dflt))
  val inv = parseCheck("package P\nforeign record R {\n  a: Int\n  invariant: a > 0\n}\n")
  assertTrue(hasDiagCode(inv, "T0178"), "invariant: " + diagCodesOf(inv))
}

test "foreign record fields must have a C layout (T0179)" {
  val str = parseCheck("package P\nforeign record R {\n  s: String\n}\n")
  assertTrue(hasDiagCode(str, "T0179"), "String: " + diagCodesOf(str))
  val ptrArr = parseCheck("package P\nforeign record R {\n  p: array[2, NativePtr[Byte]]\n}\n")
  assertTrue(hasDiagCode(ptrArr, "T0179"), "array of NativePtr: " + diagCodesOf(ptrArr))
  val ordinary = parseCheck("package P\nrecord V {\n  x: Int\n}\nforeign record R {\n  v: V\n}\n")
  assertEqualInt(diagCount(ordinary), 0, "an ordinary Plain record is a fine field: " + diagCodesOf(ordinary))
}

test "a foreign record is written in place only through a var place (T0180)" {
  val decl = "package P\nforeign record R {\n  w: Int\n}\n"
  val bad = parseCheck(decl + "func f(r: in R): Unit {\n  r.w = 1\n}\n")
  assertTrue(hasDiagCode(bad, "T0180") or hasDiagCode(bad, "T0050"), "in parameter: " + diagCodesOf(bad))
  val okVar = parseCheck(decl + "func f(): Int {\n  var r = R(w = 0)\n  r.w = 5\n  r.w\n}\n")
  assertEqualInt(diagCount(okVar), 0, "var local: " + diagCodesOf(okVar))
  val okInout = parseCheck(decl + "func f(r: inout R): Unit {\n  r.w = 5\n}\n")
  assertEqualInt(diagCount(okInout), 0, "inout parameter: " + diagCodesOf(okInout))
}

// `NativeUserdata` (D189): marks a callback's closure-pointer parameter wherever it sits.
test "NativeUserdata marks the callback userdata slot at any position (D189)" {
  val src = "package T\n" +
    "extern func onEvent(f: (NativeUserdata, NativePtr[Byte], Int) -> Int, ud: NativeUserdata): Int = \"on_event\"\n" +
    "@unsafe_ffi\n" +
    "func f(): Int {\n" +
    "  val cb: (NativePtr[Byte], Int) -> Int = { p: NativePtr[Byte], n: Int -> n }\n" +
    "  onEvent(cb, cb)\n" +
    "}\n"
  val ok = checkWithImportedPackagesForNative(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(ok), 0, "the closure drops the NativeUserdata slot: " + diagCodesOf(ok))
  val full = "package T\n" +
    "extern func onEvent(f: (NativeUserdata, NativePtr[Byte], Int) -> Int, ud: NativeUserdata): Int = \"on_event\"\n" +
    "@unsafe_ffi\n" +
    "func f(): Int {\n" +
    "  val cb: (NativeUserdata, NativePtr[Byte], Int) -> Int = { u: NativeUserdata, p: NativePtr[Byte], n: Int -> n }\n" +
    "  onEvent(cb, cb)\n" +
    "}\n"
  val bad = checkWithImportedPackagesForNative(parse(full).file, stdCoreOptionPackages())
  assertTrue(hasDiagCode(bad, "T0043"), "a closure of the full C signature is rejected: " + diagCodesOf(bad))
}

test "a foreign record's callback field takes a closure, and needs a userdata parameter (D193)" {
  val decl = "package P\nforeign record Info {\n  mode: Int\n  cb: (Int, NativeUserdata) -> Int\n  ud: NativeUserdata\n}\n"
  val ok = checkWithImportedPackagesForNative(
    parse(decl + "@unsafe_ffi\nfunc f(): Int {\n  val g: (Int) -> Int = { v: Int -> v }\n  val i = Info(mode = 1, cb = g, ud = g)\n  i.mode\n}\n").file,
    stdCoreOptionPackages()
  )
  assertEqualInt(diagCount(ok), 0, "closures for the callback and userdata fields: " + diagCodesOf(ok))
  val noSlot = checkWithImportedPackagesForNative(
    parse("package P\nforeign record Bad {\n  cb: (Int) -> Int\n}\n").file,
    stdCoreOptionPackages()
  )
  assertTrue(hasDiagCode(noSlot, "T0179"), "a callback field with no userdata parameter: " + diagCodesOf(noSlot))
  val wrong = checkWithImportedPackagesForNative(
    parse(decl + "@unsafe_ffi\nfunc f(): Int {\n  val g: (Int, Int) -> Int = { a: Int, b: Int -> a }\n  val i = Info(mode = 1, cb = g, ud = g)\n  i.mode\n}\n").file,
    stdCoreOptionPackages()
  )
  assertTrue(hasDiagCode(wrong, "T0104"), "a closure of the wrong shape: " + diagCodesOf(wrong))
}

// D229: C callbacks cross a C binding on every target.
val cCallbackSrc: String = "package T\n" + "@library(\"cb\")\nextern func each(f: (Int, NativePtr[Byte]) -> Int, ud: NativePtr[Byte], n: Int): Int = \"each\"\n" + "@library(\"cb\")\nextern func first(f: (NativeUserdata, Double) -> Unit, ud: NativeUserdata): Unit = \"first\"\n" + "func run(): Int {\n" + "  val f = { i: Int -> i * 2 }\n" + "  val g = { d: Double -> () }\n" + "  first(g, g)\n" + "  each(f, f, 3)\n" + "}\n" + "@unsafe_ffi\n" + "func kept(): Unit {\n" + "  val g = { d: Double -> () }\n" + "  val ud = nativeKeepCallback(g)\n" + "  first(g, ud)\n" + "  nativeReleaseCallback(ud)\n" + "}\n"

test "a C binding with callback parameters checks clean on every target (D229)" {
  val managed = checkWithImportedPackages(parse(cCallbackSrc).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(managed), 0, "managed: clean (" + diagCodesOf(managed) + ")")
  val native = checkWithImportedPackagesForNative(parse(cCallbackSrc).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(native), 0, "native: clean (" + diagCodesOf(native) + ")")
}

test "a callback's own parameters and result take the C binding types (D229)" {
  val src = "package T\n" +
    "@library(\"cb\")\nextern func a(f: (String, NativePtr[Byte]) -> Int, ud: NativePtr[Byte]): Unit = \"a\"\n" +
    "@library(\"cb\")\nextern func b(f: (Int, NativePtr[Byte]) -> Bool, ud: NativePtr[Byte]): Unit = \"b\"\n" +
    "@library(\"cb\")\nextern func c(f: ((Int) -> Int, NativePtr[Byte]) -> Int, ud: NativePtr[Byte]): Unit = \"c\"\n" +
    "@library(\"cb\")\nextern func d(): (Int, NativePtr[Byte]) -> Int = \"d\"\n"
  assertEqualInt(
    countDiagCode(parseCheck(src), "T0151"),
    4,
    "a String parameter, a Bool result, a nested function type and a callback result: T0151"
  )
}

test "a callback type with no userdata slot is T0181 on a managed target too (D229)" {
  val src = "package T\n@library(\"cb\")\nextern func reg(f: (Int) -> Int, n: Int): Int = \"reg\"\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0181"), "managed: T0181")
}

test "the callback pin intrinsics check their arguments (D229)" {
  val src = "package T\n@unsafe_ffi\nfunc f(p: NativePtr[Byte]): Unit {\n" + "  val a = nativeKeepCallback(3)\n" +
    "  nativeReleaseCallback(\"x\")\n" +
    "  val b = nativeKeepCallback()\n" +
    "}\n"
  val cr = checkWithImportedPackages(parse(src).file, stdCoreOptionPackages())
  assertEqualInt(countDiagCode(cr, "T0043"), 2, "an Int to keep, a String to release: T0043 (" + diagCodesOf(cr) + ")")
  assertEqualInt(countDiagCode(cr, "T0042"), 1, "keep with no argument: T0042 (" + diagCodesOf(cr) + ")")
}

test "a closure reaches another package's C binding only on native (D229)" {
  val lib = parse(
    "package CbLib\n@library(\"cb\")\npub extern func each(f: (Int, NativePtr[Byte]) -> Int, ud: NativePtr[Byte], n: Int): Int = \"each\"\n"
  )
  val packages = stdCoreOptionPackages()
  packages.add(
    ImportedPackage(
      name = "CbLib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val src = "package App\nimport CbLib\nfunc run(): Int {\n  val f = { i: Int -> i }\n  each(f, f, 3)\n}\n"
  val managed = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(
    countDiagCode(managed, "T0184"),
    2,
    "managed: the callback and the userdata (" + diagCodesOf(managed) + ")"
  )
  val native = checkWithImportedPackagesForNative(parse(src).file, packages)
  assertEqualInt(countDiagCode(native, "T0184"), 0, "native passes the closure itself (" + diagCodesOf(native) + ")")
}

test "with two NativeUserdata slots the first is the userdata, and a callback type with none is T0181 (D189)" {
  val two = "package T\n" +
    "extern func reg(f: (NativeUserdata, Int, NativeUserdata) -> Int, ud: NativeUserdata): Int = \"reg\"\n" +
    "@unsafe_ffi\n" +
    "func f(): Int {\n" +
    "  val cb: (Int, NativeUserdata) -> Int = { n: Int, u: NativeUserdata -> n }\n" +
    "  reg(cb, cb)\n" +
    "}\n"
  val ok = checkWithImportedPackagesForNative(parse(two).file, stdCoreOptionPackages())
  assertEqualInt(diagCount(ok), 0, "the closure keeps the second slot: " + diagCodesOf(ok))
  val none = "package T\n" + "extern func reg(f: (Int) -> Int, n: Int): Int = \"reg\"\n" + "@unsafe_ffi\n" +
    "func f(): Int {\n" +
    "  val cb: (Int) -> Int = { n: Int -> n }\n" +
    "  reg(cb, 1)\n" +
    "}\n"
  val bad = checkWithImportedPackagesForNative(parse(none).file, stdCoreOptionPackages())
  assertTrue(hasDiagCode(bad, "T0181"), "a callback type with no userdata slot is T0181: " + diagCodesOf(bad))
}

// #8280: an enclosing function's type parameter is a type, not a value name,
// when it is an index of an explicit type application.
test "an enclosing type parameter as an explicit type argument is not an unknown name (#8280)" {
  val src = "package P\n" + "func firstOf[T](xs: in array[2, T], k: in Int): T { xs[k] }\n" +
    "func t3[T](x: in T, y: in T): T {\n" +
    "  firstOf[T]([x, y], 0)\n" +
    "}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0020"), "T is a type argument")
  val shadowed = "package P\n" + "func g[T](xs: in List[Int], T: in Int): Int { xs[T] }\n"
  assertTrue(not hasDiagCode(parseCheck(shadowed), "T0020"), "a local named like the parameter still indexes")
}

// ─────────────────────────────────────────────────────────────────────────────
// By-reference parameter rules: defaults (T0182), async (T0183), function
// values (T0128) and non-`var` field paths (T0166).  #8255, #8318, #8229,
// #8369, #8215.
// ─────────────────────────────────────────────────────────────────────────────
test "a default on an out/inout parameter is T0182 (#8255)" {
  val free = preparedCheck("package P\nfunc bump(x: inout Int = 5): Unit {\n  x = x + 1\n}\n")
  assertEqualInt(countDiagCode(free, "T0182"), 1, "inout on a free function: " + diagCodesOf(free))
  assertTrue(Str.contains(diagMessageFor(free, "T0182"), "'x'"), "the message names the parameter")
  assertTrue(Str.contains(diagMessageFor(free, "T0182"), "`inout`"), "the message names the mode")
  val outP = preparedCheck("package P\nfunc fill(x: out Int = 5): Unit {\n  x = 1\n}\n")
  assertEqualInt(countDiagCode(outP, "T0182"), 1, "out on a free function: " + diagCodesOf(outP))
  val rec = preparedCheck(
    "package P\nrecord R {\n  x: Int\n\n  func put(self: in R, y: inout Int = 1): Unit {\n    y = x\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(rec, "T0182"), 1, "record method: " + diagCodesOf(rec))
  val dotted = preparedCheck(
    "package P\nrecord R {\n  x: Int\n}\nfunc R.put(self: in R, y: inout Int = 1): Unit {\n  y = self.x\n}\n"
  )
  assertEqualInt(countDiagCode(dotted, "T0182"), 1, "dot-named function: " + diagCodesOf(dotted))
  val iface = preparedCheck("package P\ninterface I {\n  func put(self: in Self, y: inout Int = 1): Unit\n}\n")
  assertEqualInt(countDiagCode(iface, "T0182"), 1, "interface member: " + diagCodesOf(iface))
  val ok = preparedCheck("package P\nfunc f(x: in Int = 5, y: inout Int): Unit {\n  y = x\n}\n")
  assertEqualInt(countDiagCode(ok, "T0182"), 0, "an `in` default stays legal: " + diagCodesOf(ok))
}

test "an out/inout parameter on an async function is T0183 (#8318, #8229)" {
  val free = preparedCheck("package P\nasync func bump(x: inout Int): Unit {\n  x = x + 1\n}\n")
  assertEqualInt(countDiagCode(free, "T0183"), 1, "async free function: " + diagCodesOf(free))
  assertTrue(Str.contains(diagMessageFor(free, "T0183"), "'x'"), "the message names the parameter")
  val outP = preparedCheck("package P\nasync func fill(x: out Int): Unit {\n  x = 1\n}\n")
  assertEqualInt(countDiagCode(outP, "T0183"), 1, "async out: " + diagCodesOf(outP))
  val rec = preparedCheck(
    "package P\nrecord R {\n  x: Int\n\n  async func put(self: in R, y: inout Int): Unit {\n    y = x\n  }\n}\n"
  )
  assertEqualInt(countDiagCode(rec, "T0183"), 1, "async record method: " + diagCodesOf(rec))
  val iface = preparedCheck("package P\ninterface I {\n  async func put(self: in Self, y: inout Int): Unit\n}\n")
  assertEqualInt(countDiagCode(iface, "T0183"), 1, "async interface member: " + diagCodesOf(iface))
  val ok = preparedCheck("package P\nasync func ok(x: in Int): Int = x\nfunc sync(y: inout Int): Unit {\n  y = 1\n}\n")
  assertEqualInt(countDiagCode(ok, "T0183"), 0, "async `in` and sync `inout` stay legal: " + diagCodesOf(ok))
}

test "a function with an out/inout parameter is not a function value (#8369)" {
  val local = preparedCheck(
    "package P\nfunc bump(x: inout Int): Unit {\n  x = x + 1\n}\nfunc f(): Unit {\n  val g = bump\n}\n"
  )
  assertEqualInt(countDiagCode(local, "T0128"), 1, "a bare reference: " + diagCodesOf(local))
  assertTrue(Str.contains(diagMessageFor(local, "T0128"), "'x'"), "the message names the parameter")
  val called = preparedCheck(
    "package P\nfunc bump(x: inout Int): Unit {\n  x = x + 1\n}\nfunc f(): Unit {\n  var v = 1\n  bump(v)\n}\n"
  )
  assertEqualInt(countDiagCode(called, "T0128"), 0, "a call is not a reference: " + diagCodesOf(called))
}

test "a non-var field is not a place for an inout argument or receiver (#8215)" {
  val direct = preparedCheck(
    "package P\nrecord H {\n  k: Int\n}\nfunc bump(q: inout Int): Unit {\n  q = q + 1\n}\nfunc f(): Unit {\n  var h = H(k = 1)\n  bump(h.k)\n}\n"
  )
  assertEqualInt(countDiagCode(direct, "T0085"), 1, "a non-var field argument: " + diagCodesOf(direct))
  val recv = preparedCheck(
    inoutRecvSrc("record H {\n  r: R\n}\nfunc f(): Unit {\n  var h = H(r = R(x = 1))\n  h.r.reset()\n}\n")
  )
  assertEqualInt(countDiagCode(recv, "T0166"), 1, "a non-var field receiver: " + diagCodesOf(recv))
  assertTrue(Str.contains(diagMessageFor(recv, "T0166"), "'r' is not `var`"), "the message names the field")
}

// ─────────────────────────────────────────────────────────────────────────────
// Type-checker diagnostics batch: #8249, #7916, #7978, #8334, #8039, #8005,
// #8018, #7974.
// ─────────────────────────────────────────────────────────────────────────────
test "a `?` operand that is not a Result or Option is T0195 (#8249)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n" +
    "union Option[T] { case Some(value: T); case None }\n"
  val intSrc = "package P\n" + monads + "func f(x: in Int): Result[Int, String] {\n  val y = x?\n  Ok(value = y)\n}\n"
  val intCr = parseCheck(intSrc)
  assertEqualInt(countDiagCode(intCr, "T0195"), 1, "an Int operand (" + diagCodesOf(intCr) + ")")
  val lamSrc = "package P\n" + monads +
    "func f(): Result[Int, String] {\n  val r = { Ok(value = 1) }\n  val z = r?\n  Ok(value = 1)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(lamSrc), "T0195"), 1, "a lambda operand")
  val recSrc = "package P\n" + monads + "record R { n: Int }\n" +
    "func f(r: in R): Result[Int, String] {\n  val z = r?\n  Ok(value = 1)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(recSrc), "T0195"), 1, "a record operand")
  val okSrc = "package P\n" + monads + "func g(): Result[Int, String] { Ok(value = 1) }\n" +
    "func f(): Result[Int, String] {\n  val a = g()?\n  Ok(value = a)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(okSrc), "T0195"), 0, "a Result operand")
  val optSrc = "package P\n" + monads + "func g(): Option[Int] { Some(value = 1) }\n" +
    "func f(): Option[Int] {\n  val a = g()?\n  Some(value = a)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(optSrc), "T0195"), 0, "an Option operand")
}

test "a match arm that no value reaches is T0196 (#7916)" {
  val head = "package P\nunion U { case A; case B(x: Int) }\n"
  val afterWild = head +
    "func f(u: in U): Int {\n  match u {\n    case A -> 1\n    case _ -> 2\n    case B(x) -> x\n  }\n}\n"
  val wildCr = parseCheck(afterWild)
  assertEqualInt(countDiagCode(wildCr, "T0196"), 1, "an arm after `case _` (" + diagCodesOf(wildCr) + ")")
  val dup = head + "func f(u: in U): Int {\n  match u {\n    case A -> 1\n    case A -> 3\n    case B(x) -> x\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(dup), "T0196"), 1, "a second `case A`")
  val dupCtor = head +
    "func f(u: in U): Int {\n  match u {\n    case A -> 1\n    case B(x) -> x\n    case B(y) -> y\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(dupCtor), "T0196"), 1, "a second whole `case B(_)`")
  val bindAfter = "package P\nfunc f(n: in Int): Int {\n  match n {\n    case 1 -> 1\n    case m -> m\n    case 2 -> 2\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bindAfter), "T0196"), 1, "an arm after a bare binding")
  val fine = head +
    "func f(u: in U): Int {\n  match u {\n    case B(1) -> 1\n    case B(x) -> x\n    case A -> 0\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(fine), "T0196"), 0, "a literal sub-pattern before the whole case")
  val guarded = head +
    "func f(u: in U): Int {\n  match u {\n    case A if false -> 1\n    case A -> 2\n    case _ -> 3\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(guarded), "T0196"), 0, "a guarded arm covers nothing")
}

test "a stdlib collection member checks its argument count and types its result (#7978)" {
  val arity = checkCollectionCall(
    "xs: in List[Int], m: in Map[String, Int]",
    "xs.add(1, 2, 3)\n  m.add(\"a\")\n  val c = xs.contains()"
  )
  assertEqualInt(countDiagCode(arity, "T0042"), 3, "three wrong arities (" + diagCodesOf(arity) + ")")
  assertCollectionCallClean(
    "xs: in List[Int], m: in Map[String, Int]",
    "xs.add(1)\n  xs.add(0, 1)\n  m.add(\"a\", 1)",
    "right arities"
  )
  val res = checkCollectionCall(
    "xs: in List[Int], m: in Map[String, Int]",
    "val a: String = xs.contains(1)\n  val b: String = m.containsKey(\"k\")\n  val c: String = xs.indexOf(1)"
  )
  assertEqualInt(countDiagCode(res, "T0060"), 3, "contains / containsKey / indexOf results (" + diagCodesOf(res) + ")")
  assertCollectionCallClean(
    "xs: in List[Int], m: in Map[String, Int]",
    "val a: Bool = xs.contains(1)\n  val b: Bool = m.containsKey(\"k\")\n  val c: Int = xs.indexOf(1)\n  if xs.contains(2) { xs.add(3) }",
    "correct result types"
  )
}

test "the bitwise methods of an integer are typed (#8334)" {
  val bad = "package P\nfunc f(k: in Int): Unit {\n  val a: String = k.shl(2)\n  val b = k.shl(\"x\")\n  val c = k.and(1, 2)\n  val d: String = k.and(1)\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0060"), 2, "results are Int (" + diagCodesOf(badCr) + ")")
  assertEqualInt(countDiagCode(badCr, "T0043"), 1, "a String shift count")
  assertEqualInt(countDiagCode(badCr, "T0042"), 1, "two operands")
  val ok = "package P\nfunc f(k: in Long, u: in UInt): Unit {\n  val a: Long = k.shl(2).and(255)\n  val b: UInt = u.shr(1).or(1u32)\n  val c: Int = 1.xor(3)\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "typed bitwise chains are clean (" + diagCodesOf(okCr) + ")")
}

test "a name repeated after a positional argument is reported once (#8039)" {
  val src = "package P\nfunc f(a: in Int, b: in Int): Int { a }\nfunc g(): Int { f(1, a = 1, a = 2) }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0042"), 1, "one T0042 (" + diagCodesOf(cr) + ")")
}

test "a positional constructor argument after a named one fills the next free field (#8005)" {
  val bad = "package P\nrecord P2 { x: Int, y: String }\nfunc f(): P2 { P2(x = 1, 5) }\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0104"), 1, "5 is checked against y (" + diagCodesOf(badCr) + ")")
  assertTrue(
    Str.contains(diagMessageFor(badCr, "T0104"), "field 'y'"),
    "names field y: " + diagMessageFor(badCr, "T0104")
  )
  val ok = "package P\nrecord P2 { x: Int, y: String }\nfunc f(): P2 { P2(x = 1, \"s\") }\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "the string fills y")
}

test "a member read on a type-parameter value is T0197 (#8018)" {
  val bad = "package P\nrecord Box[T] { value: T }\nfunc g[T](b: in Box[T]): Int {\n  b.value.zork\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0197"), 1, "b.value.zork (" + diagCodesOf(badCr) + ")")
  val ok = "package P\nrecord Box[T] { value: T }\nfunc g[T](b: in Box[T]): T {\n  b.value\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "reading a field of the record that holds the T is fine")
}

test "a type parameter is rigid inside its generic body (#7974)" {
  val head = "package P\nimport Std.CollectionsHost\n"
  val put = head + "func put[T](xs: in List[Int], x: in T): Unit {\n  xs.add(x)\n}\n"
  val putCr = checkWithImportedPackages(parse(put).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(putCr, "T0043"), 1, "T into List[Int].add (" + diagCodesOf(putCr) + ")")
  val bindSrc = "package P\nfunc f[T](x: in T): Int {\n  val y: Int = x\n  y\n}\n"
  assertEqualInt(countDiagCode(parseCheck(bindSrc), "T0060"), 1, "T bound to an Int")
  val ret = "package P\nfunc f[T](x: in T): String {\n  return x\n}\n"
  assertEqualInt(countDiagCode(parseCheck(ret), "T0065"), 1, "T returned as String")
  val arg = "package P\nfunc take(s: in String): Unit {}\nfunc f[T](x: in T): Unit {\n  take(x)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(arg), "T0043"), 1, "T passed as a String")
  val same = "package P\nfunc id[T](x: in T): T { x }\nfunc f[T](x: in T): T {\n  val y: T = x\n  id(y)\n}\n"
  assertEqualInt(diagCount(parseCheck(same)), 0, "T to T is clean")
}

test "a file that is both @pure and @io is Y0009 without a [layers] table (#8244)" {
  val both = "@pure\n@io\npackage P\nfunc f(): Int { 1 }\n"
  val cr = parseCheck(both)
  assertEqualInt(countDiagCode(cr, "Y0009"), 1, "@pure and @io together (" + diagCodesOf(cr) + ")")
  val one = "@pure\npackage P\nfunc f(): Int { 1 }\n"
  assertEqualInt(countDiagCode(parseCheck(one), "Y0009"), 0, "@pure alone")
  val twice = "@io\n@io\npackage P\nfunc f(): Int { 1 }\n"
  assertEqualInt(countDiagCode(parseCheck(twice), "Y0009"), 0, "the same class twice is not a conflict")
}

test "a literal formatN template is checked against the placeholder grammar (#7983)" {
  val head = "package P\nfunc f(): String {\n  "
  val tail = "\n}\n"
  val tooFar = parseCheck(head + "format1(\"{1}\", 5)" + tail)
  assertEqualInt(countDiagCode(tooFar, "T0199"), 1, "an index past the arguments (" + diagCodesOf(tooFar) + ")")
  assertTrue(
    Str.contains(diagMessageFor(tooFar, "T0199"), "has no argument"),
    "names the cause: " + diagMessageFor(tooFar, "T0199")
  )
  assertEqualInt(countDiagCode(parseCheck(head + "format2(\"{0}{2}\", 1, 2)" + tail), "T0199"), 1, "format2 {2}")
  assertEqualInt(countDiagCode(parseCheck(head + "format1(\"{0\", 5)" + tail), "T0199"), 1, "an unclosed placeholder")
  assertEqualInt(countDiagCode(parseCheck(head + "format1(\"{0,5}\", 5)" + tail), "T0199"), 1, "a .NET alignment spec")
  assertEqualInt(countDiagCode(parseCheck(head + "format1(\"a}b\", 5)" + tail), "T0199"), 1, "a lone }")
  assertEqualInt(
    countDiagCode(parseCheck(head + "format2(\"{1}{{}}{0}\", 1, 2)" + tail), "T0199"),
    0,
    "a valid template"
  )
  assertEqualInt(
    countDiagCode(parseCheck(head + "format3(\"{0}\", 1, 2, 3)" + tail), "T0199"),
    0,
    "an unused argument is legal"
  )
  val dyn = parseCheck("package P\nfunc f(t: in String): String {\n  format1(t, 5)\n}\n")
  assertEqualInt(countDiagCode(dyn, "T0199"), 0, "a non-literal template is left to run time")
}

test "a tuple pattern in a match arm needs the scrutinee's arity (#7804)" {
  val bad = "package P\nfunc f(p: in (Int, Int)): Int {\n  match p {\n    case (a, b, c) -> a\n  }\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0198"), 1, "a 3-element pattern over a pair (" + diagCodesOf(badCr) + ")")
  val ok = "package P\nfunc f(p: in (Int, Int)): Int {\n  match p {\n    case (a, b) -> a + b\n  }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "the right arity is clean")
}

test "a tuple pattern needs a tuple to match, in a match arm and in a for binding (#7804)" {
  val over = "package P\nfunc f(n: in Int): Int {\n  match n {\n    case (a, b) -> a\n    case _ -> 0\n  }\n}\n"
  val overCr = parseCheck(over)
  assertEqualInt(
    countDiagCode(overCr, "T0198"),
    1,
    "a match arm tuple pattern over an Int (" + diagCodesOf(overCr) + ")"
  )
  val head = "package P\nfunc f(ps: in slice[(Int, Int)]): Int {\n  var s = 0\n  "
  val tail = " {\n    s = s + a\n  }\n  s\n}\n"
  val wrong = parseCheck(head + "for (a, b, c) in ps" + tail)
  assertEqualInt(countDiagCode(wrong, "T0198"), 1, "a 3-element for pattern over pairs (" + diagCodesOf(wrong) + ")")
  val ok = parseCheck(head + "for (a, b) in ps" + tail)
  assertEqualInt(diagCount(ok), 0, "the right arity is clean (" + diagCodesOf(ok) + ")")
  val nested = parseCheck(
    "package P\nfunc f(ps: in slice[(Int, (Int, Int))]): Int {\n  var s = 0\n  for (a, (b, c, d)) in ps {\n    s = s + a\n  }\n  s\n}\n"
  )
  assertEqualInt(countDiagCode(nested, "T0198"), 1, "a nested wrong arity (" + diagCodesOf(nested) + ")")
  val scalar = parseCheck(
    "package P\nfunc f(xs: in slice[Int]): Int {\n  var s = 0\n  for (a, b) in xs {\n    s = s + a\n  }\n  s\n}\n"
  )
  assertEqualInt(
    countDiagCode(scalar, "T0198"),
    1,
    "a tuple for pattern over Int elements (" + diagCodesOf(scalar) + ")"
  )
  val genericCr = parseCheck(
    "package P\nfunc f[T](xs: in slice[T]): Int {\n  var s = 0\n  for (a, b) in xs {\n    s = s + 1\n  }\n  s\n}\n"
  )
  assertEqualInt(
    countDiagCode(genericCr, "T0198"),
    0,
    "an element of unknown type stays lenient (" + diagCodesOf(genericCr) + ")"
  )
}

test "a local val's constructor pattern gets a match arm's head checks, and a non-record head is named (#7810)" {
  val bogus = "package P\nrecord R { n: Int }\nfunc f(r: in R): Int {\n  val Bogus { n } = r\n  n\n}\n"
  val bogusCr = parseCheck(bogus)
  assertEqualInt(countDiagCode(bogusCr, "T0146"), 1, "a head naming no record (" + diagCodesOf(bogusCr) + ")")
  assertTrue(
    Str.contains(diagMessageFor(bogusCr, "T0146"), "`Bogus` is not a record type"),
    "T0146 says so: " + diagMessageFor(bogusCr, "T0146")
  )
  val other = "package P\nrecord R { n: Int }\nrecord S { n: Int }\nfunc f(r: in R): Int {\n  val S { n } = r\n  n\n}\n"
  assertTrue(
    Str.contains(diagMessageFor(parseCheck(other), "T0146"), "is bound to a value of type R"),
    "a record head that is not the value's record keeps the shape message"
  )
}

func onlyCasePackages(): List[ImportedPackage] {
  val pkg = parse(
    "package PkgOnly\nunion Wrapped {\n  case Only(v: Int)\n}\npub func mkWrapped(): Wrapped {\n  Wrapped.Only(v = 1)\n}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "PkgOnly",
      items = pkg.file.items,
      imports = collectImportNames(pkg.file.imports),
      wholeImports = collectWholeImportNames(pkg.file.imports)
    )
  )
  packages
}

test "a local val's qualified constructor head to a package-private case is T0097 like a match arm's (#7810)" {
  val src = "package App\nimport PkgOnly\nfunc f(): Int {\n  val PkgOnly.Wrapped.Only(v) = mkWrapped()\n  v\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, onlyCasePackages())
  assertEqualInt(countDiagCode(cr, "T0097"), 1, "one T0097 (" + diagCodesOf(cr) + ")")
}

test "a type-qualified call T.m(x, args) is checked like x.m(args) (#8161, #8104)" {
  val head = "package P\nrecord Acc { a: Int }\nfunc Acc.scaled(self: in Acc, j: in Int, k: in Int): Int { j }\nfunc f(acc: in Acc): "
  val arity = parseCheck(head + "Int {\n  Acc.scaled(acc, 1)\n}\n")
  assertEqualInt(countDiagCode(arity, "T0042"), 1, "a missing argument (" + diagCodesOf(arity) + ")")
  val kind = parseCheck(head + "Int {\n  Acc.scaled(acc, \"x\", 2)\n}\n")
  assertEqualInt(countDiagCode(kind, "T0043"), 1, "a wrong argument type (" + diagCodesOf(kind) + ")")
  val result = parseCheck(head + "String {\n  Acc.scaled(acc, j = 1, k = 2)\n}\n")
  assertEqualInt(countDiagCode(result, "T0070"), 1, "the result is the function's Int (" + diagCodesOf(result) + ")")
  val named = parseCheck(head + "Int {\n  Acc.scaled(acc, k = 2, j = 1)\n}\n")
  assertEqualInt(diagCount(named), 0, "named arguments in any order are clean (" + diagCodesOf(named) + ")")
}

test "the type-qualified form of a dot-named bitwise name is not typed as the intrinsic (#8334)" {
  val src = "package P\nfunc Int.shl(self: in Int, n: in Int): Int = -1\nfunc f(k: in Int): Int {\n  k.shl(2) + Int.shl(k, 2)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "Int.shl(k, 2) beside k.shl(2) (" + diagCodesOf(cr) + ")")
}

test "async Result operands, Unit operands and or-pattern duplicates (#8249, #7916)" {
  val monads = "union Result[T, E] { case Ok(value: T); case Err(error: E) }\n"
  val asyncSrc = "package P\n" + monads + "async func g(): Result[Int, String] { Ok(value = 1) }\n" +
    "async func f(): Result[Int, String] {\n  val a = g()?\n  Ok(value = a)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(asyncSrc), "T0195"), 0, "an async call's Result operand")
  val unitSrc = "package P\n" + monads + "func g(): Unit {}\n" +
    "func f(): Result[Int, String] {\n  g()?\n  Ok(value = 1)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(unitSrc), "T0195"), 1, "a Unit operand is not a Result")
  val orSrc = "package P\nunion U { case A; case B; case C }\nfunc f(u: in U): Int {\n  match u {\n    case A | B -> 1\n    case A -> 2\n    case C -> 3\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(orSrc), "T0196"), 1, "a case an earlier or-pattern already matched")
}

test "an unsuffixed integer literal adopts Byte/UInt/ULong but never Double (#7881)" {
  val ok = parseCheck(
    "package P\nfunc f(): Int {\n  val b: Byte = 200\n  val u: UInt = 7\n  val g: () -> Byte = { -> 5 }\n  0\n}\n"
  )
  assertEqualInt(diagCount(ok), 0, "Byte, UInt and a Byte lambda (" + diagCodesOf(ok) + ")")
  val dbl = parseCheck("package P\nfunc f(): Int {\n  val d: Double = 2\n  0\n}\n")
  assertEqualInt(countDiagCode(dbl, "T0060"), 1, "an Int literal for a Double is a mismatch (" + diagCodesOf(dbl) + ")")
}

func hostCheck(src: in String): CheckResult {
  checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
}

test "a bracket literal argument takes the shape its parameter gives it (#8277, #8293)" {
  val lists = "import Std.CollectionsHost\n"
  val slice = hostCheck(
    "package P\n" + lists + "func s(xs: in slice[Long]): Long = xs[0]\nfunc f(): Long {\n  s([7, 8])\n}\n"
  )
  assertEqualInt(diagCount(slice), 0, "slice[Long] parameter (" + diagCodesOf(slice) + ")")
  val tup = hostCheck(
    "package P\n" + lists +
      "func p(t: in (array[2, Int], Int)): Int {\n  match t { case (a, n) -> a[0] + n }\n}\nfunc f(): Int {\n  p(([7, 8], 9))\n}\n"
  )
  assertEqualInt(diagCount(tup), 0, "tuple holding an array (" + diagCodesOf(tup) + ")")
  val bad = hostCheck(
    "package P\n" + lists + "func s(xs: in slice[Long]): Long = xs[0]\nfunc f(): Long {\n  s([\"a\"])\n}\n"
  )
  assertEqualInt(
    countDiagCode(bad, "T0043"),
    1,
    "a String literal for slice[Long] is rejected (" + diagCodesOf(bad) + ")"
  )
  val gen = hostCheck(
    "package P\n" + lists +
      "func g[T](xs: in List[T]): List[T] = xs\nfunc ga[T](x: in List[List[T]]): Int = x.count\n" +
      "func f(): Int {\n  val r: List[Long] = g([1, 2])\n  ga([[1], [2, 3]]) + r.count\n}\n"
  )
  assertEqualInt(diagCount(gen), 0, "result binds T; nested List[List[T]] (" + diagCodesOf(gen) + ")")
  val nested = hostCheck(
    "package P\n" + lists + "func f(): Int {\n  val b: slice[List[Int]] = [[1], [5, 6]]\n  b.length\n}\n"
  )
  assertEqualInt(diagCount(nested), 0, "slice[List[Int]] (" + diagCodesOf(nested) + ")")
  val lam = hostCheck(
    "package P\n" + lists + "func f(): Int {\n  val g: () -> List[Long] = { -> [1, 2] }\n  g().count\n}\n"
  )
  assertEqualInt(diagCount(lam), 0, "a lambda returning a literal where a List is expected (" + diagCodesOf(lam) + ")")
}

// `externAsObject(x)` (D212, #7975): the explicit upcast from an extern type to
// the host's root object type, so an extern value can sit in a `List[Obj]`.
func externUpcastCollectionCheck(arg: in String): CheckResult {
  val src = "package P\nimport Std.CollectionsHost\nextern type Obj = \"System.Object\"\nextern type Sb = \"System.Text.StringBuilder\"\nfunc f(xs: in List[Obj], b: in Sb): Unit {\n  xs.add(" +
    arg +
    ")\n}\n"
  checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
}

test "externAsObject lets an extern value into a List of the root object type" {
  val upcast = externUpcastCollectionCheck("externAsObject(b)")
  assertEqualInt(diagCount(upcast), 0, "with the upcast: clean (" + diagCodesOf(upcast) + ")")
  val bare = externUpcastCollectionCheck("b")
  assertEqualInt(countDiagCode(bare, "T0043"), 1, "without it the element check rejects: " + diagCodesOf(bare))
}

test "externAsObject rejects an operand that is not an extern type (T0205)" {
  val src = "package P\nextern type Obj = \"System.Object\"\nfunc f(n: in Int): Obj = externAsObject(n)\n"
  assertEqualInt(countDiagCode(preparedCheck(src), "T0205"), 1, "an Int operand: " + diagCodesOf(preparedCheck(src)))
}

test "externAsObject needs the root object type in scope (T0206)" {
  val src = "package P\nextern type Sb = \"System.Text.StringBuilder\"\nfunc f(b: in Sb): Unit {\n  val o = externAsObject(b)\n}\n"
  assertEqualInt(
    countDiagCode(preparedCheck(src), "T0206"),
    1,
    "no root object extern type: " + diagCodesOf(preparedCheck(src))
  )
}

// `.length` is the size member of `String`/`slice`/array and `.count` of
// `List`; `List` has no `length`, and the JVM backend rejects it (J009) while
// MSIL used to lower it silently (#7218).
func listLengthCheck(body: in String): CheckResult {
  val src = "package P\nimport Std.CollectionsHost\nfunc f(xs: in List[Int], s: in String, a: in slice[Int]): Int {\n" +
    body +
    "\n}\n"
  checkWithImportedPackages(parse(src).file, stdCollectionsHostPackages())
}

test ".length on a List is T0207 and names .count" {
  val cr = listLengthCheck("  xs.length")
  assertEqualInt(countDiagCode(cr, "T0207"), 1, diagCodesOf(cr))
  var named = false
  for d in cr.diagnostics {
    if d.code == "T0207" and d.message.contains(".count") {
      named = true
    }
  }
  assertTrue(named, "the message names .count: " + diagCodesOf(cr))
}

test ".length as a bound member value on a List is T0207" {
  val cr = listLengthCheck("  val n = xs.length\n  n")
  assertEqualInt(countDiagCode(cr, "T0207"), 1, diagCodesOf(cr))
}

test ".length() call form on a List is T0207" {
  val cr = listLengthCheck("  xs.length()")
  assertEqualInt(countDiagCode(cr, "T0207"), 1, diagCodesOf(cr))
}

test ".length stays valid on String and slice, and .count on List" {
  val cr = listLengthCheck("  s.length + a.length + xs.count")
  assertEqualInt(diagCount(cr), 0, diagCodesOf(cr))
}

test ".length on a package's own List-named record is not T0207" {
  val src = "package P\nrecord List[T] { length: Int }\nfunc f(xs: in List[Int]): Int {\n  xs.length\n}\n"
  assertEqualInt(countDiagCode(parseCheck(src), "T0207"), 0, diagCodesOf(parseCheck(src)))
}

test "a non-Std package declaring 'externAsObject' is T0140" {
  val src = "package P\nfunc externAsObject(n: in Int): Int {\n  n\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0140"), "externAsObject is a reserved built-in name")
}

test "a qualified enum case is a value of its enum (#8254)" {
  val head = "package P\nenum Color { case Red; case Green }\nfunc Color.num(self: in Color): Int { 1 }\n"
  val wrong = head + "func f(): String {\n  val c = Color.Red\n  val s: String = c.num()\n  s\n}\n"
  assertTrue(hasDiagCode(parseCheck(wrong), "T0060"), "the dot-named call on the case's value is typed")
  val asString = head + "func f(): String {\n  val s: String = Color.Green\n  s\n}\n"
  assertTrue(hasDiagCode(parseCheck(asString), "T0060"), "a case is not a String")
  val ok = head + "func f(): Int {\n  val c = Color.Red\n  c.num()\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "the call type-checks")
}

// D222 (#7955): a record with a `var` field that is not `ref` is warned.
test "W0031: a var field in a plain record" {
  val plain = "package P\nrecord C {\n  var n: Int\n}\n"
  assertEqualInt(countDiagCode(parseCheck(plain), "W0031"), 1, diagCodesOf(parseCheck(plain)))
  val marked = "package P\nref record C {\n  var n: Int\n}\n"
  assertEqualInt(countDiagCode(parseCheck(marked), "W0031"), 0, "ref record is silent")
  val value = "package P\nrecord C {\n  n: Int\n}\n"
  assertEqualInt(countDiagCode(parseCheck(value), "W0031"), 0, "no var field")
  val markedValue = "package P\nref record C {\n  n: Int\n}\n"
  assertEqualInt(countDiagCode(parseCheck(markedValue), "W0031"), 0, "ref without var is accepted")
}

// ─────────────────────────────────────────────────────────────────────────────
// Calls to a member of an `extern package { ... }` block (#7934) are checked
// against its declared signature, whether addressed by the block's own path
// or through the enclosing package.
// ─────────────────────────────────────────────────────────────────────────────
func externBlockSrc(body: in String): String {
  "package T\n" + "@axiom(\"test axiom\")\n" + "extern package lyric.demo.Host {\n" + "  pub func twice(x: Int): Int\n" +
    "  pub func label(s: String, n: Int): String\n" +
    "}\n" +
    "func f(): Int {\n" +
    body +
    "}\n"
}

test "a correct call into an extern package block is clean and its result flows on (#7934)" {
  val cr = parseCheck(
    externBlockSrc(
      "  val y = lyric.demo.Host.twice(3)\n  val s: String = lyric.demo.Host.label(\"a\", y)\n  y\n"
    )
  )
  assertEqualInt(diagCount(cr), 0, "correct block calls: clean (" + diagCodesOf(cr) + ")")
  val typed = parseCheck(externBlockSrc("  val b: Bool = lyric.demo.Host.twice(3)\n  0\n"))
  assertTrue(
    Str.contains(diagMessageFor(typed, "T0060"), "initialiser has type Int"),
    "twice(3) types as the declared Int (" + diagMessageFor(typed, "T0060") + ")"
  )
  val later = parseCheck(externBlockSrc("  val y = lyric.demo.Host.twice(3)\n  val s: String = y\n  0\n"))
  assertEqualInt(countDiagCode(later, "T0060"), 1, "inferred Int bound as String: T0060 (" + diagCodesOf(later) + ")")
}

test "an extern package block argument of the wrong type is T0043 (#7934)" {
  val cr = parseCheck(externBlockSrc("  lyric.demo.Host.twice(\"hi\")\n"))
  assertEqualInt(countDiagCode(cr, "T0043"), 1, "String passed for Int: T0043 (" + diagCodesOf(cr) + ")")
  val second = parseCheck(externBlockSrc("  lyric.demo.Host.label(\"a\", \"b\")\n  0\n"))
  assertEqualInt(
    countDiagCode(second, "T0043"),
    1,
    "String passed for the Int parameter: T0043 (" + diagCodesOf(second) + ")"
  )
}

test "an extern package block call with the wrong number of arguments is T0042 (#7934)" {
  val cr = parseCheck(externBlockSrc("  lyric.demo.Host.twice(1, 2)\n"))
  assertEqualInt(countDiagCode(cr, "T0042"), 1, "two arguments for one parameter: T0042 (" + diagCodesOf(cr) + ")")
  val none = parseCheck(externBlockSrc("  lyric.demo.Host.twice()\n"))
  assertEqualInt(countDiagCode(none, "T0042"), 1, "no arguments for one parameter: T0042 (" + diagCodesOf(none) + ")")
}

func externKernelBlockPackages(): List[ImportedPackage] {
  val kernel = parse(
    "package Lib.Kernel\n" + "@axiom(\"test axiom\")\n" + "extern package Foo.Bar {\n" +
      "  pub func doThing(x: Int): Int\n" +
      "}\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Kernel",
      items = kernel.file.items,
      imports = collectImportNames(kernel.file.imports),
      wholeImports = collectWholeImportNames(kernel.file.imports)
    )
  )
  packages
}

test "a call through the enclosing package into an extern package block is checked (#7934)" {
  val good = "package App\nimport Lib.Kernel\nfunc f(): Int {\n  val y = Lib.Kernel.doThing(1)\n  y\n}\n"
  val goodCr = checkWithImportedPackages(parse(good).file, externKernelBlockPackages())
  assertEqualInt(diagCount(goodCr), 0, "enclosing-package call: clean (" + diagCodesOf(goodCr) + ")")
  val bad = "package App\nimport Lib.Kernel\nfunc f(): Int {\n  Lib.Kernel.doThing(\"s\")\n}\n"
  val badCr = checkWithImportedPackages(parse(bad).file, externKernelBlockPackages())
  assertEqualInt(countDiagCode(badCr, "T0043"), 1, "String for Int: T0043 (" + diagCodesOf(badCr) + ")")
  val arity = "package App\nimport Lib.Kernel\nfunc f(): Int {\n  Lib.Kernel.doThing(1, 2)\n}\n"
  val arityCr = checkWithImportedPackages(parse(arity).file, externKernelBlockPackages())
  assertEqualInt(countDiagCode(arityCr, "T0042"), 1, "wrong arity: T0042 (" + diagCodesOf(arityCr) + ")")
}

test "a wrapper named like an extern package block member keeps its own signature (#7934)" {
  val src = "package T\n" + "@axiom(\"test axiom\")\n" + "extern package lyric.demo.Host {\n" +
    "  pub func query(id: Int): String\n" +
    "}\n" +
    "pub func query(id: in Int): String {\n" +
    "  lyric.demo.Host.query(id)\n" +
    "}\n" +
    "func f(): String {\n" +
    "  query(1)\n" +
    "}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "wrapper over a same-named member: clean (" + diagCodesOf(cr) + ")")
  val bad = parseCheck(src + "func g(): String {\n  lyric.demo.Host.query(\"x\")\n}\n")
  assertEqualInt(countDiagCode(bad, "T0043"), 1, "the member call is checked: T0043 (" + diagCodesOf(bad) + ")")
}

// #7996, #8017: an operator on a type parameter is valid when its `where`
// clause bounds the parameter by the operator's marker.
func genericOp(sigBound: in String, body: in String): String {
  "package P\nfunc f[T](a: in T, b: in T): T " + sigBound + " {\n  " + body + "\n}\n"
}

func genericCmp(bound: in String, op: in String): String {
  "package P\nfunc f[T](a: in T, b: in T): Bool " + bound + " {\n  a " + op + " b\n}\n"
}

test "arithmetic operators on a bounded type parameter type-check (#7996, #8017)" {
  assertEqualInt(diagCount(parseCheck(genericOp("where T: Add", "a + b"))), 0, "Add")
  assertEqualInt(diagCount(parseCheck(genericOp("where T: Sub", "a - b"))), 0, "Sub")
  assertEqualInt(diagCount(parseCheck(genericOp("where T: Mul", "a * b"))), 0, "Mul")
  assertEqualInt(diagCount(parseCheck(genericOp("where T: Div", "a / b"))), 0, "Div")
  assertEqualInt(diagCount(parseCheck(genericOp("where T: Mod", "a % b"))), 0, "Mod")
  assertEqualInt(diagCount(parseCheck(genericOp("where T: Add + Sub", "a + (b - a)"))), 0, "two bounds")
}

test "relational operators on a Compare-bounded type parameter type-check (#8017)" {
  assertEqualInt(diagCount(parseCheck(genericCmp("where T: Compare", "<"))), 0, "<")
  assertEqualInt(diagCount(parseCheck(genericCmp("where T: Compare", "<="))), 0, "<=")
  assertEqualInt(diagCount(parseCheck(genericCmp("where T: Compare", ">"))), 0, ">")
  assertEqualInt(diagCount(parseCheck(genericCmp("where T: Compare", ">="))), 0, ">=")
}

test "an operator on a type parameter without its bound is still rejected (#8017)" {
  assertTrue(hasDiagCode(parseCheck(genericOp("", "a + b")), "T0030"), "+ without a bound")
  assertTrue(hasDiagCode(parseCheck(genericOp("where T: Sub", "a + b")), "T0030"), "+ under Sub")
  assertTrue(hasDiagCode(parseCheck(genericOp("where T: Add", "a - b")), "T0030"), "- under Add")
  assertTrue(hasDiagCode(parseCheck(genericOp("where T: Add", "a * b")), "T0030"), "* under Add")
  assertTrue(hasDiagCode(parseCheck(genericOp("where T: Compare", "a / b")), "T0030"), "/ under Compare")
  assertTrue(hasDiagCode(parseCheck(genericOp("where T: Add", "a % b")), "T0030"), "% under Add")
  assertTrue(hasDiagCode(parseCheck(genericCmp("", "<")), "T0033"), "< without a bound")
  assertTrue(hasDiagCode(parseCheck(genericCmp("where T: Add", ">")), "T0033"), "> under Add")
}

test "a bounded operator takes two values of the one type parameter (#7996)" {
  val withInt = "package P\nfunc f[T](a: in T): T where T: Add {\n  a + 1\n}\n"
  assertTrue(hasDiagCode(parseCheck(withInt), "T0031"), "T + Int")
  val intFirst = "package P\nfunc f[T](a: in T): T where T: Add {\n  1 + a\n}\n"
  assertTrue(hasDiagCode(parseCheck(intFirst), "T0031"), "Int + T")
  val twoParams = "package P\nfunc f[T, U](a: in T, b: in U): T where T: Add, U: Add {\n  a + b\n}\n"
  assertTrue(hasDiagCode(parseCheck(twoParams), "T0031"), "T + U")
  val cmpInt = "package P\nfunc f[T](a: in T): Bool where T: Compare {\n  a < 3\n}\n"
  assertTrue(hasDiagCode(parseCheck(cmpInt), "T0033"), "T < Int")
}

test "the result of a bounded arithmetic operator is the type parameter (#7996)" {
  val ok = "package P\nfunc f[T](a: in T, b: in T): T where T: Add {\n  val s: T = a + b\n  s\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "T + T is T")
}

test "compound assignment on a type parameter needs its bound (#8017)" {
  val ok = "package P\nfunc f[T](a: in T, b: in T): T where T: Add {\n  var x = a\n  x += b\n  x\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "+= under Add")
  val bad = "package P\nfunc f[T](a: in T, b: in T): T {\n  var x = a\n  x += b\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0030"), "+= without a bound")
  val wrong = "package P\nfunc f[T](a: in T, b: in T): T where T: Sub {\n  var x = a\n  x += b\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(wrong), "T0030"), "+= under Sub")
  val mixed = "package P\nfunc f[T](a: in T): T where T: Add {\n  var x = a\n  x += 1\n  x\n}\n"
  assertTrue(hasDiagCode(parseCheck(mixed), "T0031"), "+= with an Int")
}

test "the docs sum example type-checks (#8017)" {
  val src = "package P\nfunc sum[T](xs: in slice[T]): T\n  where T: Add + Default\n{\n  var total = T.default()\n  for x in xs { total = total + x }\n  return total\n}\n"
  assertEqualInt(diagCount(parseCheck(src)), 0, "sum[T] where T: Add + Default")
}

test "a bare type parameter is not Bool where a clause, condition or operand needs one (#8332)" {
  val quant = "package P\ngeneric[T] record H {\n  v: T\n  invariant: forall (k: Byte) { v }\n}\n"
  val quantCr = parseCheck(quant)
  assertEqualInt(countDiagCode(quantCr, "T0132"), 1, "forall body of type T (" + diagCodesOf(quantCr) + ")")
  val exists = "package P\ngeneric[T] record H {\n  v: T\n  invariant: exists (k: Byte) { v }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(exists), "T0132"), 1, "exists body of type T")
  val clause = "package P\nfunc f[T](x: in T): Int\n  requires: x\n{\n  1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(clause), "T0132"), 1, "requires clause of type T")
  val whileSrc = "package P\nfunc f[T](x: in T): Int {\n  while x { return 1 }\n  0\n}\n"
  assertEqualInt(countDiagCode(parseCheck(whileSrc), "T0066"), 1, "while condition of type T")
  val andSrc = "package P\nfunc f[T](x: in T, b: in Bool): Bool {\n  b and x\n}\n"
  assertEqualInt(countDiagCode(parseCheck(andSrc), "T0034"), 1, "right operand of and has type T")
  val ok = "package P\ngeneric[T] record H {\n  v: T\n  invariant: forall (k: Byte) { k == k }\n}\nfunc f[T](x: in T, b: in Bool): Bool {\n  b and (b or not b)\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "Bool bodies and operands stay clean")
}

test "a field of the record that holds the enclosing T is T, not an unknown type (#8018, #8449)" {
  val head = "package P\nref record Box[T] { var v: T }\nfunc bump(n: inout Int): Unit { n = n + 1 }\n"
  val byRef = parseCheck(head + "func g[T](b: in Box[T]): Unit {\n  bump(b.v)\n}\n")
  assertEqualInt(countDiagCode(byRef, "T0043"), 1, "b.v passed to inout Int (" + diagCodesOf(byRef) + ")")
  val bnd = parseCheck(head + "func g[T](b: in Box[T]): Int {\n  val n: Int = b.v\n  n\n}\n")
  assertEqualInt(countDiagCode(bnd, "T0060"), 1, "b.v bound as Int (" + diagCodesOf(bnd) + ")")
  val member = parseCheck(head + "func g[T](b: in Box[T]): Int {\n  b.v.zork\n}\n")
  assertEqualInt(countDiagCode(member, "T0197"), 1, "b.v.zork (" + diagCodesOf(member) + ")")
  val ok = parseCheck(
    head + "func id[T](x: in T): T { x }\nfunc g[T](b: in Box[T]): T {\n  val q: T = b.v\n  id(q)\n}\n"
  )
  assertEqualInt(diagCount(ok), 0, "T to T is clean (" + diagCodesOf(ok) + ")")
  val concrete = parseCheck(head + "func g(b: in Box[Int]): Unit {\n  bump(b.v)\n}\n")
  assertEqualInt(diagCount(concrete), 0, "a concrete instantiation still passes")
}

test "a generic record constructor does not take explicit type arguments (#7786)" {
  val bad = "package P\ngeneric[T] record Box { value: T }\nfunc f(): Long {\n  val b = Box[Long](value = 5)\n  b.value\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0208"), 1, "Box[Long](...) (" + diagCodesOf(badCr) + ")")
  val ok = "package P\ngeneric[T] record Box { value: T }\nfunc f(): Long {\n  val b: Box[Long] = Box(value = 5)\n  b.value\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "the annotated binding is the supported form")
}

test "remove on a List, Map or Set is a Bool (#7978)" {
  val head = "package P\nimport Std.CollectionsHost\n"
  val list = head + "func f(xs: in List[Int]): String {\n  val s: String = xs.remove(1)\n  s\n}\n"
  val listCr = checkWithImportedPackages(parse(list).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(listCr, "T0060"), 1, "List.remove (" + diagCodesOf(listCr) + ")")
  val map = head + "func f(m: in Map[String, Int]): String {\n  val s: String = m.remove(\"a\")\n  s\n}\n"
  val mapCr = checkWithImportedPackages(parse(map).file, stdCollectionsHostPackages())
  assertEqualInt(countDiagCode(mapCr, "T0060"), 1, "Map.remove (" + diagCodesOf(mapCr) + ")")
  val ok = head + "func f(xs: in List[Int]): Bool {\n  xs.remove(1)\n}\n"
  val okCr = checkWithImportedPackages(parse(ok).file, stdCollectionsHostPackages())
  assertEqualInt(diagCount(okCr), 0, "the Bool result is usable (" + diagCodesOf(okCr) + ")")
}

test "a member of a where-bounded type parameter read off a record field resolves through the bound (#8018)" {
  val src = "package P\ninterface Named {\n  func name(self: in Self): String\n}\nref record Box[T] { var v: T }\nfunc g[T](b: in Box[T]): String where T: Named {\n  b.v.name()\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "b.v.name() under T: Named (" + diagCodesOf(cr) + ")")
}

test "a call of an unknown method on a type parameter is T0197 (#8018)" {
  val named = "package P\ninterface Named {\n  func name(self: in Self): String\n}\nref record Box[T] { var v: T }\n"
  val bare = parseCheck("package P\nfunc f[T](x: in T): Int {\n  x.zork()\n}\n")
  assertEqualInt(countDiagCode(bare, "T0197"), 1, "x.zork() on an unbounded T (" + diagCodesOf(bare) + ")")
  val bounded = parseCheck(named + "func g[T](x: in T): String where T: Named {\n  x.zork()\n}\n")
  assertEqualInt(countDiagCode(bounded, "T0197"), 1, "x.zork() under T: Named (" + diagCodesOf(bounded) + ")")
  val viaField = parseCheck(named + "func g[T](b: in Box[T]): String where T: Named {\n  b.v.zork()\n}\n")
  assertEqualInt(countDiagCode(viaField, "T0197"), 1, "b.v.zork() under T: Named (" + diagCodesOf(viaField) + ")")
  val promised = parseCheck(named + "func g[T](x: in T): String where T: Named {\n  x.name()\n}\n")
  assertEqualInt(diagCount(promised), 0, "the bound's own method is fine (" + diagCodesOf(promised) + ")")
  val universal = parseCheck("package P\nfunc g[T](x: in T): String {\n  x.toString()\n}\n")
  assertEqualInt(diagCount(universal), 0, "toString is on every value (" + diagCodesOf(universal) + ")")
  val recordLevel = parseCheck(
    "package P\nref record Box[T] {\n  var v: T\n  func peek(self: in Box[T]): Int {\n    self.v.zork()\n  }\n}\n"
  )
  assertEqualInt(
    countDiagCode(recordLevel, "T0197"),
    0,
    "a record-level T has no bounds in scope, so it is not diagnosed"
  )
  val implLevel = parseCheck(
    "package P\nrecord Box[T] {\n  value: T\n}\ninterface Peek {\n  func peek(self: in Self): Int\n}\nimpl[T] Peek for Box[T] {\n  func peek(self: in Box[T]): Int {\n    self.value.zork()\n  }\n}\n"
  )
  assertEqualInt(
    countDiagCode(implLevel, "T0197"),
    0,
    "an impl-level T is a type argument of the self type, so it is not diagnosed (" + diagCodesOf(implLevel) + ")"
  )
  val kernel = parseCheck(
    "package P\nextern type JClass = \"java.lang.Class\"\nfunc cls[A](target: in A): String {\n  val c: JClass = target.getClass()\n  c.getName()\n}\n"
  )
  assertEqualInt(
    countDiagCode(kernel, "T0197"),
    0,
    "an FFI-boundary package (declares an extern type) resolves the call on the host type (" + diagCodesOf(kernel) + ")"
  )
}

test "a call through a function-typed field of an open hoisted receiver is T0154 until annotated (#8047)" {
  val decls = "package P\nref record H[T] { var handler: (Int) -> T }\nfunc openH[T](n: in Int): H[T] {\n  val h: H[T] = openH(n)\n  h\n}\nasync func five(): Int { 5 }\n"
  val bad = decls + "async func f(): Int {\n  openH(1).handler(await five())\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0154"), 1, "nothing fixes T: one T0154 (" + diagCodesOf(badCr) + ")")
  val ok = decls + "async func f(): Int {\n  val h: H[Int] = openH(1)\n  h.handler(await five())\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(countDiagCode(okCr, "T0154"), 0, "the annotated receiver is clean (" + diagCodesOf(okCr) + ")")
}

test "a protected type's members cannot be overloaded (#8104)" {
  val bad = "package P\nprotected type Ctr {\n  var c: Int = 0\n  entry bump(): Unit { c = c + 1 }\n  entry bump(by: in Int): Unit { c = c + by }\n}\n"
  val badCr = parseCheck(bad)
  assertEqualInt(countDiagCode(badCr, "T0209"), 1, "two entries named bump (" + diagCodesOf(badCr) + ")")
  val mixed = "package P\nprotected type Ctr {\n  var c: Int = 0\n  entry bump(): Unit { c = c + 1 }\n  func bump(by: in Int): Int { c + by }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(mixed), "T0209"), 1, "an entry and a function of one name")
  val ok = "package P\nprotected type Ctr {\n  var c: Int = 0\n  entry bump(): Unit { c = c + 1 }\n  entry bumpBy(by: in Int): Unit { c = c + by }\n}\n"
  assertEqualInt(diagCount(parseCheck(ok)), 0, "distinct names are clean")
}

// #7879: a lambda argument is typed twice per call (a lenient first pass, then
// against the selected parameter type), so a lambda whose body calls a function
// with another lambda argument cost 2^depth checks.
func nestedLambdaSource(depth: in Int): String {
  var open = ""
  var close = ""
  var i = 0
  while i < depth {
    open = open + "each(xs, { a" + toString(i) + " ->\n"
    close = close + "})\n"
    i = i + 1
  }
  "package P\nfunc each[T](xs: in slice[T], f: in (T) -> Unit): Unit {\n  for x in xs { f(x) }\n}\n" +
    "func run(xs: in slice[Int], out: in List[Int]): Unit {\n" +
    open +
    "out.add(a" +
    toString(depth - 1) +
    " + a0)\n" +
    close +
    "}\n"
}

test "lambda arguments nested to depth 14 check in polynomial time (#7879)" {
  val start = Time.nowEpochMillis()
  val src = nestedLambdaSource(14)
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0042"), 0, "no argument errors (" + diagCodesOf(cr) + ")")
  assertEqualInt(countDiagCode(cr, "T0043"), 0, "no argument type errors (" + diagCodesOf(cr) + ")")
  val elapsed = Time.nowEpochMillis() - start
  assertTrue(elapsed < 20000i64, "depth-14 lambda nest checked in " + toString(elapsed) + " ms")
}

test "a lambda argument is still checked against its parameter type when nested (#7879)" {
  val src = "package P\nfunc each[T](xs: in slice[T], f: in (T) -> Unit): Unit {\n  for x in xs { f(x) }\n}\n" +
    "func run(xs: in slice[Int]): Unit {\n  each(xs, { a ->\n    each(xs, { b ->\n      val s: String = a + b\n    })\n  })\n}\n"
  val cr = parseCheck(src)
  assertTrue(diagCount(cr) > 0, "the nested mismatch is reported (" + diagCodesOf(cr) + ")")
}

// #8471: a method call on a slice that names none of its members is rejected
// by the front end; `Std.Iter.filter` is a plain function, so `xs.filter(..)`
// bound nothing on either backend.
test "method syntax on a slice naming a plain function is T0113 (#8471)" {
  val src = "package P\nfunc keep(xs: in slice[Int], k: in Int): slice[Int] {\n  xs.filter({ u -> u > k })\n}\n" +
    "func filter(xs: in slice[Int], p: in (Int) -> Bool): slice[Int] { xs }\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0113"), 1, "xs.filter(..) (" + diagCodesOf(cr) + ")")
  assertTrue(diagMessagesContain(cr, "call it as 'filter(xs, ...)'"), "the message names the function form")
  val ok = "package P\nfunc keep(xs: in slice[Int], k: in Int): slice[Int] {\n  filter(xs, { u -> u > k })\n}\n" +
    "func filter(xs: in slice[Int], p: in (Int) -> Bool): slice[Int] { xs }\n"
  assertEqualInt(countDiagCode(parseCheck(ok), "T0113"), 0, "the function form is clean")
  val builtin = "package P\nfunc f(xs: in slice[Int]): Int {\n  xs.append(1).concat(xs).slice(0, 1).length\n}\n"
  assertEqualInt(countDiagCode(parseCheck(builtin), "T0113"), 0, "built-in slice members are clean")
  val toArr = "package P\nfunc f(xs: in slice[Int]): Int {\n  xs.toArray().length\n}\n"
  assertEqualInt(countDiagCode(parseCheck(toArr), "T0113"), 0, "toArray is the identity on a slice (#7480)")
}

test "value-returning lambdas nested three deep keep their types under the lenient first pass (#7879)" {
  val head = "package P\nfunc mapS[T, U](xs: in slice[T], f: in (T) -> U): slice[U] {\n  [f(xs[0])]\n}\n"
  val ok = head +
    "func run(xs: in slice[Int], ys: in slice[Int]): Int {\n  val r = mapS(xs, { a -> mapS(ys, { b -> mapS(xs, { c -> a + b + c }) }) })\n  r[0][0][0]\n}\n"
  val okCr = parseCheck(ok)
  assertEqualInt(diagCount(okCr), 0, "the nested result is slice[slice[slice[Int]]] (" + diagCodesOf(okCr) + ")")
  val bad = head +
    "func run(xs: in slice[Int], ys: in slice[Int]): Int {\n  val r = mapS(xs, { a -> mapS(ys, { b -> mapS(xs, { c -> a + b + c + \"x\" }) }) })\n  r[0][0][0]\n}\n"
  assertTrue(diagCount(parseCheck(bad)) > 0, "a mismatch in the innermost body is still reported")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7368: a qualified function value reports "ambiguous qualifier" (several
// packages end in it, none in scope) apart from "overloaded function" (one
// package declares several overloads).
// ─────────────────────────────────────────────────────────────────────────────
func importedPkg(name: in String, src: in String): ImportedPackage {
  val pr = parse(src)
  ImportedPackage(
    name = name,
    items = pr.file.items,
    imports = collectImportNames(pr.file.imports),
    wholeImports = collectWholeImportNames(pr.file.imports),
    reexports = collectReexportNames(pr.file.imports)
  )
}

test "a qualified function value whose qualifier ends several unimported packages is an ambiguous qualifier" {
  val packages: List[ImportedPackage] = newList()
  packages.add(importedPkg("Lib.Sub.Bar", "package Lib.Sub.Bar\npub func parse(s: in String): Int { 1 }\n"))
  packages.add(importedPkg("Other.Sub.Bar", "package Other.Sub.Bar\npub func parse(s: in String): Int { 2 }\n"))
  val src = "package App\nfunc g(): Unit {\n  val f: (String) -> Int = Sub.Bar.parse\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0123"), "ambiguous qualifier: T0123")
  assertTrue(diagMessagesContain(cr, "is ambiguous"), "the message calls the qualifier ambiguous")
  assertTrue(
    diagMessagesContain(cr, "Lib.Sub.Bar") and diagMessagesContain(cr, "Other.Sub.Bar"),
    "the message names both packages"
  )
  assertTrue(diagMessagesContain(cr, "full package path"), "the message advises the full package path")
  assertTrue(not diagMessagesContain(cr, "wrap the call in a lambda"), "no lambda advice for an ambiguous qualifier")
}

test "a qualified function value naming overloads keeps the lambda advice" {
  val packages: List[ImportedPackage] = newList()
  packages.add(
    importedPkg(
      "Ovl.Other",
      "package Ovl.Other\npub func pad(s: in String, n: in Int): String { s }\npub func pad(s: in String): String { s }\n"
    )
  )
  val src = "package Ovl.App\nimport Ovl.Other\nfunc g(): Unit {\n  val f: (String) -> String = Other.pad\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0123"), "overloads: T0123")
  assertTrue(diagMessagesContain(cr, "wrap the call in a lambda"), "overloads keep the lambda advice")
  assertTrue(not diagMessagesContain(cr, "is ambiguous"), "overloads are not an ambiguous qualifier")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7799: a qualified name through a facade package finds what the facade
// re-exports from its own imports, as the bare name does (kernel/host idiom).
// ─────────────────────────────────────────────────────────────────────────────
test "an aliased facade import resolves a re-exported function qualified" {
  val packages: List[ImportedPackage] = newList()
  packages.add(importedPkg("Host.Impl", "package Host.Impl\npub func make(): Int { 4 }\n"))
  packages.add(importedPkg("Host.Facade", "package Host.Facade\nimport Host.Impl\npub func other(): Int { 1 }\n"))
  // Through an import the facade does not re-export the name is not found
  // (docs/70 §4.3, D311); through a re-export (`pub use`) it is.
  val aliased = "package App\nimport Host.Facade as F\nfunc g(): Int {\n  F.make()\n}\n"
  val ca = checkWithImportedPackages(parse(aliased).file, packages)
  assertTrue(errorCount(ca) > 0, "F.make(): the facade does not re-export Host.Impl")
  val full = "package App\nimport Host.Facade\nfunc g(): Int {\n  Host.Facade.make()\n}\n"
  val cf = checkWithImportedPackages(parse(full).file, packages)
  assertTrue(errorCount(cf) > 0, "Host.Facade.make(): the facade does not re-export Host.Impl")
  val fullRe: List[ImportedPackage] = newList()
  fullRe.add(importedPkg("Host.Impl", "package Host.Impl\npub func make(): Int { 4 }\n"))
  fullRe.add(importedPkg("Host.Facade", "package Host.Facade\npub use Host.Impl\npub func other(): Int { 1 }\n"))
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(full).file, fullRe)),
    0,
    "Host.Facade.make() through a re-export"
  )
  val reexporting: List[ImportedPackage] = newList()
  reexporting.add(importedPkg("Host.Impl", "package Host.Impl\npub func make(): Int { 4 }\n"))
  reexporting.add(importedPkg("Host.Facade", "package Host.Facade\npub use Host.Impl\npub func other(): Int { 1 }\n"))
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(aliased).file, reexporting)),
    0,
    "F.make() through a re-export needs nothing"
  )
  val missing = "package App\nimport Host.Facade as F\nfunc g(): Int {\n  F.absent()\n}\n"
  assertTrue(
    hasDiagCode(checkWithImportedPackages(parse(missing).file, packages), "T0020"),
    "a name neither the facade nor its imports declare is still T0020"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// #8350: a module-level val, a local or a parameter of function type hides an
// imported function of the same name in call position.
// ─────────────────────────────────────────────────────────────────────────────
test "a function-typed val, local or parameter hides an imported function in call position" {
  val packages: List[ImportedPackage] = newList()
  packages.add(importedPkg("Lib", "package Lib\npub func twice(n: in Int): Int { n + n }\n"))
  val moduleVal = "package App\nimport Lib.{twice}\nval twice: (Int) -> Bool = { n -> n > 1 }\nfunc g(): Bool {\n  twice(3)\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(moduleVal).file, packages)),
    0,
    "module-level val: the call is the val's (Bool), not Lib.twice (Int)"
  )
  val param = "package App\nimport Lib.{twice}\nfunc g(twice: in (Int) -> Bool): Bool {\n  twice(3)\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(param).file, packages)),
    0,
    "parameter: the call is the parameter's"
  )
  val local = "package App\nimport Lib.{twice}\nfunc g(): Bool {\n  val twice: (Int) -> Bool = { n -> n > 1 }\n  twice(3)\n}\n"
  assertEqualInt(diagCount(checkWithImportedPackages(parse(local).file, packages)), 0, "local: the call is the local's")
  val control = "package App\nimport Lib.{twice}\nfunc g(): Int {\n  twice(3)\n}\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(control).file, packages)),
    0,
    "control: with no shadowing the import is called"
  )
}

// #8327: a fixture is the module-level `val` `lyric test` makes it in every
// command, so a helper that reads one type-checks and reaches codegen as a
// `val` read instead of a dropped fixture.
test "fixtures become module vals before the build checks them (#8327)" {
  val src = "@test_module\npackage P\nfixture base: Int = 41\nfunc helper(): Int { base + 1 }\ntest \"t\" {\n  val y: Int = helper()\n}\n"
  val res = Lyric.Pipeline.pipePrepareForCheck(parse(src).file, false)
  assertEqualInt(res.diagnostics.count, 0, "no diagnostics")
  var fixtures = 0
  var vals = 0
  for it in res.file.items {
    match it.kind {
      case IFixture(_) -> {
        fixtures = fixtures + 1
      }
      case IVal(_) -> {
        vals = vals + 1
      }
      case _ -> ()
    }
  }
  assertEqualInt(fixtures, 0, "no fixture item survives")
  assertEqualInt(vals, 1, "the fixture is a val")
  assertEqualInt(diagCount(check(res.file)), 0, "the helper reads the fixture")
}

// #7989: a qualified call through an import no dependency provides reports the
// package and never resolves to an unrelated function of the same bare name.
test "a qualified call into a package no dependency provides is T0215 (#7989)" {
  val aliased = checkRenamed("package App\nimport PkgGone as G\nfunc f(): Int { G.fromY() }\n")
  assertEqualInt(countDiagCode(aliased, "T0215"), 1, "alias: " + diagCodesOf(aliased))
  assertTrue(diagMessageFor(aliased, "T0215").contains("PkgGone"), diagMessageFor(aliased, "T0215"))
  assertEqualInt(countDiagCode(aliased, "T0043"), 0, "no argument mismatch against another package's fromY")
  val plain = checkRenamed("package App\nimport PkgGone\nfunc f(): Int { PkgGone.fromY() }\n")
  assertEqualInt(countDiagCode(plain, "T0215"), 1, "plain import: " + diagCodesOf(plain))
  val known = checkRenamed("package App\nimport PkgY as Y\nfunc f(): Int { Y.fromY() }\n")
  assertEqualInt(diagCount(known), 0, "a provided package resolves: " + diagCodesOf(known))
}

// T0212 (#7214, D280): what a `pub` or `internal` declaration exposes names
// only types at least as visible, checked against its effective visibility.
test "T0212: exported signatures name only exported types" {
  val ret = "package P\nrecord Secret {\n  n: Int\n}\npub func make(): Secret {\n  Secret(n = 1)\n}\n"
  assertTrue(hasDiagCode(parseCheck(ret), "T0212"), "a pub function returning a private type is T0212")
  val inArg = "package P\nunion NoMsg {\n  case Never\n}\npub func f(): List[NoMsg] {\n  newList()\n}\n"
  assertTrue(hasDiagCode(parseCheck(inArg), "T0212"), "a private type inside a generic argument is T0212")
  val field = "package P\nrecord Inner {\n  n: Int\n}\npub record Outer {\n  inner: Inner\n}\n"
  assertTrue(hasDiagCode(parseCheck(field), "T0212"), "a pub record field of a private type is T0212")
  val payload = "package P\nrecord Inner {\n  n: Int\n}\npub union U {\n  case A(i: Inner)\n}\n"
  assertTrue(hasDiagCode(parseCheck(payload), "T0212"), "a pub union payload of a private type is T0212")
  val internalPub = "package P\ninternal record Mid {\n  n: Int\n}\npub func f(m: in Mid): Int {\n  m.n\n}\n"
  assertTrue(hasDiagCode(parseCheck(internalPub), "T0212"), "a pub function taking an internal type is T0212")
  val internalOk = "package P\ninternal record Mid {\n  n: Int\n}\ninternal func f(m: in Mid): Int {\n  m.n\n}\n"
  assertFalse(hasDiagCode(parseCheck(internalOk), "T0212"), "an internal function may take an internal type")
  val dotNamed = "package P\nrecord Widget {\n  n: Int\n}\npub func Widget.create(): Widget {\n  Widget(n = 1)\n}\n"
  assertFalse(hasDiagCode(parseCheck(dotNamed), "T0212"), "a dot-named function reaches no further than its receiver")
  val method = "package P\nrecord Widget {\n  n: Int\n  pub func twice(self: in Widget): Widget = Widget(n = self.n * 2)\n}\n"
  assertFalse(
    hasDiagCode(parseCheck(method), "T0212"),
    "a method in a private type's body reaches no further than the type"
  )
  val opaq = "package P\nrecord Inner {\n  n: Int\n}\npub opaque type Box {\n  inner: Inner\n}\n"
  assertFalse(hasDiagCode(parseCheck(opaq), "T0212"), "an opaque type's representation is not exposed")
  val generics = "package P\npub func id[T](x: in T): T = x\n"
  assertFalse(hasDiagCode(parseCheck(generics), "T0212"), "a generic parameter is not a declared type")
}

// An alias is transparent, so a signature naming a private alias exposes what
// the alias stands for (#8894).
test "T0212: a private alias in an exported signature is checked as its target" {
  val builtin = "package P\nalias Count = Int\npub record R {\n  n: Count\n}\npub func f(c: in List[Count]): Count {\n  0\n}\n"
  assertFalse(hasDiagCode(parseCheck(builtin), "T0212"), "a private alias of a built-in type exposes nothing private")
  val chain = "package P\nalias A = Int\nalias B = A\npub func f(): B {\n  1\n}\n"
  assertFalse(hasDiagCode(parseCheck(chain), "T0212"), "a chain of private aliases is followed")
  val hidden = "package P\nrecord Secret {\n  n: Int\n}\nalias S = Secret\npub func f(): S {\n  Secret(n = 1)\n}\n"
  assertTrue(
    diagMessageFor(parseCheck(hidden), "T0212").contains("Secret"),
    "the private type behind the alias is named"
  )
  val inside = "package P\nrecord Secret {\n  n: Int\n}\nalias Ss = List[Secret]\npub record R {\n  s: Ss\n}\n"
  assertTrue(hasDiagCode(parseCheck(inside), "T0212"), "a private type inside the alias's target")
  val cycle = "package P\nalias A = B\nalias B = A\npub func f(x: in A): Int {\n  0\n}\n"
  assertFalse(hasDiagCode(parseCheck(cycle), "T0212"), "a cyclic alias ends (T0017)")
}

// docs/70 §4.1: imports are per file.  A package of two files assembled from
// their own parses, the way every build assembles one
// (`Lyric.PackageMerge.assemblePackageFiles`), and checked
// against PkgY/PkgZ/PkgW.  Each file's import scope decides what it may name;
// a name only a sibling's import makes visible is the error T0219 naming the
// sibling and the import to add, reported once and not as an unknown name.
func perFilePackages(): List[ImportedPackage] {
  val packages = importRulePackages()
  val pkgZ = parse("package PkgZ\npub record Pt {\n  x: Int\n}\npub func mk(): Pt { Pt(x = 1) }\n")
  packages.add(
    ImportedPackage(
      name = "PkgZ",
      items = pkgZ.file.items,
      imports = collectImportNames(pkgZ.file.imports),
      wholeImports = collectWholeImportNames(pkgZ.file.imports)
    )
  )
  // PkgW declares names PkgY and PkgZ also declare.
  val pkgW = parse("package PkgW\npub func fromY(): String { \"w\" }\npub record Pt {\n  w: String\n}\n")
  packages.add(
    ImportedPackage(
      name = "PkgW",
      items = pkgW.file.items,
      imports = collectImportNames(pkgW.file.imports),
      wholeImports = collectWholeImportNames(pkgW.file.imports)
    )
  )
  packages
}

func assembleTwo(a: in String, b: in String): SourceFile {
  val sources: List[String] = newList()
  sources.add(a)
  sources.add(b)
  val paths: List[String] = newList()
  paths.add("src/a.l")
  paths.add("src/b.l")
  val none: List[String] = newList()
  PM.assemblePackageFiles("App", sources, paths, none, none, "dotnet").file
}

// The diagnostics of checking the package `file`.
func checkPerFile(file: in SourceFile): List[Diagnostic] {
  checkWithImportedPackages(file, perFilePackages()).diagnostics
}

func countCodeIn(ds: in List[Diagnostic], code: in String): Int {
  var n = 0
  for d in ds {
    if d.code == code {
      n = n + 1
    }
  }
  n
}

func firstWithCode(ds: in List[Diagnostic], code: in String): Option[Diagnostic] {
  for d in ds {
    if d.code == code {
      return Some(value = d)
    }
  }
  None
}

func messageWithCode(ds: in List[Diagnostic], code: in String): String {
  match firstWithCode(ds, code) {
    case Some(d) -> d.message
    case None -> ""
  }
}

func fileOfCode(ds: in List[Diagnostic], code: in String): Int {
  match firstWithCode(ds, code) {
    case Some(d) -> d.span.startPos.fileId
    case None -> -1
  }
}

test "per-file imports: a bare name only a sibling file imports is T0219 naming that file and the import" {
  val file = assembleTwo(
    "package App\nimport PkgY\nfunc a(): Int { fromY() }\n",
    "package App\n\nfunc b(): Int { otherY() }\n"
  )
  val ds = checkPerFile(file)
  assertEqualInt(countCodeIn(ds, "T0219"), 1, "otherY relies on a.l's import: one T0219")
  assertEqualInt(ds.count, 1, "and nothing else: the use is not also an unknown name")
  val msg = messageWithCode(ds, "T0219")
  assertTrue(Str.contains(msg, "'otherY' is not imported by this file; only `import PkgY` in src/a.l"), msg)
  assertTrue(Str.contains(msg, "add `import PkgY` to this file"), msg)
  assertEqualInt(fileOfCode(ds, "T0219"), 1, "reported in b.l, where the name is used")
  match firstWithCode(ds, "T0219") {
    case Some(d) -> assertEqualInt(d.span.startPos.line, 3, "at the use, b.l's own line 3")
    case None -> ()
  }
}

test "per-file imports: a name the file imports itself is fine, and each name is reported once per file" {
  val own = assembleTwo(
    "package App\nimport PkgY\nfunc a(): Int { fromY() }\n",
    "package App\nimport PkgY\nfunc b(): Int { otherY() }\n"
  )
  assertEqualInt(checkPerFile(own).count, 0, "each file imports PkgY itself: no diagnostic")
  val twice = assembleTwo(
    "package App\nimport PkgY\nfunc a(): Int { fromY() }\n",
    "package App\nfunc b(): Int { otherY() }\nfunc c(): Int { otherY() + otherY() }\n"
  )
  assertEqualInt(countCodeIn(checkPerFile(twice), "T0219"), 1, "three uses of otherY in b.l: one T0219")
}

test "per-file imports: a type, a value and a qualified name relying on a sibling are T0219" {
  val file = assembleTwo(
    "package App\nimport PkgY\nimport PkgZ\nfunc a(): Int { fromY() + mk().x }\n",
    "package App\nfunc b(p: in Pt): Int { p.x + LIMIT + PkgZ.mk().x }\n"
  )
  val ds = checkPerFile(file)
  assertEqualInt(
    countCodeIn(ds, "T0219"),
    3,
    "the type Pt, the value LIMIT and the qualified PkgZ.mk: " + diagMessages(ds)
  )
  assertTrue(
    Str.contains(diagMessages(ds), "'Pt' is not imported by this file; only `import PkgZ` in src/a.l"),
    diagMessages(ds)
  )
  assertTrue(
    Str.contains(diagMessages(ds), "'LIMIT' is not imported by this file; only `import PkgY` in src/a.l"),
    diagMessages(ds)
  )
  assertTrue(
    Str.contains(diagMessages(ds), "'PkgZ.mk' is not imported by this file; only `import PkgZ` in src/a.l"),
    diagMessages(ds)
  )
}

test "per-file imports: a declaration's own types are judged by the file that declares it" {
  // Holder's field type Pt is a.l's to import; b.l reading `h.p.x` names no
  // imported name itself.
  val file = assembleTwo(
    "package App\nimport PkgZ\npub record Holder {\n  p: Pt\n}\n",
    "package App\nfunc b(h: in Holder): Int { h.p.x }\n"
  )
  assertEqualInt(checkPerFile(file).count, 0, "no diagnostic: " + diagMessages(checkPerFile(file)))
}

test "per-file imports: an alias rewrites only its own file's items" {
  // a.l's alias Y; b.l imports PkgY whole but has no alias, so `Y.otherY()`
  // there is the rewriter's T0219 naming a.l's `import PkgY as Y`.
  val file = assembleTwo(
    "package App\nimport PkgY as Y\nfunc a(): Int { Y.fromY() }\n",
    "package App\nimport PkgY\nfunc b(): Int { Y.otherY() }\n"
  )
  val ds = checkPerFile(file)
  assertEqualInt(countCodeIn(ds, "T0219"), 1, diagMessages(ds))
  assertTrue(
    Str.contains(messageWithCode(ds, "T0219"), "'Y' is not imported by this file; only `import PkgY as Y` in src/a.l"),
    diagMessages(ds)
  )
  assertEqualInt(fileOfCode(ds, "T0219"), 1, "reported in b.l")
  // Without any import of PkgY in b.l, the qualified reference is
  // the checker's T0219, naming the same import.
  val bare = assembleTwo(
    "package App\nimport PkgY as Y\nfunc a(): Int { Y.fromY() }\n",
    "package App\nfunc b(): Int { Y.otherY() }\n"
  )
  val ds2 = checkPerFile(bare)
  assertEqualInt(countCodeIn(ds2, "T0219"), 1, diagMessages(ds2))
  assertTrue(Str.contains(messageWithCode(ds2, "T0219"), "only `import PkgY as Y` in src/a.l"), diagMessages(ds2))
  // The same alias used where it is declared needs nothing.
  val own = assembleTwo(
    "package App\nimport PkgY as Y\nfunc a(): Int { Y.fromY() }\n",
    "package App\nimport PkgY as Y\nfunc b(): Int { Y.otherY() }\n"
  )
  assertEqualInt(checkPerFile(own).count, 0, diagMessages(checkPerFile(own)))
}

test "per-file imports: a bare import's implicit alias is the file's own" {
  // `import Lib.PkgY` would give `PkgY` as an implicit alias; two files each
  // with their own `import PkgY` resolve through their own entries.
  val file = assembleTwo(
    "package App\nimport PkgY\nfunc a(): Int { PkgY.fromY() }\n",
    "package App\nimport PkgZ\nfunc b(): Int { PkgZ.mk().x }\n"
  )
  assertEqualInt(checkPerFile(file).count, 0, diagMessages(checkPerFile(file)))
}

test "per-file imports: selective imports are per file" {
  val file = assembleTwo(
    "package App\nimport PkgY.{fromY}\nfunc a(): Int { fromY() }\n",
    "package App\nimport PkgY.{otherY}\nfunc b(): Int { otherY() }\nfunc c(): Int { fromY() }\n"
  )
  val ds = checkPerFile(file)
  assertEqualInt(countCodeIn(ds, "T0219"), 1, "fromY in b.l is a.l's selective import: " + diagMessages(ds))
  assertTrue(
    Str.contains(
      messageWithCode(ds, "T0219"),
      "'fromY' is not imported by this file; only `import PkgY.{fromY}` in src/a.l"
    ),
    diagMessages(ds)
  )
  // A listed name the package does not declare is T0210 at its own file.
  val bad = assembleTwo(
    "package App\nimport PkgY.{fromY}\nfunc a(): Int { fromY() }\n",
    "package App\nimport PkgY.{nope}\nfunc b(): Int { 1 }\n"
  )
  val ds2 = checkPerFile(bad)
  assertEqualInt(countCodeIn(ds2, "T0210"), 1, diagMessages(ds2))
  assertEqualInt(fileOfCode(ds2, "T0210"), 1, "T0210 at b.l's own import")
}

test "per-file imports: a rename is its own file's, and may reuse a name a sibling imports" {
  val own = assembleTwo(
    "package App\nimport PkgY.{fromY as fy}\nfunc a(): Int { fy() }\n",
    "package App\nimport PkgY.{fromY as fy}\nfunc b(): Int { fy() }\n"
  )
  assertEqualInt(checkPerFile(own).count, 0, diagMessages(checkPerFile(own)))
  val sibling = assembleTwo(
    "package App\nimport PkgY.{fromY as fy}\nfunc a(): Int { fy() }\n",
    "package App\nfunc b(): Int { fy() }\n"
  )
  val ds = checkPerFile(sibling)
  assertEqualInt(countCodeIn(ds, "T0219"), 1, diagMessages(ds))
  assertTrue(
    Str.contains(messageWithCode(ds, "T0219"), "only `import PkgY.{fromY as fy}` in src/a.l"),
    diagMessages(ds)
  )
  // a.l's `otherY` is PkgY.fromY and b.l's `fromY` is PkgY's own: each file's
  // name means what that file imports (#8690).
  val reused = assembleTwo(
    "package App\nimport PkgY.{fromY as otherY}\nfunc a(): Int { otherY() }\n",
    "package App\nimport PkgY\nfunc b(): Int { fromY() }\n"
  )
  assertEqualInt(checkPerFile(reused).count, 0, diagMessages(checkPerFile(reused)))
  // A rename colliding with a name of the file's own imports is still T0148.
  val ownClash = assembleTwo(
    "package App\nimport PkgY\nimport PkgY.{fromY as otherY}\nfunc a(): Int { otherY() }\n",
    "package App\nfunc b(): Int { 1 }\n"
  )
  assertEqualInt(countCodeIn(checkPerFile(ownClash), "T0148"), 1, diagMessages(checkPerFile(ownClash)))
}

test "per-file imports: a name two files import from different packages means each file's own" {
  // a.l imports fromY from PkgY (an Int), b.l from PkgW (a String): each call
  // resolves through its own file's import (#8690).
  val file = assembleTwo(
    "package App\nimport PkgY\nfunc a(): Int { fromY() }\n",
    "package App\nimport PkgW\nfunc b(): String { fromY() }\n"
  )
  val ds = checkPerFile(file)
  assertEqualInt(ds.count, 0, diagMessages(ds))
  // A file importing neither uses a sibling's: T0219 naming that import.
  val none = assembleTwo(
    "package App\nimport PkgW\nfunc a(): String { fromY() }\n",
    "package App\nfunc b(): String { fromY() }\n"
  )
  val ds2 = checkPerFile(none)
  assertEqualInt(countCodeIn(ds2, "T0219"), 1, diagMessages(ds2))
  assertTrue(Str.contains(messageWithCode(ds2, "T0219"), "only `import PkgW` in src/a.l"), diagMessages(ds2))
}

test "per-file imports: a synthesised item is checked against the union" {
  // a.l imports nothing, b.l imports PkgY; a synthesised item (no source
  // position) whose body was parsed at file 0's positions uses otherY.
  val file = assembleTwo("package App\nfunc a(): Int { 1 }\n", "package App\nimport PkgY\nfunc b(): Int { fromY() }\n")
  val synth = parse("package App\nfunc syn(): Int { otherY() }\n").file.items[0]
  val items: List[Item] = newList()
  for it in file.items {
    items.add(it)
  }
  items.add(
    Item(
      docComments = synth.docComments,
      annotations = synth.annotations,
      visibility = synth.visibility,
      kind = synth.kind,
      span = syntheticSpan()
    )
  )
  val withSynth = SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = file.imports,
    items = items,
    span = file.span
  )
  assertEqualInt(checkPerFile(withSynth).count, 0, diagMessages(checkPerFile(withSynth)))
}

// docs/70 §4.3, phase 2c step 1: D141's transitive reach is narrowed to
// re-exports (`pub use`, D311).  PkgFacade imports PkgHost; a
// variant re-exports it.
func reachPackage(src: in String): ImportedPackage {
  val pr = parse(src)
  ImportedPackage(
    name = modulePathJoin(pr.file.packageDecl.path.segments),
    items = pr.file.items,
    imports = collectImportNames(pr.file.imports),
    wholeImports = collectWholeImportNames(pr.file.imports),
    reexports = collectReexportNames(pr.file.imports)
  )
}

func reachPackages(reexport: in Bool): List[ImportedPackage] {
  val packages: List[ImportedPackage] = newList()
  packages.add(reachPackage("package PkgHost\npub record Item {\n  n: Int\n}\npub func hostMake(): Int { 3 }\n"))
  val head = if reexport { "pub use PkgHost" } else { "import PkgHost" }
  packages.add(reachPackage("package PkgFacade\n" + head + "\npub func facade(): Int { hostMake() }\n"))
  packages
}

test "re-exports: a bare name through a whole import that does not re-export it is not visible" {
  val src = "package App\nimport PkgFacade\nfunc f(): Int { hostMake() + facade() }\n"
  val cr = checkWithImportedPackages(parse(src).file, reachPackages(false))
  assertEqualInt(countDiagCode(cr, "T0020"), 1, "hostMake is PkgFacade's import, not its re-export")
  assertTrue(diagMessageFor(cr, "T0020").contains("declared in PkgHost"), diagMessageFor(cr, "T0020"))
  val typed = "package App\nimport PkgFacade\nfunc g(i: in Item): Int { i.n }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(typed).file, reachPackages(false)), "T0010"),
    1,
    "a type name too"
  )
}

test "re-exports: a re-export, a direct import or a selective import makes the name visible" {
  val src = "package App\nimport PkgFacade\nfunc f(i: in Item): Int { hostMake() + i.n }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(src).file, reachPackages(true))),
    0,
    "PkgFacade re-exports PkgHost"
  )
  val direct = "package App\nimport PkgFacade\nimport PkgHost\nfunc f(): Int { hostMake() }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(direct).file, reachPackages(false))),
    0,
    "the file imports PkgHost itself"
  )
  val selected = "package App\nimport PkgFacade\nimport PkgHost.{hostMake}\nfunc f(): Int { hostMake() }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(selected).file, reachPackages(false))),
    0,
    "the file imports hostMake by name"
  )
}

test "re-exports: a chain of re-exports reaches; an import on the chain does not" {
  val packages: List[ImportedPackage] = newList()
  packages.add(reachPackage("package PkgHost\npub func hostMake(): Int { 3 }\n"))
  packages.add(reachPackage("package PkgFacade\npub use PkgHost\npub func facade(): Int { 1 }\n"))
  packages.add(reachPackage("package PkgMid\nimport PkgFacade\npub func mid(): Int { 2 }\n"))
  packages.add(reachPackage("package PkgTop\npub use PkgFacade\npub func top(): Int { 4 }\n"))
  val throughImport = "package App\nimport PkgMid\nfunc f(): Int { hostMake() + mid() }\n"
  assertEqualInt(
    countDiagCode(checkWithImportedPackages(parse(throughImport).file, packages), "T0020"),
    1,
    "PkgMid only imports PkgFacade"
  )
  val throughReexports = "package App\nimport PkgTop\nfunc f(): Int { hostMake() + facade() + top() }\n"
  assertEqualInt(
    diagCount(checkWithImportedPackages(parse(throughReexports).file, packages)),
    0,
    "PkgTop re-exports PkgFacade, which re-exports PkgHost"
  )
}

test "re-exports: a cycle of re-exports terminates and reaches both packages" {
  val packages: List[ImportedPackage] = newList()
  packages.add(reachPackage("package PkgCa\npub use PkgCb\npub func ca(): Int { 1 }\n"))
  packages.add(reachPackage("package PkgCb\npub use PkgCa\npub func cb(): Int { 2 }\n"))
  val src = "package App\nimport PkgCa\nfunc f(): Int { ca() + cb() }\n"
  assertEqualInt(diagCount(checkWithImportedPackages(parse(src).file, packages)), 0, "both names are visible")
}

test "re-exports: a qualified type through an alias of a re-exporting package resolves" {
  // `Fac.Widget` expands to `PkgFacade.Widget`, which names PkgHost's Widget,
  // which PkgFacade re-exports; the aliased import shows no name bare.
  val packages: List[ImportedPackage] = newList()
  packages.add(
    reachPackage("package PkgHost\npub record Widget { n: Int }\npub func hostMake(): Widget { Widget(n = 3) }\n")
  )
  packages.add(reachPackage("package PkgFacade\npub use PkgHost\npub func facade(): Int { 1 }\n"))
  val src = "package App\nimport PkgFacade as Fac\nfunc f(w: in Fac.Widget): Int { w.n }\nfunc g(): Int { f(Fac.hostMake()) }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(errorCount(cr), 0, diagMessageFor(cr, "T0014"))
}

test "re-exports: a qualified type through a package that only imports it is not found" {
  val packages: List[ImportedPackage] = newList()
  packages.add(reachPackage("package PkgHost\npub record Widget { n: Int }\n"))
  packages.add(reachPackage("package PkgFacade\nimport PkgHost\npub func facade(): Int { 1 }\n"))
  val src = "package App\nimport PkgFacade as Fac\nfunc f(w: in Fac.Widget): Int { 1 }\n"
  assertTrue(
    errorCount(checkWithImportedPackages(parse(src).file, packages)) > 0,
    "PkgFacade does not re-export PkgHost"
  )
}

test "re-exports: a selective import of a name its package re-exports makes it visible" {
  // PkgFacade re-exports PkgHost, so `import PkgFacade.{hostMake}` lists the
  // `hostMake` PkgHost declares.
  val packages: List[ImportedPackage] = newList()
  packages.add(reachPackage("package PkgHost\npub func hostMake(): Int { 3 }\n"))
  packages.add(reachPackage("package PkgFacade\npub use PkgHost\npub func facade(): Int { 1 }\n"))
  val src = "package App\nimport PkgFacade.{hostMake}\nfunc f(): Int { hostMake() }\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertEqualInt(diagCount(cr), 0, diagMessageFor(cr, "T0020"))
}

test "re-exports: a case of a union the file imports by name is visible" {
  val packages: List[ImportedPackage] = newList()
  packages.add(reachPackage("package PkgHost\npub union Suffix {\n  case I32\n  case I64\n}\n"))
  packages.add(reachPackage("package PkgFacade\nimport PkgHost\npub func facade(): Int { 1 }\n"))
  val src = "package App\nimport PkgFacade\nimport PkgHost.{Suffix}\nfunc f(): Suffix { I32 }\nfunc g(s: in Suffix): Int {\n  match s {\n    case I64 -> 1\n    case _ -> 0\n  }\n}\n"
  assertEqualInt(errorCount(checkWithImportedPackages(parse(src).file, packages)), 0, "it resolves")
}

test "re-exports: a qualified call through a package resolves only to what it re-exports" {
  val src = "package App\nimport PkgFacade\nfunc f(): Int { PkgFacade.hostMake() }\n"
  assertTrue(
    errorCount(checkWithImportedPackages(parse(src).file, reachPackages(false))) > 0,
    "PkgFacade only imports PkgHost"
  )
  val re = checkWithImportedPackages(parse(src).file, reachPackages(true))
  assertEqualInt(diagCount(re), 0, "re-exported: " + diagMessageFor(re, "T0020"))
}

test "re-exports: a qualified type of a package the file does not import is T0020" {
  val src = "package App\nimport PkgFacade\nfunc g(i: in PkgHost.Item): Int { i.n }\n"
  assertTrue(
    errorCount(checkWithImportedPackages(parse(src).file, reachPackages(true))) > 0,
    "PkgHost is reached only through PkgFacade; naming it needs its own import"
  )
}

func diagMessages(ds: in List[Diagnostic]): String {
  var acc = ""
  for d in ds {
    acc = acc + d.code + " " + d.message + "\n"
  }
  acc
}

// ── T0113 for a `String` method, per target (#7204, D299) ─────────────────────
func checkForSurface(src: in String, surface: in StringMethodSurface): CheckResult {
  val pr = parse(src)
  val noPkgs: List[ImportedPackage] = newList()
  checkWithImportedPackagesForTarget(pr.file, noPkgs, false, surface)
}

func jdkStringNames(): List[String] {
  val names: List[String] = newList()
  names.add("getBytes")
  names.add("chars")
  names.add("codePointAt")
  names
}

test "an unknown String method is T0113 on the closed dotnet surface (#7204)" {
  val src = "package P\nfunc f(s: in String): String = s.toLowerInvariant()\n"
  assertTrue(hasDiagCode(checkForSurface(src, SMSClosed), "T0113"), "closed surface rejects an unknown name")
}

test "a name the JDK has is valid on the open JVM surface and a typo is T0113 (#7204)" {
  val ok = "package P\nfunc f(s: in String): Int = s.getBytes().length\n"
  assertFalse(
    hasDiagCode(checkForSurface(ok, SMSOpen(hostMethods = jdkStringNames())), "T0113"),
    "getBytes is a java.lang.String method"
  )
  val typo = "package P\nfunc f(s: in String): String = s.toLowerInvariant()\n"
  assertTrue(
    hasDiagCode(checkForSurface(typo, SMSOpen(hostMethods = jdkStringNames())), "T0113"),
    "a typo is not a JDK method"
  )
}

test "the String intrinsics, universal methods and length stay valid on every surface (#7204)" {
  val src = "package P\nfunc f(s: in String): Int {\n  val a = s.trim().toLower().toUpper().substring(1)\n  val b = s.replace(\"a\", \"b\").contains(\"x\")\n  val c = s.startsWith(\"a\") and s.endsWith(\"z\") and s.isEmpty\n  val d = s.indexOf(\"a\") + s.lastIndexOf(\"a\") + s.codeUnitAt(0)\n  val e = s.split(\",\").length\n  val g = s.toString().normalize().isNormalized()\n  s.length + a.length + e\n}\n"
  assertFalse(hasDiagCode(checkForSurface(src, SMSClosed), "T0113"), "closed surface keeps the intrinsics")
  assertFalse(
    hasDiagCode(checkForSurface(src, SMSOpen(hostMethods = jdkStringNames())), "T0113"),
    "open surface keeps the intrinsics"
  )
}

test "a visible function called by method syntax stays valid on the closed surface (#7204)" {
  val src = "package P\nfunc shout(s: in String): String = s + \"!\"\nfunc f(s: in String): String = s.shout()\n"
  assertFalse(hasDiagCode(checkForSurface(src, SMSClosed), "T0113"), "a visible function binds by method syntax")
}

test "an unchecked surface reports no String method (#7204)" {
  val src = "package P\nfunc f(s: in String): String = s.toLowerInvariant()\n"
  assertFalse(hasDiagCode(checkForSurface(src, SMSUnchecked), "T0113"), "no target, no report")
  assertFalse(hasDiagCode(parseCheck(src), "T0113"), "the target-less entry points keep the old leniency")
}

func depPackage(src: in String): ImportedPackage {
  val p = parse(src)
  ImportedPackage(
    name = modulePathJoin(p.file.packageDecl.path.segments),
    items = p.file.items,
    imports = collectImportNames(p.file.imports),
    wholeImports = collectWholeImportNames(p.file.imports),
    importDecls = p.file.imports
  )
}

// docs/70 phase 2c (D322): a dependency's signatures resolve in the scope its
// own imports make, so a name written through its import alias binds to the
// package the alias names.
test "a dependency's aliased import qualifies its signature types (D322)" {
  val packages: List[ImportedPackage] = newList()
  packages.add(depPackage("package Host\npub record Row { v: Int }\n"))
  packages.add(depPackage("package Dep\nimport Host as H\npub func f(r: in H.Row): Int = r.v\n"))
  val src = "package App\nimport Host\nimport Dep\nfunc g(r: in Row): Int = f(r)\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertFalse(hasDiagCode(cr, "T0211"), "the dependency surface resolves through its alias")
  assertFalse(hasDiagCode(cr, "T0014"), "no unknown qualified type")
}

// A name a dependency uses bare must come from its own imports: a package it
// does not import cannot supply it, even when that package is loaded.
test "a dependency's bare name needs its own import (D322)" {
  val packages: List[ImportedPackage] = newList()
  packages.add(depPackage("package Host\npub record Row { v: Int }\n"))
  packages.add(depPackage("package Dep\npub func f(r: in Row): Int = r.v\n"))
  val src = "package App\nimport Host\nimport Dep\nfunc g(r: in Row): Int = f(r)\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertTrue(hasDiagCode(cr, "T0211"), "Dep never imports Host, so its signature does not resolve")
}

func depPackageByName(
  src: in String, imports: in List[String], whole: in List[String], selected: in List[String]
): ImportedPackage {
  val p = parse(src)
  ImportedPackage(
    name = modulePathJoin(p.file.packageDecl.path.segments),
    items = p.file.items,
    imports = imports,
    wholeImports = whole,
    selectedImports = selected
  )
}

// A restored dependency is known by the names its contract records: the
// packages it imports, those whole, and `<package>::<name>` for each selective
// import.  A package imported selectively makes only the listed names bare, so
// a same-named union case of that package does not collide (D322).  Listing a
// union brings its cases, so the test lists a record.
test "a name-only dependency reads its selective imports as selective (D322)" {
  val packages: List[ImportedPackage] = newList()
  packages.add(depPackage("package Host\npub record Row { v: Int }\n"))
  packages.add(depPackage("package Other\npub record View { w: Int }\npub union Kind {\n  case Row\n  case Col\n}\n"))
  val imports: List[String] = newList()
  imports.add("Host")
  imports.add("Other")
  val whole: List[String] = newList()
  whole.add("Host")
  val selected: List[String] = newList()
  selected.add("Other::View")
  packages.add(depPackageByName("package Dep\npub func f(r: in Row): Int = 1\n", imports, whole, selected))
  val src = "package App\nimport Host\nimport Dep\nfunc g(r: in Row): Int = f(r)\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertFalse(hasDiagCode(cr, "T0211"), "Other.Row is not bare in Dep: only View was imported")
  assertFalse(hasDiagCode(cr, "T0123"), "no ambiguity")
}

test "a name-only dependency reads a whole import as whole (D322)" {
  val packages: List[ImportedPackage] = newList()
  packages.add(depPackage("package Host\npub union Oops {\n  case Bad\n}\n"))
  val names: List[String] = newList()
  names.add("Host")
  packages.add(depPackageByName("package Dep\npub func f(e: in Oops): Int = 1\n", names, names, newList()))
  val src = "package App\nimport Host\nimport Dep\nfunc g(e: in Oops): Int = f(e)\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertFalse(hasDiagCode(cr, "T0211"), "a whole import brings Oops")
}

// A restored dependency names a type of another package fully qualified and
// carries no import for it, so its signatures cannot resolve the owner in a
// scope; the owner-matched lookup serves them (D333, aot-smoke).
test "a dependency's fully qualified type with no import of its owner resolves (D333)" {
  val lib = parse("package Lib\npub record Cert {\n  name: String\n}\n")
  val mid = parse("package Mid\npub func use(c: in Lib.Cert): Unit {}\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  packages.add(
    ImportedPackage(
      name = "Mid",
      items = mid.file.items,
      imports = collectImportNames(mid.file.imports),
      wholeImports = collectWholeImportNames(mid.file.imports)
    )
  )
  val cr = checkWithImportedPackages(parse("package App\nimport Mid\nfunc g(): Unit {}\n").file, packages)
  assertEqualInt(countDiagCode(cr, "T0211"), 0, "Mid's signature resolves Lib.Cert")
  assertEqualInt(countDiagCode(cr, "T0014"), 0, "no unknown qualified type")
}

// ─── Polymorphic builtins have real generic signatures (docs/70 §5.3) ──────
// `println[T](x: T)`, `toString[T](x: T)` and `formatN[A1..AN]` are typed with
// type parameters bound to the call's arguments, not with `TyError` holes.
test "println and toString accept an argument of any type" {
  val src = "package P\nrecord R {\n  a: Int\n}\nfunc f(r: in R, t: in (Int, Bool)): String {\n  println(1)\n  println(\"s\")\n  println(r)\n  print(t)\n  toString(r.a) + toString(true)\n}\n"
  assertEqual(diagCodesOf(parseCheck(src)), "", "no diagnostics")
}

test "toString is a String and println is a Unit" {
  assertTrue(
    diagCodesOf(parseCheck("package P\nfunc f(): Int {\n  toString(1)\n}\n")) != "",
    "toString(1) is not an Int"
  )
  assertTrue(
    diagCodesOf(parseCheck("package P\nfunc f(): String {\n  println(1)\n}\n")) != "",
    "println(1) is not a String"
  )
}

test "a builtin's arity is still checked" {
  assertTrue(
    hasDiagCode(parseCheck("package P\nfunc f(): Unit {\n  println(1, 2)\n}\n"), "T0042"),
    "println takes one argument"
  )
  assertTrue(
    hasDiagCode(parseCheck("package P\nfunc f(): String {\n  toString()\n}\n"), "T0042"),
    "toString takes one argument"
  )
  assertTrue(
    hasDiagCode(parseCheck("package P\nfunc f(): String {\n  format2(\"{0} {1}\", 1)\n}\n"), "T0042"),
    "format2 takes a template and two arguments"
  )
}

test "formatN takes a String template and N arguments of any type" {
  val ok = "package P\nfunc f(n: in Int, b: in Bool): String {\n  format1(\"{0}\", n) + format2(\"{0} {1}\", n, b) + format3(\"{0}{1}{2}\", n, b, \"s\") + format4(\"{0}{1}{2}{3}\", n, b, 1.5, 'c')\n}\n"
  assertEqual(diagCodesOf(parseCheck(ok)), "", "no diagnostics")
  assertTrue(
    hasDiagCode(parseCheck("package P\nfunc f(n: in Int): String {\n  format1(n, n)\n}\n"), "T0043"),
    "the template is a String"
  )
}

test "TyError carries the diagnostic that caused it (docs/70 5.1)" {
  assertTrue(isSilentTyError(tyErrorSilent()), "tyErrorSilent records no diagnostic")
  val diags: List[Diagnostic] = newList()
  diags.add(
    errorDiagnostic(
      "T0001",
      "boom",
      makeSpan(Position(offset = 0, line = 1, column = 1), Position(offset = 1, line = 1, column = 2))
    )
  )
  val t = tyErrorFor(diags)
  assertTrue(not isSilentTyError(t), "tyErrorFor names the diagnostic just added")
  assertTrue(
    (match t { case TyError(d) -> d.index; case _ -> -1 }) == 1,
    "the id is the 1-based position of the diagnostic"
  )
  assertTrue(typeEquiv(t, TyPrim(pt = PtInt)), "TyError still suppresses cascades")
  assertTrue(typeEquiv(tyErrorSilent(), t), "both kinds of TyError are equivalent")
  assertTrue(not isSilentTyError(TyPrim(pt = PtInt)), "a non-error type is not a silent error")
}

// A checked program with one silent site recorded by hand: since the typing
// rules of D338 to D359 no ordinary source leaves a silent site, so the gate's
// own reporting is tested on a recorded one.
func silentHostCallSource(): String {
  "package P\nfunc f(a: in Int): Unit {\n  val d = a\n}\n"
}

func checkWithRecordedSilentSite(): CheckResult {
  val cr = parseCheck(silentHostCallSource())
  val sp = makeSpan(Position(offset = 40, line = 3, column = 11), Position(offset = 41, line = 3, column = 12))
  cr.symbols.silentTyErrorSites.add("40|EMember", SilentTyErrorSite(kind = "EMember", span = sp))
  cr
}

func silentSiteKinds(cr: in CheckResult): String {
  var acc = ""
  for k in mapKeys(cr.symbols.silentTyErrorSites) {
    match mapGet(cr.symbols.silentTyErrorSites, k) {
      case Some(site) -> {
        acc = acc + site.kind + ";"
      }
      case None -> ()
    }
  }
  acc
}

test "a fully typed program has no silent TyError site (D341)" {
  val cr = parseCheck("package P\nfunc f(a: in Int): Int {\n  val b = a + 1\n  g(b)\n}\nfunc g(x: in Int): Int { x }\n")
  assertEqual(silentSiteKinds(cr), "", "no silent site")
  val diags: List[Diagnostic] = newList()
  reportSilentTyErrors(cr.symbols, diags)
  assertEqual(diags.count.toString(), "0", "no I0001")
}

test "a distinct type's constructor call is typed, and its argument is checked (D357)" {
  val src = "package P\n@derive(Equals)\ntype Score = Int\ntype Name = String\nfunc f(): Bool {\n  val a = Score(42)\n  val b = Name(\"x\")\n  a == Score(1) and b == b\n}\n"
  val cr = parseCheck(src)
  assertEqual(silentSiteKinds(cr), "", "no silent site")
  assertEqual(diagCodesOf(cr), "", "no diagnostic")
  val bad = parseCheck("package P\ntype Name = String\nfunc f(): Name { Name(3) }\n")
  assertTrue(Str.contains(diagCodesOf(bad), "T0043"), "an argument of the wrong type is T0043: " + diagCodesOf(bad))
  val arity = parseCheck("package P\ntype Name = String\nfunc f(): Name { Name(\"a\", \"b\") }\n")
  assertTrue(Str.contains(diagCodesOf(arity), "T0042"), "two arguments are T0042: " + diagCodesOf(arity))
}

test "a read of an open generic value is not a silent site, it is the named open hole (D359)" {
  val pre = "package P\nrecord Cell[T] { var items: List[T] }\nfunc mk[T](): Cell[T] { Cell(items = []) }\n"
  val plain = parseCheck(pre + "func f(): Int {\n  val c = mk()\n  c.items[0]\n}\n")
  assertEqual(silentSiteKinds(plain), "", "a read of an open cell is named: " + silentSiteKinds(plain))
  val viaTuple = parseCheck(pre + "func f(): Int {\n  val t = (mk(), 3)\n  val (c, n) = t\n  c.items[0] + n\n}\n")
  assertEqual(silentSiteKinds(viaTuple), "", "a cell destructured from a tuple is named: " + silentSiteKinds(viaTuple))
  assertTrue(isNamedUncheckedTyError(tyErrorOpen()), "tyErrorOpen is a named unchecked kind")
  assertTrue(not isSilentTyError(tyErrorOpen()), "tyErrorOpen is not silent")
}

test "a protected type's field read in an ensures clause is typed (D359)" {
  val src = "package P\nprotected type Bucket {\n  var tokens: Long\n  let capacity: Long\n  entry take(n: in Long): Unit { tokens = tokens - n }\n}\nfunc make(c: in Long): Bucket\n  ensures: result.tokens == c\n{\n  Bucket(tokens = c, capacity = c)\n}\n"
  val cr = parseCheck(src)
  assertEqual(silentSiteKinds(cr), "", "no silent site: " + silentSiteKinds(cr))
  assertEqual(diagCodesOf(cr), "", "no diagnostic")
  val bad = parseCheck(
    "package P\nprotected type Bucket {\n  var tokens: Long\n  entry take(n: in Long): Unit { tokens = tokens - n }\n}\nfunc peek(b: in Bucket): Long { b.tokens }\n"
  )
  assertTrue(Str.contains(diagCodesOf(bad), "T0221"), "a read outside the type is still T0221: " + diagCodesOf(bad))
  val wrong = parseCheck(
    "package P\nprotected type Bucket {\n  var tokens: Long\n  entry take(n: in Long): Unit { tokens = tokens - n }\n}\nfunc make(c: in Long): Bucket\n  ensures: result.tokens == \"x\"\n{\n  Bucket(tokens = c)\n}\n"
  )
  assertTrue(diagCodesOf(wrong) != "", "the field has its declared type: " + diagCodesOf(wrong))
}

test "a generic distinct type's constructor call takes its arguments from the value (D359)" {
  val src = "package P\ntype Wrapped[T] = slice[T]\nfunc wrap(xs: in slice[Int]): Wrapped[Int] {\n  Wrapped(xs)\n}\n"
  val cr = parseCheck(src)
  assertEqual(silentSiteKinds(cr), "", "no silent site: " + silentSiteKinds(cr))
  assertEqual(diagCodesOf(cr), "", "Wrapped(xs) is a Wrapped[Int]: " + diagCodesOf(cr))
  val bad = parseCheck(
    "package P\ntype Wrapped[T] = slice[T]\nfunc wrap(xs: in slice[Int]): Wrapped[String] {\n  Wrapped(xs)\n}\n"
  )
  assertTrue(diagCodesOf(bad) != "", "a Wrapped[Int] is not a Wrapped[String]")
}

test "an unsolved generic distinct constructor is T0224 unless its context fixes it (D359)" {
  val pre = "package P\ntype Tagged[T] = Int\n"
  val bare = parseCheck(pre + "func f(): Int {\n  val x = Tagged(3)\n  0\n}\n")
  assertTrue(Str.contains(diagCodesOf(bare), "T0224"), "nothing fixes T: " + diagCodesOf(bare))
  val fixed = parseCheck(pre + "func f(): Tagged[Int] {\n  val x: Tagged[Int] = Tagged(3)\n  x\n}\n")
  assertEqual(diagCodesOf(fixed), "", "an annotation fixes T: " + diagCodesOf(fixed))
}

test "unsigned conversions of an unchecked host value keep its kind (D359)" {
  val pre = "package P\nextern type Arr = \"System.IO.MemoryStream\"\n"
  val u = parseCheck(pre + "func f(a: in Arr): UInt {\n  val b = a.ToArray()\n  b[0].toUInt()\n}\n")
  assertEqual(silentSiteKinds(u), "", "toUInt: " + silentSiteKinds(u))
  val ul = parseCheck(pre + "func f(a: in Arr): ULong {\n  val b = a.ToArray()\n  b[0].toULong()\n}\n")
  assertEqual(silentSiteKinds(ul), "", "toULong: " + silentSiteKinds(ul))
}

test "a protected field's type is read in the declaring package's scope (D359)" {
  val src = "package P\nprotected type Bucket {\n  var tokens: Long\n  entry take(n: in Long): Unit { tokens = tokens - n }\n}\nfunc make(c: in Long): Bucket\n  ensures: result.tokens == c\n{\n  Bucket(tokens = c)\n}\n"
  assertEqual(diagCodesOf(parseCheck(src)), "", "the own-package read is typed")
}

test "a call of a protected function-valued field from outside is T0221 (D359)" {
  val decl = "package P\nprotected type Holder {\n  var cb: (Int) -> Int = { x -> x }\n  entry run(v: in Int): Int { cb(v) }\n}\n"
  val outside = parseCheck(decl + "func call(h: in Holder): Int {\n  h.cb(1)\n}\n")
  assertTrue(Str.contains(diagCodesOf(outside), "T0221"), "an outside call is refused: " + diagCodesOf(outside))
  val inside = parseCheck(decl)
  assertTrue(
    not Str.contains(diagCodesOf(inside), "T0221"),
    "the type's own member may call it: " + diagCodesOf(inside)
  )
}

test "a member read off a primitive or a slice that names none is T0113 (D359)" {
  val prim = parseCheck("package P\nfunc peek(n: in Int): Int {\n  n.bogus\n}\n")
  assertTrue(Str.contains(diagCodesOf(prim), "T0113"), "n.bogus on an Int: " + diagCodesOf(prim))
  val sl = parseCheck("package P\nfunc first(xs: in slice[Int]): Int {\n  xs.bogus\n}\n")
  assertTrue(Str.contains(diagCodesOf(sl), "T0113"), "xs.bogus on a slice: " + diagCodesOf(sl))
  val str = parseCheck("package P\nfunc f(s: in String): Int {\n  s.bogus\n}\n")
  assertTrue(Str.contains(diagCodesOf(str), "T0113"), "s.bogus on a String: " + diagCodesOf(str))
  val len = parseCheck("package P\nfunc size(xs: in slice[Int]): Int {\n  xs.length\n}\n")
  assertEqual(diagCodesOf(len), "", "length is a slice member: " + diagCodesOf(len))
}

test "a missing member of a package-qualified name is T0020, not accepted (D359)" {
  val cr = parseCheck("package P\nfunc f(): Int {\n  P.missing\n}\n")
  assertTrue(Str.contains(diagCodesOf(cr), "T0020"), "P.missing is an unknown name: " + diagCodesOf(cr))
  val other = parseCheck("package P\nconfig Cfg {\n  n: Int = 2\n}\nfunc f(): Int {\n  Other.Cfg.n\n}\n")
  assertTrue(diagCodesOf(other) != "", "another package's config block is not reachable: " + diagCodesOf(other))
}

test "a bare local receiver keeps method dispatch, and a coincidental type name does not hide an unresolved read (D359)" {
  val local = parseCheck(
    "package P\nrecord Box { n: Int }\nfunc f(x: in Int): Int { x }\nfunc g(P: in Box): Int {\n  P.f(1)\n}\n"
  )
  assertTrue(diagCodesOf(local) != "", "P.f(1) on a local Box is not the package's f: " + diagCodesOf(local))
  val coincidence = parseCheck("package P\nrecord Box { n: Int }\nfunc f(): Int {\n  Missing.Box.nope\n}\n")
  assertTrue(diagCodesOf(coincidence) != "", "Missing.Box.nope names nothing: " + diagCodesOf(coincidence))
}

test "a call through a nested package path a local shadows is checked as the package's call (D359)" {
  val pre = "package P.Sub\nrecord Box { n: Int }\nfunc target(x: in Int): Int { x }\n"
  val good = parseCheck(pre + "func g(P: in Int): Int {\n  P.Sub.target(1)\n}\n")
  assertEqual(diagCodesOf(good), "", "the call is the package's target: " + diagCodesOf(good))
  val wrongArg = parseCheck(pre + "func g(P: in Int): Int {\n  P.Sub.target(\"wrong\")\n}\n")
  assertTrue(diagCodesOf(wrongArg) != "", "an argument of the wrong type is checked: " + diagCodesOf(wrongArg))
  val refLocal = parseCheck(pre + "func g(P: in Box): Int {\n  P.Sub.target(1)\n}\n")
  assertTrue(
    Str.contains(diagCodesOf(refLocal), "T0113"),
    "a record-typed local keeps its value chain: " + diagCodesOf(refLocal)
  )
  val wrongResult = parseCheck(pre + "func g(P: in Int): String {\n  P.Sub.target(1)\n}\n")
  assertTrue(diagCodesOf(wrongResult) != "", "a result of the wrong type is checked: " + diagCodesOf(wrongResult))
}

test "a generic protected field keeps its rigid type parameter, and an unimported package stays unreachable (D359)" {
  val cell = "package P\nprotected type Cell[T] {\n  var value: T\n  entry same(other: in Cell[T]): Int {\n    val n: Int = other.value\n    n\n  }\n}\n"
  assertTrue(
    Str.contains(diagCodesOf(parseCheck(cell)), "T0060"),
    "other.value is a T, not an Int: " + diagCodesOf(parseCheck(cell))
  )
  val unimported = parseCheck("package P\nfunc f(Lib: in Int): Int {\n  Lib.Rest.ping()\n}\n")
  assertTrue(diagCodesOf(unimported) != "", "Lib.Rest is not imported: " + diagCodesOf(unimported))
}

test "another package's config block is package-private even when its package is imported (D359)" {
  val lib = parse("package Lib.Worker\nconfig Cfg {\n  n: Int = 2\n}\npub func n(): Int { Cfg.n }\n")
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Worker",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  val cr = checkWithImportedPackages(
    parse("package App\nimport Lib.Worker\nfunc f(): Int {\n  Lib.Worker.Cfg.n\n}\n").file,
    packages
  )
  assertTrue(
    Str.contains(diagCodesOf(cr), "package-private"),
    "the read is refused as package-private: " + diagCodesOf(cr)
  )
  val viaFunc = checkWithImportedPackages(
    parse("package App\nimport Lib.Worker\nfunc f(): Int {\n  Lib.Worker.n()\n}\n").file,
    packages
  )
  assertEqual(diagCodesOf(viaFunc), "", "the pub func is the way in: " + diagCodesOf(viaFunc))
}

test "a config field read through its package is typed (D359)" {
  val cr = parseCheck("package P\nconfig Cfg {\n  n: Int = 2\n}\nfunc f(): Int {\n  P.Cfg.n\n}\n")
  assertEqual(silentSiteKinds(cr), "", "no silent site: " + silentSiteKinds(cr))
  assertEqual(diagCodesOf(cr), "", "P.Cfg.n is an Int: " + diagCodesOf(cr))
  val bad = parseCheck("package P\nconfig Cfg {\n  n: Int = 2\n}\nfunc f(): String {\n  P.Cfg.n\n}\n")
  assertTrue(diagCodesOf(bad) != "", "the field has its declared type")
}

test "a conversion of an unchecked host value is unchecked, not silent (D359)" {
  val cr = parseCheck(
    "package P\nextern type Arr = \"System.IO.MemoryStream\"\nfunc f(a: in Arr): Int {\n  val b = a.ToArray()\n  b[0].toInt()\n}\n"
  )
  assertEqual(silentSiteKinds(cr), "", "no silent site: " + silentSiteKinds(cr))
}

test "a member of a primitive is T0113 and a call of one is named, not silent (D338, D341, D355)" {
  val read = parseCheck("package P\nfunc f(a: in Int): Unit {\n  val d = a.bar\n}\n")
  assertEqual(silentSiteKinds(read), "", "the read is an error, not a silent site")
  assertTrue(Str.contains(diagCodesOf(read), "T0113"), "a.bar on an Int is T0113: " + diagCodesOf(read))
  val call = parseCheck("package P\nfunc f(a: in Int): Unit {\n  val d = a.bar()\n}\n")
  assertEqual(silentSiteKinds(call), "", "the callee is exempt and the call result is named, not silent")
}

test "I0001 reports each silent site and is silent after an error (D341, D359)" {
  val cr = checkWithRecordedSilentSite()
  val n = mapKeys(cr.symbols.silentTyErrorSites).count
  assertTrue(n > 0, "the program has a silent site")
  val diags: List[Diagnostic] = newList()
  reportSilentTyErrors(cr.symbols, diags)
  assertEqual(diags.count.toString(), n.toString(), "one I0001 per silent site")
  assertTrue(Str.contains(diagCodesOfList(diags), "I0001"), "each is the error I0001")
  val withError: List[Diagnostic] = newList()
  withError.add(
    errorDiagnostic(
      "T0001",
      "boom",
      makeSpan(Position(offset = 0, line = 1, column = 1), Position(offset = 1, line = 1, column = 2))
    )
  )
  reportSilentTyErrors(cr.symbols, withError)
  assertEqual(withError.count.toString(), "1", "an error in the file suppresses the cascade")
}

// ─── Silent TyError sites typed (docs/70 §5.3, D338, #8613) ────────────────
test "clear and Set.add are Unit members of the stdlib collections" {
  val none = ""
  for body in ["xs.clear()", "m.clear()", "s.clear()", "s.add(it)"] {
    val cr = checkCollectionCall("xs: in List[Item], m: in Map[String, Item], s: in Set[Item], it: in Item", body)
    assertEqual(silentSiteKinds(cr), none, body + " has no silent site")
    assertEqualInt(diagCount(cr), 0, body + ": clean (" + diagCodesOf(cr) + ")")
  }
  val used = checkCollectionCall("xs: in List[Item]", "val n: Int = xs.clear()")
  assertTrue(diagCount(used) > 0, "a Unit result is not an Int")
}

test "a universal method's result is typed when the receiver declares none" {
  assertEqual(
    diagCodesOf(parseCheck("package P\nfunc f(n: in Int): String {\n  n.toString()\n}\n")),
    "",
    "toString() is a String"
  )
  assertTrue(
    diagCodesOf(parseCheck("package P\nrecord R {\n  a: Int\n}\nfunc f(r: in R): Int {\n  r.toString()\n}\n")) != "",
    "toString() is not an Int"
  )
  assertEqual(
    diagCodesOf(parseCheck("package P\nrecord R {\n  a: Int\n}\nfunc f(r: in R, o: in R): Bool {\n  r.equals(o)\n}\n")),
    "",
    "equals(x) is a Bool"
  )
  assertEqual(
    diagCodesOf(parseCheck("package P\nrecord R {\n  a: Int\n}\nfunc f(r: in R): Int {\n  r.hash()\n}\n")),
    "",
    "hash() is an Int"
  )
}

test "Map and Set size members are Int" {
  val head = "package P\nimport Std.CollectionsHost\n"
  val ok = checkWithImportedPackages(
    parse(head + "func f(m: in Map[String, Int], s: in Set[Int]): Int {\n  m.count + s.count\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqual(diagCodesOf(ok), "", "Map.count and Set.count are Int")
  val bad = checkWithImportedPackages(
    parse(head + "func f(m: in Map[String, Int]): String {\n  m.count\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertTrue(diagCodesOf(bad) != "", "Map.count is not a String")
}

test "default() adopts its expected type, and a user default() is an ordinary call" {
  assertEqual(
    diagCodesOf(parseCheck("package P\nfunc f(): Int {\n  var v: Int = default()\n  v\n}\n")),
    "",
    "default() adopts the annotation"
  )
  assertTrue(
    diagCodesOf(
      parseCheck("package P\nfunc default(): String {\n  \"s\"\n}\nfunc f(): Int {\n  var v: Int = default()\n  v\n}\n")
    ) !=
      "",
    "a user-defined default() keeps its own result type"
  )
}

// ─── Extern assignability from the host's hierarchy (docs/70 5.3, #8787) ────
// A fake host: `java.io.ByteArrayInputStream` extends `java.io.InputStream`,
// `java.lang.Unlocatable` is a type the bridge cannot find.
record FakeHostHierarchy {
  known: Map[String, List[String]]
  members: Map[String, ExternMemberType]
}

impl ExternIterResolver for FakeHostHierarchy {
  func resolveIter(clrName: in String, arity: in Int): Option[ExternIterInfo] {
    None
  }

  func resolveMember(clrName: in String, member: in String, argc: in Int, isProperty: in Bool): Option[ExternMemberType] {
    mapGet(self.members, clrName + "#" + member + "#" + toString(argc) + "#" + (if isProperty { "p" } else { "m" }))
  }

  func resolveBases(clrName: in String): Option[List[String]] {
    mapGet(self.known, clrName)
  }

  func resolveMemberSigs(
    clrName: in String, member: in String, argc: in Int, isProperty: in Bool
  ): Option[List[ExternMemberSig]] {
    None
  }

  func resolveIsAbstract(clrName: in String): Option[Bool] {
    None
  }
}

func fakeHostHierarchy(): FakeHostHierarchy {
  val known: Map[String, List[String]] = newMap()
  val streamBases: List[String] = newList()
  streamBases.add("java.lang.Object")
  known.add("java.io.InputStream", streamBases)
  val bytesBases: List[String] = newList()
  bytesBases.add("java.io.InputStream")
  bytesBases.add("java.lang.Object")
  known.add("java.io.ByteArrayInputStream", bytesBases)
  val members: Map[String, ExternMemberType] = newMap()
  val noArgs: List[ExternIterElem] = newList()
  members.add("java.io.ByteArrayInputStream#available#0#m", EMTType(elem = EIEPrim(name = "Int")))
  members.add("java.io.ByteArrayInputStream#close#0#m", EMTVoid)
  members.add("java.io.ByteArrayInputStream#size#0#p", EMTType(elem = EIEPrim(name = "Int")))
  members.add(
    "java.io.ByteArrayInputStream#name#0#p",
    EMTType(elem = EIEHost(hostName = "java.lang.String", args = noArgs))
  )
  members.add(
    "java.io.ByteArrayInputStream#base#0#m",
    EMTType(elem = EIEHost(hostName = "java.io.InputStream", args = noArgs))
  )
  members.add(
    "java.io.ByteArrayInputStream#proxy#0#m",
    EMTType(elem = EIEHost(hostName = "java.net.Unbound", args = noArgs))
  )
  members.add("host.Pair`2#First#0#p", EMTType(elem = EIEArg(index = 0)))
  members.add("host.Pair`2#Second#0#p", EMTType(elem = EIEArg(index = 1)))
  members.add("host.Box`1#Value#0#p", EMTType(elem = EIEArg(index = 0)))
  FakeHostHierarchy(known = known, members = members)
}

func parseCheckWithHost(src: in String): CheckResult {
  val pr = parse(src)
  val noPkgs: List[ImportedPackage] = newList()
  val iter: Map[String, ExternIterInfo] = newMap()
  val rs: List[ExternIterResolver] = newList()
  rs.add(fakeHostHierarchy())
  checkWithImportedPackagesExternIter(pr.file, noPkgs, false, iter, rs)
}

func externHierarchyHead(): String {
  "package P\nextern type JInputStream = \"java.io.InputStream\"\nextern type JBytes = \"java.io.ByteArrayInputStream\"\nextern type JString = \"java.lang.String\"\n"
}

test "an extern constructor result is assignable to the host's base type, and only to it" {
  val head = externHierarchyHead()
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in slice[Byte]): JInputStream {\n  JBytes.new(b)\n}\n")),
    "",
    "a subclass is assignable to its base class"
  )
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in slice[Byte]): JBytes {\n  JBytes.new(b)\n}\n")),
    "",
    "the same type is assignable"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JInputStream): JBytes {\n  b\n}\n")) != "",
    "a base class is not assignable to its subclass"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(): Int {\n  JBytes.new(\"x\")\n}\n")) != "",
    "an extern constructor result is not an Int"
  )
}

// ─── Extern members through host metadata (docs/70 5.3, #8613) ─────────────
test "an extern member call or property read has the type the host declares" {
  val head = externHierarchyHead()
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): Int {\n  b.available()\n}\n")),
    "",
    "a host int method is an Int"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): String {\n  b.available()\n}\n")) != "",
    "and not a String"
  )
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): Unit {\n  b.close()\n}\n")),
    "",
    "a void method is a Unit"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): Int {\n  b.close()\n}\n")) != "",
    "and not an Int"
  )
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): Int {\n  b.size\n}\n")),
    "",
    "a host int property is an Int"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): String {\n  b.size\n}\n")) != "",
    "and not a String"
  )
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in JBytes): JBytes {\n  b.base()\n}\n")),
    "",
    "a host class result is unchecked: bound at a subtype, as a kernel binds a host downcast"
  )
}

test "an erased generic value and a type qualifier are named, not silent" {
  val genericCr = parseCheck(
    "package P\nfunc pick[T](xs: in slice[T], d: in T): T {\n  for x in xs {\n    return x\n  }\n  d\n}\n"
  )
  assertEqual(silentSiteKinds(genericCr), "", "a loop variable of a generic body is not silent")
  val qualifier = parseCheck(
    "package P\nextern type NetM = \"System.Math\"\nfunc f(a: in Int, b: in Int): Int {\n  NetM.Max(a, b)\n}\n"
  )
  assertEqual(silentSiteKinds(qualifier), "", "the type receiver of a static member is not a value")
}

test "ecosystem shapes are typed or named, not silent (D355)" {
  val config = parseCheck(
    "package P\nconfig Cfg {\n  ttl: Int = 5\n}\nfunc f(): Int {\n  val b = Cfg.ttl\n  b + 1\n}\n"
  )
  assertEqual(silentSiteKinds(config), "", "a config field read has its declared type")
  assertEqual(diagCodesOf(config), "", "and checks as an Int")
  val unionCase = parseCheck(
    "package P\nunion Kind {\n  case Bad\n  case Good\n}\nfunc code(k: in Kind): Int {\n  1\n}\nfunc f(): Int {\n  val k = Kind.Bad\n  code(k)\n}\n"
  )
  assertEqual(silentSiteKinds(unionCase), "", "a union case named through its type is typed")
  assertEqual(diagCodesOf(unionCase), "", "and is accepted as that union")
  val tryJoin = parseCheck(
    "package P\nunion Res[T, E] {\n  case Good(v: T)\n  case Bad(e: E)\n}\nfunc f(): Int {\n  match try { Good(v = 1) } catch Bug as b { Bad(e = b.message) } {\n    case Bad(e) -> 0\n    case Good(v) -> v\n  }\n}\n"
  )
  val twoHandlers = parseCheck(
    "package P\nunion Res[T, E] {\n  case Good(v: T)\n  case Bad(e: E)\n}\nfunc f(): Int {\n  match try { Good(v = 1) } catch Bug as b { Bad(e = b.message) } catch Bug as c { Bad(e = c.message) } {\n    case Bad(e) -> 0\n    case Good(v) -> v\n  }\n}\n"
  )
  val twoDiags: List[Diagnostic] = newList()
  reportSilentTyErrors(twoHandlers.symbols, twoDiags)
  assertEqual(twoDiags.count.toString(), "0", "the join accumulates across every handler (no I0001)")
  val tryDiags: List[Diagnostic] = newList()
  reportSilentTyErrors(tryJoin.symbols, tryDiags)
  assertEqual(tryDiags.count.toString(), "0", "a try body and its handler join their open type arguments (no I0001)")
  val genericCr = parseCheck(
    "package P\nrecord Row[D] {\n  draft: D\n}\nunion Opt[T] {\n  case Has(v: T)\n  case Nope\n}\nfunc f[D](r: in Row[D]): Unit {\n  val d = r.draft\n}\nfunc g[T](o: in Opt[T], d: in T): T {\n  match o {\n    case Has(x) -> x\n    case Nope -> d\n  }\n}\nfunc h(o: in Opt[Int]): Int {\n  g(o, default())\n}\n"
  )
  val genericDiags: List[Diagnostic] = newList()
  reportSilentTyErrors(genericCr.symbols, genericDiags)
  assertEqual(
    genericDiags.count.toString(),
    "0",
    "an erased generic field read and a context-typed generic call are named"
  )
}

func enumCasePackages(): List[ImportedPackage] {
  val packages: List[ImportedPackage] = newList()
  packages.add(
    rulePkg(
      "Lib",
      "package Lib\npub enum Mode {\n  case Fast\n  case Slow\n}\npub enum Beam {\n  case On\n  case Off\n}\npub enum Ray {\n  case On\n  case Idle\n}\n"
    )
  )
  packages
}

func checkEnumCaseApp(body: in String): CheckResult {
  val src = "package App\nimport Lib\nenum Mode {\n  case Fast\n  case Idle\n}\nfunc take(m: in Mode): Int {\n  0\n}\nfunc f(): Int {\n" +
    body +
    "\n  0\n}\n"
  checkWithImportedPackages(parse(src).file, enumCasePackages())
}

test "a package's own enum shadows an imported one of the same name (D355)" {
  val own = checkEnumCaseApp("  val a = take(Mode.Idle)\n  val m: Mode = Mode.Fast")
  assertEqualInt(errorCount(own), 0, "Mode names the file's own enum: " + diagCodesOf(own))
  assertEqual(silentSiteKinds(own), "", "and is typed, not silent")
}

test "a case name two sibling enums share is left to the expected type (D355)" {
  val both = checkEnumCaseApp("  val b: Lib.Beam = Lib.On\n  val r: Lib.Ray = Lib.On")
  assertEqualInt(errorCount(both), 0, "each annotation picks its own enum's On: " + diagCodesOf(both))
  val unshared = checkEnumCaseApp("  val r: Lib.Ray = Lib.Idle\n  val m = Lib.Slow")
  assertEqualInt(errorCount(unshared), 0, "an unshared case is typed as its enum: " + diagCodesOf(unshared))
  assertEqual(silentSiteKinds(unshared), "", "and is not a silent site")
}

test "a shared case name is checked against an expected non-enum type (#8845)" {
  val wrong = checkEnumCaseApp("  val n: Int = Lib.On")
  assertTrue(Str.contains(diagCodesOf(wrong), "T0060"), "an Int annotation is not Beam or Ray: " + diagCodesOf(wrong))
  val other = checkEnumCaseApp("  val m: Mode = Lib.On")
  assertTrue(Str.contains(diagCodesOf(other), "T0060"), "the file's own Mode owns no On: " + diagCodesOf(other))
  val slice = checkEnumCaseApp("  val xs: slice[Int] = Lib.On")
  assertTrue(Str.contains(diagCodesOf(slice), "T0060"), "a slice annotation is not an enum: " + diagCodesOf(slice))
  val right = checkEnumCaseApp("  val b: Lib.Beam = Lib.On\n  val r: Lib.Ray = Lib.On")
  assertEqualInt(errorCount(right), 0, "an owning enum still picks its own case: " + diagCodesOf(right))
}

test "a bare case several enums declare, none visible, is T0222 naming every declarer (D1475)" {
  val src = "package App\nfunc f(): Int {\n  val x = On\n  0\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, enumCasePackages())
  assertTrue(Str.contains(diagCodesOf(cr), "T0222"), "hidden shared case is T0222: " + diagCodesOf(cr))
  assertFalse(Str.contains(diagCodesOf(cr), "T0020"), "and no longer the generic unknown name: " + diagCodesOf(cr))
  var found = false
  for d in cr.diagnostics {
    if d.code == "T0222" {
      found = true
      assertEqualInt(d.span.startPos.line, 3, "positioned at the reference line")
      assertEqualInt(d.span.startPos.column, 11, "positioned at the reference column")
      assertTrue(Str.contains(d.message, "Lib.Beam"), "names the first declaring enum")
      assertTrue(Str.contains(d.message, "Lib.Ray"), "names the second declaring enum")
    }
  }
  assertTrue(found, "a T0222 diagnostic was reported")
}

test "a bare case only one enum declares and no import shows stays T0020 (D1475)" {
  val src = "package App\nfunc f(): Int {\n  val x = Slow\n  0\n}\n"
  val cr = checkWithImportedPackages(parse(src).file, enumCasePackages())
  assertTrue(Str.contains(diagCodesOf(cr), "T0020"), "unshared hidden case is unknown: " + diagCodesOf(cr))
  assertFalse(Str.contains(diagCodesOf(cr), "T0222"), "one declarer is not ambiguous: " + diagCodesOf(cr))
}

func checkSharedCaseCalls(decls: in String, body: in String): CheckResult {
  val src = "package App\nimport Lib\n" + decls + "func f(): Int {\n" + body + "\n  0\n}\n"
  checkWithImportedPackages(parse(src).file, enumCasePackages())
}

test "a shared case name passed as an argument is checked against the parameter (#8872)" {
  val takers = "func takeInt(n: in Int): Int {\n  n\n}\nfunc takeBeam(b: in Lib.Beam): Int {\n  0\n}\n"
  val bad = checkSharedCaseCalls(takers, "  takeInt(Lib.On)")
  assertTrue(Str.contains(diagCodesOf(bad), "T0043"), "an Int parameter takes no enum case: " + diagCodesOf(bad))
  val good = checkSharedCaseCalls(takers, "  takeBeam(Lib.On)")
  assertEqualInt(errorCount(good), 0, "the owning enum's parameter takes it: " + diagCodesOf(good))
  val viaFn = checkSharedCaseCalls("", "  val g = { n: Int -> n }\n  g(Lib.On)")
  assertTrue(errorCount(viaFn) > 0, "a function value's Int parameter takes none: " + diagCodesOf(viaFn))
}

test "a local that shares a case name is a value, not the case (#8845)" {
  val shadow = checkEnumCaseApp("  val k = 1\n  val On = k.bar\n  val n: Int = On")
  assertFalse(Str.contains(diagCodesOf(shadow), "T0060"), "On is the local here: " + diagCodesOf(shadow))
}

test "count on a slice is T0228, length is the slice's size" {
  assertEqual(
    diagCodesOf(parseCheck("package P\nfunc f(xs: in slice[Int]): Int {\n  xs.length\n}\n")),
    "",
    "slice.length is fine"
  )
  assertTrue(
    Str.contains(diagCodesOf(parseCheck("package P\nfunc f(xs: in slice[Int]): Int {\n  xs.count\n}\n")), "T0228"),
    "slice.count is T0228"
  )
}

test "overloads of one arity that disagree on the result leave the member unchecked" {
  val int1: List[ExternMemberType] = newList()
  int1.add(EMTType(elem = EIEPrim(name = "Int")))
  int1.add(EMTType(elem = EIEPrim(name = "Int")))
  assertTrue(isSome(externMemberAgreed(int1)), "overloads that agree are one answer")
  val mixed: List[ExternMemberType] = newList()
  mixed.add(EMTType(elem = EIEPrim(name = "Int")))
  mixed.add(EMTType(elem = EIEPrim(name = "Long")))
  assertTrue(isNone(externMemberAgreed(mixed)), "Int and Long disagree")
  val voidAndInt: List[ExternMemberType] = newList()
  voidAndInt.add(EMTVoid)
  voidAndInt.add(EMTType(elem = EIEPrim(name = "Int")))
  assertTrue(isNone(externMemberAgreed(voidAndInt)), "void and Int disagree")
  val none: List[ExternMemberType] = newList()
  assertTrue(isNone(externMemberAgreed(none)), "no candidate is no answer")
  assertTrue(
    externMemberCacheKey("A", "b#c", 1, true) != externMemberCacheKey("A#b", "c", 1, true),
    "a # in a name does not collide keys"
  )
  assertTrue(isNamedUncheckedTyError(tyErrorHost()), "host is named")
  assertTrue(isNamedUncheckedTyError(tyErrorGeneric()), "generic is named")
  assertTrue(isNamedUncheckedTyError(tyErrorUnresolved()), "unresolved is named")
  assertTrue(not isNamedUncheckedTyError(tyErrorSilent()), "silent is not named")
}

test "a host member the bridge cannot say is unchecked and not silent" {
  val head = externHierarchyHead()
  for body in ["b.mystery()", "b.proxy()", "b.nothing", "b.name"] {
    val cr = parseCheckWithHost(head + "func f(b: in JBytes): Unit {\n  val x = " + body + "\n}\n")
    assertEqual(diagCodesOf(cr), "", body + ": no diagnostic")
    assertEqual(silentSiteKinds(cr), "", body + ": not a silent site")
  }
  val hostless = parseCheck(head + "func f(b: in JBytes): Unit {\n  val x = b.available()\n}\n")
  assertEqual(diagCodesOf(hostless), "", "without a resolver: no diagnostic")
  assertEqual(silentSiteKinds(hostless), "", "without a resolver the member is unchecked, not silent")
}

test "an extern alias of the host string type constructs a String; without a host resolver .new stays untyped" {
  val head = externHierarchyHead()
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(): String {\n  JString.new(\"x\")\n}\n")),
    "",
    "JString.new(...) is a String"
  )
  assertEqual(
    diagCodesOf(parseCheck(head + "func f(): Int {\n  JBytes.new(\"x\")\n}\n")),
    "",
    "with no host resolver the constructor result is left unchecked"
  )
}

test "a type the host cannot locate leaves an extern assignment unchecked and warns T0271 once" {
  val head = externHierarchyHead() + "extern type JMystery = \"com.example.Mystery\"\n"
  val cr = parseCheckWithHost(
    head + "func f(m: in JMystery): JInputStream {\n  m\n}\nfunc g(m: in JMystery): JInputStream {\n  m\n}\n"
  )
  assertEqualInt(errorCount(cr), 0, "no verdict from the host is no error: " + diagCodesOf(cr))
  assertEqualInt(countCodeIn(cr.diagnostics, "T0271"), 1, "one warning for the type: " + diagCodesOf(cr))
  assertEqualInt(diagCount(cr), 1, "and nothing else: " + diagCodesOf(cr))
  val known = parseCheckWithHost(head + "func f(a: in JBytes): JInputStream {\n  a\n}\n")
  assertEqualInt(
    countCodeIn(known.diagnostics, "T0271"),
    0,
    "a readable hierarchy does not warn: " + diagCodesOf(known)
  )
}

test "dot-named overloads that both take the arguments by count are chosen by their types (#8880)" {
  val decls = "package P\nrecord Seed { n: Int }\n" + "func Seed.base(x: in String, y: in Int = 0): Int { 100 + y }\n" +
    "func Seed.base(x: in Int, y: in Int = 0, z: in Int = 0): Int { x + y + z }\n"
  val ok = parseCheck(decls + "func main(): Int { Seed.base(1) }\nfunc other(): Int { Seed.base(\"a\", 5) }\n")
  assertEqualInt(errorCount(ok), 0, "each call finds the overload its arguments fit")
  val bad = parseCheck(decls + "func main(): Int { Seed.base(true) }\n")
  assertTrue(hasDiagCode(bad, "T0043"), "a call no overload accepts is still reported against the first by count")
}

// A `List`, `Map` or `Set` has only the members the backends lower by name; a
// call naming another is T0113 (#7683).
test "a method call on a collection names a built-in member: T0113" {
  val head = "package P\nimport Std.CollectionsHost\n"
  val ok = checkWithImportedPackages(
    parse(head + "func f(xs: in List[Int], m: in Map[String, Int]): Unit {\n  xs.add(1)\n  val has: Bool = xs.contains(1)\n  val n: Int = xs.count\n  m.add(\"a\", 1)\n  val k: Bool = m.containsKey(\"a\")\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqual(diagCodesOf(ok), "", "built-in members")
  val insert = checkWithImportedPackages(
    parse(head + "func f(xs: in List[Int]): Unit {\n  xs.insert(0, 1)\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertTrue(hasDiagCode(insert, "T0113"), "List.insert: " + diagCodesOf(insert))
  val get = checkWithImportedPackages(
    parse(head + "func f(m: in Map[String, Int]): Unit {\n  val v = m.get(\"a\")\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertTrue(hasDiagCode(get, "T0113"), "Map.get: " + diagCodesOf(get))
  val wrongTy = checkWithImportedPackages(
    parse(head + "func f(xs: in List[Int]): Unit {\n  xs.add(\"s\")\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertTrue(hasDiagCode(wrongTy, "T0043"), "element type: " + diagCodesOf(wrongTy))
}

// A plain member read on a collection is held to the same surface as a call
// (#8930), and the `Set` and dot-named / UFCS escape hatches behave as for
// `List` and `Map`.
test "a member read and a Set method on a collection are T0113; dot-named and UFCS functions bind (#8930)" {
  val head = "package P\nimport Std.CollectionsHost\n"
  val read = checkWithImportedPackages(
    parse(head + "func f(xs: in List[Int]): Unit {\n  val v = xs.bogus\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertTrue(hasDiagCode(read, "T0113"), "List member read: " + diagCodesOf(read))
  val setCall = checkWithImportedPackages(
    parse(head + "func f(s: in Set[Int]): Unit {\n  s.bogus(1)\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertTrue(hasDiagCode(setCall, "T0113"), "Set method: " + diagCodesOf(setCall))
  val setOk = checkWithImportedPackages(
    parse(head + "func f(s: in Set[Int]): Unit {\n  s.add(1)\n  val has: Bool = s.contains(1)\n  val n: Int = s.count\n  s.remove(1)\n  s.clear()\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqual(diagCodesOf(setOk), "", "Set built-in members")
  val dotNamed = checkWithImportedPackages(
    parse(head + "func List.second(self: in List[Int]): Int {\n  self.count\n}\nfunc f(xs: in List[Int]): Int {\n  xs.second()\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqual(diagCodesOf(dotNamed), "", "a dot-named function binds to the List: " + diagCodesOf(dotNamed))
  val ufcs = checkWithImportedPackages(
    parse(head + "func lastOr(xs: in List[Int]): Int {\n  xs.count\n}\nfunc f(xs: in List[Int]): Int {\n  xs.lastOr()\n}\n").file,
    stdCollectionsHostPackages()
  )
  assertEqual(diagCodesOf(ufcs), "", "a bare function binds by UFCS: " + diagCodesOf(ufcs))
}

// D432: a stdlib package sees the `internal` items of another stdlib package, a
// user package does not, and a user package that merely carries a `Std.` name is
// still a user package.  The call `t.raw()` types as `Int` where `String` is returned, an error, only when the
// dot-named `internal` function is visible to the file being checked.
func internalVisibilityPackages(vis: in String): List[ImportedPackage] {
  val key = parse(
    "package Std.Key\npub record Thing { x: Int }\n" + vis + " func Thing.raw(t: in Thing): Int { t.x }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.Key",
      stdlib = true,
      items = key.file.items,
      imports = collectImportNames(key.file.imports),
      wholeImports = collectWholeImportNames(key.file.imports)
    )
  )
  packages
}

func errorCodes(cr: in CheckResult): String {
  var codes = ""
  for d in cr.diagnostics {
    match d.severity {
      case DiagError -> {
        codes = codes + d.code + ":" + d.message + ";"
      }
      case DiagWarning -> ()
    }
  }
  codes
}

func internalVisibilityCallType(pkgName: in String, listing: in String, vis: in String = "internal"): String {
  val packages = internalVisibilityPackages(vis)
  val src = "package " + pkgName + "\nimport Std.Key\nfunc f(t: in Thing): String {\n  t.raw()\n}\n"
  val file = parse(src).file
  if listing != "unlisted" {
    packages.add(
      ImportedPackage(
        name = pkgName,
        stdlib = listing == "stdlib",
        items = file.items,
        imports = collectImportNames(file.imports),
        wholeImports = collectWholeImportNames(file.imports)
      )
    )
  }
  val cr = checkWithImportedPackages(file, packages)
  errorCodes(cr)
}

// The diagnostics of `t.raw()` returned as a `String` are a probe: a function that resolves
// types the call as `Int` (a `pub` one is the control), one that does not leaves the call
// untyped, and the two read differently.
test "a stdlib package sees another stdlib package's internal function (D432)" {
  val seen = internalVisibilityCallType("Std.Other", "stdlib")
  val control = internalVisibilityCallType("App", "user", "pub")
  assertTrue(seen == control, "stdlib importer got '" + seen + "', a visible function gives '" + control + "'")
}

test "a user package does not see a stdlib package's internal function (D432)" {
  val hidden = internalVisibilityCallType("App", "user")
  val control = internalVisibilityCallType("App", "user", "pub")
  assertTrue(hidden != control, "user importer got '" + hidden + "', the same as a visible function")
}

test "a user package named Std.Mine does not see a stdlib package's internal function (D432)" {
  val hidden = internalVisibilityCallType("Std.Mine", "user")
  val control = internalVisibilityCallType("Std.Mine", "user", "pub")
  assertTrue(hidden != control, "Std.Mine got '" + hidden + "', the same as a visible function")
}

test "a package that is not listed does not see a stdlib package's internal function (D432)" {
  val hidden = internalVisibilityCallType("Unlisted", "unlisted")
  val control = internalVisibilityCallType("Unlisted", "unlisted", "pub")
  assertTrue(hidden != control, "an unlisted importer got '" + hidden + "', the same as a visible function")
}

// D432: a stdlib package's `internal` functions, values and extern functions are visible to another stdlib
// package and hidden from every other importer, whatever the importer's own name.
func stdlibInternalPackages(importerIsStdlib: in Bool): List[ImportedPackage] {
  val lib = parse(
    "package Std.InternalLib\ninternal val limit: Int = 3\ninternal func helper(x: in Int): Int { x }\n" +
      "internal extern func rawCall(x: Int): Int = \"raw\"\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Std.InternalLib",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports),
      stdlib = true
    )
  )
  packages.add(
    ImportedPackage(
      name = "Std.Sibling",
      items = newList(),
      imports = newList(),
      wholeImports = newList(),
      stdlib = importerIsStdlib
    )
  )
  packages
}

func checkInternalUse(pkgName: in String, body: in String, importerIsStdlib: in Bool): CheckResult {
  val src = "package " + pkgName + "\nimport Std.InternalLib\nfunc f(): Int {\n  " + body + "\n}\n"
  checkWithImportedPackages(parse(src).file, stdlibInternalPackages(importerIsStdlib))
}

test "a stdlib internal func is visible to a stdlib importer" {
  assertEqualInt(diagCount(checkInternalUse("Std.Sibling", "helper(1)", true)), 0, "stdlib importer sees it")
}

test "a stdlib internal func is hidden from a user package" {
  assertTrue(
    diagCount(checkInternalUse("App", "helper(1)", false)) > 0,
    "user importer: the internal func does not resolve"
  )
}

test "a stdlib internal val is hidden from a user package" {
  assertEqualInt(diagCount(checkInternalUse("Std.Sibling", "limit", true)), 0, "stdlib importer sees the val")
  assertTrue(diagCount(checkInternalUse("App", "limit", false)) > 0, "user importer: the internal val does not resolve")
}

test "a stdlib internal extern func is hidden from a user package" {
  assertEqualInt(
    diagCount(checkInternalUse("Std.Sibling", "rawCall(1)", true)),
    0,
    "stdlib importer sees the extern func"
  )
  assertTrue(
    diagCount(checkInternalUse("App", "rawCall(1)", false)) > 0,
    "user importer: the internal extern func does not resolve"
  )
}

test "a user package named Std dot something is not a stdlib importer" {
  assertTrue(
    diagCount(checkInternalUse("Std.MyOwn", "helper(1)", false)) > 0,
    "a name is not stdlib identity: Std.MyOwn sees pub items only"
  )
}

test "iterating a value of a type parameter is T0230 (D682)" {
  val src = "package App\nfunc count[T](a: in T): Int {\n  var n = 0\n  for x in a {\n    n = n + 1\n  }\n  n\n}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0230"), "for over a bare T: T0230")
}

test "iterating a slice, an array or a list of a type parameter is not T0230 (D682)" {
  val src = "package App\nfunc countS[T](a: in slice[T]): Int {\n  var n = 0\n  for x in a {\n    n = n + 1\n  }\n  n\n}\nfunc countA[T, N: Nat](a: in array[N, T]): Int {\n  var n = 0\n  for x in a {\n    n = n + 1\n  }\n  n\n}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0230"), "slice[T] and array[N, T] iterate")
}

func inoutSelfSource(call: in String): String {
  "package App\nrecord Box {\n  n: Int\n}\ninterface Absorber {\n  func absorb(self: in Self, other: inout Self): Int\n  func merged(self: in Self, other: in Self): Int\n}\nimpl Absorber for Box {\n  func absorb(self: in Box, other: inout Box): Int {\n    self.n + other.n\n  }\n  func merged(self: in Box, other: in Box): Int {\n    self.n + other.n\n  }\n}\nfunc f(): Int {\n  " +
    call +
    "\n}\n"
}

test "an inout Self parameter through an interface with a concrete argument is T0232 (D751)" {
  val src = inoutSelfSource("val a: Absorber = Box(n = 3)\n  var o = Box(n = 7)\n  a.absorb(o)")
  assertTrue(hasDiagCode(parseCheck(src), "T0232"), "inout Self through the interface: T0232")
}

test "an inout Self parameter on the implementing type, in Self through the interface and an interface-typed argument are not T0232 (D751)" {
  val onConcrete = inoutSelfSource("val a: Box = Box(n = 3)\n  var o = Box(n = 7)\n  a.absorb(o)")
  assertTrue(not hasDiagCode(parseCheck(onConcrete), "T0232"), "a Box receiver is allowed")
  val inThrough = inoutSelfSource("val a: Absorber = Box(n = 3)\n  a.merged(Box(n = 7))")
  assertTrue(not hasDiagCode(parseCheck(inThrough), "T0232"), "in Self through the interface is allowed")
  val ofInterface = inoutSelfSource("val a: Absorber = Box(n = 3)\n  var o: Absorber = Box(n = 7)\n  a.absorb(o)")
  assertTrue(not hasDiagCode(parseCheck(ofInterface), "T0232"), "an interface-typed argument is allowed")
}

func namedOutSelfSource(call: in String): String {
  "package App\nrecord A {\n  n: Int\n}\ninterface Sw {\n  func mk(self: in Self, j: in Int, other: out Self): Unit\n  func total(self: in Self): Int\n}\nimpl Sw for A {\n  func mk(self: in Self, j: in Int, other: out Self): Unit {\n    other = A(n = self.n + j)\n  }\n  func total(self: in Self): Int {\n    self.n\n  }\n}\nfunc f(): Int {\n  val k: Sw = A(n = 1)\n  var o: Sw = A(n = 2)\n  var c = A(n = 5)\n  " +
    call +
    "\n  0\n}\n"
}

test "an out Self argument is paired by name, so named arguments are not T0232 for an interface-typed argument (#9531)" {
  assertTrue(not hasDiagCode(parseCheck(namedOutSelfSource("k.mk(other = o, j = 3)")), "T0232"), "named, reordered")
  assertTrue(not hasDiagCode(parseCheck(namedOutSelfSource("k.mk(j = 3, other = o)")), "T0232"), "named, in order")
  assertTrue(not hasDiagCode(parseCheck(namedOutSelfSource("k.mk(3, o)")), "T0232"), "positional")
}

test "an out Self argument that is not of the interface type is T0232 however it is spelled (#9531)" {
  assertTrue(hasDiagCode(parseCheck(namedOutSelfSource("k.mk(3, c)")), "T0232"), "positional")
  assertTrue(hasDiagCode(parseCheck(namedOutSelfSource("k.mk(other = c, j = 3)")), "T0232"), "named, reordered")
  assertTrue(hasDiagCode(parseCheck(namedOutSelfSource("k.mk(j = 3, other = c)")), "T0232"), "named, in order")
}

func byRefWidthSource(call: in String): String {
  "package App\nfunc bump(x: inout Long): Unit {\n  x = x + 1\n}\nfunc fill(x: out Long): Unit {\n  x = 7\n}\nfunc read(x: in Long): Long {\n  x\n}\nfunc f(): Int {\n  var n: Int = 5\n  var w: Long = 5\n  " +
    call +
    "\n  0\n}\n"
}

test "an out or inout argument needs the parameter's exact numeric type (#9530)" {
  assertTrue(hasDiagCode(parseCheck(byRefWidthSource("bump(n)")), "T0043"), "an Int for inout Long")
  assertTrue(hasDiagCode(parseCheck(byRefWidthSource("fill(n)")), "T0043"), "an Int for out Long")
  assertTrue(not hasDiagCode(parseCheck(byRefWidthSource("bump(w)")), "T0043"), "a Long for inout Long")
  assertTrue(not hasDiagCode(parseCheck(byRefWidthSource("fill(w)")), "T0043"), "a Long for out Long")
  assertTrue(not hasDiagCode(parseCheck(byRefWidthSource("read(n)")), "T0043"), "an in parameter still widens")
}

test "an element of a foreign record's array field is written through a writable place (#9535)" {
  val decl = "package P\nforeign record Desc {\n  w: Int\n  flags: array[4, Byte]\n}\n"
  val okVar = parseCheck(
    decl +
      "func f(): Int {\n  var d = Desc(w = 0, flags = [0u8, 0u8, 0u8, 0u8])\n  d.flags[1] = 9u8\n  d.w\n}\n"
  )
  assertEqualInt(diagCount(okVar), 0, "a var local: " + diagCodesOf(okVar))
  val okInout = parseCheck(decl + "func g(d: inout Desc): Unit {\n  d.flags[3] = 4u8\n}\n")
  assertEqualInt(diagCount(okInout), 0, "an inout parameter: " + diagCodesOf(okInout))
}

test "an element of a foreign record's array field is not written through an in parameter or a val (#9535)" {
  val decl = "package P\nforeign record Desc {\n  w: Int\n  flags: array[4, Byte]\n}\n"
  val viaIn = parseCheck(decl + "func f(d: in Desc): Unit {\n  d.flags[1] = 9u8\n}\n")
  assertTrue(hasDiagCode(viaIn, "T0157") or hasDiagCode(viaIn, "T0180"), "an in parameter: " + diagCodesOf(viaIn))
  val viaVal = parseCheck(
    decl + "func f(): Unit {\n  val d = Desc(w = 0, flags = [0u8, 0u8, 0u8, 0u8])\n  d.flags[1] = 9u8\n}\n"
  )
  assertTrue(hasDiagCode(viaVal, "T0157") or hasDiagCode(viaVal, "T0180"), "a val: " + diagCodesOf(viaVal))
}

func enumUnionCaseSource(body: in String): String {
  "package App\nenum Status {\n  case Ready\n  case Done\n}\nunion Wrapper {\n  case Ready\n  case Pending\n}\nfunc statusToInt(s: in Status): Int {\n  match s {\n    case Status.Ready -> 1\n    case Status.Done -> 2\n  }\n}\nfunc wrapperToInt(w: in Wrapper): Int {\n  match w {\n    case Wrapper.Ready -> 1\n    case Wrapper.Pending -> 2\n  }\n}\nfunc f(): Int {\n" +
    body +
    "\n  0\n}\n"
}

test "a case name an enum and a union of one package share is typed from the expected type (#9544)" {
  val asEnum = check(
    parse(enumUnionCaseSource("  var s: Status = Ready\n  val t: Status = Ready\n  val a = statusToInt(Ready)\n  val b = statusToInt(s)")).file
  )
  assertEqualInt(errorCount(asEnum), 0, "the enum's case where an enum is expected: " + diagCodesOf(asEnum))
  val asUnion = check(parse(enumUnionCaseSource("  val w: Wrapper = Ready\n  val a = wrapperToInt(Ready)")).file)
  assertEqualInt(errorCount(asUnion), 0, "the union's case where the union is expected: " + diagCodesOf(asUnion))
}

test "a shared enum and union case read against another type is still rejected (#9544)" {
  val bad = check(parse(enumUnionCaseSource("  val n: Int = Ready")).file)
  assertTrue(errorCount(bad) > 0, "an Int is neither the enum nor the union")
}

// T0234 (D1092, #9704): a `return` inside a `defer` or `finally` body would replace the exit the function is already taking.
test "return inside a defer block is T0234 (#9704)" {
  val src = "package P\nfunc f(): Int {\n  defer {\n    return 1\n  }\n  2\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0234"), 1, "one T0234 for the defer block")
  assertTrue(
    diagMessageFor(cr, "T0234").contains("defer"),
    "T0234 names the defer block: " + diagMessageFor(cr, "T0234")
  )
}

test "return inside a finally block is T0234 (#9704)" {
  val src = "package P\nfunc f(n: Int): Int {\n  try {\n    n\n  } finally {\n    return 0\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0234"), 1, "one T0234 for the finally block")
  assertTrue(
    diagMessageFor(cr, "T0234").contains("finally"),
    "T0234 names the finally block: " + diagMessageFor(cr, "T0234")
  )
}

test "return nested in an if or match inside a defer or finally is T0234 (#9704)" {
  val d = "package P\nfunc f(n: Int): Int {\n  defer {\n    if n > 0 {\n      return n\n    }\n  }\n  n\n}\n"
  assertEqualInt(countDiagCode(parseCheck(d), "T0234"), 1, "return in an if inside a defer")
  val m = "package P\nfunc f(n: Int): Int {\n  try {\n    n\n  } finally {\n    match n {\n      case 0 -> return 0\n      case _ -> println(\"x\")\n    }\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(m), "T0234"), 1, "return in a match arm inside a finally")
}

test "return in a lambda inside a defer or finally, and in a try or catch body, is accepted (#9704)" {
  val lam = "package P\nfunc f(): Int {\n  defer {\n    val g = { x: Int -> return x }\n    println(\"d\")\n  }\n  1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(lam), "T0234"), 0, "a lambda's return is its own")
  val body = "package P\nfunc f(n: Int): Int {\n  try {\n    return n\n  } catch e {\n    return 0\n  } finally {\n    println(\"x\")\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(body), "T0234"), 0, "returns in try and catch bodies are fine")
}

// T0234 (D1190, #9725): `e?` inside a `defer` or `finally` body is an early return in operator form and is rejected like `return`.
test "propagate inside a defer block is T0234 (#9725)" {
  val src = "package P\nfunc g(): Result[Int, String] { Ok(value = 1) }\nfunc f(): Result[Int, String] {\n  defer {\n    val n = g()?\n    println(n)\n  }\n  Ok(value = 2)\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0234"), 1, "one T0234 for the defer block")
  assertTrue(diagMessageFor(cr, "T0234").contains("`?`"), "T0234 names the operator: " + diagMessageFor(cr, "T0234"))
  assertTrue(
    diagMessageFor(cr, "T0234").contains("defer"),
    "T0234 names the defer block: " + diagMessageFor(cr, "T0234")
  )
}

test "propagate inside a finally block is T0234 (#9725)" {
  val src = "package P\nfunc g(): Option[Int] { Some(value = 1) }\nfunc f(n: Int): Option[Int] {\n  try {\n    Some(value = n)\n  } finally {\n    val m = g()?\n    println(m)\n  }\n}\n"
  val cr = parseCheck(src)
  assertEqualInt(countDiagCode(cr, "T0234"), 1, "one T0234 for the finally block")
  assertTrue(
    diagMessageFor(cr, "T0234").contains("finally"),
    "T0234 names the finally block: " + diagMessageFor(cr, "T0234")
  )
}

test "propagate nested in an if, match or loop inside a defer or finally is T0234 (#9725)" {
  val d = "package P\nfunc g(): Result[Int, String] { Ok(value = 1) }\nfunc f(n: Int): Result[Int, String] {\n  defer {\n    if n > 0 {\n      val v = g()?\n      println(v)\n    }\n  }\n  Ok(value = n)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(d), "T0234"), 1, "? in an if inside a defer")
  val m = "package P\nfunc g(): Result[Int, String] { Ok(value = 1) }\nfunc f(n: Int): Result[Int, String] {\n  try {\n    Ok(value = n)\n  } finally {\n    match n {\n      case 0 -> println(\"z\")\n      case _ -> println(g()?)\n    }\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(m), "T0234"), 1, "? in a match arm inside a finally")
  val l = "package P\nfunc g(): Result[Int, String] { Ok(value = 1) }\nfunc f(n: Int): Result[Int, String] {\n  defer {\n    var i = 0\n    while i < n {\n      println(g()?)\n      i = i + 1\n    }\n  }\n  Ok(value = n)\n}\n"
  assertEqualInt(countDiagCode(parseCheck(l), "T0234"), 1, "? in a loop inside a defer")
}

test "propagate in a lambda inside a defer or finally, and in a try or catch body, is accepted (#9725)" {
  val lam = "package P\nfunc g(): Result[Int, String] { Ok(value = 1) }\nfunc f(): Int {\n  defer {\n    val h = { x: Int -> g()? }\n    println(\"d\")\n  }\n  1\n}\n"
  assertEqualInt(countDiagCode(parseCheck(lam), "T0234"), 0, "a lambda's ? is its own")
  val body = "package P\nfunc g(): Result[Int, String] { Ok(value = 1) }\nfunc f(n: Int): Result[Int, String] {\n  try {\n    val a = g()?\n    Ok(value = a)\n  } catch e {\n    Ok(value = 0)\n  } finally {\n    println(\"x\")\n  }\n}\n"
  assertEqualInt(countDiagCode(parseCheck(body), "T0234"), 0, "? in try bodies is fine")
}

// ─── Members of a closed generic extern type (docs/70 phase 4c, #10114) ─────
test "a member of a generic extern type is typed with the receiver's type arguments substituted" {
  val head = "package P\nextern type Pr[A, B] = \"host.Pair`2\"\n"
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(p: in Pr[Int, String]): Int {\n  p.First\n}\n")),
    "",
    "the first type argument"
  )
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(p: in Pr[Int, String]): String {\n  p.Second\n}\n")),
    "",
    "the second type argument"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(p: in Pr[Int, String]): String {\n  p.First\n}\n")) != "",
    "and not the other one"
  )
}

test "a member of an extern type that spells its instantiation is typed with the bracketed arguments" {
  val head = "package P\nextern type BoxInt = \"host.Box`1[System.Int32]\"\n"
  assertEqual(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in BoxInt): Int {\n  b.Value\n}\n")),
    "",
    "the bracketed argument"
  )
  assertTrue(
    diagCodesOf(parseCheckWithHost(head + "func f(b: in BoxInt): String {\n  b.Value\n}\n")) != "",
    "and not another type"
  )
}

// #9313 (D743): a bare `T` parameter whose argument differs from the binding a container
// fixed keeps that binding, and the argument check still rejects an unrelated argument.
func sharedShapeSrc(call: in String): String {
  "package P\ninterface Shape {\n  func area(): Int\n}\nrecord Square {\n  side: Int\n}\nimpl Shape for Square {\n  func area(): Int {\n    self.side\n  }\n}\nrecord Slot[T, E] {\n  a: T\n  b: E\n}\nfunc pick[T, E](r: in Slot[T, E], d: in T): T {\n  d\n}\nfunc f(r: in Slot[Shape, String]): Shape {\n" +
    call +
    "\n}\n"
}

test "a bare T argument after a container fixed T keeps the binding (D743)" {
  val ok = parseCheck(sharedShapeSrc("  pick(r, Square(side = 1))"))
  assertEqualInt(errorCount(ok), 0, "a Square converts to Shape: " + diagCodesOf(ok))
}

test "a bare T argument unrelated to the fixed binding is T0043 (D743)" {
  val bad = parseCheck(sharedShapeSrc("  pick(r, 5)"))
  assertTrue(hasDiagCode(bad, "T0043"), "an Int is not a Shape: " + diagCodesOf(bad))
}

// #9313 (D744): `f[3](a)` on a value-generic function checks clean, its callee recorded.
test "an explicit value-generic call checks clean (D744)" {
  val cr = parseCheck(
    "package P\nfunc totalOf[N: Nat](a: in array[N, Int]): Int {\n  a[0]\n}\nfunc g(a: in array[3, Int]): Int {\n  totalOf[3](a)\n}\n"
  )
  assertEqualInt(errorCount(cr), 0, "value-generic explicit call: " + diagCodesOf(cr))
}

// #9313 (D745): `Pkg.Type.from(x)` of a distinct type is the distinct type.
test "a package-qualified distinct factory is the distinct type (D745)" {
  val cr = parseCheck("package P\ntype Cents = Long\nfunc f(): Cents {\n  P.Cents.from(15i64)\n}\n")
  assertEqualInt(errorCount(cr), 0, "P.Cents.from types as Cents: " + diagCodesOf(cr))
  val bad = parseCheck("package P\ntype Cents = Long\nfunc f(): Int {\n  P.Cents.from(15i64)\n}\n")
  assertTrue(errorCount(bad) > 0, "and is not an Int")
}

// #10344: a wire factory call is checked like any other call, so a bad argument is a diagnostic, not I0002.
test "wire factory call arguments are checked (#10344)" {
  val head = "package P\nwire W {\n  @provided who: String\n  @provided n: Int\n  singleton said: String = who\n  expose said\n}\n"
  assertEqualInt(
    diagCount(parseExpandCheck(head + "func f() {\n  W.bootstrap(n = 1, who = \"x\")\n  val s: String = W.said()\n}\n")),
    0,
    "named arguments in any order"
  )
  val unknown = parseExpandCheck(head + "func f() {\n  W.bootstrap(\"x\", nope = 1)\n}\n")
  assertEqualInt(countDiagCode(unknown, "T0042"), 2, "an unknown name, and the member left without an argument")
  assertEqualInt(countDiagCode(parseExpandCheck(head + "func f() {\n  W.bootstrap(\"x\")\n}\n"), "T0042"), 1, "too few")
  assertEqualInt(
    countDiagCode(parseExpandCheck(head + "func f() {\n  W.bootstrap(3, 4)\n}\n"), "T0043"),
    1,
    "a wrong type"
  )
  assertEqualInt(
    countDiagCode(parseExpandCheck(head + "func f() {\n  W.bootstrap(\"x\", 1)\n  val s = W.said(1)\n}\n"), "T0042"),
    1,
    "an accessor takes no arguments"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Import aliases and renames (docs/70 §4.4): the checker expands them itself.  Each program uses one as an `Int` where a
// `String` is declared, so it must report exactly the T0070 of a typed result.
// ─────────────────────────────────────────────────────────────────────────────
func checkAgainstGeo(src: in String): CheckResult {
  val lib = parse(
    "package Lib.Geo\npub record Pt { x: Int }\npub union Shape { case Dot(p: Pt)\n case Empty }\npub enum Color { case Red\n case Green }\npub func origin(): Pt { Pt(x = 0) }\npub func Pt.shift(self: in Pt, n: in Int): Pt { Pt(x = self.x + n) }\npub val limit: Int = 3\npub interface Sized { func size(self: in Self): Int }\n"
  )
  val packages: List[ImportedPackage] = newList()
  packages.add(
    ImportedPackage(
      name = "Lib.Geo",
      items = lib.file.items,
      imports = collectImportNames(lib.file.imports),
      wholeImports = collectWholeImportNames(lib.file.imports)
    )
  )
  checkWithImportedPackages(parse(src).file, packages)
}

func assertOnlyMistypedResult(src: in String, label: in String): Unit {
  val cr = checkAgainstGeo(src)
  assertEqualInt(diagCount(cr), 1, label + ": one diagnostic")
  assertEqualInt(countDiagCode(cr, "T0070"), 1, label + ": T0070 only")
}

test "a call through an import alias is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo as G\nfunc f(): String { val p = G.origin()\n p.x }\n",
    "a call through an import alias"
  )
}

test "a bare-import tail head is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo\nfunc f(): String { val p = Geo.origin()\n p.x }\n",
    "a bare-import tail head"
  )
}

test "an aliased enum case and pattern is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo as G\nfunc f(c: in G.Color): String { match c { case G.Color.Red -> 1\n case G.Green -> 2 } }\nfunc g(): G.Color { G.Color.Red }\n",
    "an aliased enum case and pattern"
  )
}

test "an aliased module val is typed by the checker" {
  assertOnlyMistypedResult("package App\nimport Lib.Geo as G\nfunc f(): String { G.limit }\n", "an aliased module val")
}

test "an aliased where bound is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo as G\ngeneric[T] func m(x: in T): Int where T: G.Sized { x.size() }\nfunc f(): String { 1 }\n",
    "an aliased where bound"
  )
}

test "a renamed function call is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo.{origin as o}\nfunc f(): String { val p = o()\n p.x }\n",
    "a renamed function call"
  )
}

test "a renamed record pattern is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo.{Pt as P}\nfunc f(p: in P): String { match p { case P { x } -> x } }\n",
    "a renamed record pattern"
  )
}

test "a renamed union case is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo.{Shape, Dot as D, Pt}\nfunc f(s: in Shape): String { match s { case D(p) -> p.x\n case Empty -> 0 } }\nfunc g(): Shape { D(p = Pt(x = 1)) }\n",
    "a renamed union case"
  )
}

test "a renamed union qualifier is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo.{Shape as S}\nfunc f(s: in S): String { match s { case S.Dot(p) -> p.x\n case S.Empty -> 0 } }\nfunc g(): S { S.Empty }\n",
    "a renamed union qualifier"
  )
}

test "a renamed enum qualifier is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo.{Color as C}\nfunc f(c: in C): String { match c { case C.Red -> 1\n case C.Green -> 2 } }\nfunc g(): C { C.Red }\n",
    "a renamed enum qualifier"
  )
}

test "a renamed type qualifier of a dot-named function is typed by the checker" {
  assertOnlyMistypedResult(
    "package App\nimport Lib.Geo.{Pt as P, origin}\nfunc f(): String { val p = P.shift(origin(), 1)\n p.x }\n",
    "a renamed type qualifier of a dot-named function"
  )
}

// #10420: a type alias qualifies a union or enum case as the type itself does.
test "a type alias qualifies union and enum cases" {
  val src = "package P\nunion U { case A(n: Int); case B }\nalias V = U\nenum E { case X; case Y }\nalias F = E\nfunc f(u: in V): Int { match u { case V.A(n) -> n; case V.B -> 0 } }\nfunc g(): V { V.B }\nfunc h(): Int { f(V.A(n = 1)) }\nfunc k(): F { F.X }\nfunc m(e: in F): Int { match e { case F.X -> 1; case F.Y -> 2 } }\n"
  val cr = parseCheck(src)
  assertEqualInt(diagCount(cr), 0, "alias-qualified cases: no errors")
}

// docs/70 §4.1: a qualified head or a renamed import only a sibling file binds
// is T0219.
test "a sibling file's import alias is T0219 by the checker" {
  val ds = checkPerFile(
    assembleTwo(
      "package App\nimport PkgY as Y\nfunc a(): Int { Y.fromY() }\n",
      "package App\nimport PkgY\nfunc b(): Int { Y.otherY() }\n"
    )
  )
  assertEqualInt(countCodeIn(ds, "T0219"), 1, "Y relies on a.l's alias: one T0219")
  assertEqualInt(ds.count, 1, "and nothing else")
  val msg = messageWithCode(ds, "T0219")
  assertTrue(Str.contains(msg, "'Y' is not imported by this file; only `import PkgY as Y` in src/a.l"), msg)
}

test "a sibling file's renamed import is T0219 by the checker" {
  val ds = checkPerFile(
    assembleTwo(
      "package App\nimport PkgY.{fromY as g}\nfunc a(): Int { g() }\n",
      "package App\nimport PkgY\nfunc b(): Int { g() }\n"
    )
  )
  assertEqualInt(countCodeIn(ds, "T0219"), 1, "g relies on the rename: " + diagCodesOfList(ds))
}

test "a qualified path is not a sibling file's import head" {
  val packages: List[ImportedPackage] = newList()
  for src in ["package A.Testing\npub func g(): Int { 1 }\n", "package Testing.C\npub func f(): Int { 2 }\n"] {
    val pr = parse(src)
    packages.add(
      ImportedPackage(
        name = modulePathJoin(pr.file.packageDecl.path.segments),
        items = pr.file.items,
        imports = collectImportNames(pr.file.imports),
        wholeImports = collectWholeImportNames(pr.file.imports)
      )
    )
  }
  val file = assembleTwo(
    "package App\nimport A.Testing\nfunc a(): Int { Testing.g() }\n",
    "package App\nimport Testing.C\nfunc b(): Int { Testing.C.f() }\n"
  )
  val ds = checkWithImportedPackages(file, packages).diagnostics
  assertEqualInt(countCodeIn(ds, "T0219"), 0, "b.l names Testing.C in full")
  assertEqualInt(ds.count, 0, "and nothing else")
}

// #10462: an `impl` for a built-in type had no effect on any backend, so it is rejected at the impl.
test "an impl for a built-in type is T0268" {
  val head = "package P\ninterface G { func g(self: in Self): String }\n"
  for target in ["Int", "Long", "Bool", "String", "Char", "Double", "slice[Int]", "(Int, String)", "Int?", "(Int) -> Int", "Int range 0 ..= 9"] {
    val ds = parseCheck(head + "impl G for " + target + " { func g(): String = \"x\" }\n")
    assertEqualInt(countDiagCode(ds, "T0268"), 1, target + ": " + diagCodesOf(ds))
    assertEqualInt(countDiagCode(ds, "T0266"), 0, target + " is not an orphan error: " + diagCodesOf(ds))
  }
  val ok = parseCheck(
    head +
      "record R { n: Int }\ntype Age = Int\nimpl G for R { func g(): String = \"r\" }\nimpl G for Age { func g(): String = \"a\" }\n"
  )
  assertEqualInt(countDiagCode(ok, "T0268"), 0, "declared types: " + diagCodesOf(ok))
  val aliased = parseCheck(head + "alias N = Int\nimpl G for N { func g(): String = \"x\" }\n")
  assertEqualInt(countDiagCode(aliased, "T0268"), 1, "through an alias: " + diagCodesOf(aliased))
}

// D1637: the resolver spells a file's own heads in signature types; a sibling file's head there is still T0219.
test "a sibling file's import alias in a parameter type is T0219" {
  val ds = checkPerFile(
    assembleTwo(
      "package App\nimport PkgY as Y\nfunc a(): Int { Y.fromY() }\n",
      "package App\nimport PkgY\nfunc b(x: in Y.Missing): Int { 1 }\n"
    )
  )
  assertEqualInt(countCodeIn(ds, "T0219"), 1, "Y relies on a.l's alias: one T0219")
}

test "a sibling file's renamed import in a parameter type is T0219" {
  val ds = checkPerFile(
    assembleTwo(
      "package App\nimport PkgY.{fromY as g}\nfunc a(): Int { g() }\n",
      "package App\nimport PkgY\nfunc b(x: in g): Int { 1 }\n"
    )
  )
  assertEqualInt(countCodeIn(ds, "T0219"), 1, "g relies on the rename: " + diagCodesOfList(ds))
}

// #10487: type arguments cannot be tested at run time, so a type pattern that would need it is rejected.
test "a type pattern that needs a run-time type argument test is T0269" {
  val head = "package P\ninterface G { func g(self: in Self): String }\ninterface H[T] { func h(self: in Self): T }\nrecord Box[T] { v: T }\nrecord R { n: Int }\nimpl[T] G for Box[T] { func g(): String = \"b\" }\nimpl[T] H[T] for Box[T] { func h(): T = self.v }\nimpl G for R { func g(): String = \"r\" }\n"
  val bad = parseCheck(head + "func f(x: in G): String { match x { case b is Box[String] -> b.v  case _ -> \"\" } }\n")
  assertEqualInt(countDiagCode(bad, "T0269"), 1, "from an interface: " + diagCodesOf(bad))
  val implied = parseCheck(
    head +
      "func f(x: in H[String]): String { match x { case b is Box[String] -> b.v  case _ -> \"\" } }\n"
  )
  assertEqualInt(countDiagCode(implied, "T0269"), 1, "even when the interface implies them: " + diagCodesOf(implied))
  val second = parseCheck(
    head + "func f(x: in G): String { match x { case _ is R or _ is Box[Int] -> \"\"  case _ -> \"\" } }\n"
  )
  assertEqualInt(countDiagCode(second, "T0269"), 1, "in a later alternative: " + diagCodesOf(second))
  val own = parseCheck(head + "func f(x: in Box[String]): String { match x { case b is Box[String] -> b.v } }\n")
  assertEqualInt(countDiagCode(own, "T0269"), 0, "the scrutinee's own type: " + diagCodesOf(own))
  val plain = parseCheck(head + "func f(x: in G): String { match x { case r is R -> \"r\"  case _ -> \"\" } }\n")
  assertEqualInt(countDiagCode(plain, "T0269"), 0, "a type with no arguments: " + diagCodesOf(plain))
  val nullable = parseCheck(
    head + "func f(x: in G?): String { match x { case b is Box[String] -> b.v  case _ -> \"\" } }\n"
  )
  assertEqualInt(countDiagCode(nullable, "T0269"), 1, "a nullable interface: " + diagCodesOf(nullable))
  val ownNullable = parseCheck(
    head +
      "func f(x: in Box[String]?): String { match x { case b is Box[String] -> b.v  case _ -> \"\" } }\n"
  )
  assertEqualInt(countDiagCode(ownNullable, "T0269"), 0, "a nullable of the tested type: " + diagCodesOf(ownNullable))
}

// #10530: a generic alias's parameters are bound in its target and replaced by the arguments written.
test "a generic alias stands for its target with the arguments written (#10530)" {
  val src = "package P\n" + "record Box[T] { v: T }\n" + "alias B[T] = Box[T]\n" + "alias Sw[A, C] = Box[C]\n" +
    "alias Id[T] = T\n" +
    "func f(c: in B[Int]): Int = c.v\n" +
    "func g(c: in Sw[Int, String]): String = c.v\n" +
    "func h(x: in Id[Int]): Int = x\n"
  val ds = parseCheck(src).diagnostics
  assertEqualInt(countCodeIn(ds, "T0010"), 0, "alias parameters are bound")
  assertEqualInt(countCodeIn(ds, "T0043"), 0, "members have the substituted types")
}

test "a generic alias argument is checked against the value (#10530)" {
  val src = "package P\n" + "record Box[T] { v: T }\n" + "alias B[T] = Box[T]\n" + "func main(): Int {\n" +
    "  val x: B[Int] = Box(v = \"s\")\n" +
    "  0\n" +
    "}\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0060"), "B[Int] is Box[Int]")
}

test "a generic alias with the wrong number of arguments is T0270 (#10530)" {
  val src = "package P\n" + "record Box[T] { v: T }\n" + "alias B[T] = Box[T]\n" +
    "func f(c: in B[Int, String]): Unit = ()\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0270"), "one parameter, two arguments")
}

test "a generic alias written with no arguments is T0270 (#10530)" {
  val src = "package P\n" + "record Box[T] { v: T }\n" + "alias B[T] = Box[T]\n" + "func f(c: in B): Unit = ()\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0270"), "one parameter, no arguments")
}

test "a generic alias of a generic alias passes its arguments on (#10530)" {
  val src = "package P\n" + "record Box[T] { v: T }\n" + "alias B[T] = Box[T]\n" + "alias C[T] = B[T]\n" +
    "func f(c: in C[Int]): Int = c.v\n"
  val cr = parseCheck(src)
  assertEqualInt(errorCount(cr), 0, "C[Int] is Box[Int]: " + diagCodesOf(cr))
}

test "a selectively imported generic alias stands for its target (#10530)" {
  val lib = genEachPackage("package Lib\npub record Box[T] { v: T }\npub alias B[T] = Box[T]\n", "Lib")
  val src = "package App\nimport Lib.{B}\nfunc f(c: in B[Int]): Int = c.v\n"
  val ok = checkWithImportedPackages(parse(src).file, lib)
  assertEqualInt(errorCount(ok), 0, "B[Int] is Lib's Box[Int]: " + diagCodesOf(ok))
  val bad = checkWithImportedPackages(
    parse("package App\nimport Lib.{B}\nfunc f(c: in B[Int]): String = c.v\n").file,
    lib
  )
  assertTrue(errorCount(bad) > 0, "the member has the substituted type: " + diagCodesOf(bad))
}

// #10571: a length parameter is rigid inside its body.
func lengthParamSrc(body: in String): String {
  "package P\nfunc three(): array[3, Int] = [1, 2, 3]\nfunc takeN[N: Nat](a: in array[N, Int]): Int = a[0]\nfunc two[K: Nat](a: in array[K, Int], b: in array[K, Int]): Int = 0\n" +
    body
}

test "a number is not a length parameter where the call or a declared type needs one (#10571)" {
  val bad: List[(String, String)] = [("func f[M: Nat](a: in array[M, Int]): Int = takeN[3](a)\n", "T0043"), ("func f[M: Nat](a: in array[M, Int]): Int = two(a, three())\n", "T0043"), ("func f[M: Nat, L: Nat](a: in array[M, Int], b: in array[L, Int]): Int = two(a, b)\n", "T0043"), ("func f[M: Nat](a: in array[M, Int]): Int {\n  val b: array[M, Int] = three()\n  0\n}\n", "T0060"), ("func f[M: Nat](a: inout array[M, Int]): Unit { a = three() }\n", "T0063"), ("func f[M: Nat, L: Nat](a: in array[M, Int], b: in array[L, Int]): array[L, Int] = a\n", "T0070"), ("record V[N: Nat] {\n  var items: array[N, Int]\n\n  func put(): Unit {\n    self.items = three()\n  }\n}\n", "T0063"), ("func f[M: Nat](a: in array[M, Int]): Int = takeN[M + 1](a)\n", "T0160")].toList()
  for c in bad {
    val (body, code) = c
    val cr = parseCheck(lengthParamSrc(body))
    assertTrue(hasDiagCode(cr, code), code + " for " + body + ": " + diagCodesOf(cr))
  }
}

test "a length parameter passed on to a call that binds it is accepted (#10571)" {
  val cr = parseCheck(
    lengthParamSrc(
      "func same[N: Nat](a: in array[N, Int]): array[N, Int] = a\n" +
        "func f[M: Nat](a: in array[M, Int]): Int {\n  var b: array[M, Int] = same(a)\n  b = same(b)\n  takeN[M](b) + two(a, b) + takeN(three())\n}\n"
    )
  )
  assertEqualInt(errorCount(cr), 0, diagCodesOf(cr))
}

test "every use of a `T?` but `??` is T0276 (#10613, #10616)" {
  val head = "package P\nimport Std.Core\n"
  val some = parseCheck(
    "package P\nunion U { case Full(v: Int)\n case Empty }\n" +
      "func f(o: in String?): Unit { match o { case Full(_) -> () case Empty -> () } }\n"
  )
  assertEqualInt(countDiagCode(some, "T0276"), 2, "payload and bare cases: " + diagCodesOf(some))
  val bound = parseCheck(head + "func f(o: in Int?): Int { match o { case Some(v) -> v case _ -> 0 } }\n")
  assertEqualInt(countDiagCode(bound, "T0276"), 1, "a payload binding: " + diagCodesOf(bound))
  val prop = parseCheck(head + "func f(o: in String?): Option[Int] {\n  val s = o?\n  None\n}\n")
  assertEqualInt(countDiagCode(prop, "T0276"), 1, "`?`: " + diagCodesOf(prop))
  val member = parseCheck(head + "func f(o: in String?): Int { o.length }\n")
  assertEqualInt(countDiagCode(member, "T0276"), 1, "a member: " + diagCodesOf(member))
  val call = parseCheck(head + "func f(o: in String?): Bool { o.startsWith(\"a\") }\n")
  assertEqualInt(countDiagCode(call, "T0276"), 1, "a method: " + diagCodesOf(call))
  val eq = parseCheck(head + "func f(o: in String?, p: in String?): Bool { o == p or o != p }\n")
  assertEqualInt(countDiagCode(eq, "T0276"), 2, "equality: " + diagCodesOf(eq))
  val text = parseCheck(
    head + "func f(o: in String?): Unit {\n  println(o)\n  val a = toString(o)\n  val b = o.toString()\n" +
      "  val c = \"x\" + o\n  val d = \"$" +
      "{o}\"\n  var e = \"\"\n  e += o\n}\n"
  )
  assertEqualInt(countDiagCode(text, "T0276"), 6, "text: " + diagCodesOf(text))
  val coalesce = parseCheck(head + "func f(o: in String?): String { o ?? \"d\" }\n")
  assertEqualInt(coalesce.diagnostics.count, 0, "`??` reads it: " + diagCodesOf(coalesce))
}

test "a check numbers its own input, so an unnumbered file gets the records keyed by node (D1708)" {
  val cr = parseCheck(
    "package P\nfunc f(a: in Int): Int {\n  val b = a + 1\n  if b > 0 {\n    b\n  } else {\n    a\n  }\n}\n"
  )
  assertEqualInt(errorCount(cr), 0, diagCodesOf(cr))
  val ids = nodeIdsOf(cr.file)
  assertTrue(ids.count > 0, "the checked file has nodes")
  val seen: Map[Int, Bool] = newMap()
  for id in ids {
    assertTrue(id > 0 and not seen.containsKey(id), "node ids are numbered and unique: " + toString(id))
    if not seen.containsKey(id) {
      seen.add(id, true)
    }
  }
  assertTrue(cr.symbols.exprTypes.count > 0, "expression types are recorded")
}

// A dependency's `import extern` names resolve in its signatures and `impl`s, as
// its `extern type` items do (#10618).
test "a dependency's import extern names resolve in its impl (#10618)" {
  val packages: List[ImportedPackage] = newList()
  packages.add(
    depPackage(
      "package Dep\nimport extern java.io.{File, FilenameFilter}\npub record OnlyTxt { n: Int }\nimpl FilenameFilter for OnlyTxt {\n  func accept(self: in OnlyTxt, dir: in File, name: in String): Bool = true\n}\n"
    )
  )
  val src = "package App\nimport Dep\nfunc g(r: in OnlyTxt): Int = r.n\n"
  val cr = checkWithImportedPackages(parse(src).file, packages)
  assertFalse(hasDiagCode(cr, "T0211"), "the dependency surface resolves its extern imports")
}

// #10656: host generic typing compares type arguments by identity, not by rendered name.
test "typeIdentical tells two same-named types apart (#10656)" {
  val noArgs: List[Type] = newList()
  val a: Type = TyUser(id = SymbolId(id = 1), name = "Item", args = noArgs)
  val b: Type = TyUser(id = SymbolId(id = 2), name = "Item", args = noArgs)
  assertTrue(renderType(a) == renderType(b), "the two render alike")
  assertTrue(typeIdentical(a, a), "a type is itself")
  assertFalse(typeIdentical(a, b), "same name, different symbols")
  assertFalse(typeIdentical(TySlice(element = a), TySlice(element = b)), "element types count")
  val unknown: Type = tyErrorHost()
  assertFalse(typeIdentical(unknown, a), "an unchecked type is no wildcard")
}

// A `Self` inside a slice, tuple or nullable is settled by the declaration, so a parameter default leaving a type open under one
// (an `Absent` for a `Maybe[Self]` element) is recorded at the declared type.
test "a default under a composite naming Self is recorded at the declared type" {
  val cr = parseCheck(
    "package P\nunion Maybe[T] {\n  case Absent\n  case Present(value: T)\n}\nrecord Tree {\n  n: Int\n\n  func f(self: in Tree, pair: (Maybe[Self], Int) = (Absent, 0)): Int {\n    self.n\n  }\n}\n"
  )
  assertEqualInt(errorCount(cr), 0, diagCodesOf(cr))
  var checked = 0
  for item in cr.file.items {
    match item.kind {
      case IRecord(r) -> {
        for m in r.members {
          match m {
            case RMFunc(fn) -> {
              for p in fn.params {
                match p.dflt {
                  case Some(e) -> match mapGet(cr.symbols.exprTypes, e.nodeId) {
                    case Some(t) -> {
                      assertFalse(renderType(t).contains("error"), renderType(t))
                      checked = checked + 1
                    }
                    case None -> assertTrue(false, "the default has no recorded type")
                  }
                  case None -> ()
                }
              }
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  assertEqualInt(checked, 1, "one default")
}

// A method's `where` bounds are in scope in its body and checked where it is called (#10681).
val methodBoundDecls: String = "package P\ninterface Named {\n  func name(self: in Self): String\n}\nrecord Dog { n: String }\nimpl Named for Dog {\n  func name(self: in Dog): String { self.n }\n}\nrecord Cat { n: String }\n"

test "a record method calls a method of its own where bound (#10681)" {
  val cr = parseCheck(
    methodBoundDecls +
      "record Hi {\n  p: String\n\n  func greet[U](self: in Hi, who: in U): String where U: Named {\n    who.name()\n  }\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, diagCodesOf(cr))
}

test "an impl method calls a method of its where bound, written or inherited (#10681)" {
  val iface = "interface Greeter {\n  func greet[U](self: in Self, who: in U): String where U: Named\n}\nrecord Hi { p: String }\n"
  val written = parseCheck(
    methodBoundDecls + iface +
      "impl Greeter for Hi {\n  func greet[U](self: in Hi, who: in U): String where U: Named { who.name() }\n}\n"
  )
  assertEqualInt(diagCount(written), 0, "written: " + diagCodesOf(written))
  val inherited = parseCheck(
    methodBoundDecls + iface +
      "impl Greeter for Hi {\n  func greet[V](self: in Hi, who: in V): String { who.name() }\n}\n"
  )
  assertEqualInt(diagCount(inherited), 0, "inherited, renamed parameter: " + diagCodesOf(inherited))
}

test "a default interface method calls a method of its where bound (#10681)" {
  val cr = parseCheck(
    methodBoundDecls +
      "interface Greeter {\n  func greet[U](self: in Self, who: in U): String where U: Named { who.name() }\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, diagCodesOf(cr))
}

test "an impl method may not add a bound the interface method does not declare (T0281)" {
  val cr = parseCheck(
    methodBoundDecls +
      "interface Greeter {\n  func greet[U](self: in Self, who: in U): String\n}\nrecord Hi { p: String }\nimpl Greeter for Hi {\n  func greet[U](self: in Hi, who: in U): String where U: Named { who.name() }\n}\n"
  )
  assertEqualInt(countDiagCode(cr, "T0281"), 1, diagCodesOf(cr))
}

test "an unknown constraint on a method is T0051, and an unknown parameter is T0050 (#10681)" {
  val cr = parseCheck(
    "package P\nrecord Hi {\n  p: String\n\n  func greet[U](self: in Hi, who: in U): String where U: Nope, Z: Nope { self.p }\n}\n"
  )
  assertTrue(countDiagCode(cr, "T0051") >= 1, diagCodesOf(cr))
  assertEqualInt(countDiagCode(cr, "T0050"), 1, diagCodesOf(cr))
}

test "a method's where bound is checked at a call on the type and through the interface (T0108, #10681)" {
  val iface = "interface Greeter {\n  func greet[U](self: in Self, who: in U): String where U: Named\n}\nrecord Hi { p: String }\nimpl Greeter for Hi {\n  func greet[U](self: in Hi, who: in U): String { who.name() }\n}\n"
  val direct = parseCheck(methodBoundDecls + iface + "func f(): String { Hi(p = \"a\").greet(Cat(n = \"c\")) }\n")
  assertEqualInt(countDiagCode(direct, "T0108"), 1, "on the type: " + diagCodesOf(direct))
  val through = parseCheck(methodBoundDecls + iface + "func f(g: in Greeter): String { g.greet(Cat(n = \"c\")) }\n")
  assertEqualInt(countDiagCode(through, "T0108"), 1, "through the interface: " + diagCodesOf(through))
  val ok = parseCheck(methodBoundDecls + iface + "func f(g: in Greeter): String { g.greet(Dog(n = \"d\")) }\n")
  assertEqualInt(diagCount(ok), 0, diagCodesOf(ok))
}

// An interface's `where` bounds are in scope in its methods' contracts and default bodies (#10707).
test "an interface's where bounds apply to a method contract (#10707)" {
  val cr = parseCheck(
    "package P\ninterface Adder[T] where T: Add + Compare {\n  func sum(self: in Self, a: in T, b: in T): T\n    requires: a + b > a\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, diagCodesOf(cr))
}

test "an interface's where bounds apply to a default method's body (#10707)" {
  val cr = parseCheck(
    "package P\ninterface Adder[T] where T: Add + Compare {\n  func max(self: in Self, a: in T, b: in T): T {\n    if a + b > a { b } else { a }\n  }\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, diagCodesOf(cr))
}

test "an unbounded interface parameter is still T0030 in a contract (#10707)" {
  val cr = parseCheck(
    "package P\ninterface Adder[T] {\n  func sum(self: in Self, a: in T, b: in T): T\n    requires: a + b > a\n}\n"
  )
  assertTrue(hasDiagCode(cr, "T0030"), diagCodesOf(cr))
}

test "an unknown constraint or parameter in an interface's where clause is reported (#10707)" {
  val cr = parseCheck("package P\ninterface I[T] where T: Nope, Z: Add {\n  func f(self: in Self): Int\n}\n")
  assertTrue(hasDiagCode(cr, "T0051"), diagCodesOf(cr))
  assertTrue(hasDiagCode(cr, "T0050"), diagCodesOf(cr))
}

// `Self` in a protected member's signature is the protected type in its body (#10685).
test "a protected member reads the fields of a Self parameter and returns Self (#10685)" {
  val cr = parseCheck(
    "package P\nprotected type Total {\n  var n: Int = 0\n\n  func sum(other: in Self): Int {\n    n + other.n\n  }\n\n  entry absorb(other: in Self): Unit {\n    n = n + other.n\n  }\n\n  func same(): Self {\n    self\n  }\n}\n"
  )
  assertEqualInt(diagCount(cr), 0, diagCodesOf(cr))
}

// `Self` names no type in a field (#10697).
test "Self in a record, union, opaque or protected field is T0282" {
  val cr = parseCheck(
    "package P\nrecord Tree {\n  kids: slice[Self] = []\n}\nunion Node {\n  case Leaf\n  case Branch(next: Self)\n}\nopaque type Box {\n  inner: Self\n}\nprotected type Cell {\n  var next: Self\n}\n"
  )
  assertEqualInt(countDiagCode(cr, "T0282"), 4, diagCodesOf(cr))
}

test "union case argument of the wrong type rejected (#10713)" {
  val src = "package P\nunion U { case A(x: Int) case B }\nfunc f(): Unit { val _ = U.A(\"hello\") }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0104"), "positional: T0104")
  val named = "package P\nunion U { case A(x: Int) case B }\nfunc f(): Unit { val _ = A(x = true) }\n"
  assertTrue(hasDiagCode(parseCheck(named), "T0104"), "bare case, named: T0104")
  val range = "package P\ntype Age = Int range 0 ..= 150\nunion U { case A(x: Age) case B }\nfunc f(): Unit { val _ = U.A(500) }\n"
  assertTrue(hasDiagCode(parseCheck(range), "T0104"), "base literal for a range payload: T0104")
  val genericSrc = "package P\nunion U[T] { case P(a: T, b: T) case N }\nfunc f(): Unit { val _ = U.P(1, \"x\") }\n"
  assertTrue(hasDiagCode(parseCheck(genericSrc), "T0110"), "two arguments for one type parameter: T0110")
}

test "a conflicted union type argument comes from the expected type (#10713)" {
  val decls = "package P\n" + "interface Sh { func a(self: in Self): Int }\n" + "record C { }\nrecord Q { }\n" +
    "impl Sh for C { func a(self: in C): Int = 1 }\n" +
    "impl Sh for Q { func a(self: in Q): Int = 2 }\n" +
    "union U[T] { case P(a: T, b: T) case N }\n"
  val ok = decls + "func f(): Unit { val _: U[Sh] = U.P(C(), Q()) }\n"
  assertTrue(not hasDiagCode(parseCheck(ok), "T0110"), "the expected argument solves it")
  assertTrue(not hasDiagCode(parseCheck(ok), "T0104"), "both flow to the expected argument")
  val bad = decls + "func f(): Unit { val _: U[Long] = U.P(1, \"x\") }\n"
  assertTrue(hasDiagCode(parseCheck(bad), "T0104"), "an argument that does not flow to it: T0104")
}

test "union case with more arguments than fields rejected (#10713)" {
  val src = "package P\nunion U { case A(x: Int) case B }\nfunc f(): Unit { val _ = U.A(1, 2) }\n"
  assertTrue(hasDiagCode(parseCheck(src), "T0104"), "one field, two arguments: T0104")
  val nullary = "package P\nunion U { case A(x: Int) case B }\nfunc f(): Unit { val _ = U.B(3) }\n"
  assertTrue(hasDiagCode(parseCheck(nullary), "T0104"), "nullary case with an argument: T0104")
}

test "union case arguments of the field types are accepted (#10713)" {
  val src = "package P\n" + "union U { case A(x: Double, y: Byte, z: Long) case B }\n" +
    "union G[T] { case One(v: T) case None2 }\n" +
    "union P2[T] { case Two(a: T, b: T) case Zero }\n" +
    "func f(n: in Int): Unit {\n" +
    "  val a = U.A(x = 1.5, y = 7, z = n.toLong())\n" +
    "  val g: G[Long] = G.One(5)\n" +
    "  val h = G.One(\"s\")\n" +
    "  val w: P2[Long] = P2.Two(1, n.toLong())\n" +
    "}\n"
  assertTrue(not hasDiagCode(parseCheck(src), "T0104"), "no T0104 for matching arguments")
  assertTrue(not hasDiagCode(parseCheck(src), "T0110"), "no T0110 for matching arguments")
}
