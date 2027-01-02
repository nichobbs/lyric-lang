//! contracts.l - Lyric.Tir.Contracts: contract elaboration on TIR, the declaration step (docs/70 §7.2, D502).
//!
//! `elaborateFn` lowers a function's `requires:` and `ensures:` clauses into runtime `assert(cond, message)`
//! calls in its body, as `Lyric.ContractElaborator` does on the AST: the preconditions run first, an `old(e)` in
//! an `ensures:` is a snapshot taken before them, and every way out of the body (the tail value and a `return` at
//! any depth, outside lambdas) binds its value to a local, runs the postconditions with `result` read from it,
//! and then yields it.  The clauses stay on the `TFnDecl` for the verifier.  Caller-side checks (§10.2) are
//! phase 6; this is the callee's own part.
package Lyric.Tir.Contracts

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Walk
import Lyric.CallsiteExpand.{ifacePrePrefix, ifacePreParts, implPrePrefix, implPreParts}

/// The traversal's state.  `fresh` renumbers every node it produces (a postcondition cloned per exit needs unique
/// node ids); `collectOld` makes the traversal gather each `old(e)` operand instead of rewriting; `oldLocals` and
/// `resultLocal` are what `old(..)` and `result` read in a clone; `exits` makes it rewrite returns.
record CCtx {
  nextNode: List[Int]
  nextLocal: List[Int]
  fresh: Bool
  collectOld: Bool
  olds: List[TExpr]
  oldLocals: List[LocalDecl]
  oldIdx: List[Int]
  /// The binders a fresh clone renumbered (old local id to new), so a clause cloned per exit keeps each local defined once.
  /// Never cleared: a context serves the clauses of one function, whose local ids are unique, so a context must not be reused across functions.
  renames: Map[Int, Int]
  resultLocal: Option[LocalDecl]
  exits: Option[ExitPlan]
}

/// What a `return` becomes: the postconditions (with their messages) run against the returned value.
record ExitPlan {
  posts: List[TExpr]
  messages: List[String]
  ret: Ty
  oldLocals: List[LocalDecl]
  span: Span
}

/// A type's construction checker (`__lyric_checked_T`, D505): the function, its declaration entry and the package
/// that declares both.
pub record CheckerRef {
  sym: SymbolId
  symEntry: TSymEntry
  pkg: String
}

/// The invariant-carrying types the bundle's checkers cover, by the type's `SymbolId`, and the package whose
/// function is being elaborated: the types of another package are checked where a value crosses the function's
/// boundary, those of its own only where it is written back (docs/08 §7.1).
pub record BoundaryCtx {
  checkers: Map[Int, CheckerRef]
  pkg: String
  /// The cases of the unions the walk into `Option`, `Result` and union payloads reads (D1652).
  unions: Map[Int, List[UnionCaseShape]]
  /// The checkers the package's functions call, by function `SymbolId`: their entries join the package's own.
  used: Map[Int, CheckerRef]
}

func firstContractNodeId(): Int {
  700000000
}

/// The first node id the contract pass makes up: the counter a caller that elaborates declarations outside a bundle (a carried
/// generic's, D1237) starts from.
pub func firstElaboratedNodeId(): Int {
  firstContractNodeId()
}

func firstContractLocalId(): Int {
  1500000000
}

func newCCtx(nn: in List[Int]): CCtx {
  val nl: List[Int] = newList()
  nl.add(firstContractLocalId())
  val oi: List[Int] = newList()
  oi.add(0)
  CCtx(
    nextNode = nn,
    nextLocal = nl,
    fresh = false,
    collectOld = false,
    olds = newList(),
    oldLocals = newList(),
    oldIdx = oi,
    renames = newMap(),
    resultLocal = None,
    exits = None
  )
}

func cNid(c: in CCtx, id: in NodeId): NodeId {
  if c.fresh {
    val n = c.nextNode[0]
    c.nextNode[0] = n + 1
    NodeId(id = n)
  } else {
    id
  }
}

func newNode(c: in CCtx): NodeId {
  val n = c.nextNode[0]
  c.nextNode[0] = n + 1
  NodeId(id = n)
}

func newLocal(c: in CCtx, name: in String, ty: in Ty): LocalDecl {
  val n = c.nextLocal[0]
  c.nextLocal[0] = n + 1
  LocalDecl(id = LocalId(id = n), name = name, ty = ty, mutable = false)
}

/// A binder of a cloned clause: renumbered when the clone is fresh, so the original and each copy define distinct locals.
func cBinder(c: in CCtx, d: in LocalDecl): LocalDecl {
  if c.fresh {
    val nd = newLocal(c, d.name, d.ty)
    c.renames.add(d.id.id, nd.id.id)
    LocalDecl(id = nd.id, name = d.name, ty = d.ty, mutable = d.mutable)
  } else {
    d
  }
}

func cBinders(c: in CCtx, ds: in List[LocalDecl]): List[LocalDecl] {
  val res: List[LocalDecl] = newList()
  for d in ds {
    res.add(cBinder(c, d))
  }
  res
}

func cLocalId(c: in CCtx, l: in LocalId): LocalId {
  match mapGet(c.renames, l.id) {
    case Some(n) -> LocalId(id = n)
    case None -> l
  }
}

func cOptExpr(c: in CCtx, o: in Option[TExpr]): Option[TExpr] {
  match o {
    case Some(e) -> Some(value = cExpr(c, e))
    case None -> None
  }
}

func cExprs(c: in CCtx, xs: in List[TExpr]): List[TExpr] {
  val res: List[TExpr] = newList()
  for x in xs {
    res.add(cExpr(c, x))
  }
  res
}

func cArg(c: in CCtx, a: in TArg): TArg {
  match a {
    case TArgIn(v) -> TArgIn(value = cExpr(c, v))
    case TArgOut(p) -> TArgOut(place = cPlace(c, p))
    case TArgInout(p) -> TArgInout(place = cPlace(c, p))
  }
}

func cPlace(c: in CCtx, p: in TPlace): TPlace {
  val k: TPlaceKind = match p.kind {
    case PlLocal(l) -> PlLocal(local = cLocalId(c, l))
    case PlGlobal(_) -> p.kind
    case PlField(recv, f) -> PlField(recv = cExpr(c, recv), field = f)
    case PlIndex(recv, idx, how) -> PlIndex(recv = cExpr(c, recv), idx = cExpr(c, idx), how = how)
  }
  TPlace(ty = p.ty, kind = k, span = p.span, rangeSubject = p.rangeSubject)
}

func cCallee(c: in CCtx, callee: in Callee): Callee {
  match callee {
    case Indirect(fv) -> Indirect(fnValue = cExpr(c, fv))
    case _ -> callee
  }
}

func cPat(c: in CCtx, p: in TPat): TPat {
  val k: TPatKind = match p.kind {
    case TpBind(d, inner) -> TpBind(
      decl = cBinder(c, d),
      inner = match inner {
        case Some(i) -> Some(value = cPat(c, i))
        case None -> None
      }
    )
    case TpCtor(sym, args) -> {
      val subs: List[TPat] = newList()
      for a in args {
        subs.add(cPat(c, a))
      }
      TpCtor(sym = sym, args = subs)
    }
    case TpRecord(sym, fields) -> {
      val fs: List[TFieldPat] = newList()
      for f in fields {
        fs.add(TFieldPat(field = f.field, pat = cPat(c, f.pat)))
      }
      TpRecord(sym = sym, fields = fs)
    }
    case TpTuple(elems) -> {
      val es: List[TPat] = newList()
      for e in elems {
        es.add(cPat(c, e))
      }
      TpTuple(elems = es)
    }
    case TpTypeTest(inner, ty) -> TpTypeTest(inner = cPat(c, inner), ty = ty)
    case TpOr(alts) -> {
      val altList: List[TPat] = newList()
      for a in alts {
        altList.add(cPat(c, a))
      }
      TpOr(alts = altList)
    }
    case _ -> p.kind
  }
  TPat(id = cNid(c, p.id), ty = p.ty, span = p.span, kind = k)
}

func cArms(c: in CCtx, arms: in List[TArm]): List[TArm] {
  val res: List[TArm] = newList()
  for a in arms {
    res.add(TArm(pat = cPat(c, a.pat), guard = cOptExpr(c, a.guard), body = cExpr(c, a.body)))
  }
  res
}

/// The statements `st` becomes: itself rewritten, or, for a `return` of a body with postconditions, the binding of
/// its value, the postconditions and the `return` of the binding.
func cStmt(c: in CCtx, st: in TStmt): List[TStmt] {
  val emitted: List[TStmt] = newList()
  match st.kind {
    case TsReturn(v) -> match c.exits {
      case Some(plan) -> {
        val rv = cOptExpr(c, v)
        match rv {
          case Some(value) -> {
            val local = newLocal(c, "__lyric_result_" + toString(c.nextLocal[0]), plan.ret)
            emitted.add(bindStmt(c, local, value, st.span))
            for s in postAsserts(c, plan, Some(value = local)) {
              emitted.add(s)
            }
            emitted.add(
              TStmt(id = newNode(c), span = st.span, kind = TsReturn(value = Some(value = localRead(c, local, st.span))))
            )
          }
          case None -> {
            for s in postAsserts(c, plan, None) {
              emitted.add(s)
            }
            emitted.add(TStmt(id = newNode(c), span = st.span, kind = TsReturn(value = None)))
          }
        }
        return emitted
      }
      case None -> ()
    }
    case _ -> ()
  }
  val k: TStmtKind = match st.kind {
    case TsLet(pat, init) -> TsLet(pat = cPat(c, pat), init = cExpr(c, init))
    case TsVar(d, init) -> TsVar(decl = d, init = cOptExpr(c, init))
    case TsExpr(e) -> TsExpr(expr = cExpr(c, e))
    case TsReturn(v) -> TsReturn(value = cOptExpr(c, v))
    case TsBreak(_) -> st.kind
    case TsContinue(_) -> st.kind
    case TsThrow(e) -> TsThrow(expr = cExpr(c, e))
    case TsTry(body, catches, fin) -> {
      val cs: List[TCatch] = newList()
      for ct in catches {
        cs.add(TCatch(binding = ct.binding, exceptionType = ct.exceptionType, body = cExpr(c, ct.body)))
      }
      TsTry(body = cExpr(c, body), catches = cs, finallyBody = cOptExpr(c, fin))
    }
    case TsDefer(b) -> TsDefer(body = cExpr(c, b))
    case TsScope(b, body) -> TsScope(binding = b, body = cExpr(c, body))
    case TsFor(label, pat, iter, body) -> TsFor(
      label = label,
      pat = cPat(c, pat),
      iter = cExpr(c, iter),
      body = cExpr(c, body)
    )
    case TsWhile(label, cond, body) -> TsWhile(
      label = label,
      cond = cExpr(c, cond),
      body = cExpr(c, body)
    )
    case TsLoop(label, body) -> TsLoop(label = label, body = cExpr(c, body))
    // A quantified conjunct of a loop invariant has no runtime meaning either (docs/08 section 6.3): the invariant is checked without it.
    case TsInvariant(e, t) -> TsInvariant(expr = runtimeCheckable(c, cExpr(c, e)), text = t)
  }
  emitted.add(TStmt(id = cNid(c, st.id), span = st.span, kind = k))
  emitted
}

func cExpr(c: in CCtx, e: in TExpr): TExpr {
  // `old(e)`: gathered while collecting, a read of its snapshot in a clone.
  match e.kind {
    case XOld(inner) -> {
      if c.collectOld {
        c.olds.add(inner)
        return e
      }
      if c.oldLocals.count > 0 {
        val i = c.oldIdx[0]
        c.oldIdx[0] = i + 1
        return localRead(c, c.oldLocals[i], e.span)
      }
    }
    case XResult -> match c.resultLocal { case Some(l) -> return localRead(c, l, e.span); case None -> () }
    case _ -> ()
  }
  val k: TExprKind = match e.kind {
    case XLit(_) -> e.kind
    case XLocal(l) -> XLocal(local = cLocalId(c, l))
    case XGlobal(_, _) -> e.kind
    case XValueParam(_, _) -> e.kind
    case XCall(callee, args) -> {
      val argList: List[TArg] = newList()
      for a in args {
        argList.add(cArg(c, a))
      }
      XCall(callee = cCallee(c, callee), args = argList)
    }
    case XConstruct(sym, fields) -> XConstruct(sym = sym, fields = cExprs(c, fields))
    case XField(recv, f) -> XField(recv = cExpr(c, recv), field = f)
    case XCopy(base, updates) -> {
      val us: List[TFieldUpdate] = newList()
      for u in updates {
        us.add(TFieldUpdate(field = u.field, value = cExpr(c, u.value)))
      }
      XCopy(base = cExpr(c, base), updates = us)
    }
    case XArrayCopy(inner) -> XArrayCopy(inner = cExpr(c, inner))
    case XZeroValue(_) -> e.kind
    case XIndex(recv, idx, how) -> XIndex(recv = cExpr(c, recv), idx = cExpr(c, idx), how = how)
    case XConvert(kind, inner) -> XConvert(kind = kind, inner = cExpr(c, inner))
    case XTuple(elems) -> XTuple(elems = cExprs(c, elems))
    case XListLit(elems) -> XListLit(elems = cExprs(c, elems))
    case XInterp(parts) -> XInterp(parts = cExprs(c, parts))
    case XRange(lo, hi, inc) -> XRange(lo = cExpr(c, lo), hi = cExpr(c, hi), inclusive = inc)
    case XShort(op, l, r) -> XShort(op = op, lhs = cExpr(c, l), rhs = cExpr(c, r))
    case XIf(cond, t, f) -> XIf(
      cond = cExpr(c, cond),
      thenBranch = cExpr(c, t),
      elseBranch = cOptExpr(c, f)
    )
    case XMatch(scrut, arms, exh) -> XMatch(
      scrutinee = cExpr(c, scrut),
      arms = cArms(c, arms),
      exhaustive = exh
    )
    case XBlock(stmts, tail) -> {
      val ss: List[TStmt] = newList()
      for st in stmts {
        for s2 in cStmt(c, st) {
          ss.add(s2)
        }
      }
      XBlock(stmts = ss, tail = cOptExpr(c, tail))
    }
    case XUnsafe(b) -> XUnsafe(body = cExpr(c, b))
    case XLambda(ps, caps, body) -> match c.exits {
      // A `return` inside a lambda leaves the lambda, not the function.
      case Some(_) -> e.kind
      case None -> {
        val nps = cBinders(c, ps)
        val ncaps: List[Capture] = newList()
        for cp in caps {
          ncaps.add(Capture(local = cLocalId(c, cp.local), mode = cp.mode))
        }
        XLambda(params = nps, captures = ncaps, body = cExpr(c, body))
      }
    }
    case XAwait(i) -> XAwait(inner = cExpr(c, i))
    case XSpawn(i) -> XSpawn(inner = cExpr(c, i))
    case XYield(i) -> XYield(inner = cExpr(c, i))
    case XPropagate(i) -> XPropagate(inner = cExpr(c, i))
    case XOld(i) -> XOld(inner = cExpr(c, i))
    case XResult -> e.kind
    case XForall(bs, w, body) -> {
      val nbs = cBinders(c, bs)
      XForall(binders = nbs, whereExpr = cOptExpr(c, w), body = cExpr(c, body))
    }
    case XExists(bs, w, body) -> {
      val nbs = cBinders(c, bs)
      XExists(binders = nbs, whereExpr = cOptExpr(c, w), body = cExpr(c, body))
    }
    case XAssign(p, op, v) -> XAssign(place = cPlace(c, p), op = op, value = cExpr(c, v))
  }
  TExpr(id = cNid(c, e.id), ty = e.ty, span = e.span, kind = k)
}

func localRead(c: in CCtx, l: in LocalDecl, sp: in Span): TExpr {
  TExpr(id = newNode(c), ty = l.ty, span = sp, kind = XLocal(local = l.id))
}

func bindStmt(c: in CCtx, l: in LocalDecl, init: in TExpr, sp: in Span): TStmt {
  val pat = TPat(id = newNode(c), ty = l.ty, span = sp, kind = TpBind(decl = l, inner = None))
  TStmt(id = newNode(c), span = sp, kind = TsLet(pat = pat, init = init))
}

/// `assert(cond, message)` as a statement.
/// `e` with each top-level `and` conjunct that holds a quantifier dropped, as `Lyric.ContractElaborator` does (#7228): a quantifier has no
/// runtime meaning (docs/08 section 6.3), so a clause is checked without its quantified conjuncts; `true` when none is left.
func runtimeCheckable(c: in CCtx, e: in TExpr): TExpr {
  dropQuantifiedConjuncts(e, { -> newNode(c) })
}

func runtimeCheckableClauses(c: in CCtx, clauses: in List[TExpr]): List[TExpr] {
  val kept: List[TExpr] = newList()
  for cl in clauses {
    kept.add(runtimeCheckable(c, cl))
  }
  kept
}

func assertStmt(c: in CCtx, cond: in TExpr, message: in String, sp: in Span): TStmt {
  val msg = TExpr(id = newNode(c), ty = tyString(), span = sp, kind = XLit(lit = TLString(text = message)))
  val args: List[TArg] = newList()
  args.add(TArgIn(value = cond))
  args.add(TArgIn(value = msg))
  val call = TExpr(
    id = newNode(c),
    span = sp,
    ty = tyUnit(),
    kind = XCall(callee = Intrinsic(op = IoBuiltin(name = "assert")), args = args)
  )
  TStmt(id = newNode(c), span = sp, kind = TsExpr(expr = call))
}

/// The postconditions of `plan` as assertions, each a fresh copy reading `result` from `result` and `old(..)` from
/// the snapshots.
func postAsserts(c: in CCtx, plan: in ExitPlan, result: in Option[LocalDecl]): List[TStmt] {
  val res: List[TStmt] = newList()
  // The snapshots were collected across all the clauses in order, so one index runs through the clauses of an exit.
  val oldIdx = newOldIdx()
  var i = 0
  while i < plan.posts.count {
    val sub = CCtx(
      nextNode = c.nextNode,
      nextLocal = c.nextLocal,
      fresh = true,
      collectOld = false,
      olds = newList(),
      oldLocals = plan.oldLocals,
      oldIdx = oldIdx,
      renames = newMap(),
      resultLocal = result,
      exits = None
    )
    val cond = cExpr(sub, plan.posts[i])
    res.add(assertStmt(c, cond, plan.messages[i], plan.posts[i].span))
    i = i + 1
  }
  res
}

func newOldIdx(): List[Int] {
  val oi: List[Int] = newList()
  oi.add(0)
  oi
}

/// The message of a violated clause: `PreconditionViolated: Owner.f requires x > 0`.
func violation(kind: in String, owner: in String, keyword: in String, text: in String): String {
  kind + ": " + owner + " " + keyword + " " + text
}

/// `key` without the `$impl(Interface)` segment of an `impl` member's path: the AST path names the member by its
/// target type and name (`App.Impl.div`), and the segment's own parenthesis must not cut the name short (D1033).
func withoutImplSegment(key: in String): String {
  val marker = "::$impl("
  var at = -1
  var i = 0
  while i + marker.length <= key.length {
    if key.substring(i, marker.length) == marker {
      at = i
      i = key.length
    }
    i = i + 1
  }
  if at < 0 {
    return key
  }
  var depth = 1
  var j = at + marker.length
  while j < key.length and depth > 0 {
    val ch = key.substring(j, 1)
    if ch == "(" {
      depth = depth + 1
    } else if ch == ")" {
      depth = depth - 1
    }
    j = j + 1
  }
  key.substring(0, at) + key.substring(j, key.length - j)
}

/// `owner` as the contract messages name a function: its DefPath key without the parameter list, `::` as `.`.
pub func ownerNameOf(key0: in String): String {
  val key = withoutImplSegment(key0)
  var cut = key.length
  var i = 0
  while i < key.length {
    if key.substring(i, 1) == "(" {
      cut = i
      i = key.length
    }
    i = i + 1
  }
  val head = key.substring(0, cut)
  var res = ""
  var j = 0
  while j < head.length {
    if j + 1 < head.length and head.substring(j, 2) == "::" {
      res = res + "."
      j = j + 2
    } else {
      res = res + head.substring(j, 1)
      j = j + 1
    }
  }
  res
}

/// The function a precondition or body entry stands for: `Pkg.__lyric_pre_f` names `Pkg.f`.
func entryOwnerName(owner: in String): String {
  if namesEntry(owner, "__lyric_pre_") {
    return Str.replace(owner, "__lyric_pre_", "")
  }
  if namesEntry(owner, ifacePrePrefix) {
    // The interface's method, qualified as the owner was.
    match Str.indexOf(owner, ifacePrePrefix) {
      case Some(at) -> match ifacePreParts(Str.substring(owner, at)) {
        case Some((iface, method)) -> return Str.substring(owner, 0, at) + iface + "." + method
        case None -> ()
      }
      case None -> ()
    }
  }
  if namesEntry(owner, implPrePrefix) {
    // The `impl` method, qualified by its type as the callee check names it.
    match Str.indexOf(owner, implPrePrefix) {
      case Some(at) -> match implPreParts(Str.substring(owner, at)) {
        case Some((_, target, method)) -> return Str.substring(owner, 0, at) + target + "." + method
        case None -> ()
      }
      case None -> ()
    }
  }
  if namesEntry(owner, "__lyric_body_") {
    return Str.replace(owner, "__lyric_body_", "")
  }
  owner
}

/// Whether `owner`, or the part of it after a qualifying dot, starts with `prefix`: a user name that merely contains
/// it does not.
func namesEntry(owner: in String, prefix: in String): Bool {
  owner.startsWith(prefix) or owner.contains("." + prefix)
}

/// `check`, whose message gains the caller's site: the last parameter of a precondition entry.
func atCallSite(c: in CCtx, check: in TStmt, message: in String, d: in TFnDecl, sp: in Span): TStmt {
  val site = d.params[d.params.count - 1].local
  val parts: List[TExpr] = newList()
  parts.add(
    TExpr(id = newNode(c), ty = tyString(), span = sp, kind = XLit(lit = TLString(text = message + " (called at ")))
  )
  parts.add(localRead(c, site, sp))
  parts.add(TExpr(id = newNode(c), ty = tyString(), span = sp, kind = XLit(lit = TLString(text = ")"))))
  val interp = TExpr(id = newNode(c), ty = tyString(), span = sp, kind = XInterp(parts = parts))
  match check.kind {
    case TsExpr(call) -> match call.kind {
      case XCall(callee, args) -> {
        val newArgs: List[TArg] = newList()
        newArgs.add(args[0])
        newArgs.add(TArgIn(value = interp))
        TStmt(
          id = check.id,
          span = check.span,
          kind = TsExpr(expr = call.copy(kind = XCall(callee = callee, args = newArgs)))
        )
      }
      case _ -> check
    }
    case _ -> check
  }
}

func clauseText(texts: in List[String], i: in Int): String {
  if i < texts.count {
    texts[i]
  } else {
    "(clause " + toString(i + 1) + ")"
  }
}

/// `d` with its contracts lowered into its body.  A declaration with no body, no clause, or a generator is
/// returned as it is; `enabled` is false when the build turns contracts off (docs/63 Q-BP-009), which leaves the
/// body alone.  `owner` names the function in violation messages (`ownerNameOf` of its DefPath key).
pub func elaborateFn(d: in TFnDecl, owner: in String, enabled: in Bool): TFnDecl {
  val nn: List[Int] = newList()
  nn.add(firstContractNodeId())
  elaborateFnWith(d, owner, enabled, nn, None, false)
}

/// `elaborateFn` drawing its made-up node ids from `nextNode`, shared by every function of a package: node ids
/// are unique within a package.  `boundary` adds the public-boundary invariant checks of D507: each `in` or
/// `inout` parameter of another package's invariant-carrying type is checked on entry, and each `inout`/`out`
/// parameter and the result at every exit.  Those are system checks like the AST pass's, so they run when
/// `enabled` is false too (only the source `requires:`/`ensures:` clauses are gated).  `release` applies the release
/// policy of book chapter 17, section 17.4 (#9763): every `ensures:` and the `requires:` of a member that is not part of a
/// public boundary (`requiresPublic`) are dropped; the system checks and a protected type's `invariant:` clauses stay.
pub func elaborateFnWith(
  d: in TFnDecl,
  owner: in String,
  enabled: in Bool,
  nextNode: in List[Int],
  boundary: in Option[BoundaryCtx],
  release: in Bool,
): TFnDecl {
  val body = match d.body { case Some(b) -> b; case None -> return d }
  if d.isGenerator {
    return d
  }
  val c = newCCtx(nextNode)
  val sp = body.span
  // The entry points of a public function (docs/70 §10.2) keep its release policy and boundary checks.
  val isPreEntry = namesEntry(owner, "__lyric_pre_") or namesEntry(owner, ifacePrePrefix) or
    namesEntry(owner, implPrePrefix)
  val isBodyEntry = namesEntry(owner, "__lyric_body_")
  val keepPre = enabled and (not release or d.requiresPublic or isPreEntry)
  val keepPost = enabled and not release
  val userPre: List[TExpr] = if keepPre { runtimeCheckableClauses(c, d.preconds) } else { newList() }
  val userPost: List[TExpr] = if keepPost { runtimeCheckableClauses(c, d.postconds) } else { newList() }
  val userPreTexts: List[String] = if keepPre { d.precondTexts } else { newList() }
  val userPostTexts: List[String] = if keepPost { d.postcondTexts } else { newList() }
  val entryChecks: List[TStmt] = newList()
  val exitPosts: List[TExpr] = newList()
  val exitMessages: List[String] = newList()
  match boundary {
    case Some(b) -> if (d.isPublic or isBodyEntry) and not owner.contains("__lyric_checked_") and not owner.contains("__lyric_sitechecked_") {
      boundaryChecks(c, d, owner, b, entryChecks, exitPosts, exitMessages)
    }
    case None -> ()
  }
  if userPre.count == 0 and userPost.count == 0 and entryChecks.count == 0 and exitPosts.count == 0 and d.invariants.count == 0 {
    return d
  }
  val stmts: List[TStmt] = newList()
  // `old(e)` snapshots come first, so they hold the state the call began with even when a precondition fails.
  val collect = CCtx(
    nextNode = c.nextNode,
    nextLocal = c.nextLocal,
    fresh = false,
    collectOld = true,
    olds = newList(),
    oldLocals = newList(),
    oldIdx = newOldIdx(),
    renames = newMap(),
    resultLocal = None,
    exits = None
  )
  for p in userPost {
    cExpr(collect, p)
  }
  val oldLocals: List[LocalDecl] = newList()
  var oi = 0
  while oi < collect.olds.count {
    val inner = collect.olds[oi]
    val l = newLocal(c, "__old_" + toString(oi), inner.ty)
    oldLocals.add(l)
    val fresh = CCtx(
      nextNode = c.nextNode,
      nextLocal = c.nextLocal,
      fresh = true,
      collectOld = false,
      olds = newList(),
      oldLocals = newList(),
      oldIdx = newOldIdx(),
      renames = newMap(),
      resultLocal = None,
      exits = None
    )
    stmts.add(bindStmt(c, l, cExpr(fresh, inner), sp))
    oi = oi + 1
  }
  // The boundary's entry checks come before any `requires:` (docs/08 §7.1).
  for st in entryChecks {
    stmts.add(st)
  }
  var pi = 0
  while pi < userPre.count {
    val clone = CCtx(
      nextNode = c.nextNode,
      nextLocal = c.nextLocal,
      fresh = true,
      collectOld = false,
      olds = newList(),
      oldLocals = newList(),
      oldIdx = newOldIdx(),
      renames = newMap(),
      resultLocal = None,
      exits = None
    )
    val message = violation("PreconditionViolated", entryOwnerName(owner), "requires", clauseText(userPreTexts, pi))
    val check = assertStmt(c, cExpr(clone, userPre[pi]), message, userPre[pi].span)
    stmts.add(if isPreEntry { atCallSite(c, check, message, d, userPre[pi].span) } else { check })
    pi = pi + 1
  }
  val entryCheckCount = stmts.count
  val messages: List[String] = newList()
  var mi = 0
  while mi < userPost.count {
    messages.add(violation("PostconditionViolated", entryOwnerName(owner), "ensures", clauseText(userPostTexts, mi)))
    mi = mi + 1
  }
  val posts: List[TExpr] = newList()
  for p in userPost {
    posts.add(p)
  }
  // The protected type's invariants are system checks like the boundary's: they run with contracts off too.
  var ii = 0
  while ii < d.invariants.count {
    posts.add(d.invariants[ii])
    messages.add(violation("InvariantViolated", owner, "invariant", clauseText(d.invariantTexts, ii)))
    ii = ii + 1
  }
  for p in exitPosts {
    posts.add(p)
  }
  for m in exitMessages {
    messages.add(m)
  }
  val plan = ExitPlan(posts = posts, messages = messages, ret = d.ret, oldLocals = oldLocals, span = sp)
  val walk = CCtx(
    nextNode = c.nextNode,
    nextLocal = c.nextLocal,
    fresh = false,
    collectOld = false,
    olds = newList(),
    oldLocals = newList(),
    oldIdx = newOldIdx(),
    renames = newMap(),
    resultLocal = None,
    exits = Some(value = plan)
  )
  val rewritten = cExpr(walk, body)
  var blockTy = d.ret
  var tail: Option[TExpr] = None
  match d.ret {
    case TNever -> {
      tail = Some(value = rewritten)
    }
    case TPrim(TPUnit) -> {
      stmts.add(TStmt(id = newNode(c), span = sp, kind = TsExpr(expr = rewritten)))
      for s in postAsserts(c, plan, None) {
        stmts.add(s)
      }
    }
    case _ -> match rewritten.ty {
      case TNever -> {
        blockTy = TNever
        tail = Some(value = rewritten)
      }
      case _ -> {
        val r = newLocal(c, "__lyric_result_tail", d.ret)
        stmts.add(bindStmt(c, r, rewritten, sp))
        for s in postAsserts(c, plan, Some(value = r)) {
          stmts.add(s)
        }
        tail = Some(value = localRead(c, r, sp))
      }
    }
  }
  val newBody = TExpr(id = newNode(c), ty = blockTy, span = sp, kind = XBlock(stmts = stmts, tail = tail))
  TFnDecl(
    sym = d.sym,
    typeParams = d.typeParams,
    params = d.params,
    ret = d.ret,
    isAsync = d.isAsync,
    preconds = d.preconds,
    postconds = d.postconds,
    body = Some(value = newBody),
    span = d.span,
    barrier = d.barrier,
    ownerParamCount = d.ownerParamCount,
    isGenerator = d.isGenerator,
    externTarget = d.externTarget,
    externHint = d.externHint,
    precondTexts = d.precondTexts,
    postcondTexts = d.postcondTexts,
    isPublic = d.isPublic,
    isInternal = d.isInternal,
    annotated = d.annotated,
    invariants = d.invariants,
    invariantTexts = d.invariantTexts,
    requiresPublic = d.requiresPublic,
    entryChecks = entryCheckCount
  )
}

func checkerCall(c: in CCtx, ref: in CheckerRef, args: in List[TArg], ty: in Ty, sp: in Span): TExpr {
  TExpr(
    id = newNode(c),
    ty = ty,
    span = sp,
    kind = XCall(callee = Direct(sym = ref.sym, typeArgs = typeArgsOfTy(ty)), args = args)
  )
}

/// The type arguments of a named type: those a generic type's checker is instantiated at.
func typeArgsOfTy(t: in Ty): List[Ty] {
  match t {
    case TNamed(_, targs) -> targs
    case _ -> newList()
  }
}

func checkerOf(b: in BoundaryCtx, t: in Ty): Option[CheckerRef] {
  match t {
    case TNamed(s, _) -> mapGet(b.checkers, s.id)
    case _ -> None
  }
}

/// A Unit expression that runs the construction checker of every invariant-carrying value `value` holds: `value`
/// itself, or one inside a tuple or a union payload (`Option`, `Result` and user unions, docs/08 §7.1, D1652), or None
/// when there is none.  `foreignOnly` leaves out the types of the package being elaborated.  `path` is the union types
/// being walked: a union that holds its own type is not entered again, so the work of one crossing does not grow with the
/// value.  The depth cap stops polymorphic recursion.  Collections are not entered.
func nestedChecks(
  c: in CCtx,
  b: in BoundaryCtx,
  value: in TExpr,
  foreignOnly: in Bool,
  path: in List[String],
  sp: in Span,
): Option[TExpr] {
  val ty = value.ty
  match checkerOf(b, ty) {
    case Some(ref) -> {
      if foreignOnly and ref.pkg == b.pkg {
        return None
      }
      b.used.add(ref.sym.id, ref)
      val args: List[TArg] = newList()
      args.add(TArgIn(value = value))
      return Some(value = checkerCall(c, ref, args, ty, sp))
    }
    case None -> ()
  }
  match ty {
    case TTuple(elems) -> {
      val pats: List[TPat] = newList()
      val checks: List[TStmt] = newList()
      for e in elems {
        pats.add(checkedSlot(c, b, e, foreignOnly, path, checks, sp))
      }
      if checks.count == 0 {
        return None
      }
      val arms: List[TArm] = newList()
      arms.add(checkArm(c, TpTuple(elems = pats), ty, checks, sp))
      Some(value = checkMatch(c, value, arms, sp))
    }
    case TNamed(s, targs) -> {
      val cases = match mapGet(b.unions, s.id) { case Some(x) -> x; case None -> return None }
      val key = renderTy(ty)
      if path.count >= 8 or listContains(path, key) {
        return None
      }
      path.add(key)
      val arms: List[TArm] = newList()
      var skipped = false
      for uc in cases {
        val pats: List[TPat] = newList()
        val checks: List[TStmt] = newList()
        for p in uc.payload {
          pats.add(checkedSlot(c, b, substOwnerArgs(p, s, targs), foreignOnly, path, checks, sp))
        }
        if checks.count == 0 {
          skipped = true
        } else {
          arms.add(checkArm(c, TpCtor(sym = uc.sym, args = pats), ty, checks, sp))
        }
      }
      path.removeAt(path.count - 1)
      if arms.count == 0 {
        return None
      }
      if skipped {
        arms.add(checkArm(c, TpWild, ty, newList(), sp))
      }
      Some(value = checkMatch(c, value, arms, sp))
    }
    case _ -> None
  }
}

/// The pattern of one tuple element or payload field: a binding, with its checks added to `checks`, when the slot holds
/// a value to check, and a wildcard otherwise.
func checkedSlot(
  c: in CCtx,
  b: in BoundaryCtx,
  ty: in Ty,
  foreignOnly: in Bool,
  path: in List[String],
  checks: in List[TStmt],
  sp: in Span,
): TPat {
  val l = newLocal(c, "__inv_held", ty)
  match nestedChecks(c, b, localRead(c, l, sp), foreignOnly, path, sp) {
    case Some(e) -> {
      checks.add(TStmt(id = newNode(c), span = sp, kind = TsExpr(expr = e)))
      TPat(id = newNode(c), ty = ty, span = sp, kind = TpBind(decl = l, inner = None))
    }
    case None -> TPat(id = newNode(c), ty = ty, span = sp, kind = TpWild)
  }
}

func checkArm(c: in CCtx, kind: in TPatKind, ty: in Ty, checks: in List[TStmt], sp: in Span): TArm {
  val pat = TPat(id = newNode(c), ty = ty, span = sp, kind = kind)
  val body = TExpr(id = newNode(c), ty = tyUnit(), span = sp, kind = XBlock(stmts = checks, tail = None))
  TArm(pat = pat, guard = None, body = body)
}

func checkMatch(c: in CCtx, value: in TExpr, arms: in List[TArm], sp: in Span): TExpr {
  TExpr(id = newNode(c), ty = tyUnit(), span = sp, kind = XMatch(scrutinee = value, arms = arms, exhaustive = true))
}

/// `{ checks; true }`: a postcondition whose evaluation runs the checkers (which panic on a violation).
func checksHold(c: in CCtx, checks: in TExpr, sp: in Span): TExpr {
  val stmts: List[TStmt] = newList()
  stmts.add(TStmt(id = newNode(c), span = sp, kind = TsExpr(expr = checks)))
  val yes = TExpr(id = newNode(c), ty = tyBool(), span = sp, kind = XLit(lit = TLBool(value = true)))
  TExpr(id = newNode(c), ty = tyBool(), span = sp, kind = XBlock(stmts = stmts, tail = Some(value = yes)))
}

/// The public-boundary invariant checks of `d` (docs/08 §7.1, D507, D1652): the entry statements for each `in` or
/// `inout` parameter that holds another package's invariant-carrying value, and the postconditions (with messages) for
/// each `inout`/`out` parameter that holds any such value and for the result.  A generic type is checked at the
/// arguments of the value (its checker is generic).  A type whose checker the bundle does not hold, and a value inside a
/// collection, are not checked.
func boundaryChecks(
  c: in CCtx,
  d: in TFnDecl,
  owner: in String,
  b: in BoundaryCtx,
  entry: in List[TStmt],
  posts: in List[TExpr],
  messages: in List[String],
): Unit {
  for p in d.params {
    val isOut = match p.mode { case TMOut -> true; case _ -> false }
    val written = match p.mode { case TMIn -> false; case _ -> true }
    if not isOut {
      match nestedChecks(c, b, localRead(c, p.local, d.span), true, newList(), d.span) {
        case Some(e) -> entry.add(TStmt(id = newNode(c), span = d.span, kind = TsExpr(expr = e)))
        case None -> ()
      }
    }
    if written {
      match nestedChecks(c, b, localRead(c, p.local, d.span), false, newList(), d.span) {
        case Some(e) -> {
          posts.add(checksHold(c, e, d.span))
          messages.add("InvariantViolated: " + owner + " parameter " + p.local.name)
        }
        case None -> ()
      }
    }
  }
  val res = TExpr(id = newNode(c), ty = d.ret, span = d.span, kind = XResult)
  match nestedChecks(c, b, res, false, newList(), d.span) {
    case Some(e) -> {
      posts.add(checksHold(c, e, d.span))
      messages.add("InvariantViolated: " + owner + " result")
    }
    case None -> ()
  }
}

/// The construction checkers of `pkgs`, by the `SymbolId` of the type each checks: a function named
/// `__lyric_checked_T` of one parameter of type `T` (synthesized for each type that declares `invariant:`; a generic
/// type's checker is generic, instantiated at the arguments of the value it is given).
func collectCheckers(interner: in DefPathInterner, pkgs: in List[PackageBuild]): Map[Int, CheckerRef] {
  val found: Map[Int, CheckerRef] = newMap()
  for pb in pkgs {
    for f in pb.pkg.funcs {
      if f.params.count == 1 {
        val key = match defPathKeyOf(interner, f.sym) { case Some(k) -> k; case None -> "" }
        val simple = simpleNameOf(key)
        if simple.startsWith("__lyric_checked_") {
          match f.params[0].local.ty {
            case TNamed(ts, _) -> if not found.containsKey(ts.id) {
              for en in pb.pkg.symbols {
                if en.sym.id == f.sym.id and not found.containsKey(ts.id) {
                  found.add(ts.id, CheckerRef(sym = f.sym, symEntry = en, pkg = pb.pkg.name))
                }
              }
            }
            case _ -> ()
          }
        }
      }
    }
  }
  found
}

/// The last `::` segment of a DefPath key, without its parameter list.
func simpleNameOf(key: in String): String {
  val head = ownerNameOf(key)
  var cut = -1
  var i = 0
  while i < head.length {
    if head.substring(i, 1) == "." {
      cut = i
    }
    i = i + 1
  }
  if cut < 0 {
    head
  } else {
    head.substring(cut + 1, head.length - cut - 1)
  }
}

/// `bundle` with `elaborateFn` applied to every function of every package.
pub func elaborateBundle(
  interner: in DefPathInterner, bundle: in List[PackageBuild], enabled: in Bool
): List[PackageBuild] {
  elaborateBundleWith(interner, bundle, enabled, newList(), newMap())
}

/// `elaborateBundle` with the public-boundary invariant checks of D507: the construction checkers come from
/// `bundle` and from `visible`, the other packages of the build the bundle's functions may cross into (the native
/// bridge elaborates its own packages and the standard library's separately).  `releaseElided` names the packages (by
/// name) that follow the release policy of book chapter 17, section 17.4 (#9763).
pub func elaborateBundleWith(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  enabled: in Bool,
  visible: in List[PackageBuild],
  releaseElided: in Map[String, Bool],
): List[PackageBuild] {
  val all: List[PackageBuild] = newList()
  for pb in visible {
    all.add(pb)
  }
  for pb in bundle {
    all.add(pb)
  }
  val checkers = collectCheckers(interner, all)
  val unions = unionShapes(all)
  val res: List[PackageBuild] = newList()
  for pb in bundle {
    val fns: List[TFnDecl] = newList()
    val nextNode: List[Int] = newList()
    nextNode.add(firstContractNodeId())
    val ctx = BoundaryCtx(checkers = checkers, pkg = pb.pkg.name, unions = unions, used = newMap())
    val release = match mapGet(releaseElided, pb.pkg.name) { case Some(b) -> b; case None -> false }
    for f in pb.pkg.funcs {
      val key = match defPathKeyOf(interner, f.sym) { case Some(k) -> k; case None -> "" }
      fns.add(elaborateFnWith(f, ownerNameOf(key), enabled, nextNode, Some(value = ctx), release))
    }
    val syms: List[TSymEntry] = newList()
    val have: Map[Int, Bool] = newMap()
    for en in pb.pkg.symbols {
      syms.add(en)
      have.add(en.sym.id, true)
    }
    for k in mapKeys(ctx.used) {
      if not have.containsKey(k) {
        match mapGet(ctx.used, k) {
          case Some(ref) -> syms.add(ref.symEntry)
          case None -> ()
        }
      }
    }
    val vals = mapModuleVals(
      pb.pkg.vals,
      { f: TFnDecl ->
        val key = match defPathKeyOf(interner, f.sym) { case Some(k) -> k; case None -> "" }
        elaborateFnWith(f, ownerNameOf(key), enabled, nextNode, Some(value = ctx), release)
      }
    )
    val wires = mapWires(
      pb.pkg.wires,
      { f: TFnDecl ->
        val key = match defPathKeyOf(interner, f.sym) { case Some(k) -> k; case None -> "" }
        elaborateFnWith(f, ownerNameOf(key), enabled, nextNode, Some(value = ctx), release)
      }
    )
    res.add(
      PackageBuild(
        pkg = TPackage(
          name = pb.pkg.name,
          symbols = syms,
          funcs = fns,
          impls = pb.pkg.impls,
          vals = vals,
          wires = wires,
          types = pb.pkg.types,
          externFuncs = pb.pkg.externFuncs,
          configs = pb.pkg.configs
        ),
        failed = pb.failed,
        total = pb.total,
        built = pb.built,
        names = pb.names,
        cases = pb.cases,
        uncovered = pb.uncovered,
        eqFns = pb.eqFns,
        fieldDefaults = pb.fieldDefaults,
        sites = pb.sites
      )
    )
  }
  res
}
