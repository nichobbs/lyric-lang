//! Substitution of type and value generic arguments into declarations: the
//! AST half of generic instantiation that survives the AST monomorphiser's
//! removal (docs/70 phase 3c, D1592).  `Lyric.ImplDefaults` instantiates an
//! interface's default method over the implementing type's arguments, and
//! `Lyric.Pipeline` makes the per-length copies of value-generic records.
//! Function specialisation itself is done on the typed IR (`Lyric.Tir.Mono`).
package Lyric.TypeSubst

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser

pub func singleSegPathExpr(name: in String, span: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  val path = ModulePath(segments = segs, span = span)
  Expr(kind = EPath(path = path), span = span)
}

pub func substTypeExpr(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], te: in TypeExpr): TypeExpr {
  val s = te.span
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        match mapGet(subst, path.segments[0]) {
          case Some(concrete) -> concrete
          case None -> te
        }
      } else {
        te
      }
    }
    case TGenericApp(h, args) -> {
      val newArgs: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        newArgs.add(substTypeArg(subst, valueSubst, args[i]))
        i = i + 1
      }
      TypeExpr(kind = TGenericApp(head = h, args = newArgs), span = s)
    }
    case TTuple(ts) -> {
      val newTs: List[TypeExpr] = newList()
      var i = 0
      while i < ts.count {
        newTs.add(substTypeExpr(subst, valueSubst, ts[i]))
        i = i + 1
      }
      TypeExpr(kind = TTuple(types = newTs), span = s)
    }
    case TNullable(inner) -> TypeExpr(kind = TNullable(inner = substTypeExpr(subst, valueSubst, inner)), span = s)
    case TSlice(elem) -> TypeExpr(kind = TSlice(element = substTypeExpr(subst, valueSubst, elem)), span = s)
    case TArray(sz, elem) -> TypeExpr(
      kind = TArray(
        size = substTypeArg(subst, valueSubst, sz),
        element = substTypeExpr(subst, valueSubst, elem)
      ),
      span = s
    )
    case TFunction(ps, r) -> {
      val newPs: List[TypeExpr] = newList()
      var i = 0
      while i < ps.count {
        newPs.add(substTypeExpr(subst, valueSubst, ps[i]))
        i = i + 1
      }
      TypeExpr(kind = TFunction(parameters = newPs, retTy = substTypeExpr(subst, valueSubst, r)), span = s)
    }
    case TParen(inner) -> TypeExpr(kind = TParen(inner = substTypeExpr(subst, valueSubst, inner)), span = s)
    // `Self` is replaced by a substitution that binds the name "Self" (an interface's default method moved to a
    // free function over the interface type, #9451).
    case TSelf -> match mapGet(subst, "Self") { case Some(concrete) -> concrete; case None -> te }
    case _ -> te
  }
}

// Substitute inside a TypeArg.  `TAType` recurses into `substTypeExpr`
// (which itself walks nested type args).  `TAValue` carries an Expr that
// may reference a value-generic parameter (`Array[Int, N]` shape); we
// rewrite that Expr via `substExprValue` so the specialised TypeArg
// carries the substituted concrete value.
func substTypeArg(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], arg: in TypeArg): TypeArg {
  match arg {
    // `array[N, T]` parses its length `N` as a type name; a bound value
    // generic parameter there is its value.
    case TAType(inner) -> match inner.kind {
      case TRef(p) -> if p.segments.count == 1 and valueSubst.containsKey(p.segments[0]) {
        TAValue(expr = valueSubst[p.segments[0]])
      } else {
        TAType(ty = substTypeExpr(subst, valueSubst, inner))
      }
      case _ -> TAType(ty = substTypeExpr(subst, valueSubst, inner))
    }
    case TAValue(e) -> TAValue(expr = substExprValue(valueSubst, e))
  }
}

// Walk an Expr and replace any single-segment `EPath([name])` whose name
// is bound in `valueSubst` with the substituted concrete Expr.  This is
// the value-generic counterpart of `substTypeExpr`: it handles the
// occurrences of a value-generic param inside the function body
// (e.g. `for i in 0..N` becomes `for i in 0..3` after `N := 3`).
//
// The walk is recursive across the Expr grammar but conservative: only
// shapes the parser actually produces in non-pathological code are
// expanded.  Sub-expressions that contain Blocks (EIf, EMatch, ELambda)
// recurse via dedicated block/arm helpers below.
func substExprValue(valueSubst: in Map[String, Expr], expr: in Expr): Expr {
  val s = expr.span
  match expr.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        match mapGet(valueSubst, path.segments[0]) {
          case Some(replacement) -> replacement
          case None -> expr
        }
      } else {
        expr
      }
    }
    case EParen(inner) -> Expr(kind = EParen(inner = substExprValue(valueSubst, inner)), span = s)
    case EBinop(op, lhs, rhs) -> Expr(
      kind = EBinop(
        op = op,
        lhs = substExprValue(valueSubst, lhs),
        rhs = substExprValue(valueSubst, rhs)
      ),
      span = s
    )
    case EPrefix(op, operand) -> Expr(kind = EPrefix(op = op, operand = substExprValue(valueSubst, operand)), span = s)
    case EMember(recv, name) -> Expr(
      kind = EMember(receiver = substExprValue(valueSubst, recv), memberName = name),
      span = s
    )
    case EIndex(recv, idxs) -> {
      val newIdxs: List[Expr] = newList()
      var i = 0
      while i < idxs.count {
        newIdxs.add(substExprValue(valueSubst, idxs[i]))
        i = i + 1
      }
      Expr(kind = EIndex(receiver = substExprValue(valueSubst, recv), indices = newIdxs), span = s)
    }
    case ECall(fn, args) -> {
      val newArgs: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(e) -> newArgs.add(CAPositional(expr = substExprValue(valueSubst, e)))
          case CANamed(n, e, span) -> newArgs.add(CANamed(name = n, value = substExprValue(valueSubst, e), span = span))
        }
        i = i + 1
      }
      Expr(kind = ECall(fn = substExprValue(valueSubst, fn), args = newArgs), span = s)
    }
    case ETuple(es) -> {
      val newEs: List[Expr] = newList()
      var i = 0
      while i < es.count {
        newEs.add(substExprValue(valueSubst, es[i]))
        i = i + 1
      }
      Expr(kind = ETuple(exprs = newEs), span = s)
    }
    case EList(es) -> {
      val newEs: List[Expr] = newList()
      var i = 0
      while i < es.count {
        newEs.add(substExprValue(valueSubst, es[i]))
        i = i + 1
      }
      Expr(kind = EList(exprs = newEs), span = s)
    }
    case ETypeApp(fn, targs) -> {
      val newTargs: List[TypeArg] = newList()
      var i = 0
      while i < targs.count {
        // A bound value generic parameter spelled as a type argument (the
        // length of a value-generic record's construction, D169) is its
        // value.
        val noTypes: Map[String, TypeExpr] = newMap()
        newTargs.add(substTypeArg(noTypes, valueSubst, targs[i]))
        i = i + 1
      }
      Expr(kind = ETypeApp(fn = substExprValue(valueSubst, fn), args = newTargs), span = s)
    }
    case EAssign(target, op, value) -> Expr(
      kind = EAssign(
        target = substExprValue(valueSubst, target),
        op = op,
        value = substExprValue(valueSubst, value)
      ),
      span = s
    )
    case EAwait(inner) -> Expr(kind = EAwait(inner = substExprValue(valueSubst, inner)), span = s)
    case EYield(inner) -> Expr(kind = EYield(inner = substExprValue(valueSubst, inner)), span = s)
    case ESpawn(inner) -> Expr(kind = ESpawn(inner = substExprValue(valueSubst, inner)), span = s)
    case ETry(inner) -> Expr(kind = ETry(inner = substExprValue(valueSubst, inner)), span = s)
    case EPropagate(inner) -> Expr(kind = EPropagate(inner = substExprValue(valueSubst, inner)), span = s)
    case EIf(cond, thenB, elseB, form) -> {
      // Typed `var` + assignment, not a two-arm match: a bare-`None`
      // arm widens to `None<object>` and corrupts an else-less `if`.
      var newElse: Option[ExprOrBlock] = None
      match elseB {
        case None -> {
        }
        case Some(e) -> {
          newElse = Some(value = substEOBValue(valueSubst, e))
        }
      }
      Expr(
        kind = EIf(
          cond = substExprValue(valueSubst, cond),
          thenBranch = substEOBValue(valueSubst, thenB),
          elseBranch = newElse,
          thenForm = form
        ),
        span = s
      )
    }
    case EMatch(scrut, arms) -> {
      val newArms: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        // Typed `var` + assignment, not a two-arm match: a bare-`None`
        // arm widens to `None<object>` and corrupts a guardless match arm.
        var newGuard: Option[Expr] = None
        match arm.guard {
          case None -> {
          }
          case Some(g) -> {
            newGuard = Some(value = substExprValue(valueSubst, g))
          }
        }
        newArms.add(
          MatchArm(pattern = arm.pattern, guard = newGuard, body = substEOBValue(valueSubst, arm.body), span = arm.span)
        )
        i = i + 1
      }
      Expr(kind = EMatch(scrutinee = substExprValue(valueSubst, scrut), arms = newArms), span = s)
    }
    case EBlock(blk) -> Expr(kind = EBlock(block = substBlockValue(valueSubst, blk)), span = s)
    case EUnsafe(blk) -> Expr(kind = EUnsafe(block = substBlockValue(valueSubst, blk)), span = s)
    case ERange(rb) -> Expr(
      kind = ERange(
        bound = match rb {
          case RBClosed(lo, hi) -> RBClosed(
            lo = substExprValue(valueSubst, lo),
            hi = substExprValue(valueSubst, hi)
          )
          case RBHalfOpen(lo, hi, bare) -> RBHalfOpen(
            lo = substExprValue(valueSubst, lo),
            hi = substExprValue(valueSubst, hi),
            bareDotDot = bare
          )
          case RBLowerOpen(hi) -> RBLowerOpen(hi = substExprValue(valueSubst, hi))
          case RBUpperOpen(lo) -> RBUpperOpen(lo = substExprValue(valueSubst, lo))
        }
      ),
      span = s
    )
    case ELambda(lparams, body) -> Expr(
      kind = ELambda(lambdaParams = lparams, body = substBlockValue(valueSubst, body)),
      span = s
    )
    case EInterpolated(segs) -> {
      val newSegs: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISText(t, sp) -> newSegs.add(ISText(text = t, span = sp))
          case ISExpr(e) -> newSegs.add(ISExpr(expr = substExprValue(valueSubst, e)))
        }
        i = i + 1
      }
      Expr(kind = EInterpolated(segments = newSegs), span = s)
    }
    case _ -> expr
  }
}

func substEOBValue(valueSubst: in Map[String, Expr], eob: in ExprOrBlock): ExprOrBlock {
  match eob {
    case EOBExpr(e) -> EOBExpr(expr = substExprValue(valueSubst, e))
    case EOBBlock(b) -> EOBBlock(block = substBlockValue(valueSubst, b))
  }
}

func substBlockValue(valueSubst: in Map[String, Expr], blk: in Block): Block {
  val newStmts: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    newStmts.add(substStmtValue(valueSubst, blk.statements[i]))
    i = i + 1
  }
  Block(statements = newStmts, span = blk.span)
}

func substStmtValue(valueSubst: in Map[String, Expr], stmt: in Statement): Statement {
  val s = stmt.span
  match stmt.kind {
    case SLocal(binding) -> Statement(kind = SLocal(binding = substBindingValue(valueSubst, binding)), span = s)
    case SAssign(target, op, value) -> Statement(
      kind = SAssign(
        target = substExprValue(valueSubst, target),
        op = op,
        value = substExprValue(valueSubst, value)
      ),
      span = s
    )
    case SReturn(opt) -> {
      // Typed `var` + assignment, not a two-arm match.
      var newOpt: Option[Expr] = None
      match opt {
        case None -> {
        }
        case Some(e) -> {
          newOpt = Some(value = substExprValue(valueSubst, e))
        }
      }
      Statement(kind = SReturn(value = newOpt), span = s)
    }
    case SThrow(e) -> Statement(kind = SThrow(expr = substExprValue(valueSubst, e)), span = s)
    case SExpr(e) -> Statement(kind = SExpr(expr = substExprValue(valueSubst, e)), span = s)
    case SWhile(lbl, cond, body) -> Statement(
      kind = SWhile(
        label = lbl,
        cond = substExprValue(valueSubst, cond),
        body = substBlockValue(valueSubst, body)
      ),
      span = s
    )
    case SFor(lbl, pat, iter, body) -> Statement(
      kind = SFor(
        label = lbl,
        pat = pat,
        iter = substExprValue(valueSubst, iter),
        body = substBlockValue(valueSubst, body)
      ),
      span = s
    )
    case SLoop(lbl, body) -> Statement(kind = SLoop(label = lbl, body = substBlockValue(valueSubst, body)), span = s)
    case SDefer(body) -> Statement(kind = SDefer(body = substBlockValue(valueSubst, body)), span = s)
    case SScope(lbl, body) -> Statement(
      kind = SScope(binding = lbl, body = substBlockValue(valueSubst, body)),
      span = s
    )
    case SInvariant(e) -> Statement(kind = SInvariant(expr = substExprValue(valueSubst, e)), span = s)
    case SRule(lhs, rhs) -> Statement(
      kind = SRule(lhs = substExprValue(valueSubst, lhs), rhs = substExprValue(valueSubst, rhs)),
      span = s
    )
    case STry(body, catches, finally_) -> {
      val newBody = substBlockValue(valueSubst, body)
      val newCatches: List[CatchClause] = newList()
      var i = 0
      while i < catches.count {
        val cc = catches[i]
        newCatches.add(
          CatchClause(
            typeName = cc.typeName,
            bindName = cc.bindName,
            body = substBlockValue(valueSubst, cc.body),
            span = cc.span
          )
        )
        i = i + 1
      }
      // Typed `var` + assignment, not a two-arm match.
      var newFinally: Option[Block] = None
      match finally_ {
        case None -> {
        }
        case Some(fb) -> {
          newFinally = Some(value = substBlockValue(valueSubst, fb))
        }
      }
      Statement(kind = STry(body = newBody, catches = newCatches, finally_ = newFinally), span = s)
    }
    case _ -> stmt
  }
}

func substBindingValue(valueSubst: in Map[String, Expr], binding: in LocalBinding): LocalBinding {
  match binding {
    case LBVal(pat, tyOpt, init) -> LBVal(pat = pat, ty = tyOpt, init = substExprValue(valueSubst, init))
    case LBVar(name, tyOpt, initOpt) -> {
      // Typed `var` + assignment, not a two-arm match.
      var newInit: Option[Expr] = None
      match initOpt {
        case None -> {
        }
        case Some(e) -> {
          newInit = Some(value = substExprValue(valueSubst, e))
        }
      }
      LBVar(name = name, ty = tyOpt, init = newInit)
    }
    case LBLet(name, tyOpt, init) -> LBLet(name = name, ty = tyOpt, init = substExprValue(valueSubst, init))
  }
}

// `specializeFunc` substitutes type variables in the signature (params / return)
// but, before this pass, shared the body verbatim.  A typed local in the body —
// `val acc: List[T] = newList()` — therefore kept its `T`, and codegen lowered
// `List[T]` to a `List<Pkg.T>` instance over a non-existent CLR type ("Common
// Language Runtime detected an invalid program").  These helpers rewrite every
// TypeExpr annotation reachable from the body (local bindings, lambda parameter
// annotations, explicit type applications) with `substTypeExpr`, leaving the
// rest of the AST structurally unchanged.
func substTypesBlock(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], blk: in Block): Block {
  val newStmts: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    newStmts.add(substTypesStmt(subst, valueSubst, blk.statements[i]))
    i = i + 1
  }
  Block(statements = newStmts, span = blk.span)
}

func substTypesOptTy(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], oty: in Option[TypeExpr]
): Option[TypeExpr] {
  match oty {
    case Some(te) -> Some(value = substTypeExpr(subst, valueSubst, te))
    case None -> None
  }
}

// #6776: `PatternKind` embeds a raw `TypeExpr` in exactly one shape --
// `PTypeTest(inner, ty)`, the `case v is T -> …` match-arm form both backends
// lower to a real runtime type test (MSIL `MIsinstByName`, JVM `instanceof`).
// `substTypesStmt`'s `SFor` arm and `substTypesExpr`'s `EMatch` arm used to
// pass `pat`/`arm.pattern` through UNCHANGED, so a specialised copy of a
// generic function whose body matched on its OWN type parameter (`case v: T
// -> …`) kept the unsubstituted generic `T` in the specialised output --
// this file's own header claims the pass "rewrites every TypeExpr
// annotation reachable from the body", so `PTypeTest` was a real gap in
// that claim, not a deliberately out-of-scope shape. Recurses through
// every `Pattern` shape so a `PTypeTest` nested inside a `PConstructor` /
// `PRecord` / `PTuple` / `POr` / `PParen` / `PBinding` still gets found.
func substTypesPattern(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], pat: in Pattern): Pattern {
  val s = pat.span
  val k = match pat.kind {
    case PWildcard -> PWildcard
    case PLiteral(lit) -> PLiteral(lit = lit)
    case PRange(lo, inclusive, hi, bareDotDot) -> PRange(
      lo = substTypesExpr(subst, valueSubst, lo),
      inclusive = inclusive,
      hi = substTypesExpr(subst, valueSubst, hi),
      bareDotDot = bareDotDot
    )
    case PBinding(name, inner) -> {
      val ni = match inner { case Some(p) -> Some(value = substTypesPattern(subst, valueSubst, p)); case None -> None }
      PBinding(name = name, inner = ni)
    }
    case PConstructor(head, args) -> {
      val na: List[Pattern] = newList()
      var i = 0
      while i < args.count {
        na.add(substTypesPattern(subst, valueSubst, args[i]))
        i = i + 1
      }
      PConstructor(head = head, args = na)
    }
    case PRecord(head, fields, ignoreRest) -> {
      val nf: List[RecordPatternField] = newList()
      var i = 0
      while i < fields.count {
        match fields[i] {
          case RPFNamed(fname, p, fspan) -> nf.add(
            RPFNamed(
              name = fname,
              pattern = substTypesPattern(subst, valueSubst, p),
              span = fspan
            )
          )
          case RPFShort(fname, fspan) -> nf.add(RPFShort(name = fname, span = fspan))
        }
        i = i + 1
      }
      PRecord(head = head, fields = nf, ignoreRest = ignoreRest)
    }
    case PTuple(patterns) -> {
      val np: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        np.add(substTypesPattern(subst, valueSubst, patterns[i]))
        i = i + 1
      }
      PTuple(patterns = np)
    }
    case PParen(inner) -> PParen(inner = substTypesPattern(subst, valueSubst, inner))
    case PTypeTest(inner, ty) -> PTypeTest(
      inner = substTypesPattern(subst, valueSubst, inner),
      ty = substTypeExpr(subst, valueSubst, ty)
    )
    case POr(patterns) -> {
      val np: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        np.add(substTypesPattern(subst, valueSubst, patterns[i]))
        i = i + 1
      }
      POr(patterns = np)
    }
    case PConstRef(name) -> PConstRef(name = name)
    case PError -> PError
  }
  Pattern(kind = k, span = s)
}

func substTypesStmt(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], stmt: in Statement): Statement {
  val s = stmt.span
  val k = match stmt.kind {
    case SLocal(binding) -> {
      val nb = match binding {
        case LBVal(pat, ty, init) -> LBVal(
          pat = pat,
          ty = substTypesOptTy(subst, valueSubst, ty),
          init = substTypesExpr(subst, valueSubst, init)
        )
        case LBVar(name, ty, init) -> {
          val ni = match init { case Some(e) -> Some(value = substTypesExpr(subst, valueSubst, e)); case None -> None }
          LBVar(name = name, ty = substTypesOptTy(subst, valueSubst, ty), init = ni)
        }
        case LBLet(name, ty, init) -> LBLet(
          name = name,
          ty = substTypesOptTy(subst, valueSubst, ty),
          init = substTypesExpr(subst, valueSubst, init)
        )
      }
      SLocal(binding = nb)
    }
    case SAssign(target, op, value) -> SAssign(
      target = substTypesExpr(subst, valueSubst, target),
      op = op,
      value = substTypesExpr(subst, valueSubst, value)
    )
    case SReturn(value) -> {
      match value {
        case Some(e) -> SReturn(value = Some(value = substTypesExpr(subst, valueSubst, e)))
        case None -> SReturn(value = None)
      }
    }
    case SBreak(label) -> SBreak(label = label)
    case SContinue(label) -> SContinue(label = label)
    case SThrow(expr) -> SThrow(expr = substTypesExpr(subst, valueSubst, expr))
    case STry(body, catches, finally_) -> {
      val newCatches: List[CatchClause] = newList()
      var ci = 0
      while ci < catches.count {
        val c = catches[ci]
        newCatches.add(
          CatchClause(
            typeName = c.typeName,
            bindName = c.bindName,
            body = substTypesBlock(subst, valueSubst, c.body),
            span = c.span
          )
        )
        ci = ci + 1
      }
      val newFin = match finally_ { case Some(b) -> Some(value = substTypesBlock(subst, valueSubst, b)); case None -> None }
      STry(body = substTypesBlock(subst, valueSubst, body), catches = newCatches, finally_ = newFin)
    }
    case SDefer(body) -> SDefer(body = substTypesBlock(subst, valueSubst, body))
    case SScope(binding, body) -> SScope(binding = binding, body = substTypesBlock(subst, valueSubst, body))
    case SFor(label, pat, iter, body) -> SFor(
      label = label,
      pat = substTypesPattern(subst, valueSubst, pat),
      iter = substTypesExpr(subst, valueSubst, iter),
      body = substTypesBlock(subst, valueSubst, body)
    )
    case SWhile(label, cond, body) -> SWhile(
      label = label,
      cond = substTypesExpr(subst, valueSubst, cond),
      body = substTypesBlock(subst, valueSubst, body)
    )
    case SLoop(label, body) -> SLoop(label = label, body = substTypesBlock(subst, valueSubst, body))
    case SInvariant(expr) -> SInvariant(expr = substTypesExpr(subst, valueSubst, expr))
    case SExpr(expr) -> SExpr(expr = substTypesExpr(subst, valueSubst, expr))
    case SRule(lhs, rhs) -> SRule(
      lhs = substTypesExpr(subst, valueSubst, lhs),
      rhs = substTypesExpr(subst, valueSubst, rhs)
    )
    case SItem(item) -> SItem(item = item)
  }
  Statement(kind = k, span = s)
}

func substTypesEOB(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], eob: in ExprOrBlock): ExprOrBlock {
  match eob {
    case EOBExpr(e) -> EOBExpr(expr = substTypesExpr(subst, valueSubst, e))
    case EOBBlock(b) -> EOBBlock(block = substTypesBlock(subst, valueSubst, b))
  }
}

// `T.default()` over a type parameter bound to a scalar primitive is that
// primitive's zero value (#8017): `0`, `0i64`, `0u32`, `0.0`, `false`, `""`, ...
// Any other binding keeps the call, which names the bound type.
func scalarDefaultOfParam(subst: in Map[String, TypeExpr], fn: in Expr, args: in List[CallArg]): Option[ExprKind] {
  if args.count != 0 {
    return None
  }
  match fn.kind {
    case EMember(recv, memberName) -> {
      if memberName != "default" {
        return None
      }
      match recv.kind {
        case EPath(p) -> {
          if p.segments.count != 1 {
            return None
          }
          match mapGet(subst, p.segments[0]) {
            case Some(te) -> scalarZero(te)
            case None -> None
          }
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

// `T.default()` over a type parameter bound to a named (distinct or record)
// type is `X.default()` on that type (#8531).
func namedDefaultOfParam(subst: in Map[String, TypeExpr], fn: in Expr, args: in List[CallArg]): Option[ExprKind] {
  if args.count != 0 {
    return None
  }
  match fn.kind {
    case EMember(recv, memberName) -> {
      if memberName != "default" {
        return None
      }
      match recv.kind {
        case EPath(p) -> {
          if p.segments.count != 1 {
            return None
          }
          match mapGet(subst, p.segments[0]) {
            case Some(te) -> match te.kind {
              case TRef(tp) -> {
                if tp.segments.count != 1 {
                  return None
                }
                val tyPath = singleSegPathExpr(tp.segments[0], recv.span)
                Some(value = ECall(fn = Expr(kind = EMember(receiver = tyPath, memberName = "default"), span = fn.span), args = args))
              }
              case _ -> None
            }
            case None -> None
          }
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

func scalarZero(te: in TypeExpr): Option[ExprKind] {
  match te.kind {
    case TParen(inner) -> scalarZero(inner)
    case TRef(path) -> {
      if path.segments.count != 1 {
        return None
      }
      val n = path.segments[0]
      if n == "Int" or n == "Nat" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = NoIntSuffix, raw = "")))
      }
      if n == "Long" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = I64, raw = "")))
      }
      if n == "UInt" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = U32, raw = "")))
      }
      if n == "ULong" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = U64, raw = "")))
      }
      if n == "Byte" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = U8, raw = "")))
      }
      if n == "Float" {
        return Some(value = ELiteral(lit = LFloat(value = 0.0, suffix = F32, raw = "")))
      }
      if n == "Double" {
        return Some(value = ELiteral(lit = LFloat(value = 0.0, suffix = F64, raw = "")))
      }
      if n == "Bool" {
        return Some(value = ELiteral(lit = LBool(value = false)))
      }
      if n == "String" {
        return Some(value = ELiteral(lit = LString(text = "")))
      }
      if n == "Char" {
        return Some(value = ELiteral(lit = LChar(codepoint = 0)))
      }
      if n == "Unit" {
        return Some(value = ELiteral(lit = LUnit))
      }
      None
    }
    case _ -> None
  }
}

// `f[T](...)` inside a generic whose own parameter `T` is an explicit type
// argument of the call: the parser spells the type application as an index,
// whose `T` is a name, not a type, so specialising the enclosing generic
// rewrites the call to a type application over the substituted types
// (#8280).  Only when every index is a bare name and at least one is a
// substituted parameter; any other index is a genuine value index.
func explicitTypeArgsOverParams(subst: in Map[String, TypeExpr], fn: in Expr): Option[Expr] {
  match fn.kind {
    case EIndex(recv, idxs) -> {
      if idxs.count == 0 {
        return None
      }
      val targs: List[TypeArg] = newList()
      var any = false
      for ix in idxs {
        match ix.kind {
          case EPath(p) -> {
            if p.segments.count != 1 {
              return None
            }
            match mapGet(subst, p.segments[0]) {
              case Some(te) -> {
                any = true
                targs.add(TAType(ty = te))
              }
              case None -> targs.add(TAType(ty = TypeExpr(kind = TRef(path = p), span = ix.span)))
            }
          }
          case _ -> return None
        }
      }
      if any {
        Some(value = Expr(kind = ETypeApp(fn = recv, args = targs), span = fn.span))
      } else {
        None
      }
    }
    case _ -> None
  }
}

func substQuantBinders(
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
  binders: in List[PropertyBinder],
): List[PropertyBinder] {
  val res: List[PropertyBinder] = newList()
  var i = 0
  while i < binders.count {
    val b = binders[i]
    res.add(PropertyBinder(name = b.name, ty = substTypeExpr(subst, valueSubst, b.ty), span = b.span))
    i = i + 1
  }
  return res
}

func substTypesOptExpr(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], oe: in Option[Expr]
): Option[Expr] {
  match oe {
    case Some(e) -> Some(value = substTypesExpr(subst, valueSubst, e))
    case None -> None
  }
}

func substTypesExpr(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], expr: in Expr): Expr {
  val s = expr.span
  val k = match expr.kind {
    case EParen(inner) -> EParen(inner = substTypesExpr(subst, valueSubst, inner))
    case ETuple(es) -> {
      val ne: List[Expr] = newList()
      var i = 0
      while i < es.count {
        ne.add(substTypesExpr(subst, valueSubst, es[i]))
        i = i + 1
      }
      ETuple(exprs = ne)
    }
    case EList(es) -> {
      val ne: List[Expr] = newList()
      var i = 0
      while i < es.count {
        ne.add(substTypesExpr(subst, valueSubst, es[i]))
        i = i + 1
      }
      EList(exprs = ne)
    }
    case EIf(cond, thenBranch, elseBranch, thenForm) -> {
      val ne = match elseBranch { case Some(eb) -> Some(value = substTypesEOB(subst, valueSubst, eb)); case None -> None }
      EIf(
        cond = substTypesExpr(subst, valueSubst, cond),
        thenBranch = substTypesEOB(subst, valueSubst, thenBranch),
        elseBranch = ne,
        thenForm = thenForm
      )
    }
    case EMatch(scrutinee, arms) -> {
      val na: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        val ng = match arm.guard { case Some(g) -> Some(value = substTypesExpr(subst, valueSubst, g)); case None -> None }
        na.add(
          MatchArm(
            pattern = substTypesPattern(subst, valueSubst, arm.pattern),
            guard = ng,
            body = substTypesEOB(subst, valueSubst, arm.body),
            span = arm.span
          )
        )
        i = i + 1
      }
      EMatch(scrutinee = substTypesExpr(subst, valueSubst, scrutinee), arms = na)
    }
    case EAwait(inner) -> EAwait(inner = substTypesExpr(subst, valueSubst, inner))
    case EYield(inner) -> EYield(inner = substTypesExpr(subst, valueSubst, inner))
    case ESpawn(inner) -> ESpawn(inner = substTypesExpr(subst, valueSubst, inner))
    case ETry(inner) -> ETry(inner = substTypesExpr(subst, valueSubst, inner))
    case EOld(inner) -> EOld(inner = substTypesExpr(subst, valueSubst, inner))
    case EForall(binders, whereExpr, body, bf) -> EForall(
      binders = substQuantBinders(subst, valueSubst, binders),
      whereExpr = substTypesOptExpr(subst, valueSubst, whereExpr),
      body = substTypesExpr(subst, valueSubst, body),
      bodyForm = bf
    )
    case EExists(binders, whereExpr, body, bf) -> EExists(
      binders = substQuantBinders(subst, valueSubst, binders),
      whereExpr = substTypesOptExpr(subst, valueSubst, whereExpr),
      body = substTypesExpr(subst, valueSubst, body),
      bodyForm = bf
    )
    case ELambda(lambdaParams, body) -> {
      val nps: List[LambdaParam] = newList()
      var i = 0
      while i < lambdaParams.count {
        val lp = lambdaParams[i]
        nps.add(LambdaParam(name = lp.name, ty = substTypesOptTy(subst, valueSubst, lp.ty), span = lp.span))
        i = i + 1
      }
      ELambda(lambdaParams = nps, body = substTypesBlock(subst, valueSubst, body))
    }
    case ECall(fn, args) -> {
      val na: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(e) -> na.add(CAPositional(expr = substTypesExpr(subst, valueSubst, e)))
          case CANamed(n, e, span) -> na.add(CANamed(name = n, value = substTypesExpr(subst, valueSubst, e), span = span))
        }
        i = i + 1
      }
      match scalarDefaultOfParam(subst, fn, na) {
        case Some(zero) -> zero
        case None -> match namedDefaultOfParam(subst, fn, na) {
          case Some(named) -> named
          case None -> match explicitTypeArgsOverParams(subst, fn) {
            case Some(typeApp) -> ECall(fn = typeApp, args = na)
            case None -> ECall(fn = substTypesExpr(subst, valueSubst, fn), args = na)
          }
        }
      }
    }
    case ETypeApp(fn, args) -> {
      val na: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(_) -> na.add(substTypeArg(subst, valueSubst, args[i]))
          case TAValue(e) -> na.add(TAValue(expr = substTypesExpr(subst, valueSubst, e)))
        }
        i = i + 1
      }
      ETypeApp(fn = substTypesExpr(subst, valueSubst, fn), args = na)
    }
    case EIndex(receiver, indices) -> {
      val ni: List[Expr] = newList()
      var i = 0
      while i < indices.count {
        ni.add(substTypesExpr(subst, valueSubst, indices[i]))
        i = i + 1
      }
      EIndex(receiver = substTypesExpr(subst, valueSubst, receiver), indices = ni)
    }
    case EMember(receiver, memberName) -> EMember(
      receiver = substTypesExpr(subst, valueSubst, receiver),
      memberName = memberName
    )
    case EPropagate(inner) -> EPropagate(inner = substTypesExpr(subst, valueSubst, inner))
    case EPrefix(op, operand) -> EPrefix(op = op, operand = substTypesExpr(subst, valueSubst, operand))
    case EBinop(op, lhs, rhs) -> EBinop(
      op = op,
      lhs = substTypesExpr(subst, valueSubst, lhs),
      rhs = substTypesExpr(subst, valueSubst, rhs)
    )
    case ERange(bound) -> {
      val nb = match bound {
        case RBClosed(lo, hi) -> RBClosed(
          lo = substTypesExpr(subst, valueSubst, lo),
          hi = substTypesExpr(subst, valueSubst, hi)
        )
        case RBHalfOpen(lo, hi, bareDotDot) -> RBHalfOpen(
          lo = substTypesExpr(subst, valueSubst, lo),
          hi = substTypesExpr(subst, valueSubst, hi),
          bareDotDot = bareDotDot
        )
        case RBLowerOpen(hi) -> RBLowerOpen(hi = substTypesExpr(subst, valueSubst, hi))
        case RBUpperOpen(lo) -> RBUpperOpen(lo = substTypesExpr(subst, valueSubst, lo))
      }
      ERange(bound = nb)
    }
    case EAssign(target, op, value) -> EAssign(
      target = substTypesExpr(subst, valueSubst, target),
      op = op,
      value = substTypesExpr(subst, valueSubst, value)
    )
    case EBlock(block) -> EBlock(block = substTypesBlock(subst, valueSubst, block))
    case EUnsafe(block) -> EUnsafe(block = substTypesBlock(subst, valueSubst, block))
    case EInterpolated(segments) -> {
      val ns: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segments.count {
        match segments[i] {
          case ISText(text, span) -> ns.add(ISText(text = text, span = span))
          case ISExpr(e) -> ns.add(ISExpr(expr = substTypesExpr(subst, valueSubst, e)))
        }
        i = i + 1
      }
      EInterpolated(segments = ns)
    }
    // All remaining ExprKind variants (ELiteral, ECall, EIndex, EBinOp, etc.)
    // pass through unchanged.  None of the unlisted variants embed a TypeExpr
    // directly — type annotations are carried at the statement level
    // (SLocal with a declared type) and handled by substTypesStmt.  If new
    // expression forms with embedded TypeExprs are added to ExprKind, they
    // must be listed explicitly here.
    case _ -> expr.kind
  }
  Expr(kind = k, span = s)
}

func substTypesFunctionBody(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], body: in FunctionBody
): FunctionBody {
  match body {
    case FBExpr(e) -> FBExpr(expr = substTypesExpr(subst, valueSubst, e))
    case FBBlock(b) -> FBBlock(block = substTypesBlock(subst, valueSubst, b))
  }
}

/// `clauses` with `subst` and `valueSubst` applied to the types and value parameters their expressions name: the
/// `requires:`/`ensures:` of a generic interface's method as one `impl` of it states them (docs/01 §6.1.1, #10602).
pub func substContractClauses(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], clauses: in List[ContractClause]
): List[ContractClause] {
  val res: List[ContractClause] = newList()
  for c in clauses {
    match c {
      case CCRequires(x, sp) -> res.add(CCRequires(expr = substTypesExpr(subst, valueSubst, x), span = sp))
      case CCEnsures(x, sp) -> res.add(CCEnsures(expr = substTypesExpr(subst, valueSubst, x), span = sp))
      case _ -> res.add(c)
    }
  }
  res
}

/// `fn` with each of `names` replaced by the matching entry of `args` in its parameter and result
/// types and in the type annotations of its body, keeping its name, own generics, annotations and
/// contracts.  A default method of a generic interface is copied into `impl Holder[Int] for X` this
/// way, with the interface's parameters replaced by the impl's arguments (#7791).  `fn` itself when
/// the counts differ.
pub func substGenericsInDecl(fn: in FunctionDecl, names: in List[String], args: in List[TypeExpr]): FunctionDecl {
  if names.count != args.count or names.count == 0 {
    return fn
  }
  val subst: Map[String, TypeExpr] = newMap()
  val valueSubst: Map[String, Expr] = newMap()
  var i = 0
  while i < names.count {
    subst.add(names[i], args[i])
    i = i + 1
  }
  val newParams: List[Param] = newList()
  for p in fn.params {
    newParams.add(p.copy(ty = substTypeExpr(subst, valueSubst, p.ty)))
  }
  var newRet: Option[TypeExpr] = None
  match fn.ret {
    case Some(r) -> {
      newRet = Some(value = substTypeExpr(subst, valueSubst, r))
    }
    case None -> ()
  }
  var newBody: Option[FunctionBody] = None
  match fn.body {
    case Some(b) -> {
      newBody = Some(value = substTypesFunctionBody(subst, valueSubst, b))
    }
    case None -> ()
  }
  fn.copy(params = newParams, ret = newRet, body = newBody)
}

/// `decl`, a generic function, as the non-generic `specName` with `subst`
/// and `valueSubst` applied to its signature and its whole body: the
/// declaration a specialisation is type-checked as (#7842).
/// A value-generic record's declaration with its value generic parameters
/// replaced by `valueSubst` (D169): field types, invariants, and each
/// method's parameters, result, contracts and body.  The record's type
/// parameters and each method's own generics are kept, so the result is an
/// ordinary type-generic record named `specName`.
pub func specializeRecordValues(decl: in RecordDecl, specName: in String, valueSubst: in Map[String, Expr]): RecordDecl {
  val noTypes: Map[String, TypeExpr] = newMap()
  val typeParams: List[GenericParam] = newList()
  match decl.generics {
    case Some(g) -> {
      for gp in g.params {
        match gp {
          case GPType(_, _) -> typeParams.add(gp)
          case GPValue(_, _, _) -> ()
        }
      }
    }
    case None -> ()
  }
  val generics: Option[GenericParams] = match decl.generics {
    case Some(g) -> if typeParams.count > 0 {
      Some(value = g.copy(params = typeParams))
    } else {
      None
    }
    case None -> None
  }
  val members: List[RecordMember] = newList()
  for m in decl.members {
    match m {
      case RMField(fd) -> members.add(
        RMField(
          field = fd.copy(
            ty = substTypeExpr(noTypes, valueSubst, fd.ty),
            dflt = match fd.dflt {
              case Some(d) -> Some(value = substExprValue(valueSubst, d))
              case None -> None
            }
          )
        )
      )
      case RMInvariant(inv) -> members.add(RMInvariant(inv = inv.copy(expr = substExprValue(valueSubst, inv.expr))))
      case RMFunc(fn) -> members.add(RMFunc(fn = substValueGenericsInMethod(fn, valueSubst)))
    }
  }
  decl.copy(name = specName, generics = generics, members = members)
}

func substValueGenericsInMethod(fn: in FunctionDecl, valueSubst: in Map[String, Expr]): FunctionDecl {
  val noTypes: Map[String, TypeExpr] = newMap()
  val params: List[Param] = newList()
  for p in fn.params {
    params.add(
      p.copy(
        ty = substTypeExpr(noTypes, valueSubst, p.ty),
        dflt = match p.dflt { case Some(d) -> Some(value = substExprValue(valueSubst, d)); case None -> None }
      )
    )
  }
  var ret: Option[TypeExpr] = None
  match fn.ret {
    case Some(r) -> {
      ret = Some(value = substTypeExpr(noTypes, valueSubst, r))
    }
    case None -> ()
  }
  val contracts: List[ContractClause] = newList()
  for c in fn.contracts {
    contracts.add(
      match c {
        case CCRequires(e, sp) -> CCRequires(expr = substExprValue(valueSubst, e), span = sp)
        case CCEnsures(e, sp) -> CCEnsures(expr = substExprValue(valueSubst, e), span = sp)
        case CCWhen(e, sp) -> CCWhen(expr = substExprValue(valueSubst, e), span = sp)
        case CCDecreases(e, sp) -> CCDecreases(expr = substExprValue(valueSubst, e), span = sp)
        case CCRaises(_, _) -> c
      }
    )
  }
  fn.copy(params = params, ret = ret, contracts = contracts, body = substValueInBody(valueSubst, fn.body))
}

// One-shot value-generic substitution over a FunctionBody.  Replaces every
// `EPath([N])` whose name `N` is in `valueSubst` with the bound Expr.
// Skipped when the substitution map is empty (the common case for pure
// type-generic specialisations).
func substValueInBody(valueSubst: in Map[String, Expr], body: in Option[FunctionBody]): Option[FunctionBody] {
  if valueSubst.count == 0 {
    return body
  }
  // Typed `var` + assignment, not a two-arm match.
  var newBody: Option[FunctionBody] = None
  match body {
    case None -> {
    }
    case Some(fb) -> {
      newBody = Some(
        value = match fb {
          case FBBlock(blk) -> FBBlock(block = substBlockValue(valueSubst, blk))
          case FBExpr(e) -> FBExpr(expr = substExprValue(valueSubst, e))
        }
      )
    }
  }
  newBody
}
