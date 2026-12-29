//! elaborator.l — Lyric.ContractElaborator
//!
//! Phase 5 §M5.2 stage 2.  The contract elaborator transforms a parsed
//! SourceFile by inserting runtime contract checks (`assert(...)` calls)
//! for `requires:` and `ensures:` clauses on each function.  The original
//! `contracts` list on each FunctionDecl is preserved so the verifier and
//! the contract-meta consumers can still see the source-level clauses.
//!
//! Mirrors the in-IL contract emission in
//! compiler/src/Lyric.Emitter/Emitter.fs (see `emitContractCheck` around
//! lines 1940 / 2698 / 2808): the bootstrap emitter runs every
//! `CCRequires` clause as a runtime check before executing the body, and
//! runs every `CCEnsures` clause at the function exit label after the
//! result has been routed into the function's `ResultLocal`.  The
//! elaborator produces a transformed AST where these checks appear as
//! explicit `assert(cond)` statements at the corresponding source
//! positions.
//!
//! Stage 2 scope (this file):
//!
//!   * `requires:` clauses — full elaboration.  An `assert(req)`
//!     statement is prepended (in source order) to the body block of
//!     every non-`@axiom` function with a body.
//!
//!   * `ensures:`  clauses — full elaboration including nested returns.
//!     Each `SReturn(Some(e))` and `SReturn(None)` at any nesting depth
//!     inside `if` / `match` / `try` / `for` / `while` / `loop` bodies
//!     is rewritten to bind the produced value into a synthetic local
//!     `__lyric_result_<n>`, run every `assert(<ensures with result ->
//!     __lyric_result_<n>>)`, then yield (or `return`) the local.  The
//!     trailing `SExpr` (implicit fall-off at the outermost level) is also
//!     rewritten.  Nested trailing expressions inside blocks are NOT
//!     rewritten — they are the value of the block expression, not a
//!     function return.  A `Unit` body that falls off after any other
//!     statement (or is empty) gets the asserts appended after its last
//!     statement (#7747).
//!
//!   * `@axiom` functions — skipped (axiom decls have no body, so there
//!     is nothing to elaborate).
//!
//!   * Loop `invariant:` (`SInvariant`) — lowered to `assert(inv)` at
//!     the top of every reachable loop body (docs/41 §9 Band 4).  The
//!     check fires on initial entry and at the start of each iteration
//!     (continue / fall-through both re-enter the loop head).  Break
//!     exits without re-checking, matching the operational semantics in
//!     `docs/08-contract-semantics.md`.  The verifier consumes
//!     `SInvariant` nodes from the original AST (before elaboration), so
//!     the F# emitter and `lyric prove` continue to see them.
//!
//!   * Protected-type entries (`PMEntry`) — fully elaborated.  For each
//!     `IProtected` item, the `PMInvariant` clauses are collected as
//!     `CCEnsures` and appended to each `PMEntry`'s own contract list.
//!     `elaborateFunctionBody` is then applied to the combined list,
//!     inserting `assert(requires)` at the top and the combined
//!     ensures / invariant asserts at every return / fall-off site.
//!     `PMFunc` members delegate to `elaborateFunction`.  `PMField` and
//!     `PMInvariant` are passed through unchanged.  Barrier (`when:`)
//!     clauses survive in `ed.contracts` for the verifier but are not
//!     lowered to run-time asserts here (they become Monitor.Wait
//!     conditions in the backend).
//!
//! Public surface:
//!
//!   pub func elaborateFile(file: in SourceFile): SourceFile
//!
//!     Returns a new SourceFile with the requires/ensures elaboration
//!     applied.  The input is not mutated.
//!
//!   pub func elaborateFunction(fn: in FunctionDecl): FunctionDecl
//!
//!     Per-function elaboration.  Useful when callers want to elaborate
//!     a single FunctionDecl (e.g. an interface default method) without
//!     wrapping it in a SourceFile.
//!
package Lyric.ContractElaborator

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.Fmt as Fmt
import Lyric.SelfFields as SelfFields

// ─────────────────────────────────────────────────────────────────────────────
// §1. Annotation predicates.
// ─────────────────────────────────────────────────────────────────────────────
func hasSimpleAnnotation(name: in String, anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val a = anns[i]
    if a.name.segments.count == 1 and a.name.segments[0] == name {
      return true
    }
    i = i + 1
  }
  false
}

func functionIsAxiom(fn: in FunctionDecl): Bool {
  hasSimpleAnnotation("axiom", fn.annotations)
}

// An outermost wrapper the early weave generated (D391): it carries the
// aspect's contract clauses for the verifier and the interface, and the weave
// has already lowered them into its body, so elaborating it would check them
// twice.
func functionIsWoven(fn: in FunctionDecl): Bool {
  hasSimpleAnnotation("__lyric_woven", fn.annotations)
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Synthetic-name counter.  The elaborator threads a `RenameCounter`
//     through each function so generated locals in nested scopes do not
//     collide.  The counter is reset per function — no two synthetic
//     names live in the same scope.
// ─────────────────────────────────────────────────────────────────────────────
pub ref record RenameCounter {
  var next: Int
  // The type each `__lyric_result_<n>` binding is annotated with: the
  // function's declared return type, the type the checker gave `result` in
  // its `ensures:` clauses.  Without it the binding's type is whatever
  // the former AST monomorphiser can infer from the returned expression, which for an
  // `if`/`match` or a bare `None` is nothing, so a generic call on `result`
  // (`isNone(result)`) could not be specialised (#7466).
  var resultTy: Option[TypeExpr]
}

/// A contract clause's expression together with the span of the clause it
/// came from.
///
/// `CCRequires`/`CCEnsures` each carry their own span, but the collectors used
/// to drop it and hand back a bare `List[Expr]`, so every synthesized `assert`
/// was anchored at the enclosing function body or `return` statement instead of
/// at the `requires:`/`ensures:` line the user wrote. §3's own comment claims
/// helpers build "at the same `Span` as the source clause they correspond to";
/// this is what makes that true for the asserts (docs/63 band B1).
///
/// A record rather than a raw tuple: the pair threads through ten functions
/// here, which is the situation `llvm_ir.l` moved *away* from tuples for
/// ("keeping match sites self-describing"), and it mirrors `lexer.l`'s
/// `SpannedToken` — the same value-plus-its-own-span shape.
record SpannedExpr {
  expr: Expr
  span: Span
  // The failure message the synthesized assert raises, naming the violation
  // kind, the owning function and the clause as written (#7225).
  message: String
}

pub func newRenameCounter(): RenameCounter {
  val noTy: Option[TypeExpr] = None
  RenameCounter(next = 0, resultTy = noTy)
}

func freshResultName(c: inout RenameCounter): String {
  val n = c.next
  c.next = n + 1
  "__lyric_result_" + toString(n)
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. AST builders.  All helpers in this section construct Expr / Stmt
//     fragments at the same `Span` as the source clause they correspond
//     to, so downstream diagnostics keep pointing at user code.
// ─────────────────────────────────────────────────────────────────────────────
func mkUnit(sp: in Span): Expr {
  mkExpr(ELiteral(lit = LUnit), sp)
}

// Returns true iff any clause in the list contains an EResult node.
func anyHaveResultSpanned(cs: in List[SpannedExpr]): Bool {
  var i = 0
  while i < cs.count {
    if exprContainsResult(cs[i].expr) {
      return true
    }
    i = i + 1
  }
  false
}

// Returns true iff any expression in the list contains an EResult node.
func anyHaveResult(exprs: in List[Expr]): Bool {
  var i = 0
  while i < exprs.count {
    if exprContainsResult(exprs[i]) {
      return true
    }
    i = i + 1
  }
  false
}

func exprContainsResult(e: in Expr): Bool {
  match e.kind {
    case EResult -> true
    case ELiteral(_) -> false
    case EPath(_) -> false
    case ESelf -> false
    case EError -> false
    case ERange(_) -> false
    case EParen(inner) -> exprContainsResult(inner)
    case ETuple(exprs) -> anyHaveResult(exprs)
    case EList(exprs) -> anyHaveResult(exprs)
    case EIf(cond, thenBranch, elseOpt, _) -> {
      if exprContainsResult(cond) {
        return true
      }
      if eobContainsResult(thenBranch) {
        return true
      }
      match elseOpt {
        case Some(eb) -> eobContainsResult(eb)
        case None -> false
      }
    }
    case EMatch(scrutinee, arms) -> {
      if exprContainsResult(scrutinee) {
        return true
      }
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> if exprContainsResult(g) { return true }
          case None -> {
          }
        }
        if eobContainsResult(arms[i].body) {
          return true
        }
        i = i + 1
      }
      false
    }
    case ECall(fn, args) -> {
      if exprContainsResult(fn) {
        return true
      }
      var i = 0
      while i < args.count {
        val hasIt = match args[i] {
          case CAPositional(v) -> exprContainsResult(v)
          case CANamed(_, v, _) -> exprContainsResult(v)
        }
        if hasIt {
          return true
        }
        i = i + 1
      }
      false
    }
    case ETypeApp(fn, _) -> exprContainsResult(fn)
    case EIndex(recv, indices) -> {
      if exprContainsResult(recv) {
        return true
      }
      anyHaveResult(indices)
    }
    case EMember(recv, _) -> exprContainsResult(recv)
    case EBinop(_, l, r) -> exprContainsResult(l) or exprContainsResult(r)
    case EPrefix(_, x) -> exprContainsResult(x)
    case EPropagate(inner) -> exprContainsResult(inner)
    case EAwait(inner) -> exprContainsResult(inner)
    case EYield(inner) -> exprContainsResult(inner)
    case ESpawn(inner) -> exprContainsResult(inner)
    case ETry(inner) -> exprContainsResult(inner)
    case EOld(inner) -> exprContainsResult(inner)
    case EAssign(t, _, v) -> exprContainsResult(t) or exprContainsResult(v)
    case EBlock(blk) -> blockContainsResult(blk)
    case EUnsafe(blk) -> blockContainsResult(blk)
    case ELambda(_, body) -> blockContainsResult(body)
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(x) -> if exprContainsResult(x) { return true }
          case ISText(_, _) -> {
          }
        }
        i = i + 1
      }
      false
    }
    case EForall(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> if exprContainsResult(w) { return true }
        case None -> {
        }
      }
      exprContainsResult(body)
    }
    case EExists(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> if exprContainsResult(w) { return true }
        case None -> {
        }
      }
      exprContainsResult(body)
    }
  }
}

func blockContainsResult(body: in Block): Bool {
  var i = 0
  while i < body.statements.count {
    match body.statements[i].kind {
      case SExpr(e) -> if exprContainsResult(e) { return true }
      case SReturn(Some(e)) -> if exprContainsResult(e) { return true }
      case SLocal(binding) -> match binding {
        case LBVal(_, _, init) -> if exprContainsResult(init) { return true }
        case LBLet(_, _, init) -> if exprContainsResult(init) { return true }
        case LBVar(_, _, Some(init)) -> if exprContainsResult(init) { return true }
        case LBVar(_, _, None) -> {
        }
      }
      case SFor(_, _, iter, bdy) -> {
        if exprContainsResult(iter) {
          return true
        }
        if blockContainsResult(bdy) {
          return true
        }
      }
      case SWhile(_, cond, bdy) -> {
        if exprContainsResult(cond) {
          return true
        }
        if blockContainsResult(bdy) {
          return true
        }
      }
      case SLoop(_, bdy) -> if blockContainsResult(bdy) { return true }
      case SAssign(_, _, rhs) -> if exprContainsResult(rhs) { return true }
      case _ -> {
      }
    }
    i = i + 1
  }
  false
}

func eobContainsResult(eob: in ExprOrBlock): Bool {
  match eob {
    case EOBExpr(e) -> exprContainsResult(e)
    case EOBBlock(body) -> blockContainsResult(body)
  }
}

func mkPath(name: in String, sp: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  mkExpr(EPath(path = ModulePath(segments = segs, span = sp)), sp)
}

// Every runtime contract check (requires, ensures, loop and type
// invariants, aspect contracts) is built here.  A `forall`/`exists` cannot be
// evaluated at runtime, and approximating the quantifier itself as `true` is
// only sound in a positive position: `not exists ...` became `false` and
// failed every call (#7228).  So the clause is split into its top-level
// `and` conjuncts and each conjunct that contains a quantifier is dropped;
// the rest is still checked.  `runtimeQuantifierWarnings` reports W0002 for
// each dropped quantifier.
func mkAssertCall(cond: in Expr, message: in String, sp: in Span): Statement {
  val callee = mkPath("assert", sp)
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = runtimeCheckableConjuncts(cond, sp)))
  args.add(CAPositional(expr = mkExpr(ELiteral(lit = LString(text = message)), sp)))
  val call = mkExpr(ECall(fn = callee, args = args), sp)
  mkStmt(SExpr(expr = call), sp)
}

func runtimeCheckableConjuncts(cond: in Expr, sp: in Span): Expr {
  if not exprHasQuantifier(cond) {
    return cond
  }
  val parts: List[Expr] = newList()
  collectConjuncts(cond, parts)
  var kept: Option[Expr] = None
  var i = 0
  while i < parts.count {
    val part = parts[i]
    if not exprHasQuantifier(part) {
      kept = match kept {
        case None -> Some(value = part)
        case Some(acc) -> Some(value = mkExpr(EBinop(op = BAnd, lhs = acc, rhs = part), part.span))
      }
    }
    i = i + 1
  }
  match kept {
    case Some(e) -> e
    case None -> mkExpr(ELiteral(lit = LBool(value = true)), sp)
  }
}

func collectConjuncts(e: in Expr, acc: in List[Expr]): Unit {
  match e.kind {
    case EBinop(op, l, r) -> match op {
      case BAnd -> {
        collectConjuncts(l, acc)
        collectConjuncts(r, acc)
      }
      case _ -> acc.add(e)
    }
    case EParen(inner) -> collectConjuncts(inner, acc)
    case _ -> acc.add(e)
  }
}

// `let <name>: <ty> = <init>` for a synthetic `__lyric_result_<n>`.
func mkResultBinding(name: in String, ty: in Option[TypeExpr], init: in Expr, sp: in Span): Statement {
  mkStmt(SLocal(binding = LBLet(name = name, ty = ty, init = init)), sp)
}

// The annotation for a `__lyric_result_<n>` binding in a function returning
// `ret`.  A range refinement annotates with its underlying type: the
// refinement is already checked by the `ensures:` that `returnRangeChecks`
// adds.  `Self` is left to inference: it is not a type a local binding can
// name on every backend, and `Unit`/`Never` returns bind no result.
func resultBindingType(ret: in Option[TypeExpr]): Option[TypeExpr] {
  val noTy: Option[TypeExpr] = None
  match ret {
    case None -> noTy
    case Some(te) -> match te.kind {
      case TParen(inner) -> resultBindingType(Some(value = inner))
      case TRefined(underlying, _) -> Some(
        value = TypeExpr(
          kind = TRef(path = underlying),
          span = te.span
        )
      )
      case TUnit -> noTy
      case TNever -> noTy
      case TError -> noTy
      case _ -> if typeMentionsSelf(te) { noTy } else { Some(value = te) }
    }
  }
}

func typeMentionsSelf(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TGenericApp(_, args) -> {
      for a in args {
        match a {
          case TAType(t) -> if typeMentionsSelf(t) { return true }
          case _ -> ()
        }
      }
      false
    }
    case TArray(_, element) -> typeMentionsSelf(element)
    case TSlice(element) -> typeMentionsSelf(element)
    case TTuple(types) -> {
      for t in types {
        if typeMentionsSelf(t) {
          return true
        }
      }
      false
    }
    case TNullable(inner) -> typeMentionsSelf(inner)
    case TFunction(ps, r) -> {
      for p in ps {
        if typeMentionsSelf(p) {
          return true
        }
      }
      typeMentionsSelf(r)
    }
    case TParen(inner) -> typeMentionsSelf(inner)
    case _ -> false
  }
}

// `let <name> = <init>` with type inferred.
func mkLetBinding(name: in String, init: in Expr, sp: in Span): Statement {
  // The `ty` field MUST be bound through an explicitly-typed `None` local.
  // A bare `LBLet(..., ty = None, ...)` hits the #1451 cross-package
  // generic-arg widening bug when the stage-0 F# compiler builds this
  // package: the fresh `None` widens to `Option[obj]` with a stale generic
  // arg, so the value reaching the MSIL codegen's `match binding.ty` can't
  // dispatch — `annoTy` resolves to null and `annoTy != MObject` NREs in
  // `lowerStmtMsil`'s LBLet arm (#1871).  Pinning the static type here emits
  // a proper `Option[TypeExpr].None`.
  val noTy: Option[TypeExpr] = None
  val binding = LBLet(name = name, ty = noTy, init = init)
  mkStmt(SLocal(binding = binding), sp)
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. `result` substitution.
//
//     `substResult(e, name)` returns a structural copy of `e` with every
//     `EResult` leaf rewritten to `EPath([name])`.  Identity-preserving
//     for the rest of the tree (we still allocate fresh records, but
//     each leaf retains its original `Span`).
// ─────────────────────────────────────────────────────────────────────────────
func substResult(e: in Expr, name: in String, renames: in Map[String, String]): Expr {
  match e.kind {
    case EResult -> if name == "" { e } else { mkPath(name, e.span) }
    case ELiteral(_) -> e
    case EPath(p) -> renamePath(e, p, renames)
    // `self` is renamed where the caller binds the value under another name (a construction checker, #10442).
    case ESelf -> match mapGet(renames, "self") { case Some(n) -> mkPath(n, e.span); case None -> e }
    case EError -> e
    case EParen(inner) -> mkExpr(EParen(inner = substResult(inner, name, renames)), e.span)
    case ETuple(exprs) -> {
      val outs: List[Expr] = newList()
      var i = 0
      while i < exprs.count {
        outs.add(substResult(exprs[i], name, renames))
        i = i + 1
      }
      mkExpr(ETuple(exprs = outs), e.span)
    }
    case EList(exprs) -> {
      val outs: List[Expr] = newList()
      var i = 0
      while i < exprs.count {
        outs.add(substResult(exprs[i], name, renames))
        i = i + 1
      }
      mkExpr(EList(exprs = outs), e.span)
    }
    case EIf(cond, thenBranch, elseOpt, thenForm) -> {
      val newElse: Option[ExprOrBlock] = match elseOpt {
        case Some(eb) -> Some(value = substResultEob(eb, name, renames))
        case None -> None
      }
      mkExpr(
        EIf(
          cond = substResult(cond, name, renames),
          thenBranch = substResultEob(thenBranch, name, renames),
          elseBranch = newElse,
          thenForm = thenForm
        ),
        e.span
      )
    }
    case EMatch(scrutinee, arms) -> {
      val newArms: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        val armRenames = withoutNames(renames, patternBoundNames(arm.pattern))
        val newGuard: Option[Expr] = match arm.guard {
          case Some(g) -> Some(value = substResult(g, name, armRenames))
          case None -> None
        }
        newArms.add(
          MatchArm(
            pattern = arm.pattern,
            guard = newGuard,
            body = substResultEob(arm.body, name, armRenames),
            span = arm.span
          )
        )
        i = i + 1
      }
      mkExpr(EMatch(scrutinee = substResult(scrutinee, name, renames), arms = newArms), e.span)
    }
    case EAwait(inner) -> mkExpr(EAwait(inner = substResult(inner, name, renames)), e.span)
    case EYield(inner) -> mkExpr(EYield(inner = substResult(inner, name, renames)), e.span)
    case ESpawn(inner) -> mkExpr(ESpawn(inner = substResult(inner, name, renames)), e.span)
    case ETry(inner) -> mkExpr(ETry(inner = substResult(inner, name, renames)), e.span)
    case EOld(inner) -> mkExpr(EOld(inner = substResult(inner, name, renames)), e.span)
    case EForall(binders, whereOpt, body, bf) -> {
      val qRenames = withoutNames(renames, propertyBinderNames(binders))
      val newWhere: Option[Expr] = match whereOpt {
        case Some(w) -> Some(value = substResult(w, name, qRenames))
        case None -> None
      }
      mkExpr(
        EForall(binders = binders, whereExpr = newWhere, body = substResult(body, name, qRenames), bodyForm = bf),
        e.span
      )
    }
    case EExists(binders, whereOpt, body, bf) -> {
      val qRenames = withoutNames(renames, propertyBinderNames(binders))
      val newWhere: Option[Expr] = match whereOpt {
        case Some(w) -> Some(value = substResult(w, name, qRenames))
        case None -> None
      }
      mkExpr(
        EExists(binders = binders, whereExpr = newWhere, body = substResult(body, name, qRenames), bodyForm = bf),
        e.span
      )
    }
    case ELambda(params, body) -> mkExpr(
      ELambda(
        lambdaParams = params,
        body = substResultBlock(
          body,
          name,
          withoutNames(renames, lambdaParamNames(params))
        )
      ),
      e.span
    )
    case ECall(fn, args) -> {
      val newArgs: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(n, v, sp) -> newArgs.add(CANamed(name = n, value = substResult(v, name, renames), span = sp))
          case CAPositional(v) -> newArgs.add(CAPositional(expr = substResult(v, name, renames)))
        }
        i = i + 1
      }
      mkExpr(ECall(fn = substResult(fn, name, renames), args = newArgs), e.span)
    }
    case ETypeApp(fn, ts) -> mkExpr(ETypeApp(fn = substResult(fn, name, renames), args = ts), e.span)
    case EIndex(recv, indices) -> {
      val newIdx: List[Expr] = newList()
      var i = 0
      while i < indices.count {
        newIdx.add(substResult(indices[i], name, renames))
        i = i + 1
      }
      mkExpr(EIndex(receiver = substResult(recv, name, renames), indices = newIdx), e.span)
    }
    case EMember(recv, mname) -> mkExpr(
      EMember(receiver = substResult(recv, name, renames), memberName = mname),
      e.span
    )
    case EPropagate(inner) -> mkExpr(EPropagate(inner = substResult(inner, name, renames)), e.span)
    case EPrefix(op, x) -> mkExpr(EPrefix(op = op, operand = substResult(x, name, renames)), e.span)
    case EBinop(op, l, r) -> mkExpr(
      EBinop(op = op, lhs = substResult(l, name, renames), rhs = substResult(r, name, renames)),
      e.span
    )
    case ERange(bound) -> mkExpr(ERange(bound = substResultRange(bound, name, renames)), e.span)
    case EAssign(t, op, v) -> mkExpr(
      EAssign(
        target = substResult(t, name, renames),
        op = op,
        value = substResult(v, name, renames)
      ),
      e.span
    )
    case EBlock(blk) -> mkExpr(EBlock(block = substResultBlock(blk, name, renames)), e.span)
    case EUnsafe(blk) -> mkExpr(EUnsafe(block = substResultBlock(blk, name, renames)), e.span)
    case EInterpolated(segs) -> {
      val outs: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISText(t, sp) -> outs.add(ISText(text = t, span = sp))
          case ISExpr(x) -> outs.add(ISExpr(expr = substResult(x, name, renames)))
        }
        i = i + 1
      }
      mkExpr(EInterpolated(segments = outs), e.span)
    }
  }
}

// Rename a single-segment path per `renames` (interface-parameter name ->
// implementing method's parameter name, used when an impl method inherits
// its interface method's contract clauses).  Multi-segment paths are
// qualified references and never name a parameter.
func renamePath(e: in Expr, p: in ModulePath, renames: in Map[String, String]): Expr {
  if p.segments.count != 1 {
    return e
  }
  match mapGet(renames, p.segments[0]) {
    // A dotted target (`__lyric_value.f`, used by the invariant checkers) becomes a
    // member-access chain, not a single path segment.
    case Some(target) -> {
      val parts = Str.split(target, ".")
      var acc = mkPath(parts[0], e.span)
      var i = 1
      while i < parts.length {
        acc = mkExpr(EMember(receiver = acc, memberName = parts[i]), e.span)
        i = i + 1
      }
      acc
    }
    case None -> e
  }
}

func withoutNames(renames: in Map[String, String], names: in List[String]): Map[String, String] {
  var hit = false
  var i = 0
  while i < names.count {
    if renames.containsKey(names[i]) {
      hit = true
    }
    i = i + 1
  }
  if not hit {
    return renames
  }
  val acc: Map[String, String] = newMap()
  val keys = mapKeys(renames)
  var k = 0
  while k < keys.count {
    if not names.contains(keys[k]) {
      match mapGet(renames, keys[k]) {
        case Some(v) -> acc.add(keys[k], v)
        case None -> ()
      }
    }
    k = k + 1
  }
  acc
}

func lambdaParamNames(ps: in List[LambdaParam]): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < ps.count {
    acc.add(ps[i].name)
    i = i + 1
  }
  acc
}

func propertyBinderNames(bs: in List[PropertyBinder]): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < bs.count {
    acc.add(bs[i].name)
    i = i + 1
  }
  acc
}

func localBindingNames(b: in LocalBinding): List[String] {
  match b {
    case LBVal(pat, _, _) -> patternBoundNames(pat)
    case LBLet(n, _, _) -> {
      val acc: List[String] = newList()
      acc.add(n)
      acc
    }
    case LBVar(n, _, _) -> {
      val acc: List[String] = newList()
      acc.add(n)
      acc
    }
  }
}

func patternBoundNames(pat: in Pattern): List[String] {
  val acc: List[String] = newList()
  collectPatternNames(pat, acc)
  acc
}

func collectPatternNames(pat: in Pattern, acc: in List[String]): Unit {
  match pat.kind {
    case PBinding(n, innerOpt) -> {
      acc.add(n)
      match innerOpt {
        case Some(inner) -> collectPatternNames(inner, acc)
        case None -> ()
      }
    }
    case PConstructor(_, args) -> {
      var i = 0
      while i < args.count {
        collectPatternNames(args[i], acc)
        i = i + 1
      }
    }
    case PRecord(_, fields, _) -> {
      var i = 0
      while i < fields.count {
        match fields[i] {
          case RPFNamed(_, p, _) -> collectPatternNames(p, acc)
          case RPFShort(n, _) -> acc.add(n)
        }
        i = i + 1
      }
    }
    case PTuple(ps) -> {
      var i = 0
      while i < ps.count {
        collectPatternNames(ps[i], acc)
        i = i + 1
      }
    }
    case PParen(inner) -> collectPatternNames(inner, acc)
    case PTypeTest(inner, _) -> collectPatternNames(inner, acc)
    case POr(ps) -> {
      if ps.count > 0 {
        collectPatternNames(ps[0], acc)
      }
    }
    case _ -> ()
  }
}

func substResultEob(eob: in ExprOrBlock, name: in String, renames: in Map[String, String]): ExprOrBlock {
  match eob {
    case EOBExpr(x) -> EOBExpr(expr = substResult(x, name, renames))
    case EOBBlock(blk) -> EOBBlock(block = substResultBlock(blk, name, renames))
  }
}

func substResultBlock(blk: in Block, name: in String, renames: in Map[String, String]): Block {
  val outs: List[Statement] = newList()
  var scopeRenames = renames
  var i = 0
  while i < blk.statements.count {
    val st = blk.statements[i]
    outs.add(substResultStmt(st, name, scopeRenames))
    // A local binding shadows a renamed parameter for the rest of the block.
    match st.kind {
      case SLocal(binding) -> {
        scopeRenames = withoutNames(scopeRenames, localBindingNames(binding))
      }
      case _ -> ()
    }
    i = i + 1
  }
  Block(statements = outs, span = blk.span)
}

func substResultStmt(s: in Statement, name: in String, renames: in Map[String, String]): Statement {
  match s.kind {
    case SLocal(binding) -> mkStmt(SLocal(binding = substResultBinding(binding, name, renames)), s.span)
    case SAssign(t, op, v) -> mkStmt(
      SAssign(
        target = substResult(t, name, renames),
        op = op,
        value = substResult(v, name, renames)
      ),
      s.span
    )
    case SReturn(valOpt) -> {
      val newVal: Option[Expr] = match valOpt {
        case Some(v) -> Some(value = substResult(v, name, renames))
        case None -> None
      }
      mkStmt(SReturn(value = newVal), s.span)
    }
    case SBreak(_) -> s
    case SContinue(_) -> s
    case SThrow(x) -> mkStmt(SThrow(expr = substResult(x, name, renames)), s.span)
    case STry(body, catches, finally_) -> {
      val newCatches: List[CatchClause] = newList()
      var i = 0
      while i < catches.count {
        val c = catches[i]
        newCatches.add(
          CatchClause(
            typeName = c.typeName,
            bindName = c.bindName,
            body = substResultBlock(c.body, name, renames),
            span = c.span
          )
        )
        i = i + 1
      }
      val newFinally = match finally_ { case None -> None; case Some(fb) -> Some(substResultBlock(fb, name, renames)) }
      mkStmt(STry(body = substResultBlock(body, name, renames), catches = newCatches, finally_ = newFinally), s.span)
    }
    case SDefer(body) -> mkStmt(SDefer(body = substResultBlock(body, name, renames)), s.span)
    case SScope(label, body) -> mkStmt(SScope(binding = label, body = substResultBlock(body, name, renames)), s.span)
    case SFor(label, pat, iter, body) -> mkStmt(
      SFor(
        label = label,
        pat = pat,
        iter = substResult(iter, name, renames),
        body = substResultBlock(body, name, renames)
      ),
      s.span
    )
    case SWhile(label, cond, body) -> mkStmt(
      SWhile(
        label = label,
        cond = substResult(cond, name, renames),
        body = substResultBlock(body, name, renames)
      ),
      s.span
    )
    case SLoop(label, body) -> mkStmt(SLoop(label = label, body = substResultBlock(body, name, renames)), s.span)
    case SInvariant(x) -> mkStmt(SInvariant(expr = substResult(x, name, renames)), s.span)
    case SExpr(x) -> mkStmt(SExpr(expr = substResult(x, name, renames)), s.span)
    case SRule(l, r) -> mkStmt(SRule(lhs = substResult(l, name, renames), rhs = substResult(r, name, renames)), s.span)
    case SItem(_) -> s
  }
}

func substResultBinding(b: in LocalBinding, name: in String, renames: in Map[String, String]): LocalBinding {
  match b {
    case LBVal(pat, ty, init) -> LBVal(pat = pat, ty = ty, init = substResult(init, name, renames))
    case LBLet(n, ty, init) -> LBLet(name = n, ty = ty, init = substResult(init, name, renames))
    case LBVar(n, ty, initOpt) -> {
      val newInit: Option[Expr] = match initOpt {
        case Some(x) -> Some(value = substResult(x, name, renames))
        case None -> None
      }
      LBVar(name = n, ty = ty, init = newInit)
    }
  }
}

func substResultRange(b: in RangeBound, name: in String, renames: in Map[String, String]): RangeBound {
  match b {
    case RBClosed(lo, hi) -> RBClosed(lo = substResult(lo, name, renames), hi = substResult(hi, name, renames))
    case RBHalfOpen(lo, hi, bareDotDot) -> RBHalfOpen(
      lo = substResult(lo, name, renames),
      hi = substResult(hi, name, renames),
      bareDotDot = bareDotDot
    )
    case RBLowerOpen(hi) -> RBLowerOpen(hi = substResult(hi, name, renames))
    case RBUpperOpen(lo) -> RBUpperOpen(lo = substResult(lo, name, renames))
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4b. EOld collection and replacement.
//
//     `old(e)` in an `ensures:` clause captures the value of expression `e`
//     at function entry (the pre-state).  The elaborator materialises each
//     `EOld(inner)` as a synthetic `let __old_N = inner` binding prepended
//     to the function body before requires asserts, then rewrites the ensures
//     expressions to replace `EOld(inner)` with `EPath("__old_N")`.
//
//     Collection and replacement traverse ensures expressions in the same
//     depth-first left-to-right order so counter values stay in sync.
//     `EOld` is treated as a leaf in both passes (no recursion into `inner`).
// ─────────────────────────────────────────────────────────────────────────────
func freshOldName(n: in Int): String {
  "__old_" + toString(n)
}

func collectOldExpr(e: in Expr, acc: in List[Expr]) {
  match e.kind {
    case EOld(inner) -> acc.add(inner)
    case ELiteral(_) -> ()
    case EPath(_) -> ()
    case ESelf -> ()
    case EResult -> ()
    case EError -> ()
    case ERange(bound) -> collectOldExprRange(bound, acc)
    case EParen(inner) -> collectOldExpr(inner, acc)
    case ETuple(exprs) -> collectOldExprList(exprs, acc)
    case EList(exprs) -> collectOldExprList(exprs, acc)
    case EIf(cond, thenBranch, elseOpt, _) -> {
      collectOldExpr(cond, acc)
      collectOldExprEob(thenBranch, acc)
      match elseOpt {
        case Some(eb) -> collectOldExprEob(eb, acc)
        case None -> ()
      }
    }
    case EMatch(scrutinee, arms) -> {
      collectOldExpr(scrutinee, acc)
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> collectOldExpr(g, acc)
          case None -> ()
        }
        collectOldExprEob(arms[i].body, acc)
        i = i + 1
      }
    }
    case ECall(fn, args) -> {
      collectOldExpr(fn, acc)
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(v) -> collectOldExpr(v, acc)
          case CANamed(_, v, _) -> collectOldExpr(v, acc)
        }
        i = i + 1
      }
    }
    case ETypeApp(fn, _) -> collectOldExpr(fn, acc)
    case EIndex(recv, indices) -> {
      collectOldExpr(recv, acc)
      collectOldExprList(indices, acc)
    }
    case EMember(recv, _) -> collectOldExpr(recv, acc)
    case EBinop(_, l, r) -> {
      collectOldExpr(l, acc)
      collectOldExpr(r, acc)
    }
    case EPrefix(_, x) -> collectOldExpr(x, acc)
    case EPropagate(inner) -> collectOldExpr(inner, acc)
    case EAwait(inner) -> collectOldExpr(inner, acc)
    case EYield(inner) -> collectOldExpr(inner, acc)
    case ESpawn(inner) -> collectOldExpr(inner, acc)
    case ETry(inner) -> collectOldExpr(inner, acc)
    case EForall(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> collectOldExpr(w, acc)
        case None -> ()
      }
      collectOldExpr(body, acc)
    }
    case EExists(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> collectOldExpr(w, acc)
        case None -> ()
      }
      collectOldExpr(body, acc)
    }
    case ELambda(_, body) -> collectOldExprBlock(body, acc)
    case EAssign(t, _, v) -> {
      collectOldExpr(t, acc)
      collectOldExpr(v, acc)
    }
    case EBlock(blk) -> collectOldExprBlock(blk, acc)
    case EUnsafe(blk) -> collectOldExprBlock(blk, acc)
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(x) -> collectOldExpr(x, acc)
          case ISText(_, _) -> ()
        }
        i = i + 1
      }
    }
  }
}

func collectOldExprList(exprs: in List[Expr], acc: in List[Expr]) {
  var i = 0
  while i < exprs.count {
    collectOldExpr(exprs[i], acc)
    i = i + 1
  }
}

func collectOldExprRange(b: in RangeBound, acc: in List[Expr]) {
  match b {
    case RBClosed(lo, hi) -> {
      collectOldExpr(lo, acc)
      collectOldExpr(hi, acc)
    }
    case RBHalfOpen(lo, hi, _) -> {
      collectOldExpr(lo, acc)
      collectOldExpr(hi, acc)
    }
    case RBLowerOpen(hi) -> collectOldExpr(hi, acc)
    case RBUpperOpen(lo) -> collectOldExpr(lo, acc)
  }
}

func collectOldExprEob(eob: in ExprOrBlock, acc: in List[Expr]) {
  match eob {
    case EOBExpr(e) -> collectOldExpr(e, acc)
    case EOBBlock(blk) -> collectOldExprBlock(blk, acc)
  }
}

func collectOldExprBlock(blk: in Block, acc: in List[Expr]) {
  var i = 0
  while i < blk.statements.count {
    collectOldExprStmt(blk.statements[i], acc)
    i = i + 1
  }
}

func collectOldExprStmt(s: in Statement, acc: in List[Expr]) {
  match s.kind {
    case SReturn(opt) -> {
      match opt {
        case Some(e) -> collectOldExpr(e, acc)
        case None -> ()
      }
    }
    case SExpr(e) -> collectOldExpr(e, acc)
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> collectOldExpr(init, acc)
        case LBLet(_, _, init) -> collectOldExpr(init, acc)
        case LBVar(_, _, optInit) -> {
          match optInit {
            case Some(init) -> collectOldExpr(init, acc)
            case None -> ()
          }
        }
      }
    }
    case SAssign(t, _, v) -> {
      collectOldExpr(t, acc)
      collectOldExpr(v, acc)
    }
    case SFor(_, _, iter, body) -> {
      collectOldExpr(iter, acc)
      collectOldExprBlock(body, acc)
    }
    case SWhile(_, cond, body) -> {
      collectOldExpr(cond, acc)
      collectOldExprBlock(body, acc)
    }
    case SLoop(_, body) -> collectOldExprBlock(body, acc)
    case SInvariant(x) -> collectOldExpr(x, acc)
    case SRule(l, r) -> {
      collectOldExpr(l, acc)
      collectOldExpr(r, acc)
    }
    case _ -> ()
  }
}

// Replace each `EOld` node in `e` with `EPath("__old_N")` (same traversal
// order as `collectOldExpr`), incrementing `counter.next` each time.
func replaceOldExpr(e: in Expr, counter: inout RenameCounter): Expr {
  match e.kind {
    case EOld(_) -> {
      val n = counter.next
      counter.next = n + 1
      mkPath(freshOldName(n), e.span)
    }
    case ELiteral(_) -> e
    case EPath(_) -> e
    case ESelf -> e
    case EResult -> e
    case EError -> e
    case EParen(inner) -> mkExpr(EParen(inner = replaceOldExpr(inner, counter)), e.span)
    case ETuple(exprs) -> {
      val outs: List[Expr] = newList()
      var i = 0
      while i < exprs.count {
        outs.add(replaceOldExpr(exprs[i], counter))
        i = i + 1
      }
      mkExpr(ETuple(exprs = outs), e.span)
    }
    case EList(exprs) -> {
      val outs: List[Expr] = newList()
      var i = 0
      while i < exprs.count {
        outs.add(replaceOldExpr(exprs[i], counter))
        i = i + 1
      }
      mkExpr(EList(exprs = outs), e.span)
    }
    case EIf(cond, thenBranch, elseOpt, thenForm) -> {
      val newElse: Option[ExprOrBlock] = match elseOpt {
        case Some(eb) -> Some(value = replaceOldExprEob(eb, counter))
        case None -> None
      }
      mkExpr(
        EIf(
          cond = replaceOldExpr(cond, counter),
          thenBranch = replaceOldExprEob(thenBranch, counter),
          elseBranch = newElse,
          thenForm = thenForm
        ),
        e.span
      )
    }
    case EMatch(scrutinee, arms) -> {
      val newArms: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        val newGuard: Option[Expr] = match arm.guard {
          case Some(g) -> Some(value = replaceOldExpr(g, counter))
          case None -> None
        }
        newArms.add(
          MatchArm(pattern = arm.pattern, guard = newGuard, body = replaceOldExprEob(arm.body, counter), span = arm.span)
        )
        i = i + 1
      }
      mkExpr(EMatch(scrutinee = replaceOldExpr(scrutinee, counter), arms = newArms), e.span)
    }
    case EAwait(inner) -> mkExpr(EAwait(inner = replaceOldExpr(inner, counter)), e.span)
    case EYield(inner) -> mkExpr(EYield(inner = replaceOldExpr(inner, counter)), e.span)
    case ESpawn(inner) -> mkExpr(ESpawn(inner = replaceOldExpr(inner, counter)), e.span)
    case ETry(inner) -> mkExpr(ETry(inner = replaceOldExpr(inner, counter)), e.span)
    case EForall(binders, whereOpt, body, bf) -> {
      val newWhere: Option[Expr] = match whereOpt {
        case Some(w) -> Some(value = replaceOldExpr(w, counter))
        case None -> None
      }
      mkExpr(EForall(binders = binders, whereExpr = newWhere, body = replaceOldExpr(body, counter), bodyForm = bf), e.span)
    }
    case EExists(binders, whereOpt, body, bf) -> {
      val newWhere: Option[Expr] = match whereOpt {
        case Some(w) -> Some(value = replaceOldExpr(w, counter))
        case None -> None
      }
      mkExpr(EExists(binders = binders, whereExpr = newWhere, body = replaceOldExpr(body, counter), bodyForm = bf), e.span)
    }
    case ELambda(params, body) -> {
      mkExpr(ELambda(lambdaParams = params, body = replaceOldExprBlock(body, counter)), e.span)
    }
    case ECall(fn, args) -> {
      val newArgs: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(n, v, sp) -> newArgs.add(CANamed(name = n, value = replaceOldExpr(v, counter), span = sp))
          case CAPositional(v) -> newArgs.add(CAPositional(expr = replaceOldExpr(v, counter)))
        }
        i = i + 1
      }
      mkExpr(ECall(fn = replaceOldExpr(fn, counter), args = newArgs), e.span)
    }
    case ETypeApp(fn, ts) -> mkExpr(ETypeApp(fn = replaceOldExpr(fn, counter), args = ts), e.span)
    case EIndex(recv, indices) -> {
      val newIdx: List[Expr] = newList()
      var i = 0
      while i < indices.count {
        newIdx.add(replaceOldExpr(indices[i], counter))
        i = i + 1
      }
      mkExpr(EIndex(receiver = replaceOldExpr(recv, counter), indices = newIdx), e.span)
    }
    case EMember(recv, mname) -> mkExpr(EMember(receiver = replaceOldExpr(recv, counter), memberName = mname), e.span)
    case EPropagate(inner) -> mkExpr(EPropagate(inner = replaceOldExpr(inner, counter)), e.span)
    case EPrefix(op, x) -> mkExpr(EPrefix(op = op, operand = replaceOldExpr(x, counter)), e.span)
    case EBinop(op, l, r) -> {
      mkExpr(EBinop(op = op, lhs = replaceOldExpr(l, counter), rhs = replaceOldExpr(r, counter)), e.span)
    }
    case ERange(bound) -> mkExpr(ERange(bound = replaceOldExprRange(bound, counter)), e.span)
    case EAssign(t, op, v) -> {
      mkExpr(EAssign(target = replaceOldExpr(t, counter), op = op, value = replaceOldExpr(v, counter)), e.span)
    }
    case EBlock(blk) -> mkExpr(EBlock(block = replaceOldExprBlock(blk, counter)), e.span)
    case EUnsafe(blk) -> mkExpr(EUnsafe(block = replaceOldExprBlock(blk, counter)), e.span)
    case EInterpolated(segs) -> {
      val outs: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISText(t, sp) -> outs.add(ISText(text = t, span = sp))
          case ISExpr(x) -> outs.add(ISExpr(expr = replaceOldExpr(x, counter)))
        }
        i = i + 1
      }
      mkExpr(EInterpolated(segments = outs), e.span)
    }
  }
}

func replaceOldExprEob(eob: in ExprOrBlock, counter: inout RenameCounter): ExprOrBlock {
  match eob {
    case EOBExpr(x) -> EOBExpr(expr = replaceOldExpr(x, counter))
    case EOBBlock(blk) -> EOBBlock(block = replaceOldExprBlock(blk, counter))
  }
}

func replaceOldExprBlock(blk: in Block, counter: inout RenameCounter): Block {
  val outs: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    outs.add(replaceOldExprStmt(blk.statements[i], counter))
    i = i + 1
  }
  Block(statements = outs, span = blk.span)
}

func replaceOldExprRange(b: in RangeBound, counter: inout RenameCounter): RangeBound {
  match b {
    case RBClosed(lo, hi) -> RBClosed(lo = replaceOldExpr(lo, counter), hi = replaceOldExpr(hi, counter))
    case RBHalfOpen(lo, hi, bareDotDot) -> RBHalfOpen(
      lo = replaceOldExpr(lo, counter),
      hi = replaceOldExpr(hi, counter),
      bareDotDot = bareDotDot
    )
    case RBLowerOpen(hi) -> RBLowerOpen(hi = replaceOldExpr(hi, counter))
    case RBUpperOpen(lo) -> RBUpperOpen(lo = replaceOldExpr(lo, counter))
  }
}

func replaceOldExprStmt(s: in Statement, counter: inout RenameCounter): Statement {
  match s.kind {
    case SReturn(opt) -> {
      match opt {
        case Some(v) -> mkStmt(SReturn(value = Some(value = replaceOldExpr(v, counter))), s.span)
        case None -> s
      }
    }
    case SLocal(binding) -> mkStmt(SLocal(binding = replaceOldExprBinding(binding, counter)), s.span)
    case SAssign(t, op, v) -> {
      mkStmt(SAssign(target = replaceOldExpr(t, counter), op = op, value = replaceOldExpr(v, counter)), s.span)
    }
    case SFor(label, pat, iter, body) -> {
      mkStmt(
        SFor(label = label, pat = pat, iter = replaceOldExpr(iter, counter), body = replaceOldExprBlock(body, counter)),
        s.span
      )
    }
    case SWhile(label, cond, body) -> {
      mkStmt(SWhile(label = label, cond = replaceOldExpr(cond, counter), body = replaceOldExprBlock(body, counter)), s.span)
    }
    case SLoop(label, body) -> mkStmt(SLoop(label = label, body = replaceOldExprBlock(body, counter)), s.span)
    case SInvariant(x) -> mkStmt(SInvariant(expr = replaceOldExpr(x, counter)), s.span)
    case SExpr(x) -> mkStmt(SExpr(expr = replaceOldExpr(x, counter)), s.span)
    case SRule(l, r) -> {
      mkStmt(SRule(lhs = replaceOldExpr(l, counter), rhs = replaceOldExpr(r, counter)), s.span)
    }
    case _ -> s
  }
}

func replaceOldExprBinding(b: in LocalBinding, counter: inout RenameCounter): LocalBinding {
  match b {
    case LBVal(pat, ty, init) -> LBVal(pat = pat, ty = ty, init = replaceOldExpr(init, counter))
    case LBLet(n, ty, init) -> LBLet(name = n, ty = ty, init = replaceOldExpr(init, counter))
    case LBVar(n, ty, initOpt) -> {
      val newInit: Option[Expr] = match initOpt {
        case Some(x) -> Some(value = replaceOldExpr(x, counter))
        case None -> None
      }
      LBVar(name = n, ty = ty, init = newInit)
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Function-body elaboration.
//
//     `elaborateFunctionBody` produces a transformed `Block` with:
//       0. `let __old_N = expr` snapshot bindings for each `old()` in ensures,
//          prepended at function entry before requires asserts;
//       1. one `assert(req)` statement per `CCRequires` clause, prepended
//          in source order;
//       2. each top-level `SReturn(Some(e))` rewritten to
//          `let __lyric_result_<n> = e; <ensures asserts>; return
//          __lyric_result_<n>`;
//       3. each top-level `SReturn(None)` rewritten to `<ensures
//          asserts>; return`;
//       4. the trailing `SExpr(e)` (implicit fall-off) rewritten to
//          `let __lyric_result_<n> = e; <ensures asserts>;
//          __lyric_result_<n>`.
//
//     The clauses in `contracts` are scanned once into separate
//     `requires` / `ensures` lists; non-`requires` / non-`ensures`
//     clauses (`when:` / `decreases:` / `raises:`) are ignored —
//     these aren't run-time-checked by the bootstrap either.
// ─────────────────────────────────────────────────────────────────────────────
// `PreconditionViolated: Std.String.repeat requires count >= 0` — the kind,
// the owning function and the clause text as the formatter renders it.
func violationMessage(kind: in String, owner: in String, keyword: in String, e: in Expr): String {
  kind + ": " + owner + " " + keyword + " " + Fmt.exprInline(0, e)
}

func collectRequires(contracts: in List[ContractClause], owner: in String): List[SpannedExpr] {
  val xs: List[SpannedExpr] = newList()
  var i = 0
  while i < contracts.count {
    match contracts[i] {
      case CCRequires(e, sp) -> xs.add(
        SpannedExpr(
          expr = e,
          span = sp,
          message = violationMessage("PreconditionViolated", owner, "requires", e)
        )
      )
      case _ -> {
      }
    }
    i = i + 1
  }
  xs
}

func collectEnsures(contracts: in List[ContractClause], owner: in String): List[SpannedExpr] {
  val xs: List[SpannedExpr] = newList()
  var i = 0
  while i < contracts.count {
    match contracts[i] {
      case CCEnsures(e, sp) -> xs.add(
        SpannedExpr(
          expr = e,
          span = sp,
          message = violationMessage("PostconditionViolated", owner, "ensures", e)
        )
      )
      case _ -> {
      }
    }
    i = i + 1
  }
  xs
}

// Append `assert(<ensures with result -> name>)` statements for every
// ensures clause to `acc`, each anchored at its own clause's span.
//
// No `sp` parameter: this used to take the enclosing `return` statement's
// span and stamp it on every assert, so a failing `ensures:` reported the
// return site rather than the clause (docs/63 band B1).
//
// User-level ensures: clauses are filtered out at collection time when
// contractsEnabled is false (docs/63 Q-BP-009, #7649); system-level
// checks (return-range, protected-type invariants) always appear here.
func appendEnsuresAsserts(acc: in List[Statement], ensuresExprs: in List[SpannedExpr], resultName: in String): Unit {
  if ensuresExprs.count == 0 {
    return
  }
  var i = 0
  while i < ensuresExprs.count {
    val ec = ensuresExprs[i]
    val cond = substResult(ec.expr, resultName, newMap())
    acc.add(mkAssertCall(cond, ec.message, ec.span))
    i = i + 1
  }
}

// Variant for `SReturn(None)` and other no-result paths: ensures
// clauses are inserted with `result` substituted by `()` if any clause
// references EResult.  This prevents dangling EResult nodes from reaching
// codegen when the type-checker does not reject `ensures: result == …`
// on a Unit-returning function.  Clauses that do not reference result
// are emitted directly without extra bindings.
// `sp` is retained here, unlike `appendEnsuresAsserts`: it anchors the
// synthetic `__lyric_result_unit` binding, which genuinely belongs to the
// return site rather than to any one clause.  The asserts themselves are
// anchored per clause.
//
// User-level ensures: clauses are filtered out at collection time when
// contractsEnabled is false (docs/63 Q-BP-009, #7649); system-level
// checks (return-range, protected-type invariants) always appear here.
func appendEnsuresAssertsNoResult(acc: in List[Statement], ensuresExprs: in List[SpannedExpr], sp: in Span): Unit {
  if ensuresExprs.count == 0 {
    return
  }
  val needUnit = anyHaveResultSpanned(ensuresExprs)
  val dummyName = "__lyric_result_unit"
  if needUnit {
    acc.add(mkLetBinding(dummyName, mkUnit(sp), sp))
  }
  var i = 0
  while i < ensuresExprs.count {
    val ec = ensuresExprs[i]
    val cond = if needUnit { substResult(ec.expr, dummyName, newMap()) } else { ec.expr }
    acc.add(mkAssertCall(cond, ec.message, ec.span))
    i = i + 1
  }
}

// Rewrite a top-level `SReturn(Some(e))` into:
//   let __lyric_result_<n> = e
//   <ensures asserts>
//   return __lyric_result_<n>
func rewriteReturnSome(
  e: in Expr,
  ensuresExprs: in List[SpannedExpr],
  counter: inout RenameCounter,
  sp: in Span,
  acc: in List[Statement],
): Unit {
  if ensuresExprs.count == 0 {
    acc.add(mkStmt(SReturn(value = Some(value = e)), sp))
    return
  }
  val name = freshResultName(counter)
  acc.add(mkResultBinding(name, counter.resultTy, e, sp))
  appendEnsuresAsserts(acc, ensuresExprs, name)
  acc.add(mkStmt(SReturn(value = Some(value = mkPath(name, sp))), sp))
}

// Rewrite the trailing `SExpr(e)` of a non-Unit body block into:
//   let __lyric_result_<n> = e
//   <ensures asserts>
//   __lyric_result_<n>
func rewriteTrailingSExpr(
  e: in Expr,
  ensuresExprs: in List[SpannedExpr],
  counter: inout RenameCounter,
  sp: in Span,
  acc: in List[Statement],
  isVoidReturn: in Bool,
): Unit {
  if ensuresExprs.count == 0 {
    // No ensures clauses, but we still need to descend through any
    // nested EIf/EMatch branches so loop invariants buried inside
    // them get lowered (#826: stmtHasInvariant's new SExpr arm now
    // opts a function with no contracts into elaboration when an
    // invariant hides inside an if-block, but the deep-walk has to
    // actually reach the nested SInvariant — `elaborateExprDeep` is
    // the existing rewriter that recurses through EIf/EMatch into
    // the inner blocks).
    val newE = elaborateExprDeep(e, ensuresExprs, counter)
    acc.add(mkStmt(SExpr(expr = newE), sp))
    return
  }
  // For void-returning functions, the trailing expression produces no value,
  // so binding it to a `let` would create a void-typed local that the codegen
  // cannot stloc (nothing on the stack) → InvalidProgramException (#3505).
  // Emit the expression as a plain statement and check ensures without result
  // substitution.  Protected-type invariant ensures are the typical case here:
  // they reference field names, never `result`.  A trailing `if`/`match`
  // whose every branch returns (or ends in a loop nothing leaves) never
  // falls off, so a check after it would be unreachable (#7764); its
  // returns were already rewritten to check the postcondition.
  if isVoidReturn {
    val newE = elaborateExprDeep(e, ensuresExprs, counter)
    acc.add(mkStmt(SExpr(expr = newE), sp))
    if not exprAlwaysExits(newE) {
      appendEnsuresAssertsNoResult(acc, ensuresExprs, sp)
    }
    return
  }
  // The trailing expression may itself be an EMatch / EIf whose arms exit
  // via `return` on every branch (e.g. `match c { case A -> return "a"; ... }`
  // — common in helper functions that prefer per-arm `return` over a single
  // trailing value).  Wrapping such a divergent expression in
  // `let __lyric_result_<n> = <match>` produces invalid IL: the `stloc` has
  // nothing on the stack (every arm `ret`s instead of yielding a value),
  // which the JIT rejects as `InvalidProgramException` (#3842).  Deep-walk
  // first so the nested SReturns are rewritten in place (per-arm let + assert
  // + return); if the resulting expression always exits, emit it directly
  // without the outer let-bind / assert / yield.
  val newE = elaborateExprDeep(e, ensuresExprs, counter)
  if exprAlwaysExits(newE) {
    acc.add(mkStmt(SExpr(expr = newE), sp))
    return
  }
  val name = freshResultName(counter)
  acc.add(mkResultBinding(name, counter.resultTy, newE, sp))
  appendEnsuresAsserts(acc, ensuresExprs, name)
  acc.add(mkStmt(SExpr(expr = mkPath(name, sp)), sp))
}

// True iff every reachable path through `e` ends in `return` or `throw`.
// Used by `rewriteTrailingSExpr` to skip the let-bind / assert / yield wrap
// for trailing expressions that diverge unconditionally — wrapping them
// emits IL that loads from an unset slot (#3842).
func exprAlwaysExits(e: in Expr): Bool {
  match e.kind {
    case EMatch(_, arms) -> {
      if arms.count == 0 {
        return false
      }
      var i = 0
      while i < arms.count {
        if not exprOrBlockAlwaysExits(arms[i].body) {
          return false
        }
        i = i + 1
      }
      true
    }
    case EIf(_, thenBranch, elseOpt, _) -> {
      match elseOpt {
        case None -> false
        case Some(eb) -> exprOrBlockAlwaysExits(thenBranch) and exprOrBlockAlwaysExits(eb)
      }
    }
    case EBlock(blk) -> blockAlwaysExits(blk)
    case EParen(inner) -> exprAlwaysExits(inner)
    case _ -> false
  }
}

func exprOrBlockAlwaysExits(eob: in ExprOrBlock): Bool {
  match eob {
    case EOBExpr(inner) -> exprAlwaysExits(inner)
    case EOBBlock(blk) -> blockAlwaysExits(blk)
  }
}

func blockAlwaysExits(blk: in Block): Bool {
  if blk.statements.count == 0 {
    return false
  }
  stmtAlwaysExits(blk.statements[blk.statements.count - 1])
}

// True iff `s` never completes normally: it returns or throws on every path,
// or is an unconditional loop (`do`, or `while true`, the documented idiom
// for one) that no `break` leaves.  A `for` always ends when its iterator
// runs out.
func stmtAlwaysExits(s: in Statement): Bool {
  match s.kind {
    case SReturn(_) -> true
    case SThrow(_) -> true
    case SExpr(inner) -> exprAlwaysExits(inner)
    case SLoop(label, body) -> not loopHasBreak(label, body)
    case SWhile(label, cond, body) -> isLiteralTrue(cond) and not loopHasBreak(label, body)
    case SScope(_, body) -> blockAlwaysExits(body)
    case STry(body, catches, finally_) -> {
      val finallyExits = match finally_ { case Some(fb) -> blockAlwaysExits(fb); case None -> false }
      if finallyExits {
        return true
      }
      if not blockAlwaysExits(body) {
        return false
      }
      var i = 0
      while i < catches.count {
        if not blockAlwaysExits(catches[i].body) {
          return false
        }
        i = i + 1
      }
      true
    }
    case _ -> false
  }
}

// Whether `e` is the literal `true`, possibly parenthesised: the condition of
// a `while` that only a `break` (or `return`/`throw`) can leave.  Any other
// compile-time-true condition has already been folded to the literal by
// `canonicalizeConstantLoopConds` (#7764).
func isLiteralTrue(e: in Expr): Bool {
  match e.kind {
    case ELiteral(lit) -> match lit { case LBool(v) -> v; case _ -> false }
    case EParen(inner) -> isLiteralTrue(inner)
    case _ -> false
  }
}

// Whether some `break` leaves the loop labelled `label` with body `body`.
func loopHasBreak(label: in Option[String], body: in Block): Bool {
  val scan = BreakScan(found = false)
  val _ = markBreaksBlock(body, label, "__lyric_break_probe", false, scan)
  scan.found
}

// ─────────────────────────────────────────────────────────────────────────────
// §5b. Deep (nested) elaboration.
//
//  `elaborateBlockDeep` / `elaborateStmtDeep` recursively rewrite
//  `SReturn` nodes at any nesting depth inside if-branches, match arms,
//  for/while/loop bodies, and try blocks.  They do NOT rewrite trailing
//  `SExpr` statements (those are only implicit returns at the outermost
//  level; inside an if-branch or loop they are just expression-statement
//  side-effects or the value of the block expression).
// ─────────────────────────────────────────────────────────────────────────────
func elaborateExprOrBlockDeep(
  eob: in ExprOrBlock, ensuresExprs: in List[SpannedExpr], counter: inout RenameCounter
): ExprOrBlock {
  match eob {
    case EOBBlock(body) -> EOBBlock(block = elaborateBlockDeep(body, ensuresExprs, counter))
    case EOBExpr(e) -> EOBExpr(expr = elaborateExprDeep(e, ensuresExprs, counter))
  }
}

func elaborateExprDeep(e: in Expr, ensuresExprs: in List[SpannedExpr], counter: inout RenameCounter): Expr {
  match e.kind {
    case EIf(cond, thenBranch, elseBranch, thenForm) -> {
      val newThen = elaborateExprOrBlockDeep(thenBranch, ensuresExprs, counter)
      val newElse: Option[ExprOrBlock] = match elseBranch {
        case Some(eob) -> Some(
          value = elaborateExprOrBlockDeep(eob, ensuresExprs, counter)
        )
        case None -> None
      }
      mkExpr(EIf(cond = cond, thenBranch = newThen, elseBranch = newElse, thenForm = thenForm), e.span)
    }
    case EMatch(scrutinee, arms) -> {
      val newArms: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        newArms.add(
          MatchArm(
            pattern = arm.pattern,
            guard = arm.guard,
            body = elaborateExprOrBlockDeep(arm.body, ensuresExprs, counter),
            span = arm.span
          )
        )
        i = i + 1
      }
      mkExpr(EMatch(scrutinee = scrutinee, arms = newArms), e.span)
    }
    // A value-producing block or `unsafe { }` can hold a `return` that exits
    // the enclosing function (#7224).  Lambdas are deliberately not entered:
    // a `return` there leaves the lambda, not the function.
    case EBlock(blk) -> mkExpr(EBlock(block = elaborateBlockDeep(blk, ensuresExprs, counter)), e.span)
    case EUnsafe(blk) -> mkExpr(EUnsafe(block = elaborateBlockDeep(blk, ensuresExprs, counter)), e.span)
    case EParen(inner) -> mkExpr(EParen(inner = elaborateExprDeep(inner, ensuresExprs, counter)), e.span)
    case _ -> e
  }
}

// A `val`/`var`/`let` initializer can hold a `return` inside a `match`/`if`
// expression (`val v = match o { case None -> return 0; ... }`); rewrite it
// so the early return also runs the postconditions (#7224).
func elaborateBindingDeep(
  b: in LocalBinding, ensuresExprs: in List[SpannedExpr], counter: inout RenameCounter
): LocalBinding {
  match b {
    case LBVal(pat, ty, init) -> LBVal(pat = pat, ty = ty, init = elaborateExprDeep(init, ensuresExprs, counter))
    case LBLet(n, ty, init) -> LBLet(name = n, ty = ty, init = elaborateExprDeep(init, ensuresExprs, counter))
    case LBVar(n, ty, initOpt) -> {
      val newInit: Option[Expr] = match initOpt {
        case Some(x) -> Some(value = elaborateExprDeep(x, ensuresExprs, counter))
        case None -> None
      }
      LBVar(name = n, ty = ty, init = newInit)
    }
  }
}

func elaborateBlockDeep(block: in Block, ensuresExprs: in List[SpannedExpr], counter: inout RenameCounter): Block {
  val outs: List[Statement] = newList()
  var i = 0
  while i < block.statements.count {
    elaborateStmtDeep(block.statements[i], ensuresExprs, counter, outs)
    i = i + 1
  }
  Block(statements = outs, span = block.span)
}

// Recursively rewrite SReturn nodes inside nested blocks, recursing into
// SFor/SWhile/SLoop/STry/SScope bodies and SExpr(EIf)/SExpr(EMatch).
// Does NOT rewrite trailing SExpr (nested trailing exprs are block values,
// not function returns).
func elaborateStmtDeep(
  s: in Statement,
  ensuresExprs: in List[SpannedExpr],
  counter: inout RenameCounter,
  acc: in List[Statement],
): Unit {
  match s.kind {
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(e) -> rewriteReturnSome(e, ensuresExprs, counter, s.span, acc)
        case None -> {
          appendEnsuresAssertsNoResult(acc, ensuresExprs, s.span)
          acc.add(s)
        }
      }
    }
    case SExpr(e) -> {
      val newE = elaborateExprDeep(e, ensuresExprs, counter)
      acc.add(mkStmt(SExpr(expr = newE), s.span))
    }
    case SLocal(binding) -> acc.add(
      mkStmt(SLocal(binding = elaborateBindingDeep(binding, ensuresExprs, counter)), s.span)
    )
    case SAssign(target, op, value) -> acc.add(
      mkStmt(
        SAssign(
          target = target,
          op = op,
          value = elaborateExprDeep(value, ensuresExprs, counter)
        ),
        s.span
      )
    )
    case SFor(label, pat, iter, body) -> {
      val loopInvs = exitCheckableInvariants(loopInvariantsOf(body), patternBoundNames(pat))
      val newBody = elaborateBlockDeep(body, ensuresExprs, counter)
      if loopInvs.count == 0 {
        acc.add(mkStmt(SFor(label = label, pat = pat, iter = iter, body = newBody), s.span))
      } else {
        val flag = freshLoopBrokeName(counter)
        val scan = BreakScan(found = false)
        val marked = markBreaksBlock(newBody, label, flag, false, scan)
        appendLoopWithExitCheck(
          mkStmt(SFor(label = label, pat = pat, iter = iter, body = marked), s.span),
          loopInvs,
          flag,
          scan.found,
          s.span,
          acc
        )
      }
    }
    case SWhile(label, cond, body) -> {
      val loopInvs = loopInvariantsOf(body)
      val newBody = elaborateBlockDeep(body, ensuresExprs, counter)
      // `while true` never ends because its condition went false, so its
      // invariant carries no exit obligation (only `break` leaves it, which
      // is exempt); a check after it would be unreachable (#7759).
      if loopInvs.count == 0 or isLiteralTrue(cond) {
        acc.add(mkStmt(SWhile(label = label, cond = cond, body = newBody), s.span))
      } else {
        val flag = freshLoopBrokeName(counter)
        val scan = BreakScan(found = false)
        val marked = markBreaksBlock(newBody, label, flag, false, scan)
        appendLoopWithExitCheck(
          mkStmt(SWhile(label = label, cond = cond, body = marked), s.span),
          loopInvs,
          flag,
          scan.found,
          s.span,
          acc
        )
      }
    }
    case SLoop(label, body) -> acc.add(
      mkStmt(
        SLoop(label = label, body = elaborateBlockDeep(body, ensuresExprs, counter)),
        s.span
      )
    )
    case STry(body, catches, finally_) -> {
      val newBody = elaborateBlockDeep(body, ensuresExprs, counter)
      val newCatches: List[CatchClause] = newList()
      var ci = 0
      while ci < catches.count {
        val c = catches[ci]
        newCatches.add(
          CatchClause(
            typeName = c.typeName,
            bindName = c.bindName,
            body = elaborateBlockDeep(c.body, ensuresExprs, counter),
            span = c.span
          )
        )
        ci = ci + 1
      }
      val newFinally = match finally_ {
        case None -> None
        case Some(fb) -> Some(elaborateBlockDeep(fb, ensuresExprs, counter))
      }
      acc.add(mkStmt(STry(body = newBody, catches = newCatches, finally_ = newFinally), s.span))
    }
    case SScope(label, body) -> acc.add(
      mkStmt(
        SScope(binding = label, body = elaborateBlockDeep(body, ensuresExprs, counter)),
        s.span
      )
    )
    case SInvariant(inv) -> {
      // Loop invariants are NEVER gated by contractsEnabled (#7645 over-gating fix).
      // They enforce loop integrity, like range checks on protected types.
      acc.add(mkAssertCall(inv, "LoopInvariantViolated: invariant " + Fmt.exprInline(0, inv), s.span))
    }
    // Loop `invariant:` (docs/41 §9 Band 4).  We lower to a runtime
    // `assert(inv)` so the check fires at the top of every iteration:
    // the first iteration checks the entry state, and every subsequent
    // iteration checks that the previous body re-established the
    // invariant.  Continue / fall-through both re-enter the loop head,
    // so a single assert at the start of the body covers them.  The
    // check on normal exit (the condition went false, or the iterator
    // ran out, including a loop that never ran) is appended after the
    // loop by `appendLoopWithExitCheck`; `break` exits carry no
    // obligation (docs/08 §wp for `while`), #7224.
    case _ -> {
      acc.add(s)
    }
  }
}

// The loop `invariant:` clauses of a `while`/`for` body: the parser
// prepends them to the body as `SInvariant` statements.
func loopInvariantsOf(body: in Block): List[Expr] {
  val invs: List[Expr] = newList()
  var i = 0
  while i < body.statements.count {
    match body.statements[i].kind {
      case SInvariant(inv) -> invs.add(inv)
      case _ -> ()
    }
    i = i + 1
  }
  invs
}

// The `for` invariants that can be re-checked after the loop (#7381). A
// clause that reads a name bound by the loop pattern (`for i in 0 ..< n`
// with `invariant: i <= n`) refers to the current element, which no longer
// exists once the loop ends; after the loop that name is out of scope or
// would resolve to an unrelated outer binding. Such a clause is still
// checked on every iteration, only the exit check is skipped.
func exitCheckableInvariants(invs: in List[Expr], patNames: in List[String]): List[Expr] {
  val kept: List[Expr] = newList()
  var i = 0
  while i < invs.count {
    if not exprReadsAnyName(invs[i], patNames) {
      kept.add(invs[i])
    }
    i = i + 1
  }
  kept
}

ref record NameScan {
  var found: Bool
}

// Whether `e` reads any of `names` as a single-segment path. A lambda
// parameter that shadows one of them also counts, which only skips a check.
func exprReadsAnyName(e: in Expr, names: in List[String]): Bool {
  if names.count == 0 {
    return false
  }
  val scan = NameScan(found = false)
  val _ = mapExpr(e, { x: Expr -> notePathRead(x, names, scan) })
  scan.found
}

func notePathRead(x: in Expr, names: in List[String], scan: in NameScan): Expr {
  match x.kind {
    case EPath(p) -> {
      if p.segments.count == 1 {
        var i = 0
        while i < names.count {
          if names[i] == p.segments[0] {
            scan.found = true
          }
          i = i + 1
        }
      }
    }
    case _ -> ()
  }
  x
}

func freshLoopBrokeName(c: inout RenameCounter): String {
  val n = c.next
  c.next = n + 1
  "__lyric_loop_broke_" + toString(n)
}

// Emit `loop` followed by the loop-invariant check on normal exit (#7224).
// Per the `while` wp rule (docs/08: `ι ∧ ¬c ⇒ Q`) the invariant must hold
// when the loop ends because its condition went false (or its iterator ran
// out), including when the body never ran; a `break` leaves without that
// obligation.  When a `break` targets the loop, `markBreaksBlock` has made
// each one set `flag` first, and the check is guarded by `not flag`.
func appendLoopWithExitCheck(
  loop: in Statement,
  invs: in List[Expr],
  flag: in String,
  hasBreak: in Bool,
  sp: in Span,
  acc: in List[Statement],
): Unit {
  val checks: List[Statement] = newList()
  // Loop invariants are NEVER gated by contractsEnabled (#7645 over-gating fix).
  // They enforce loop integrity, like range checks on protected types.
  var i = 0
  while i < invs.count {
    checks.add(mkAssertCall(invs[i], "LoopInvariantViolated: invariant " + Fmt.exprInline(0, invs[i]), sp))
    i = i + 1
  }
  if not hasBreak {
    acc.add(loop)
    var j = 0
    while j < checks.count {
      acc.add(checks[j])
      j = j + 1
    }
    return ()
  }
  acc.add(
    mkStmt(
      SLocal(
        binding = LBVar(name = flag, ty = None, init = Some(value = mkExpr(ELiteral(lit = LBool(value = false)), sp)))
      ),
      sp
    )
  )
  acc.add(loop)
  val notBroke = mkExpr(EPrefix(op = PreNot, operand = mkPath(flag, sp)), sp)
  if checks.count > 0 {
    acc.add(
      mkStmt(
        SExpr(
          expr = mkExpr(
            EIf(
              cond = notBroke,
              thenBranch = EOBBlock(block = Block(statements = checks, span = sp)),
              elseBranch = None,
              thenForm = false
            ),
            sp
          )
        ),
        sp
      )
    )
  }
}

// Whether `markBreaksBlock` rewrote at least one `break`.
ref record BreakScan {
  var found: Bool
}

// Rewrite every `break` that leaves the loop labelled `label` so it first
// sets `flag`: any `break` outside a nested loop, or `break label` inside
// one (labelled loops themselves are #7349).  A nested loop re-using the same label shadows
// it, so the walk stops there; lambdas cannot `break` out of their
// enclosing loop and are not entered.
func markBreaksBlock(
  blk: in Block, label: in Option[String], flag: in String, nested: in Bool, scan: in BreakScan
): Block {
  val outs: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    markBreaksStmt(blk.statements[i], label, flag, nested, scan, outs)
    i = i + 1
  }
  Block(statements = outs, span = blk.span)
}

// Any `break` directly in the body leaves this loop, whatever label it
// names; inside a nested loop only `break <label>` naming this loop does.
func breakTargets(target: in Option[String], label: in Option[String], nested: in Bool): Bool {
  if not nested {
    return true
  }
  match target {
    case None -> false
    case Some(t) -> match label { case Some(l) -> t == l; case None -> false }
  }
}

func shadowsLabel(inner: in Option[String], label: in Option[String]): Bool {
  match inner {
    case Some(i) -> match label { case Some(l) -> i == l; case None -> false }
    case None -> false
  }
}

func markBreaksStmt(
  s: in Statement,
  label: in Option[String],
  flag: in String,
  nested: in Bool,
  scan: in BreakScan,
  acc: in List[Statement],
): Unit {
  match s.kind {
    case SBreak(target) -> {
      if breakTargets(target, label, nested) {
        scan.found = true
        acc.add(
          mkStmt(
            SAssign(target = mkPath(flag, s.span), op = AssEq, value = mkExpr(ELiteral(lit = LBool(value = true)), s.span)),
            s.span
          )
        )
      }
      acc.add(s)
    }
    case SFor(l, pat, iter, body) -> {
      if shadowsLabel(l, label) {
        acc.add(s)
      } else {
        acc.add(
          mkStmt(SFor(label = l, pat = pat, iter = iter, body = markBreaksBlock(body, label, flag, true, scan)), s.span)
        )
      }
    }
    case SWhile(l, cond, body) -> {
      if shadowsLabel(l, label) {
        acc.add(s)
      } else {
        acc.add(mkStmt(SWhile(label = l, cond = cond, body = markBreaksBlock(body, label, flag, true, scan)), s.span))
      }
    }
    case SLoop(l, body) -> {
      if shadowsLabel(l, label) {
        acc.add(s)
      } else {
        acc.add(mkStmt(SLoop(label = l, body = markBreaksBlock(body, label, flag, true, scan)), s.span))
      }
    }
    case STry(body, catches, finally_) -> {
      val newCatches: List[CatchClause] = newList()
      var ci = 0
      while ci < catches.count {
        val c = catches[ci]
        newCatches.add(
          CatchClause(
            typeName = c.typeName,
            bindName = c.bindName,
            body = markBreaksBlock(c.body, label, flag, nested, scan),
            span = c.span
          )
        )
        ci = ci + 1
      }
      val newFinally = match finally_ {
        case None -> None
        case Some(fb) -> Some(markBreaksBlock(fb, label, flag, nested, scan))
      }
      acc.add(
        mkStmt(
          STry(body = markBreaksBlock(body, label, flag, nested, scan), catches = newCatches, finally_ = newFinally),
          s.span
        )
      )
    }
    case SScope(b, body) -> acc.add(
      mkStmt(
        SScope(binding = b, body = markBreaksBlock(body, label, flag, nested, scan)),
        s.span
      )
    )
    case SExpr(e) -> acc.add(mkStmt(SExpr(expr = markBreaksExpr(e, label, flag, nested, scan)), s.span))
    case SLocal(binding) -> acc.add(
      mkStmt(SLocal(binding = markBreaksBinding(binding, label, flag, nested, scan)), s.span)
    )
    case SAssign(t, op, v) -> acc.add(
      mkStmt(
        SAssign(target = t, op = op, value = markBreaksExpr(v, label, flag, nested, scan)),
        s.span
      )
    )
    case _ -> acc.add(s)
  }
}

func markBreaksBinding(
  b: in LocalBinding,
  label: in Option[String],
  flag: in String,
  nested: in Bool,
  scan: in BreakScan,
): LocalBinding {
  match b {
    case LBVal(pat, ty, init) -> LBVal(pat = pat, ty = ty, init = markBreaksExpr(init, label, flag, nested, scan))
    case LBLet(n, ty, init) -> LBLet(name = n, ty = ty, init = markBreaksExpr(init, label, flag, nested, scan))
    case LBVar(n, ty, initOpt) -> match initOpt {
      case Some(x) -> LBVar(
        name = n,
        ty = ty,
        init = Some(value = markBreaksExpr(x, label, flag, nested, scan))
      )
      case None -> b
    }
  }
}

// `break` is a statement, so it only sits inside a block; the expression
// forms that carry blocks are the ones walked here.
func markBreaksExpr(e: in Expr, label: in Option[String], flag: in String, nested: in Bool, scan: in BreakScan): Expr {
  match e.kind {
    case EParen(inner) -> mkExpr(EParen(inner = markBreaksExpr(inner, label, flag, nested, scan)), e.span)
    case EIf(cond, thenBranch, elseOpt, thenForm) -> {
      val newElse: Option[ExprOrBlock] = match elseOpt {
        case Some(eb) -> Some(value = markBreaksEob(eb, label, flag, nested, scan))
        case None -> None
      }
      mkExpr(
        EIf(
          cond = cond,
          thenBranch = markBreaksEob(thenBranch, label, flag, nested, scan),
          elseBranch = newElse,
          thenForm = thenForm
        ),
        e.span
      )
    }
    case EMatch(scrutinee, arms) -> {
      val newArms: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        newArms.add(
          MatchArm(
            pattern = arm.pattern,
            guard = arm.guard,
            body = markBreaksEob(arm.body, label, flag, nested, scan),
            span = arm.span
          )
        )
        i = i + 1
      }
      mkExpr(EMatch(scrutinee = scrutinee, arms = newArms), e.span)
    }
    case EBlock(blk) -> mkExpr(EBlock(block = markBreaksBlock(blk, label, flag, nested, scan)), e.span)
    case EUnsafe(blk) -> mkExpr(EUnsafe(block = markBreaksBlock(blk, label, flag, nested, scan)), e.span)
    case _ -> e
  }
}

func markBreaksEob(
  eob: in ExprOrBlock, label: in Option[String], flag: in String, nested: in Bool, scan: in BreakScan
): ExprOrBlock {
  match eob {
    case EOBExpr(x) -> EOBExpr(expr = markBreaksExpr(x, label, flag, nested, scan))
    case EOBBlock(blk) -> EOBBlock(block = markBreaksBlock(blk, label, flag, nested, scan))
  }
}

// Process a single statement at the top level of the function body.
// `isLast` indicates whether this is the trailing statement of the
// outer function-body block (relevant for implicit fall-off rewriting).
// For non-SReturn, non-last-SExpr statements, delegates to
// `elaborateStmtDeep` to rewrite nested returns inside any inner blocks.
func elaborateTopLevelStmt(
  s: in Statement,
  isLast: in Bool,
  ensuresExprs: in List[SpannedExpr],
  counter: inout RenameCounter,
  acc: in List[Statement],
  isVoidReturn: in Bool,
): Unit {
  match s.kind {
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(e) -> rewriteReturnSome(e, ensuresExprs, counter, s.span, acc)
        case None -> {
          appendEnsuresAssertsNoResult(acc, ensuresExprs, s.span)
          acc.add(s)
        }
      }
    }
    case SExpr(e) -> {
      if isLast {
        rewriteTrailingSExpr(e, ensuresExprs, counter, s.span, acc, isVoidReturn)
      } else {
        // Not the trailing expression: recurse into any nested blocks so
        // that returns inside if/match/loop branches are also elaborated.
        val newE = elaborateExprDeep(e, ensuresExprs, counter)
        acc.add(mkStmt(SExpr(expr = newE), s.span))
      }
    }
    case _ -> {
      elaborateStmtDeep(s, ensuresExprs, counter, acc)
    }
  }
}

// True iff any reachable statement inside `fn.body` is an `SInvariant`
// (a loop `invariant:` clause that has been prepended to a loop body by
// `prependLoopInvariants`).  Used to opt the function into elaboration
// when it has no requires / ensures but does need loop-invariant
// lowering.  Walks SWhile / SFor / SLoop / STry / SScope / SDefer
// bodies; nested expression matches (EIf / EMatch / EBlock) cannot
// contain SInvariant because the parser only attaches invariants to
// loops.
func functionBodyHasInvariant(fn: in FunctionDecl): Bool {
  match fn.body {
    case None -> false
    case Some(fb) -> {
      match fb {
        case FBBlock(blk) -> blockHasInvariant(blk)
        case FBExpr(_) -> false
      }
    }
  }
}

func entryBodyHasInvariant(body: in FunctionBody): Bool {
  match body {
    case FBBlock(blk) -> blockHasInvariant(blk)
    case FBExpr(_) -> false
  }
}

func blockHasInvariant(blk: in Block): Bool {
  var i = 0
  while i < blk.statements.count {
    if stmtHasInvariant(blk.statements[i]) {
      return true
    }
    i = i + 1
  }
  false
}

func stmtHasInvariant(s: in Statement): Bool {
  match s.kind {
    case SInvariant(_) -> true
    case SWhile(_, _, body) -> blockHasInvariant(body)
    case SFor(_, _, _, body) -> blockHasInvariant(body)
    case SLoop(_, body) -> blockHasInvariant(body)
    case SScope(_, body) -> blockHasInvariant(body)
    case SDefer(body) -> blockHasInvariant(body)
    case STry(body, catches, finally_) -> {
      if blockHasInvariant(body) {
        return true
      }
      var i = 0
      while i < catches.count {
        if blockHasInvariant(catches[i].body) {
          return true
        }
        i = i + 1
      }
      match finally_ {
        case None -> false
        case Some(fb) -> blockHasInvariant(fb)
      }
    }
    // #826: statement-level if/match blocks lower to SExpr(EIf|EMatch), so
    // a `while ... invariant:` nested inside an `if` body produces a
    // tree like SExpr(EIf(_, EOBBlock([SWhile(..., SInvariant)]))).
    // Without this case, `functionBodyHasInvariant` returns false and
    // `elaborateFunction` skips the deep walk that would lower
    // SInvariant — the runtime assert is silently dropped.
    case SExpr(e) -> exprHasInvariant(e)
    case _ -> false
  }
}

func exprHasInvariant(e: in Expr): Bool {
  match e.kind {
    case EIf(_, thenBranch, elseOpt, _) -> {
      if exprOrBlockHasInvariant(thenBranch) {
        return true
      }
      match elseOpt {
        case Some(eb) -> exprOrBlockHasInvariant(eb)
        case None -> false
      }
    }
    case EMatch(_, arms) -> {
      var i = 0
      while i < arms.count {
        if exprOrBlockHasInvariant(arms[i].body) {
          return true
        }
        i = i + 1
      }
      false
    }
    case EParen(inner) -> exprHasInvariant(inner)
    case _ -> false
  }
}

func exprOrBlockHasInvariant(eb: in ExprOrBlock): Bool {
  match eb {
    case EOBExpr(e) -> exprHasInvariant(e)
    case EOBBlock(blk) -> blockHasInvariant(blk)
  }
}

/// What a member's own contract clauses see by bare name (#8264): its
/// type's `fields`, and `cases`, the bare `match`-arm patterns the type
/// checker resolved as union or enum cases (`SymbolTable.casePatternSites`).  The first `inherited` clauses of the member's
/// contract list come from its interface, whose scope holds no field, and are
/// left as written.
record SelfScope {
  fields: Map[String, Bool]
  cases: Map[String, Bool]
  inherited: Int
}

func noSelfScope(): SelfScope {
  val noFields: Map[String, Bool] = newMap()
  val noCases: Map[String, Bool] = newMap()
  SelfScope(fields = noFields, cases = noCases, inherited = 0)
}

// `contracts` with each own clause's bare field references written
// `self.<name>`: an `ensures:` assert lands at a return site, where a body
// local may shadow the field the clause names.
func resolveOwnClauses(
  contracts: in List[ContractClause], selfScope: in SelfScope, params: in List[Param]
): List[ContractClause] {
  if selfScope.fields.count == 0 {
    return contracts
  }
  val acc: List[ContractClause] = newList()
  var i = 0
  while i < contracts.count {
    val c = contracts[i]
    if i < selfScope.inherited {
      acc.add(c)
    } else {
      acc.add(
        match c {
          case CCRequires(e, sp) -> CCRequires(
            expr = SelfFields.resolveSelfFieldsInExpr(
              selfScope.fields,
              selfScope.cases,
              params,
              e
            ),
            span = sp
          )
          case CCEnsures(e, sp) -> CCEnsures(
            expr = SelfFields.resolveSelfFieldsInExpr(selfScope.fields, selfScope.cases, params, e),
            span = sp
          )
          case CCWhen(e, sp) -> CCWhen(
            expr = SelfFields.resolveSelfFieldsInExpr(selfScope.fields, selfScope.cases, params, e),
            span = sp
          )
          case other -> other
        }
      )
    }
    i = i + 1
  }
  acc
}

// `resolved`'s expressions with `written`'s messages, so a violation quotes
// the clause as the author wrote it.  Both lists are collected from the same
// clauses, in the same order.
func withWrittenMessages(resolved: in List[SpannedExpr], written: in List[SpannedExpr]): List[SpannedExpr] {
  val acc: List[SpannedExpr] = newList()
  var i = 0
  while i < resolved.count {
    acc.add(SpannedExpr(expr = resolved[i].expr, span = resolved[i].span, message = written[i].message))
    i = i + 1
  }
  acc
}

// The reserved annotation `mergeProtectedImpls` puts on an `impl` method it
// moves into a protected type, carrying how many of the moved entry's
// clauses its interface contributed (they come first).
func inheritedClausesAnnotationName(): String {
  "__lyric_inherited_clauses"
}

func inheritedClauseCount(anns: in List[Annotation]): Int {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == inheritedClausesAnnotationName() and a.args.count == 1 {
      match a.args[0] {
        case ALiteral(v, _) -> match v { case AVInt(n, _) -> return n.toInt(); case _ -> () }
        case _ -> ()
      }
    }
  }
  0
}

// `scope` for the member annotated `anns`: an inherited interface default
// sees no field, and an `impl` method moved into a protected type keeps its
// interface's clauses out of the fields' reach.
func memberScope(selfScope: in SelfScope, anns: in List[Annotation]): SelfScope {
  if SelfFields.isInheritedDefault(anns) {
    return noSelfScope()
  }
  selfScope.copy(inherited = inheritedClauseCount(anns))
}

func elaborateFunctionBody(
  contracts: in List[ContractClause],
  typeInvariants: in List[InvariantClause],
  selfScope: in SelfScope,
  params: in List[Param],
  ret: in Option[TypeExpr],
  owner: in String,
  body0: in Block,
  counter: inout RenameCounter,
  isVoidReturn: in Bool,
  contractsEnabled: in Bool = true,
  entryInvariantChecks: in List[Statement] = newList(),
  exitInvariantChecks: in List[SpannedExpr] = newList(),
): Block {
  // Inline range refinements (#7226): refined parameters are checked first,
  // before any `requires:` that may rely on them; a refined return type is
  // one more `ensures:`; refined bindings and assignments are checked in
  // place.
  counter.resultTy = resultBindingType(ret)
  val body = insertRangeChecks(body0, params, owner)

  // Separate system-level checks (#7645: fix over-gating of range checks and
  // protected-type invariants). Only user-level requires:/ensures: are gated
  // by contractsEnabled; system checks (ranges, type invariants) always run.
  val paramRanges = paramRangeChecks(params, owner)
  val resolved = resolveOwnClauses(contracts, selfScope, params)
  val declaredRequires = withWrittenMessages(collectRequires(resolved, owner), collectRequires(contracts, owner))
  val retRanges = returnRangeChecks(ret, owner)
  val declaredEnsures = withWrittenMessages(collectEnsures(resolved, owner), collectEnsures(contracts, owner))

  // Build combined ensures lists for the old() rewrite pass, separating
  // system-level checks (always run) from user-level clauses (gated by contractsEnabled).
  // Preserve main's assertion order: user-level ensures first (#7708), then system checks.
  val allEnsures: List[SpannedExpr] = newList()
  // Only include user-level ensures when contractsEnabled is true (#7649).
  if contractsEnabled {
    var dei = 0
    while dei < declaredEnsures.count {
      allEnsures.add(declaredEnsures[dei])
      dei = dei + 1
    }
  }
  var rri = 0
  while rri < retRanges.count {
    allEnsures.add(retRanges[rri])
    rri = rri + 1
  }
  val noParams: List[Param] = newList()
  var ti = 0
  while ti < typeInvariants.count {
    val inv = typeInvariants[ti]
    allEnsures.add(
      SpannedExpr(
        // An invariant is about the type's state: a parameter of a field's
        // name does not hide the field from it.
        expr = SelfFields.resolveSelfFieldsInExpr(selfScope.fields, selfScope.cases, noParams, inv.expr),
        span = inv.span,
        message = violationMessage("InvariantViolated", owner, "invariant", inv.expr)
      )
    )
    ti = ti + 1
  }
  var xi = 0
  while xi < exitInvariantChecks.count {
    allEnsures.add(exitInvariantChecks[xi])
    xi = xi + 1
  }

  val outs: List[Statement] = newList()

  // (0) Materialise `old()` snapshots.  Collect all `EOld(inner)` inner
  //     expressions from the ensures clauses in traversal order, emit one
  //     `let __old_N = inner` binding per occurrence, then rewrite the
  //     ensures expressions with EOld replaced by `EPath("__old_N")`.
  //     Snapshots are emitted before requires asserts so they capture the
  //     genuine pre-state even when a requires assertion fires first.
  val oldInners: List[Expr] = newList()
  var oei = 0
  while oei < allEnsures.count {
    collectOldExpr(allEnsures[oei].expr, oldInners)
    oei = oei + 1
  }
  var rewrittenEnsures = allEnsures
  if oldInners.count > 0 {
    var oi = 0
    while oi < oldInners.count {
      outs.add(mkLetBinding(freshOldName(oi), oldInners[oi], body.span))
      oi = oi + 1
    }
    var replCounter = newRenameCounter()
    val rewritten: List[SpannedExpr] = newList()
    var rei = 0
    while rei < allEnsures.count {
      // `replaceOldExpr` rewrites `EOld` leaves inside the clause expression;
      // the clause's own span is a separate field and passes through unchanged.
      val ec = allEnsures[rei]
      rewritten.add(SpannedExpr(expr = replaceOldExpr(ec.expr, replCounter), span = ec.span, message = ec.message))
      rei = rei + 1
    }
    rewrittenEnsures = rewritten
  }

  // (1-) Public-boundary invariant checks of foreign-typed parameters come
  //      first, before any range check or `requires:` (docs/08 §7.1.3).
  var eci = 0
  while eci < entryInvariantChecks.count {
    outs.add(entryInvariantChecks[eci])
    eci = eci + 1
  }

  // (1a) Always add parameter range checks (never gated).
  var prc = 0
  while prc < paramRanges.count {
    val rc = paramRanges[prc]
    outs.add(mkAssertCall(rc.expr, rc.message, rc.span))
    prc = prc + 1
  }

  // (1b) Prepend user-level requires asserts, each at its own clause's span rather than
  //     at the body's — a failing `requires:` should report the line the user
  //     wrote it on, not the function's opening brace (docs/63 band B1).
  //     Skipped when contractsEnabled is false (docs/63 Q-BP-009).
  if contractsEnabled {
    var ri = 0
    while ri < declaredRequires.count {
      val rc = declaredRequires[ri]
      outs.add(mkAssertCall(rc.expr, rc.message, rc.span))
      ri = ri + 1
    }
  }

  // (2) / (3) / (4): walk top-level statements.
  var si = 0
  while si < body.statements.count {
    val isLast = si == body.statements.count - 1
    elaborateTopLevelStmt(body.statements[si], isLast, rewrittenEnsures, counter, outs, isVoidReturn)
    si = si + 1
  }

  // (5) A Unit body whose last statement is not an expression (an
  //     assignment, a loop, `defer`, `scope`, `try`, a local binding, ...)
  //     or that is empty still falls off its end; (4) only covers a trailing
  //     `SExpr`, so the postcondition goes after the last statement here
  //     (#7747).  A body whose last statement never completes normally needs
  //     no check (and must not get one: it would be unreachable code).
  if isVoidReturn and rewrittenEnsures.count > 0 and fallsOffWithoutEnsures(body) {
    appendEnsuresAssertsNoResult(outs, rewrittenEnsures, body.span)
  }

  Block(statements = outs, span = body.span)
}

// Whether the end of the Unit body `blk` is reachable without passing a
// checked exit: `elaborateTopLevelStmt` already checks the postcondition for
// a trailing `SExpr` and a `return`, so only other statement kinds count.
func fallsOffWithoutEnsures(blk: in Block): Bool {
  if blk.statements.count == 0 {
    return true
  }
  val last = blk.statements[blk.statements.count - 1]
  match last.kind {
    case SExpr(_) -> false
    case SReturn(_) -> false
    case _ -> not stmtAlwaysExits(last)
  }
}

// Wrap an `FBExpr(e)` into a block so the same elaboration pipeline can
// run.  The resulting block contains a single `SExpr(e)` statement; the
// trailing-fall-off case in `elaborateTopLevelStmt` handles the rewrite.
func wrapExprBody(e: in Expr): Block {
  val stmts: List[Statement] = newList()
  stmts.add(mkStmt(SExpr(expr = e), e.span))
  Block(statements = stmts, span = e.span)
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. Top-level driver.  `elaborateFunction` rebuilds a FunctionDecl
//     with an elaborated body; `elaborateFile` walks every item and
//     elaborates each `IFunc`.  Other item kinds (records, unions,
//     interfaces, …) are passed through unchanged for now; protected-
//     type entries and interface default methods are picked up in a
//     follow-up stage.
// ─────────────────────────────────────────────────────────────────────────────
// Returns the import alias for `Std.Core` (`import Std.Core as X`) when the
// file declares one.  Used to canonicalize a 2-segment `X.Unit` return-type
// path to the 3-segment `Std.Core.Unit` form `isUnitTypeExpr` recognises,
// without accepting an arbitrary 2-segment `Y.Unit` (which would reintroduce
// the #3636 false positive for a user-defined `Y.Unit` type) — see #4717.
func stdCoreAliasName(imports: in List[ImportDecl]): Option[String] {
  var i = 0
  var found: Option[String] = None
  while i < imports.count {
    val imp = imports[i]
    val segs = imp.path.segments
    if segs.count == 2 and segs[0] == "Std" and segs[1] == "Core" {
      match imp.asAlias {
        case Some(a) -> {
          found = Some(a)
        }
        case None -> {
        }
      }
    }
    i = i + 1
  }
  found
}

func canonicalStdCoreUnitPath(sp: in Span): ModulePath {
  val segs: List[String] = newList()
  segs.add("Std")
  segs.add("Core")
  segs.add("Unit")
  ModulePath(segments = segs, span = sp)
}

// Rewrites a `<aliasName>.Unit` TRef (where `aliasName` resolves to `Std.Core`) into
// the 3-segment `Std.Core.Unit` form.  Recurses through parens; every other
// shape is returned unchanged.
func canonicalizeUnitTypeExpr(te: in TypeExpr, aliasName: in String): TypeExpr {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 2 and path.segments[0] == aliasName and path.segments[1] == "Unit" {
        TypeExpr(kind = TRef(path = canonicalStdCoreUnitPath(path.span)), span = te.span)
      } else {
        te
      }
    }
    case TParen(inner) -> TypeExpr(kind = TParen(inner = canonicalizeUnitTypeExpr(inner, aliasName)), span = te.span)
    case _ -> te
  }
}

func canonicalizeUnitRetOpt(ret: in Option[TypeExpr], aliasName: in String): Option[TypeExpr] {
  match ret {
    case None -> ret
    case Some(te) -> Some(value = canonicalizeUnitTypeExpr(te, aliasName))
  }
}

func canonicalizeUnitAliasesInMember(m: in ProtectedMember, aliasName: in String): ProtectedMember {
  match m {
    case PMEntry(ed) -> PMEntry(
      entryDecl = EntryDecl(
        docComments = ed.docComments,
        annotations = ed.annotations,
        visibility = ed.visibility,
        name = ed.name,
        params = ed.params,
        ret = canonicalizeUnitRetOpt(ed.ret, aliasName),
        contracts = ed.contracts,
        body = ed.body,
        span = ed.span
      )
    )
    case PMFunc(fn) -> PMFunc(
      fn = FunctionDecl(
        docComments = fn.docComments,
        annotations = fn.annotations,
        visibility = fn.visibility,
        isAsync = fn.isAsync,
        name = fn.name,
        generics = fn.generics,
        params = fn.params,
        ret = canonicalizeUnitRetOpt(fn.ret, aliasName),
        whereClause = fn.whereClause,
        contracts = fn.contracts,
        body = fn.body,
        span = fn.span
      )
    )
    case other -> other
  }
}

// #4766: `impl`/`interface` method return types carry the same aliased
// `Std.Core.Unit` shape as top-level funcs and protected entries, so they
// need the same rewrite — mirrors `canonicalizeUnitAliasesInMember`.
func canonicalizeUnitAliasesInImplMember(m: in ImplMember, aliasName: in String): ImplMember {
  match m {
    case IMplFunc(fn) -> IMplFunc(
      fn = FunctionDecl(
        docComments = fn.docComments,
        annotations = fn.annotations,
        visibility = fn.visibility,
        isAsync = fn.isAsync,
        name = fn.name,
        generics = fn.generics,
        params = fn.params,
        ret = canonicalizeUnitRetOpt(fn.ret, aliasName),
        whereClause = fn.whereClause,
        contracts = fn.contracts,
        body = fn.body,
        span = fn.span
      )
    )
    case other -> other
  }
}

func canonicalizeUnitAliasesInInterfaceMember(m: in InterfaceMember, aliasName: in String): InterfaceMember {
  match m {
    case IMSig(sig) -> IMSig(
      sig = FunctionSig(
        docComments = sig.docComments,
        isAsync = sig.isAsync,
        name = sig.name,
        generics = sig.generics,
        params = sig.params,
        ret = canonicalizeUnitRetOpt(sig.ret, aliasName),
        whereClause = sig.whereClause,
        contracts = sig.contracts,
        span = sig.span,
        annotations = sig.annotations
      )
    )
    case IMFunc(fn) -> IMFunc(
      fn = FunctionDecl(
        docComments = fn.docComments,
        annotations = fn.annotations,
        visibility = fn.visibility,
        isAsync = fn.isAsync,
        name = fn.name,
        generics = fn.generics,
        params = fn.params,
        ret = canonicalizeUnitRetOpt(fn.ret, aliasName),
        whereClause = fn.whereClause,
        contracts = fn.contracts,
        body = fn.body,
        span = fn.span
      )
    )
    case other -> other
  }
}

func canonicalizeUnitAliasesInItem(it: in Item, aliasName: in String): Item {
  match it.kind {
    case IFunc(fn) -> Item(
      docComments = it.docComments,
      annotations = it.annotations,
      visibility = it.visibility,
      kind = IFunc(
        decl = FunctionDecl(
          docComments = fn.docComments,
          annotations = fn.annotations,
          visibility = fn.visibility,
          isAsync = fn.isAsync,
          name = fn.name,
          generics = fn.generics,
          params = fn.params,
          ret = canonicalizeUnitRetOpt(fn.ret, aliasName),
          whereClause = fn.whereClause,
          contracts = fn.contracts,
          body = fn.body,
          span = fn.span
        )
      ),
      span = it.span
    )
    case IImpl(decl) -> {
      val newMembers: List[ImplMember] = newList()
      var mi = 0
      while mi < decl.members.count {
        newMembers.add(canonicalizeUnitAliasesInImplMember(decl.members[mi], aliasName))
        mi = mi + 1
      }
      Item(
        docComments = it.docComments,
        annotations = it.annotations,
        visibility = it.visibility,
        kind = IImpl(
          decl = ImplDecl(
            generics = decl.generics,
            iface = decl.iface,
            target = decl.target,
            whereClause = decl.whereClause,
            members = newMembers,
            span = decl.span
          )
        ),
        span = it.span
      )
    }
    case IInterface(decl) -> {
      val newMembers: List[InterfaceMember] = newList()
      var mi = 0
      while mi < decl.members.count {
        newMembers.add(canonicalizeUnitAliasesInInterfaceMember(decl.members[mi], aliasName))
        mi = mi + 1
      }
      Item(
        docComments = it.docComments,
        annotations = it.annotations,
        visibility = it.visibility,
        kind = IInterface(
          decl = InterfaceDecl(
            name = decl.name,
            generics = decl.generics,
            whereClause = decl.whereClause,
            members = newMembers,
            span = decl.span
          )
        ),
        span = it.span
      )
    }
    case IProtected(decl) -> {
      val newMembers: List[ProtectedMember] = newList()
      var mi = 0
      while mi < decl.members.count {
        newMembers.add(canonicalizeUnitAliasesInMember(decl.members[mi], aliasName))
        mi = mi + 1
      }
      Item(
        docComments = it.docComments,
        annotations = it.annotations,
        visibility = it.visibility,
        kind = IProtected(
          decl = ProtectedTypeDecl(
            name = decl.name,
            generics = decl.generics,
            whereClause = decl.whereClause,
            members = newMembers,
            span = decl.span
          )
        ),
        span = it.span
      )
    }
    case _ -> it
  }
}

// Pre-pass run at the top of `elaborateFile`, BEFORE any call into
// `elaborateItem` / `elaborateFunction`: canonicalizes every function's
// (and protected entry's) `Std.Core` return-type alias path so
// `isUnitTypeExpr` sees only the two forms it already handles.  Resolving
// the alias here — once, against the file's own import table — means
// `isUnitTypeExpr` / `isVoidReturnOpt` / `elaborateFunction` need no alias
// context threaded into their own signatures.  A no-op (returns `file`
// unchanged) when the file declares no `Std.Core` alias, which is the
// overwhelmingly common case.  (Parameter names in the helpers below use
// `aliasName` rather than the bare word `alias` — `alias` is a Lyric
// soft keyword (`alias X = Type`), and the F# bootstrap parser used for
// the one-time stage-0 mint recovery does not disambiguate it from an
// ordinary identifier in this position, unlike the self-hosted parser.)
func canonicalizeFileUnitAliases(file: in SourceFile): SourceFile {
  match stdCoreAliasName(file.imports) {
    case None -> file
    case Some(aliasName) -> {
      val newItems: List[Item] = newList()
      var i = 0
      while i < file.items.count {
        newItems.add(canonicalizeUnitAliasesInItem(file.items[i], aliasName))
        i = i + 1
      }
      SourceFile(
        moduleDoc = file.moduleDoc,
        files = file.files,
        fileAnnotations = file.fileAnnotations,
        packageDecl = file.packageDecl,
        imports = file.imports,
        items = newItems,
        span = file.span
      )
    }
  }
}

// True if a type expression denotes the Unit type.  Covers the three
// representations that can appear in a return-type annotation:
//   TUnit       — the empty-tuple syntax `()`
//   TRef("Unit") / TRef("Std.Core.Unit") — unqualified or fully-qualified name
// Parenthesised forms are unwrapped.
func isUnitTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TUnit -> true
    case TRef(path) -> {
      val n = path.segments.count
      if n == 1 {
        path.segments[0] == "Unit"
      } else if n == 3 {
        path.segments[0] == "Std" and path.segments[1] == "Core" and path.segments[2] == "Unit"
      } else {
        false
      }
    }
    case TParen(inner) -> isUnitTypeExpr(inner)
    case _ -> false
  }
}

// True if the return-type option represents a void (Unit) return.  Covers
// both `func foo()` (ret = None) and `func foo(): Unit` (ret = Some(Unit)).
func isVoidReturnOpt(ret: in Option[TypeExpr]): Bool {
  match ret {
    case None -> true
    case Some(te) -> isUnitTypeExpr(te)
  }
}

pub func elaborateFunction(fn: in FunctionDecl): FunctionDecl {
  elaborateFunctionOwned(fn, fn.name, true)
}

/// `elaborateFunction`, naming the function `owner` in contract-violation
/// messages (e.g. `Std.String.repeat`, `Box.scaled`).
pub func elaborateFunctionOwned(
  fn: in FunctionDecl,
  owner: in String,
  contractsEnabled: in Bool = true,
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
): FunctionDecl {
  elaborateMember(fn, owner, contractsEnabled, noSelfScope(), newList(), boundary)
}

/// `elaborateFunctionOwned` for a member of a type whose own contract
/// clauses see `scope` by bare name.
func elaborateMember(
  fn: in FunctionDecl,
  owner: in String,
  contractsEnabled: in Bool,
  selfScope: in SelfScope,
  typeInvariants: in List[InvariantClause] = newList(),
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
  selfType: in Option[TypeExpr] = None,
): FunctionDecl {
  // @axiom functions have no body — nothing to elaborate.
  if functionIsAxiom(fn) or functionIsWoven(fn) {
    return fn
  }

  // Functions without a body (signatures, externs) — pass through.
  match fn.body {
    case None -> {
      return fn
    }
    case _ -> {
    }
  }

  // No requires / ensures / loop invariants → nothing to do.  Preserve
  // identity of the input record so downstream passes (verifier,
  // contract-meta) see the original FunctionDecl.
  val hasReq = collectRequires(fn.contracts, owner).count > 0
  val hasEns = collectEnsures(fn.contracts, owner).count > 0 or typeInvariants.count > 0
  val hasInv = functionBodyHasInvariant(fn)
  val hasRange = match fn.body {
    case Some(FBBlock(blk)) -> functionHasRangeRefinement(fn.params, fn.ret, blk)
    case Some(FBExpr(e)) -> functionHasRangeRefinement(fn.params, fn.ret, wrapExprBody(e))
    case None -> false
  }
  // A construction checker is the check itself, never subject to one.
  val checked = if Str.startsWith(fn.name, "__lyric_checked_") { emptyInvariantBoundary() } else { boundary }
  val entryInv = boundaryEntryChecks(fn.params, checked, selfType)
  val exitInv = boundaryExitChecks(fn.params, fn.ret, checked, owner, fn.span, selfType)
  val hasBoundary = entryInv.count > 0 or exitInv.count > 0
  if not hasReq and not hasEns and not hasInv and not hasRange and not hasBoundary {
    return fn
  }

  var counter = newRenameCounter()
  val isVoid = isVoidReturnOpt(fn.ret)
  val newBody: FunctionBody = match fn.body {
    case Some(b) -> match b {
      case FBBlock(blk) -> FBBlock(
        block = elaborateFunctionBody(
          fn.contracts,
          typeInvariants,
          selfScope,
          fn.params,
          fn.ret,
          owner,
          blk,
          counter,
          isVoid,
          contractsEnabled,
          entryInv,
          exitInv
        )
      )
      case FBExpr(e) -> FBBlock(
        block = elaborateFunctionBody(
          fn.contracts,
          typeInvariants,
          selfScope,
          fn.params,
          fn.ret,
          owner,
          wrapExprBody(e),
          counter,
          isVoid,
          contractsEnabled,
          entryInv,
          exitInv
        )
      )
    }
    case None -> FBExpr(expr = mkExpr(EError, fn.span))
  }
  // unreachable per the early return above

  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = fn.params,
    ret = fn.ret,
    whereClause = fn.whereClause,
    contracts = fn.contracts,
    body = Some(value = newBody),
    span = fn.span
  )
}

// `when:` barriers on protected entries and funcs (§7.5, #7363, #7384).  A
// member whose barrier is false blocks until another operation makes it true:
//
//   entry take(): T  when: count > 0 { body }
//     ->  while not (count > 0) { __lyric_protected_wait() }
//         defer { __lyric_protected_notify() }
//         body
//
// Every entry and func of a type that has any barrier notifies on exit
// (normal or exceptional): any of them may change state that enables a
// waiting caller, and a func that did so without notifying would leave the
// waiter blocked forever (#7384).  The two intrinsics are lowered by each
// backend onto the member's own lock (`Monitor.Wait`/`PulseAll` on MSIL,
// `Object.wait`/`notifyAll` on the JVM); waiting releases the lock.  Several
// barriers on one member are conjoined.
func protectedHasBarrier(members: in List[ProtectedMember]): Bool {
  var i = 0
  while i < members.count {
    match members[i] {
      case PMEntry(ed) -> {
        if entryBarrier(ed.contracts).count > 0 {
          return true
        }
      }
      case PMFunc(fn) -> {
        if entryBarrier(fn.contracts).count > 0 {
          return true
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

func entryBarrier(contracts: in List[ContractClause]): List[Expr] {
  val xs: List[Expr] = newList()
  var i = 0
  while i < contracts.count {
    match contracts[i] {
      case CCWhen(e, _) -> xs.add(e)
      case _ -> ()
    }
    i = i + 1
  }
  xs
}

func intrinsicCallStmt(name: in String, sp: in Span): Statement {
  val args: List[CallArg] = newList()
  mkStmt(SExpr(expr = mkExpr(ECall(fn = mkPath(name, sp), args = args), sp)), sp)
}

func applyBarrierProtocol(m: in ProtectedMember, anyBarrier: in Bool, selfScope: in SelfScope): ProtectedMember {
  if not anyBarrier {
    return m
  }
  match m {
    case PMEntry(ed) -> PMEntry(
      entryDecl = EntryDecl(
        docComments = ed.docComments,
        annotations = ed.annotations,
        visibility = ed.visibility,
        name = ed.name,
        params = ed.params,
        ret = ed.ret,
        contracts = ed.contracts,
        body = FBBlock(
          block = barrierWrappedBody(
            resolveOwnClauses(
              ed.contracts,
              memberScope(selfScope, ed.annotations),
              ed.params
            ),
            ed.body,
            ed.span
          )
        ),
        span = ed.span
      )
    )
    case PMFunc(fn) -> match fn.body {
      case Some(body) -> PMFunc(
        fn = FunctionDecl(
          docComments = fn.docComments,
          annotations = fn.annotations,
          visibility = fn.visibility,
          isAsync = fn.isAsync,
          name = fn.name,
          generics = fn.generics,
          params = fn.params,
          ret = fn.ret,
          whereClause = fn.whereClause,
          contracts = fn.contracts,
          body = Some(
            value = FBBlock(
              block = barrierWrappedBody(
                resolveOwnClauses(
                  fn.contracts,
                  memberScope(
                    selfScope,
                    fn.annotations
                  ),
                  fn.params
                ),
                body,
                fn.span
              )
            )
          ),
          span = fn.span
        )
      )
      case None -> m
    }
    case other -> other
  }
}

// `body` preceded by the member's barrier wait loop (when it has `when:`
// clauses) and the notify-on-exit `defer`.
func barrierWrappedBody(contracts: in List[ContractClause], body: in FunctionBody, sp: in Span): Block {
  val prelude: List[Statement] = newList()
  val barriers = entryBarrier(contracts)
  if barriers.count > 0 {
    var cond = barriers[0]
    var bi = 1
    while bi < barriers.count {
      cond = mkExpr(EBinop(op = BAnd, lhs = cond, rhs = barriers[bi]), sp)
      bi = bi + 1
    }
    val waitBody: List[Statement] = newList()
    waitBody.add(intrinsicCallStmt("__lyric_protected_wait", sp))
    prelude.add(
      mkStmt(
        SWhile(
          label = None,
          cond = mkExpr(EPrefix(op = PreNot, operand = mkExpr(EParen(inner = cond), sp)), sp),
          body = Block(statements = waitBody, span = sp)
        ),
        sp
      )
    )
  }
  val notifyBody: List[Statement] = newList()
  notifyBody.add(intrinsicCallStmt("__lyric_protected_notify", sp))
  prelude.add(mkStmt(SDefer(body = Block(statements = notifyBody, span = sp)), sp))
  val blk = match body { case FBBlock(b) -> b; case FBExpr(e) -> wrapExprBody(e) }
  var si = 0
  while si < blk.statements.count {
    prelude.add(blk.statements[si])
    si = si + 1
  }
  Block(statements = prelude, span = blk.span)
}

func elaborateProtectedMember(
  m: in ProtectedMember,
  invariants: in List[InvariantClause],
  selfScope: in SelfScope,
  typeName: in String,
  contractsEnabled: in Bool = true,
  releaseElide: in Bool = false,
  typeIsPub: in Bool = false,
): ProtectedMember {
  match m {
    case PMEntry(ed) -> {
      val owner = typeName + "." + ed.name
      val entryScope = memberScope(selfScope, ed.annotations)
      // The release policy drops an entry's `ensures:` and, unless the entry
      // is `pub` on a `pub` type, its `requires:`; the type invariants are
      // system-level and stay.  The source-level clauses are restored on the
      // result.
      val checkedClauses = if releaseElide { releaseKeptClauseList(ed.contracts, typeIsPub) } else { ed.contracts }
      val hasReq = collectRequires(checkedClauses, owner).count > 0
      val hasEns = collectEnsures(checkedClauses, owner).count > 0 or invariants.count > 0
      val hasInv = entryBodyHasInvariant(ed.body)
      val hasRange = match ed.body {
        case FBBlock(blk) -> functionHasRangeRefinement(ed.params, ed.ret, blk)
        case FBExpr(e) -> functionHasRangeRefinement(ed.params, ed.ret, wrapExprBody(e))
      }
      if not hasReq and not hasEns and not hasInv and not hasRange {
        m
      } else {
        var counter = newRenameCounter()
        val isVoid = isVoidReturnOpt(ed.ret)
        val newBody: FunctionBody = match ed.body {
          case FBBlock(blk) -> FBBlock(
            block = elaborateFunctionBody(
              checkedClauses,
              invariants,
              entryScope,
              ed.params,
              ed.ret,
              owner,
              blk,
              counter,
              isVoid,
              contractsEnabled
            )
          )
          case FBExpr(e) -> FBBlock(
            block = elaborateFunctionBody(
              checkedClauses,
              invariants,
              entryScope,
              ed.params,
              ed.ret,
              owner,
              wrapExprBody(e),
              counter,
              isVoid,
              contractsEnabled
            )
          )
        }
        PMEntry(
          entryDecl = EntryDecl(
            docComments = ed.docComments,
            annotations = ed.annotations,
            visibility = ed.visibility,
            name = ed.name,
            params = ed.params,
            ret = ed.ret,
            contracts = ed.contracts,
            body = newBody,
            span = ed.span
          )
        )
      }
    }
    case PMFunc(fn) -> {
      val view = if releaseElide { withContracts(fn, releaseKeptClauses(fn, typeIsPub)) } else { fn }
      val done = elaborateMember(
        view,
        typeName + "." + fn.name,
        contractsEnabled,
        memberScope(selfScope, fn.annotations),
        invariants
      )
      PMFunc(fn = if releaseElide { withContracts(done, fn.contracts) } else { done })
    }
    case other -> other
  }
}

// Interface declarations visible to this file, keyed by bare name.  Used to
// give each `impl I for T` method the `requires:`/`ensures:` clauses its
// interface method declares (#7223).  File-local interfaces shadow imported
// ones of the same name.
pub func interfaceTable(file: in SourceFile, imported: in List[InterfaceDecl]): Map[String, InterfaceDecl] {
  val table: Map[String, InterfaceDecl] = newMap()
  var j = 0
  while j < file.items.count {
    match file.items[j].kind {
      case IInterface(decl) -> if not table.containsKey(decl.name) { table.add(decl.name, decl) }
      case _ -> ()
    }
    j = j + 1
  }
  var i = 0
  while i < imported.count {
    if not table.containsKey(imported[i].name) {
      table.add(imported[i].name, imported[i])
    }
    i = i + 1
  }
  table
}

// The contract-bearing parts of an interface member named `name`, or None.
func interfaceMemberContract(iface: in InterfaceDecl, name: in String): Option[FunctionSig] {
  var i = 0
  while i < iface.members.count {
    match iface.members[i] {
      case IMSig(sig) -> if sig.name == name { return Some(value = sig) }
      case IMFunc(fn) -> if fn.name == name {
        return Some(
          value = FunctionSig(
            docComments = fn.docComments,
            isAsync = fn.isAsync,
            name = fn.name,
            generics = fn.generics,
            params = fn.params,
            ret = fn.ret,
            whereClause = fn.whereClause,
            contracts = fn.contracts,
            span = fn.span,
            annotations = fn.annotations
          )
        )
      }
      case IMAssoc(_) -> ()
    }
    i = i + 1
  }
  None
}

// Interface `requires:`/`ensures:` clauses rewritten into the implementing
// method's parameter names.  Composition is additive, as for aspects
// (docs/01 §6.1.1): the impl is checked against the interface clauses AND
// its own.  A signature whose arity differs from the impl's is not the
// method being implemented (the type checker reports that separately), so
// nothing is inherited from it.
func inheritedClauses(sig: in FunctionSig, fn: in FunctionDecl): List[ContractClause] {
  val acc: List[ContractClause] = newList()
  if sig.params.count != fn.params.count {
    return acc
  }
  val renames: Map[String, String] = newMap()
  var i = 0
  while i < sig.params.count {
    if sig.params[i].name != fn.params[i].name {
      renames.add(sig.params[i].name, fn.params[i].name)
    }
    i = i + 1
  }
  var c = 0
  while c < sig.contracts.count {
    match sig.contracts[c] {
      // `Lyric.ImplDefaults` copies an un-overridden interface default
      // method into the impl verbatim, clauses included; such a clause is
      // already the method's own and must not be asserted twice (#7291).
      case CCRequires(x, sp) -> if not hasClauseAt(fn.contracts, x, sp) {
        acc.add(CCRequires(expr = substResult(x, "", renames), span = sp))
      }
      case CCEnsures(x, sp) -> if not hasClauseAt(fn.contracts, x, sp) {
        acc.add(CCEnsures(expr = substResult(x, "", renames), span = sp))
      }
      case _ -> ()
    }
    c = c + 1
  }
  acc
}

/// The text of the inherited clause `x` with the interface method's parameter names replaced by the implementing
/// method's, as a violation message states it (D1032).
pub func renamedClauseText(x: in Expr, from: in List[String], to: in List[String]): String {
  val renames: Map[String, String] = newMap()
  var i = 0
  while i < from.count and i < to.count {
    if from[i] != to[i] {
      renames.add(from[i], to[i])
    }
    i = i + 1
  }
  Fmt.exprInline(0, substResult(x, "", renames))
}

// True when `contracts` already holds the clause `e` written at `sp` — the
// same source position and the same text, so a coincidental offset match
// between clauses in two different files is not mistaken for a copy.
func hasClauseAt(contracts: in List[ContractClause], e: in Expr, sp: in Span): Bool {
  val text = Fmt.exprInline(0, e)
  var i = 0
  while i < contracts.count {
    val same = match contracts[i] {
      case CCRequires(x, csp) -> sameSpan(csp, sp) and Fmt.exprInline(0, x) == text
      case CCEnsures(x, csp) -> sameSpan(csp, sp) and Fmt.exprInline(0, x) == text
      case _ -> false
    }
    if same {
      return true
    }
    i = i + 1
  }
  false
}

// Elaborate `fn` with `extra` clauses prepended to its own, then restore the
// source-level clause list so the interface and the verifier see only
// what the author wrote on this declaration.
func elaborateFunctionWith(
  fn: in FunctionDecl,
  extra: in List[ContractClause],
  owner: in String,
  contractsEnabled: in Bool,
  selfScope: in SelfScope,
  releaseElide: in Bool = false,
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
  selfType: in Option[TypeExpr] = None,
): FunctionDecl {
  // Under the release policy an impl method is reached through its interface,
  // a public boundary, so its own and inherited `requires:` stay and every
  // `ensures:` goes; the source-level clauses are restored afterwards, as for a
  // free function.
  val ownKept = if releaseElide { releaseKeptClauses(fn, true) } else { fn.contracts }
  val extraKept = if releaseElide { releaseKeptInherited(extra) } else { extra }
  if extraKept.count == 0 {
    if not releaseElide {
      return elaborateMember(fn, owner, contractsEnabled, selfScope, newList(), boundary, selfType)
    }
    val doneOwn = elaborateMember(
      withContracts(fn, ownKept),
      owner,
      contractsEnabled,
      selfScope,
      newList(),
      boundary,
      selfType
    )
    return withContracts(doneOwn, fn.contracts)
  }
  val merged: List[ContractClause] = newList()
  var i = 0
  while i < extraKept.count {
    merged.add(extraKept[i])
    i = i + 1
  }
  var j = 0
  while j < ownKept.count {
    merged.add(ownKept[j])
    j = j + 1
  }
  val acc = elaborateMember(
    withContracts(fn, merged),
    owner,
    contractsEnabled,
    selfScope.copy(inherited = extraKept.count),
    newList(),
    boundary,
    selfType
  )
  withContracts(acc, fn.contracts)
}

func withContracts(fn: in FunctionDecl, contracts: in List[ContractClause]): FunctionDecl {
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = fn.params,
    ret = fn.ret,
    whereClause = fn.whereClause,
    contracts = contracts,
    body = fn.body,
    span = fn.span
  )
}

// `pkg.name`, or `name` when the file declares no package.
func qualify(pkg: in String, name: in String): String {
  if pkg.length == 0 {
    name
  } else {
    pkg + "." + name
  }
}

func elaborateRecordDecl(
  decl: in RecordDecl,
  cases: in Map[String, Bool],
  pkg: in String,
  contractsEnabled: in Bool = true,
  releaseElide: in Bool = false,
  typeIsPub: in Bool = false,
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
): RecordDecl {
  val selfScope = SelfScope(fields = SelfFields.recordFieldNames(decl.members), cases = cases, inherited = 0)
  val selfTy = Some(value = selfTypeExpr(decl.name, decl.generics, decl.span))
  val members: List[RecordMember] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case RMFunc(fn) -> {
        val view = if releaseElide { withContracts(fn, releaseKeptClauses(fn, typeIsPub)) } else { fn }
        val done = elaborateMember(
          view,
          qualify(pkg, decl.name + "." + fn.name),
          contractsEnabled,
          selfScope,
          newList(),
          boundary,
          selfTy
        )
        members.add(RMFunc(fn = if releaseElide { withContracts(done, fn.contracts) } else { done }))
      }
      case other -> members.add(other)
    }
    i = i + 1
  }
  RecordDecl(
    name = decl.name,
    generics = decl.generics,
    whereClause = decl.whereClause,
    members = members,
    span = decl.span,
    isForeign = decl.isForeign,
    isRef = decl.isRef
  )
}

func elaborateImplDecl(
  decl: in ImplDecl,
  ifaces: in Map[String, InterfaceDecl],
  typeFields: in Map[String, Map[String, Bool]],
  cases: in Map[String, Bool],
  pkg: in String,
  contractsEnabled: in Bool = true,
  releaseElide: in Bool = false,
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
): ImplDecl {
  val implScope = SelfScope(
    fields = SelfFields.implTargetFieldNames(typeFields, decl.target),
    cases = cases,
    inherited = 0
  )
  val selfTy = Some(value = decl.target)
  val segs = decl.iface.head.segments
  val ifaceOpt: Option[InterfaceDecl] = if segs.count == 0 { None } else { mapGet(ifaces, segs[segs.count - 1]) }
  val members: List[ImplMember] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case IMplFunc(fn) -> {
        val extra: List[ContractClause] = match ifaceOpt {
          case Some(iface) -> match interfaceMemberContract(iface, fn.name) {
            case Some(sig) -> inheritedClauses(sig, fn)
            case None -> newList()
          }
          case None -> newList()
        }
        members.add(
          IMplFunc(
            fn = elaborateFunctionWith(
              fn,
              extra,
              qualify(pkg, Fmt.typeStr(decl.target) + "." + fn.name),
              contractsEnabled,
              memberScope(implScope, fn.annotations),
              releaseElide,
              boundary,
              selfTy
            )
          )
        )
      }
      case other -> members.add(other)
    }
    i = i + 1
  }
  ImplDecl(
    generics = decl.generics,
    iface = decl.iface,
    target = decl.target,
    whereClause = decl.whereClause,
    members = members,
    span = decl.span
  )
}

func withKind(it: in Item, kind: in ItemKind): Item {
  Item(
    docComments = it.docComments,
    annotations = it.annotations,
    visibility = it.visibility,
    kind = kind,
    span = it.span
  )
}

// The invariant boundary applies to public functions only (docs/08 §7.1).
func publicBoundary(it: in Item, boundary: in InvariantBoundary): InvariantBoundary {
  match it.visibility {
    case Some(VisPub(_)) -> boundary
    case _ -> emptyInvariantBoundary()
  }
}

/// The file annotation `Lyric.Pipeline` sets on a file compiled in the
/// `release` profile whose contracts follow the release policy (book chapter
/// 17, section 17.4): `ensures:` clauses and the `requires:` clauses of
/// non-`pub` functions are not checked at run time.
pub func releaseElideMarker(): String = "__lyric_release_elide"

pub func hasReleaseElide(anns: in List[Annotation]): Bool {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == releaseElideMarker() {
      return true
    }
  }
  false
}

/// Whether a build's contracts follow the release policy for `anns`' file: marked by `Lyric.Pipeline`, and not a
/// `@proof_required` package (whose contracts are always checked).
pub func releaseElides(anns: in List[Annotation]): Bool = hasReleaseElide(anns) and not isProofRequired(anns)

// The clauses of a function, method or protected-type member that the release
// policy still checks: every `ensures:` goes, and `requires:` goes unless the
// member is `pub` (a caller outside the package can always pass bad
// arguments).  Clauses the elaborator does not lower to run-time checks pass
// through.
func releaseKeptClauseList(clauses: in List[ContractClause], isPub: in Bool): List[ContractClause] {
  val kept: List[ContractClause] = newList()
  for c in clauses {
    match c {
      case CCEnsures(_, _) -> ()
      case CCRequires(_, _) -> {
        if isPub {
          kept.add(c)
        }
      }
      case other -> kept.add(other)
    }
  }
  kept
}

func releaseKeptClauses(fn: in FunctionDecl, isPub: in Bool): List[ContractClause] = releaseKeptClauseList(fn.contracts, isPub)

// The clauses an `impl` method inherits from its interface under the release
// policy: an interface method is callable from outside the package, so its
// `requires:` is part of a public boundary and stays; its `ensures:` goes.
// (A record or protected-type member has no visibility of its own: it takes its
// type's, so `typeIsPub` is the whole test.)
func releaseKeptInherited(extra: in List[ContractClause]): List[ContractClause] = releaseKeptClauseList(extra, true)

func itemIsPub(it: in Item): Bool {
  match it.visibility {
    case Some(VisPub(_)) -> true
    case _ -> false
  }
}

func elaborateItem(
  it: in Item,
  ifaces: in Map[String, InterfaceDecl],
  typeFields: in Map[String, Map[String, Bool]],
  cases: in Map[String, Bool],
  pkg: in String,
  contractsEnabled: in Bool = true,
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
  releaseElide: in Bool = false,
): Item {
  match it.kind {
    case IRecord(decl) -> withKind(
      it,
      IRecord(
        decl = elaborateRecordDecl(
          decl,
          cases,
          pkg,
          contractsEnabled,
          releaseElide,
          itemIsPub(it),
          publicBoundary(it, boundary)
        )
      )
    )
    case IExposedRec(decl) -> withKind(
      it,
      IExposedRec(
        decl = elaborateRecordDecl(
          decl,
          cases,
          pkg,
          contractsEnabled,
          releaseElide,
          itemIsPub(it),
          publicBoundary(it, boundary)
        )
      )
    )
    case IImpl(decl) -> withKind(
      it,
      IImpl(
        decl = elaborateImplDecl(
          decl,
          ifaces,
          typeFields,
          cases,
          pkg,
          contractsEnabled,
          releaseElide,
          boundary
        )
      )
    )
    case IFunc(fn) -> {
      val isPub = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
      // Under the release policy the function is elaborated from a view
      // without the elided clauses, then given its source-level clauses back
      // so the interface and the verifier still see what was written.
      val view = if releaseElide { withContracts(fn, releaseKeptClauses(fn, isPub)) } else { fn }
      val done = elaborateFunctionOwned(view, qualify(pkg, fn.name), contractsEnabled, publicBoundary(it, boundary))
      Item(
        docComments = it.docComments,
        annotations = it.annotations,
        visibility = it.visibility,
        kind = IFunc(decl = if releaseElide { withContracts(done, fn.contracts) } else { done }),
        span = it.span
      )
    }
    case IProtected(decl) -> {
      val invariants: List[InvariantClause] = newList()
      var mi = 0
      while mi < decl.members.count {
        match decl.members[mi] {
          case PMInvariant(inv) -> invariants.add(inv)
          case _ -> {
          }
        }
        mi = mi + 1
      }
      val anyBarrier = protectedHasBarrier(decl.members)
      val selfScope = SelfScope(fields = SelfFields.protectedFieldNames(decl.members), cases = cases, inherited = 0)
      val newMembers: List[ProtectedMember] = newList()
      mi = 0
      while mi < decl.members.count {
        val withBarriers = applyBarrierProtocol(decl.members[mi], anyBarrier, selfScope)
        newMembers.add(
          elaborateProtectedMember(
            withBarriers,
            invariants,
            selfScope,
            qualify(pkg, decl.name),
            contractsEnabled,
            releaseElide,
            itemIsPub(it)
          )
        )
        mi = mi + 1
      }
      Item(
        docComments = it.docComments,
        annotations = it.annotations,
        visibility = it.visibility,
        kind = IProtected(
          decl = ProtectedTypeDecl(
            name = decl.name,
            generics = decl.generics,
            whereClause = decl.whereClause,
            members = newMembers,
            span = decl.span
          )
        ),
        span = it.span
      )
    }
    case _ -> it
  }
}

pub func elaborateFile(file: in SourceFile): SourceFile {
  elaborateFileWithInterfaces(file, newList(), true)
}

// Check if a file has the @proof_required annotation.
pub func isProofRequired(fileAnnotations: in List[Annotation]): Bool {
  var i = 0
  while i < fileAnnotations.count {
    val a = fileAnnotations[i]
    val aSegs = a.name.segments
    if aSegs.count == 1 and aSegs[0] == "proof_required" {
      return true
    }
    i += 1
  }
  false
}

/// `elaborateFile`, additionally resolving `impl` blocks against interfaces
/// declared in other packages (`importedIfaces`) so their method contracts
/// are enforced on the implementation (#7223).
pub func elaborateFileWithInterfaces(
  file: in SourceFile,
  importedIfaces: in List[InterfaceDecl],
  contractsEnabled: in Bool = true,
): SourceFile {
  val noRecords: List[RecordDecl] = newList()
  val noCases: Map[String, Bool] = newMap()
  elaborateFileWithTypes(file, importedIfaces, noRecords, noCases, contractsEnabled)
}

/// The part of elaboration that changes declarations, not bodies: unit aliases are spelled as `Unit`, and an `impl`
/// of a protected type becomes the type's own locked members (#7457).  A backend reads both from the file even though
/// the typed IR lowers every body.
pub func normalizeDeclarations(file: in SourceFile, importedIfaces: in List[InterfaceDecl]): SourceFile {
  val canon = canonicalizeFileUnitAliases(file)
  SourceFile(
    moduleDoc = canon.moduleDoc,
    files = canon.files,
    fileAnnotations = canon.fileAnnotations,
    packageDecl = canon.packageDecl,
    imports = canon.imports,
    items = mergeProtectedImpls(canon.items, interfaceTable(canon, importedIfaces)),
    span = canon.span
  )
}

/// `elaborateFileWithInterfaces`, additionally given the records declared
/// in other files and packages (`importedRecords`), so an `impl` method's
/// contract can name its target's fields by bare name when that target is
/// declared elsewhere, and the bare `match`-arm patterns the type checker
/// resolved as cases (`caseSites`, `SymbolTable.casePatternSites`), which
/// bind nothing (#8264).
pub func elaborateFileWithTypes(
  file: in SourceFile,
  importedIfaces: in List[InterfaceDecl],
  importedRecords: in List[RecordDecl],
  caseSites: in Map[String, Bool],
  contractsEnabled: in Bool = true,
  boundary: in InvariantBoundary = emptyInvariantBoundary(),
): SourceFile {
  // A `while` whose condition is a compile-time `true` spelled other than
  // the literal is folded to it first, so the loop is classified exactly
  // like `while true` (#7764).
  val canonFile = canonicalizeConstantLoopConds(normalizeDeclarations(file, importedIfaces))
  val ifaces = interfaceTable(canonFile, importedIfaces)
  val newItems: List[Item] = newList()
  // `@proof_required` files always have contracts enabled: their obligations
  // must not be user-disableable via [contracts] enabled = false, per D-progress-994 (#7227).
  // `lyric build` elaborates like any other (keeping runtime checks when not discharged
  // by the prover), while `lyric prove` reads the source clauses which `fn.contracts`
  // still carries. #7457: impl methods for a protected type become its locked entries.
  val effectiveContractsEnabled = if isProofRequired(canonFile.fileAnnotations) { true } else { contractsEnabled }
  val releaseElide = hasReleaseElide(canonFile.fileAnnotations) and not isProofRequired(canonFile.fileAnnotations)
  val items = canonFile.items
  val typeFields = SelfFields.typeFieldIndex(canonFile, importedRecords)
  val cases = caseSites
  var i = 0
  while i < items.count {
    newItems.add(
      elaborateItem(
        items[i],
        ifaces,
        typeFields,
        cases,
        Fmt.pathStr(canonFile.packageDecl.path),
        effectiveContractsEnabled,
        boundary,
        releaseElide
      )
    )
    i = i + 1
  }
  SourceFile(
    moduleDoc = canonFile.moduleDoc,
    files = canonFile.files,
    fileAnnotations = canonFile.fileAnnotations,
    packageDecl = canonFile.packageDecl,
    imports = canonFile.imports,
    items = newItems,
    span = canonFile.span
  )
}
