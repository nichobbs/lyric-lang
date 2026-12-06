//! verifier_iface_self_test.l - the verifier applies the contracts of an imported package read from its
//! interface (docs/70 §10.3, D1181): the precondition is a goal at the call, the postcondition is assumed
//! after it, and a `@proof_required` caller assumes it only of a proven or axiom callee (the Q-TIR-002
//! policy point, `postconditionAssumed`).
@test_module
package Lyric.VerifierIfaceSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.TypeChecker
import Lyric.Verifier
import Lyric.VerifierIface.{postconditionAssumed}

func libSource(): String {
  "@proof_required\npackage Lib\n\npub func sub(a: Int, b: Int): Int\n  requires: a >= b\n  ensures: result >= 0\n  ensures: result == a - b\n{\n  a - b\n}\n\npub func plain(a: Int): Int {\n  a\n}\n"
}

func builtInterface(src: in String): Iface {
  val res = check(renumberNodeIds(parse(src).file).file)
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
        case Ok(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
          case Ok(back) -> back
          case Err(e) -> {
            assertTrue(false, e)
            i
          }
        }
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

func scopeOf(i: in Iface): PackageScope {
  val noSiblings: List[String] = newList()
  withImportScope(packageScopeOf(noSiblings), importScopeWithInterface(emptyImportScope(), i))
}

func proveWith(i: in Iface, header: in String, body: in String): ProofSummary {
  proveSourceInScope(header + "package U\nimport Lib\n" + body, false, scopeOf(i))
}

func caller(call: in String): String {
  "func f(x: in Int): Int\n  requires: x >= 3\n  ensures: result >= 1\n{\n  " + call + "\n}\n"
}

test "the contract of an imported function is read from its interface" {
  val i = builtInterface(libSource())
  val ic = importScopeWithInterface(emptyImportScope(), i).interfaces[0]
  assertEqualInt(ic.callees.count, 1, "only a function with a contract is applied")
  assertEqual(ic.callees[0].name, "sub", "its name is the declaration's, without the signature key")
  assertEqualInt(ic.callees[0].contracts.count, 3, "one requires and two ensures")
  assertEqualInt(ic.functions.count, 2, "both functions count towards a bare name")
}

test "the policy: a caller that is not proof-required assumes every postcondition, a proof-required one only of a proven or axiom callee" {
  assertTrue(postconditionAssumed(false, IfRuntimeChecked, IfPNone), "a runtime-checked caller assumes any callee's")
  assertTrue(postconditionAssumed(true, IfRuntimeChecked, IfPProven(verifier = "v", goalHash = "h")), "proven")
  assertTrue(postconditionAssumed(true, IfRuntimeChecked, IfPAxiom), "axiom")
  assertTrue(postconditionAssumed(true, IfAxiom, IfPNone), "an axiom level")
  assertFalse(
    postconditionAssumed(true, IfRuntimeChecked, IfPNone),
    "a runtime-checked callee is not assumed (Q-TIR-002)"
  )
  assertFalse(postconditionAssumed(true, IfProofRequired, IfPNone), "an unproven proof-required callee is not assumed")
}

test "the precondition of an imported function is a goal at the call" {
  val i = builtInterface(libSource())
  val ok = proveWith(i, "@proof_required\n", "func g(x: in Int): Int\n  requires: x >= 7\n{\n  Lib.sub(x, 2)\n}\n")
  assertTrue(summaryTotalCount(ok) > 0, "goals are generated")
  assertTrue(not summaryHasErrorDiag(ok) and not summaryHasFailure(ok), "discharged")
  val bad = proveWith(i, "@proof_required\n", "func g(): Int {\n  Lib.sub(1, 5)\n}\n")
  assertTrue(summaryHasCounterexample(bad), "the precondition fails at the call")
}

test "a proof-required caller assumes the postcondition of a proven callee only" {
  val unproven = builtInterface(libSource())
  val withheld = proveWith(unproven, "@proof_required\n", caller("Lib.sub(x, 2)"))
  assertTrue(
    summaryHasFailure(withheld),
    "an unproven callee's ensures is not assumed, so the caller's ensures is not proved"
  )
  val proven = withProof(unproven, IfPProven(verifier = "test", goalHash = "00"))
  val assumed = proveWith(proven, "@proof_required\n", caller("Lib.sub(x, 2)"))
  assertTrue(
    not summaryHasErrorDiag(assumed) and not summaryHasFailure(assumed),
    "a proven callee's ensures is assumed"
  )
  val axiom = withProof(unproven, IfPAxiom)
  val trusted = proveWith(axiom, "@proof_required\n", caller("Lib.sub(x, 2)"))
  assertTrue(not summaryHasErrorDiag(trusted) and not summaryHasFailure(trusted), "an axiom's ensures is assumed")
}

test "the precondition is a goal whatever the callee's status" {
  val unproven = builtInterface(libSource())
  val s = proveWith(unproven, "@proof_required\n", "func g(): Int {\n  Lib.sub(1, 5)\n}\n")
  assertTrue(summaryHasCounterexample(s), "an unproven callee's requires is still checked")
}

test "a package read from its interface is not resolved for bare patterns" {
  val i = builtInterface(libSource())
  val sc = importScopeWithInterface(emptyImportScope(), i)
  assertEqualInt(sc.packages.count, 0, "no package is claimed resolved")
  assertEqualInt(sc.interfaces.count, 1, "the interface is recorded")
  val again = importScopeWithInterface(sc, i)
  assertEqualInt(again.interfaces.count, 1, "a package is added once")
}

test "an interface whose contract is incomplete applies nothing" {
  val i = builtInterface(libSource())
  val ds: List[IfDecl] = newList()
  for d in i.decls {
    match d.contracts {
      case Some(c) -> ds.add(d.copy(contracts = Some(value = c.copy(complete = false))))
      case None -> ds.add(d)
    }
  }
  val broken = Iface(header = i.header, decls = ds, reexports = i.reexports)
  assertEqualInt(
    importScopeWithInterface(emptyImportScope(), broken).interfaces[0].callees.count,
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

func proveCaller(i: in Iface, imp: in String, body: in String): ProofSummary {
  proveSourceInScope("@proof_required\npackage U\n" + imp + "\n" + body, false, scopeOf(i))
}

test "a proof-required caller may not call a runtime-checked function of an imported package (V0002)" {
  val i = builtInterface(rtLibSource())
  val s = proveCaller(i, "import Lib", "func f(x: in Int): Int {\n  Lib.sub(x, 1)\n}\n")
  assertEqualInt(v0002Count(s), 1, "the call is refused")
  assertTrue(summaryHasErrorCode(s, "V0002"), "as V0002")
}

test "the rule is per function: an axiom and a pure function of the same runtime-checked package are callable" {
  val i = builtInterface(rtLibSource())
  val ax = proveCaller(i, "import Lib", "func f(x: in Int): Int\n  ensures: result == x\n{\n  Lib.trusted(x)\n}\n")
  assertEqualInt(v0002Count(ax), 0, "an axiom function is admitted")
  val pure = proveCaller(i, "import Lib", "func f(x: in Int): Int {\n  Lib.twice(x)\n}\n")
  assertEqualInt(v0002Count(pure), 0, "a pure function is admitted")
  assertFalse(summaryHasErrorCode(ax, "V0001"), "the import offers something callable")
}

test "an alias and a selector name the same callee" {
  val i = builtInterface(rtLibSource())
  val aliased = proveCaller(i, "import Lib as L", "func f(x: in Int): Int {\n  L.sub(x, 1)\n}\n")
  assertEqualInt(v0002Count(aliased), 1, "through an alias")
  val bare = proveCaller(i, "import Lib.{sub}", "func f(x: in Int): Int {\n  sub(x, 1)\n}\n")
  assertEqualInt(v0002Count(bare), 1, "through a selector")
  val renamed = proveCaller(i, "import Lib.{sub as minus}", "func f(x: in Int): Int {\n  minus(x, 1)\n}\n")
  assertEqualInt(v0002Count(renamed), 1, "through a renamed selector")
}

test "V0001: a proof-required package imports nothing that offers it a callable function" {
  val onlyRuntime = builtInterface("package Lib\n\npub func a(x: Int): Int {\n  x\n}\n")
  val s = proveCaller(onlyRuntime, "import Lib", "func f(x: in Int): Int {\n  x\n}\n")
  assertTrue(summaryHasErrorCode(s, "V0001"), "no callable function")
  val offers = builtInterface(rtLibSource())
  assertFalse(
    summaryHasErrorCode(proveCaller(offers, "import Lib", "func f(x: in Int): Int {\n  x\n}\n"), "V0001"),
    "an axiom function is offered"
  )
}
