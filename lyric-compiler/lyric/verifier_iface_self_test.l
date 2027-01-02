//! verifier_iface_self_test.l - the verifier applies the contracts of an imported package read from its
//! interface (docs/70 §10.3, D1181): the precondition is a goal at the call, the postcondition is assumed
//! after it, and a `@proof_required` caller assumes it only of a proven or axiom callee (the Q-TIR-002
//! policy point, `postconditionAssumed`).
@test_module
package Lyric.VerifierIfaceSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator.{synthesizeInvariantCheckers}
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.TypeChecker
import Lyric.Verifier
import Lyric.VerifierIface.{verifierVersion, trustedProof, proofIsStale, calleeTrustOfDecl, resolveProven, ProvenCandidate, OwnFnInfo, CalleeTrust, CTTrusted, CTNothingAssumed, CTUntrusted, postconditionAssumed, crossPackageDiagnostics, mergeCallDiagnostics, callerKeyOf, callerLevelKeys}
import Lyric.Tir
import Lyric.ModeChecker.{VerificationLevel, VLProofRequired, VLRuntimeChecked}

func libSource(): String {
  "@proof_required\npackage Lib\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n  ensures: result >= 0\n  ensures: result == a - b\n{\n  a - b\n}\n\npub func plain(a: Int): Int {\n  a\n}\n"
}

// The interface of `src` as a consumer reads it, decoded with `it`.
func builtInterface(src: in String, it: in DefPathInterner): Iface {
  val res = check(renumberNodeIds(synthesizeInvariantCheckers(parse(src).file)).file)
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIface(res, newList(), targets) {
    case Err(errs) -> {
      assertTrue(false, "the library builds an interface: " + toString(errs.count))
      Iface(
        header = IfHeader(
          formatVersion = ifaceFormatVersion,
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
    case Ok(i) -> {
      // As a consumer reads it: through the bytes, with an interner of its own.
      match encodeIface(i, res.symbols.interner) {
        case Err(e) -> {
          assertTrue(false, e)
          i
        }
        case Ok(bytes) -> match decodeIface(bytes, it) { case Ok(back) -> back; case Err(e) -> { assertTrue(false, e); i } }
      }
    }
  }
}

func withProof(i: in Iface, proof: in IfProof): Iface {
  val ds: List[IfDecl] = newList()
  for d in i.decls {
    ds.add(d.copy(proof = proof))
  }
  Iface(header = i.header, decls = ds, reexports = i.reexports)
}

func scopeOf(i: in Iface, it: in DefPathInterner): PackageScope {
  val noSiblings: List[String] = newList()
  withImportScope(packageScopeOf(noSiblings), importScopeWithInterface(emptyImportScope(), i, it))
}

func proveWith(i: in Iface, it: in DefPathInterner, header: in String, body: in String): ProofSummary {
  proveSourceInScope(header + "package U\nimport Lib\n" + body, false, scopeOf(i, it))
}

func caller(call: in String): String {
  "func f(x: in Int): Int\n  requires: x >= 3\n  ensures: result >= 1\n{\n  " + call + "\n}\n"
}

test "the contract of an imported function is read from its interface" {
  val it = newDefPathInterner()
  val i = builtInterface(libSource(), it)
  val ic = importScopeWithInterface(emptyImportScope(), i, it).interfaces[0]
  assertEqualInt(ic.callees.count, 1, "only a function with a contract is applied")
  assertEqual(ic.callees[0].name, "sub", "its name is the declaration's, without the signature key")
  assertEqualInt(ic.callees[0].contracts.count, 3, "one requires and two ensures")
  assertEqualInt(ic.functions.count, 2, "both functions count towards a bare name")
}

test "the policy: a caller that is not proof-required assumes every postcondition, a proof-required one only of a proven or axiom callee" {
  assertTrue(postconditionAssumed(false, IfRuntimeChecked, IfPNone), "a runtime-checked caller assumes any callee's")
  assertTrue(
    postconditionAssumed(true, IfRuntimeChecked, IfPProven(verifier = verifierVersion(), goalHash = "h")),
    "proven"
  )
  assertTrue(postconditionAssumed(true, IfRuntimeChecked, IfPAxiom), "axiom")
  assertTrue(postconditionAssumed(true, IfAxiom, IfPNone), "an axiom level")
  assertFalse(
    postconditionAssumed(true, IfRuntimeChecked, IfPNone),
    "a runtime-checked callee is not assumed (Q-TIR-002)"
  )
  assertFalse(postconditionAssumed(true, IfProofRequired, IfPNone), "an unproven proof-required callee is not assumed")
}

test "the precondition of an imported function is a goal at the call" {
  val it = newDefPathInterner()
  val i = builtInterface(libSource(), it)
  val ok = proveWith(i, it, "@proof_required\n", "func g(x: in Int): Int\n  requires: x >= 7\n{\n  Lib.sub(x, 2)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0, "goals are generated")
  assertTrue(not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func g(): Int {\n  Lib.sub(1, 5)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition fails at the call")
}

test "a proof-required caller assumes the postcondition of a proven callee only" {
  val it = newDefPathInterner()
  val unproven = builtInterface(libSource(), it)
  val withheld = proveWith(unproven, it, "@proof_required\n", caller("Lib.sub(x, 2)"))
  assertTrue(
    summaryHasFailure(withheld),
    "an unproven callee's ensures is not assumed, so the caller's ensures is not proved"
  )
  val proven = withProof(unproven, IfPProven(verifier = verifierVersion(), goalHash = "00"))
  val assumed = proveWith(proven, it, "@proof_required\n", caller("Lib.sub(x, 2)"))
  assertTrue(
    not summaryHasErrorDiag(assumed) and not summaryHasFailure(assumed),
    "a proven callee's ensures is assumed"
  )
  val axiom = withProof(unproven, IfPAxiom)
  val trusted = proveWith(axiom, it, "@proof_required\n", caller("Lib.sub(x, 2)"))
  assertTrue(not summaryHasErrorDiag(trusted) and not summaryHasFailure(trusted), "an axiom's ensures is assumed")
}

test "the precondition is a goal whatever the callee's status" {
  val it = newDefPathInterner()
  val unproven = builtInterface(libSource(), it)
  val s = proveWith(unproven, it, "@proof_required\n", "func g(): Int {\n  Lib.sub(1, 5)\n}\n")
  assertTrue(summaryHasCounterexample(s), "an unproven callee's requires is still checked")
}

test "a package read from its interface is not resolved for bare patterns" {
  val it = newDefPathInterner()
  val i = builtInterface(libSource(), it)
  val sc = importScopeWithInterface(emptyImportScope(), i, it)
  assertEqualInt(sc.packages.count, 0, "no package is claimed resolved")
  assertEqualInt(sc.interfaces.count, 1, "the interface is recorded")
  val again = importScopeWithInterface(sc, i, it)
  assertEqualInt(again.interfaces.count, 1, "a package is added once")
}

test "an interface whose contract is incomplete applies nothing" {
  val it = newDefPathInterner()
  val i = builtInterface(libSource(), it)
  val ds: List[IfDecl] = newList()
  for d in i.decls {
    match d.contracts {
      case Some(c) -> ds.add(d.copy(contracts = Some(value = c.copy(complete = false))))
      case None -> ds.add(d)
    }
  }
  val broken = Iface(header = i.header, decls = ds, reexports = i.reexports)
  assertEqualInt(
    importScopeWithInterface(emptyImportScope(), broken, it).interfaces[0].callees.count,
    0,
    "an unknown precondition is never absent"
  )
}

func rtLibSource(): String {
  "package Lib\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n  ensures: result >= 0\n{\n  a - b\n}\n\n@pure\npub func twice(a: Int): Int {\n  a + a\n}\n\n@axiom\npub func trusted(a: Int): Int\n  ensures: result == a\n"
}

func summaryHasErrorCode(s: in ProofSummary, code: in String): Bool {
  for d in s.diagnostics.toArray() {
    if d.code == code {
      return true
    }
  }
  false
}

func v0002Count(s: in ProofSummary): Int {
  var n = 0
  for d in s.diagnostics.toArray() {
    if d.code == "V0002" {
      n = n + 1
    }
  }
  n
}

func proveCaller(i: in Iface, it: in DefPathInterner, imp: in String, body: in String): ProofSummary {
  proveSourceInScope("@proof_required\npackage U\n" + imp + "\n" + body, false, scopeOf(i, it))
}

test "a proof-required caller may not call a runtime-checked function of an imported package (V0002)" {
  val it = newDefPathInterner()
  val i = builtInterface(rtLibSource(), it)
  val s = proveCaller(i, it, "import Lib", "func f(x: in Int): Int {\n  Lib.sub(x, 1)\n}\n")
  assertEqualInt(v0002Count(s), 1, "the call is refused")
  assertTrue(summaryHasErrorCode(s, "V0002"), "as V0002")
}

test "the rule is per function: an axiom and a pure function of the same runtime-checked package are callable" {
  val it = newDefPathInterner()
  val i = builtInterface(rtLibSource(), it)
  val ax = proveCaller(i, it, "import Lib", "func f(x: in Int): Int\n  ensures: result == x\n{\n  Lib.trusted(x)\n}\n")
  assertEqualInt(v0002Count(ax), 0, "an axiom function is admitted")
  val pure = proveCaller(i, it, "import Lib", "func f(x: in Int): Int {\n  Lib.twice(x)\n}\n")
  assertEqualInt(v0002Count(pure), 0, "a pure function is admitted")
  assertFalse(summaryHasErrorCode(ax, "V0001"), "the import offers something callable")
}

test "an alias and a selector name the same callee" {
  val it = newDefPathInterner()
  val i = builtInterface(rtLibSource(), it)
  val aliased = proveCaller(i, it, "import Lib as L", "func f(x: in Int): Int {\n  L.sub(x, 1)\n}\n")
  assertEqualInt(v0002Count(aliased), 1, "through an alias")
  val bare = proveCaller(i, it, "import Lib.{sub}", "func f(x: in Int): Int {\n  sub(x, 1)\n}\n")
  assertEqualInt(v0002Count(bare), 1, "through a selector")
  val renamed = proveCaller(i, it, "import Lib.{sub as minus}", "func f(x: in Int): Int {\n  minus(x, 1)\n}\n")
  assertEqualInt(v0002Count(renamed), 1, "through a renamed selector")
}

test "V0001: a proof-required package imports nothing that offers it a callable function" {
  val it = newDefPathInterner()
  val onlyRuntime = builtInterface("package Lib\n\npub func a(x: Int): Int {\n  x\n}\n", it)
  val s = proveCaller(onlyRuntime, it, "import Lib", "func f(x: in Int): Int {\n  x\n}\n")
  assertTrue(summaryHasErrorCode(s, "V0001"), "no callable function")
  val offers = builtInterface(rtLibSource(), it)
  assertFalse(
    summaryHasErrorCode(proveCaller(offers, it, "import Lib", "func f(x: in Int): Int {\n  x\n}\n"), "V0001"),
    "an axiom function is offered"
  )
}

// ── Calls through the typed IR (D1185, D1178) ────────────────────────────────
func emptyBytes(): slice[Byte] {
  val none: List[Byte] = newList()
  none.toArray()
}

func builtBytes(src: in String): slice[Byte] {
  val res = check(renumberNodeIds(parse(src).file).file)
  val targets: List[String] = newList()
  targets.add("dotnet")
  match buildIface(res, newList(), targets) {
    case Err(_) -> {
      assertTrue(false, "the library builds an interface")
      emptyBytes()
    }
    case Ok(i) -> match encodeIface(i, res.symbols.interner) {
      case Ok(bytes) -> bytes
      case Err(e) -> {
        assertTrue(false, e)
        emptyBytes()
      }
    }
  }
}

func ifaceMap(bytes: in slice[Byte]): Map[String, slice[Byte]] {
  val m: Map[String, slice[Byte]] = newMap()
  m.add("Lib", bytes)
  m
}

func keyWithPrefix(bytes: in slice[Byte], prefix: in String): String {
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(i) -> {
      for d in i.decls {
        val k = defPathKey(d.path)
        if k.startsWith(prefix) {
          return k
        }
      }
      ""
    }
    case Err(_) -> ""
  }
}

func atPos(file: in Int, line: in Int, col: in Int): Span {
  val p = Position(offset = line * 100 + col, line = line, column = col, fileId = file)
  Span(startPos = p, endPos = p)
}

/// A function `U::<name>` whose body is the expression `body`, at `at`.
func fnWithBody(it: in DefPathInterner, name: in String, body: in TExpr, at: in Span): TFnDecl {
  TFnDecl(
    sym = internDefPathKey(it, "U::" + name),
    typeParams = newList(),
    params = newList(),
    ret = tyUnit(),
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(value = body),
    span = at
  )
}

/// A caller function `U::<name>` whose body is one call of `callee`.
func callerOf(it: in DefPathInterner, name: in String, callee: Callee, at: in Span): TFnDecl {
  fnWithBody(
    it,
    name,
    TExpr(id = NodeId(id = 1), ty = tyUnit(), span = at, kind = XCall(callee = callee, args = newList())),
    at
  )
}

func countCode(ds: in List[Diagnostic], code: in String): Int {
  var n = 0
  for d in ds {
    if d.code == code {
      n = n + 1
    }
  }
  n
}

func levelsOf(keys: in List[String]): Map[String, VerificationLevel] {
  val m: Map[String, VerificationLevel] = newMap()
  for k in keys {
    m.add(k, VLProofRequired)
  }
  m
}

test "a call through an interface method of a runtime-checked package is refused (V0002)" {
  val bytes = builtBytes("package Lib\n\npub interface Shape {\n  func area(self: in Self): Int\n}\n")
  val method = keyWithPrefix(bytes, "Lib::Shape::area(")
  assertTrue(method != "", "the interface method is declared")
  val it = newDefPathInterner()
  val iface = internDefPathKey(it, "Lib::Shape")
  val callee = Interface(
    iface = iface,
    ifaceArgs = newList(),
    method = internDefPathKey(it, method),
    typeArgs = newList()
  )
  val funcs: List[TFnDecl] = newList()
  funcs.add(callerOf(it, "f(Int)", callee, atPos(0, 4, 3)))
  val diags = crossPackageDiagnostics(funcs, "U", it, ifaceMap(bytes), levelsOf(newList()), VLProofRequired)
  assertEqualInt(countCode(diags, "V0002"), 1, "the dispatch is refused")
  assertTrue(diags[0].message.contains("area"), "it names the method")
}

test "an interface that cannot be read is W0043 and its callee is not checked" {
  val bytes = builtBytes("package Lib\n\npub func sub(a: Int, b: Int): Int {\n  a - b\n}\n")
  val key = keyWithPrefix(bytes, "Lib::sub(")
  val it = newDefPathInterner()
  val funcs: List[TFnDecl] = newList()
  funcs.add(callerOf(it, "f(Int)", Direct(sym = internDefPathKey(it, key), typeArgs = newList()), atPos(0, 4, 3)))
  val broken = ifaceMap(bytes.slice(0, 3))
  val diags = crossPackageDiagnostics(funcs, "U", it, broken, levelsOf(newList()), VLProofRequired)
  assertEqualInt(countCode(diags, "W0043"), 1, "the unreadable interface is a warning")
  assertEqualInt(countCode(diags, "V0002"), 0, "and nothing is judged against it")
}

test "the caller's level is its own: two overloads of one name are keyed apart (D1178)" {
  val bytes = builtBytes("package Lib\n\npub func sub(a: Int, b: Int): Int {\n  a - b\n}\n")
  val key = keyWithPrefix(bytes, "Lib::sub(")
  val it = newDefPathInterner()
  val callee = Direct(sym = internDefPathKey(it, key), typeArgs = newList())
  val funcs: List[TFnDecl] = newList()
  funcs.add(callerOf(it, "f(Int)", callee, atPos(0, 4, 3)))
  funcs.add(callerOf(it, "f(String)", callee, atPos(0, 9, 3)))
  val only: List[String] = newList()
  only.add("U::f(Int)")
  val diags = crossPackageDiagnostics(funcs, "U", it, ifaceMap(bytes), levelsOf(only), VLRuntimeChecked)
  assertEqualInt(countCode(diags, "V0002"), 1, "only the proof-required overload is judged")
  assertEqualInt(diags[0].span.startPos.line, 4, "the one at line 4")
}

test "callerKeyOf names a function and a method of a type as the resolver does" {
  val pr = parse("package U\n\nfunc f(x: in Int): Int {\n  x\n}\n\nfunc f(x: in String, y: in Int): String {\n  x\n}\n")
  var keys: List[String] = newList()
  for it in pr.file.items {
    match it.kind {
      case IFunc(fn) -> keys.add(callerKeyOf("U", fn))
      case _ -> ()
    }
  }
  assertEqualInt(keys.count, 2, "two functions")
  assertTrue(keys[0] != keys[1], "the overloads have their own keys")
  assertTrue(keys[0].startsWith("U::f("), "a package function")
}

test "a typed-IR refusal at the position of a mode-check refusal is dropped only in the same file (D1178)" {
  val modeDiags: List[Diagnostic] = newList()
  modeDiags.add(errorDiagnostic("V0002", "name-based", atPos(0, 4, 3)))
  val tirDiags: List[Diagnostic] = newList()
  tirDiags.add(errorDiagnostic("V0002", "same file", atPos(0, 4, 3)))
  tirDiags.add(errorDiagnostic("V0002", "other file, same line and column", atPos(1, 4, 3)))
  tirDiags.add(errorDiagnostic("V0002", "elsewhere", atPos(0, 9, 3)))
  val merged = mergeCallDiagnostics(modeDiags, tirDiags)
  assertEqualInt(merged.count, 3, "the duplicate in the same file is dropped")
  assertEqual(merged[0].message, "name-based", "the mode check's first")
  assertEqual(merged[1].message, "other file, same line and column", "a position in another file is a different call")
  assertEqual(merged[2].message, "elsewhere", "and another position")
}

/// A function `U::<name>` whose body reads the declaration at `key` as a value.
func globalOf(it: in DefPathInterner, name: in String, key: in String, at: in Span): TFnDecl {
  fnWithBody(
    it,
    name,
    TExpr(
      id = NodeId(id = 1),
      ty = tyUnit(),
      span = at,
      kind = XGlobal(sym = internDefPathKey(it, key), typeArgs = newList())
    ),
    at
  )
}

test "a function of a runtime-checked package used as a value is refused like a call of it (D1179)" {
  val bytes = builtBytes("package Lib\n\npub func sub(a: Int, b: Int): Int {\n  a - b\n}\n\npub val limit: Int = 3\n")
  val fnKey = keyWithPrefix(bytes, "Lib::sub(")
  val valKey = keyWithPrefix(bytes, "Lib::limit")
  assertTrue(fnKey != "" and valKey != "", "both are declared")
  val it = newDefPathInterner()
  val funcs: List[TFnDecl] = newList()
  funcs.add(globalOf(it, "f(Int)", fnKey, atPos(0, 4, 3)))
  val diags = crossPackageDiagnostics(funcs, "U", it, ifaceMap(bytes), levelsOf(newList()), VLProofRequired)
  assertEqualInt(countCode(diags, "V0002"), 1, "the value is refused")
  assertTrue(diags[0].message.contains("through a function value"), "and says why")
  val values: List[TFnDecl] = newList()
  values.add(globalOf(it, "g(Int)", valKey, atPos(0, 6, 3)))
  assertEqualInt(
    crossPackageDiagnostics(values, "U", it, ifaceMap(bytes), levelsOf(newList()), VLProofRequired).count,
    0,
    "a val of the package is not a function"
  )
}

test "an axiom or pure function of another package may be used as a value (D1179)" {
  val bytes = builtBytes(
    "package Lib\n\n@axiom\npub func trusted(a: Int): Int {\n  a\n}\n\n@pure\npub func twice(a: Int): Int {\n  a + a\n}\n"
  )
  val it = newDefPathInterner()
  val funcs: List[TFnDecl] = newList()
  funcs.add(globalOf(it, "f(Int)", keyWithPrefix(bytes, "Lib::trusted("), atPos(0, 4, 3)))
  funcs.add(globalOf(it, "g(Int)", keyWithPrefix(bytes, "Lib::twice("), atPos(0, 8, 3)))
  val diags = crossPackageDiagnostics(funcs, "U", it, ifaceMap(bytes), levelsOf(newList()), VLProofRequired)
  assertEqualInt(countCode(diags, "V0002"), 0, "both are callable from a proof-required function")
}

test "callerKeyOf names a dotted function as a method of its type (D1178)" {
  val pr = parse("package U\n\nrecord Box {\n  n: Int\n}\n\nfunc Box.get(self: in Box): Int {\n  self.n\n}\n")
  var key = ""
  for it in pr.file.items {
    match it.kind {
      case IFunc(fn) -> {
        key = callerKeyOf("U", fn)
      }
      case _ -> ()
    }
  }
  assertTrue(key.startsWith("U::Box::get!fn("), "a member of Box with the dot-named mark: " + key)
}

test "a dot-named function's level is filed under the checker's key as well as the resolver's" {
  val pr = parse(
    "package U\n\nrecord Box {\n  n: Int\n}\n\nfunc Box.get(self: in Box): Int {\n  self.n\n}\n\nfunc f(): Int {\n  1\n}\n"
  )
  for it in pr.file.items {
    match it.kind {
      case IFunc(fn) -> {
        val keys = callerLevelKeys("U", fn)
        if fn.name == "f" {
          assertEqualInt(keys.count, 1, "one key for a plain function")
        } else {
          assertEqualInt(keys.count, 2, "both keys for a dot-named function")
          assertTrue(keys[0].startsWith("U::Box::get!fn("), keys[0])
          assertTrue(keys[1].startsWith("U::Box.get("), keys[1])
        }
      }
      case _ -> ()
    }
  }
}

test "a dot-named function of another package is judged like any function (#10338)" {
  val bytes = builtBytes(
    "package Lib\n\npub record Box {\n  n: Int\n}\n\npub func Box.get(self: in Box): Int {\n  self.n\n}\n"
  )
  val marked = keyWithPrefix(bytes, "Lib::Box::get!fn(")
  // The key the checker gives the callee.
  val checkers = Str.replace(Str.replace(marked, "::get!fn(", ".get("), "!fn", "")
  val it = newDefPathInterner()
  val callee = Direct(sym = internDefPathKey(it, checkers), typeArgs = newList())
  val funcs: List[TFnDecl] = newList()
  funcs.add(callerOf(it, "f(Int)", callee, atPos(0, 4, 3)))
  val diags = crossPackageDiagnostics(funcs, "U", it, ifaceMap(bytes), levelsOf(newList()), VLProofRequired)
  assertEqualInt(countCode(diags, "V0002"), 1, "the runtime-checked callee is refused under " + checkers)
}

test "a Proven recorded at another verifier version is not a proof (D1188)" {
  val other = IfPProven(verifier = "lyric-verifier/0", goalHash = "h")
  assertTrue(proofIsStale(other), "stale")
  assertFalse(proofIsStale(IfPProven(verifier = verifierVersion(), goalHash = "h")), "current")
  assertFalse(
    postconditionAssumed(true, IfProofRequired, other),
    "a stale Proven assumes nothing for a proof-required caller"
  )
  assertTrue(
    postconditionAssumed(false, IfProofRequired, other),
    "a caller that is not proof-required still assumes it"
  )
  match trustedProof(other) {
    case IfPNone -> ()
    case _ -> assertTrue(false, "read as not proven")
  }
}

func cand(key: in String, hash: in String, calls: in List[String]): ProvenCandidate {
  ProvenCandidate(key = key, goalHash = hash, calls = calls)
}

func noImports(k: in String): Option[CalleeTrust] {
  None
}

func ownInfo(): Map[String, OwnFnInfo] {
  val m: Map[String, OwnFnInfo] = newMap()
  m.add("a", OwnFnInfo(assumesPost = true, isAxiom = false))
  m.add("b", OwnFnInfo(assumesPost = true, isAxiom = false))
  m.add("c", OwnFnInfo(assumesPost = false, isAxiom = false))
  m.add("ax", OwnFnInfo(assumesPost = true, isAxiom = true))
  m
}

func proofHash(m: in Map[String, IfProof], k: in String): String {
  match mapGet(m, k) {
    case Some(IfPProven(_, h)) -> h
    case _ -> ""
  }
}

test "a function is Proven when its goals discharge and each callee it assumes is Proven or an axiom (D1187)" {
  val cs: List[ProvenCandidate] = newList()
  cs.add(cand("a", "ha", ["b", "ax", "c"]))
  cs.add(cand("b", "hb", newList()))
  val r = resolveProven(cs, ownInfo(), noImports)
  assertTrue(proofHash(r, "a") != "", "a is proven")
  assertTrue(proofHash(r, "b") != "", "b is proven")
}

test "a caller of a callee that is not proven is not proven, transitively (D1187)" {
  val cs: List[ProvenCandidate] = newList()
  cs.add(cand("a", "ha", ["b"]))
  cs.add(cand("c", "hc", ["a"]))
  val r = resolveProven(cs, ownInfo(), noImports)
  assertEqual(proofHash(r, "a"), "", "b is not a candidate, so a is not proven")
  assertEqual(
    proofHash(r, "c"),
    "",
    "c calls a, which is dropped; c assumes nothing of a only if a has no postcondition"
  )
}

test "a callee with no postcondition needs no proof, and recursion is allowed (D1187)" {
  val cs: List[ProvenCandidate] = newList()
  cs.add(cand("a", "ha", ["a", "c"]))
  val r = resolveProven(cs, ownInfo(), noImports)
  assertTrue(proofHash(r, "a") != "", "a calls itself and a callee that assumes nothing")
}

test "the goal hash covers the callees' goals, so a changed callee invalidates its caller (D1187)" {
  val one: List[ProvenCandidate] = newList()
  one.add(cand("a", "ha", ["b"]))
  one.add(cand("b", "hb", newList()))
  val two: List[ProvenCandidate] = newList()
  two.add(cand("a", "ha", ["b"]))
  two.add(cand("b", "hb2", newList()))
  val r1 = resolveProven(one, ownInfo(), noImports)
  val r2 = resolveProven(two, ownInfo(), noImports)
  assertTrue(proofHash(r1, "a") != proofHash(r2, "a"), "a's hash moves with b's goals")
  assertTrue(proofHash(r1, "a") != proofHash(r1, "b"), "different functions, different hashes")
}

func importedTrust(k: in String): Option[CalleeTrust] {
  if k == "Lib::f" {
    Some(value = CTTrusted(hash = "lf"))
  } else if k == "Lib::g" {
    Some(value = CTUntrusted)
  } else {
    Some(value = CTNothingAssumed)
  }
}

func importedTrustChanged(k: in String): Option[CalleeTrust] {
  if k == "Lib::f" {
    Some(value = CTTrusted(hash = "lf2"))
  } else {
    importedTrust(k)
  }
}

test "an imported callee must be Proven or an axiom, and its hash is part of the caller's (D1187, D1188)" {
  val trusted: List[ProvenCandidate] = newList()
  trusted.add(cand("a", "ha", ["Lib::f"]))
  val untrusted: List[ProvenCandidate] = newList()
  untrusted.add(cand("a", "ha", ["Lib::g"]))
  val nothing: List[ProvenCandidate] = newList()
  nothing.add(cand("a", "ha", ["Lib::h"]))
  assertTrue(proofHash(resolveProven(trusted, ownInfo(), importedTrust), "a") != "", "a Proven callee")
  assertEqual(proofHash(resolveProven(untrusted, ownInfo(), importedTrust), "a"), "", "an unproven callee")
  assertTrue(proofHash(resolveProven(nothing, ownInfo(), importedTrust), "a") != "", "a callee that assumes nothing")
  assertTrue(
    proofHash(resolveProven(trusted, ownInfo(), importedTrust), "a") !=
      proofHash(resolveProven(trusted, ownInfo(), importedTrustChanged), "a"),
    "the imported callee's hash changed"
  )
}

test "a direct call of a function of another package is reported once, not also as a value (D1179)" {
  val bytes = builtBytes("package Lib\n\npub func sub(a: Int, b: Int): Int {\n  a - b\n}\n")
  val fnKey = keyWithPrefix(bytes, "Lib::sub(")
  assertTrue(fnKey != "", "the function is declared")
  val it = newDefPathInterner()
  val funcs: List[TFnDecl] = newList()
  funcs.add(callerOf(it, "f(Int)", Direct(sym = internDefPathKey(it, fnKey), typeArgs = newList()), atPos(0, 4, 3)))
  val diags = crossPackageDiagnostics(funcs, "U", it, ifaceMap(bytes), levelsOf(newList()), VLProofRequired)
  assertEqualInt(countCode(diags, "V0002"), 1, "one refusal for one call")
  assertFalse(diags[0].message.contains("through a function value"), "and it is the call's, not a value's")
}

// A call whose precondition the verifier cannot apply fails closed (V0033) instead of being proved
// with no goal at all (#10383).
func opaquePreLib(): String {
  "@proof_required\npackage Lib\n\npub func bump(x: inout Int): Int\n  requires: x > 0\n{\n  x\n}\n\n" +
    "pub func over(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\n" +
    "pub func over(a: Int, b: Int): Int\n  requires: a > 0\n{\n  b\n}\n\n" +
    "pub record R {\n  v: Int\n}\n\n" +
    "pub func ofRec(r: R): Int\n  requires: r.v > 0\n{\n  r.v\n}\n\n" +
    "pub func R.dot(self: in R, k: Int): Int\n  requires: k > 0\n{\n  k\n}\n"
}

func refusesPre(s: in ProofSummary): Bool {
  summaryHasErrorCode(s, "V0033")
}

test "a call of an imported function the verifier cannot apply fails closed, never silently (#10383)" {
  val it = newDefPathInterner()
  val i = builtInterface(opaquePreLib(), it)
  val calls: List[String] = newList()
  calls.add("func f(): Int {\n  Lib.ofRec(R(v = -1))\n}\n")
  calls.add("func f(r: in R): Int {\n  r.dot(-1)\n}\n")
  calls.add("func f(r: in R): Int {\n  Lib.R.dot(r, -1)\n}\n")
  for c in calls {
    assertTrue(refusesPre(proveWith(i, it, "@proof_required\n", c)), "V0033 for:\n" + c)
  }
  // An `inout` argument is modelled, so the precondition of `bump` is a goal.
  val inoutCall = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  var y = -1\n  Lib.bump(y)\n}\n")
  assertTrue(summaryHasCounterexample(inoutCall), "the precondition fails for Lib.bump")
  // The argument count picks the overload, so these carry its precondition goal.
  for c in listOf2("Lib.over(-1)", "over(-1)") {
    val s = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  " + c + "\n}\n")
    assertTrue(summaryHasCounterexample(s), "the precondition fails for " + c)
  }
}

test "a selector rename of such a function fails closed too (#10383)" {
  val it = newDefPathInterner()
  val i = builtInterface(opaquePreLib(), it)
  val s = proveCaller(i, it, "import Lib.{ofRec as g}", "func f(r: in R): Int {\n  g(r)\n}\n")
  assertTrue(refusesPre(s), "V0033 for the renamed call")
}

test "a call of a function with a requires: in another file of the package has its precondition goal (#10383)" {
  val sib = "@proof_required\npackage U\n\npub func sib(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\n" +
    "func hidden(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\n" +
    "record R {\n  v: Int\n}\n\nfunc readIt(r: R): Int\n  requires: r.v > 0\n{\n  r.v\n}\n"
  val sources: List[String] = newList()
  sources.add(sib)
  val sc = scopeOfSources(sources, "U")
  for call in listOf2("sib(-1)", "hidden(-1)") {
    val s = proveSourceInScope("@proof_required\npackage U\nfunc f(): Int {\n  " + call + "\n}\n", false, sc)
    var seen = ""
    for d in s.diagnostics.toArray() {
      seen = seen + d.code + " " + d.message + "\n"
    }
    assertTrue(summaryHasCounterexample(s), "the sibling's requires is a goal: " + call + "\n" + seen)
  }
  val bad = proveSourceInScope("@proof_required\npackage U\nfunc f(r: in R): Int {\n  readIt(r)\n}\n", false, sc)
  assertTrue(summaryHasCounterexample(bad), "a record parameter's precondition is a goal")
}

func listOf2(a: in String, b: in String): List[String] {
  val xs: List[String] = newList()
  xs.add(a)
  xs.add(b)
  xs
}

test "a call of a Std.Core function with a requires: the verifier does not model fails closed (#10383)" {
  val core = "package Std.Core\n\npub func pick(n: Int): Int\n  requires: n > 0\n{\n  n\n}\n"
  val sources: List[String] = newList()
  sources.add(core)
  val sc = withImportScope(packageScopeOf(newList()), importScopeWithPackage(emptyImportScope(), "Std.Core", sources))
  val s = proveSourceInScope("@proof_required\npackage U\nimport Std.Core\nfunc f(): Int {\n  pick(-1)\n}\n", false, sc)
  assertTrue(refusesPre(s), "V0033 for the Std.Core call")
}

test "a literal default of an imported function is applied when the argument is omitted (#10383)" {
  val it = newDefPathInterner()
  val lib = "@proof_required\npackage Lib\n\npub func step(a: Int, by: Int = 2): Int\n  requires: a >= by\n  ensures: result >= 0\n{\n  a - by\n}\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(i, it, "@proof_required\n", "func f(x: in Int): Int\n  requires: x >= 3\n{\n  Lib.step(x)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  Lib.step(1)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the default 2 is substituted, so 1 >= 2 fails")
}

test "a default the verifier cannot substitute still fails closed (#10383)" {
  val it = newDefPathInterner()
  val lib = "@proof_required\npackage Lib\n\nval base: Int = 5\n\npub func step(a: Int, by: Int = base): Int\n  requires: a >= by\n{\n  a - by\n}\n"
  val s = proveWith(builtInterface(lib, it), it, "@proof_required\n", "func f(): Int {\n  Lib.step(9)\n}\n")
  assertTrue(refusesPre(s), "V0033 when a non-literal default is omitted")
}

test "an imported overload is applied when the argument count picks it (#10383)" {
  val it = newDefPathInterner()
  val lib = "@proof_required\npackage Lib\n\npub func over(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\npub func over(a: Int, b: Int): Int\n  requires: b > 0\n{\n  b\n}\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  val _ = Lib.over(1)\n  over(0, 1)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  over(1, 0)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the two-argument precondition is applied")
}

test "imported overloads one argument count cannot tell apart fail closed (#10383)" {
  val it = newDefPathInterner()
  val lib = "@proof_required\npackage Lib\n\npub func over(a: Int): Int\n  requires: a > 0\n{\n  a\n}\n\npub func over(a: Bool): Int\n  requires: a\n{\n  1\n}\n"
  val s = proveWith(builtInterface(lib, it), it, "@proof_required\n", "func f(): Int {\n  over(1)\n}\n")
  assertTrue(refusesPre(s) or summaryHasErrorDiag(s), "V0033 for the unresolved overload")
}

test "the precondition of an imported inout or out function is checked, and the argument changes (#10383)" {
  val it = newDefPathInterner()
  val lib = "@proof_required\npackage Lib\n\npub func inc(x: inout Int): Int\n  requires: x >= 0\n  requires: x < 100\n  ensures: x == old(x) + 1\n{\n  x = x + 1\n  x\n}\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  var y = 1\n  val _ = Lib.inc(y)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  var y = -1\n  val _ = Lib.inc(y)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition fails")
  // The library is not proven, so its postcondition is not assumed; the argument still changes.
  val stale = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  var y = 1\n  val _ = Lib.inc(y)\n  assert(y == 1)\n}\n"
  )
  assertTrue(summaryHasCounterexample(stale), "the old value is gone after the call")
}

test "an imported Unit function's contract is applied (#10383)" {
  val it = newDefPathInterner()
  val lib = "@axiom\npackage Lib\n\npub func reset(x: out Int): Unit\n  ensures: x == 0\n\npub func take(a: Int): Unit\n  requires: a > 0\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  var y = 7\n  Lib.reset(y)\n  assert(y == 0)\n  Lib.take(1)\n}\n"
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  Lib.take(0)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition fails")
}

test "a negative default of an imported function is applied when the argument is omitted (#10383)" {
  val it = newDefPathInterner()
  val lib = "@proof_required\npackage Lib\n\npub func step(a: Int, by: Int = -2): Int\n  requires: a >= by\n{\n  a\n}\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  Lib.step(-2)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Int {\n  Lib.step(-3)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the default -2 is substituted")
}

test "an imported inout Unit function's contract is applied (#10383)" {
  val it = newDefPathInterner()
  val lib = "@axiom\npackage Lib\n\npub func bump(x: inout Int): Unit\n  requires: x > 0\n  ensures: x > 1\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  var y = 1\n  Lib.bump(y)\n  assert(y > 1)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  var y = 0\n  Lib.bump(y)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition fails")
  val stale = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  var y = 1\n  Lib.bump(y)\n  assert(y == 1)\n}\n"
  )
  assertTrue(summaryHasCounterexample(stale), "the old value of an inout argument is not kept")
}

test "a Unit function in another file of the package applies its contract (#10383)" {
  val sib = "@proof_required\npackage U\n\nfunc reset(x: out Int): Unit\n  ensures: x == 0\n{\n  x = 0\n}\n\n" +
    "func bump(x: inout Int): Unit\n  requires: x > 0\n  ensures: x > 1\n{\n  x = x + 1\n}\n"
  val sources: List[String] = newList()
  sources.add(sib)
  val sc = scopeOfSources(sources, "U")
  val ok = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(): Unit {\n  var y = 7\n  reset(y)\n  assert(y == 0)\n  var z = 1\n  bump(z)\n  assert(z > 1)\n}\n",
    false,
    sc
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveSourceInScope("@proof_required\npackage U\nfunc f(): Unit {\n  var y = 0\n  bump(y)\n}\n", false, sc)
  assertTrue(summaryHasCounterexample(bad), "the sibling's precondition fails")
}

test "a function with no written result type in another file of the package is Unit (#10383)" {
  val sib = "@proof_required\npackage U\n\nfunc take(a: Int)\n  requires: a > 0\n{\n}\n"
  val sources: List[String] = newList()
  sources.add(sib)
  val sc = scopeOfSources(sources, "U")
  val ok = proveSourceInScope("@proof_required\npackage U\nfunc f(): Unit {\n  take(1)\n}\n", false, sc)
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveSourceInScope("@proof_required\npackage U\nfunc f(): Unit {\n  take(0)\n}\n", false, sc)
  assertTrue(summaryHasCounterexample(bad), "the precondition fails")
}

test "a sibling function over a type of the package is applied by its contract (#10383)" {
  val sib = "@proof_required\npackage U\n\nrecord R {\n  v: Int\n}\n\nunion Shape {\n  case Dot\n}\n\n" +
    "enum Colour {\n  case Red\n}\n\ntype Age = Int range 0 ..= 150\n\n" +
    "func readIt(r: R): Int\n  requires: r.v > 0\n  ensures: result == r.v\n{\n  r.v\n}\n\n" +
    "func tag(s: Shape, c: Colour, n: Int): Int\n  requires: n > 0\n{\n  n\n}\n\n" +
    "func older(a: Age): Int\n  requires: a < 100\n{\n  a + 1\n}\n\n" +
    "func other(o: Elsewhere, n: Int): Int\n  requires: n > 0\n{\n  n\n}\n"
  val sources: List[String] = newList()
  sources.add(sib)
  val sc = scopeOfSources(sources, "U")
  val ok = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(s: in Shape, c: in Colour): Unit {\n  val x = readIt(R(v = 2))\n  assert(x == 2)\n  val y = tag(s, c, 1)\n  val z = older(3)\n}\n",
    false,
    sc
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  for body in listOf2("readIt(R(v = -1))", "older(120)") {
    val s = proveSourceInScope("@proof_required\npackage U\nfunc f(): Unit {\n  val x = " + body + "\n}\n", false, sc)
    assertTrue(summaryHasCounterexample(s), "the precondition fails for " + body)
  }
  val t = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(s: in Shape, c: in Colour): Unit {\n  val x = tag(s, c, 0)\n}\n",
    false,
    sc
  )
  assertTrue(summaryHasCounterexample(t), "a union and an enum parameter")
  val e = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(o: in Elsewhere): Unit {\n  val x = other(o, 1)\n}\n",
    false,
    sc
  )
  assertTrue(refusesPre(e), "a type the package does not declare is not applied")
}

test "an unannotated sibling function writes its inout argument (#10383)" {
  val sib = "@proof_required\npackage U\n\nfunc grow(x: inout Int)\n  requires: x > 0\n  ensures: x > 1\n{\n  x = x + 1\n}\n"
  val sources: List[String] = newList()
  sources.add(sib)
  val sc = scopeOfSources(sources, "U")
  val ok = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(): Unit {\n  var y = 1\n  grow(y)\n  assert(y > 1)\n}\n",
    false,
    sc
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveSourceInScope("@proof_required\npackage U\nfunc f(): Unit {\n  var y = 0\n  grow(y)\n}\n", false, sc)
  assertTrue(summaryHasCounterexample(bad), "the precondition fails")
}

func recordLibSource(): String {
  "@proof_required\npackage Lib\n\npub record Acct {\n  balance: Int\n}\n\n" +
    "pub record Holder {\n  acct: Acct\n}\n\n" +
    "pub func pay(a: Acct, amt: Int): Int\n  requires: amt > 0 and amt <= a.balance\n  ensures: result == a.balance - amt\n{\n  a.balance - amt\n}\n\n" +
    "pub func top(h: Holder): Int\n  requires: h.acct.balance > 0\n{\n  h.acct.balance\n}\n"
}

// `proveWithSources` with the prelude's `Option` and `Result` read too, so every case in scope is known and a `match`
// binding of a record payload is a binding.
func proveWithSourcesAndCore(sources: in List[String], body: in String): ProofSummary {
  val core: List[String] = newList()
  core.add(
    "package Std.Core\npub union Option[T] {\n  case Some(value: T)\n  case None\n}\n" +
      "pub union Result[T, E] {\n  case Ok(value: T)\n  case Err(error: E)\n}\n"
  )
  val imports = importScopeWithPackage(importScopeWithSources(emptyImportScope(), sources), "Std.Core", core)
  proveSourceInScope(
    "@proof_required\npackage U\nimport Lib\n" + body,
    false,
    withImportScope(packageScopeOf(newList()), imports)
  )
}

func proveWithSources(sources: in List[String], body: in String): ProofSummary {
  val sc = withImportScope(packageScopeOf(newList()), importScopeWithSources(emptyImportScope(), sources))
  proveSourceInScope("@proof_required\npackage U\nimport Lib\n" + body, false, sc)
}

test "an imported package's record is modelled in its functions' signatures (#10383)" {
  val sources: List[String] = newList()
  sources.add(recordLibSource())
  val ok = proveWithSources(sources, "func f(): Unit {\n  val x = pay(Acct(balance = 10), 3)\n  assert(x == 7)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWithSources(sources, "func f(): Unit {\n  val x = pay(Acct(balance = 1), 3)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition reads the field")
  val nested = proveWithSources(sources, "func f(h: in Holder): Unit {\n  val x = top(h)\n}\n")
  assertTrue(summaryHasCounterexample(nested), "a record of a record")
}

func invariantLibSource(): String {
  "@proof_required\npackage Lib\n\nval limit: Int = 0\n\n" +
    "pub record Guarded {\n  v: Int\n  invariant: self.v > 0\n}\n\n" +
    "pub record Named {\n  v: Int\n  invariant: v > limit\n}\n\n" +
    "pub func make(): Guarded\n  ensures: result.v != -1\n{\n  Guarded(v = 5)\n}\n\n" +
    "pub func over(g: Guarded): Int\n  requires: g.v > 1\n{\n  g.v\n}\n\n" +
    "pub func named(n: Named): Int\n  requires: n.v > 0\n{\n  n.v\n}\n"
}

// The three calls #10383 reported as proved: each violates an imported `requires:`, and none is proved.
// The library is read from source, where an overload is picked by argument count as from an interface.
test "the violating calls of imported functions are never proved (#10383)" {
  val sources: List[String] = newList()
  sources.add(opaquePreLib())
  val inoutCall = proveWithSources(sources, "func a(): Int {\n  var y = -1\n  bump(y)\n}\n")
  assertTrue(summaryHasCounterexample(inoutCall), "bump is disproved")
  val recordCall = proveWithSources(sources, "func c(): Int {\n  ofRec(R(v = -1))\n}\n")
  assertTrue(summaryHasCounterexample(recordCall), "ofRec is disproved")
  val overloaded = proveWithSources(sources, "func b(): Int {\n  over(-1)\n}\n")
  assertTrue(summaryHasCounterexample(overloaded), "over is disproved")
}

test "an imported record's invariant is checked and assumed (#10383)" {
  val sources: List[String] = newList()
  sources.add(invariantLibSource())
  val ok = proveWithSources(
    sources,
    "func f(): Unit {\n  val m = make()\n  assert(m.v > 0)\n  val x = over(Guarded(v = 2))\n}\n"
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWithSources(sources, "func f(): Unit {\n  val g = Guarded(v = 0)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "construction must satisfy the invariant")
  val outside = proveWithSources(sources, "func f(n: in Named): Unit {\n  val x = named(n)\n}\n")
  assertTrue(refusesPre(outside), "an invariant naming the package's value keeps the record unmodelled")
}

test "an invariant over bare field names is checked like one over self (#10383)" {
  val lib = "@proof_required\npackage Lib\n\npub record Bare {\n  v: Int\n  invariant: v > 0\n}\n"
  val sources: List[String] = newList()
  sources.add(lib)
  val ok = proveWithSources(sources, "func f(): Unit {\n  val b = Bare(v = 2)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWithSources(sources, "func f(): Unit {\n  val b = Bare(v = 0)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "construction must satisfy the invariant")
}

func genericLibSource(): String {
  "@proof_required\npackage Lib\n\npub record Box[T] {\n  value: T\n  size: Int\n}\n\n" +
    "pub func room(b: Box[Int], n: Int): Int\n  requires: n <= b.size\n  ensures: result == b.size - n\n{\n  b.size - n\n}\n\n" +
    "pub func first[T](b: Box[T]): Int\n  requires: b.size > 0\n{\n  b.size\n}\n"
}

test "an imported generic record is modelled in its functions' signatures (#10383)" {
  val sources: List[String] = newList()
  sources.add(genericLibSource())
  val ok = proveWithSources(
    sources,
    "func f(): Unit {\n  val b = Box(value = 1, size = 10)\n  val x = room(b, 3)\n  assert(x == 7)\n  val y = first(b)\n}\n"
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWithSources(sources, "func f(): Unit {\n  val x = room(Box(value = 1, size = 2), 3)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition reads the field")
  val own = proveWithSources(sources, "func f(): Unit {\n  val x = first(Box(value = true, size = 0))\n}\n")
  assertTrue(summaryHasCounterexample(own), "at its own type parameter")
}

test "a generic record read from a package interface is modelled (#10383)" {
  val it = newDefPathInterner()
  val lib = "@axiom\npackage Lib\n\npub record Box[T] {\n  value: T\n  size: Int\n}\n\n" +
    "pub func room(b: Box[Int], n: Int): Int\n  requires: n <= b.size\n  ensures: result == b.size - n\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  val x = Lib.room(Box(value = 1, size = 10), 3)\n  assert(x == 7)\n}\n"
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  val x = Lib.room(Box(value = 1, size = 2), 3)\n}\n"
  )
  assertTrue(summaryHasCounterexample(bad), "the precondition reads the field")
}

func methodIfaceSource(header: in String): String {
  header + "package Lib\n\npub record Methodic {\n  v: Int\n\n" +
    "  func over(self: in Methodic, a: in Int): Int\n    requires: a > self.v\n    ensures: result == a\n  {\n    a\n  }\n}\n"
}

test "a method of a record read from a package interface is applied by its contract (#10383)" {
  val it = newDefPathInterner()
  val i = builtInterface(methodIfaceSource("@axiom\n"), it)
  val ok = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  val x = Methodic(v = 1).over(3)\n  assert(x == 3)\n}\n"
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  val x = Methodic(v = 5).over(3)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the method's precondition reads self")
}

test "a proof-required caller does not assume an unproven interface method's postcondition (#10383)" {
  val it = newDefPathInterner()
  val i = builtInterface(methodIfaceSource("@proof_required\n"), it)
  val s = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  val x = Methodic(v = 1).over(3)\n  assert(x == 3)\n}\n"
  )
  assertTrue(summaryHasCounterexample(s), "the postcondition is withheld")
}

test "a sibling generic record type in a callee's signature is applied (#10383)" {
  val sib: List[String] = newList()
  sib.add(
    "@proof_required\npackage U\n\nrecord Box[T] {\n  value: T\n  size: Int\n}\n\n" +
      "@axiom\nfunc room(b: Box[Int], n: Int): Int\n  requires: n <= b.size\n"
  )
  val sc = scopeOfSources(sib, "U")
  val bad = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(): Unit {\n  val x = room(Box(value = 1, size = 2), 3)\n}\n",
    false,
    sc
  )
  assertTrue(summaryHasCounterexample(bad), "the precondition is a goal")
}

test "an imported record name two packages share is not modelled (#10383)" {
  val sources: List[String] = newList()
  sources.add(recordLibSource())
  sources.add("package Other\n\npub record Acct {\n  balance: Int\n}\n")
  val s = proveWithSources(sources, "import Other\nfunc f(a: in Acct): Int {\n  pay(a, -1)\n}\n")
  assertTrue(refusesPre(s), "V0033 where the name is ambiguous")
}

test "a restored package's record is modelled in its functions' signatures (#10383)" {
  val it = newDefPathInterner()
  val lib = "@axiom\npackage Lib\n\npub record Acct {\n  balance: Int\n}\n\n" +
    "pub record Holder {\n  acct: Acct\n}\n\npub record Guarded {\n  v: Int\n  invariant: v > 0\n}\n\n" +
    "pub func pay(a: Acct, amt: Int): Int\n  requires: amt > 0 and amt <= a.balance\n  ensures: result == a.balance - amt\n\n" +
    "pub func top(h: Holder): Int\n  requires: h.acct.balance > 0\n\n" +
    "pub func guarded(g: Guarded, n: Int): Int\n  requires: n > 0\n"
  val i = builtInterface(lib, it)
  val ok = proveWith(
    i,
    it,
    "@proof_required\n",
    "func f(): Unit {\n  val x = Lib.pay(Acct(balance = 10), 3)\n  assert(x == 7)\n}\n"
  )
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, it, "@proof_required\n", "func f(): Unit {\n  val x = Lib.pay(Acct(balance = 1), 3)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition reads the field")
  val nested = proveWith(i, it, "@proof_required\n", "func f(h: in Holder): Unit {\n  val x = Lib.top(h)\n}\n")
  assertTrue(summaryHasCounterexample(nested), "a record of a record")
  val inv = proveWith(i, it, "@proof_required\n", "func f(g: in Guarded): Unit {\n  val x = Lib.guarded(g, 0)\n}\n")
  assertTrue(summaryHasCounterexample(inv), "a record with an invariant over its fields is modelled")
}

test "a method of an imported package's record is applied by its contract (#10383)" {
  val lib = "@proof_required\npackage Lib\n\npub record Methodic {\n  v: Int\n\n" +
    "  func half(self: in Methodic, a: in Int): Int\n    requires: a > 0\n    ensures: result == a\n  {\n    a\n  }\n}\n\n" +
    "pub record Hidden {\n  v: Int\n\n" +
    "  func over(self: in Hidden, a: in Int): Int\n    requires: a > limit\n  {\n    a\n  }\n}\n\nval limit: Int = 3\n"
  val sources: List[String] = newList()
  sources.add(lib)
  val ok = proveWithSources(sources, "func f(m: in Methodic): Unit {\n  val x = m.half(3)\n  assert(x == 3)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0 and not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWithSources(sources, "func f(m: in Methodic): Unit {\n  val x = m.half(-1)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the method's precondition is a goal")
  val hidden = proveWithSources(sources, "func f(h: in Hidden): Unit {\n  val x = h.over(-1)\n}\n")
  var codes = ""
  for d in hidden.diagnostics.toArray() {
    codes = codes + d.code + " "
  }
  assertTrue(codes.contains("V0033"), "a method the proof cannot apply keeps the call closed: " + codes)
}

test "a restored package's record is not modelled where the name or its default cannot be trusted (#10383)" {
  val it = newDefPathInterner()
  val lib = "@axiom\npackage Lib\n\nval base: Int = 5\n\npub record Acct {\n  balance: Int\n}\n\n" +
    "pub record Defaulted {\n  v: Int = base\n}\n\n" +
    "pub func pay(a: Acct, amt: Int): Int\n  requires: amt > 0\n\npub func take(d: Defaulted, n: Int): Int\n  requires: n > 0\n"
  val i = builtInterface(lib, it)
  val dflt = proveWith(i, it, "@proof_required\n", "func f(d: in Defaulted): Unit {\n  val x = Lib.take(d, 0)\n}\n")
  assertTrue(refusesPre(dflt), "a record with a default that names a val is not modelled")
  val reexporting = i.copy(reexports = listOf2("Other", "More"))
  val re = proveWith(reexporting, it, "@proof_required\n", "func f(a: in Acct): Unit {\n  val x = Lib.pay(a, 0)\n}\n")
  assertTrue(refusesPre(re), "a package that re-exports models no record")
  val sources: List[String] = newList()
  sources.add("package Other\n\npub record Acct {\n  balance: Int\n}\n")
  val sc = withImportScope(
    packageScopeOf(newList()),
    importScopeWithInterface(importScopeWithSources(emptyImportScope(), sources), i, it)
  )
  val shared = proveSourceInScope(
    "@proof_required\npackage U\nimport Lib\nimport Other\nfunc f(a: in Acct): Unit {\n  val x = Lib.pay(a, 0)\n}\n",
    false,
    sc
  )
  assertTrue(refusesPre(shared), "a record name two packages declare is not modelled")
}

test "a record with a var field is not modelled in a callee of another file or package (#10383)" {
  val lib = "@proof_required\npackage Lib\n\npub ref record Cell {\n  var v: Int\n}\n\n" +
    "@axiom\npub func wipe(c: in Cell): Unit\n  requires: c.v >= 0\n"
  val sources: List[String] = newList()
  sources.add(lib)
  val body = "func f(c: in Cell): Unit {\n  val before = c.v\n  wipe(c)\n  assert(c.v == before)\n}\n"
  val imported = proveWithSources(sources, body)
  assertTrue(refusesPre(imported), "an imported package's mutable record is not modelled")
  val sib: List[String] = newList()
  sib.add(
    "@proof_required\npackage U\n\nref record Cell {\n  var v: Int\n}\n\nrecord Wrap {\n  c: Cell\n}\n\n@axiom\nfunc wipe(w: in Wrap): Unit\n  requires: w.c.v >= 0\n"
  )
  val sc = scopeOfSources(sib, "U")
  val s = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(w: in Wrap): Unit {\n  val before = w.c.v\n  wipe(w)\n  assert(w.c.v == before)\n}\n",
    false,
    sc
  )
  assertTrue(refusesPre(s), "a sibling type holding a mutable record is not applied")
}

test "an imported method with no contract does not keep its inout argument (#10383)" {
  val lib = "@proof_required\npackage Lib\n\npub record Grower {\n  v: Int\n\n" +
    "  func grow(self: in Grower, x: inout Int): Unit {\n    x = x + 1\n  }\n}\n"
  val sources: List[String] = newList()
  sources.add(lib)
  val s = proveWithSources(sources, "func f(g: in Grower): Unit {\n  var y = 1\n  g.grow(y)\n  assert(y == 1)\n}\n")
  assertTrue(summaryHasCounterexample(s), "the argument changes")
}

// Unions and enums of another package: cases are datatype constructors, and a case a contract names is the
// one its own package reads (#10583).
func caseLibSource(header: in String): String {
  header + "package Lib\n\npub enum Colour {\n  case Red\n  case Green\n}\n\n" +
    "pub union Shape {\n  case Dot\n  case Circle(r: Int)\n}\n\n" +
    "pub func over(c: Colour): Int\n  requires: c != Colour.Red\n{\n  1\n}\n\n" +
    "pub func bare(c: Colour): Int\n  requires: c == Green\n{\n  1\n}\n\n" +
    "pub func dot(s: Shape): Int\n  requires: s == Shape.Dot\n{\n  1\n}\n\n" +
    "pub func round(s: Shape): Int\n  requires: s == Shape.Circle(1)\n{\n  1\n}\n"
}

func useOf(call: in String): String {
  "func f(): Unit {\n  val x = " + call + "\n}\n"
}

func proved(s: in ProofSummary): Bool {
  summaryTotalCount(s) > 0 and not summaryHasErrorDiag(s) and not summaryHasFailure(s)
}

func rightCases(): List[String] {
  val xs: List[String] = newList()
  xs.add("over(Colour.Green)")
  xs.add("bare(Colour.Green)")
  xs.add("dot(Shape.Dot)")
  xs.add("round(Shape.Circle(1))")
  xs.add("round(Shape.Circle(r = 1))")
  xs
}

func wrongCases(): List[String] {
  val xs: List[String] = newList()
  xs.add("over(Colour.Red)")
  xs.add("bare(Colour.Red)")
  xs.add("dot(Shape.Circle(1))")
  xs.add("round(Shape.Dot)")
  xs.add("round(Shape.Circle(2))")
  xs
}

test "a contract naming a case of an imported package's union or enum is applied from source (#10583)" {
  val sources: List[String] = newList()
  sources.add(caseLibSource("@proof_required\n"))
  for c in rightCases() {
    assertTrue(proved(proveWithSources(sources, useOf(c))), "discharged: " + c)
  }
  for c in wrongCases() {
    assertTrue(summaryHasCounterexample(proveWithSources(sources, useOf(c))), "the precondition fails: " + c)
  }
}

test "a contract naming a case read from a package interface is applied by its symbol (#10583)" {
  val it = newDefPathInterner()
  val i = builtInterface(caseLibSource("@axiom\n"), it)
  for c in rightCases() {
    assertTrue(proved(proveWith(i, it, "@proof_required\n", useOf("Lib." + c))), "discharged: " + c)
  }
  for c in wrongCases() {
    assertTrue(summaryHasCounterexample(proveWith(i, it, "@proof_required\n", useOf("Lib." + c))), "fails: " + c)
  }
}

test "a same-named case of another union or enum proves nothing (#10583)" {
  val sources: List[String] = newList()
  sources.add(caseLibSource("@proof_required\n"))
  val other = "enum Light {\n  case Red\n  case Green\n}\n"
  // `Light.Green` is no `Colour`, and `Green` alone could be either.
  for c in listOf2("over(Light.Green)", "over(Green)") {
    val s = proveWithSources(sources, other + useOf(c))
    assertTrue(not proved(s), "unproved: " + c)
  }
  val it = newDefPathInterner()
  val i = builtInterface(caseLibSource("@axiom\n"), it)
  for c in listOf2("Lib.over(Light.Green)", "Lib.over(Green)") {
    assertTrue(not proved(proveWith(i, it, "@proof_required\n", other + useOf(c))), "unproved: " + c)
  }
}

test "a contract's case of a type the proof does not read as that declaration fails closed (#10583)" {
  val sources: List[String] = newList()
  sources.add(caseLibSource("@proof_required\n"))
  // The proved file's own `Colour` shadows the library's: its `over` is not applied.
  val own = "enum Colour {\n  case Red\n  case Green\n}\n"
  assertTrue(refusesPre(proveWithSources(sources, own + useOf("over(Colour.Green)"))), "V0033 where shadowed")
}

test "a record holding an imported union is modelled (#10583)" {
  val sources: List[String] = newList()
  sources.add(
    "@proof_required\npackage Lib\n\npub enum Colour {\n  case Red\n  case Green\n}\n\n" +
      "pub record Paint {\n  colour: Colour\n}\n\n" +
      "pub func pick(p: Paint): Int\n  requires: p.colour != Colour.Red\n{\n  1\n}\n"
  )
  val ok = proveWithSources(sources, useOf("pick(Paint(colour = Colour.Green))"))
  assertTrue(proved(ok), "discharged")
  val bad = proveWithSources(sources, useOf("pick(Paint(colour = Colour.Red))"))
  assertTrue(summaryHasCounterexample(bad), "the precondition reads the field")
}

test "an imported overload read from source is picked by argument count (#10583)" {
  val sources: List[String] = newList()
  sources.add(opaquePreLib())
  for c in listOf2("over(-1)", "Lib.over(-1)") {
    val s = proveWithSources(sources, "func f(): Int {\n  " + c + "\n}\n")
    assertTrue(summaryHasCounterexample(s), "the precondition fails for " + c)
  }
}

test "a bare case name that a module-level value also has is not read as the case (#10583)" {
  val sources: List[String] = newList()
  sources.add(caseLibSource("@proof_required\n"))
  // The checker reads `Green` as this `val`, so nothing about the case may be assumed of it.
  val s = proveWithSources(sources, "val Green = 3\n" + useOf("bare(Green)"))
  assertTrue(not proved(s), "unproved")
}

func shapeLib(): String {
  "@proof_required\npackage Lib\n\npub union Shape {\n  case Dot\n  case Circle(r: Int)\n  case Square(Int)\n}\n\n" +
    "pub func pick(n: Int): Shape\n  requires: n > 0\n{\n  Shape.Circle(n)\n}\n"
}

test "a match over an imported union's cases is modelled (#10592)" {
  val sources: List[String] = newList()
  sources.add(shapeLib())
  val size = "func size(s: in Shape): Int\n  requires: s == Shape.Circle(4)\n  ensures: result == 4\n{\n" +
    "  match s {\n    case Dot -> 0\n    case Circle(r) -> r\n    case Shape.Square(w) -> w\n  }\n}\n"
  assertTrue(proved(proveWithSources(sources, size)), "the arms are exhaustive and bind the payload")
  val wrong = "func size(s: in Shape): Int\n  ensures: result == 4\n{\n" +
    "  match s {\n    case Circle(r) -> r\n    case _ -> 0\n  }\n}\n"
  assertTrue(summaryHasCounterexample(proveWithSources(sources, wrong)), "a case the test allows refutes it")
  val literal = "func f(s: in Shape): Int\n  requires: s == Shape.Circle(2)\n  ensures: result == 1\n{\n" +
    "  match s {\n    case Circle(2) -> 1\n    case _ -> 0\n  }\n}\n"
  assertTrue(proved(proveWithSources(sources, literal)), "a payload literal")
}

test "an imported contract over a generic union is read at its type arguments (#10592)" {
  val sources: List[String] = newList()
  sources.add(
    "@proof_required\npackage Lib\n\npub union Opt[T] {\n  case Has(v: T)\n  case Nothing\n}\n\n" +
      "pub func wrap(n: Int): Opt[Int]\n  ensures: match result { case Has(v) -> v == n case Nothing -> false }\n{\n  Opt.Has(n)\n}\n"
  )
  val unwrap = "func unwrap(x: in Int): Int\n  ensures: result == x\n{\n" +
    "  match wrap(x) {\n    case Has(v) -> v\n    case Nothing -> 0\n  }\n}\n"
  assertTrue(proved(proveWithSources(sources, unwrap)), "the imported postcondition fixes the payload")
  val wrong = "func unwrap(x: in Int): Int\n  ensures: result == x + 1\n{\n" +
    "  match wrap(x) {\n    case Has(v) -> v\n    case Nothing -> 0\n  }\n}\n"
  assertTrue(summaryHasCounterexample(proveWithSources(sources, wrong)), "and refutes another")
}

test "an imported contract's `match` bindings, and members of one, are not read as cases (#10592)" {
  val sources: List[String] = newList()
  sources.add(
    "@proof_required\npackage Lib\n\npub record Point {\n  x: Int\n}\n\npub union Opt {\n  case Has(p: Point)\n  case Nothing\n}\n\n" +
      "pub func wrap(n: Int): Opt\n  ensures: match result { case Has(q) -> q.x == n case Nothing -> false }\n{\n  Opt.Has(Point(x = n))\n}\n"
  )
  val unwrap = "func unwrap(x: in Int): Int\n  ensures: result == x\n{\n" +
    "  match wrap(x) {\n    case Has(p) -> p.x\n    case Nothing -> 0\n  }\n}\n"
  assertTrue(proved(proveWithSourcesAndCore(sources, unwrap)), "the imported postcondition fixes the payload's field")
  val wrong = "func unwrap(x: in Int): Int\n  ensures: result == x + 1\n{\n" +
    "  match wrap(x) {\n    case Has(p) -> p.x\n    case Nothing -> 0\n  }\n}\n"
  assertTrue(summaryHasCounterexample(proveWithSourcesAndCore(sources, wrong)), "and refutes another")
}

test "a name in an imported arm's pattern that is a case of the package stays that case (#10592)" {
  val sources: List[String] = newList()
  sources.add(
    "@proof_required\npackage Lib\n\npub union Inner {\n  case Leaf\n  case Node\n}\n\n" +
      "pub union Outer {\n  case Wrap(i: Inner)\n  case Empty\n}\n\n" +
      "pub func mk(): Outer\n  ensures: match result { case Wrap(Leaf) -> result == Outer.Wrap(Leaf) case _ -> false }\n" +
      "{\n  Outer.Wrap(Inner.Leaf)\n}\n"
  )
  // The caller's own `Leaf` would capture the arm body's were it read as a binding.
  val caller = "union Mine {\n  case Leaf\n}\n\n" + "func f(): Int\n  ensures: result == 1\n{\n  match mk() {\n" +
    "    case Wrap(x) -> match x {\n      case Leaf -> 1\n      case Node -> 0\n    }\n    case Empty -> 0\n  }\n}\n"
  assertTrue(proved(proveWithSourcesAndCore(sources, caller)), "the imported postcondition names its own `Leaf`")
}

test "a case written with its package or alias is the case (#10592)" {
  val sources: List[String] = newList()
  sources.add(caseLibSource("@proof_required\n"))
  for c in listOf2("over(Lib.Colour.Green)", "round(Lib.Shape.Circle(1))") {
    assertTrue(proved(proveWithSources(sources, useOf(c))), "discharged: " + c)
  }
  assertTrue(summaryHasCounterexample(proveWithSources(sources, useOf("over(Lib.Colour.Red)"))), "the wrong case")
}
