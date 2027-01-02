//! verifier_self_test.l — exercises the self-hosted Lyric.Verifier library.
//!
//! Run via `lyric test lyric-compiler/lyric/verifier_self_test.l`.
//! Replaces the F# SelfHostedVerifierTests.fs wrapper (#2580).
@test_module
package Lyric.VerifierSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.Verifier
import Lyric.ModeChecker.{VerificationLevel}

// ─────────────────────────────────────────────────────────────────────────────
// Helpers.
// ─────────────────────────────────────────────────────────────────────────────
func zeroSpan(): Span {
  makeSpan(initialPosition(), initialPosition())
}

func makeGoalTrue(): Goal {
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  Goal(
    hypotheses = hyps,
    conclusion = trueT(),
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "test-true"
  )
}

func makeGoalHypMatch(p: in Term): Goal {
  val hyps: List[Term] = newList()
  hyps.add(p)
  val syms: List[SymbolDecl] = newList()
  Goal(hypotheses = hyps, conclusion = p, symbols = syms, origin = zeroSpan(), kind = GKAssertion, label = "test-hyp")
}

func makeGoalFalseConclusion(): Goal {
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  Goal(
    hypotheses = hyps,
    conclusion = falseT(),
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "test-false"
  )
}

// An in-memory file is its package's only file.
func prove(src: in String): ProofSummary {
  val noSiblings: List[String] = newList()
  proveSourceInScope(src, false, packageScopeOf(noSiblings))
}

// ─────────────────────────────────────────────────────────────────────────────
// §1. SMT sort rendering.
// ─────────────────────────────────────────────────────────────────────────────
func testSmtSortBool(): Unit {
  assertEqual(smtRenderSort(SBool), "Bool", "sort-bool")
}

func testSmtSortInt(): Unit {
  assertEqual(smtRenderSort(SInt), "Int", "sort-int")
}

func testSmtSortFloat32(): Unit {
  assertEqual(smtRenderSort(SFloat32), "Float32", "sort-float32")
}

func testSmtSortString(): Unit {
  assertEqual(smtRenderSort(SString), "String", "sort-string")
}

func testSmtSortBitVec(): Unit {
  assertEqual(smtRenderSort(SBitVec(width = 32)), "(_ BitVec 32)", "sort-bv32")
}

func testSmtSortDatatype(): Unit {
  val args: List[Sort] = newList()
  assertEqual(smtRenderSort(SDatatype(name = "MyType", args = args)), "MyType", "sort-datatype-no-args")
}

func testSmtSortSlice(): Unit {
  assertEqual(smtRenderSort(SSlice(element = SInt)), "(Lyric!Seq Int)", "sort-slice-int")
  assertEqual(smtRenderSort(SArray(element = SBool)), "(Lyric!Seq Bool)", "sort-array-bool")
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. SMT sanitize.
// ─────────────────────────────────────────────────────────────────────────────
func testSmtSanitizeAlpha(): Unit {
  assertEqual(smtSanitize("hello"), "hello", "sanitize-alpha")
}

func testSmtSanitizeWithDot(): Unit {
  assertEqual(smtSanitize("Foo.bar"), "Foo.bar", "sanitize-dot")
}

func testSmtSanitizeSpecial(): Unit {
  val result = smtSanitize("a b-c")
  // spaces and dash become underscores
  assertEqual(result, "a_b_c", "sanitize-special")
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. SMT term rendering.
// ─────────────────────────────────────────────────────────────────────────────
func testSmtTermBoolTrue(): Unit {
  val t = trueT()
  assertEqual(smtRenderTerm(t), "true", "term-true")
}

func testSmtTermBoolFalse(): Unit {
  val t = falseT()
  assertEqual(smtRenderTerm(t), "false", "term-false")
}

func testSmtTermVar(): Unit {
  val t = TVar(name = "x", sort = SInt)
  assertEqual(smtRenderTerm(t), "x", "term-var")
}

func testSmtTermIntLit(): Unit {
  val t = TLit(value = VLInt(n = 42i64), sort = SInt)
  assertEqual(smtRenderTerm(t), "42", "term-lit-42")
}

func testSmtTermNegIntLit(): Unit {
  val t = TLit(value = VLInt(n = -5i64), sort = SInt)
  assertEqual(smtRenderTerm(t), "(- 5)", "term-lit-neg5")
}

func testSmtTermAdd(): Unit {
  val x = TVar(name = "x", sort = SInt)
  val y = TVar(name = "y", sort = SInt)
  val t = TBuiltin(op = BOpAdd, args = termList2(x, y))
  assertEqual(smtRenderTerm(t), "(+ x y)", "term-add")
}

func testSmtTermNot(): Unit {
  val p = TVar(name = "p", sort = SBool)
  val t = TBuiltin(op = BOpNot, args = termList1(p))
  assertEqual(smtRenderTerm(t), "(not p)", "term-not")
}

func testSmtTermIte(): Unit {
  val c = TVar(name = "c", sort = SBool)
  val a = TLit(value = VLInt(n = 1i64), sort = SInt)
  val b = TLit(value = VLInt(n = 0i64), sort = SInt)
  val t = TIte(cond = c, thenT = a, elseT = b)
  assertEqual(smtRenderTerm(t), "(ite c 1 0)", "term-ite")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. SMT goal rendering includes preamble and assert.
// ─────────────────────────────────────────────────────────────────────────────
func testSmtGoalContainsPreamble(): Unit {
  val g = makeGoalTrue()
  val rendered = smtRenderGoal(g)
  assertTrue(rendered.contains("(set-logic ALL)"), "goal-has-set-logic")
  assertTrue(rendered.contains("(check-sat)"), "goal-has-check-sat")
  assertTrue(rendered.contains("(assert"), "goal-has-assert")
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Term structural equality.
// ─────────────────────────────────────────────────────────────────────────────
func testTermEqSame(): Unit {
  val t1 = TVar(name = "x", sort = SInt)
  val t2 = TVar(name = "x", sort = SInt)
  assertTrue(termEq(t1, t2), "term-eq-same-var")
}

func testTermEqDiff(): Unit {
  val t1 = TVar(name = "x", sort = SInt)
  val t2 = TVar(name = "y", sort = SInt)
  assertTrue(not termEq(t1, t2), "term-eq-diff-var")
}

func testTermEqLit(): Unit {
  val t1 = trueT()
  val t2 = trueT()
  assertTrue(termEq(t1, t2), "term-eq-true-true")
}

func testTermEqLitDiff(): Unit {
  assertTrue(not termEq(trueT(), falseT()), "term-eq-true-false")
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. substTerm capture-avoiding substitution.
//
// Regression tests for the soundness fix in PR #448/#456:
//   subst {x -> y} (forall y. x > y)  must NOT produce forall y. y > y
//   (which is UNSOUND — y was captured).  Correct result: forall y$1. y > y$1.
// ─────────────────────────────────────────────────────────────────────────────
func testSubstTermTForallCapture(): Unit {
  // env = { x -> y }; subst into (forall y. x > y) — y must be alpha-renamed.
  val env: Map[String, Term] = newMap()
  env.add("x", TVar(name = "y", sort = SInt))
  val envNames: List[String] = newList()
  envNames.add("x")
  val binderY = SortBinder(name = "y", sort = SInt)
  val bs: List[SortBinder] = newList()
  bs.add(binderY)
  val trigs: List[List[Term]] = newList()
  val body = TBuiltin(op = BOpGt, args = termList2(TVar(name = "x", sort = SInt), TVar(name = "y", sort = SInt)))
  val forallXY = TForall(binders = bs, triggers = trigs, body = body)
  val result = substTerm(env, envNames, forallXY)
  val rendered = smtRenderTerm(result)
  // The binder "y" must be renamed to avoid capturing the substituted "y".
  // smtSanitize turns "$" into "_", so the freshened form "y$1" renders as "y_1".
  assertTrue(not rendered.contains("(forall ((y Int)) (> y y))"), "TForall: no capture")
  assertTrue(rendered.contains("forall"), "TForall: still a forall")
  assertTrue(rendered.contains("y_1"), "TForall: binder freshened")
}

func testSubstTermTExistsCapture(): Unit {
  // env = { x -> y }; subst into (exists y. x < y) — y must be alpha-renamed.
  val env: Map[String, Term] = newMap()
  env.add("x", TVar(name = "y", sort = SInt))
  val envNames: List[String] = newList()
  envNames.add("x")
  val binderY = SortBinder(name = "y", sort = SInt)
  val bs: List[SortBinder] = newList()
  bs.add(binderY)
  val body = TBuiltin(op = BOpLt, args = termList2(TVar(name = "x", sort = SInt), TVar(name = "y", sort = SInt)))
  val existsXY = TExists(binders = bs, body = body)
  val result = substTerm(env, envNames, existsXY)
  val rendered = smtRenderTerm(result)
  assertTrue(not rendered.contains("(exists ((y Int)) (< y y))"), "TExists: no capture")
  assertTrue(rendered.contains("exists"), "TExists: still an exists")
  // smtSanitize turns "$" into "_", so "y$1" renders as "y_1".
  assertTrue(rendered.contains("y_1"), "TExists: binder freshened")
}

func testSubstTermNoCapture(): Unit {
  // subst {x -> z} (forall y. x > y) — no capture; binder should NOT be renamed.
  val env: Map[String, Term] = newMap()
  env.add("x", TVar(name = "z", sort = SInt))
  val envNames: List[String] = newList()
  envNames.add("x")
  val binderY = SortBinder(name = "y", sort = SInt)
  val bs: List[SortBinder] = newList()
  bs.add(binderY)
  val trigs: List[List[Term]] = newList()
  val body = TBuiltin(op = BOpGt, args = termList2(TVar(name = "x", sort = SInt), TVar(name = "y", sort = SInt)))
  val forallXY = TForall(binders = bs, triggers = trigs, body = body)
  val result = substTerm(env, envNames, forallXY)
  val rendered = smtRenderTerm(result)
  // Substitution does not capture "y"; binder stays "y".
  assertEqual(rendered, "(forall ((y Int)) (> z y))", "TForall: no rename needed")
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. Trivial discharger.
// ─────────────────────────────────────────────────────────────────────────────
func testTrivialDischargeTrue(): Unit {
  val g = makeGoalTrue()
  match trivialDischarge(g) {
    case Some(Discharged) -> {
    }
    case _ -> {
      assertTrue(false, "trivial-true: expected Discharged")
    }
  }
}

func testTrivialDischargeHyp(): Unit {
  val p = TVar(name = "p", sort = SBool)
  val g = makeGoalHypMatch(p)
  match trivialDischarge(g) {
    case Some(Discharged) -> {
    }
    case _ -> {
      assertTrue(false, "trivial-hyp: expected Discharged")
    }
  }
}

func testTrivialDiscargeFalseNone(): Unit {
  val g = makeGoalFalseConclusion()
  match trivialDischarge(g) {
    case None -> {
    }
    case Some(_) -> {
      assertTrue(false, "trivial-false: expected None")
    }
  }
}

func testTrivialDischargeReflexiveEq(): Unit {
  val x = TVar(name = "x", sort = SInt)
  val eq = TBuiltin(op = BOpEq, args = termList2(x, x))
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  val g = Goal(
    hypotheses = hyps,
    conclusion = eq,
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "refl-eq"
  )
  match trivialDischarge(g) {
    case Some(Discharged) -> {
    }
    case _ -> {
      assertTrue(false, "trivial-refl-eq: expected Discharged")
    }
  }
}

func testTrivialDischargeImpliesSelf(): Unit {
  val p = TVar(name = "p", sort = SBool)
  val imp = TBuiltin(op = BOpImplies, args = termList2(p, p))
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  val g = Goal(
    hypotheses = hyps,
    conclusion = imp,
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "implies-self"
  )
  match trivialDischarge(g) {
    case Some(Discharged) -> {
    }
    case _ -> {
      assertTrue(false, "trivial-implies-self: expected Discharged")
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. parseModel from solver.
// ─────────────────────────────────────────────────────────────────────────────
func testParseModelEmpty(): Unit {
  val result = parseModel("")
  assertEqualInt(result.count, 0, "parse-model-empty")
}

func testParseModelOneDef(): Unit {
  val modelText = "(model\n(define-fun x () Int\n  7)\n)"
  val result = parseModel(modelText)
  assertEqualInt(result.count, 1, "parse-model-one-def: count")
  assertEqual(result[0].name, "x", "parse-model-one-def: name")
  assertEqual(result[0].sort, "Int", "parse-model-one-def: sort")
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. proveSource — pipeline smoke tests (no SMT solver required).
// ─────────────────────────────────────────────────────────────────────────────
func testProveRuntimeCheckedNoGoals(): Unit {
  val src = "package P\nfunc f(): Int { 42 }\n"
  val summary = prove(src)
  match summary.level {
    case VLRuntimeChecked -> {
    }
    case _ -> {
      assertTrue(false, "prove-rc: expected VLRuntimeChecked")
    }
  }
  assertEqualInt(summaryTotalCount(summary), 0, "prove-rc: no goals")
  assertTrue(not summaryHasFailure(summary), "prove-rc: no failure")
  assertTrue(not summaryHasErrorDiag(summary), "prove-rc: no error diags")
}

func testProveExplicitRuntimeChecked(): Unit {
  val src = "@runtime_checked\npackage P\nfunc g(): Bool { true }\n"
  val summary = prove(src)
  match summary.level {
    case VLRuntimeChecked -> {
    }
    case _ -> {
      assertTrue(false, "prove-explicit-rc: expected VLRuntimeChecked")
    }
  }
  assertEqualInt(summaryTotalCount(summary), 0, "prove-explicit-rc: no goals")
}

func testTrivialDischargeGteRefl(): Unit {
  // Test that BOpGte with equal TLit args is tautological.
  val zero = TLit(value = VLInt(n = 0i64), sort = SInt)
  val gteRefl = TBuiltin(op = BOpGte, args = termList2(zero, zero))
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  val g = Goal(
    hypotheses = hyps,
    conclusion = gteRefl,
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "gte-refl"
  )
  match trivialDischarge(g) {
    case Some(Discharged) -> {
    }
    case _ -> {
      assertTrue(false, "trivial-gte-refl: expected Discharged")
    }
  }
}

func testProveProofRequiredNoContracts(): Unit {
  // A @proof_required function with a loop invariant generates VCs that
  // the trivial discharger closes (establish: 0 >= 0; preserve: i+1 >= 0
  // under i >= 0 ∧ i < 3).
  val src = "@proof_required\npackage P\nfunc f(): Int {\n  var i = 0\n  while i < 3\n    invariant: i >= 0\n  {\n    i = i + 1\n  }\n  i\n}\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "prove-pr-no-contracts: expected VLProofRequired")
    }
  }
  assertTrue(not summaryHasErrorDiag(summary), "prove-pr-no-contracts: no error diags")
}

func testProveParseError(): Unit {
  val src = "package P\nfunc broken(: Int { 0 }\n"
  val summary = prove(src)
  assertTrue(summaryHasErrorDiag(summary), "prove-parse-error: has error diag")
  assertEqualInt(summaryTotalCount(summary), 0, "prove-parse-error: no goals")
}

// #336: aspect weaving runs before VC generation, so the verifier sees
// the wrapper's composed contracts and the around body that the runtime
// actually executes — V0031 is retired and the proof obligations come
// from the woven body.
func testProveAspectWeaveNoV0031(): Unit {
  // Aspect `Trivial` matches `compute` and adds a tautological
  // `ensures: true` clause to the wrapper.  Before #336 this fired
  // V0031 (and the bare body, not the wrapper, was "proven"); after
  // #336 the verifier sees the woven wrapper, no V0031 fires, and
  // the trivial discharger closes the obligations on the woven body.
  val src = "@proof_required\npackage P\n" + "aspect Trivial {\n" + "  matches: name like \"compute*\"\n" +
    "  ensures: true\n" +
    "  around(args) -> ret { proceed(args) }\n" +
    "}\n" +
    "func compute(x: in Int): Int { x }\n"
  val summary = prove(src)
  assertTrue(not summaryHasErrorDiag(summary), "aspect-weave-noV0031: no error diags")
  // V0031 must not appear — the verifier walks the woven body.
  var hasV0031 = false
  var di = 0
  while di < summary.diagnostics.count {
    if summary.diagnostics[di].code == "V0031" {
      hasV0031 = true
    }
    di = di + 1
  }
  assertTrue(not hasV0031, "aspect-weave-noV0031: V0031 retired (weaver runs pre-VCgen)")
}

// #336: with no aspect block, the verifier and weaver behave identically
// — the pre-existing prove-pr-no-contracts smoke still holds.
func testProveNoAspectStillWorks(): Unit {
  val src = "@proof_required\npackage P\nfunc f(): Int { 0 }\n"
  val summary = prove(src)
  assertTrue(not summaryHasErrorDiag(summary), "no-aspect-still-works: no error diags")
}

func testProveProtectedTypeInvariantHolds(): Unit {
  // An entry with an empty body trivially preserves the invariant:
  // WP(n>=0, {}) = n>=0, which is the requires hypothesis — discharged.
  val src = "@proof_required\npackage P\nprotected type Counter {\n  var n: Int\n  invariant: n >= 0\n  entry noop(): Unit { }\n}\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "prot-inv-holds: expected VLProofRequired")
    }
  }
  assertTrue(not summaryHasFailure(summary), "prot-inv-holds: no failure")
  assertTrue(not summaryHasErrorDiag(summary), "prot-inv-holds: no error diags")
}

func testProveProtectedTypeInvariantViolated(): Unit {
  // An assert after a contradicting assignment produces an unresolvable side
  // goal that the trivial discharger cannot close.
  val src = "@proof_required\npackage P\nprotected type Counter {\n  var n: Int\n  invariant: n >= 0\n  entry bad(): Unit {\n    n = 0 - 1\n    assert(n >= 0)\n  }\n}\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "prot-inv-violated: expected VLProofRequired")
    }
  }
  assertTrue(summaryHasFailure(summary), "prot-inv-violated: has failure")
}

func testProveProtectedFuncContractViolated(): Unit {
  // `goalsForFile`'s `IProtected` arm dispatches `PMEntry` through
  // `goalsForEntry` (which augments with invariants) and `PMFunc`
  // through `goalsForProtectedFunc` (which uses the helper's own
  // contracts unaugmented).  The existing
  // `testProveProtectedType*Invariant*` tests only exercise the
  // `PMEntry` route.  Pin the `PMFunc` route by declaring a helper
  // whose ensures clause is trivially unprovable (#664).
  val src = "@proof_required\npackage P\n" + "protected type Counter {\n" + "  var n: Int\n" + "  invariant: n >= 0\n" +
    "  func helper(): Int requires: true ensures: result < 0 { 0 }\n" +
    "}\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "prot-func-violated: expected VLProofRequired")
    }
  }
  assertTrue(summaryHasFailure(summary), "prot-func-violated: PMFunc with unprovable ensures has failure")
}

// `..= hi` smoke: verifier accepts the half-open AST without crashing (RBKLowerBound is parser-unreachable today; theory.l keeps it defensive).
func testProveRangeBoundUpperOnly(): Unit {
  val src = "@proof_required\npackage P\ntype Pct = Int range ..= 100\nfunc clip(x: in Pct): Int { return x }\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "range-upper-only: expected VLProofRequired")
    }
  }
  assertTrue(not summaryHasErrorDiag(summary), "range-upper-only: no error diags")
}

// #4848: a `val` binding annotated with an inline range refinement now
// carries a range hypothesis into the WP goal (vcgen.l LBVal case). `x` is
// constrained in-range by `requires:` (an inline refinement is transparent
// for type equivalence — docs/01 §2.2 — so assigning `x` to `p` inserts no
// runtime/proof check of its own; the `requires:` is what makes the
// assignment sound), but WITHOUT `p`'s own range hypothesis flowing into the
// WP goal, the postcondition `result <= 100` doesn't obviously follow from
// `p`'s otherwise-unconstrained `Int` slot — the point of this test is that
// discharge succeeds only because `rangeHypotheses` attaches `p`'s declared
// bound directly, not by re-deriving it from `x`'s `requires:` through the
// assignment.
func testProveValBindingRangeHypothesis(): Unit {
  val src = "@proof_required\npackage P\nfunc clip(x: in Int): Int\n  requires: x >= 0 and x <= 100\n  ensures: result >= 0 and result <= 100\n{\n  val p: Int range 0 ..= 100 = x\n  return p\n}\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "val-range-hyp: expected VLProofRequired")
    }
  }
  assertTrue(not summaryHasErrorDiag(summary), "val-range-hyp: no error diags")
  assertTrue(not summaryHasFailure(summary), "val-range-hyp: ensures discharges using the val's range hypothesis")
}

// #4848: a protected-type entry with a range-typed field. `goalsForProtectedEntry`
// now calls `rangeHypothesesForTerm` per field and threads the result through
// `goalsForFunctionWithExtraHyps`, so an entry's `ensures:` clause referencing
// the field's bound is provable purely from the field's declared range.
func testProveProtectedTypeRangeFieldHypothesis(): Unit {
  val src = "@proof_required\npackage P\nprotected type Meter {\n  var level: Int range 0 ..= 100\n  entry read(): Int requires: true ensures: result >= 0 and result <= 100 {\n    level\n  }\n}\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "prot-range-field-hyp: expected VLProofRequired")
    }
  }
  assertTrue(not summaryHasErrorDiag(summary), "prot-range-field-hyp: no error diags")
  assertTrue(
    not summaryHasFailure(summary),
    "prot-range-field-hyp: ensures discharges from the field's range hypothesis"
  )
}

// #735/#746 sort-name smoke: two same-shape records compile through `qualifiedDatatypeName` without crash.
func testProveSortNamespacing(): Unit {
  val src = "@proof_required\npackage P\nrecord A { x: Int }\nrecord B { x: Int }\nfunc id(a: in A): A { return a }\n"
  val summary = prove(src)
  match summary.level {
    case VLProofRequired -> {
    }
    case _ -> {
      assertTrue(false, "sort-namespace: expected VLProofRequired")
    }
  }
  assertTrue(not summaryHasErrorDiag(summary), "sort-namespace: no error diags")
}

// #752: pin the collision scenario that motivated the `.` separator in
// `qualifiedDatatypeName`.  With a `_` separator, segments
// `["Pkg_A", "Foo"]` and `["Pkg", "A_Foo"]` would both render as
// "Pkg_A_Foo" — the join is now `.`-separated, so the two paths
// produce distinct sort names ("Pkg_A.Foo" vs "Pkg.A_Foo").
func testQualifiedDatatypeNameNoCollision(): Unit {
  val left: List[String] = newList()
  left.add("Pkg_A")
  left.add("Foo")
  val right: List[String] = newList()
  right.add("Pkg")
  right.add("A_Foo")
  val l = qualifiedDatatypeName(left)
  val r = qualifiedDatatypeName(right)
  assertEqual(l, "Pkg_A.Foo", "left rendered as Pkg_A.Foo")
  assertEqual(r, "Pkg.A_Foo", "right rendered as Pkg.A_Foo")
  assertTrue(l != r, "the two rendered names are distinct (no `_`-join collision)")
}

func testSummaryHelpers(): Unit {
  // Build a ProofSummary manually to test helpers.
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  val g = Goal(
    hypotheses = hyps,
    conclusion = trueT(),
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "test"
  )
  val r1 = ProofResult(goal = g, outcome = Discharged, translated = true, decidedBy = "", response = "")
  val r2 = ProofResult(
    goal = g,
    outcome = Unknown(reason = "no solver"),
    translated = true,
    decidedBy = "",
    response = ""
  )
  val results: List[ProofResult] = newList()
  val r3 = ProofResult(
    goal = g,
    outcome = Counterexample(model = "(model)"),
    translated = true,
    decidedBy = "",
    response = ""
  )
  results.add(r1)
  results.add(r2)
  results.add(r3)
  val diags: List[Diagnostic] = newList()
  // A vacuity check is not an obligation: its outcome is in no count (#8307).
  val checks: List[ProofResult] = newList()
  checks.add(
    ProofResult(goal = g, outcome = Unknown(reason = "timeout"), translated = true, decidedBy = "", response = "")
  )
  val summary = ProofSummary(level = VLProofRequired, diagnostics = diags, results = results, vacuityChecks = checks)
  assertEqualInt(summaryTotalCount(summary), 3, "summary-total-3")
  assertEqualInt(summaryDischargedCount(summary), 1, "summary-discharged-1")
  assertEqualInt(summaryUnknownCount(summary), 1, "summary-unknown-1")
  assertEqualInt(summaryCounterexampleCount(summary), 1, "summary-counterexample-1")
  assertTrue(summaryHasFailure(summary), "summary-has-failure")
  assertTrue(summaryHasCounterexample(summary), "summary-has-counterexample")
  assertTrue(not summaryHasErrorDiag(summary), "summary-no-error-diag")
}

func summaryHasDiagCode(s: in ProofSummary, code: in String): Bool {
  var i = 0
  while i < s.diagnostics.count {
    if s.diagnostics[i].code == code {
      return true
    }
    i = i + 1
  }
  false
}

// #3298: a @proof_required async function carrying a contract clause must be
// rejected with V0032, not silently verified against an opaqued body.
func testProveAsyncContractRejected(): Unit {
  val src = "@proof_required\npackage P\nasync func f(x: in Int): Int requires: x > 0 ensures: result > 0 { x }\n"
  val summary = prove(src)
  assertTrue(summaryHasDiagCode(summary, "V0032"), "async-contract: V0032 emitted")
  assertTrue(summaryHasErrorDiag(summary), "async-contract: error diag present")
  // No vacuous/opaque goals are generated for the rejected function.
  assertEqualInt(summaryTotalCount(summary), 0, "async-contract: no goals")
}

// #3298: a @proof_required async function WITHOUT contracts is unaffected —
// no V0032, and it verifies normally.
func testProveAsyncNoContractAllowed(): Unit {
  val src = "@proof_required\npackage P\nasync func f(x: in Int): Int { x }\n"
  val summary = prove(src)
  assertTrue(not summaryHasDiagCode(summary, "V0032"), "async-no-contract: no V0032")
  assertTrue(not summaryHasErrorDiag(summary), "async-no-contract: no error diags")
}

// #3298 regression: a synchronous @proof_required function with contracts must
// still take the normal VC-generation path — the guard fires only for
// async/yield bodies, so no V0032 and goals are still produced.
func testProveSyncContractStillVerifies(): Unit {
  val src = "@proof_required\npackage P\nfunc f(x: in Int): Int requires: x >= 0 ensures: result >= 0 { x }\n"
  val summary = prove(src)
  assertTrue(not summaryHasDiagCode(summary, "V0032"), "sync-contract: no V0032")
  assertTrue(summaryTotalCount(summary) > 0, "sync-contract: goals generated (normal path)")
}

// #3298: a @proof_required generator (async + yield) carrying a contract is
// rejected with V0032 like any other async contract-bearer.
func testProveGeneratorContractRejected(): Unit {
  val src = "@proof_required\npackage P\nasync func gen(): Int ensures: result >= 0 {\n  yield 1\n  0\n}\n"
  val summary = prove(src)
  assertTrue(summaryHasDiagCode(summary, "V0032"), "generator-contract: V0032 emitted")
  assertTrue(summaryHasErrorDiag(summary), "generator-contract: error diag present")
}

// Trailing expression body: `result` must carry the declared return sort, not Unit.
// Without the fix the `result` TVar had sort `Unit` and the ensures discharged as
// V0007 (solver: unknown) rather than Discharged.
func testProveTrailingExprResultSort(): Unit {
  val src = "@proof_required\npackage P\n" + "func identity(x: in Int): Int ensures: result == x { x }\n"
  val summary = prove(src)
  assertTrue(
    not summaryHasDiagCode(summary, "V0007"),
    "trailing-expr-result: no V0007 (result sort was Unit before fix)"
  )
  assertTrue(not summaryHasFailure(summary), "trailing-expr-result: goal discharged")
  assertTrue(summaryTotalCount(summary) > 0, "trailing-expr-result: at least one goal generated")
}

// ─────────────────────────────────────────────────────────────────────────────
// Test items
// ─────────────────────────────────────────────────────────────────────────────
test "smt sort bool" {
  testSmtSortBool()
}

test "smt sort int" {
  testSmtSortInt()
}

test "smt sort float32" {
  testSmtSortFloat32()
}

test "smt sort string" {
  testSmtSortString()
}

test "smt sort bitvec" {
  testSmtSortBitVec()
}

test "smt sort datatype" {
  testSmtSortDatatype()
}

test "smt sort slice" {
  testSmtSortSlice()
}

test "smt sanitize alpha" {
  testSmtSanitizeAlpha()
}

test "smt sanitize with dot" {
  testSmtSanitizeWithDot()
}

test "smt sanitize special" {
  testSmtSanitizeSpecial()
}

test "smt term bool true" {
  testSmtTermBoolTrue()
}

test "smt term bool false" {
  testSmtTermBoolFalse()
}

test "smt term var" {
  testSmtTermVar()
}

test "smt term int lit" {
  testSmtTermIntLit()
}

test "smt term neg int lit" {
  testSmtTermNegIntLit()
}

test "smt term add" {
  testSmtTermAdd()
}

test "smt term not" {
  testSmtTermNot()
}

test "smt term ite" {
  testSmtTermIte()
}

test "smt goal contains preamble" {
  testSmtGoalContainsPreamble()
}

test "term eq same" {
  testTermEqSame()
}

test "term eq diff" {
  testTermEqDiff()
}

test "term eq lit" {
  testTermEqLit()
}

test "term eq lit diff" {
  testTermEqLitDiff()
}

test "subst term tforall capture" {
  testSubstTermTForallCapture()
}

test "subst term texists capture" {
  testSubstTermTExistsCapture()
}

test "subst term no capture" {
  testSubstTermNoCapture()
}

test "trivial discharge true" {
  testTrivialDischargeTrue()
}

test "trivial discharge hyp" {
  testTrivialDischargeHyp()
}

test "trivial discharge false none" {
  testTrivialDiscargeFalseNone()
}

test "trivial discharge reflexive eq" {
  testTrivialDischargeReflexiveEq()
}

test "trivial discharge implies self" {
  testTrivialDischargeImpliesSelf()
}

test "trivial discharge gte refl" {
  testTrivialDischargeGteRefl()
}

test "parse model empty" {
  testParseModelEmpty()
}

test "parse model one def" {
  testParseModelOneDef()
}

test "prove runtime checked no goals" {
  testProveRuntimeCheckedNoGoals()
}

test "prove explicit runtime checked" {
  testProveExplicitRuntimeChecked()
}

test "prove proof required no contracts" {
  testProveProofRequiredNoContracts()
}

test "prove parse error" {
  testProveParseError()
}

test "prove aspect weave no V0031" {
  testProveAspectWeaveNoV0031()
}

test "prove no aspect still works" {
  testProveNoAspectStillWorks()
}

test "prove protected type invariant holds" {
  testProveProtectedTypeInvariantHolds()
}

test "prove protected type invariant violated" {
  testProveProtectedTypeInvariantViolated()
}

test "prove protected func contract violated" {
  testProveProtectedFuncContractViolated()
}

test "prove range bound upper only" {
  testProveRangeBoundUpperOnly()
}

test "prove val binding range hypothesis" {
  testProveValBindingRangeHypothesis()
}

test "prove protected type range field hypothesis" {
  testProveProtectedTypeRangeFieldHypothesis()
}

test "prove sort namespacing" {
  testProveSortNamespacing()
}

test "qualified datatype name no collision" {
  testQualifiedDatatypeNameNoCollision()
}

test "summary helpers" {
  testSummaryHelpers()
}

test "prove async contract rejected" {
  testProveAsyncContractRejected()
}

test "prove async no contract allowed" {
  testProveAsyncNoContractAllowed()
}

test "prove sync contract still verifies" {
  testProveSyncContractStillVerifies()
}

test "prove generator contract rejected" {
  testProveGeneratorContractRejected()
}

test "prove trailing expr result sort" {
  testProveTrailingExprResultSort()
}

// A `break` leaves a loop without the invariant or the negated condition, so
// the verifier's post-loop assumption (`invariant and not cond`) would be
// unsound on that path. The verifier does not model `break`: it falls into
// the generic V0026 "unsupported statement" error, so a proof through one fails rather than discharging
// against the wrong assumption. Supporting `break` must drop that
// assumption for a loop that can break (#7396).
test "a proof through a loop break is rejected, not discharged (#7396)" {
  val src = "@proof_required\npackage Br\n\nfunc f(n: in Int): Int\n  ensures: result >= 0\n{\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n    if i == 3 {\n      i = -1\n      break\n    }\n    i = i + 1\n  }\n  i\n}\n"
  val summary = prove(src)
  assertTrue(summaryHasErrorDiag(summary), "break is a V0026 error, so the proof fails")
  var sawV0026 = false
  var i = 0
  while i < summary.diagnostics.count {
    if summary.diagnostics[i].code == "V0026" {
      sawV0026 = true
    }
    i = i + 1
  }
  assertTrue(sawV0026, "the error is V0026")
}

// ─────────────────────────────────────────────────────────────────────────────
// Unsigned literals, ranges and operators (#7848); signed minimum literals
// (#7853).  The prove-level cases need a real solver (z3 on CI), like the
// protected-entry range goal above.
// ─────────────────────────────────────────────────────────────────────────────
func provePkg(body: in String): ProofSummary {
  prove("@proof_required(unbounded_arithmetic)\npackage U\n" + body)
}

func assertDischarged(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryTotalCount(s) > 0, label + ": goals generated")
  assertTrue(not summaryHasErrorDiag(s), label + ": no error diagnostics" + diagnosticMessages(s))
  assertTrue(not summaryHasFailure(s), label + ": every goal discharged")
}

func diagnosticMessages(s: in ProofSummary): String {
  var text = ""
  var i = 0
  while i < s.diagnostics.count {
    text = text + " [" + s.diagnostics[i].code + ": " + s.diagnostics[i].message + "]"
    i = i + 1
  }
  text
}

func assertRefuted(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasCounterexample(s), label + ": the solver finds a counterexample")
  assertTrue(not summaryHasDiagCode(s, "V0033"), label + ": the obligation is translatable")
}

func assertUntranslatable(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasDiagCode(s, "V0033"), label + ": V0033 reported")
  assertTrue(summaryHasErrorDiag(s), label + ": the proof fails closed")
}

func bvVar(name: in String, w: in Int): Term {
  TVar(name = name, sort = SBitVec(width = w))
}

test "smt renders unsigned constants as bitvectors of their width (#7848)" {
  val max64 = TLit(value = VLBitVec(bits = -1i64, width = 64), sort = SBitVec(width = 64))
  assertEqual(smtRenderTerm(max64), "(_ bv18446744073709551615 64)", "u64 max is its unsigned value")
  val signBit64 = TLit(value = VLBitVec(bits = -9223372036854775807i64 - 1i64, width = 64), sort = SBitVec(width = 64))
  assertEqual(smtRenderTerm(signBit64), "(_ bv9223372036854775808 64)", "u64 sign bit")
  val max32 = TLit(value = VLBitVec(bits = 4294967295i64, width = 32), sort = SBitVec(width = 32))
  assertEqual(smtRenderTerm(max32), "(_ bv4294967295 32)", "u32 max")
  assertEqual(unsignedLongToString(-2i64), "18446744073709551614", "unsigned decimal of -2")
  assertEqual(unsignedLongToString(0i64), "0", "unsigned decimal of 0")
}

test "smt renders unsigned ordering, division and remainder with the unsigned bitvector operators (#7848)" {
  val x = bvVar("x", 32)
  val y = bvVar("y", 32)
  assertEqual(smtRenderTerm(TBuiltin(op = BOpLt, args = termList2(x, y))), "(bvult x y)", "<")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpLte, args = termList2(x, y))), "(bvule x y)", "<=")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpGt, args = termList2(x, y))), "(bvugt x y)", ">")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpGte, args = termList2(x, y))), "(bvuge x y)", ">=")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpDiv, args = termList2(x, y))), "(bvudiv x y)", "/")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpMod, args = termList2(x, y))), "(bvurem x y)", "%")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpAdd, args = termList2(x, y))), "(bvadd x y)", "+")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpSub, args = termList2(x, y))), "(bvsub x y)", "-")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpMul, args = termList2(x, y))), "(bvmul x y)", "*")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpEq, args = termList2(x, y))), "(= x y)", "==")
}

test "an integer constant next to an unsigned operand becomes a bitvector; a signed variable does not (#7848)" {
  val x = bvVar("x", 32)
  match unifyOperands(x, TLit(value = VLInt(n = 3000000000i64), sort = SInt)) {
    case Ok(p) -> assertEqual(smtRenderTerm(p.rhs), "(_ bv3000000000 32)", "literal takes the operand's width")
    case Err(r) -> assertTrue(false, "unify literal: " + r)
  }
  match unifyOperands(x, TLit(value = VLInt(n = -1i64), sort = SInt)) {
    case Ok(_) -> assertTrue(false, "a negative constant is not a UInt")
    case Err(_) -> ()
  }
  match unifyOperands(x, TLit(value = VLInt(n = 4294967296i64), sort = SInt)) {
    case Ok(_) -> assertTrue(false, "2^32 does not fit a UInt")
    case Err(_) -> ()
  }
  match unifyOperands(x, TVar(name = "i", sort = SInt)) {
    case Ok(_) -> assertTrue(false, "a UInt and an Int variable have no common sort")
    case Err(_) -> ()
  }
  match unifyOperands(x, bvVar("u", 64)) {
    case Ok(p) -> assertEqual(smtRenderTerm(p.lhs), "((_ zero_extend 32) x)", "UInt widens to ULong by zero-extension")
    case Err(r) -> assertTrue(false, "widen: " + r)
  }
  match unifyOperands(bvVar("b", 8), TVar(name = "i", sort = SInt)) {
    case Ok(p) -> assertEqual(smtRenderTerm(p.lhs), "(bv2nat b)", "Byte widens into the signed chain by value")
    case Err(r) -> assertTrue(false, "byte widen: " + r)
  }
}

test "a UInt literal above the sign bit is ordered unsigned (#7848)" {
  assertDischarged(
    "func f(x: in UInt): UInt\n  requires: x > 3000000000\n  ensures: result >= 2147483648\n{\n  x\n}\n",
    "u32-order-discharge"
  )
  assertRefuted(
    "func f(x: in UInt): UInt\n  requires: x > 3000000000\n  ensures: result < 2147483648\n{\n  x\n}\n",
    "u32-order-refute"
  )
}

test "a ULong literal above the sign bit is its unsigned value (#7848)" {
  assertDischarged(
    "func g(x: in ULong): ULong\n  requires: x >= 18446744073709551615u64\n  ensures: result == 18446744073709551615u64\n{\n  x\n}\n",
    "u64-max-discharge"
  )
  assertDischarged(
    "func g(x: in ULong): ULong\n  requires: x > 9223372036854775807\n  ensures: result >= 0x8000_0000_0000_0000u64\n{\n  x\n}\n",
    "u64-sign-bit-discharge"
  )
  assertRefuted(
    "func g(x: in ULong): ULong\n  requires: x > 9223372036854775807\n  ensures: result < 9223372036854775807\n{\n  x\n}\n",
    "u64-sign-bit-refute"
  )
}

test "an unsigned range subtype's bounds are folded unsigned (#7848)" {
  val big = "ULong range 9223372036854775808u64 ..= 18446744073709551615u64"
  assertDischarged(
    "func h(x: in " + big + "): ULong\n  ensures: result > 9223372036854775807u64\n{\n  x\n}\n",
    "u64-range-discharge"
  )
  assertRefuted(
    "func h(x: in " + big + "): ULong\n  ensures: result < 18446744073709551615u64\n{\n  x\n}\n",
    "u64-range-refute"
  )
  val small = "UInt range 0 ..= 100"
  assertDischarged("func c(x: in UInt): " + small + "\n  requires: x <= 100\n{\n  x\n}\n", "u32-range-result-discharge")
  assertRefuted("func c(x: in UInt): " + small + "\n  requires: x <= 101\n{\n  x\n}\n", "u32-range-result-refute")
  assertUntranslatable("func c(x: in UInt): UInt range -1 ..= 5\n{\n  x\n}\n", "negative-unsigned-bound")
  assertUntranslatable("func c(x: in UInt): UInt range 0 ..= 4294967296\n{\n  x\n}\n", "over-wide-unsigned-bound")
}

test "a counterexample over a bitvector sort keeps the whole sort (#7848)" {
  val model = "sat\n(\n  (define-fun x () (_ BitVec 32)\n    #x00000000)\n)\n"
  val bindings = parseModel(model)
  assertEqualInt(bindings.count, 1, "one binding")
  assertEqual(bindings[0].sort, "(_ BitVec 32)", "the sort is the full bitvector sort")
  assertEqual(bindings[0].value, "#x00000000", "the value")
}

test "unsigned division and remainder are unsigned (#7848)" {
  assertDischarged(
    "func half(x: in UInt): UInt\n  requires: x == 4294967295\n  ensures: result == 2147483647\n{\n  x / 2\n}\n",
    "udiv-discharge"
  )
  assertRefuted(
    "func half(x: in UInt): UInt\n  requires: x == 4294967295\n  ensures: result == 0\n{\n  x / 2\n}\n",
    "udiv-refute-signed-reading"
  )
  assertDischarged(
    "func rem(x: in UInt): UInt\n  requires: x == 4294967295\n  ensures: result == 5\n{\n  x % 10\n}\n",
    "urem-discharge"
  )
  assertDischarged("func half2(x: in UInt): UInt\n  ensures: result <= x\n{\n  x / 2\n}\n", "udiv-bound")
}

test "unsigned widening zero-extends and wraps are modelled (#7848)" {
  assertDischarged(
    "func w(a: in UInt, b: in ULong): ULong\n  requires: a == 4294967295 and b == 1\n  ensures: result == 4294967296\n{\n  a + b\n}\n",
    "zero-extend-discharge"
  )
  assertRefuted(
    "func w(a: in UInt, b: in ULong): ULong\n  requires: a == 4294967295 and b == 1\n  ensures: result == 0\n{\n  a + b\n}\n",
    "zero-extend-refute"
  )
  assertDischarged(
    "func bytes(b: in Byte): Byte\n  requires: b >= 200\n  ensures: result > 199\n{\n  b\n}\n",
    "byte-literal-discharge"
  )
}

test "checked arithmetic proves unsigned operations do not wrap (#7848)" {
  val checked = "@proof_required(checked_arithmetic)\npackage C\n"
  val bad = prove(checked + "func inc(x: in UInt): UInt\n{\n  x + 1\n}\n")
  assertTrue(summaryHasCounterexample(bad), "x + 1 can wrap")
  val good = prove(checked + "func inc(x: in UInt): UInt\n  requires: x < 4294967295\n{\n  x + 1\n}\n")
  assertTrue(not summaryHasFailure(good) and not summaryHasErrorDiag(good), "x + 1 cannot wrap below the maximum")
  val sub = prove(checked + "func dec(x: in UInt): UInt\n{\n  x - 1\n}\n")
  assertTrue(summaryHasCounterexample(sub), "x - 1 can wrap below zero")
  val mul = prove(checked + "func dbl(x: in UInt): UInt\n  requires: x <= 2147483647\n{\n  x * 2\n}\n")
  assertTrue(not summaryHasFailure(mul) and not summaryHasErrorDiag(mul), "x * 2 cannot wrap below 2^31")
}

test "an obligation that mixes unsigned and signed operands fails closed (#7848)" {
  assertUntranslatable("func m(a: in UInt, i: in Int): Bool\n  ensures: result\n{\n  a < i\n}\n", "uint-vs-int")
  assertUntranslatable("func n(): UInt\n  ensures: result == 1\n{\n  -1\n}\n", "negative-literal-as-uint")
  assertUntranslatable("func neg(x: in UInt): UInt\n  ensures: result == 0\n{\n  -x\n}\n", "unsigned-negation")
}

test "Long.MinValue is negative, however it is spelled (#7853)" {
  assertDischarged("func mn(): Long\n  ensures: result < 0\n{\n  -9223372036854775808\n}\n", "long-min-discharge")
  assertRefuted("func mn(): Long\n  ensures: result > 0\n{\n  -9223372036854775808\n}\n", "long-min-refute")
  assertDischarged(
    "func mh(): Long\n  ensures: result == 0 - 9223372036854775807 - 1\n{\n  -0x8000_0000_0000_0000\n}\n",
    "long-min-hex-discharge"
  )
  assertRefuted("func mh(): Long\n  ensures: result >= 0\n{\n  -0x8000_0000_0000_0000\n}\n", "long-min-hex-refute")
  val s = provePkg("func mn(): Long\n  ensures: result < 0\n{\n  -9223372036854775808\n}\n")
  assertTrue(s.results.count > 0, "long-min: a goal")
  val smt = smtRenderGoal(s.results[0].goal)
  assertTrue(smt.contains("(- 9223372036854775808)"), "long-min is one negative SMT constant")
  assertTrue(not smt.contains("-9223372036854775808"), "no bare negative numeral")
}

test "a signed suffix's minimum is one negative constant (#7853)" {
  assertDischarged(
    "func mi(): Int\n  ensures: result == 0 - 2147483647 - 1\n{\n  -2147483648i32\n}\n",
    "i32-min-discharge"
  )
  assertRefuted("func mi(): Int\n  ensures: result > 0\n{\n  -2147483648i32\n}\n", "i32-min-refute")
  assertDischarged("func mb(): Int\n  ensures: result == 0 - 128\n{\n  -128i8\n}\n", "i8-min-discharge")
  assertRefuted("func mb(): Int\n  ensures: result == 128\n{\n  -128i8\n}\n", "i8-min-refute")
  assertDischarged("func ml(): Long\n  ensures: result < 0\n{\n  -9223372036854775808i64\n}\n", "i64-min-discharge")
}

test "a range bound at Long.MinValue is folded signed (#7853)" {
  val neg = "Long range -9223372036854775808 ..= -1"
  assertDischarged("func k(x: in " + neg + "): Long\n  ensures: result < 0\n{\n  x\n}\n", "min-bound-discharge")
  assertRefuted(
    "func k(x: in " + neg + "): Long\n  ensures: result > -9223372036854775808\n{\n  x\n}\n",
    "min-bound-refute"
  )
}

test "a literal bound, assigned or passed at an unsigned type takes that type (#7848)" {
  assertDischarged(
    "func v(): UInt\n  ensures: result == 2147483647\n{\n  val y: UInt = 4294967295\n  y / 2\n}\n",
    "val-binding"
  )
  assertDischarged(
    "func a(): UInt\n  ensures: result == 5\n{\n  var z: UInt = 1\n  z = 4294967295\n  z % 10\n}\n",
    "var-assignment"
  )
  assertDischarged(
    "func callee(x: in UInt): UInt\n  requires: x > 2147483648\n  ensures: result == x\n{\n  x\n}\n" +
      "func caller(): UInt\n  ensures: result > 2147483648\n{\n  callee(4294967295)\n}\n",
    "call-argument"
  )
  assertRefuted(
    "func v(): UInt\n  ensures: result == 0\n{\n  val y: UInt = 4294967295\n  y / 2\n}\n",
    "val-binding-refute"
  )
}

test "a signed variable passed at an unsigned parameter fails closed (#7848)" {
  val callee = "func callee(x: in UInt): UInt\n  requires: x > 2147483648\n  ensures: result == x\n{\n  x\n}\n"
  assertUntranslatable(
    callee +
      "func caller(i: in Int): UInt\n  requires: i > 2147483648\n  ensures: result > 2147483648\n{\n  callee(i)\n}\n",
    "signed-variable-argument"
  )
  assertUntranslatable(
    callee +
      "func caller(i: in Int): UInt\n  requires: i > 0\n  ensures: result > 2147483648\n{\n  callee(i + 2147483648)\n}\n",
    "signed-expression-argument"
  )
}

func intVar(name: in String): Term {
  TVar(name = name, sort = SInt)
}

test "smt renders signed / and % through the truncating definitions (#7870)" {
  val a = intVar("a")
  val b = intVar("b")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpDiv, args = termList2(a, b))), "(lyric!tdiv a b)", "signed /")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpMod, args = termList2(a, b))), "(lyric!trem a b)", "signed %")
  val r = TVar(name = "r", sort = SFloat64)
  assertEqual(
    smtRenderTerm(TBuiltin(op = BOpRealDiv, args = termList2(r, r))),
    "(fp.div RNE r r)",
    "float / rounds to nearest-even"
  )
  val preamble = smtRenderPreamble()
  assertTrue(
    preamble.contains(
      "(define-fun lyric!tdiv ((a Int) (b Int)) Int (ite (= b 0) (div a 0) (ite (= (>= a 0) (>= b 0)) (div (abs a) (abs b)) (- (div (abs a) (abs b))))))"
    ),
    "tdiv is defined in the preamble"
  )
  assertTrue(
    preamble.contains(
      "(define-fun lyric!trem ((a Int) (b Int)) Int (ite (= b 0) (mod a 0) (- a (* b (lyric!tdiv a b)))))"
    ),
    "trem is defined in the preamble"
  )
  val s = provePkg("func q(a: in Int, b: in Int): Int\n  requires: b != 0\n  ensures: result == a / b\n{\n  a / b\n}\n")
  assertTrue(s.results.count > 0, "q: a goal")
  val smt = smtRenderGoal(s.results[0].goal)
  assertTrue(smt.contains("(lyric!tdiv a b)"), "a goal divides through tdiv")
  assertTrue(not smt.contains("(div a b)"), "no Euclidean div of the operands")
}

func divBody(op: in String, a: in String, b: in String, post: in String): String {
  "func f(a: in Int, b: in Int): Int\n  requires: a == " + a + " and b == " + b + "\n  ensures: " + post + "\n{\n  a " +
    op +
    " b\n}\n"
}

test "signed / truncates toward zero (#7870)" {
  assertDischarged(divBody("/", "-7", "2", "result == -3"), "neg-by-pos-discharge")
  assertRefuted(divBody("/", "-7", "2", "result == -4"), "neg-by-pos-euclidean-refute")
  assertDischarged(divBody("/", "7", "-2", "result == -3"), "pos-by-neg-discharge")
  assertRefuted(divBody("/", "7", "-2", "result == -4"), "pos-by-neg-floor-refute")
  assertDischarged(divBody("/", "-7", "-2", "result == 3"), "neg-by-neg-discharge")
  assertRefuted(divBody("/", "-7", "-2", "result == 4"), "neg-by-neg-euclidean-refute")
}

test "signed % takes the dividend's sign (#7870)" {
  assertDischarged(divBody("%", "-7", "2", "result == -1"), "neg-by-pos-discharge")
  assertRefuted(divBody("%", "-7", "2", "result == 1"), "neg-by-pos-euclidean-refute")
  assertDischarged(divBody("%", "7", "-2", "result == 1"), "pos-by-neg-discharge")
  assertRefuted(divBody("%", "7", "-2", "result == -1"), "pos-by-neg-floor-refute")
  assertDischarged(divBody("%", "-7", "-2", "result == -1"), "neg-by-neg-discharge")
  assertRefuted(divBody("%", "-7", "-2", "result == 1"), "neg-by-neg-euclidean-refute")
}

test "truncating division satisfies its identities symbolically (#7870)" {
  assertDischarged(
    "func r(a: in Int, b: in Int): Int\n  requires: a < 0 and b != 0 and b != -1\n  ensures: result <= 0\n{\n  a % b\n}\n",
    "negative-dividend-remainder-is-non-positive"
  )
  assertRefuted(
    "func r(a: in Int, b: in Int): Int\n  requires: a < 0 and b != 0 and b != -1\n  ensures: result < 0\n{\n  a % b\n}\n",
    "remainder-can-be-zero"
  )
  assertDischarged(
    "func q(a: in Long, b: in Long): Long\n  requires: b != 0 and b != -1\n  ensures: result == a - b * (a / b)\n{\n  a % b\n}\n",
    "division-identity"
  )
  assertDischarged(
    "func n(a: in Long, b: in Long): Long\n  requires: b != 0 and b != -1\n  ensures: result == 0 - (0 - a) / b\n{\n  a / b\n}\n",
    "negating-the-dividend-negates-the-quotient"
  )
  assertDischarged(
    "func c(x: in Int): Int\n  requires: x == -9\n  ensures: result == -2\n{\n  var y = x\n  y /= 4\n  y\n}\n",
    "compound-assignment"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Signed overflow is checked at the operand's width: 32 bits for `Int`, 64
// for `Long` (D163, #7871).
// ─────────────────────────────────────────────────────────────────────────────
func proveChecked(body: in String): ProofSummary {
  prove("@proof_required(checked_arithmetic)\npackage C\n" + body)
}

func assertCheckedDischarged(body: in String, label: in String): Unit {
  val s = proveChecked(body)
  assertTrue(summaryTotalCount(s) > 0, label + ": goals generated")
  assertTrue(not summaryHasErrorDiag(s), label + ": no error diagnostics")
  assertTrue(not summaryHasFailure(s), label + ": every goal discharged")
}

func assertCheckedRefuted(body: in String, label: in String): Unit {
  val s = proveChecked(body)
  assertTrue(summaryHasCounterexample(s), label + ": the solver finds a counterexample")
  assertTrue(not summaryHasDiagCode(s, "V0033"), label + ": the obligation is translatable")
}

test "Int addition overflows past Int.MaxValue, not Long.MaxValue (#7871)" {
  assertCheckedRefuted("func inc(x: in Int): Int\n{\n  x + 1\n}\n", "int-inc-unconstrained")
  assertCheckedRefuted("func inc(x: in Int): Int\n  requires: x >= 2147483647\n{\n  x + 1\n}\n", "int-inc-at-max")
  assertCheckedDischarged("func inc(x: in Int): Int\n  requires: x < 2147483647\n{\n  x + 1\n}\n", "int-inc-below-max")
  assertCheckedDischarged(
    "func inc(x: in Long): Long\n  requires: x == 2147483647\n{\n  x + 1\n}\n",
    "long-inc-past-int-max"
  )
  assertCheckedRefuted(
    "func inc(x: in Long): Long\n  requires: x == 9223372036854775807\n{\n  x + 1\n}\n",
    "long-inc-at-max"
  )
  assertCheckedDischarged(
    "func inc(x: in Long): Long\n  requires: x < 9223372036854775807\n{\n  x + 1\n}\n",
    "long-inc-below-max"
  )
}

test "Int subtraction, multiplication and negation overflow at Int.MinValue (#7871)" {
  assertCheckedRefuted("func dec(x: in Int): Int\n  requires: x <= -2147483648\n{\n  x - 1\n}\n", "int-dec-at-min")
  assertCheckedDischarged("func dec(x: in Int): Int\n  requires: x > -2147483648\n{\n  x - 1\n}\n", "int-dec-above-min")
  assertCheckedDischarged(
    "func dec(x: in Long): Long\n  requires: x == -2147483648\n{\n  x - 1\n}\n",
    "long-dec-past-int-min"
  )
  assertCheckedRefuted(
    "func dec(x: in Long): Long\n  requires: x == -9223372036854775808\n{\n  x - 1\n}\n",
    "long-dec-at-min"
  )
  assertCheckedRefuted("func neg(x: in Int): Int\n{\n  -x\n}\n", "int-neg-of-min")
  assertCheckedDischarged("func neg(x: in Int): Int\n  requires: x > -2147483648\n{\n  -x\n}\n", "int-neg-above-min")
  assertCheckedRefuted("func neg(x: in Long): Long\n{\n  -x\n}\n", "long-neg-of-min")
  assertCheckedDischarged(
    "func dbl(x: in Int): Int\n  requires: x >= -1073741824 and x <= 1073741823\n{\n  x * 2\n}\n",
    "int-mul-in-range"
  )
  assertCheckedRefuted("func dbl(x: in Int): Int\n  requires: x == 1073741824\n{\n  x * 2\n}\n", "int-mul-past-max")
  assertCheckedDischarged(
    "func dbl(x: in Long): Long\n  requires: x == 1073741824\n{\n  x * 2\n}\n",
    "long-mul-past-int-max"
  )
}

test "a binding's initializer and a compound assignment are checked at the binding's width (#7871)" {
  assertCheckedRefuted("func f(x: in Int): Int\n{\n  val y = x + 1\n  y\n}\n", "val-initializer")
  assertCheckedDischarged(
    "func f(x: in Int): Int\n  requires: x < 100\n{\n  val y = x + 1\n  y\n}\n",
    "val-initializer-bounded"
  )
  assertCheckedDischarged(
    "func f(x: in Int): Long\n  requires: x == 2147483647\n{\n  val y: Long = x\n  y + 1\n}\n",
    "long-binding-of-int"
  )
  assertCheckedRefuted("func f(x: in Int): Int\n{\n  var y = x\n  y += 1\n  y\n}\n", "compound-add")
  assertCheckedDischarged(
    "func f(x: in Int): Int\n  requires: x < 2147483647\n{\n  var y = x\n  y += 1\n  y\n}\n",
    "compound-add-bounded"
  )
  assertCheckedRefuted("func f(x: in UInt): UInt\n{\n  var y = x\n  y += 1\n  y\n}\n", "compound-unsigned-wrap")
}

test "a record field is checked at its declared width (#7871)" {
  val rec = "record Counter {\n  count: Long\n  small: Int\n}\n"
  assertCheckedDischarged(
    rec + "func bump(c: in Counter): Long\n  requires: c.count == 2147483647\n{\n  c.count + 1\n}\n",
    "long-field"
  )
  assertCheckedRefuted(
    rec + "func bump(c: in Counter): Int\n  requires: c.small == 2147483647\n{\n  c.small + 1\n}\n",
    "int-field"
  )
}

test "Int and Long parameters and callee results lie within their width (#7871)" {
  assertDischarged(
    "func f(x: in Int): Bool\n  ensures: result\n{\n  x <= 2147483647 and x >= -2147483648\n}\n",
    "int-param-width"
  )
  assertRefuted("func f(x: in Long): Bool\n  ensures: result\n{\n  x <= 2147483647\n}\n", "long-param-wider")
  assertDischarged(
    "func id(x: in Int): Int\n{\n  x\n}\nfunc g(y: in Int): Long\n  ensures: result < 2147483648\n{\n  id(y)\n}\n",
    "int-callee-result-width"
  )
}

test "a binding's initializer discharges its callee's precondition (#7871)" {
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(pos + "func f(y: in Int): Int\n{\n  val r = pos(y)\n  r\n}\n", "val-call-precondition")
  assertDischarged(
    pos + "func f(y: in Int): Int\n  requires: y > 0\n{\n  val r = pos(y)\n  r\n}\n",
    "val-call-precondition-met"
  )
  assertRefuted(pos + "func f(y: in Int): Int\n{\n  var r = 1\n  r = pos(y)\n  r\n}\n", "assign-call-precondition")
}

// ─────────────────────────────────────────────────────────────────────────────
// An untranslatable construct is reported once, and its goal stays failed
// (#7874).
// ─────────────────────────────────────────────────────────────────────────────
func countDiagCode(s: in ProofSummary, code: in String): Int {
  var n = 0
  var i = 0
  while i < s.diagnostics.count {
    if s.diagnostics[i].code == code {
      n = n + 1
    }
    i = i + 1
  }
  n
}

test "a UInt beside an Int is reported once and its goal fails (#7874)" {
  val s = provePkg("func m(a: in UInt, i: in Int): Bool\n  ensures: result\n{\n  a < i\n}\n")
  assertEqualInt(countDiagCode(s, "V0033"), 1, "one V0033 for one mix")
  assertTrue(summaryHasFailure(s), "the goal is not discharged")
  assertEqualInt(summaryDischargedCount(s), 0, "nothing is discharged")
}

test "an untranslatable result range keeps the postcondition failed (#7874)" {
  val s = provePkg("func c(x: in UInt): UInt range -1 ..= 5\n  ensures: result == x\n{\n  x\n}\n")
  assertEqualInt(countDiagCode(s, "V0033"), 1, "one V0033 for the bound")
  assertTrue(summaryHasFailure(s), "the postcondition is not reported discharged")
}

test "an untranslatable callee contract is reported once across calls (#7874)" {
  val s = provePkg(
    "func k(a: in UInt, i: in Int): Bool\n  requires: a < i\n{\n  true\n}\n" +
      "func u(a: in UInt, i: in Int): Bool\n{\n  k(a, i) and k(a, i)\n}\n"
  )
  assertEqualInt(countDiagCode(s, "V0033"), 1, "one V0033 for the contract")
  assertTrue(summaryHasFailure(s), "the goals that use it are not discharged")
}

// ─────────────────────────────────────────────────────────────────────────────
// A callee's contract takes each argument at the parameter it names, and an
// omitted parameter's default (#7873).
// ─────────────────────────────────────────────────────────────────────────────
test "named arguments bind by name in the callee's contract (#7873)" {
  val sub = "func sub(a: in Int, b: in Int): Int\n  ensures: result == a - b\n{\n  a - b\n}\n"
  assertDischarged(sub + "func g(): Int\n  ensures: result == 7\n{\n  sub(b = 3, a = 10)\n}\n", "reordered-discharge")
  assertRefuted(sub + "func g(): Int\n  ensures: result == -7\n{\n  sub(b = 3, a = 10)\n}\n", "reordered-refute")
  assertDischarged(
    sub + "func g(): Int\n  ensures: result == 7\n{\n  sub(b = 3, 10)\n}\n",
    "positional-fills-free-slot"
  )
  val clamp = "func clamp(x: in Int, lo: in Int, hi: in Int): Int\n  requires: lo <= hi\n" +
    "  ensures: result >= lo and result <= hi\n{\n  if x < lo { lo } else { if x > hi { hi } else { x } }\n}\n"
  assertDischarged(
    clamp + "func g(v: in Int): Int\n  ensures: result >= 0 and result <= 10\n{\n  clamp(hi = 10, lo = 0, x = v)\n}\n",
    "clamp-discharge"
  )
  assertRefuted(
    clamp + "func g(v: in Int): Int\n  ensures: result >= 0 and result <= 10\n{\n  clamp(hi = 0, lo = 10, x = v)\n}\n",
    "clamp-precondition-refute"
  )
}

test "an omitted parameter takes its default in the callee's contract (#7873)" {
  val addk = "func addk(x: in Int, k: in Int = 5): Int\n  ensures: result == x + k\n{\n  x + k\n}\n"
  assertDischarged(addk + "func g(y: in Int): Int\n  ensures: result == y + 5\n{\n  addk(y)\n}\n", "default-discharge")
  assertRefuted(addk + "func g(y: in Int): Int\n  ensures: result == y\n{\n  addk(y)\n}\n", "default-refute")
  assertDischarged(
    addk + "func g(y: in Int): Int\n  ensures: result == y + 2\n{\n  addk(k = 2, x = y)\n}\n",
    "default-overridden"
  )
  val div = "func half(n: in Int, d: in Int = 2): Int\n  requires: d > 0\n{\n  n / d\n}\n"
  assertDischarged(div + "func g(): Int\n{\n  half(7)\n}\n", "default-meets-precondition")
  assertRefuted(div + "func g(): Int\n{\n  half(d = 0, n = 7)\n}\n", "named-violates-precondition")
}

test "record constructor arguments bind by field name, with field defaults (#7873)" {
  val rec = "record P {\n  x: Int\n  y: Int = 7\n}\n"
  assertDischarged(
    rec + "func mk(): P\n  ensures: result.x == 2 and result.y == 1\n{\n  P(y = 1, x = 2)\n}\n",
    "record-named"
  )
  assertRefuted(rec + "func mk(): P\n  ensures: result.x == 1\n{\n  P(y = 1, x = 2)\n}\n", "record-named-refute")
  assertDischarged(rec + "func mk(): P\n  ensures: result.y == 7\n{\n  P(x = 1)\n}\n", "record-default")
}

test "a call whose arguments do not match the callee fails closed (#7873)" {
  val sub = "func sub(a: in Int, b: in Int): Int\n  ensures: result == a - b\n{\n  a - b\n}\n"
  assertUntranslatable(sub + "func g(): Int\n  ensures: result == 7\n{\n  sub(c = 3, a = 10)\n}\n", "unknown-name")
  assertUntranslatable(sub + "func g(): Int\n  ensures: result == 7\n{\n  sub(10)\n}\n", "missing-argument")
}

// ─────────────────────────────────────────────────────────────────────────────
// A named range subtype carries its bound into a proof, and constructing one
// must establish it (#7872).
// ─────────────────────────────────────────────────────────────────────────────
test "a named unsigned range subtype's bound is a hypothesis (#7872)" {
  val port = "type Port = UInt range 1 ..= 65535\n"
  assertDischarged(port + "func f(p: in Port): Bool\n  ensures: result\n{\n  p >= 1u32\n}\n", "port-lower")
  assertDischarged(port + "func f(p: in Port): Bool\n  ensures: result\n{\n  p <= 65535u32\n}\n", "port-upper")
  assertRefuted(port + "func f(p: in Port): Bool\n  ensures: result\n{\n  p >= 2u32\n}\n", "port-refute")
  assertDischarged(port + "func v(p: in Port): UInt\n  ensures: result >= 1u32\n{\n  p.value\n}\n", "port-value")
}

test "a named signed range subtype's bound is a hypothesis (#7872)" {
  val age = "type Age = Int range 0 ..= 150\n"
  assertDischarged(age + "func g(a: in Age): Bool\n  ensures: result\n{\n  a <= 150 and a >= 0\n}\n", "age-bounds")
  assertRefuted(age + "func g(a: in Age): Bool\n  ensures: result\n{\n  a < 150\n}\n", "age-refute")
  val rec = age + "record Person {\n  age: Age\n}\n"
  assertDischarged(rec + "func h(p: in Person): Bool\n  ensures: result\n{\n  p.age <= 150\n}\n", "age-field")
}

test "constructing a named range subtype must establish its bound (#7872)" {
  val port = "type Port = UInt range 1 ..= 65535\n"
  assertDischarged(port + "func mk(): Port\n{\n  Port.from(80u32)\n}\n", "port-from-literal")
  assertRefuted(port + "func mk(): Port\n{\n  Port.from(0u32)\n}\n", "port-from-zero")
  assertRefuted(port + "func mk(x: in UInt): Port\n{\n  Port.from(x)\n}\n", "port-from-unconstrained")
  assertDischarged(
    port + "func mk(x: in UInt): Port\n  requires: x >= 1 and x <= 65535\n{\n  Port.from(x)\n}\n",
    "port-from-bounded"
  )
  val age = "type Age = Int range 0 ..= 150\n"
  assertDischarged(age + "func mk(): Age\n{\n  Age.from(42)\n}\n", "age-from")
  assertRefuted(age + "func mk(): Age\n{\n  Age.from(151)\n}\n", "age-from-above")
  assertRefuted(age + "func mk(x: in Int): Int\n{\n  val a: Age = Age.from(x)\n  a.value\n}\n", "age-from-in-binding")
  assertDischarged(age + "func pass(a: in Age): Age\n{\n  a\n}\n", "age-result-range")
}

test "a named range subtype's result and a range-typed var carry their bound (#7872)" {
  val age = "type Age = Int range 0 ..= 150\n"
  assertDischarged(
    age + "func get(): Age\n{\n  Age.from(7)\n}\nfunc user(): Int\n  ensures: result <= 150\n{\n  get()\n}\n",
    "callee-result-range"
  )
  assertDischarged(
    "func h(y: in UInt): UInt\n  requires: y <= 10\n  ensures: result <= 10\n{\n  var x: UInt range 0 ..= 10\n  x = y\n  x\n}\n",
    "uninitialised-var-assigned"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// A method call is its own value: an unmodelled method is an uninterpreted
// function of its receiver and arguments, a declared one is applied by its
// contract with a result of its own at each call (#8101).
// ─────────────────────────────────────────────────────────────────────────────
func assertFailsClosed(body: in String, code: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasDiagCode(s, code), label + ": " + code + " reported")
  assertTrue(summaryHasErrorDiag(s), label + ": the proof fails closed")
}

test "different unmodelled methods are not equal (#8101)" {
  val rec = "record P {\n  x: Int\n}\n"
  assertRefuted(
    rec + "func f(a: in P, b: in P): Bool\n  ensures: result\n{\n  a.size() == b.length()\n}\n",
    "different-methods"
  )
  assertRefuted(rec + "func f(a: in P): Bool\n  ensures: result\n{\n  a.size() == a.length()\n}\n", "same-receiver")
  assertRefuted(
    rec + "func f(a: in P, b: in P): Bool\n  ensures: result\n{\n  a.size() == b.size()\n}\n",
    "different-receivers"
  )
  assertRefuted(rec + "func f(a: in P): Bool\n  ensures: result\n{\n  a.at(1) == a.at(2)\n}\n", "different-arguments")
  assertRefuted(
    rec + "func f(a: in P): Bool\n  ensures: result\n{\n  a.span(lo = 1, hi = 2) == a.span(hi = 1, lo = 2)\n}\n",
    "named-arguments-swapped"
  )
}

test "an unmodelled method is a function of its receiver and arguments (#8101)" {
  val rec = "record P {\n  x: Int\n}\n"
  assertDischarged(rec + "func f(a: in P): Bool\n  ensures: result\n{\n  a.size() == a.size()\n}\n", "same-call")
  assertDischarged(
    rec + "func f(a: in P, b: in P): Bool\n  requires: a == b\n  ensures: result\n{\n  a.at(1) == b.at(1)\n}\n",
    "equal-receivers"
  )
}

test "a declared method is applied by its contract, one result per call (#8101)" {
  val acc = "record Acc {\n  bal: Int\n}\n" +
    "func Acc.next(acc: in Acc): Int\n  ensures: result > acc.bal\n{\n  acc.bal + 1\n}\n"
  assertDischarged(acc + "func g(a: in Acc): Bool\n  ensures: result\n{\n  a.next() > a.bal\n}\n", "contract-used")
  assertRefuted(acc + "func g(a: in Acc): Bool\n  ensures: result\n{\n  a.next() == a.next()\n}\n", "fresh-per-call")
  assertRefuted(
    acc + "func g(a: in Acc, b: in Acc): Bool\n  ensures: result\n{\n  a.next() == b.next()\n}\n",
    "different-receivers"
  )
  val pure = "record Acc {\n  bal: Int\n}\n" + "@pure\nfunc Acc.peek(acc: in Acc): Int = acc.bal\n"
  assertDischarged(pure + "func g(a: in Acc): Bool\n  ensures: result\n{\n  a.peek() == a.bal\n}\n", "pure-unfold")
  assertDischarged(
    pure + "func g(a: in Acc): Bool\n  ensures: result\n{\n  a.peek() == a.peek()\n}\n",
    "pure-congruent"
  )
  val take = "record Acc {\n  bal: Int\n}\n" +
    "func Acc.take(acc: in Acc, n: in Int): Int\n  requires: n > 0\n{\n  n\n}\n"
  assertRefuted(take + "func g(a: in Acc): Int\n{\n  a.take(0)\n}\n", "precondition-checked")
  assertDischarged(take + "func g(a: in Acc): Int\n{\n  a.take(3)\n}\n", "precondition-met")
  assertDischarged(take + "func g(a: in Acc): Int\n{\n  Acc.take(a, 3)\n}\n", "static-call")
}

// ─────────────────────────────────────────────────────────────────────────────
// A loop is proved in an arbitrary iteration's state: everything it may
// change is havocked before the invariant and the condition are assumed,
// the condition's own obligations hold wherever it is evaluated, and the
// body's obligations hold under `invariant and cond` (#8102).
// ─────────────────────────────────────────────────────────────────────────────
test "an invariant the body breaks is not preserved (#8102)" {
  assertRefuted(
    "func f(n: in Int): Int\n{\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n    i = i - 1\n  }\n  i\n}\n",
    "decrement"
  )
  assertDischarged(
    "func f(n: in Int): Int\n  ensures: result >= 0\n{\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "increment"
  )
  assertRefuted(
    "func f(n: in Int): Int\n{\n  var i = 0\n  var flag = 0\n  while i < n\n    invariant: flag == 0\n  {\n" +
      "    if i == 3 {\n      flag = 1\n    }\n    i = i + 1\n  }\n  flag\n}\n",
    "assigned-in-a-branch"
  )
  assertRefuted(
    "func f(n: in Int): Int\n{\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n" +
      "    if i > 5 {\n      i = -100\n    } else {\n      i = i + 1\n    }\n  }\n  i\n}\n",
    "trailing-if"
  )
}

test "a loop's exit facts hold only after the loop (#8102)" {
  assertRefuted(
    "func f(n: in Int): Int\n  ensures: result == 0\n{\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n" +
      "    i = i + 1\n  }\n  i\n}\n",
    "exit-value-unknown"
  )
  assertDischarged(
    "func f(n: in Int): Int\n  requires: n >= 0\n  ensures: result == n\n{\n  var i = 0\n  while i < n\n" +
      "    invariant: i >= 0 and i <= n\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "exit-value-from-invariant"
  )
}

test "a loop body's obligations hold under the invariant and the condition (#8102)" {
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertDischarged(
    pos + "func f(n: in Int): Int\n{\n  var i = 0\n  var s = 0\n  while i < n\n    invariant: i >= 0\n  {\n" +
      "    s = pos(n - i)\n    i = i + 1\n  }\n  s\n}\n",
    "guarded-by-condition"
  )
  assertRefuted(
    pos + "func f(n: in Int): Int\n{\n  var i = 0\n  var s = 0\n  while i < n\n    invariant: i >= 0\n  {\n" +
      "    s = pos(i)\n    i = i + 1\n  }\n  s\n}\n",
    "not-implied"
  )
}

test "a loop condition's obligations hold on entry and after every iteration (#8102)" {
  assertCheckedRefuted(
    "func f(n: in Int): Int\n{\n  var i = 0\n  while i + 1 < n\n    invariant: i >= 0\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "condition-overflows"
  )
  assertCheckedDischarged(
    "func f(n: in Int): Int\n  requires: n > 0\n{\n  var i = 0\n  while i + 1 < n\n    invariant: i >= 0 and i < n\n  {\n" +
      "    i = i + 1\n  }\n  i\n}\n",
    "condition-bounded"
  )
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(
    pos +
      "func f(n: in Int): Int\n{\n  var i = 1\n  while pos(i) < n\n    invariant: i >= 0\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "condition-precondition"
  )
  assertDischarged(
    pos +
      "func f(n: in Int): Int\n{\n  var i = 1\n  while pos(i) < n\n    invariant: i >= 1\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "condition-precondition-met"
  )
}

test "a return or a field write in a loop body fails closed (#8102)" {
  assertFailsClosed(
    "func f(n: in Int): Int\n  ensures: result > 0\n{\n  var i = 0\n  while i < n\n    invariant: true\n  {\n    return -5\n  }\n  1\n}\n",
    "V0026",
    "return-in-body"
  )
  assertFailsClosed(
    "ref record P {\n  var x: Int\n}\nfunc f(p: in P): Int\n{\n  p.x = 1\n  0\n}\n",
    "V0026",
    "field-write"
  )
}

test "a branch's facts stay on that branch (#8102)" {
  assertRefuted(
    "func f(x: in Int): Int\n  ensures: result > 0\n{\n  if x > 0 {\n    assert(x > 0)\n  }\n  x\n}\n",
    "assert-in-branch"
  )
  // The loop never exits, so on that path nothing after it runs; the
  // other path still returns -1.
  assertRefuted(
    "func f(x: in Int): Int\n  ensures: result > 0\n{\n  var i = 0\n  if x > 0 {\n    while true\n" +
      "      invariant: true\n    {\n      i = i + 1\n    }\n  }\n  -1\n}\n",
    "non-exiting-loop-on-one-path"
  )
}

test "an out or inout argument holds a new value after the call (#8102)" {
  val inc = "func inc(x: inout Int): Unit\n  ensures: x == old(x) + 1\n{\n  x = x + 1\n}\n"
  assertDischarged(inc, "callee-proved")
  assertRefuted(
    "func inc(x: inout Int): Unit\n  ensures: x == old(x)\n{\n  x = x + 1\n}\n",
    "callee-ensures-the-final-value"
  )
  assertRefuted(
    inc + "func g(): Int\n  ensures: result == 5\n{\n  var a = 5\n  inc(a)\n  a\n}\n",
    "caller-sees-a-new-value"
  )
}

test "a callee's ensures about an out or inout argument reach the caller (#8111)" {
  val inc = "func inc(x: inout Int): Unit\n  ensures: x == old(x) + 1\n{\n  x = x + 1\n}\n"
  assertDischarged(
    inc + "func g(): Int\n  ensures: result == 6\n{\n  var a = 5\n  inc(a)\n  a\n}\n",
    "caller-sees-the-callee-ensures"
  )
  assertDischarged(
    inc + "func g(a0: in Int): Int\n  ensures: result == a0 + 2\n{\n  var a = a0\n  inc(a)\n  inc(a)\n  a\n}\n",
    "two-calls-chain"
  )
  assertRefuted(
    inc + "func g(a0: in Int): Int\n  ensures: result == a0 + 2\n{\n  var a = a0\n  inc(a)\n  a\n}\n",
    "one-call-is-not-two"
  )
}

test "a protected entry's invariant holds of the fields it leaves (#8102)" {
  assertRefuted(
    "protected type Counter {\n  var n: Int\n  invariant: n >= 0\n  entry bad(): Unit {\n    n = 0 - 1\n  }\n}\n",
    "entry-breaks-invariant"
  )
  assertDischarged(
    "protected type Counter {\n  var n: Int\n  invariant: n >= 0\n  entry inc(): Unit {\n    n = n + 1\n  }\n}\n",
    "entry-keeps-invariant"
  )
}

test "an if whose branches agree is no tautology unless they are (#8102)" {
  val p = TBuiltin(
    op = BOpGt,
    args = termList2(TVar(name = "x", sort = SInt), TLit(value = VLInt(n = 0i64), sort = SInt))
  )
  val c = TVar(name = "c", sort = SBool)
  val hyps: List[Term] = newList()
  val syms: List[SymbolDecl] = newList()
  val g = Goal(
    hypotheses = hyps,
    conclusion = TIte(cond = c, thenT = p, elseT = p),
    symbols = syms,
    origin = zeroSpan(),
    kind = GKAssertion,
    label = "ite-same-arms"
  )
  match trivialDischarge(g) {
    case Some(_) -> assertTrue(false, "ite(c, p, p) is not discharged syntactically")
    case None -> ()
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// A call's own facts never prove its own precondition; calls the verifier
// cannot follow fail closed (#8102 review).
// ─────────────────────────────────────────────────────────────────────────────
func halfDecl(): String {
  "func half(x: in Int): Int\n  requires: x >= 0\n  ensures: result >= 0 and result <= x\n{\n  0\n}\n"
}

func assertNotProved(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasFailure(s) or summaryHasErrorDiag(s), label + ": not proved")
}

test "a loop condition's facts do not prove its own precondition (#8102)" {
  assertRefuted(
    halfDecl() + "func f(n: in Int): Int\n{\n  var i = 0\n  while half(n) > i\n    invariant: i >= 0\n  {\n" +
      "    i = i + 1\n  }\n  i\n}\n",
    "condition-precondition-from-its-own-postcondition"
  )
  assertDischarged(
    halfDecl() + "func f(n: in Int): Int\n  requires: n >= 0\n{\n  var i = 0\n  while half(n) > i\n" +
      "    invariant: i >= 0\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "condition-precondition-from-the-caller"
  )
}

test "an invariant's or postcondition's facts do not prove its own preconditions (#8102)" {
  assertRefuted(
    halfDecl() + "func f(): Int\n{\n  var i = 5\n  while i > 0\n    invariant: half(i - 5) >= 0 or true\n  {\n" +
      "    i = i - 1\n  }\n  i\n}\n",
    "invariant-circular"
  )
  assertDischarged(
    halfDecl() + "func f(): Int\n{\n  var i = 5\n  while i > 0\n    invariant: i >= 0 and i <= 5\n" +
      "    invariant: half(5 - i) >= 0\n  {\n    i = i - 1\n  }\n  i\n}\n",
    "invariant-precondition-from-the-invariant"
  )
  assertRefuted(halfDecl() + "func g(x: in Int): Bool\n  ensures: half(x) >= 0\n{\n  true\n}\n", "ensures-circular")
  assertDischarged(
    halfDecl() + "func g(x: in Int): Bool\n  requires: x >= 0\n  ensures: half(x) >= 0\n{\n  true\n}\n",
    "ensures-precondition-met"
  )
  assertRefuted(halfDecl() + "func g(x: in Int): Int\n{\n  assert(half(x) >= 0)\n  0\n}\n", "assert-circular")
}

test "two out or inout parameters bound to one variable fail closed (#8102)" {
  val f = "func f(x: inout Int, y: inout Int): Unit\n  ensures: y == old(y)\n{\n  x = x + 1\n}\n"
  assertUntranslatable(f + "func g(): Int\n{\n  var a = 5\n  f(a, a)\n  a\n}\n", "aliased")
  val s = provePkg(f + "func g(): Int\n{\n  var a = 5\n  var b = 6\n  f(a, b)\n  a\n}\n")
  assertTrue(not summaryHasDiagCode(s, "V0033"), "distinct: no V0033")
}

test "a call that may write a var field forgets what was known of it (#10461)" {
  val r = "pub ref record R {\n  var v: Int\n}\n@axiom\nfunc wipe(r: in R): Unit\n"
  assertRefuted(
    r + "func f(r: in R): Unit {\n  val before = r.v\n  wipe(r)\n  assert(r.v == before)\n}\n",
    "value-after-a-call-is-unknown"
  )
  assertRefuted(
    r + "func f(r: in R): Unit\n  requires: r.v == 1\n{\n  val other = r\n  wipe(other)\n  assert(r.v == 1)\n}\n",
    "another-name-may-be-the-same-record"
  )
  assertRefuted(
    r +
      "func g(): Unit\n@axiom\nfunc f(r: in R): Unit\n  ensures: r.v == 1\nfunc h(r: in R): Unit\n  ensures: r.v == 1\n{\n  f(r)\n  g()\n}\n",
    "a-call-without-the-record-may-reach-it"
  )
  assertRefuted(
    r + "func f(r: in R): Unit\n  ensures: r.v == old(r.v)\n{\n  wipe(r)\n}\n",
    "own-ensures-speaks-of-the-final-value"
  )
  assertDischarged(
    "pub ref record R {\n  var v: Int\n}\n@axiom\nfunc reset(r: in R): Unit\n  ensures: r.v == 0\n" +
      "func f(r: in R): Unit {\n  reset(r)\n  assert(r.v == 0)\n}\n",
    "callee-ensures-reach-the-caller"
  )
  assertDischarged(
    "pub ref record R {\n  var v: Int\n}\n@pure\n@axiom\nfunc peek(r: in R): Int\n" +
      "func f(r: in R): Unit\n  requires: r.v == 1\n{\n  val _ = peek(r)\n  assert(r.v == 1)\n}\n",
    "a-pure-call-writes-nothing"
  )
  assertDischarged(
    "pub record P {\n  v: Int\n}\n@axiom\nfunc consume(p: in P): Unit\n" +
      "func f(p: in P): Unit\n  requires: p.v == 1\n{\n  consume(p)\n  assert(p.v == 1)\n}\n",
    "an-immutable-record-is-kept"
  )
}

test "a parameter default sees no other parameter (#8102)" {
  assertUntranslatable(
    "val a: Int = 7\nfunc f(a: in Int, b: in Int = a): Int\n  ensures: result == b\n{\n  b\n}\n" +
      "func g(): Int\n  ensures: result == 1\n{\n  f(1)\n}\n",
    "default-names-a-module-value"
  )
  assertDischarged(
    "func f(a: in Int, b: in Int = 3): Int\n  ensures: result == b\n{\n  b\n}\n" +
      "func g(): Int\n  ensures: result == 3\n{\n  f(1)\n}\n",
    "literal-default"
  )
}

test "a call by qualified path or with type arguments changes its out arguments (#8102)" {
  val inc = "func inc(x: inout Int): Unit\n{\n  x = x + 1\n}\n"
  assertNotProved(inc + "func g(): Int\n  ensures: result == 5\n{\n  var a = 5\n  U.inc(a)\n  a\n}\n", "qualified")
  assertNotProved(
    "func inc[T](x: inout Int, t: in T): Unit\n{\n  x = x + 1\n}\n" +
      "func g(): Int\n  ensures: result == 5\n{\n  var a = 5\n  inc[Int](a, 0)\n  a\n}\n",
    "type-arguments"
  )
  val pos = "func pos[T](x: in Int, t: in T): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(pos + "func g(): Int\n{\n  pos[Int](0, 1)\n}\n", "type-arguments-precondition")
  assertNotProved("func g(): Int\n  ensures: result == 5\n{\n  var a = 5\n  unknownCall(a)\n  a\n}\n", "unresolved")
  assertDischarged(
    "func g(): Int\n  ensures: result == 5\n{\n  val a = 5\n  unknownCall(a)\n  a\n}\n",
    "unresolved-val"
  )
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(pos + "func g(): Int\n{\n  U.pos(0)\n}\n", "qualified-precondition")
  assertDischarged(pos + "func g(): Int\n{\n  U.pos(3)\n}\n", "qualified-precondition-met")
}

test "a protected entry calling its type's own member fails closed (#8102)" {
  assertUntranslatable(
    "protected type C {\n  var n: Int\n  invariant: n >= 0\n  func bump(): Unit {\n    n = n + 1\n  }\n" +
      "  entry same(): Unit\n    ensures: n == old(n)\n  {\n    bump()\n  }\n}\n",
    "member-call"
  )
}

test "an expression statement keeps its obligations (#8102)" {
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(pos + "func g(): Int\n{\n  (pos(0))\n  1\n}\n", "parenthesized-call")
  assertRefuted(pos + "func g(): Int\n{\n  pos(0) == 1\n  1\n}\n", "comparison")
  assertDischarged(pos + "func g(): Int\n{\n  (pos(1))\n  1\n}\n", "met")
}

test "old of an expression is its value on entry (#8102)" {
  assertRefuted("func bump(x: inout Int): Unit\n  ensures: x == old(x + 0)\n{\n  x = x + 1\n}\n", "old-expression")
  assertDischarged(
    "func bump(x: inout Int): Unit\n  ensures: x == old(x + 0) + 1\n{\n  x = x + 1\n}\n",
    "old-expression-met"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// A side condition holds only where its subterm is evaluated, and a call
// nested in a callee's contract brings its precondition to the caller
// (#8102 second review).
// ─────────────────────────────────────────────────────────────────────────────
func posDecl(): String {
  "@pure\nfunc pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
}

test "a requires assumes a nested call's precondition only where it is evaluated (#8102)" {
  assertRefuted(
    posDecl() + "func f(x: in Int): Int\n  requires: x == 0 or pos(x) > 0\n  ensures: result > 0\n{\n  x\n}\n",
    "short-circuit-or"
  )
  assertDischarged(
    posDecl() + "func f(x: in Int): Int\n  requires: x == 0 or pos(x) > 0\n  ensures: result >= 0\n{\n  x\n}\n" +
      "func g(): Int\n{\n  f(0)\n}\n",
    "caller-not-over-strict"
  )
  assertDischarged(
    posDecl() + "func f(x: in Int): Int\n  requires: x != 0 implies pos(x) > 0\n  ensures: result >= 0\n{\n  x\n}\n",
    "implies-guards"
  )
}

test "a call nested in a callee's requires is the caller's obligation (#8102)" {
  val f = posDecl() + "func f(x: in Int): Int\n  requires: pos(x) > -100\n  ensures: result > 0\n{\n  x\n}\n"
  assertRefuted(f + "func g(): Int\n{\n  f(-5)\n}\n", "nested-precondition-unmet")
  assertDischarged(f + "func g(): Int\n  ensures: result > 0\n{\n  f(5)\n}\n", "nested-precondition-met")
}

test "a single invariant may guard its own call with its left operand (#8102)" {
  assertDischarged(
    halfDecl() +
      "func f(): Int\n{\n  var i = 5\n  while i > 0\n    invariant: i >= 0 and i <= 5 and half(5 - i) >= 0\n  {\n" +
      "    i = i - 1\n  }\n  i\n}\n",
    "guarded-invariant"
  )
  assertRefuted(
    halfDecl() + "func f(): Int\n{\n  var i = 5\n  while i > 0\n    invariant: i >= 5 or half(i - 5) >= 0\n  {\n" +
      "    i = i - 1\n  }\n  i\n}\n",
    "or-does-not-guard"
  )
}

test "self.m() inside a protected entry fails closed (#8102)" {
  assertUntranslatable(
    "protected type C {\n  var n: Int\n  invariant: n >= 0\n  func bump(): Unit {\n    n = n + 1\n  }\n" +
      "  entry same(): Unit\n    ensures: n == old(n)\n  {\n    self.bump()\n  }\n}\n",
    "self-member-call"
  )
}

test "a local binding shadows a file function at a call (#8102)" {
  val f = "func f(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n"
  assertNotProved(f + "func g(): Int\n  ensures: result == 1\n{\n  val f = { x: Int -> 2 }\n  f(1)\n}\n", "shadowed")
  assertDischarged(f + "func g(): Int\n  ensures: result == 1\n{\n  f(1)\n}\n", "not-shadowed")
}

test "an untranslatable argument of a computed call keeps its goal failed (#7874)" {
  val s = provePkg(
    "func g(u: in UInt, h: in (UInt) -> Int): Int\n  ensures: result == result\n{\n  val r = h(-u)\n  r\n}\n"
  )
  assertTrue(summaryHasDiagCode(s, "V0033"), "V0033 reported")
  assertTrue(summaryHasFailure(s), "a goal stays failed")
}

// ─────────────────────────────────────────────────────────────────────────────
// Recursion through contracts: a function's own contracts are translated
// with it on the contract stack, and a function on a contract-call cycle
// never has its `ensures:` or `@pure` body assumed (#8102 third review).
// ─────────────────────────────────────────────────────────────────────────────
test "a contract cycle never assumes its own postcondition (#8102)" {
  assertRefuted(
    "@pure\nfunc f(x: in Int): Int\n  ensures: result == f(x) + 1\n{\n  0\n}\n" +
      "func g(): Int\n  ensures: result == 42\n{\n  val a = f(0)\n  7\n}\n",
    "self-cycle"
  )
  assertRefuted(
    "@pure\nfunc f(x: in Int): Int\n  ensures: result == g(x)\n{\n  0\n}\n" +
      "@pure\nfunc g(x: in Int): Int\n  ensures: result == f(x) + 1\n{\n  1\n}\n" +
      "func h(): Int\n  ensures: result == 42\n{\n  val a = f(0)\n  7\n}\n",
    "mutual-cycle"
  )
}

test "a recursive call inside a requires fails closed (#8102)" {
  assertUntranslatable(
    "@pure\nfunc f(x: in Int): Int\n  requires: x < 10 and (f(x + 100) >= 0 or true)\n  ensures: result < -90\n{\n  x\n}\n" +
      "func g(): Int\n  ensures: result < -90\n{\n  f(5)\n}\n",
    "recursive-requires"
  )
}

test "recursion outside contracts still uses the contract (#8102)" {
  val fact = "func fact(n: in Int): Int\n  requires: n >= 0\n  ensures: result >= 1\n{\n" +
    "  if n == 0 {\n    1\n  } else {\n    n * fact(n - 1)\n  }\n}\n"
  assertDischarged(fact + "func g(): Int\n  ensures: result >= 1\n{\n  fact(3)\n}\n", "factorial")
  assertRefuted(fact + "func g(): Int\n{\n  fact(-1)\n}\n", "factorial-precondition")
}

test "a callee's postcondition speaks of the call, not a re-substituted one (#8102)" {
  val inc = "func inc(n: in Int): Int\n  ensures: result == n + 1\n{\n  n + 1\n}\n"
  assertDischarged(
    inc + "func g(n: in Int): Int\n  ensures: result == n + 2\n{\n  inc(n + 1)\n}\n",
    "argument-names-the-parameter"
  )
  assertRefuted(
    inc + "func g(n: in Int): Int\n  ensures: result == n + 3\n{\n  inc(n + 1)\n}\n",
    "argument-names-the-parameter-refute"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// A default that reaches its own function, or its own record, is cut like a
// recursive contract and never recurses without end (#8102 fourth review).
// ─────────────────────────────────────────────────────────────────────────────
test "a self-referential parameter default is cut, not unfolded forever (#8102)" {
  assertNotProved(
    "@pure\nfunc f(x: in Int, b: in Int = f(0) + 1): Int\n  ensures: result == b\n{\n  b\n}\n" +
      "func h(): Int\n  ensures: result == 42\n{\n  val a = f(5)\n  7\n}\n",
    "self-default"
  )
  assertNotProved(
    "@pure\nfunc g(x: in Int): Int\n  ensures: result == f(x) + 1\n{\n  f(x) + 1\n}\n" +
      "@pure\nfunc f(x: in Int, b: in Int = g(0)): Int\n  ensures: result == b\n{\n  b\n}\n" +
      "func k(y: in Int): Int\n  ensures: result == 42\n{\n  val a = g(1)\n  7\n}\n",
    "mutual-default"
  )
  assertNotProved(
    "record P {\n  x: Int = P().x + 1\n}\nfunc h(): Int\n  ensures: result == 42\n{\n  val p = P()\n  7\n}\n",
    "self-record-default"
  )
}

func summaryMentions(s: in ProofSummary, text: in String): Bool {
  var i = 0
  while i < s.diagnostics.count {
    if s.diagnostics[i].message.contains(text) {
      return true
    }
    i = i + 1
  }
  false
}

test "a call cut at a recursive default is a well-formed query (#8102)" {
  val selfDefault = provePkg(
    "@pure\nfunc f(x: in Int, b: in Int = f(0) + 1): Int\n  ensures: result == b\n{\n  b\n}\n" +
      "func h(): Int\n  ensures: result == 42\n{\n  val a = f(5)\n  7\n}\n"
  )
  val mutualDefault = provePkg(
    "@pure\nfunc g(x: in Int): Int\n  ensures: result == f(x) + 1\n{\n  f(x) + 1\n}\n" +
      "@pure\nfunc f(x: in Int, b: in Int = g(0)): Int\n  ensures: result == b\n{\n  b\n}\n" +
      "func k(y: in Int): Int\n  ensures: result == 42\n{\n  val a = g(1)\n  7\n}\n"
  )
  assertTrue(summaryHasFailure(selfDefault), "self-default: not proved")
  assertTrue(summaryHasFailure(mutualDefault), "mutual-default: not proved")
  assertTrue(not summaryMentions(selfDefault, "unexpected output"), "self-default: no solver error")
  assertTrue(not summaryMentions(selfDefault, "malformed"), "self-default: a well-formed query")
  assertTrue(not summaryMentions(mutualDefault, "unexpected output"), "mutual-default: no solver error")
  assertTrue(not summaryMentions(mutualDefault, "malformed"), "mutual-default: a well-formed query")
}

test "an unmodelled value used at another sort fails closed before the solver (#8102)" {
  val s = provePkg(
    "func f(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n" +
      "func g(): Int\n  ensures: result == 1\n{\n  val f = { x: Int -> 2 }\n  f(1)\n}\n"
  )
  assertTrue(summaryHasFailure(s), "not proved")
  assertTrue(summaryHasDiagCode(s, "V0033"), "reported as untranslatable")
  assertTrue(not summaryMentions(s, "malformed"), "a well-formed query")
  assertTrue(not summaryMentions(s, "unexpected output"), "no solver error")
}

// ─────────────────────────────────────────────────────────────────────────────
// Obligations the verifier used to drop (#8107).
// ─────────────────────────────────────────────────────────────────────────────
test "a block used as a value keeps its statements' obligations (#8107)" {
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(
    pos +
      "func g(c: in Int): Int\n{\n  match c {\n    case 0 -> {\n      val z = pos(0)\n      1\n    }\n    case _ -> 2\n  }\n}\n",
    "match-arm-block"
  )
  assertRefuted(
    pos + "func g(c: in Bool): Int\n{\n  val r = if c {\n    assert(false)\n    1\n  } else {\n    2\n  }\n  r\n}\n",
    "if-branch-block-assert"
  )
  assertDischarged(
    "func posId(x: in Int): Int\n  requires: x > 0\n  ensures: result == x\n{\n  x\n}\n" +
      "func g(c: in Int): Int\n  ensures: result > 0\n{\n  match c {\n    case 0 -> {\n      val z = 5\n      posId(z)\n    }\n" +
      "    case _ -> 2\n  }\n}\n",
    "match-arm-block-establishes"
  )
  assertDischarged(
    pos +
      "func g(c: in Bool): Int\n  ensures: result == 3\n{\n  val r = if c {\n    val k = 1\n    k + 2\n  } else {\n    3\n  }\n  r\n}\n",
    "block-binding-value"
  )
  assertFailsClosed(
    pos +
      "func g(c: in Int): Int\n  ensures: result > 0\n{\n  val r = match c {\n    case 0 -> {\n      return -1\n    }\n" +
      "    case _ -> 2\n  }\n  r\n}\n",
    "V0033",
    "return-in-a-value-block"
  )
}

test "a statement-level match checks its arms' obligations (#8107)" {
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(
    pos + "func g(c: in Int): Int\n{\n  match c {\n    case 0 -> pos(0)\n    case _ -> 2\n  }\n  1\n}\n",
    "statement-match"
  )
  assertDischarged(
    pos + "func g(c: in Int): Int\n{\n  match c {\n    case 0 -> pos(1)\n    case _ -> 2\n  }\n  1\n}\n",
    "statement-match-met"
  )
}

test "an unmodelled construct keeps its operands' obligations (#8107)" {
  val pos = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
  assertRefuted(pos + "func g(xs: in slice[Int]): Int\n{\n  val v = xs[pos(0)]\n  1\n}\n", "index-operand")
  assertRefuted(pos + "func g(): Int\n{\n  val t = (pos(0), 1)\n  1\n}\n", "tuple-operand")
}

test "integer division and remainder need a non-zero divisor (#8107)" {
  assertRefuted("func g(x: in Int, y: in Int): Int\n{\n  x / y\n}\n", "div")
  assertRefuted("func g(x: in Int, y: in Int): Int\n{\n  x % y\n}\n", "mod")
  assertDischarged("func g(x: in Int, y: in Int): Int\n  requires: y > 0\n{\n  x / y\n}\n", "div-guarded")
  assertRefuted("func g(x: in UInt, y: in UInt): UInt\n{\n  x / y\n}\n", "unsigned-div")
  assertRefuted("func g(x: in Int, y: in Int): Int\n{\n  var z = x\n  z /= y\n  z\n}\n", "compound-div")
  assertCheckedRefuted(
    "func g(x: in Int, y: in Int): Int\n  requires: y != 0\n{\n  x / y\n}\n",
    "checked-min-over-minus-one"
  )
  assertCheckedDischarged(
    "func g(x: in Int, y: in Int): Int\n  requires: y > 0\n{\n  x / y\n}\n",
    "checked-positive-divisor"
  )
}

test "a ? in a loop condition fails closed (#8143)" {
  assertFailsClosed(
    "func f(n: in Int): Result[Int, String] {\n  Ok(value = n)\n}\nfunc g(n: in Int): Int\n{\n  var i = 0\n  while f(i)? < n\n" +
      "    invariant: i >= 0\n  {\n    i = i + 1\n  }\n  i\n}\n",
    "V0026",
    "question-in-condition"
  )
}

func subPair(a: in Int, b: in Int): Int {
  a - b
}

func intLitExpr(n: in Long): Expr {
  Expr(kind = ELiteral(lit = LInt(value = n, suffix = NoIntSuffix, raw = "")), span = zeroSpan())
}

test "a named argument then a positional one pairs alike in build and prove (#8140)" {
  // `lyric build` (the type checker and backends, `argsWithDefaults`).
  assertEqualInt(subPair(b = 3, 10), 7, "build: the positional argument takes the free parameter")
  // `lyric prove` (`pairCallArgs`).
  val names: List[String] = newList()
  names.add("a")
  names.add("b")
  val args: List[CallArg] = newList()
  args.add(CANamed(name = "b", value = intLitExpr(3i64), span = zeroSpan()))
  args.add(CAPositional(expr = intLitExpr(10i64)))
  match pairCallArgs(names, 0, args) {
    case Ok(slots) -> {
      assertEqualInt(slots[0], 1, "prove: a takes the positional argument")
      assertEqualInt(slots[1], 0, "prove: b takes the named argument")
    }
    case Err(why) -> assertTrue(false, "prove: the arguments pair: " + why)
  }
  val sub = "func sub(a: in Int, b: in Int): Int\n  ensures: result == a - b\n{\n  a - b\n}\n"
  assertDischarged(sub + "func g(): Int\n  ensures: result == 7\n{\n  sub(b = 3, 10)\n}\n", "prove: same result")
}

// ─────────────────────────────────────────────────────────────────────────────
// Guards, unsupported arms, lambdas, `??` and signed division overflow
// (#8107 review, #7882).
// ─────────────────────────────────────────────────────────────────────────────
func posFn(): String {
  "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n"
}

test "a match-arm guard is checked and guards its arm (#8107)" {
  assertRefuted(
    posFn() + "func f(n: in Int): Int {\n  match n {\n    case k if pos(0) > 0 -> 1\n    case _ -> 2\n  }\n}\n",
    "guard-precondition"
  )
  assertDischarged(
    posFn() + "func f(n: in Int): Int {\n  match n {\n    case k if k > 0 -> pos(k)\n    case _ -> 2\n  }\n}\n",
    "guard-establishes-arm"
  )
}

test "an arm with an unsupported pattern still has its body checked (#8107)" {
  assertRefuted(
    posFn() +
      "func f(o: in Option[Int]): Int {\n  match o {\n    case Some(v) -> {\n      pos(0)\n    }\n    case _ -> 1\n  }\n}\n",
    "unsupported-pattern-body"
  )
  assertDischarged(
    posFn() +
      "func f(o: in Option[Int]): Int {\n  match o {\n    case Some(v) -> {\n      pos(1)\n    }\n    case _ -> 1\n  }\n}\n",
    "unsupported-pattern-body-met"
  )
}

test "a lambda's body is checked for every call (#8107)" {
  assertRefuted(posFn() + "func f(): Int {\n  val g = { -> pos(0) }\n  g()\n}\n", "lambda-body")
  assertRefuted(posFn() + "func f(): Int {\n  val g = { x: Int -> pos(x) }\n  g(5)\n}\n", "lambda-parameter-arbitrary")
  assertDischarged(posFn() + "func f(): Int {\n  val g = { -> pos(1) }\n  g()\n}\n", "lambda-body-met")
  assertDischarged(
    posFn() + "func f(): Int {\n  val g = { x: Int -> if x > 0 { pos(x) } else { 1 } }\n  g(5)\n}\n",
    "lambda-body-guarded"
  )
}

test "the right operand of ?? is checked but proves nothing (#8107)" {
  assertRefuted(posFn() + "func f(o: in Int?): Int {\n  o ?? pos(0)\n}\n", "coalesce-precondition")
  assertRefuted(
    "func f(o: in Int?, x: in Int): Int\n  ensures: result <= 100\n{\n" +
      "  val r = o ?? (if true { val p: Int range 0 ..= 100 = x; p } else { 0 })\n  x\n}\n",
    "coalesce-fact"
  )
  assertDischarged(posFn() + "func f(o: in Int?): Int {\n  o ?? pos(1)\n}\n", "coalesce-met")
}

test "signed MinValue / -1 and % -1 trap in every mode (#7882)" {
  assertRefuted("func f(a: in Int, d: in Int): Int\n  requires: d != 0\n{\n  a % d\n}\n", "rem-unchecked")
  assertRefuted("func f(a: in Int, d: in Int): Int\n  requires: d != 0\n{\n  a / d\n}\n", "div-unchecked")
  assertRefuted("func f(a: in Long, d: in Long): Long\n  requires: d != 0\n{\n  a % d\n}\n", "rem-long")
  assertCheckedRefuted("func f(a: in Int, d: in Int): Int\n  requires: d != 0\n{\n  a % d\n}\n", "rem-checked")
  assertDischarged(
    "func f(a: in Int, d: in Int): Int\n  requires: d != 0 and (d != -1 or a > -2147483648)\n{\n  a % d\n}\n",
    "rem-guarded"
  )
  assertDischarged("func f(a: in Long, d: in Long): Long\n  requires: d > 0\n{\n  a / d\n}\n", "div-long-positive")
}

// ─────────────────────────────────────────────────────────────────────────────
// Unknown-width division and sequencing inside an expression (#8107).
// ─────────────────────────────────────────────────────────────────────────────
test "a signed division of unknown width excludes both minimums (#8107)" {
  assertRefuted(
    "func f(n: in Long): Long\n  requires: n < -2147483648\n{\n  match n {\n    case k -> k / -1\n  }\n}\n",
    "match-binding-div"
  )
  assertRefuted(
    "func f(n: in Long): Long\n  requires: n < -2147483648\n{\n  match n {\n    case k -> k % -1\n  }\n}\n",
    "match-binding-rem"
  )
  assertDischarged(
    "func f(n: in Long): Long\n  requires: n < -2147483648\n{\n  match n {\n    case k -> k / 2\n  }\n}\n",
    "match-binding-div-by-two"
  )
}

func zeroDecls(): String {
  "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n" + "func zero(x: inout Int): Bool {\n  x = 0\n  true\n}\n" +
    "func pair(a: in Bool, b: in Int): Int {\n  b\n}\n"
}

test "an out or inout argument changes the state for what an expression evaluates next (#8107)" {
  assertRefuted(
    zeroDecls() + "func f(): Int {\n  var x = 1\n  val r = if zero(x) { pos(x) } else { 1 }\n  r\n}\n",
    "if"
  )
  assertRefuted(
    zeroDecls() +
      "func f(): Int {\n  var x = 1\n  val r = match zero(x) {\n    case true -> pos(x)\n    case _ -> 1\n  }\n  r\n}\n",
    "match"
  )
  assertRefuted(
    zeroDecls() +
      "func f(): Int {\n  var x = 1\n  val r = match 3 {\n    case k if zero(x) -> pos(x)\n    case _ -> 1\n  }\n  r\n}\n",
    "guard"
  )
  assertRefuted(zeroDecls() + "func f(): Bool {\n  var x = 1\n  zero(x) and pos(x) > 0\n}\n", "and")
  assertRefuted(zeroDecls() + "func f(): Int {\n  var x = 1\n  pair(zero(x), pos(x))\n}\n", "sibling-arguments")
  assertDischarged(
    zeroDecls() + "func f(): Int {\n  var x = 1\n  val r = if zero(x) { pos(2) } else { 1 }\n  r\n}\n",
    "if-unaffected"
  )
  assertDischarged(zeroDecls() + "func f(): Int {\n  var x = 1\n  pair(zero(x), pos(1))\n}\n", "arguments-unaffected")
}

test "a lambda capturing a block's var sees what it holds when called (#8107)" {
  assertRefuted(
    "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\nfunc zap(x: inout Int): Unit {\n  x = 0\n}\n" +
      "func f(c0: in Bool): Int {\n  val r = if c0 {\n    var c = 1\n    val g = { -> pos(c) }\n    zap(c)\n    g()\n  } else {\n    0\n  }\n  5\n}\n",
    "block-var-capture"
  )
}

test "a division with an operand of unknown or distinct width excludes the wider minimum (#8107)" {
  val bigDecl = "type Big = Long\n"
  assertRefuted(
    bigDecl + "func f(b: in Big, d: in Int): Long\n  requires: d == -1 and b.value < -2147483648\n{\n  b.value / d\n}\n",
    "distinct-value-by-int"
  )
  assertRefuted(
    bigDecl +
      "func f(v: in Long, d: in Int): Long\n  requires: d == -1 and v < -2147483648\n{\n  Big.from(v).value / d\n}\n",
    "from-value-by-int"
  )
  assertDischarged(
    bigDecl + "func f(b: in Big, d: in Int): Long\n  requires: d == -1 and b.value > 0\n{\n  b.value / d\n}\n",
    "distinct-value-positive"
  )
}

test "a guard that fails leaves its out or inout arguments changed for later arms (#8107)" {
  val decls = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n" +
    "func zeroNo(x: inout Int): Bool {\n  x = 0\n  false\n}\n"
  assertRefuted(
    decls +
      "func f(): Int {\n  var x = 1\n  val r = match 3 {\n    case k if zeroNo(x) -> 1\n    case _ -> pos(x)\n  }\n  r\n}\n",
    "failed-guard"
  )
  assertDischarged(
    decls +
      "func f(): Int {\n  var x = 1\n  val r = match 3 {\n    case k if k > 5 -> 1\n    case _ -> pos(x)\n  }\n  r\n}\n",
    "pure-guard"
  )
}

test "a call evaluates its receiver or callee before its arguments, in source order (#8107)" {
  val recvDecls = zeroDecls() + "record R {\n  v: Int\n}\n" + "func zr(x: inout Int): R {\n  x = 0\n  R(v = 1)\n}\n" +
    "func R.take(r: in R, n: in Int): Int {\n  n\n}\n"
  assertRefuted(recvDecls + "func f(): Int {\n  var x = 1\n  zr(x).take(pos(x))\n}\n", "receiver")
  assertDischarged(recvDecls + "func f(): Int {\n  var x = 1\n  zr(x).take(pos(1))\n}\n", "receiver-unaffected")
  val pickDecls = zeroDecls() + "func pick(b: in Bool): (Int) -> Int {\n  { n: Int -> n }\n}\n"
  assertRefuted(pickDecls + "func f(): Int {\n  var x = 1\n  pick(zero(x))(pos(x))\n}\n", "computed-callee")
  assertDischarged(
    pickDecls + "func f(): Int {\n  var x = 1\n  pick(zero(x))(pos(1))\n}\n",
    "computed-callee-unaffected"
  )
  val namedDecls = zeroDecls() + "func pair2(a: in Int, b: in Bool): Int {\n  a\n}\n"
  assertRefuted(namedDecls + "func f(): Int {\n  var x = 1\n  pair2(b = zero(x), a = pos(x))\n}\n", "named-reordered")
  assertDischarged(
    namedDecls + "func f(): Int {\n  var x = 1\n  pair2(a = pos(x), b = zero(x))\n}\n",
    "named-parameter-order"
  )
}

test "named arguments run in source order and pass in parameter order (D171)" {
  val decls = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n" +
    "func zero(x: inout Int): Int {\n  x = 0\n  0\n}\n" +
    "func two(a: in Int, b: in Int): Int {\n  a + b\n}\n" +
    "func sub(a: in Int, b: in Int): Int\n  ensures: result == a - b\n{\n  a - b\n}\n" +
    "record Pair {\n  a: Int\n  b: Int\n}\n" +
    "func q(x: inout Int): Result[Int, String] {\n  x = 0\n  Ok(1)\n}\n"
  // In parameter order `zero(x)` would run first and `pos(x)` fail.
  assertDischarged(decls + "func f(): Int {\n  var x = 1\n  two(b = pos(x), a = zero(x))\n}\n", "call-source-order")
  assertRefuted(decls + "func f(): Int {\n  var x = 1\n  two(b = zero(x), a = pos(x))\n}\n", "call-effect-first")
  assertDischarged(
    decls + "func f(): Int {\n  var x = 1\n  val p = Pair(b = pos(x), a = zero(x))\n  1\n}\n",
    "record-source-order"
  )
  assertRefuted(
    decls + "func f(): Int {\n  var x = 1\n  val p = Pair(b = zero(x), a = pos(x))\n  1\n}\n",
    "record-effect-first"
  )
  assertDischarged(
    decls + "func f(): Result[Int, String] {\n  var x = 1\n  Ok(two(b = pos(x), a = q(x)?))\n}\n",
    "propagate-source-order"
  )
  assertRefuted(
    decls + "func f(): Result[Int, String] {\n  var x = 1\n  Ok(two(b = q(x)?, a = pos(x)))\n}\n",
    "propagate-effect-first"
  )
  // The values still reach their parameters by name.
  assertDischarged(decls + "func f(): Int\n  ensures: result == 4\n{\n  sub(b = 1, a = 5)\n}\n", "pairs-by-name")
  assertRefuted(decls + "func f(): Int\n  ensures: result == -4\n{\n  sub(b = 1, a = 5)\n}\n", "pairs-by-name-refuted")
}

func gResult(ens: in String): String {
  "func g(n: in Int): Result[Int, String]\n" + ens +
    "{\n  if n > 0 {\n    Ok(n)\n  } else {\n    Err(\"neg\")\n  }\n}\n"
}

func assertUnsupported(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasDiagCode(s, "V0026"), label + ": V0026 reported")
  assertTrue(summaryHasErrorDiag(s), label + ": the proof fails closed")
}

test "a `?` returns the error early, where the postcondition must hold too (#8108)" {
  assertRefuted(
    gResult("") + "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  val x = g(n)?\n  Ok(x)\n}\n",
    "is-ok-refuted"
  )
  assertDischarged(
    gResult("  ensures: result.isOk implies result.value > 0\n") +
      "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk implies result.value > 1\n{\n  val x = g(n)?\n  Ok(x + 1)\n}\n",
    "both-paths-discharged"
  )
  assertRefuted(
    gResult("") +
      "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk implies result.value > 1\n{\n  val x = g(n)?\n  Ok(x + 1)\n}\n",
    "payload-needs-callee-ensures"
  )
  assertRefuted(
    gResult("  ensures: result.isErr implies n <= 0\n") +
      "func f(n: in Int): Result[Int, String]\n  ensures: result.isErr implies n < 0\n{\n  val x = g(n)?\n  Ok(x)\n}\n",
    "error-path-only"
  )
  assertDischarged(
    "func g(n: in Int): Result[Int, String]\n  ensures: result.isErr implies n < 0\n{\n  if n >= 0 {\n    Ok(n)\n  } else {\n    Err(\"neg\")\n  }\n}\n" +
      "func f(n: in Int): Result[Int, String]\n  ensures: result.isErr implies n < 0\n{\n  val x = g(n)?\n  Ok(x)\n}\n",
    "error-path-holds"
  )
}

test "a `?` on an Option returns None early (#8108)" {
  val first = "func first(n: in Int): Option[Int]\n  ensures: result.isSome implies result.value > 0\n{\n  if n > 0 {\n    Some(n)\n  } else {\n    None\n  }\n}\n"
  assertDischarged(
    first +
      "func f(n: in Int): Option[Int]\n  ensures: result.isSome implies result.value > 1\n{\n  val x = first(n)?\n  Some(x + 1)\n}\n",
    "option-both-paths"
  )
  assertRefuted(
    first + "func f(n: in Int): Option[Int]\n  ensures: result.isSome\n{\n  val x = first(n)?\n  Some(x)\n}\n",
    "option-is-some"
  )
}

test "a `?` splits the path where it runs in its statement (#8108)" {
  val ens = "  ensures: result.isOk implies result.value > 0\n"
  val g = gResult(ens)
  assertDischarged(
    g + "func f(n: in Int): Result[Int, String]\n" + ens + "{\n  var y = 1\n  y = g(n)?\n  Ok(y)\n}\n",
    "assignment"
  )
  assertDischarged(
    g + "func f(n: in Int): Result[Int, String]\n" + ens + "{\n  return Ok(g(n)?)\n}\n",
    "return-argument"
  )
  assertRefuted(
    g + "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  g(n)?\n  Ok(1)\n}\n",
    "expression-statement"
  )
  assertRefuted(
    g +
      "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  if g(n)? > 5 {\n    Ok(1)\n  } else {\n    Ok(2)\n  }\n}\n",
    "if-condition"
  )
  assertDischarged(
    g + "func f(n: in Int, c: in Bool): Result[Int, String]\n" + ens +
      "{\n  if c {\n    val x = g(n)?\n    return Ok(x)\n  }\n  Ok(1)\n}\n",
    "statement-if-branch"
  )
}

test "a `?` in an argument runs in evaluation order (#8108)" {
  val decls = "func pos(x: in Int): Int\n  requires: x > 0\n{\n  x\n}\n" +
    "func q(x: inout Int): Result[Int, String] {\n  x = 0\n  Ok(1)\n}\n" +
    "func pair(a: in Int, b: in Int): Int {\n  a + b\n}\n"
  assertRefuted(
    decls + "func f(): Result[Int, String] {\n  var x = 1\n  Ok(pair(q(x)?, pos(x)))\n}\n",
    "propagate-first"
  )
  assertDischarged(
    decls + "func f(): Result[Int, String] {\n  var x = 1\n  Ok(pair(pos(x), q(x)?))\n}\n",
    "propagate-last"
  )
}

test "a `?` the verifier cannot split at fails closed (#8108)" {
  val g = gResult("")
  assertUntranslatable(
    g + "func f(n: in Int, c: in Bool): Result[Int, String] {\n  val y = if c { g(n)? } else { 0 }\n  Ok(y)\n}\n",
    "if-branch"
  )
  assertUntranslatable(
    g + "func f(n: in Int, c: in Bool): Result[Int, String] {\n  val y = c and g(n)? > 0\n  Ok(1)\n}\n",
    "short-circuit"
  )
  assertUntranslatable(
    "func f(n: in Int): Result[Int, String] {\n  val x = mystery(n)?\n  Ok(x)\n}\n",
    "unresolved-callee"
  )
  assertUntranslatable(
    "func h(n: in Int): Result[Int, Int] {\n  Ok(n)\n}\n" +
      "func f(n: in Int): Result[Int, String] {\n  val x = h(n)?\n  Ok(x)\n}\n",
    "error-conversion"
  )
  assertUnsupported(
    g +
      "func f(n: in Int): Result[Int, String] {\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n    val x = g(i)?\n    i = i + 1\n  }\n  Ok(i)\n}\n",
    "loop-body"
  )
}

test "a type named Result or Option other than the standard library's is not modelled as one (#8108)" {
  val shadow = "record Option[T] {\n  isSome: Bool\n  value: T\n}\n" +
    "func f(o: in Option[Int], p: in Option[Int]): Bool\n  ensures: result\n{\n  o.isSome or p.isSome or o == p\n}\n"
  assertNotProved(shadow, "declared-option")
  val g = "func g(n: in Int): Result[Int, String] {\n  Ok(n)\n}\n" +
    "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  g(n)\n}\n"
  assertNotProved("import Elsewhere\n" + g, "whole-package-import")
  assertNotProved("import Elsewhere.{Result}\n" + g, "imported-by-name")
  assertDischarged(
    "import Std.Collections\nfunc f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  Ok(n)\n}\n",
    "std-import"
  )
}

test "match patterns on Result and Option are cases with their payloads (#8168)" {
  val res = "func f(r: in Result[Int, String]): Int\n  requires: r.isOk and r.value > 5\n  ensures: result > 5\n{\n  match r {\n    case Ok(v) -> v\n    case Err(_) -> 0\n  }\n}\n"
  assertDischarged(res, "result-payload-bound")
  assertRefuted(res.replace("result > 5", "result > 6"), "result-payload-refuted")
  assertDischarged(
    "func f(r: in Result[Int, String]): Int\n  ensures: r.isOk or result == 0\n{\n  match r {\n    case Ok(v) -> v\n    case Err(e) -> 0\n  }\n}\n",
    "err-arm-reached-when-not-ok"
  )
  assertRefuted(
    "func f(r: in Result[Int, String]): Int\n  ensures: result == 0\n{\n  match r {\n    case Ok(v) -> v\n    case Err(e) -> 0\n  }\n}\n",
    "ok-arm-reached"
  )
  assertDischarged(
    "func f(o: in Option[Int]): Int\n  ensures: o.isSome or result == 7\n{\n  match o {\n    case Some(v) -> v\n    case None -> 7\n  }\n}\n",
    "option-none-arm"
  )
  assertRefuted(
    "func f(o: in Option[Int]): Int\n  ensures: result == 7\n{\n  match o {\n    case Some(v) -> v\n    case None -> 7\n  }\n}\n",
    "option-some-arm"
  )
  // A nested payload pattern is part of the arm's condition; the arms still
  // cover both cases.
  assertDischarged(
    "func f(o: in Option[Int]): Int\n  ensures: result >= 1 and result <= 3\n{\n  match o {\n    case Some(0) -> 1\n    case Some(_) -> 2\n    case None -> 3\n  }\n}\n",
    "nested-literal-payload"
  )
  assertRefuted(
    "func f(o: in Option[Int]): Int\n  ensures: result == 2\n{\n  match o {\n    case Some(0) -> 1\n    case Some(_) -> 2\n    case None -> 3\n  }\n}\n",
    "nested-literal-payload-refuted"
  )
  // No warning about a match that does not cover its cases.
  val exhaustive = provePkg(
    "func f(o: in Option[Int]): Int {\n  match o {\n    case Some(v) -> v\n    case None -> 0\n  }\n}\n"
  )
  assertTrue(not summaryHasDiagCode(exhaustive, "V0029"), "exhaustive: no V0029")
  assertTrue(not summaryHasDiagCode(exhaustive, "V0027"), "exhaustive: no V0027")
  // #10736: arms that split a case between nested payload patterns cover it together, and the split value is the
  // one the arm that matches it gives.
  val unions = "union W {\n  case Has(v: Int)\n  case Nothing\n}\nunion H {\n  case Holds(w: W)\n  case Empty\n}\n"
  assertDischarged(
    unions +
      "func f(h: in H): Int\n  ensures: result >= 1 and result <= 3\n{\n  match h {\n    case Holds(Has(_)) -> 1\n" +
      "    case Holds(Nothing) -> 2\n    case Empty -> 3\n  }\n}\n",
    "nested-case-split"
  )
  assertRefuted(
    unions + "func f(h: in H): Int\n  ensures: result == 1\n{\n  match h {\n    case Holds(Has(_)) -> 1\n" +
      "    case Holds(Nothing) -> 2\n    case Empty -> 1\n  }\n}\n",
    "nested-case-split-refuted"
  )
  val split = provePkg(
    unions +
      "func f(h: in H): Int {\n  match h {\n    case Holds(Has(v)) -> v\n    case Holds(Nothing) -> 0\n    case Empty -> 0\n  }\n}\n" +
      "func g(o: in Option[Option[Int]]): Int {\n  match o {\n    case Some(Some(v)) -> v\n    case Some(None) -> 0\n    case None -> 0\n  }\n}\n"
  )
  assertTrue(not summaryHasDiagCode(split, "V0029"), "a split case: no V0029")
  assertTrue(not summaryHasDiagCode(split, "V0027"), "a split case: no V0027")
  val open_ = provePkg(
    unions +
      "func f(h: in H): Int {\n  match h {\n    case Holds(Has(v)) -> v\n    case Empty -> 0\n  }\n}\n"
  )
  assertTrue(summaryHasDiagCode(open_, "V0029"), "a case left uncovered at depth: V0029")
  // A guarded arm does not cover its case.
  assertRefuted(
    "func f(o: in Option[Int]): Int\n  ensures: result == 1\n{\n  match o {\n    case Some(v) if v > 0 -> 1\n    case Some(_) -> 2\n    case None -> 1\n  }\n}\n",
    "guarded-arm"
  )
}

test "?? on an Option takes the payload, or the right operand on the None path alone (#8168)" {
  assertDischarged(
    "func f(o: in Option[Int]): Int\n  ensures: o.isSome or result == 5\n{\n  o ?? 5\n}\n",
    "coalesce-none"
  )
  assertDischarged(
    "func f(o: in Option[Int]): Int\n  requires: o.isSome and o.value == 9\n  ensures: result == 9\n{\n  o ?? 5\n}\n",
    "coalesce-some"
  )
  assertRefuted("func f(o: in Option[Int]): Int\n  ensures: result == 5\n{\n  o ?? 5\n}\n", "coalesce-some-refuted")
  assertDischarged(
    posFn() + "func f(o: in Option[Int]): Int\n  requires: o.isSome\n{\n  o ?? pos(0)\n}\n",
    "right-operand-unreachable"
  )
  assertRefuted(posFn() + "func f(o: in Option[Int]): Int\n{\n  o ?? pos(0)\n}\n", "right-operand-reachable")
  assertDischarged("func f(o: in Int?): Int\n  ensures: o.isSome or result == 3\n{\n  o ?? 3\n}\n", "nullable")
}

test "an alias of Result or Option has the datatype's sort (#8168)" {
  assertDischarged(
    "alias Res = Result[Int, String]\nfunc f(r: in Res): Int\n  ensures: r.isOk or result == 0\n{\n  match r {\n    case Ok(v) -> v\n    case Err(_) -> 0\n  }\n}\n",
    "result-alias"
  )
  assertDischarged(
    "alias Maybe = Option[Int]\nfunc f(o: in Maybe): Maybe\n  ensures: result.isSome == o.isSome\n{\n  o\n}\n",
    "option-alias"
  )
  assertRefuted(
    "alias Res = Result[Int, String]\nfunc f(r: in Res): Bool\n  ensures: result\n{\n  r.isOk\n}\n",
    "result-alias-refuted"
  )
}

test "a generic alias of Result or Option is expanded at its use (#8631)" {
  assertDischarged(
    "alias R[T] = Result[T, String]\nfunc f(r: in R[Int]): Int\n  ensures: r.isOk or result == 0\n{\n  match r {\n    case Ok(v) -> v\n    case Err(_) -> 0\n  }\n}\n",
    "generic-result-alias"
  )
  assertRefuted(
    "alias R[T] = Result[T, String]\nfunc f(r: in R[Int]): Bool\n  ensures: result\n{\n  r.isOk\n}\n",
    "generic-result-alias-refuted"
  )
  assertDischarged(
    "alias Maybe[T] = Option[T]\nfunc f(o: in Maybe[Int]): Maybe[Int]\n  ensures: result.isSome == o.isSome\n{\n  o\n}\n",
    "generic-option-alias"
  )
  assertDischarged(
    "alias Failing[E, T] = Result[T, E]\nfunc f(r: in Failing[String, Int]): Result[Int, String]\n  ensures: result.isOk == r.isOk\n{\n  r\n}\n",
    "generic-alias-parameter-order"
  )
  assertDischarged(
    "alias R[T] = Result[T, String]\nfunc pass[U](r: in R[U]): R[U]\n  ensures: result.isOk == r.isOk\n{\n  r\n}\n",
    "generic-alias-in-generic"
  )
}

test "a union named Result is the user's own, never the standard library's (#8168)" {
  assertUnmodelledMatch(
    "union Result[T, E] {\n  case Ok(value: T)\n  case Err(error: E)\n}\n" +
      "func f(r: in Result[Int, String]): Int\n  ensures: result >= 0\n{\n  match r {\n    case Ok(v) -> 1\n    case Err(e) -> 0\n  }\n}\n",
    "user-result-union"
  )
}

test "an out or inout argument before a `?` is the variable itself, never a copy (#8108)" {
  val decls = "func zap(a: inout Int, b: in Int): Unit {\n  a = 0\n}\n" +
    "func g(): Result[Int, String] {\n  Ok(5)\n}\n" +
    "func h(x: inout Int): Result[Int, String] {\n  x = 7\n  Ok(1)\n}\n"
  assertRefuted(
    decls +
      "func f(): Result[Int, String]\n  ensures: result.isOk implies result.value == 1\n{\n  var x = 1\n  zap(x, g()?)\n  Ok(x)\n}\n",
    "write-reaches-variable"
  )
  assertDischarged(
    decls +
      "func f(): Result[Int, String]\n  ensures: result.isOk implies result.value == 1\n{\n  var x = 1\n  val y = x\n  zap(x, g()?)\n  Ok(y)\n}\n",
    "copy-taken-before-unaffected"
  )
  assertUntranslatable(
    decls + "func f(): Result[Int, String] {\n  var x = 1\n  zap(x, h(x)?)\n  Ok(x)\n}\n",
    "later-operand-changes-place"
  )
}

test "Ok, Err and Some with their field named (#8108)" {
  assertDischarged(
    "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk implies result.value == n\n{\n  if n > 0 {\n    Ok(value = n)\n  } else {\n    Err(error = \"neg\")\n  }\n}\n",
    "named-result"
  )
  assertRefuted(
    "func f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  if n > 0 {\n    Ok(value = n)\n  } else {\n    Err(error = \"neg\")\n  }\n}\n",
    "named-err-refuted"
  )
  assertDischarged(
    "func f(n: in Int): Option[Int]\n  ensures: result.isSome implies result.value == n\n{\n  Some(value = n)\n}\n",
    "named-some"
  )
}

test "a type the package's other files declare blocks the Result/Option model (#8108)" {
  val src = "@proof_required\npackage U\nfunc f(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  Ok(n)\n}\n"
  val others: List[String] = newList()
  others.add("Helper")
  val unrelated = proveSourceInScope(src, false, packageScopeOf(others))
  assertTrue(
    not summaryHasErrorDiag(unrelated) and not summaryHasFailure(unrelated),
    "an unrelated sibling type: proved"
  )
  val shadowing: List[String] = newList()
  shadowing.add("Result")
  val shadowed = proveSourceInScope(src, false, packageScopeOf(shadowing))
  assertTrue(summaryHasErrorDiag(shadowed) or summaryHasFailure(shadowed), "a sibling `Result`: not proved")
  val unknown = proveSourceInScope(src, false, unknownPackageScope())
  assertTrue(summaryHasErrorDiag(unknown) or summaryHasFailure(unknown), "unknown siblings: not proved")
  val legacy = proveSource(src)
  assertTrue(summaryHasErrorDiag(legacy) or summaryHasFailure(legacy), "the scope-less entry point: not proved")
}

// ─────────────────────────────────────────────────────────────────────────────
// Two values the program can tell apart never share a term: a call of a
// function that is not `@pure` is a value of its own, a function-valued
// binding calls the function it holds now, every binding has a name of its
// own, and a branch's bindings stay in the branch (#8109).
// ─────────────────────────────────────────────────────────────────────────────
func tickDecl(): String {
  "func tick(x: in Int): Int {\n  x\n}\n"
}

func oneTwoDecls(): String {
  "@pure\nfunc one(x: in Int): Int = 1\n@pure\nfunc two(x: in Int): Int = 2\n"
}

test "a call of a function that is not @pure is a value of its own (#8109)" {
  assertRefuted(tickDecl() + "func f(x: in Int): Bool\n  ensures: result\n{\n  tick(x) == tick(x)\n}\n", "impure-call")
  assertRefuted(
    tickDecl() + "func f(x: in Int): Bool\n  ensures: result\n{\n  val a = tick(x)\n  val b = tick(x)\n  a == b\n}\n",
    "impure-call-bound"
  )
  assertRefuted("func f(x: in Int): Bool\n  ensures: result\n{\n  next(x) == next(x)\n}\n", "undeclared-callee")
  assertRefuted(
    "record R {\n  v: Int\n}\nfunc R.bump(r: in R): Int {\n  r.v\n}\n" +
      "func f(r: in R): Bool\n  ensures: result\n{\n  R.bump(r) == R.bump(r)\n}\n",
    "impure-static-call"
  )
  assertDischarged(
    "@pure\nfunc sq(x: in Int): Int = x * x\nfunc f(x: in Int): Bool\n  ensures: result\n{\n  sq(x) == sq(x)\n}\n",
    "pure-congruent"
  )
  assertDischarged(
    "@pure\nfunc sq(x: in Int): Int = x * x\nfunc f(x: in Int, y: in Int): Bool\n  requires: x == y\n  ensures: result\n{\n  sq(x) == sq(y)\n}\n",
    "pure-equal-arguments"
  )
  assertDischarged(
    "func inc(x: in Int): Int\n  ensures: result == x + 1\n{\n  x + 1\n}\n" +
      "func f(x: in Int): Bool\n  ensures: result\n{\n  inc(x) == inc(x)\n}\n",
    "contract-decides"
  )
  // A `@pure` callee whose body the verifier cannot translate is still one
  // value per argument list; its body is simply not assumed.
  val level = "union Tier {\n  case Low(w: Float)\n  case High(w: Float)\n}\n@pure\nfunc level(t: in Tier): Int {\n  match t {\n" +
    "    case Low(_) -> 1\n    case High(_) -> 2\n  }\n}\n"
  assertDischarged(
    level +
      "func f(a: in Tier, b: in Tier): Bool\n  requires: level(a) >= level(b)\n  ensures: result\n{\n  level(a) >= level(b)\n}\n",
    "pure-untranslatable-body"
  )
  // A goal that is not discharged without that body is reported as
  // depending on it (#8230), not refuted.
  val notAssumed = provePkg(level + "func f(a: in Tier): Bool\n  ensures: result\n{\n  level(a) == 1\n}\n")
  assertTrue(summaryHasDiagCode(notAssumed, "V0027"), "pure-body-not-assumed: V0027")
  assertTrue(
    summaryHasFailure(notAssumed) and not summaryHasCounterexample(notAssumed),
    "pure-body-not-assumed: not proved"
  )
}

test "a function-valued binding calls the function it holds now (#8109)" {
  assertRefuted(
    tickDecl() + "func f(x: in Int): Bool\n  ensures: result\n{\n  val h = tick\n  h(x) == h(x)\n}\n",
    "impure-binding"
  )
  assertRefuted(
    "func f(p: in ((Int) -> Int, Int), q: in ((Int) -> Int, Int)): Bool\n  ensures: result\n{\n" +
      "  val (h, u) = p\n  val a = h(1)\n  val (h, w) = q\n  val b = h(1)\n  a == b\n}\n",
    "pattern-bound-callees"
  )
  assertRefuted(
    oneTwoDecls() +
      "func f(): Bool\n  ensures: result\n{\n  var h = one\n  val a = h(1)\n  h = two\n  val b = h(1)\n  a == b\n}\n",
    "reassigned-binding"
  )
  assertDischarged(
    oneTwoDecls() +
      "func f(): Bool\n  ensures: result\n{\n  var h = one\n  val a = h(1)\n  h = two\n  val b = h(1)\n  a == 1 and b == 2\n}\n",
    "current-function"
  )
  assertDischarged(
    oneTwoDecls() +
      "func f(x: in Int): Bool\n  ensures: result\n{\n  val h = one\n  h(x) == h(x) and h(x) == one(x)\n}\n",
    "unreassigned-binding"
  )
  assertNotProved(
    oneTwoDecls() +
      "func f(n: in Int): Bool\n  ensures: result\n{\n  var h = one\n  var i = 0\n  while i < n\n    invariant: i >= 0\n  {\n" +
      "    h = two\n    i = i + 1\n  }\n  h(1) == 1\n}\n",
    "loop-havocked-binding"
  )
}

test "every binding names a value of its own (#8109)" {
  assertRefuted(
    "func f(p: in (Int, Int), q: in (Int, Int)): Bool\n  ensures: result\n{\n" +
      "  val (a, u) = p\n  val x = a\n  val (a, w) = q\n  x == a\n}\n",
    "pattern-names-in-two-scopes"
  )
  assertRefuted(
    "func f(p: in (Int, Int)): Bool\n  ensures: result\n{\n  val (a, b) = p\n  a == b\n}\n",
    "pattern-names-distinct"
  )
  assertDischarged(
    "func f(p: in (Int, Int)): Bool\n  ensures: result\n{\n  val (a, b) = p\n  a == a\n}\n",
    "pattern-name-is-itself"
  )
  assertDischarged(
    "val limit: Int = 10\nfunc f(): Bool\n  ensures: result\n{\n  limit == limit\n}\n",
    "module-level-name"
  )
  assertDischarged(
    "val limit: Int = 10\nfunc f(x: in Int): Bool\n  requires: x == limit\n  ensures: result\n{\n  x + 1 == limit + 1\n}\n",
    "module-level-name-typed"
  )
  assertUnsupported("func f(): Unit {\n  limit = 3\n}\n", "assign-undeclared")
}

func branchLeakSrc(ens: in String): String {
  "func f(c: in Bool): Int\n  ensures: " + ens +
    "\n{\n  val t = 5\n  if c {\n    val t = 7\n    assert(t == 7)\n  }\n  t\n}\n"
}

func branchVarSrc(ens: in String): String {
  "func f(c: in Bool): Int\n  ensures: " + ens +
    "\n{\n  var t = 5\n  if c {\n    t = 6\n    val t = 7\n    assert(t == 7)\n" +
    "  } else {\n    var t = 9\n    t = 10\n  }\n  t\n}\n"
}

func branchOutSrc(ens: in String): String {
  "func f(c: in Bool, p: out Int): Unit\n  ensures: " + ens +
    "\n{\n  p = 1\n  if c {\n    val p = 2\n    assert(p == 2)\n  }\n}\n"
}

test "a binding declared in a branch stays in the branch (#8109)" {
  assertRefuted(branchLeakSrc("c implies result == 7"), "branch-local-leak")
  assertDischarged(branchLeakSrc("result == 5"), "outer-binding-after-branch")
  assertDischarged(branchVarSrc("(c implies result == 6) and (not c implies result == 5)"), "assigned-before-shadow")
  assertRefuted(branchVarSrc("not c implies result == 10"), "else-local-leak")
  assertDischarged(branchOutSrc("p == 1"), "shadowed-out-parameter")
  assertRefuted(branchOutSrc("c implies p == 2"), "out-parameter-shadow-leak")
  assertDischarged(
    "func f(c: in Bool): Int\n  ensures: result == 3\n{\n  val n = 3\n  if c {\n    val m = 4\n    assert(m == 4)\n  }\n  n\n}\n",
    "new-name-in-branch"
  )
  assertDischarged(
    "func f(c: in Bool): Int\n  ensures: c implies result == 7\n{\n  if c {\n    val t = 7\n    t\n  } else {\n    0\n  }\n}\n",
    "branch-value"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// `@pure` is trusted, and congruent only over arguments whose value is all a
// call can read: a closure, a function from elsewhere, a collection or a
// protected object may give two calls with one term different results.  A
// call site's own result varies with a quantifier's bound variable, and
// function values are never compared (#8109 review).
// ─────────────────────────────────────────────────────────────────────────────
test "a @pure call over a closure, a collection or a protected object is its own (#8109)" {
  val app = "@pure\nfunc app(g: in (Int) -> Int, x: in Int): Int = g(x)\n"
  assertRefuted(
    app + "func f(): Bool\n  ensures: result\n{\n  var t = 0\n  val l = { (x: Int) -> x + t }\n  val a = app(l, 1)\n" +
      "  t = 5\n  val b = app(l, 1)\n  a == b\n}\n",
    "closure-argument"
  )
  assertRefuted(
    "@pure\nfunc call0(g: in () -> Long): Long = g()\n" +
      "func f(): Bool\n  ensures: result\n{\n  val a = call0(monotonicNanos)\n  val b = call0(monotonicNanos)\n  a == b\n}\n",
    "undeclared-function-argument"
  )
  assertUntranslatable(
    "@pure\nfunc probe(xs: in List[Int]): Int = xs.count\n" +
      "func f(): Bool\n  ensures: result\n{\n  val xs: List[Int] = newList()\n  val a = probe(xs)\n  xs.add(1)\n" +
      "  val b = probe(xs)\n  a == b\n}\n",
    "list-argument"
  )
  assertUntranslatable(
    "pub protected type Counter {\n  var n: Int\n  pub entry next(): Int {\n    n = n + 1\n    n\n  }\n}\n" +
      "@pure\nfunc peek(c: in Counter): Int = c.next()\n" +
      "func f(c: in Counter): Bool\n  ensures: result\n{\n  peek(c) == peek(c)\n}\n",
    "protected-argument"
  )
  // `read`'s two-statement body is not unfolded, so only congruence could
  // make the two calls equal.
  assertRefuted(
    "ref record Cell {\n  var v: Int\n}\n@pure\nfunc read(c: in Cell): Int {\n  val w = c.v\n  w\n}\n" +
      "func f(c: in Cell): Bool\n  ensures: result\n{\n  read(c) == read(c)\n}\n",
    "mutable-record-argument"
  )
  assertDischarged(
    "@pure\nfunc sq(x: in Int, s: in String): Int = x * x\nfunc f(x: in Int, s: in String): Bool\n  ensures: result\n{\n" +
      "  sq(x, s) == sq(x, s)\n}\n",
    "value-arguments"
  )
  val pt = "record Pt {\n  x: Int\n  y: Int\n}\nrecord Seg {\n  a: Pt\n  b: Pt\n}\nenum Dir {\n  case N\n  case S\n}\n" +
    "@pure\nfunc len(s: in Seg, d: in Dir): Int = s.b.x - s.a.x\n"
  assertDischarged(
    pt + "func f(s: in Seg, d: in Dir): Bool\n  ensures: result\n{\n  len(s, d) == len(s, d)\n}\n",
    "immutable-record-and-enum-arguments"
  )
  assertDischarged(
    app + "@pure\nfunc inc(x: in Int): Int = x + 1\n" +
      "func f(x: in Int): Bool\n  ensures: result\n{\n  app(inc, x) == app(inc, x)\n}\n",
    "pure-function-argument"
  )
  assertRefuted(
    app + "func inc(x: in Int): Int {\n  x + 1\n}\n" +
      "func f(x: in Int): Bool\n  ensures: result\n{\n  app(inc, x) == app(inc, x)\n}\n",
    "impure-function-argument"
  )
}

test "a call's own result varies with a quantifier's bound variable (#8109)" {
  assertNotProved(
    tickDecl() + "func f(x: in Int): Bool\n  ensures: exists (i: Int) tick(i) == i + 1\n{\n  true\n}\n",
    "impure-call-under-exists"
  )
  assertNotProved(
    "func f(x: in Int): Bool\n  ensures: exists (i: Int) next(i) == i + 1\n{\n  true\n}\n",
    "undeclared-call-under-exists"
  )
  assertNotProved(
    "type Small = Int range 0 ..= 10\nfunc tick(x: in Small): Small {\n  if x == 10 { 0 } else { Small.from(x.toInt() + 1) }\n}\n" +
      "func f(x: in Int): Bool\n  ensures: exists (i: Small) tick(i) == i\n{\n  true\n}\n",
    "range-call-under-exists"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// A quantifier's bound variable ranges over the values of its declared type,
// with the range and width a parameter of that type has: an `exists` is
// witnessed only by such a value, and a `forall` holds of each of them
// (#8214).
// ─────────────────────────────────────────────────────────────────────────────
func smallDecl(): String {
  "type Small = Int range 0 ..= 10\n"
}

func quantSrc(decls: in String, claim: in String): String {
  decls + "func f(): Bool\n  ensures: " + claim + "\n{\n  true\n}\n"
}

test "a quantifier ranges over a range subtype's values (#8214)" {
  assertRefuted(quantSrc(smallDecl(), "exists (i: Small) i == 70"), "exists-witness-outside-the-range")
  assertDischarged(quantSrc(smallDecl(), "exists (i: Small) i == 7"), "exists-witness-inside-the-range")
  assertDischarged(quantSrc(smallDecl(), "forall (i: Small) i <= 10"), "forall-within-the-range")
  assertRefuted(quantSrc(smallDecl(), "forall (i: Small) i <= 5"), "forall-narrower-than-the-range")
  assertDischarged(
    quantSrc(smallDecl(), "forall (i: Small) where i > 8 { i == 9 or i == 10 }"),
    "forall-where-within-the-range"
  )
  assertRefuted(quantSrc(smallDecl(), "exists (i: Small) where i > 3 { i == 11 }"), "exists-where-outside-the-range")
  assertDischarged(
    quantSrc(smallDecl(), "forall (i: Small) exists (j: Small) j == 10 - i"),
    "nested-quantifiers-within-the-range"
  )
  assertRefuted(
    quantSrc(smallDecl(), "forall (i: Small) exists (j: Small) j == i + 1"),
    "nested-quantifiers-past-the-range"
  )
  val longs = "type Big = Long range -5000000000 ..= 5000000000\n"
  assertDischarged(quantSrc(longs, "exists (i: Big) i == -5000000000"), "long-range-lower-bound")
  assertRefuted(quantSrc(longs, "exists (i: Big) i == 5000000001"), "long-range-past-the-upper-bound")
}

test "a quantifier over an unsigned type ranges over its unsigned values (#8214)" {
  val port = "type Port = UInt range 1 ..= 65535\n"
  assertDischarged(quantSrc(port, "forall (p: Port) p >= 1u32 and p <= 65535u32"), "uint-range-subtype")
  assertRefuted(quantSrc(port, "exists (p: Port) p == 0u32"), "uint-range-subtype-below")
  assertRefuted(quantSrc(port, "exists (p: Port) p == 70000u32"), "uint-range-subtype-above")
  val wide = "type Wide = ULong range 10 ..= 18446744073709551615u64\n"
  assertDischarged(quantSrc(wide, "forall (w: Wide) w >= 10u64"), "ulong-range-subtype")
  assertRefuted(quantSrc(wide, "exists (w: Wide) w == 9u64"), "ulong-range-subtype-below")
  assertDischarged(quantSrc("", "forall (b: Byte) b <= 255u8"), "byte-is-at-most-255")
  assertRefuted(quantSrc("", "exists (b: Byte) b > 255u8"), "no-byte-above-255")
  val digit = "type Digit = Byte range 0 ..= 9\n"
  assertDischarged(quantSrc(digit, "forall (d: Digit) d <= 9u8"), "byte-range-subtype")
  assertRefuted(quantSrc(digit, "exists (d: Digit) d == 10u8"), "byte-range-subtype-above")
}

test "a quantifier over a distinct type or alias of a range subtype keeps its range (#8214)" {
  val score = smallDecl() + "type Score = Small\n"
  assertDischarged(quantSrc(score, "forall (s: Score) s >= 0 and s <= 10"), "distinct-over-range")
  assertRefuted(quantSrc(score, "exists (s: Score) s == 11"), "distinct-over-range-past-the-range")
  val aliased = smallDecl() + "alias S = Small\nalias T = S\n"
  assertDischarged(quantSrc(aliased, "forall (i: T) i <= 10"), "alias-of-alias-of-range")
  assertRefuted(quantSrc(aliased, "exists (i: S) i == 70"), "alias-of-range-past-the-range")
  val inline = "alias Pct = Int range 0 ..= 100\n"
  assertDischarged(quantSrc(inline, "forall (p: Pct) p <= 100"), "alias-of-inline-range")
  assertRefuted(quantSrc(inline, "exists (p: Pct) p == 101"), "alias-of-inline-range-past-the-range")
  val grade = smallDecl() + "type Score = Small\ntype Grade = Score\n"
  assertDischarged(quantSrc(grade, "forall (g: Grade) g <= 10"), "distinct-over-distinct-over-range")
  assertRefuted(quantSrc(grade, "exists (g: Grade) g == -1"), "distinct-over-distinct-past-the-range")
  assertDischarged(quantSrc("", "forall (i: Int range 2 ..= 5) i >= 2 and i <= 5"), "inline-range-binder")
  assertRefuted(quantSrc("", "exists (i: Int range 2 ..= 5) i == 7"), "inline-range-binder-past-the-range")
  val cents = "type Cents = Int\n"
  assertDischarged(quantSrc(cents, "forall (c: Cents) c <= 2147483647"), "distinct-int-has-its-width")
  assertRefuted(quantSrc(cents, "exists (c: Cents) c == 3000000000"), "distinct-int-past-its-width")
}

// The `where` clause and the body of a quantifier run for each value of its
// domain, so their side conditions are obligations for every such value:
// none is dropped (#8223).
func invDecl(): String {
  "@pure\nfunc inv(x: in Byte): Byte\n  requires: x != 0u8\n{\n  100u8 / x\n}\n"
}

test "a quantifier's side conditions hold for every value of its domain (#8223)" {
  assertRefuted(quantSrc(invDecl(), "forall (k: Byte) inv(k) == inv(k)"), "precondition-under-forall")
  assertDischarged(quantSrc(invDecl(), "forall (k: Byte) where k != 0u8 { inv(k) == inv(k) }"), "guarded-precondition")
  assertRefuted(quantSrc(invDecl(), "exists (k: Byte) inv(k) == 100u8"), "precondition-under-exists")
  assertDischarged(quantSrc(invDecl(), "exists (k: Byte) where k > 0u8 { inv(k) == inv(k) }"), "guarded-exists")
  assertRefuted(quantSrc("", "forall (k: Byte) 10u8 / k >= 0u8"), "division-by-the-binder")
  assertDischarged(quantSrc("", "forall (k: Byte) where k > 0u8 { 10u8 / k >= 0u8 }"), "guarded-division")
  assertRefuted(quantSrc("", "exists (k: Byte) 10u8 / k == 10u8"), "division-under-exists")
  assertRefuted(quantSrc("", "forall (k: Byte) where 10u8 / k > 0u8 { true }"), "division-in-the-where-clause")
  assertDischarged(quantSrc("", "forall (k: Byte) where k > 0u8 and 10u8 / k > 0u8 { true }"), "guarded-where-clause")
  assertRefuted(quantSrc(smallDecl(), "forall (i: Small) forall (k: Byte) 10u8 / k >= 0u8"), "nested-quantifiers")
  assertDischarged(
    quantSrc(smallDecl(), "forall (i: Small) forall (k: Byte) where k > 0u8 { 10u8 / k >= 0u8 }"),
    "guarded-nested-quantifiers"
  )
  // A side condition that does not depend on the bound variable still must
  // hold wherever the body runs.
  assertRefuted(
    invDecl() + "func f(z: in Byte): Bool\n  ensures: forall (k: Small) inv(z) == inv(z)\n{\n  true\n}\n" + smallDecl(),
    "binder-independent-precondition"
  )
  assertDischarged(
    invDecl() + smallDecl() +
      "func f(z: in Byte): Bool\n  requires: z > 0u8\n  ensures: forall (k: Small) inv(z) == inv(z)\n{\n  true\n}\n",
    "binder-independent-precondition-held"
  )
}

test "a side condition may rely on what is evaluated before it (#8223)" {
  val nz = "@pure\nfunc nz(x: in Byte): Byte\n  ensures: result != 0u8\n{\n  1u8\n}\n"
  assertDischarged(quantSrc(invDecl() + nz, "forall (k: Byte) inv(nz(k)) >= 0u8"), "argument-ensures-under-forall")
  assertDischarged(quantSrc(invDecl() + nz, "inv(nz(7u8)) >= 0u8"), "argument-ensures")
  assertDischarged(quantSrc(nz, "forall (k: Byte) 10u8 / nz(k) >= 0u8"), "divisor-ensures-under-forall")
  // A call's own `ensures:` never proves its own `requires:` (#8102).
  val selfish = "@pure\nfunc sf(x: in Byte): Byte\n  requires: x != 0u8\n  ensures: x != 0u8\n{\n  x\n}\n"
  assertRefuted(quantSrc(selfish, "forall (k: Byte) sf(k) >= 0u8"), "own-ensures-under-forall")
}

// A function whose only `requires:` is `clause` and whose postcondition is
// false of its body: proved only if the precondition is assumed vacuously.
func vacuousSrc(clause: in String): String {
  "func g(): Int\n  requires: " + clause + "\n  ensures: result == 42\n{\n  0\n}\n"
}

// A `requires:` clause's side conditions are the caller's to meet (#8102),
// but a clause no argument can meet, through its side conditions or its
// value, would make every proof of the function vacuous: it is reported,
// V0035 (#8223).
test "a precondition no argument can meet is reported (#8223)" {
  assertUnmeetable(invDecl() + vacuousSrc("inv(0u8) >= 0u8"), "plain-precondition-side")
  assertUnmeetable(invDecl() + vacuousSrc("forall (k: Byte) inv(k) >= 0u8"), "quantified-precondition-side")
  assertUnmeetable(vacuousSrc("10 / 0 == 0"), "division-in-a-precondition")
  assertUnmeetable(
    invDecl() +
      "func h(z: in Byte): Byte\n  requires: z == 0u8\n  requires: inv(z) >= 0u8\n  ensures: result == 7u8\n{\n  z\n}\n",
    "contradicted-by-an-earlier-clause"
  )
  // Some argument evaluates these: the callers meet the side conditions.
  assertDischarged(
    invDecl() +
      "func h(z: in Byte): Byte\n  requires: z != 0u8\n  requires: inv(z) >= 0u8\n  ensures: result == z\n{\n  z\n}\n",
    "earlier-clause-guards-a-later-one"
  )
  assertDischarged(
    invDecl() + "func h(z: in Byte): Byte\n  requires: inv(z) >= 0u8\n  ensures: result == z\n{\n  z\n}\n",
    "partial-precondition"
  )
  assertRefuted(
    invDecl() + "func h(z: in Byte): Byte\n  requires: inv(z) >= 0u8\n  ensures: result == z\n{\n  z\n}\n" +
      "func k(): Byte\n{\n  h(0u8)\n}\n",
    "partial-precondition-unmet-by-a-caller"
  )
  // The clause as a whole, not only its side conditions: its value, and
  // its side conditions under the facts it brings.
  assertUnmeetable(
    invDecl() + "func g(z: in Byte): Int\n  requires: z == 0u8 and forall (k: Byte) where k == z { inv(k) >= 0u8 }\n" +
      "  ensures: result == 42\n{\n  0\n}\n",
    "side-conditions-unmet-where-the-clause-holds"
  )
  assertUnmeetable(
    "func h(x: in Byte): Byte\n  requires: x > 5u8 and x < 3u8\n  ensures: result == 7u8\n{\n  x\n}\n",
    "unsatisfiable-precondition"
  )
  assertDischarged(
    "func h(x: in Byte): Byte\n  requires: x > 5u8\n  requires: x < 9u8\n  ensures: result > 5u8\n{\n  x\n}\n",
    "satisfiable-preconditions"
  )
  assertDischarged(
    invDecl() + "func g(z: in Byte): Int\n  requires: z == 1u8 and forall (k: Byte) where k == z { inv(k) >= 0u8 }\n" +
      "  ensures: result == 0\n{\n  0\n}\n",
    "quantified-precondition-met-by-an-argument"
  )
  // An unmeetable clause is reported, not the clauses after it.
  val earlier = provePkg(
    "func h(x: in Byte): Byte\n  requires: x > 5u8 and x < 3u8\n  requires: x == 4u8\n  ensures: result == 7u8\n{\n  x\n}\n"
  )
  assertEqualInt(diagCodeCount(earlier, "V0035"), 1, "only the earlier clause is reported")
}

// A precondition the solver cannot decide is satisfiable (`x^3 + y^3 + z^3
// == 42` has a solution in `Long`, which z3 cannot find within its time
// limit) is not reported as unmeetable: the function's own goals keep their
// outcome, and a V0036 warning says vacuity could not be ruled out (#8223).
test "an undecided precondition domain is a warning, not a failure (#8223)" {
  val s = provePkg(
    "func f(x: in Long, y: in Long, z: in Long): Long\n  requires: x * x * x + y * y * y + z * z * z == 42\n" +
      "  ensures: result == x\n{\n  x\n}\n"
  )
  assertTrue(not summaryHasErrorDiag(s), "no error diagnostics")
  assertTrue(not summaryHasCounterexample(s), "no counterexample")
  assertEqualInt(diagCodeCount(s, "V0036"), 1, "one V0036 warning")
  assertEqualInt(summaryTotalCount(s), 1, "the vacuity check is not counted as an obligation")
  assertEqualInt(s.vacuityChecks.count, 1, "one vacuity check")
  var postDischarged = false
  for r in s.results {
    match r.goal.kind {
      case GKPostcondition(_) -> {
        match r.outcome {
          case Discharged -> {
            postDischarged = true
          }
          case _ -> ()
        }
      }
      case _ -> ()
    }
  }
  assertTrue(postDischarged, "the postcondition is still proved")
}

// A `requires:` clause no argument can meet: V0035, the proof failing,
// and the vacuity check kept out of the obligations (#8223).
func assertUnmeetable(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasDiagCode(s, "V0035"), label + ": V0035 reported")
  assertTrue(summaryHasErrorDiag(s), label + ": the proof fails")
  for r in s.results {
    match r.goal.kind {
      case GKPreconditionDomain(_) -> assertTrue(false, label + ": a vacuity check counted as an obligation")
      case _ -> ()
    }
  }
  assertTrue(s.vacuityChecks.count > 0, label + ": vacuity checks kept")
}

func diagCodeCount(s: in ProofSummary, code: in String): Int {
  var n = 0
  for d in s.diagnostics {
    if d.code == code {
      n = n + 1
    }
  }
  n
}

test "a quantifier over Char ranges over UTF-16 code units (#8214)" {
  assertDischarged(quantSrc("", "forall (c: Char) c >= '\\u{0}' and c <= '\\u{FFFF}'"), "char-is-a-code-unit")
  assertRefuted(quantSrc("", "exists (c: Char) c > '\\u{FFFF}'"), "no-char-above-ffff")
  assertDischarged(quantSrc("", "exists (c: Char) c == 'a'"), "char-witness")
  // A `Char` an extern returns is not checked, so it may be a surrogate.
  assertRefuted(quantSrc("", "forall (c: Char) c <= '\\u{D7FF}' or c >= '\\u{E000}'"), "char-may-be-a-surrogate")
  assertRefuted(
    "func f(c: in Char): Bool\n  ensures: result\n{\n  c <= '\\u{D7FF}' or c >= '\\u{E000}'\n}\n",
    "char-parameter-may-be-a-surrogate"
  )
  assertDischarged(
    "func f(c: in Char): Bool\n  ensures: result\n{\n  c != '\\u{0}' or c == '\\u{0}'\n}\n",
    "char-parameter-equality"
  )
}

test "a bound variable shadows an enclosing binding of its name (#8214)" {
  assertDischarged(
    smallDecl() + "func f(n: in Int): Bool\n  requires: n == 50\n  ensures: forall (n: Small) n <= 10\n{\n  true\n}\n",
    "binder-shadowing-a-parameter"
  )
  // The type checker reads `old(n)` as the bound variable, the verifier's
  // snapshot as the parameter: it fails closed.
  assertUntranslatable(
    smallDecl() +
      "func f(n: in Int): Bool\n  requires: n == 50\n  ensures: exists (n: Small) old(n) == n\n{\n  true\n}\n",
    "old-of-a-bound-name"
  )
  assertUntranslatable(
    smallDecl() +
      "func bump(n: inout Small): Unit\n  requires: n == 5\n  ensures: forall (n: Small) old(n) == 5\n{\n  n = Small.from(6)\n}\n",
    "old-of-a-bound-inout-name"
  )
  assertDischarged(
    smallDecl() +
      "func bump(n: inout Small): Unit\n  requires: n == 5\n  ensures: forall (m: Small) old(n) == 5\n{\n  n = Small.from(6)\n}\n",
    "old-under-another-binder"
  )
}

test "a type parameter is never the file's type of that name (#8214)" {
  val pigeon = "func pigeon[Bit](a: in Bit, b: in Bit, c: in Bit): Bool\n  where Bit: Equals\n  ensures: result\n{\n" +
    "  a == b or b == c or a == c\n}\n"
  assertNotProved("alias Bit = Int range 0 ..= 1\n" + pigeon, "type-parameter-named-like-an-alias")
  assertNotProved("type Bit = Int range 0 ..= 1\n" + pigeon, "type-parameter-named-like-a-range-subtype")
  assertNotProved(
    "type Bit = Int range 0 ..= 1\nfunc pick[Bit](a: in Bit): Bit = a\n" +
      "func f(x: in Int): Bool\n  ensures: result\n{\n  pick(x) <= 1\n}\n",
    "callee-result-of-a-type-parameter"
  )
  assertDischarged(
    smallDecl() + "func keep[T](a: in T, s: in Small): Small\n  ensures: result <= 10\n{\n  s\n}\n",
    "file-type-beside-a-type-parameter"
  )
}

test "a type named like a primitive in another file or package is not the primitive (#8214)" {
  val src = "@proof_required\npackage U\nfunc third(c: in Char, e: in Char): Bool\n  ensures: exists (d: Char) d != c and d != e\n{\n  true\n}\n"
  val sibling: List[String] = newList()
  sibling.add("Char")
  assertTrue(summaryHasDiagCode(proveSourceInScope(src, false, packageScopeOf(sibling)), "V0033"), "a sibling `Char`")
  val sibInt: List[String] = newList()
  sibInt.add("Int")
  assertTrue(summaryHasDiagCode(proveSourceInScope(src, false, packageScopeOf(sibInt)), "V0033"), "a sibling `Int`")
  assertTrue(summaryHasDiagCode(proveSourceInScope(src, false, unknownPackageScope()), "V0033"), "unknown siblings")
  val none: List[String] = newList()
  val alone = proveSourceInScope(src, false, packageScopeOf(none))
  assertTrue(not summaryHasErrorDiag(alone) and not summaryHasFailure(alone), "the primitive `Char`: proved")
  assertNotProved(
    "import Other\nfunc third(c: in Other.Char, e: in Other.Char): Bool\n  ensures: exists (d: Other.Char) d != c and d != e\n{\n  true\n}\n",
    "qualified-char"
  )
}

func scopeOf1(sibling: in String, ownPackage: in String): PackageScope {
  val sources: List[String] = newList()
  sources.add(sibling)
  scopeOfSources(sources, ownPackage)
}

test "a sibling file is read the way the package build reads it (#8214)" {
  val src = "@proof_required\npackage U\nfunc f(c: in Char): Bool\n  ensures: result\n{\n  c <= '\\u{FFFF}'\n}\n"
  // The build merges a file with no `package` line into the package.
  val headerless = scopeOf1("pub type Char = Int range 0 ..= 100000\n", "U")
  assertTrue(headerless.known and headerless.typeNames.contains("Char"), "a header-less sibling's types are read")
  assertTrue(summaryHasDiagCode(proveSourceInScope(src, false, headerless), "V0033"), "a header-less sibling `Char`")
  val opt = scopeOf1("pub union Result {\n  case A\n  case B\n}\n", "U")
  val res = "@proof_required\npackage U\nfunc g(n: in Int): Result[Int, String]\n  ensures: result.isOk\n{\n  Ok(n)\n}\n"
  val viaHeaderless = proveSourceInScope(res, false, opt)
  assertTrue(summaryHasErrorDiag(viaHeaderless) or summaryHasFailure(viaHeaderless), "a header-less sibling `Result`")
  // A file of another package that does not parse is in no build of this
  // one that succeeds.
  val other = scopeOf1("package Elsewhere\nrecord R {\n  val x: Int\n}\n", "U")
  assertTrue(other.known, "another package's unparseable file is skipped")
  val alone = proveSourceInScope(src, false, other)
  assertTrue(not summaryHasErrorDiag(alone) and not summaryHasFailure(alone), "the primitive `Char` beside it: proved")
  assertTrue(not scopeOf1("package U\nrecord R {\n  val x: Int\n}\n", "U").known, "this package's unparseable file")
  assertTrue(not scopeOf1("record R {\n  val x: Int\n}\n", "U").known, "an unparseable header-less file")
  assertTrue(
    not scopeOf1("package Elsewhere\nrecord R {\n  val x: Int\n}\n", "").known,
    "an unparseable file, own package unknown"
  )
  // A manifest entry's build merges every file whatever its `package` line
  // (`ownPackage` ""): an unparseable file naming another package is merged.
  val broken = "@runtime_checked(((\npackage Elsewhere\npub union Option[T] {\n  case Some(value: T)\n  case None\n  case Other\n}\n"
  val inEntry = scopeOf1(broken, "")
  assertTrue(not inEntry.known, "a manifest entry's unparseable file of another package")
  val opt = "@proof_required\npackage U\nfunc g(n: in Int): Option[Int]\n  ensures: result.isSome\n{\n  Some(n)\n}\n"
  val viaEntry = proveSourceInScope(opt, false, inEntry)
  assertTrue(summaryHasErrorDiag(viaEntry) or summaryHasFailure(viaEntry), "the Option model is not trusted beside it")
  assertTrue(scopeOf1(broken, "U").known, "the directory fallback skips it")
  assertEqual(headerPackageName("//! doc\n@proof_required\npackage A.B\nfunc f(): Unit {}\n"), "A.B", "header package")
  assertEqual(headerPackageName("pub type C = Int\npackage A\n"), "", "no header package")
}

test "an uninitialized variable is not assumed in its range (#8214)" {
  assertRefuted(
    "func f(): Bool\n  ensures: result\n{\n  var y: Int range 5 ..= 10\n  y >= 5\n}\n",
    "uninitialized-inline-range"
  )
  assertRefuted(
    "type R = Int range 5 ..= 10\nfunc f(): Bool\n  ensures: result\n{\n  var y: R\n  y >= 5\n}\n",
    "uninitialized-range-subtype"
  )
  assertRefuted(
    "func f(c: in Bool): Bool\n  ensures: result\n{\n  val ok = if c {\n    var y: Int range 5 ..= 10\n    y >= 5\n  } else {\n" +
      "    true\n  }\n  ok\n}\n",
    "uninitialized-in-a-branch-value"
  )
  assertDischarged(
    "func f(): Bool\n  ensures: result\n{\n  var y: Int range 5 ..= 10\n  y = 7\n  y >= 5\n}\n",
    "assigned-before-read"
  )
}

test "two function values are never compared (#8109)" {
  assertUntranslatable(
    oneTwoDecls() + "func f(): Bool\n  ensures: result\n{\n  val h = one\n  val k = one\n  h == k\n}\n",
    "same-function-equal"
  )
  assertUntranslatable(
    oneTwoDecls() + "func f(): Bool\n  ensures: result\n{\n  val h = one\n  val k = two\n  h != k\n}\n",
    "different-functions-unequal"
  )
}

test "a source type named like a built-in sort is never the built-in (#8109)" {
  assertUntranslatable(
    "record Tuple {\n  xs: List[Int]\n}\n@pure\nfunc size(t: in Tuple): Int {\n  val n = t.xs.count\n  n\n}\n" +
      "func f(t: in Tuple): Bool\n  ensures: result\n{\n  val a = size(t)\n  t.xs.add(1)\n  val b = size(t)\n  a == b\n}\n",
    "record-named-tuple-with-a-list"
  )
  assertRefuted(
    "ref record Tuple {\n  var n: Int\n}\n@pure\nfunc size(t: in Tuple): Int {\n  val k = t.n\n  k\n}\n" +
      "func f(t: in Tuple): Bool\n  ensures: result\n{\n  size(t) == size(t)\n}\n",
    "record-named-tuple"
  )
  assertUntranslatable(
    "record Unit {\n  xs: List[Int]\n}\nfunc f(u: in Unit): Bool\n  ensures: result\n{\n  true\n}\n",
    "record-named-unit"
  )
  assertDischarged(
    "@pure\nfunc fst(p: in (Int, Int)): Int\n{\n  val q = p\n  0\n}\n" +
      "func f(p: in (Int, Int)): Bool\n  ensures: result\n{\n  fst(p) == fst(p)\n}\n",
    "builtin-tuple-is-a-value"
  )
}

test "values that may hold a function are never compared (#8109)" {
  val one = "@pure\nfunc one(x: in Int): Int = 1\n"
  assertUntranslatable(
    "func f(): Bool\n  ensures: result\n{\n  val h = monotonicNanos\n  val k = monotonicNanos\n  h == k\n}\n",
    "imported-function-value"
  )
  assertUntranslatable(
    one + "func g(): Bool\n  ensures: result\n{\n  val a: Option[(Int) -> Int] = Some(one)\n" +
      "  val b: Option[(Int) -> Int] = Some(one)\n  a == b\n}\n",
    "function-in-option"
  )
  assertUntranslatable(
    one + "func g(): Bool\n  ensures: result\n{\n  Some(one) == Some(one)\n}\n",
    "function-in-pending-option"
  )
  assertUntranslatable(
    one + "record Handler {\n  run: (Int) -> Int\n}\nfunc g(): Bool\n  ensures: result\n{\n" +
      "  Handler(run = one) == Handler(run = one)\n}\n",
    "function-in-record"
  )
  assertUntranslatable(
    "alias F = (Int) -> Int\nrecord Box {\n  f: F\n}\nfunc g(a: in Box, b: in Box): Bool\n  ensures: result\n{\n  a == b\n}\n",
    "function-through-alias"
  )
  assertUntranslatable(
    "type G = (Int) -> Int\nrecord Box {\n  g: G\n}\nfunc g(a: in Box, b: in Box): Bool\n  ensures: result\n{\n  a == b\n}\n",
    "function-through-distinct-type"
  )
  assertNotProved(
    one + "func g2(): Bool\n  ensures: result\n{\n  val a = (1, one)\n  val b = (1, one)\n  a == b\n}\n",
    "function-in-tuple"
  )
  assertDischarged(
    "record Pt {\n  x: Int\n}\nfunc g(a: in Pt): Bool\n  ensures: result\n{\n  Some(a) == Some(a)\n}\n",
    "value-in-option"
  )
}

test "an equality that compares by identity or over a type parameter fails closed (#8109)" {
  val cell = "ref record Cell {\n  var v: Int\n}\n"
  assertUntranslatable(
    cell + "func f(): Bool\n  ensures: result\n{\n  val a = Cell(v = 1)\n  val b = Cell(v = 1)\n  a == b\n}\n",
    "mutable-record"
  )
  assertUntranslatable(
    cell + "union U {\n  case A(c: Cell)\n  case B\n}\n" +
      "func f(): Bool\n  ensures: result\n{\n  val a = U.A(c = Cell(v = 1))\n  val b = U.A(c = Cell(v = 1))\n  a == b\n}\n",
    "mutable-record-in-union"
  )
  assertUntranslatable(
    "pub protected type Counter {\n  var n: Int\n  pub entry next(): Int {\n    n = n + 1\n    n\n  }\n}\n" +
      "func f(a: in Counter, b: in Counter): Bool\n  ensures: result\n{\n  a == b\n}\n",
    "protected-object"
  )
  assertUntranslatable(
    "@pure\nfunc one(x: in Int): Int = 1\nfunc same[T](a: in T, b: in T): Bool\n  requires: a == b\n  ensures: result\n{\n  a == b\n}\n" +
      "func f(): Bool\n  ensures: result\n{\n  same(one, one)\n}\n",
    "type-parameter"
  )
  assertDischarged(
    "func ident[T](x: in T): T\n  ensures: result == x\n{\n  x\n}\n" +
      "func same[T](a: in T, b: in T): Bool\n  requires: a == b\n  ensures: result\n{\n  a == b\n}\n" +
      "func f(): Bool\n  ensures: result\n{\n  same(1, 1)\n}\n",
    "type-parameter-opaque-equivalence"
  )
  // A generic record is not modelled: its construction is a call the
  // verifier does not resolve, a value of its own.
  assertNotProved(
    "@pure\nfunc one(x: in Int): Int = 1\nrecord Box[T] {\n  v: T\n}\n" +
      "func f(): Bool\n  ensures: result\n{\n  val a = Box(v = one)\n  val b = Box(v = one)\n  a == b\n}\n",
    "generic-record"
  )
  assertUntranslatable(
    "interface Shape {\n  func area(): Int\n}\nfunc f(a: in Shape, b: in Shape): Bool\n  ensures: result\n{\n  a == b\n}\n",
    "interface-value"
  )
  assertDischarged(
    "@derive(Equals)\nref record Cell {\n  var v: Int\n}\n" +
      "func f(): Bool\n  ensures: result\n{\n  val a = Cell(v = 1)\n  val b = Cell(v = 1)\n  a == b\n}\n",
    "mutable-record-deriving-equals"
  )
  assertDischarged(
    "record P {\n  x: Int\n  s: String\n}\nunion U {\n  case A(p: P)\n  case B\n}\n" +
      "func f(): Bool\n  ensures: result\n{\n  P(x = 1, s = \"a\") == P(x = 1, s = \"a\") and U.A(p = P(x = 1, s = \"a\")) == U.A(p = P(x = 1, s = \"a\"))\n}\n",
    "value-record-and-union"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// A proof sees the items the build compiles (#8325).
// ─────────────────────────────────────────────────────────────────────────────
func cfgTwins(): String {
  "@proof_required\npackage Twins\n" +
    "@cfg(feature = \"a\")\npub func which(): Int\n  ensures: result == 1\n{\n  1\n}\n" +
    "@cfg(not(feature = \"a\"))\npub func which(): Int\n  ensures: result == 2\n{\n  2\n}\n" +
    "pub func caller(): Int\n  ensures: result == 1\n{\n  which()\n}\n"
}

func proveFor(src: in String, target: in String, active: in List[String], declared: in List[String]): ProofSummary {
  val noSiblings: List[String] = newList()
  proveSourceForBuild(
    src,
    false,
    packageScopeOf(noSiblings),
    ProveBuildConfig(targetName = target, activeFeatures = active, declaredFeatures = declared)
  )
}

test "two @cfg-gated declarations of one name are proved as the build erases them (#8325)" {
  val none: List[String] = newList()
  val a: List[String] = newList()
  a.add("a")
  val withA = proveFor(cfgTwins(), "dotnet", a, a)
  assertEqualInt(summaryTotalCount(withA), 2, "feature a: the live twin and the caller only")
  assertTrue(not summaryHasErrorDiag(withA), "feature a: no error diagnostics")
  assertTrue(not summaryHasFailure(withA), "feature a: the caller sees which() == 1")
  val without = proveFor(cfgTwins(), "dotnet", none, a)
  assertEqualInt(summaryTotalCount(without), 2, "default: the other twin and the caller only")
  assertTrue(summaryHasCounterexample(without), "default: the caller sees which() == 2")
  // The default build of a file no manifest builds: no features.
  val dflt = proveSourceInScope(cfgTwins(), false, packageScopeOf(none))
  assertTrue(summaryHasCounterexample(dflt), "no build given: the default build's twin")
}

test "a @cfg(target) twin is proved for the target the build compiles (#8325)" {
  val src = "@proof_required\npackage Targets\n" +
    "@cfg(target = \"jvm\")\nfunc w(): Int\n  ensures: result == 1\n{\n  1\n}\n" +
    "@cfg(not(target = \"jvm\"))\nfunc w(): Int\n  ensures: result == 2\n{\n  2\n}\n" +
    "func c(): Int\n  ensures: result == 2\n{\n  w()\n}\n"
  val none: List[String] = newList()
  assertTrue(not summaryHasFailure(proveFor(src, "dotnet", none, none)), "dotnet: w() == 2")
  assertTrue(summaryHasCounterexample(proveFor(src, "jvm", none, none)), "jvm: w() == 1")
}

test "a malformed @cfg predicate stops the proof (#8325)" {
  val none: List[String] = newList()
  val s = proveFor("@proof_required\npackage Bad\n@cfg(colour = \"red\")\nfunc f(): Int = 1\n", "dotnet", none, none)
  assertTrue(summaryHasDiagCode(s, "F0012"), "F0012 reported")
  assertEqualInt(summaryTotalCount(s), 0, "nothing proved")
}

// ─────────────────────────────────────────────────────────────────────────────
// A match arm the verifier does not model fails what depends on it (#8230).
// ─────────────────────────────────────────────────────────────────────────────
func summaryHasErrorCode(s: in ProofSummary, code: in String): Bool {
  var i = 0
  while i < s.diagnostics.count {
    if s.diagnostics[i].code == code and s.diagnostics[i].severity == DiagError {
      return true
    }
    i = i + 1
  }
  false
}

func assertUnmodelledMatch(body: in String, label: in String): Unit {
  val s = provePkg(body)
  assertTrue(summaryHasErrorCode(s, "V0027"), label + ": V0027 error at the goal")
  assertTrue(summaryHasFailure(s), label + ": the goal is not discharged")
}

test "a bare enum or union case is a case, never a binding (#8230)" {
  // Read as a binding, `R` would match every value and the goal would be proved.
  assertRefuted(
    "enum Color {\n  case R\n  case G\n}\n" +
      "func f(c: in Color): Bool\n  ensures: result\n{\n  match c {\n    case R -> true\n    case G -> false\n  }\n}\n",
    "bare-enum-case"
  )
  assertRefuted(
    "union Opt {\n  case Has(v: Int)\n  case Nothing\n  case Other\n}\n" +
      "func f(o: in Opt): Bool\n  ensures: result\n{\n  match o {\n    case Has(_) -> true\n    case Nothing -> true\n    case Other -> false\n  }\n}\n",
    "union-constructor-and-bare-cases"
  )
  // A union whose cases are not modelled keeps the match unknown.
  assertUnmodelledMatch(
    "union Opt {\n  case Has(v: Float)\n  case Nothing\n  case Other\n}\n" +
      "func f(o: in Opt): Bool\n  ensures: result\n{\n  match o {\n    case Has(_) -> true\n    case Nothing -> true\n    case Other -> false\n  }\n}\n",
    "unmodelled-constructor-and-bare-cases"
  )
  // `None` over the standard `Option` is its case test, not a binding (#8168).
  assertRefuted(
    "func f(o: in Option[Int]): Bool\n  ensures: result\n{\n  match o {\n    case None -> false\n    case _ -> true\n  }\n}\n",
    "bare-none"
  )
  assertDischarged(
    "func f(o: in Option[Int]): Bool\n  ensures: result == o.isSome\n{\n  match o {\n    case None -> false\n    case _ -> true\n  }\n}\n",
    "bare-none-is-not-some"
  )
}

test "a bare name matched against a type another file declares fails closed (#8230)" {
  // `Opt` and its cases are declared in a sibling file: `Nothing` may be one.
  val noSiblingDecls: List[String] = newList()
  noSiblingDecls.add("Opt")
  val s = proveSourceInScope(
    "@proof_required\npackage U\nfunc f(o: in Opt): Bool\n  ensures: result\n{\n  match o {\n    case Nothing -> true\n    case _ -> false\n  }\n}\n",
    false,
    packageScopeOf(noSiblingDecls)
  )
  assertTrue(summaryHasErrorCode(s, "V0027"), "sibling-union: V0027 error at the goal")
  assertTrue(summaryHasFailure(s), "sibling-union: not discharged")
}

test "a match whose value no obligation needs is not an error (#8230)" {
  val color = "union Color {\n  case R(w: Float)\n  case G(w: Float)\n}\n"
  val s = provePkg(
    color + "func label(c: in Color): Int {\n  match c {\n    case R(_) -> 1\n    case G(_) -> 2\n  }\n}\n"
  )
  assertTrue(summaryHasDiagCode(s, "V0027"), "unused-match: V0027 warning at the arm")
  assertTrue(not summaryHasErrorDiag(s), "unused-match: no error")
  assertTrue(not summaryHasFailure(s), "unused-match: every goal discharged")
  assertUnmodelledMatch(
    color +
      "func label(c: in Color): Int {\n  val v = match c {\n    case R(_) -> 1\n    case G(_) -> 0\n  }\n  assert(v > 0)\n  v\n}\n",
    "value-in-an-assertion"
  )
  // The same over an enum is modelled, so the assertion is refuted.
  assertRefuted(
    "enum Color {\n  case R\n  case G\n}\n" +
      "func label(c: in Color): Int {\n  val v = match c {\n    case Color.R -> 1\n    case Color.G -> 0\n  }\n  assert(v > 0)\n  v\n}\n",
    "modelled-value-in-an-assertion"
  )
}

// The standard library's prelude as the verifier reads it, and a scope that
// reads it: every case in scope of a file importing nothing is then known.
func coreScope(): ImportScope {
  val core: List[String] = newList()
  core.add(
    "package Std.Core\npub union Option[T] {\n  case Some(value: T)\n  case None\n}\n" +
      "pub union Result[T, E] {\n  case Ok(value: T)\n  case Err(error: E)\n}\n"
  )
  importScopeWithPackage(emptyImportScope(), "Std.Core", core)
}

func proveWithCore(body: in String): ProofSummary {
  val noSiblings: List[String] = newList()
  proveSourceInScope(
    "@proof_required\npackage U\n" + body,
    false,
    withImportScope(packageScopeOf(noSiblings), coreScope())
  )
}

test "a bare name binds where no case of that name can be meant (#8230)" {
  assertDischarged(
    "func f(n: in Int): Int\n  ensures: result == n\n{\n  match n {\n    case k -> k\n  }\n}\n",
    "primitive-binding"
  )
  val rec = "record P {\n  x: Int\n}\nfunc f(p: in P): Int\n  ensures: result == p.x\n{\n  match p {\n    case q -> q.x\n  }\n}\n"
  val recS = proveWithCore(rec)
  assertTrue(not summaryHasErrorDiag(recS) and not summaryHasFailure(recS), "record-binding: every case in scope known")
  // Without the prelude read, `q` may be one of its cases.
  assertUnmodelledMatch(rec, "record-binding-scope-unknown")
  val en = "enum Color {\n  case R\n  case G\n}\nfunc f(c: in Color): Bool\n  ensures: result\n{\n  match c {\n    case other -> true\n  }\n}\n"
  val enS = proveWithCore(en)
  assertTrue(not summaryHasErrorDiag(enS) and not summaryHasFailure(enS), "enum-binding-not-a-case")
  // A case of an imported union is a case, never a binding, against a record.
  val lib: List[String] = newList()
  lib.add("package Lib\npub union Mode {\n  case q\n  case Other\n}\n")
  val noSiblings: List[String] = newList()
  val libS = proveSourceInScope(
    "@proof_required\npackage U\nimport Lib\n" + rec,
    false,
    withImportScope(packageScopeOf(noSiblings), importScopeWithPackage(coreScope(), "Lib", lib))
  )
  assertTrue(summaryHasErrorCode(libS, "V0027"), "imported-case-against-a-record: V0027 at the goal")
}

test "bare Some, None, Ok and Err are the prelude's cases (#8230)" {
  assertUnmodelledMatch(
    "func f(o: in Option[Int]): Bool\n  ensures: result\n{\n  match o {\n    case Some -> true\n    case None -> false\n  }\n}\n",
    "bare-some"
  )
  assertUnmodelledMatch(
    "func g(r: in Result[Int, String]): Bool\n  ensures: result\n{\n  match r {\n    case Ok -> true\n    case Err -> false\n  }\n}\n",
    "bare-ok-err"
  )
  assertUnmodelledMatch(
    "func g(r: in Result[Int, String]): Bool\n  ensures: result\n{\n  match r {\n    case Err -> true\n    case _ -> false\n  }\n}\n",
    "bare-err-first"
  )
  assertUnmodelledMatch(
    "func h(o: in Option[Int]): Int\n  ensures: result == 1\n{\n  match o {\n    case Some -> 1\n    case _ -> 2\n  }\n}\n",
    "bare-some-first"
  )
  // Any other bare name against an `Option` binds it.
  assertDischarged(
    "func h(o: in Option[Int]): Bool\n  ensures: result\n{\n  match o {\n    case v -> true\n  }\n}\n",
    "option-binding"
  )
}

test "a binding with a subpattern matches only where the subpattern does (#8142)" {
  assertRefuted(
    "func f(n: in Int): Int\n  ensures: result == 1\n{\n  match n {\n    case k @ 5 -> 1\n    case _ -> 0\n  }\n}\n",
    "at-pattern-refuted"
  )
  assertDischarged(
    "func f(n: in Int): Int\n  requires: n == 5\n  ensures: result == 5\n{\n  match n {\n    case k @ 5 -> k\n    case _ -> 0\n  }\n}\n",
    "at-pattern-discharged"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Methods are verified (#8231).
// ─────────────────────────────────────────────────────────────────────────────
test "a record method's body is verified, with its fields read on self (#8231)" {
  val pt = "record Pt {\n  x: Int\n"
  assertRefuted(
    pt + "  func getX(self: in Pt): Int\n    ensures: result > 5\n  {\n    self.x\n  }\n}\n",
    "false-ensures"
  )
  assertDischarged(
    pt + "  func getX(self: in Pt): Int\n    ensures: result == self.x\n  {\n    self.x\n  }\n}\n",
    "self-field"
  )
  assertDischarged(
    pt + "  func getX(self: in Pt): Int\n    ensures: result == self.x\n  {\n    x\n  }\n}\n",
    "bare-field-is-self-field"
  )
  assertDischarged(
    pt + "  func getX(self: in Pt): Int\n    ensures: result == x\n  {\n    self.x\n  }\n}\n",
    "bare-field-in-ensures"
  )
  assertRefuted(
    pt + "  func getX(self: in Pt): Int\n    ensures: result == self.x\n  {\n    val x = 3\n    x\n  }\n}\n",
    "local-shadows-field"
  )
  assertRefuted(pt + "  func check(self: in Pt): Int {\n    assert(x > 0)\n    1\n  }\n}\n", "method-assertion")
  assertDischarged(
    pt + "  func check(self: in Pt): Int\n    requires: x > 0\n  {\n    assert(self.x > 0)\n    1\n  }\n}\n",
    "method-requires"
  )
}

test "an impl method's body is verified, with the impl's type parameters in scope (#8231)" {
  val pig = "interface Pig {\n  func pig(self: in Self, k: in Int): Int\n}\nrecord Box[Bit] {\n  v: Bit\n}\n"
  assertRefuted(
    pig +
      "impl[Bit] Pig for Box[Bit] {\n  func pig(self: in Box[Bit], k: in Int): Int\n    ensures: result > 100\n  {\n    assert(k > 1000)\n    k\n  }\n}\n",
    "generic-impl-assertion"
  )
  assertDischarged(
    pig +
      "impl[Bit] Pig for Box[Bit] {\n  func pig(self: in Box[Bit], k: in Int): Int\n    requires: k > 1000\n    ensures: result > 100\n  {\n    assert(k > 1000)\n    k\n  }\n}\n",
    "generic-impl-holds"
  )
  // A generic record's field is read at the instance the receiver is
  // (#8340): `self.n` is an `Int` nothing bounds.
  assertRefuted(
    "interface Pig {\n  func pig(self: in Self): Int\n}\nrecord Box[Bit] {\n  v: Bit\n  n: Int\n}\n" +
      "impl[Bit] Pig for Box[Bit] {\n  func pig(self: in Box[Bit]): Int\n    ensures: result > 100\n  {\n    self.n\n  }\n}\n",
    "generic-impl-field"
  )
  val rec = "interface Pig {\n  func pig(self: in Self): Int\n}\nrecord Pen {\n  n: Int\n}\n"
  assertRefuted(
    rec +
      "impl Pig for Pen {\n  func pig(self: in Pen): Int\n    ensures: result > 100\n  {\n    assert(self.n > 1000)\n    self.n\n  }\n}\n",
    "impl-field-assertion"
  )
}

test "an impl method is checked against its interface's clauses (#8231)" {
  val sized = "interface Sized {\n  func size(self: in Self): Int\n    ensures: result >= 0\n}\nrecord R {\n  n: Int\n}\n"
  assertRefuted(
    sized + "impl Sized for R {\n  func size(self: in R): Int {\n    self.n\n  }\n}\n",
    "inherited-ensures-refuted"
  )
  assertDischarged(
    sized +
      "impl Sized for R {\n  func size(self: in Self): Int {\n    if n < 0 {\n      0\n    } else {\n      n\n    }\n  }\n}\n",
    "inherited-ensures-holds"
  )
  // The interface's parameter names stand for the implementation's at the
  // same positions, swapped ones included.
  val scale = "interface Scale {\n  func scale(self: in Self, k: in Int, j: in Int): Int\n    requires: k > 0\n    ensures: result == k\n}\n" +
    "record R {\n  n: Int\n}\n"
  assertDischarged(
    scale + "impl Scale for R {\n  func scale(self: in R, j: in Int, k: in Int): Int {\n    j\n  }\n}\n",
    "renamed-parameters"
  )
  assertRefuted(
    scale + "impl Scale for R {\n  func scale(self: in R, j: in Int, k: in Int): Int {\n    k\n  }\n}\n",
    "renamed-wrong"
  )
}

test "an impl of an interface another file of the package declares inherits its clauses (#8231)" {
  val sibling = "package U\npub interface Sized {\n  func size(self: in Self): Int\n    ensures: result >= 0\n}\n"
  val siblings: List[String] = newList()
  siblings.add(sibling)
  val s = proveSourceInScope(
    "@proof_required\npackage U\nrecord R {\n  n: Int\n}\nimpl Sized for R {\n  func size(self: in R): Int {\n    self.n\n  }\n}\n",
    false,
    scopeOfSources(siblings, "")
  )
  assertTrue(summaryHasCounterexample(s), "sibling-interface: the inherited ensures is refuted")
}

test "an impl of an interface the verifier cannot see fails closed (#8231)" {
  assertUntranslatable(
    "record R {\n  n: Int\n}\nimpl Printable for R {\n  func show(self: in R): Int {\n    1\n  }\n}\n",
    "unseen-interface"
  )
}

test "an interface's default method is verified (#8231)" {
  assertRefuted(
    "interface One {\n  func one(self: in Self): Int\n    ensures: result > 1\n  {\n    1\n  }\n}\n",
    "default-method"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Review follow-ups (#8230, #8231, #8325).
// ─────────────────────────────────────────────────────────────────────────────
test "an interface of another package in the same directory is not inherited (#8231)" {
  val other = "package Other\ninterface ByteReader {\n  func read(self: in Self, n: in Int): Int\n    requires: n > 1000\n}\n"
  val siblings: List[String] = newList()
  siblings.add(other)
  val s = proveSourceInScope(
    "@proof_required\npackage Proved\nrecord F {\n  n: Int\n}\nimpl ByteReader for F {\n  func read(self: in F, n: in Int): Int\n    ensures: n > 500\n  {\n    1\n  }\n}\n",
    false,
    scopeOfSources(siblings, "Proved")
  )
  assertTrue(summaryHasDiagCode(s, "V0033"), "other-package-interface: unresolved, V0033")
  assertTrue(summaryHasCounterexample(s), "other-package-interface: its requires is not assumed")
}

test "an impl method its interface does not declare, or of another arity, fails closed (#8231)" {
  val iface = "interface I {\n  func a(self: in Self, k: in Int): Int\n    ensures: result > 0\n}\nrecord R {\n  n: Int\n}\n"
  assertUntranslatable(
    iface + "impl I for R {\n  func b(self: in R, k: in Int): Int {\n    1\n  }\n}\n",
    "no-such-method"
  )
  assertUntranslatable(iface + "impl I for R {\n  func a(self: in R): Int {\n    1\n  }\n}\n", "other-arity")
}

test "a bare call in an inherited clause is the interface's method, not a free function (#8231)" {
  assertRefuted(
    "@pure\nfunc limit(): Int {\n  0\n}\n" +
      "interface L {\n  func limit(self: in Self): Int\n  func get(self: in Self): Int\n    ensures: result >= limit()\n}\n" +
      "record R {\n  n: Int\n}\n" +
      "impl L for R {\n  func limit(self: in R): Int {\n    100\n  }\n  func get(self: in R): Int {\n    5\n  }\n}\n",
    "inherited-bare-call"
  )
}

test "a record method declared with self: in Self reads the record's fields (#8231)" {
  val p = "record P {\n  x: Int\n  func getX(self: in Self): Int\n    ensures: result == x\n  {\n"
  assertRefuted(p + "    x + 1\n  }\n}\n", "self-type-refuted")
  assertDischarged(p + "    x\n  }\n}\n", "self-type-holds")
}

test "a sibling method called on self has its declared result type (#8231)" {
  assertRefuted(
    "interface Dflt {\n  func n(self: in Self): Int\n  func twice(self: in Self): Int\n    ensures: result > 0\n  {\n    n() + n()\n  }\n}\n",
    "default-method-sibling-calls"
  )
  assertDischarged(
    "interface Dflt {\n  func n(self: in Self): Int\n  func same(self: in Self): Bool\n    ensures: result\n  {\n    n() == n()\n  }\n}\n",
    "default-method-sibling-congruence"
  )
}

test "an impl inherits the clauses of an interface another package declares (#8231)" {
  val lib: List[String] = newList()
  lib.add(
    "package Lib\npub interface Sized {\n  func size(self: in Self): Int\n    ensures: result >= 0\n}\npub interface Plain {\n  func size(self: in Self): Int\n}\n"
  )
  val noSiblings: List[String] = newList()
  val libScope = withImportScope(packageScopeOf(noSiblings), importScopeWithPackage(coreScope(), "Lib", lib))
  val rec = "@proof_required\npackage U\nimport Lib\nrecord R {\n  n: Int\n}\n"
  val sized = proveSourceInScope(
    rec + "impl Sized for R {\n  func size(self: in R): Int {\n    self.n\n  }\n}\n",
    false,
    libScope
  )
  assertTrue(summaryHasCounterexample(sized), "imported-interface: its ensures is checked")
  assertTrue(not summaryHasDiagCode(sized, "V0033"), "imported-interface: resolved")
  val plain = proveSourceInScope(
    rec + "impl Plain for R {\n  func size(self: in R): Int {\n    self.n\n  }\n}\n",
    false,
    libScope
  )
  assertTrue(not summaryHasErrorDiag(plain) and not summaryHasFailure(plain), "imported-interface-without-clauses")
  val qualified = proveSourceInScope(
    "@proof_required\npackage U\nimport Lib as L\nrecord R {\n  n: Int\n}\nimpl L.Sized for R {\n  func size(self: in R): Int {\n    self.n\n  }\n}\n",
    false,
    libScope
  )
  assertTrue(summaryHasCounterexample(qualified), "aliased-interface: its ensures is checked")
  // A package the verifier did not read.
  assertUntranslatable(
    "import Elsewhere\nrecord R {\n  n: Int\n}\nimpl Sized for R {\n  func size(self: in R): Int {\n    1\n  }\n}\n",
    "unread-package"
  )
}

test "a goal that needs the body of a @pure callee with an unmodelled match is V0027 (#8230)" {
  val shape = "union Shape {\n  case Circle(r: Float)\n  case Square(s: Float)\n}\n@pure\nfunc pick(s: in Shape): Int {\n  match s {\n    case Circle(_) -> 1\n    case Square(_) -> 2\n  }\n}\n"
  val s = provePkg(shape + "func a(s: in Shape): Int\n  ensures: result == 1\n{\n  pick(s)\n}\n")
  assertTrue(summaryHasErrorCode(s, "V0027"), "pure-callee: V0027")
  assertTrue(not summaryHasCounterexample(s), "pure-callee: no counterexample")
  // A goal its contract settles is still proved.
  assertDischarged(
    shape + "func a(s: in Shape): Bool\n  ensures: result\n{\n  pick(s) == pick(s)\n}\n",
    "pure-callee-congruence"
  )
}

test "what a file takes as given survives the multi-build merge, once per call (D1536)" {
  val a: List[String] = newList()
  a.add("a")
  val none: List[String] = newList()
  val builds: List[ProveBuildConfig] = newList()
  builds.add(ProveBuildConfig(targetName = "dotnet", activeFeatures = a, declaredFeatures = a))
  builds.add(ProveBuildConfig(targetName = "dotnet", activeFeatures = none, declaredFeatures = a))
  val src = cfgTwins() +
    "@axiom\nfunc hostAbs(n: in Int): Int\n  ensures: result >= 0\n\nfunc useAbs(n: in Int): Int\n  ensures: result >= 0\n{\n  hostAbs(n)\n}\n"
  val noSiblings: List[String] = newList()
  val s = proveSourceForBuilds(src, false, packageScopeOf(noSiblings), builds)
  assertEqualInt(s.axiomCalls.count, 1, "one axiom call across two builds")
  assertEqual(s.axiomCalls[0].callee, "hostAbs", "the callee")
  assertEqual(s.axiomCalls[0].caller, "useAbs", "the caller")
}

test "a file two builds compile differently has each build's goals, labelled (#8325)" {
  val a: List[String] = newList()
  a.add("a")
  val none: List[String] = newList()
  val builds: List[ProveBuildConfig] = newList()
  builds.add(ProveBuildConfig(targetName = "dotnet", activeFeatures = a, declaredFeatures = a))
  builds.add(ProveBuildConfig(targetName = "dotnet", activeFeatures = none, declaredFeatures = a))
  val noSiblings: List[String] = newList()
  val s = proveSourceForBuilds(cfgTwins(), false, packageScopeOf(noSiblings), builds)
  assertEqualInt(summaryTotalCount(s), 4, "two builds, two goals each")
  var labelled = 0
  for r in s.results {
    if r.goal.label.startsWith("[target=dotnet features=a] ") or r.goal.label.startsWith("[target=dotnet] ") {
      labelled = labelled + 1
    }
  }
  assertEqualInt(labelled, 4, "each goal names its build")
  val oneBuild: List[ProveBuildConfig] = newList()
  oneBuild.add(ProveBuildConfig(targetName = "dotnet", activeFeatures = a, declaredFeatures = a))
  val inactive = inactiveItemsForBuilds(cfgTwins(), oneBuild)
  assertEqualInt(inactive.unproved.count, 0, "the twin's name is proved")
  assertEqualInt(inactive.variants.count, 1, "one inactive variant")
  assertEqual(inactive.variants[0], "which", "the inactive variant")
  val both = inactiveItemsForBuilds(cfgTwins(), builds)
  assertEqualInt(both.unproved.count + both.variants.count, 0, "both twins proved under some build")
  val jvmOnly = inactiveItemsForBuilds(
    "@proof_required\npackage J\n@cfg(target = \"jvm\")\nfunc onJvm(): Int = 1\nfunc always(): Int = 2\n",
    oneBuild
  )
  assertEqualInt(jvmOnly.unproved.count, 1, "an item no build compiles")
  assertEqual(jvmOnly.unproved[0], "onJvm", "the unproved item")
}

// ─────────────────────────────────────────────────────────────────────────────
// Generic records are parametric datatypes (#8340).
// ─────────────────────────────────────────────────────────────────────────────
func genericBox(): String {
  "record Box[T] {\n  n: Int\n  v: T\n  func size(self: in Box[T]): Int\n    ensures: result == self.n\n  {\n    self.n\n  }\n}\n"
}

test "a field of a generic record is read like a field of any record (#8340)" {
  assertDischarged(
    genericBox() + "func size[T](b: in Box[T]): Int\n  ensures: result == b.n\n{\n  b.n\n}\n",
    "generic-function-field"
  )
  assertRefuted(
    genericBox() + "func size[T](b: in Box[T]): Int\n  ensures: result == b.n + 1\n{\n  b.n\n}\n",
    "generic-function-field-refuted"
  )
  // A field of the type parameter's sort, compared with `==`.
  assertDischarged(
    genericBox() + "func get[T](b: in Box[T]): T\n  ensures: result == b.v\n{\n  b.v\n}\n",
    "type-parameter-field"
  )
  // A field read at a closed instance has the instance's sort.
  assertDischarged(
    genericBox() + "func useInt(b: in Box[Int]): Int\n  requires: b.v >= 0\n  ensures: result >= 0\n{\n  b.v\n}\n",
    "instance-field"
  )
  assertRefuted(
    genericBox() + "func useInt(b: in Box[Int]): Int\n  ensures: result >= 0\n{\n  b.v\n}\n",
    "instance-field-refuted"
  )
}

test "a method of a generic record reads its fields on self (#8340)" {
  val s = provePkg(
    "record Box[T] {\n  n: Int\n  v: T\n  func size(self: in Box[T]): Int\n    ensures: result == self.n\n  {\n    self.n\n  }\n" +
      "  func bad(self: in Box[T]): Int\n    ensures: result > 100\n  {\n    n\n  }\n}\n"
  )
  assertTrue(not summaryHasDiagCode(s, "V0033"), "methods: translatable")
  assertTrue(summaryHasCounterexample(s), "methods: the false ensures is refuted")
  var sizeHolds = false
  for r in s.results {
    match r.outcome {
      case Discharged -> if r.goal.label.contains("size") { sizeHolds = true }
      case _ -> ()
    }
  }
  assertTrue(sizeHolds, "methods: size's ensures is proved")
}

test "a method of a generic record returning its type parameter is called at the receiver's instance (#8356)" {
  val box = "record Box[T] {\n  v: T\n  @pure\n  func getV(self: in Box[T]): T { self.v }\n}\n"
  // The call has the sort of the instance (`Int`), so arithmetic on it is
  // well-sorted; equal calls are equal.
  assertDischarged(
    box + "func fromBox(b: in Box[Int]): Int\n  requires: b.getV() >= 0\n  ensures: result >= 0\n{\n  b.getV()\n}\n",
    "generic-method-instance"
  )
  assertRefuted(
    box + "func fromBox(b: in Box[Int]): Int\n  ensures: result == b.getV() + 1\n{\n  b.getV()\n}\n",
    "generic-method-instance-refuted"
  )
  // At a type parameter the call is a value of that parameter's sort, well
  // sorted; a value of an unknown type is not assumed to behave the same
  // at two calls, so the call is not unfolded (see `isValueSort`).
  assertRefuted(
    box + "func fromGeneric[U](b: in Box[U]): U\n  ensures: result == b.v\n{\n  b.getV()\n}\n",
    "generic-method-type-parameter"
  )
  // Two instances of one record: each call has its own instance's sort.
  assertDischarged(
    box +
      "func both(a: in Box[Int], b: in Box[Bool]): Int\n  requires: b.getV()\n  ensures: result == a.getV() + 1\n{\n  a.getV() + 1\n}\n",
    "generic-method-two-instances"
  )
  // A method with type parameters of its own is applied at the type
  // arguments its arguments fix (#8631).
  assertDischarged(
    "record Cell {\n  n: Int\n  @pure\n  func pick[U](self: in Cell, x: in U): U { x }\n}\nfunc fromCell(c: in Cell): Int\n  ensures: result == c.pick(1) + 1 - 1 + 1\n{\n  c.pick(1) + 1\n}\n",
    "method-with-own-generics"
  )
  // A record that is not generic gets its method's declared sort too.
  assertRefuted(
    "record Cell {\n  n: Int\n  @pure\n  func get(self: in Cell): Int { self.n }\n}\nfunc fromCell(c: in Cell): Int\n  ensures: result == c.get() + 1\n{\n  c.get()\n}\n",
    "plain-method-sort"
  )
}

test "a generic callee is applied at the type arguments its arguments fix (#8631)" {
  val ident = "@pure\nfunc ident[T](x: in T): T { x }\n"
  assertDischarged(ident + "func useId(n: in Int): Int\n  ensures: result == n\n{\n  ident(n)\n}\n", "plain")
  assertRefuted(ident + "func useId(n: in Int): Int\n  ensures: result == n + 1\n{\n  ident(n)\n}\n", "plain-refuted")
  assertDischarged(ident + "func useId(n: in Int): Int\n  ensures: result == n\n{\n  ident(ident(n))\n}\n", "nested")
  assertDischarged(
    ident + "func two(n: in Int, s: in String): Int\n  ensures: result == n and ident(s) == s\n{\n  ident(n)\n}\n",
    "two-instances"
  )
  assertDischarged(
    ident + "func viaGeneric[U](x: in U): Int\n  ensures: result == 3\n{\n  ident(3)\n}\n",
    "through-a-generic-caller"
  )
  // Applied to a value of the caller's own type parameter, the call is at
  // that sort, but a value the verifier cannot compare is not unfolded.
  assertRefuted(
    ident + "func viaGeneric[U](x: in U): U\n  ensures: result == x\n{\n  ident(x)\n}\n",
    "at-a-type-parameter"
  )
  // A contract on a generic callee is checked at the instance.
  val pos = "func firstOf[T](x: in T, y: in T): T\n  requires: true\n  ensures: result == x\n{\n  x\n}\n"
  assertDischarged(
    pos + "func f(a: in Int, b: in Int): Int\n  ensures: result == a\n{\n  firstOf(a, b)\n}\n",
    "contract-instance"
  )
  // A type parameter no argument fixes fails closed.
  assertUntranslatable(
    "func mk[T](): Int\n  ensures: result == 1\n{\n  1\n}\nfunc f(): Int\n  ensures: result == 1\n{\n  mk()\n}\n",
    "open-type-parameter"
  )
}

test "a method declared in a record body is applied by its contract (#8356)" {
  val box = "record Box[T] {\n  v: T\n  func getV(self: in Box[T]): T\n    ensures: result == self.v\n  { self.v }\n}\n"
  assertDischarged(
    box + "func readIt(b: in Box[Int]): Int\n  ensures: result == b.v\n{\n  b.getV()\n}\n",
    "generic-method-ensures"
  )
  assertRefuted(
    box + "func readIt(b: in Box[Int]): Int\n  ensures: result == b.v + 1\n{\n  b.getV()\n}\n",
    "generic-method-refuted"
  )
  assertDischarged(
    "record Box[T] {\n  v: T\n  @pure\n  func getV(self: in Box[T]): T { self.v }\n}\n" +
      "func readIt(b: in Box[Int]): Int\n  ensures: result == b.v\n{\n  b.getV()\n}\n",
    "generic-method-pure-body"
  )
  // The method's `requires:` is the caller's obligation.
  val guarded = "record Cell {\n  n: Int\n  func pos(self: in Cell): Int\n    requires: self.n > 0\n    ensures: result == self.n\n  { self.n }\n}\n"
  assertDischarged(
    guarded + "func readIt(c: in Cell): Int\n  requires: c.n > 0\n  ensures: result == c.n\n{\n  c.pos()\n}\n",
    "requires-met"
  )
  assertRefuted(guarded + "func readIt(c: in Cell): Int\n  ensures: result == c.n\n{\n  c.pos()\n}\n", "requires-unmet")
}

test "a generic record built from its fields is the instance they give it (#8340)" {
  assertDischarged(
    genericBox() +
      "func mk(x: in Int): Box[Int]\n  ensures: result.v == x and result.n == 1\n{\n  Box(n = 1, v = x)\n}\n",
    "construction"
  )
  assertRefuted(
    genericBox() + "func mk(x: in Int): Box[Int]\n  ensures: result.v == x + 1\n{\n  Box(n = 1, v = x)\n}\n",
    "construction-refuted"
  )
  assertDischarged(
    "record Pair[A, B] {\n  first: A\n  second: B\n}\n" +
      "func swap[A, B](p: in Pair[A, B]): Pair[B, A]\n  ensures: result.first == p.second and result.second == p.first\n{\n  Pair(first = p.second, second = p.first)\n}\n",
    "two-parameters"
  )
  // A type argument no field determines is not known: the value fails
  // closed rather than taking an arbitrary sort.
  assertUntranslatable(
    "record Tag[T] {\n  n: Int\n}\nfunc mk(): Tag[Int]\n  ensures: result.n == 1\n{\n  Tag(n = 1)\n}\n",
    "phantom-parameter"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Names declared more than once (#8341).
// ─────────────────────────────────────────────────────────────────────────────
test "a duplicate declaration is reported and not proved, without throwing (#8341)" {
  val s = provePkg(
    "func f(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n" +
      "func f(x: in Int): Int\n  ensures: result == x + 1\n{\n  x + 1\n}\n" +
      "pub func g(x: in Int): Int\n  ensures: result == x\n{\n  f(x)\n}\n"
  )
  assertTrue(summaryHasErrorCode(s, "V0033"), "duplicate: V0033")
  assertTrue(not summaryHasCounterexample(s), "duplicate: no counterexample")
  for r in s.results {
    match r.outcome {
      case Discharged -> assertTrue(not r.goal.label.startsWith("f"), "duplicate: no goal of f is proved")
      case _ -> ()
    }
  }
  assertTrue(summaryHasFailure(s), "duplicate: the call to f fails closed")
  // Duplicate types, fields and protected members.
  assertUntranslatable(
    "record R {\n  n: Int\n}\nrecord R {\n  m: Int\n}\nfunc f(r: in R): Int\n  ensures: result == r.n\n{\n  r.n\n}\n",
    "duplicate-record"
  )
  val fields = provePkg(
    "record R {\n  n: Int\n  n: Int\n}\nprotected type Q {\n  var k: Int\n  func get(): Int { k }\n  func get(): Int { k }\n}\n" +
      "pub func f(r: in R): Int\n  ensures: result == 1\n{\n  1\n}\n"
  )
  assertTrue(summaryTotalCount(fields) > 0, "duplicate fields and members: goals")
}

test "overloads of different arity are each proved, and a call reaches the one of its arity (#8341)" {
  val ov = "func f(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n" +
    "func f(x: in Int, y: in Int): Int\n  ensures: result == x + y\n{\n  x + y\n}\n"
  assertDischarged(ov + "func g(x: in Int): Int\n  ensures: result == 2 * x + 1\n{\n  f(x) + f(x, 1)\n}\n", "overloads")
  assertRefuted(ov + "func g(x: in Int): Int\n  ensures: result == x\n{\n  f(x, 1)\n}\n", "overload-refuted")
  assertDischarged(ov + "func g(x: in Int): Int\n  ensures: result == x + 2\n{\n  U.f(x, 2)\n}\n", "qualified-overload")
  // A call that fits one declaration only, here by filling a default, reaches
  // it (#8355).
  val viaDflt = "func h(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n" +
    "func h(x: in Int, y: in Int, z: in Int = 0): Int\n  ensures: result == x + y + z\n{\n  x + y + z\n}\n"
  assertDischarged(
    viaDflt + "func g(x: in Int): Int\n  ensures: result == x + 1\n{\n  h(x, 1)\n}\n",
    "overload-via-default"
  )
  assertRefuted(
    viaDflt + "func g(x: in Int): Int\n  ensures: result == x + 2\n{\n  h(x, 1)\n}\n",
    "overload-via-default-refuted"
  )
  // A call two declarations fit, which the argument types alone may decide
  // between, fails closed.
  assertUntranslatable(
    "func q(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n" +
      "func q(x: in Int, y: in Int = 1): Int\n  ensures: result == x + y\n{\n  x + y\n}\n" +
      "func g(x: in Int): Int\n  ensures: result == x\n{\n  q(x)\n}\n",
    "overload-two-fit"
  )
  // A name only one declaration has selects it.
  assertDischarged(
    "func n(x: in Int, y: in Int = 1): Int\n  ensures: result == x + y\n{\n  x + y\n}\n" +
      "func n(x: in Int, z: in Int = 5, w: in Int = 6): Int\n  ensures: result == x + z + w\n{\n  x + z + w\n}\n" +
      "func g(x: in Int): Int\n  ensures: result == x + 10\n{\n  n(x, z = 4)\n}\n",
    "overload-by-name"
  )
  // A stable pub function calling an experimental overload is S0001; one
  // calling the stable overload is not.
  val stab = "@experimental\npub func k(x: in Int): Int {\n  x\n}\n@stable(since = \"1.0\")\npub func k(x: in Int, y: in Int): Int {\n  x + y\n}\n"
  assertTrue(
    summaryHasDiagCode(provePkg(stab + "@stable(since = \"1.0\")\npub func a(x: in Int): Int {\n  k(x)\n}\n"), "S0001"),
    "stability: the experimental overload"
  )
  assertTrue(
    not summaryHasDiagCode(provePkg(stab + "@stable(since = \"1.0\")\npub func a(x: in Int): Int {\n  k(x, 1)\n}\n"), "S0001"),
    "stability: the stable overload"
  )
  // Of two declarations a call reaches only through defaults, either may be
  // the one it binds: an experimental one is S0001.
  val viaDefaults = "pub func m(x: in Int, y: in Int = 1): Int {\n  x + y\n}\n@experimental\npub func m(x: in Int, y: in Int = 10, z: in Int = 100): Int {\n  x + y + z\n}\n"
  assertTrue(
    summaryHasDiagCode(
      provePkg(viaDefaults + "@stable(since = \"1.0\")\npub func a(x: in Int): Int {\n  m(x)\n}\n"),
      "S0001"
    ),
    "stability: an experimental declaration reached through defaults"
  )
}

// A call is resolved among the declarations of the whole package: another
// file's `add(x)` is the one `add(x)` binds, not this file's `add(x, y =
// 100)`, so the call fails closed instead of taking the wrong contract
// (#8341).
test "an overload another file of the package declares is never stood in for (#8341)" {
  val sibling = "@proof_required\npackage U\npub func add(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n"
  val pts: List[PackageTypes] = newList()
  pts.add(packageTypesOfSource(sibling))
  val pkgScope = scopeOfPackageTypes(pts)
  val own = "@proof_required(unbounded_arithmetic)\npackage U\n" +
    "pub func add(x: in Int, y: in Int = 100): Int\n  ensures: result == x + y\n{\n  x + y\n}\n"
  val viaDefault = proveSourceInScope(
    own + "pub func useIt(x: in Int): Int\n  ensures: result == x + 100\n{\n  add(x)\n}\n",
    false,
    pkgScope
  )
  assertTrue(summaryHasErrorCode(viaDefault, "V0033"), "sibling overload: the call fails closed")
  assertTrue(summaryHasFailure(viaDefault), "sibling overload: useIt is not proved")
  // The call of this file's own arity still resolves.
  val exact = proveSourceInScope(
    own + "pub func useIt(x: in Int): Int\n  ensures: result == x + 1\n{\n  add(x, 1)\n}\n",
    false,
    pkgScope
  )
  assertTrue(
    not summaryHasErrorDiag(exact) and not summaryHasFailure(exact),
    "sibling overload: the exact arity in this file"
  )
  // The same arity in two files is a duplicate: not proved.
  val same = proveSourceInScope(
    "@proof_required\npackage U\npub func add(x: in Int): Int\n  ensures: result == x\n{\n  x\n}\n",
    false,
    pkgScope
  )
  assertTrue(summaryHasErrorCode(same, "V0033"), "the same arity in two files: reported")
}

test "a generic record built from a Some, Ok or None argument (#8340)" {
  val obox = "record OBox[T] {\n  o: Option[T]\n}\n"
  assertDischarged(
    obox +
      "func obox(x: in Int): OBox[Int]\n  ensures: result.o == Some(value = x)\n{\n  OBox(o = Some(value = x))\n}\n",
    "option-field"
  )
  assertRefuted(
    obox +
      "func obox(x: in Int): OBox[Int]\n  ensures: result.o == Some(value = x + 1)\n{\n  OBox(o = Some(value = x))\n}\n",
    "option-field-refuted"
  )
  assertDischarged(
    "record RBox[T] {\n  r: Result[T, String]\n}\nfunc rbox(x: in Int): RBox[Int]\n  ensures: result.r == Ok(value = x)\n{\n  RBox(r = Ok(value = x))\n}\n",
    "result-field"
  )
  val box = "record Box[T] {\n  v: T\n  n: Int = 7\n}\n"
  assertDischarged(
    box +
      "func someBox(x: in Int): Box[Option[Int]]\n  ensures: result.v == Some(value = x) and result.n == 7\n{\n  Box(v = Some(value = x))\n}\n",
    "option-type-argument"
  )
  // `None` alone does not say which `Option` it is.
  assertUntranslatable(
    obox + "func none(): OBox[Int]\n  ensures: result.o == None\n{\n  OBox(o = None)\n}\n",
    "none-argument"
  )
}

test "a generic record nesting itself is left uninterpreted, without breaking other goals (#8340)" {
  assertDischarged(
    "record Node[T] {\n  v: T\n  next: Option[Node[T]]\n}\nfunc unrelated(x: in Int): Int\n  requires: x > 0\n  ensures: result > 1\n{\n  x + 1\n}\n",
    "self-nested-unrelated"
  )
  // A record and parameter whose names join to a preamble sort's
  // (`Lyric!Unit`) still give a well-formed query.
  val preamble = provePkg(
    "record Lyric[Unit] {\n  v: Unit\n  n: Int\n}\nfunc get(b: in Lyric[Int]): Int\n  ensures: result == b.n\n{\n  b.n\n}\n"
  )
  assertTrue(not summaryHasDiagCode(preamble, "V0007"), "parameter-named-like-a-preamble-sort: a well-formed query")
}

test "an index read is a bounds obligation (#8157)" {
  assertRefuted("func at(xs: in slice[Int], i: in Int): Int\n  ensures: true\n{\n  xs[i]\n}\n", "index-no-bounds-facts")
  assertDischarged(
    "func at(xs: in slice[Int], i: in Int): Int\n  requires: i >= 0 and i < xs.length\n  ensures: true\n{\n  xs[i]\n}\n",
    "index-under-bounds"
  )
  assertDischarged("func at(a: in array[3, Int]): Int\n  ensures: true\n{\n  a[2]\n}\n", "array-in-bounds")
  assertRefuted("func at(a: in array[3, Int]): Int\n  ensures: true\n{\n  a[3]\n}\n", "array-out-of-bounds")
  assertUntranslatable(
    "func at(xs: in slice[Int], i: in UInt): Int\n  ensures: true\n{\n  xs[i]\n}\n",
    "unsigned-index"
  )
  // A list changes under `add` and `clear`, which the verifier does not
  // model, so its length cannot be named.
  assertUntranslatable(
    "func at(xs: in List[Int], i: in Int): Int\n  requires: i >= 0 and i < xs.count\n  ensures: true\n{\n  xs[i]\n}\n",
    "list-index"
  )
}

test "an array's or slice's length is part of its value, not a function of its elements (#8394)" {
  // Every SMT array over a one-valued element sort is the same array, so a
  // length computed from the elements would make these contradictory.
  assertRefuted(
    "func f(a: in array[2, Unit], b: in array[3, Unit]): Bool\n  ensures: result\n{\n  false\n}\n",
    "unit-arrays-of-different-lengths"
  )
  assertRefuted(
    "func f(xs: in slice[Unit], ys: in slice[Unit]): Bool\n  requires: xs.length == 1 and ys.length == 2\n  ensures: result\n{\n  false\n}\n",
    "unit-slices-of-different-lengths"
  )
}

test "an element read is select of an array's or a slice's elements (#8394, #8730)" {
  assertDischarged("func f(a: in array[3, Int]): Bool\n  ensures: result\n{\n  a[0] == a[0]\n}\n", "same-element-twice")
  assertDischarged(
    "func first(a: in array[3, Int]): Int\n  requires: a[0] > 0\n  ensures: result > 0\n{\n  a[0]\n}\n",
    "element-in-a-contract"
  )
  // A slice's elements never change (T0157, D400), so a contract can speak of
  // them and two reads around a call agree.
  assertDischarged(
    "func at(xs: in slice[Int], i: in Int): Int\n  requires: i >= 0 and i < xs.length and xs[i] == 4\n  ensures: result == 4\n{\n  xs[i]\n}\n",
    "slice-element-in-a-contract"
  )
  assertDischarged(
    "func g(xs: in slice[Int]): Unit {\n}\nfunc f(xs: in slice[Int]): Bool\n  requires: xs.length > 0\n" +
      "  ensures: result\n{\n  val before = xs[0]\n  g(xs)\n  before == xs[0]\n}\n",
    "slice-read-around-a-call"
  )
  assertRefuted(
    "func f(xs: in slice[Int]): Bool\n  requires: xs.length > 1\n  ensures: result\n{\n  xs[0] == xs[1]\n}\n",
    "different-slice-elements"
  )
  assertDischarged(
    "type Small = Int range 0 ..= 10\nfunc f(xs: in slice[Small]): Bool\n  requires: xs.length > 0\n  ensures: result\n{\n  xs[0] <= 10\n}\n",
    "slice-element-range"
  )
  assertRefuted("func f(a: in array[3, Int]): Bool\n  ensures: result\n{\n  a[0] == a[1]\n}\n", "different-elements")
  // An element has its type's range and width.
  assertDischarged(
    "type Small = Int range 0 ..= 10\nfunc f(a: in array[2, Small]): Bool\n  ensures: result\n{\n  a[1] <= 10\n}\n",
    "element-range"
  )
  assertDischarged(
    "func f(a: in array[2, Int]): Bool\n  ensures: result\n{\n  a[0] <= 2147483647\n}\n",
    "element-width"
  )
}

test "an element write stores into the array the variable holds (#8394)" {
  val sig = "func f(x: in array[3, Int]): Int\n"
  assertDischarged(sig + "  ensures: result == 7\n{\n  var a = x\n  a[1] = 7\n  a[1]\n}\n", "write-then-read")
  assertDischarged(
    sig + "  ensures: result == x[0]\n{\n  var a = x\n  a[1] = 7\n  a[0]\n}\n",
    "other-element-unchanged"
  )
  // An array is a value: the copy it was made from does not change.
  assertDischarged(sig + "  ensures: result == x[1]\n{\n  var a = x\n  a[1] = 7\n  x[1]\n}\n", "copy-unchanged")
  assertRefuted(sig + "  ensures: result == 7\n{\n  var a = x\n  a[1] = 7\n  x[1]\n}\n", "copy-not-written")
  assertDischarged(sig + "  ensures: result == 3\n{\n  var a = x\n  a[1] = 7\n  a.length\n}\n", "length-unchanged")
  assertRefuted(sig + "  ensures: true\n{\n  var a = x\n  a[3] = 7\n  0\n}\n", "write-out-of-bounds")
  val idx = "func f(x: in array[3, Int], i: in Int): Int\n"
  assertRefuted(idx + "  ensures: true\n{\n  var a = x\n  a[i] = 1\n  0\n}\n", "write-no-bounds-facts")
  assertDischarged(
    idx + "  requires: i >= 0 and i < 3\n  ensures: result == 1\n{\n  var a = x\n  a[i] = 1\n  a[i]\n}\n",
    "write-under-bounds"
  )
  assertDischarged(
    sig +
      "  requires: x[0] > -1000 and x[0] < 1000\n  ensures: result == x[0] + 1\n{\n  var a = x\n  a[0] += 1\n  a[0]\n}\n",
    "compound-element-write"
  )
  // A compound write overflows its element's width like any other.
  assertCheckedRefuted(sig + "{\n  var a = x\n  a[0] += 1\n  0\n}\n", "compound-element-overflow")
  assertCheckedDischarged(
    sig + "  requires: x[0] < 2147483647\n{\n  var a = x\n  a[0] += 1\n  0\n}\n",
    "compound-element-below-max"
  )
  // A `Long` element is checked at 64 bits: past `Int.MaxValue` is fine.
  assertCheckedDischarged(
    "func f(x: in array[3, Long]): Long\n  requires: x[0] == 2147483647i64\n{\n  var a = x\n  a[0] += 1i64\n  0i64\n}\n",
    "long-element-width"
  )
}

test "a loop writing an array keeps its length (#8394)" {
  assertDischarged(
    "func zero(x: in array[3, Int]): Int\n  ensures: true\n{\n  var a = x\n  var i = 0\n  while i < 3\n" +
      "    invariant: i >= 0 and i <= 3\n  {\n    a[i] = 0\n    i = i + 1\n  }\n  a[2]\n}\n",
    "loop-writes-in-bounds"
  )
  // A slice's length can change: a loop that reassigns one keeps no length.
  assertNotProved(
    "func grow(xs: in slice[Int], n: in Int): Bool\n  ensures: result\n{\n  var s = xs\n  var i = 0\n  while i < n\n" +
      "    invariant: i >= 0\n  {\n    s = s.append(1)\n    i = i + 1\n  }\n  s.length == xs.length\n}\n",
    "slice-length-not-kept"
  )
  // A copy of an array variable keeps its element type's range.
  assertDischarged(
    "type Small = Int range 0 ..= 10\nfunc f(x: in array[2, Small]): Bool\n  ensures: result\n{\n  var a = x\n  a[0] <= 10\n}\n",
    "copy-keeps-element-range"
  )
}

test "element writes outside an array variable fail closed (#8394)" {
  assertFailsClosed(
    "record R {\n  var a: array[2, Int]\n}\nfunc f(r: inout R): Unit\n  ensures: true\n{\n  r.a[0] = 1\n}\n",
    "V0026",
    "field-array-element"
  )
}

test "a buffer is a value whose elements a write through its binding changes (#8394)" {
  val sig = "func f(x: in buffer[Int]): Int\n"
  assertDischarged(
    sig + "  ensures: true\n{\n  if x.length > 0 {\n    x[0]\n  } else {\n    0\n  }\n}\n",
    "read-under-length"
  )
  assertRefuted(sig + "  ensures: true\n{\n  x[0]\n}\n", "read-no-bounds-facts")
  assertDischarged(sig + "  requires: x.length > 1\n  ensures: result == x[1]\n{\n  x[1]\n}\n", "read-is-the-element")
  assertDischarged(
    "func f(x: in buffer[Int]): Bool\n  requires: x.length > 0\n  ensures: result\n{\n  x[0] == x[0]\n}\n",
    "same-element-twice"
  )
  val w = "  requires: x.length > 1\n"
  assertDischarged(sig + w + "  ensures: result == 7\n{\n  var b = x\n  b[1] = 7\n  b[1]\n}\n", "write-then-read")
  assertDischarged(
    sig + w + "  ensures: result == x[0]\n{\n  var b = x\n  b[1] = 7\n  b[0]\n}\n",
    "other-element-unchanged"
  )
  // A copy is a value of its own (docs/01 §2.7): the buffer it was made
  // from does not change.
  assertDischarged(sig + w + "  ensures: result == x[1]\n{\n  var b = x\n  b[1] = 7\n  x[1]\n}\n", "copy-unchanged")
  assertRefuted(sig + w + "  ensures: result == 7\n{\n  var b = x\n  b[1] = 7\n  x[1]\n}\n", "copy-not-written")
  assertDischarged(
    sig + w + "  ensures: result == x.length\n{\n  var b = x\n  b[1] = 7\n  b.length\n}\n",
    "length-unchanged-by-a-write"
  )
  assertRefuted(sig + "  ensures: true\n{\n  var b = x\n  b[1] = 7\n  0\n}\n", "write-no-bounds-facts")
  assertDischarged(
    sig + w +
      "  requires: x[0] > -1000 and x[0] < 1000\n  ensures: result == x[0] + 1\n{\n  var b = x\n  b[0] += 1\n  b[0]\n}\n",
    "compound-element-write"
  )
  assertCheckedRefuted(sig + w + "{\n  var b = x\n  b[0] += 1\n  0\n}\n", "compound-element-overflow")
  assertDischarged(
    "func f(x: in buffer[Int]): Bool\n  requires: x.length > 0\n  ensures: result\n{\n  x[0] <= 2147483647\n}\n",
    "element-width"
  )
}

test "a buffer's length is not kept where the variable may take another buffer (#8394)" {
  // An element write keeps the length; a loop that may rebind the variable
  // (to a `grow`n buffer, say) does not.
  assertDischarged(
    "func zero(x: in buffer[Int]): Int\n  ensures: true\n{\n  var b = x\n  var i = 0\n  while i < b.length\n" +
      "    invariant: i >= 0\n  {\n    b[i] = 0\n    i = i + 1\n  }\n  0\n}\n",
    "loop-writes-under-length"
  )
  // An invariant states the length a loop of element writes keeps.
  assertDischarged(
    "func zero(x: in buffer[Int]): Int\n  requires: x.length > 0\n  ensures: result == 0\n{\n  var b = x\n  var i = 0\n" +
      "  while i < b.length\n    invariant: i >= 0 and b.length == x.length\n  {\n    b[i] = 0\n    i = i + 1\n  }\n" +
      "  b[0] * 0\n}\n",
    "invariant-keeps-length"
  )
  assertNotProved(
    "func f(x: in buffer[Int], y: in buffer[Int], n: in Int): Bool\n  ensures: result\n{\n  var b = x\n  var i = 0\n" +
      "  while i < n\n    invariant: i >= 0\n  {\n    b = y\n    i = i + 1\n  }\n  b.length == x.length\n}\n",
    "loop-rebinding-keeps-no-length"
  )
  // An `inout` argument may come back as another buffer.
  assertNotProved(
    "func g(b: inout buffer[Int]): Unit {\n}\nfunc f(x: in buffer[Int]): Bool\n  ensures: result\n{\n" +
      "  var b = x\n  g(b)\n  b.length == x.length\n}\n",
    "inout-keeps-no-length"
  )
}

// `Std.Buffer` as the verifier reads it: the declarations and contracts of
// lyric-stdlib/std/buffer.l, with bodies that reach other names, as the real
// ones do, so the functions are applied by their contracts alone (#8753).
func bufferLibScope(): PackageScope {
  val lib: List[String] = newList()
  lib.add(
    "package Std.Buffer\nimport Std.Collections\n" +
      "pub func filled[T](count: in Int, value: in T): buffer[T]\n  where T: Plain\n  requires: count >= 0\n" +
      "  ensures: result.length == count\n" +
      "  ensures: forall (i: Int) where 0 <= i and i < count implies result[i] == value\n" +
      "{\n  val items: List[T] = newListWithCapacity(count)\n  items.__lyric_buffer_from_list()\n}\n" +
      "pub func fromSlice[T](items: in slice[T]): buffer[T]\n  where T: Plain\n  ensures: result.length == items.length\n" +
      "  ensures: forall (i: Int) where 0 <= i and i < items.length implies result[i] == items[i]\n" +
      "{\n  val dst: List[T] = newListWithCapacity(items.length)\n  dst.__lyric_buffer_from_list()\n}\n" +
      "pub func toSlice[T](b: in buffer[T]): slice[T]\n  where T: Plain\n  ensures: result.length == b.length\n" +
      "  ensures: forall (i: Int) where 0 <= i and i < b.length implies result[i] == b[i]\n" +
      "{\n  view(b, 0, b.length)\n}\n" +
      "pub func grow[T](b: in buffer[T], length: in Int, fill: in T): buffer[T]\n  where T: Plain\n" +
      "  requires: length >= b.length\n  ensures: result.length == length\n" +
      "  ensures: forall (i: Int) where 0 <= i and i < b.length implies result[i] == b[i]\n" +
      "  ensures: forall (i: Int) where b.length <= i and i < length implies result[i] == fill\n" +
      "{\n  val dst: List[T] = newListWithCapacity(length)\n  dst.__lyric_buffer_from_list()\n}\n" +
      "pub func truncate[T](b: in buffer[T], length: in Int): buffer[T]\n  where T: Plain\n" +
      "  requires: length >= 0 and length <= b.length\n  ensures: result.length == length\n" +
      "  ensures: forall (i: Int) where 0 <= i and i < length implies result[i] == b[i]\n" +
      "{\n  val dst: List[T] = newListWithCapacity(length)\n  dst.__lyric_buffer_from_list()\n}\n"
  )
  val noSiblings: List[String] = newList()
  withImportScope(packageScopeOf(noSiblings), importScopeWithPackage(coreScope(), "Std.Buffer", lib))
}

func proveWithBuffer(body: in String): ProofSummary {
  proveSourceInScope("@proof_required\npackage U\nimport Std.Buffer\n" + body, false, bufferLibScope())
}

func assertBufferDischarged(body: in String, label: in String): Unit {
  val s = proveWithBuffer(body)
  assertTrue(summaryTotalCount(s) > 0, label + ": goals generated")
  assertTrue(not summaryHasErrorDiag(s), label + ": no error diagnostics" + diagnosticMessages(s))
  assertTrue(not summaryHasFailure(s), label + ": every goal discharged")
}

func assertBufferRefuted(body: in String, label: in String): Unit {
  val s = proveWithBuffer(body)
  assertTrue(summaryHasCounterexample(s), label + ": the solver finds a counterexample" + diagnosticMessages(s))
  assertTrue(not summaryHasDiagCode(s, "V0033"), label + ": the obligation is translatable")
}

test "a buffer Std.Buffer returns is the buffer its contract describes (#8753)" {
  assertBufferDischarged(
    "func g(): Int\n  ensures: true\n{\n  val b: buffer[Int] = filled(3, 0)\n  if b.length > 0 {\n    b[0]\n  } else {\n    0\n  }\n}\n",
    "filled-length"
  )
  assertBufferDischarged(
    "func g(): Int\n  ensures: result == 7\n{\n  val b = filled(3, 7)\n  b[2]\n}\n",
    "filled-elements"
  )
  assertBufferRefuted("func g(): Int\n  ensures: true\n{\n  val b = filled(3, 7)\n  b[3]\n}\n", "filled-out-of-range")
  assertBufferRefuted(
    "func g(n: in Int): Int\n  ensures: true\n{\n  val b = filled(n, 0)\n  0\n}\n",
    "filled-negative-count"
  )
  val sig = "func g(x: in buffer[Int]): Int\n  requires: x.length == 2\n"
  assertBufferDischarged(
    sig + "  ensures: result == x[1]\n{\n  val b = grow(x, 4, 9)\n  b[1]\n}\n",
    "grow-keeps-elements"
  )
  assertBufferDischarged(sig + "  ensures: result == 9\n{\n  val b = grow(x, 4, 9)\n  b[3]\n}\n", "grow-fills")
  assertBufferRefuted(sig + "  ensures: true\n{\n  val b = grow(x, 1, 9)\n  0\n}\n", "grow-shorter")
  assertBufferDischarged(
    sig +
      "  ensures: result == x[0]\n{\n  val b = truncate(x, 1)\n  if b.length == 1 {\n    b[0]\n  } else {\n    0\n  }\n}\n",
    "truncate-keeps-elements"
  )
  assertBufferRefuted(sig + "  ensures: true\n{\n  val b = truncate(x, 1)\n  b[1]\n}\n", "truncate-length")
  assertBufferRefuted(sig + "  ensures: true\n{\n  val b = truncate(x, 3)\n  0\n}\n", "truncate-longer")
  assertBufferDischarged(sig + "  ensures: result == 2\n{\n  val s = toSlice(x)\n  s.length\n}\n", "to-slice-length")
  assertBufferDischarged(
    "func g(s: in slice[Int]): Int\n  ensures: result == s.length\n{\n  val b = fromSlice(s)\n  b.length\n}\n",
    "from-slice-length"
  )
  // A slice's elements never change (D400), so the slice functions state
  // theirs too.
  assertBufferDischarged(sig + "  ensures: result == x[1]\n{\n  val s = toSlice(x)\n  s[1]\n}\n", "to-slice-elements")
  assertBufferDischarged(
    "func g(s: in slice[Int]): Int\n  requires: s.length > 0\n  ensures: result == s[0]\n{\n  val b = fromSlice(s)\n  b[0]\n}\n",
    "from-slice-elements"
  )
  // A write to the returned buffer is a write to that value alone.  A
  // buffer's elements are `Plain`, never a range subtype (T0173), so the
  // binding needs no annotation.
  assertBufferDischarged(
    sig + "  ensures: result == 5\n{\n  var b = grow(x, 3, 0)\n  b[0] = 5\n  b[0] + x[0] * 0\n}\n",
    "write-to-a-result"
  )
}

test "an element write to an array a call returns needs the array's type (#8753)" {
  // Unannotated, the element type may be a range type the call's sorts do
  // not show, whose check on the store the verifier cannot state.
  val mk = "type Small = Int range 0 ..= 10\nfunc mk(s: in Small): array[2, Small]\n  ensures: true\n{\n  [s, s]\n}\n"
  assertFailsClosed(
    mk + "func g(s: in Small): Int\n  ensures: true\n{\n  var a = mk(s)\n  a[0] = 99\n  0\n}\n",
    "V0026",
    "unknown-element-type"
  )
  assertRefuted(
    mk + "func g(s: in Small): Int\n  ensures: true\n{\n  var a: array[2, Small] = mk(s)\n  a[0] = 99\n  0\n}\n",
    "annotated-range-element"
  )
  assertDischarged(
    mk + "func g(s: in Small): Int\n  ensures: true\n{\n  var a: array[2, Small] = mk(s)\n  a[0] = 9\n  0\n}\n",
    "annotated-in-range"
  )
}

test "for over an array, slice or buffer is a loop over a hidden index (#8394)" {
  val small = "type Small = Int range 0 ..= 10\n"
  // Each element read is in bounds and carries its type's range.
  assertDischarged(
    small +
      "func f(x: in array[3, Small]): Int\n  ensures: true\n{\n  for v in x\n    invariant: true\n  {\n    assert(v <= 10)\n  }\n  0\n}\n",
    "array-element-range"
  )
  assertDischarged(
    small +
      "func f(x: in slice[Small]): Int\n  ensures: true\n{\n  for v in x\n    invariant: true\n  {\n    assert(v >= 0)\n  }\n  0\n}\n",
    "slice-element-range"
  )
  assertDischarged(
    small + "func f(x: in array[3, Small]): Int\n  ensures: result >= 0\n{\n  var t = 0\n  for v in x\n" +
      "    invariant: t >= 0\n  {\n    t = t + v.value\n  }\n  t\n}\n",
    "array-sum-non-negative"
  )
  assertRefuted(
    "func f(x: in buffer[Int]): Int\n  ensures: result >= 0\n{\n  var t = 0\n  for v in x\n" +
      "    invariant: t >= 0\n  {\n    t = t + v\n  }\n  t\n}\n",
    "invariant-not-preserved"
  )
  assertRefuted(
    "func f(x: in buffer[Int]): Int\n  ensures: true\n{\n  var t = 1\n  for v in x\n    invariant: t == 0\n  {\n    t = 0\n  }\n  t\n}\n",
    "invariant-not-established"
  )
  // The loop iterates the value it started with (docs/01 §2.7): a write to
  // the variable in the body is not seen by the iteration.
  assertDischarged(
    "func f(x: in buffer[Int], y: in buffer[Int]): Int\n  ensures: true\n{\n  var b = x\n  var t = 0\n" +
      "  for v in b\n    invariant: true\n  {\n    b = y\n    t = v\n  }\n  t\n}\n",
    "iterates-a-snapshot"
  )
  assertDischarged(
    "func f(x: in buffer[Int]): Int\n  requires: x.length > 0\n  ensures: result == x[0]\n{\n  var b = x\n" +
      "  for _ in x\n    invariant: b.length == x.length\n  {\n    b[0] = 9\n  }\n  x[0]\n}\n",
    "wildcard-and-copy-unchanged"
  )
  // A loop in a proved function states an invariant (V0005), `for` too.
  assertFailsClosed(
    "func f(x: in buffer[Int]): Int\n  ensures: true\n{\n  for v in x {\n    assert(v == v)\n  }\n  0\n}\n",
    "V0005",
    "for-without-invariant"
  )
  // The hidden index's step never overflows: it stays below the length.
  assertCheckedDischarged(
    small +
      "func f(x: in array[3, Small]): Int\n{\n  for v in x\n    invariant: true\n  {\n    assert(v <= 10)\n  }\n  0\n}\n",
    "checked-step"
  )
  assertFailsClosed(
    "func f(n: in Int): Int\n  ensures: true\n{\n  var t = 0\n  for i in 0 ..< n\n    invariant: true\n  {\n    t = i\n  }\n  t\n}\n",
    "V0026",
    "range-loop"
  )
  assertFailsClosed(
    "func f(x: in buffer[Int]): Int\n  ensures: true\n{\n  for v in x\n    invariant: true\n  {\n    break\n  }\n  0\n}\n",
    "V0026",
    "break-in-for"
  )
}

test "Std.Buffer contracts are not applied where `buffer` names another type (#8753)" {
  val t = proveWithBuffer(
    "record buffer[T] {\n  v: T\n}\nfunc g(): Bool\n  ensures: result\n{\n  filled(3, 0).length == 3\n}\n"
  )
  assertTrue(summaryHasFailure(t) or summaryHasErrorDiag(t), "shadowed: the length is not known")
}

test "a statement's facts hold for the obligations after it (#8394)" {
  assertDischarged(
    halfDecl() +
      "func f(n: in Int): Int\n  requires: n >= 2\n  ensures: true\n{\n  val h = half(n)\n  10 / (h + 1)\n}\n",
    "callee-ensures-then-divide"
  )
  assertDischarged(
    "func f(x: in buffer[Int]): Int\n  requires: x.length > 3\n  ensures: true\n{\n  assert(x.length > 2)\n  x[2]\n}\n",
    "assert-then-index"
  )
  // A fact established later does not reach back to an earlier obligation.
  assertRefuted(
    "func f(x: in Int): Int {\n  var p: Int range 0 ..= 100 = 50\n  p = p + x\n  p = 0\n  p\n}\n",
    "later-fact-does-not-reach-back"
  )
}

test "a nested element write stores the changed inner array back (#8394)" {
  val sig = "func f(x: in array[2, array[3, Int]]): Int\n"
  assertDischarged(sig + "  ensures: result == 7\n{\n  var a = x\n  a[1][2] = 7\n  a[1][2]\n}\n", "write-then-read")
  assertDischarged(
    sig + "  ensures: result == x[1][1]\n{\n  var a = x\n  a[1][2] = 7\n  a[1][1]\n}\n",
    "same-row-other-element"
  )
  assertDischarged(
    sig + "  ensures: result == x[0][2]\n{\n  var a = x\n  a[1][2] = 7\n  a[0][2]\n}\n",
    "other-row-unchanged"
  )
  assertDischarged(
    sig + "  ensures: result == x[1][2]\n{\n  var a = x\n  a[1][2] = 7\n  x[1][2]\n}\n",
    "copy-unchanged"
  )
  assertRefuted(sig + "  ensures: true\n{\n  var a = x\n  a[1][3] = 7\n  0\n}\n", "inner-out-of-range")
  assertRefuted(sig + "  ensures: true\n{\n  var a = x\n  a[2][0] = 7\n  0\n}\n", "outer-out-of-range")
  assertRefuted(
    "type Small = Int range 0 ..= 10\nfunc f(x: in array[2, array[3, Small]]): Int\n  ensures: true\n{\n  var a = x\n" +
      "  a[0][0] = 11\n  0\n}\n",
    "inner-element-range"
  )
  assertDischarged(
    "func f(x: in buffer[array[2, Int]]): Int\n  requires: x.length > 0\n  ensures: result == 4\n{\n  var b = x\n" +
      "  b[0][1] = 4\n  b[0][1]\n}\n",
    "buffer-of-arrays"
  )
}

test "a type named `buffer` in scope is not the built-in buffer (#8394)" {
  // The user's own `buffer` is an ordinary record datatype, as the checker
  // has it.
  assertDischarged(
    "record buffer[T] {\n  v: T\n}\nfunc f(b: in buffer[Int]): Int\n  ensures: result == b.v\n{\n  b.v\n}\n",
    "user-buffer-record"
  )
  assertEqual(sortDisplay(SBuffer(element = SInt)), "Buffer[Int]", "display")
  assertEqual(smtRenderSort(SBuffer(element = SInt)), "(Lyric!Seq Int)", "a buffer is a Lyric!Seq")
}

test "sequence builtins render through Lyric!Seq (#8394)" {
  val a = TVar(name = "a", sort = SArray(element = SInt))
  val i = TVar(name = "i", sort = SInt)
  val v = TVar(name = "v", sort = SInt)
  assertEqual(smtRenderTerm(lengthTerm(a)), "(Seq!len a)", "length")
  assertEqual(smtRenderTerm(TBuiltin(op = BOpSliceIndex, args = termList2(a, i))), "(select (Seq!elems a) i)", "select")
  assertEqual(
    smtRenderTerm(TBuiltin(op = BOpSliceStore, args = termList3(a, i, v))),
    "((as Seq!mk (Lyric!Seq Int)) (Seq!len a) (store (Seq!elems a) i v))",
    "store"
  )
  assertEqual(
    smtRenderTerm(lengthTerm(TVar(name = "s", sort = SString))),
    "(_len s)",
    "a string keeps its length function"
  )
}

test "sortEq compares a datatype's type arguments (#8354)" {
  val ints: List[Sort] = newList()
  ints.add(SInt)
  val bools: List[Sort] = newList()
  bools.add(SBool)
  val boxInt = SDatatype(name = "Box", args = ints)
  val boxBool = SDatatype(name = "Box", args = bools)
  assertTrue(sortEq(boxInt, boxInt), "same instantiation")
  assertTrue(not sortEq(boxInt, boxBool), "different type arguments")
  val noArgs: List[Sort] = newList()
  val bare = SDatatype(name = "Box", args = noArgs)
  assertTrue(not sortEq(boxInt, bare), "different arity")
  assertTrue(
    not termEq(TVar(name = "b", sort = boxInt), TVar(name = "b", sort = boxBool)),
    "terms of different instantiations"
  )
  assertRefuted(
    "record Box[T] {\n  v: T\n}\nfunc f(a: in Box[Int], b: in Box[Bool]): Bool\n  ensures: result == b.v\n{\n  a.v > 0\n}\n",
    "two-instantiations-in-one-goal"
  )
}

test "a record a sibling file of the package declares is modelled (#8306)" {
  val siblings: List[String] = newList()
  siblings.add("package U\nrecord Meter {\n  n: Int\n}\n")
  val s = proveSourceInScope(
    "@proof_required\npackage U\nfunc twice(m: in Meter): Int\n  requires: m.n >= 0 and m.n <= 1000\n  ensures: result == m.n * 2\n{\n  m.n * 2\n}\n",
    false,
    scopeOfSources(siblings, "")
  )
  assertTrue(summaryTotalCount(s) > 0, "sibling-record: goals generated")
  assertTrue(not summaryHasErrorDiag(s), "sibling-record: no error diagnostics" + diagnosticMessages(s))
  assertTrue(not summaryHasFailure(s), "sibling-record: every goal discharged")
  val wrong = proveSourceInScope(
    "@proof_required\npackage U\nfunc twice(m: in Meter): Int\n  ensures: result == m.n * 3\n{\n  m.n * 2\n}\n",
    false,
    scopeOfSources(siblings, "")
  )
  assertTrue(summaryHasCounterexample(wrong), "sibling-record: a wrong ensures is refuted")
}

test "a dot-named function of a primitive verifies and is callable (#8336)" {
  val twice = "func Int.twice(self: in Int): Int\n  ensures: result == self + self\n{\n  self + self\n}\n"
  assertDischarged(twice, "definition")
  assertDischarged(twice + "func k(n: in Int): Int\n  ensures: result == n + n\n{\n  n.twice()\n}\n", "method-call")
  assertDischarged(twice + "func k(n: in Int): Int\n  ensures: result == n + n\n{\n  Int.twice(n)\n}\n", "static-call")
}

test "an assignment to a variable of an inline range type carries the range obligation (#8143)" {
  assertRefuted(
    "func f(x: in Int): Int {\n  var p: Int range 0 ..= 100 = 50\n  p = p + x\n  p\n}\n",
    "range-assignment"
  )
  assertDischarged(
    "func f(x: in Int): Int\n  requires: x >= 0 and x <= 50\n{\n  var p: Int range 0 ..= 100 = 50\n  p = p + x\n  p\n}\n",
    "range-assignment-within"
  )
}

test "Double compound division and remainder are not ill-sorted (#7883)" {
  assertDischarged(
    "func half(x: in Double): Bool\n  ensures: result\n{\n  var y = x\n  y /= 2.0\n  y == x / 2.0 or x != x\n}\n",
    "compound-div"
  )
}

test "a match guard is part of its arm's condition (#8142)" {
  assertRefuted(
    "func f(x: in Int): Int\n  ensures: result == 1\n{\n  match x {\n    case n if n > 100 -> 1\n    case _ -> 0\n  }\n}\n",
    "guard-not-ignored"
  )
  assertDischarged(
    "func f(x: in Int): Int\n  requires: x > 100\n  ensures: result == 1\n{\n  match x {\n    case n if n > 100 -> 1\n    case _ -> 0\n  }\n}\n",
    "guard-makes-it-hold"
  )
  val some = provePkg(
    "func f(o: in Option[Int]): Int\n  ensures: result == 1\n{\n  match o {\n    case Some(_) -> 0\n    case _ -> 1\n  }\n}\n"
  )
  assertTrue(summaryHasFailure(some), "some-arm-not-skipped: not proved" + diagnosticMessages(some))
}

test "Double is IEEE 754, not a real number (#8141)" {
  assertRefuted("func same(x: in Double): Bool\n  ensures: result\n{\n  x == x\n}\n", "reflexive-eq-fails-for-nan")
  assertRefuted("func grows(x: in Double): Bool\n  ensures: result\n{\n  x + 1.0 > x\n}\n", "plus-one-not-greater")
  assertDischarged("func total(x: in Double): Bool\n  ensures: result\n{\n  x <= x or x != x\n}\n", "ieee-totality")
  assertDischarged("func lit(): Bool\n  ensures: result\n{\n  1.5 + 1.0 == 2.5\n}\n", "literal-arithmetic")
}

test "Double literals render as exact Float64 constants (#8141)" {
  val one = TLit(value = VLFloat(f = 1.5), sort = SFloat64)
  assertEqual(smtRenderTerm(one), "((_ to_fp 11 53) RNE 1.5)", "fraction")
  val whole = TLit(value = VLFloat(f = 2.0), sort = SFloat64)
  assertEqual(smtRenderTerm(whole), "((_ to_fp 11 53) RNE 2.0)", "whole number keeps its decimal point")
  val small = TLit(value = VLFloat(f = 0.00001), sort = SFloat64)
  assertTrue(smtRenderTerm(small).contains("0.00001"), "exponent expanded: " + smtRenderTerm(small))
  val big = TLit(value = VLFloat(f = 1.0e20), sort = SFloat64)
  assertEqual(smtRenderTerm(big), "((_ to_fp 11 53) RNE 100000000000000000000.0)", "large exponent expanded")
  val negative = TLit(value = VLFloat(f = -2.5), sort = SFloat64)
  assertEqual(smtRenderTerm(negative), "(fp.neg ((_ to_fp 11 53) RNE 2.5))", "negative literal")
  val negZero = TLit(value = VLFloat(f = -0.0), sort = SFloat64)
  assertEqual(
    smtRenderTerm(negZero),
    "(fp.neg ((_ to_fp 11 53) RNE 0.0))",
    "negative zero keeps its sign: a real -0 is +0"
  )
  assertTrue(
    smtRenderTerm(TLit(value = VLFloat(f = 1.0 / 0.0), sort = SFloat64)) == "(_ +oo 11 53)",
    "positive infinity"
  )
  assertDischarged(
    "func big(x: in Double): Bool\n  requires: x < 1.0e300 and x > 1.0e-300\n  ensures: result\n{\n  x < 1.0e301\n}\n",
    "scientific-notation-literals"
  )
}

test "slice == fails closed, array == compares elements (#8218)" {
  assertUntranslatable(
    "func same(a: in slice[Int], b: in slice[Int]): Bool\n  ensures: result == (a == b)\n{\n  a == b\n}\n",
    "slice-equality"
  )
  assertDischarged(
    "func same(a: in array[2, Int], b: in array[2, Int]): Bool\n  requires: a == b\n  ensures: true\n{\n  a == b\n}\n",
    "array-equality"
  )
}

test "a 32-bit Float goal fails closed, its width differing between targets (#8141)" {
  assertUntranslatable("func same(x: in Float): Bool\n  ensures: result\n{\n  x <= x\n}\n", "float32")
}

test "Double % fails closed instead of rendering ill-sorted SMT (#7883)" {
  assertUntranslatable(
    "func rem(x: in Double, y: in Double): Double\n  ensures: result == x % y\n{\n  x % y\n}\n",
    "double-mod"
  )
}

test "bare @proof_required enforces checked arithmetic by default and unbounded_arithmetic opts out" {
  val defaultRefuted = prove("@proof_required\npackage P\nfunc inc(x: in Int): Int {\n  x + 1\n}\n")
  assertTrue(summaryHasCounterexample(defaultRefuted), "bare @proof_required refutes unconstrained Int + 1")
  val defaultDischarged = prove(
    "@proof_required\npackage P\nfunc inc(x: in Int): Int\n  requires: x < 2147483647\n{\n  x + 1\n}\n"
  )
  assertTrue(not summaryHasFailure(defaultDischarged), "bare @proof_required discharges bounded Int + 1")
  val optOutDischarged = prove(
    "@proof_required(unbounded_arithmetic)\npackage P\nfunc inc(x: in Int): Int\n  ensures: result == x + 1\n{\n  x + 1\n}\n"
  )
  assertTrue(
    not summaryHasFailure(optOutDischarged),
    "@proof_required(unbounded_arithmetic) opts out of overflow bounds"
  )
}

test "Short and SByte overflow at 16-bit and 8-bit bounds" {
  assertCheckedRefuted(
    "func inc16(x: in Short): Short\n  requires: x == 32767\n{\n  x + 1i16\n}\n",
    "short-overflow-at-max"
  )
  assertCheckedDischarged(
    "func inc16(x: in Short): Short\n  requires: x >= 0 and x < 32767\n{\n  x + 1i16\n}\n",
    "short-within-bounds"
  )
  assertCheckedRefuted(
    "func inc8(x: in SByte): SByte\n  requires: x == 127\n{\n  x + 1i8\n}\n",
    "sbyte-overflow-at-max"
  )
}

test "record invariant is checked at construction in @proof_required" {
  assertRefuted(
    "record Pos {\n  x: Int\n  invariant: x > 0\n}\nfunc bad(): Pos {\n  Pos(x = 0)\n}\n",
    "record-invariant-violated"
  )
  assertDischarged(
    "record Pos {\n  x: Int\n  invariant: x > 0\n}\nfunc good(): Pos {\n  Pos(x = 1)\n}\n",
    "record-invariant-satisfied"
  )
}

test "exposed record and opaque type invariants are checked at construction and enforced at public boundaries" {
  assertRefuted(
    "exposed record ExpPos {\n  x: Int\n  invariant: x > 0\n}\nfunc bad(): ExpPos {\n  ExpPos(x = 0)\n}\n",
    "exposed-record-invariant-violated"
  )
  assertDischarged(
    "pub exposed record ExpPos {\n  x: Int\n  invariant: x > 0\n  func get(self: in ExpPos): Int\n    ensures: result > 0\n  {\n    self.x\n  }\n}\npub func good(p: in ExpPos): Int\n  ensures: result > 0\n{\n  p.get()\n}\n",
    "exposed-record-invariant-assumed-and-method-callee"
  )
  assertRefuted(
    "opaque type OpaquePos {\n  x: Int\n  invariant: x > 0\n}\nfunc bad(): OpaquePos {\n  OpaquePos(x = 0)\n}\n",
    "opaque-invariant-violated"
  )
  assertDischarged(
    "pub opaque type OpaquePos {\n  x: Int\n  invariant: x > 0\n}\npub func readPos(p: in OpaquePos): Int\n  ensures: result > 0\n{\n  p.x\n}\n",
    "opaque-invariant-assumed-on-param"
  )
  assertRefuted(
    "pub record Pos {\n  var x: Int\n  invariant: x > 0\n}\n@axiom\nfunc setZero(p: inout Pos): Unit\n  ensures: p.x == 0\npub func breakReturn(p: in Pos): Pos {\n  var q = p\n  setZero(q)\n  q\n}\n",
    "record-invariant-checked-on-pub-return"
  )
  assertRefuted(
    "pub record Pos {\n  var x: Int\n  invariant: x > 0\n}\n@axiom\nfunc setZero(p: inout Pos): Unit\n  ensures: p.x == 0\npub func readPos(p: in Pos): Int\n  ensures: result > 0\n{\n  p.x\n}\npub func breakCall(p: in Pos): Int {\n  var q = p\n  setZero(q)\n  readPos(q)\n}\n",
    "record-invariant-checked-at-pub-call-site"
  )
  assertDischarged(
    "pub record Pos {\n  var x: Int\n  invariant: x > 0\n}\n@axiom\nfunc setZero(p: inout Pos): Unit\n  ensures: p.x == 0\nfunc clear(p: inout Pos): Unit\n  ensures: p.x == 0\n{\n  setZero(p)\n}\npub func clearAndRestore(p: inout Pos): Unit\n  ensures: p.x == 1\n{\n  clear(p)\n  p = Pos(x = 1)\n}\n",
    "private-helper-may-temporarily-break-invariant-before-pub-restore"
  )
  val brokenExit = provePkg(
    "pub record Pos {\n  var x: Int\n  invariant: x > 0\n}\n@axiom\nfunc setZero(p: inout Pos): Unit\n  ensures: p.x == 0\nfunc clear(p: inout Pos): Unit\n  ensures: p.x == 0\n{\n  setZero(p)\n}\npub func clearWithoutRestore(p: inout Pos): Unit {\n  clear(p)\n}\n"
  )
  assertTrue(
    summaryHasCounterexample(brokenExit),
    "pub-boundary-must-restore-invariant-after-private-helper: " + diagnosticMessages(brokenExit)
  )
}

test "a read of a value after a non-@pure method call on it is not the earlier read (#8110)" {
  assertUntranslatable(
    "func f(): Bool\n  ensures: result\n{\n  val xs: List[Int] = newList()\n  val a = xs.count\n  xs.add(1)\n  a == xs.count\n}\n",
    "count-after-add"
  )
  assertUntranslatable("func f(xs: in List[Int]): Unit\n{\n  xs.add(1)\n}\n", "add-alone")
  assertDischarged(
    "func f(s: in String): Bool\n  ensures: result\n{\n  s.contains(\"a\") == s.contains(\"a\")\n}\n",
    "method-of-an-immutable-value-is-a-function"
  )
  assertNotProved(
    "func f(xs: in List[Int]): Bool\n  ensures: result\n{\n  xs.removeLast() == xs.removeLast()\n}\n",
    "two-removals"
  )
  assertNotProved(
    "func f(): Bool\n  ensures: result\n{\n  val xs: List[Int] = newList()\n  var i = 0\n  while i < 3\n    invariant: i >= 0\n  {\n    xs.add(i)\n    i = i + 1\n  }\n  xs.count == 0\n}\n",
    "count-after-adding-loop"
  )
  assertNotProved(
    "func f(): Bool\n  ensures: result\n{\n  val xs: List[Int] = newList()\n  xs.add(5)\n  xs[0] == 5\n}\n",
    "element-after-add"
  )
}

func proveUnsafe(body: in String): ProofSummary {
  prove("@proof_required(unsafe_blocks_allowed)\npackage U\n" + body)
}

test "an unsafe block's assertion is assumed after it and is not itself an obligation (#10258)" {
  val trusted = proveUnsafe(
    "func f(n: in Int): Int\n  ensures: result >= 0\n{\n  unsafe {\n    assert(n >= 0)\n  }\n  n\n}\n"
  )
  assertTrue(summaryTotalCount(trusted) > 0, "goals generated")
  assertTrue(not summaryHasErrorDiag(trusted), "no error diagnostics" + diagnosticMessages(trusted))
  assertTrue(not summaryHasFailure(trusted), "the assertion is assumed, so the postcondition holds")
  val bare = proveUnsafe("func f(n: in Int): Int\n  ensures: result >= 0\n{\n  n\n}\n")
  assertTrue(summaryHasCounterexample(bare), "without the unsafe block the postcondition is refuted")
}

test "an unsafe block assumes what follows from its own bindings and assignments (#10258)" {
  val viaLocal = proveUnsafe(
    "func f(n: in Int): Int\n  ensures: result >= 5\n{\n  unsafe {\n    val k = n + 1\n    assert(k >= 5)\n  }\n  5\n}\n"
  )
  assertTrue(not summaryHasErrorDiag(viaLocal), "local: no error diagnostics" + diagnosticMessages(viaLocal))
  assertTrue(not summaryHasFailure(viaLocal), "local: discharged")
  val viaAssign = proveUnsafe(
    "func f(n: in Int): Int\n  requires: n >= 0\n  ensures: result >= 0\n{\n  var x = n\n  unsafe {\n    x = x + 1\n    assert(x > 0)\n  }\n  x\n}\n"
  )
  assertTrue(not summaryHasErrorDiag(viaAssign), "assign: no error diagnostics" + diagnosticMessages(viaAssign))
  assertTrue(not summaryHasFailure(viaAssign), "assign: discharged")
  val tooWeak = proveUnsafe(
    "func f(n: in Int): Int\n  ensures: result >= 10\n{\n  unsafe {\n    assert(n >= 0)\n  }\n  n\n}\n"
  )
  assertTrue(summaryHasCounterexample(tooWeak), "an assumption does not prove more than it says")
}

test "a floating-point payload is modelled, and == on its union is not (#10592)" {
  val shape = "union Shape {\n  case Circle(r: Double)\n  case Empty\n}\n"
  assertDischarged(
    shape +
      "func f(): Int\n  ensures: result == 2\n{\n  match Shape.Circle(1.5) {\n    case Circle(1.5) -> 2\n    case Circle(_) -> 3\n    case Empty -> 4\n  }\n}\n",
    "float-payload-literal"
  )
  assertRefuted(
    shape +
      "func f(): Int\n  ensures: result == 4\n{\n  match Shape.Circle(1.5) {\n    case Circle(_) -> 3\n    case Empty -> 4\n  }\n}\n",
    "float-payload-refuted"
  )
  assertUntranslatable(
    shape + "func f(a: in Shape): Bool\n  ensures: result\n{\n  a == a\n}\n",
    "float-payload-equality"
  )
}

test "a value-record payload is modelled; a mutable one is not (#10592)" {
  // `Holder` is declared before `Inner`, which the solver must see first.  A payload binding needs the
  // prelude in scope, so the verifier knows `h` is no case.
  val decls = "union Shape {\n  case Box(h: Holder)\n  case Empty\n}\nrecord Holder {\n  inner: Inner\n}\nrecord Inner {\n  y: Int\n}\n"
  val s = proveWithCore(
    decls +
      "func f(n: in Int): Int\n  ensures: result == n\n{\n  match Shape.Box(h = Holder(inner = Inner(y = n))) {\n    case Box(h) -> h.inner.y\n    case Empty -> n\n  }\n}\n"
  )
  assertTrue(summaryTotalCount(s) > 0, "record-payload: goals generated")
  assertTrue(not summaryHasErrorDiag(s), "record-payload: no error diagnostics" + diagnosticMessages(s))
  assertTrue(not summaryHasFailure(s), "record-payload: every goal discharged")
  assertUnmodelledMatch(
    "record Cell {\n  var v: Int\n}\nunion U {\n  case A(c: Cell)\n  case B\n}\n" +
      "func f(u: in U): Bool\n  ensures: result\n{\n  match u {\n    case A(_) -> true\n    case B -> true\n  }\n}\n",
    "mutable-record-payload"
  )
}

test "a record declared before one of its field's type is a well-formed query (#10592)" {
  assertDischarged(
    "record A {\n  b: B\n}\nrecord B {\n  x: Int\n}\n" +
      "func f(a: in A): Int\n  requires: a.b.x == 1\n  ensures: result == 1\n{\n  a.b.x\n}\n",
    "record-order"
  )
}

test "a generic union is one parametric datatype (#10592)" {
  val opt = "union Opt[T] {\n  case Has(v: T)\n  case Nothing\n}\n"
  assertUntranslatable(
    opt + "func f(a: in Opt[Int]): Bool\n  ensures: result\n{\n  a == a\n}\n",
    "generic-union-equality"
  )
  assertUntranslatable(
    opt +
      "func f(): Int\n  ensures: result == 0\n{\n  val o: Opt[Int] = Opt.Nothing\n  match o {\n    case Has(_) -> 1\n    case Nothing -> 0\n  }\n}\n",
    "generic-union-open-type-argument"
  )
  val two = proveWithCore(
    opt +
      "func f(n: in Int): Int\n  ensures: result == n\n{\n  match Opt.Has(n) {\n    case Has(v) -> v\n    case Nothing -> 0\n  }\n}\n"
  )
  assertTrue(
    not summaryHasErrorDiag(two) and not summaryHasFailure(two),
    "generic-union-payload" + diagnosticMessages(two)
  )
  val wrong = proveWithCore(
    opt +
      "func f(n: in Int): Int\n  ensures: result == n + 1\n{\n  match Opt.Has(n) {\n    case Has(v) -> v\n    case Nothing -> 0\n  }\n}\n"
  )
  assertTrue(summaryHasCounterexample(wrong), "generic-union-refuted")
}

func assertProvedWithCore(body: in String, label: in String): Unit {
  val s = proveWithCore(body)
  assertTrue(not summaryHasErrorDiag(s) and not summaryHasFailure(s), label + diagnosticMessages(s))
}

test "a union payload may instantiate another generic type or `Option` (#10592)" {
  assertProvedWithCore(
    "record Pair[A, B] {\n  first: A\n  second: B\n}\nunion W {\n  case P(p: Pair[Int, Int])\n  case N\n}\n" +
      "func f(p: in Pair[Int, Int]): Int\n  ensures: result == p.first\n{\n  match W.P(p) {\n    case P(q) -> q.first\n    case N -> 0\n  }\n}\n",
    "generic-record-payload"
  )
  assertProvedWithCore(
    "union Opt[T] {\n  case Has(v: T)\n  case Nothing\n}\nunion W {\n  case H(o: Opt[Int])\n  case E\n}\n" +
      "func f(o: in Opt[Int]): Int\n  ensures: result >= 0\n{\n  match W.H(o) {\n    case H(x) -> match x {\n      case Has(v) -> if v >= 0 { v } else { 0 }\n      case Nothing -> 0\n    }\n    case E -> 0\n  }\n}\n",
    "generic-union-payload-of-a-union"
  )
  assertProvedWithCore(
    "union M {\n  case O(v: Option[Int])\n  case Z\n}\n" +
      "func f(n: in Int): Int\n  ensures: result == n\n{\n  match M.O(Some(n)) {\n    case O(o) -> match o {\n      case Some(v) -> v\n      case None -> n\n    }\n    case Z -> n\n  }\n}\n",
    "option-payload"
  )
}

test "a union may name itself at its own parameters (#10592)" {
  val list = "union Chain[T] {\n  case End\n  case Link(head: T, tail: Chain[T])\n}\n"
  assertProvedWithCore(
    list +
      "func f(a: in Int, rest: in Chain[Int]): Int\n  ensures: result == a\n{\n  match Chain.Link(a, rest) {\n    case Link(h, _) -> h\n    case End -> 0\n  }\n}\n",
    "recursive-generic-union"
  )
  val wrong = proveWithCore(
    list +
      "func f(a: in Int, rest: in Chain[Int]): Int\n  ensures: result == a + 1\n{\n  match Chain.Link(a, rest) {\n    case Link(h, _) -> h\n    case End -> 0\n  }\n}\n"
  )
  assertTrue(summaryHasCounterexample(wrong), "recursive-generic-union-refuted")
  // Nested through another type, or at other arguments, the solver has no such datatype.
  assertUnmodelledMatch(
    "union Tree {\n  case Leaf\n  case Node(next: Option[Tree])\n}\n" +
      "func f(t: in Tree): Int\n  ensures: result == 0\n{\n  match t {\n    case Leaf -> 0\n    case Node(_) -> 0\n  }\n}\n",
    "union-nested-through-option"
  )
  assertUnmodelledMatch(
    "union Deep[T] {\n  case Stop\n  case Down(n: Deep[Option[T]])\n}\n" +
      "func f(d: in Deep[Int]): Int\n  ensures: result == 0\n{\n  match d {\n    case Stop -> 0\n    case Down(_) -> 0\n  }\n}\n",
    "union-at-other-arguments"
  )
}

test "a construction that fixes one of two type parameters is not modelled (#10592)" {
  assertUntranslatable(
    "union Either[A, B] {\n  case L(a: A)\n  case R(b: B)\n}\n" +
      "func f(n: in Int): Int\n  ensures: result == n\n{\n  val e: Either[Int, String] = Either.L(n)\n  match e {\n    case L(a) -> a\n    case R(_) -> n\n  }\n}\n",
    "generic-union-one-parameter-open"
  )
}

test "a slice or array payload is a value, and == on its union is not modelled (#10592)" {
  val bag = "union Bag {\n  case Items(xs: slice[Int])\n  case Fixed(a: array[2, Int])\n  case Nothing\n}\n"
  assertProvedWithCore(
    bag +
      "func f(b: in Bag): Int\n  ensures: result >= 0\n{\n  match b {\n    case Items(xs) -> xs.length\n    case Fixed(a) -> a.length\n    case Nothing -> 0\n  }\n}\n",
    "sequence-payload-length"
  )
  assertProvedWithCore(
    bag +
      "func f(b: in Bag): Int\n  ensures: result == 2 or result == 0\n{\n  match b {\n    case Items(_) -> 0\n    case Fixed(a) -> a.length\n    case Nothing -> 0\n  }\n}\n",
    "array-payload-fixed-length"
  )
  assertProvedWithCore(
    bag +
      "func f(xs: in slice[Int]): Int\n  requires: xs.length > 0\n  ensures: result == xs[0]\n{\n  match Bag.Items(xs) {\n    case Items(ys) -> ys[0]\n    case Fixed(_) -> 0\n    case Nothing -> 0\n  }\n}\n",
    "slice-payload-element"
  )
  val wrong = proveWithCore(
    bag +
      "func f(b: in Bag): Int\n  ensures: result == 0\n{\n  match b {\n    case Items(xs) -> xs.length\n    case Fixed(_) -> 0\n    case Nothing -> 0\n  }\n}\n"
  )
  assertTrue(summaryHasCounterexample(wrong), "sequence-payload-refuted")
  assertUntranslatable(bag + "func f(b: in Bag): Bool\n  ensures: result\n{\n  b == b\n}\n", "slice-payload-equality")
}

test "an Int payload is within its width (#10592)" {
  assertProvedWithCore(
    "union Num {\n  case N(x: Int)\n  case Z\n}\n" +
      "func f(n: in Num): Int\n  ensures: result <= 2147483647\n{\n  match n {\n    case N(x) -> x\n    case Z -> 0\n  }\n}\n",
    "int-payload-width"
  )
}

test "a union with a value generic parameter is modelled at unknown length (#10592)" {
  val poly = "union Shape[N: Nat] {\n  case Poly(pts: array[N, Int])\n  case Empty\n}\n"
  assertProvedWithCore(
    poly +
      "func f(s: in Shape[3]): Int\n  ensures: result >= 0\n{\n  match s {\n    case Poly(p) -> p.length\n    case Empty -> 0\n  }\n}\n",
    "value-generic-length"
  )
  assertProvedWithCore(
    poly +
      "func f(a: in array[3, Int]): Int\n  ensures: result == a[0]\n{\n  match Shape.Poly(pts = a) {\n    case Poly(p) -> p[0]\n    case Empty -> 0\n  }\n}\n",
    "value-generic-construction"
  )
  // The length is not part of the datatype, so it is not provable: nothing false follows from it.
  val unknown = proveWithCore(
    poly +
      "func f(s: in Shape[3]): Int\n  ensures: result == 3\n{\n  match s {\n    case Poly(p) -> p.length\n    case Empty -> 3\n  }\n}\n"
  )
  assertTrue(summaryHasCounterexample(unknown), "value-generic-length-unknown")
}

test "a record with a slice field is a value payload (#10592)" {
  assertProvedWithCore(
    "record Line {\n  pts: slice[Int]\n}\nunion Doc {\n  case L(line: Line)\n  case Blank\n}\n" +
      "func f(d: in Doc): Int\n  ensures: result >= 0\n{\n  match d {\n    case L(l) -> l.pts.length\n    case Blank -> 0\n  }\n}\n",
    "record-with-slice-payload"
  )
}
