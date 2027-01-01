//! A post-order expression rewriter over a whole source file: every
//! expression reachable from a function, method, entry, test, `val`,
//! `const` or field default is rebuilt bottom-up and then passed to `f`,
//! whose result replaces it.  A rebuilt node keeps the `nodeId` of the node it
//! replaces.  Patterns and types are left untouched, and
//! contract clauses are too unless the mapper opts in (`contracts`).
package Lyric.ContractElaborator

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser

/// The callbacks of a traversal: `expr` sees every expression bottom-up,
/// `stmt` every statement after its parts have been rebuilt.
pub record AstMapper {
  expr: (Expr) -> Expr
  stmt: (Statement) -> Statement
  /// Also rewrite `requires:`/`ensures:`/`when:`/`decreases:` clauses.
  contracts: Bool
  /// Sees every pattern bottom-up (and rewrites the expressions in range
  /// patterns); `None` leaves patterns untouched.
  pat: Option[(Pattern) -> Pattern]
  /// Also rewrite the default expression of each function parameter.
  params: Bool = false
}

func exprOnly(f: in (Expr) -> Expr): AstMapper {
  AstMapper(expr = f, stmt = { s: Statement -> s }, contracts = false, pat = None)
}

/// `mapExprsInFile` and `mapStmtsInFile` in one pass, contract clauses
/// included.
pub func mapFileAndContracts(file: in SourceFile, f: in (Expr) -> Expr, g: in (Statement) -> Statement): SourceFile {
  mapFileWith(file, AstMapper(expr = f, stmt = g, contracts = true, pat = None))
}

pub func mapExprsInFile(file: in SourceFile, f: in (Expr) -> Expr): SourceFile {
  mapFileWith(file, exprOnly(f))
}

/// A post-order statement rewriter over the same reach as `mapExprsInFile`:
/// each statement is passed to `g` after its sub-statements and expressions
/// have been rebuilt, and `g`'s result replaces it.
pub func mapStmtsInFile(file: in SourceFile, g: in (Statement) -> Statement): SourceFile {
  mapFileWith(file, AstMapper(expr = { e: Expr -> e }, stmt = g, contracts = false, pat = None))
}

/// Every expression, statement and pattern of `file` (contract clauses
/// included), each rebuilt bottom-up and passed to its callback.
pub func mapFileNodes(
  file: in SourceFile,
  f: in (Expr) -> Expr,
  g: in (Statement) -> Statement,
  h: in (Pattern) -> Pattern,
): SourceFile {
  mapFileWith(file, AstMapper(expr = f, stmt = g, contracts = true, pat = Some(h), params = true))
}

pub func mapExpr(e: in Expr, f: in (Expr) -> Expr): Expr {
  mapExprWith(e, exprOnly(f))
}

pub func mapBlock(blk: in Block, f: in (Expr) -> Expr): Block {
  mapBlockWith(blk, exprOnly(f))
}

/// Every expression, statement and pattern of one block, as `mapFileNodes`.
pub func mapBlockNodes(
  blk: in Block, f: in (Expr) -> Expr, g: in (Statement) -> Statement, h: in (Pattern) -> Pattern
): Block {
  mapBlockWith(blk, AstMapper(expr = f, stmt = g, contracts = true, pat = Some(h), params = true))
}

/// Every expression, statement and pattern of one expression, as `mapFileNodes`.
pub func mapExprNodes(
  e: in Expr, f: in (Expr) -> Expr, g: in (Statement) -> Statement, h: in (Pattern) -> Pattern
): Expr {
  mapExprWith(e, AstMapper(expr = f, stmt = g, contracts = true, pat = Some(h), params = true))
}

/// The expressions of contract clauses, each passed to `f` bottom-up.
pub func mapContractNodes(cs: in List[ContractClause], f: in (Expr) -> Expr): List[ContractClause] {
  mapContracts(cs, AstMapper(expr = f, stmt = { s: Statement -> s }, contracts = true, pat = None))
}

func mapFileWith(file: in SourceFile, m: in AstMapper): SourceFile {
  val items: List[Item] = newList()
  var i = 0
  while i < file.items.count {
    items.add(mapItem(file.items[i], m))
    i = i + 1
  }
  file.copy(items = items)
}

/// A wire member with its initialiser rebuilt (D1443): the typed IR builds those expressions, so they carry node ids like any other.
func mapWireMember(wm: in WireMember, m: in AstMapper): WireMember {
  match wm {
    case WMSingleton(n, ty, ix, sp) -> WMSingleton(name = n, ty = ty, init = mapExprWith(ix, m), span = sp)
    case WMLocal(n, ty, ix, sp) -> WMLocal(name = n, ty = ty, init = mapExprWith(ix, m), span = sp)
    case WMScoped(sc, n, ty, ix, sp) -> WMScoped(
      scopeName = sc,
      name = n,
      ty = ty,
      init = mapExprWith(ix, m),
      span = sp
    )
    case WMBind(iface, provider, sp) -> WMBind(iface = iface, provider = mapExprWith(provider, m), span = sp)
    case WMContributes(iface, n, ix, ord, sealed, form, sp) -> WMContributes(
      iface = iface,
      name = n,
      init = mapExprWith(ix, m),
      ordering = ord,
      isSealed = sealed,
      form = form,
      span = sp
    )
    case other -> other
  }
}

func mapItem(it: in Item, m: in AstMapper): Item {
  val kind: ItemKind = match it.kind {
    case IFunc(fn) -> IFunc(decl = mapFunction(fn, m))
    case IRecord(decl) -> IRecord(decl = mapRecordDecl(decl, m))
    case IExposedRec(decl) -> IExposedRec(decl = mapRecordDecl(decl, m))
    case IOpaque(decl) -> {
      val members: List[OpaqueMember] = newList()
      var i = 0
      while i < decl.members.count {
        match decl.members[i] {
          case OMField(fd) -> members.add(OMField(field = mapFieldDecl(fd, m)))
          case OMInvariant(inv) -> members.add(OMInvariant(inv = mapInvariant(inv, m)))
          case other -> members.add(other)
        }
        i = i + 1
      }
      IOpaque(
        decl = OpaqueTypeDecl(
          name = decl.name,
          generics = decl.generics,
          whereClause = decl.whereClause,
          annotations = decl.annotations,
          members = members,
          hasBody = decl.hasBody,
          span = decl.span
        )
      )
    }
    case IImpl(decl) -> {
      val members: List[ImplMember] = newList()
      var i = 0
      while i < decl.members.count {
        match decl.members[i] {
          case IMplFunc(fn) -> members.add(IMplFunc(fn = mapFunction(fn, m)))
          case other -> members.add(other)
        }
        i = i + 1
      }
      IImpl(
        decl = ImplDecl(
          generics = decl.generics,
          iface = decl.iface,
          target = decl.target,
          whereClause = decl.whereClause,
          members = members,
          span = decl.span
        )
      )
    }
    case IInterface(decl) -> {
      val members: List[InterfaceMember] = newList()
      var i = 0
      while i < decl.members.count {
        match decl.members[i] {
          case IMFunc(fn) -> members.add(IMFunc(fn = mapFunction(fn, m)))
          case IMSig(sig) -> members.add(
            IMSig(
              sig = sig.copy(params = mapParams(sig.params, m), contracts = mapContracts(sig.contracts, m))
            )
          )
          case other -> members.add(other)
        }
        i = i + 1
      }
      IInterface(
        decl = InterfaceDecl(
          name = decl.name,
          generics = decl.generics,
          whereClause = decl.whereClause,
          members = members,
          span = decl.span
        )
      )
    }
    case IProtected(decl) -> {
      val members: List[ProtectedMember] = newList()
      var i = 0
      while i < decl.members.count {
        match decl.members[i] {
          case PMEntry(ed) -> members.add(
            PMEntry(
              entryDecl = EntryDecl(
                docComments = ed.docComments,
                annotations = ed.annotations,
                visibility = ed.visibility,
                name = ed.name,
                params = mapParams(ed.params, m),
                ret = ed.ret,
                contracts = mapContracts(ed.contracts, m),
                body = mapFunctionBody(ed.body, m),
                span = ed.span,
                hasBody = ed.hasBody
              )
            )
          )
          case PMFunc(fn) -> members.add(PMFunc(fn = mapFunction(fn, m)))
          case PMField(pf) -> members.add(PMField(field = mapProtectedField(pf, m)))
          case PMInvariant(inv) -> members.add(PMInvariant(inv = inv.copy(expr = mapExprWith(inv.expr, m))))
          case other -> members.add(other)
        }
        i = i + 1
      }
      IProtected(
        decl = ProtectedTypeDecl(
          name = decl.name,
          generics = decl.generics,
          whereClause = decl.whereClause,
          members = members,
          span = decl.span
        )
      )
    }
    case IVal(decl) -> IVal(
      decl = ValDecl(
        pattern = mapPat(decl.pattern, m),
        ty = decl.ty,
        init = mapExprWith(decl.init, m),
        span = decl.span
      )
    )
    case IFixture(decl) -> IFixture(
      decl = if m.params {
        decl.copy(init = mapExprWith(decl.init, m))
      } else {
        decl
      }
    )
    case IConst(decl) -> IConst(
      decl = ConstDecl(
        name = decl.name,
        ty = decl.ty,
        init = mapExprWith(decl.init, m),
        span = decl.span
      )
    )
    case IWire(decl) -> {
      val members: List[WireMember] = newList()
      for wm in decl.members {
        members.add(mapWireMember(wm, m))
      }
      IWire(decl = WireDecl(name = decl.name, params = decl.params, members = members, span = decl.span))
    }
    case ITest(decl) -> ITest(
      decl = TestDecl(
        title = decl.title,
        body = mapBlockWith(decl.body, m),
        span = decl.span
      )
    )
    case IProperty(decl) -> IProperty(
      decl = PropertyDecl(
        title = decl.title,
        forAll = decl.forAll,
        guardExpr = mapExprOpt(decl.guardExpr, m),
        body = mapBlockWith(decl.body, m),
        span = decl.span
      )
    )
    case other -> other
  }
  Item(
    docComments = it.docComments,
    annotations = it.annotations,
    visibility = it.visibility,
    kind = kind,
    span = it.span
  )
}

func mapRecordDecl(decl: in RecordDecl, m: in AstMapper): RecordDecl {
  val members: List[RecordMember] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case RMField(fd) -> members.add(RMField(field = mapFieldDecl(fd, m)))
      case RMFunc(fn) -> members.add(RMFunc(fn = mapFunction(fn, m)))
      case RMInvariant(inv) -> members.add(RMInvariant(inv = mapInvariant(inv, m)))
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

/// Only the whole-node traversals reach a type invariant: a rewriter must not see it twice with the checks elaborated from it.
func mapInvariant(inv: in InvariantClause, m: in AstMapper): InvariantClause {
  if m.params {
    inv.copy(expr = mapExprWith(inv.expr, m))
  } else {
    inv
  }
}

func mapFieldDecl(fd: in FieldDecl, m: in AstMapper): FieldDecl {
  FieldDecl(
    docComments = fd.docComments,
    annotations = fd.annotations,
    visibility = fd.visibility,
    isMutable = fd.isMutable,
    name = fd.name,
    ty = fd.ty,
    dflt = mapExprOpt(fd.dflt, m),
    span = fd.span,
    trailingAnnotationCount = fd.trailingAnnotationCount
  )
}

func mapProtectedField(pf: in ProtectedField, m: in AstMapper): ProtectedField {
  match pf {
    case PFVar(n, ty, init, docs, anns, sp) -> PFVar(
      name = n,
      ty = ty,
      init = mapExprOpt(init, m),
      docComments = docs,
      annotations = anns,
      span = sp
    )
    case PFLet(n, ty, init, docs, anns, sp) -> PFLet(
      name = n,
      ty = ty,
      init = mapExprOpt(init, m),
      docComments = docs,
      annotations = anns,
      span = sp
    )
    case PFImmutable(fd) -> PFImmutable(field = mapFieldDecl(fd, m))
  }
}

func mapParams(ps: in List[Param], m: in AstMapper): List[Param] {
  if not m.params {
    return ps
  }
  val mapped: List[Param] = newList()
  for p in ps {
    mapped.add(
      Param(
        mode = p.mode,
        modeExplicit = p.modeExplicit,
        name = p.name,
        ty = p.ty,
        dflt = mapExprOpt(p.dflt, m),
        annotations = p.annotations,
        span = p.span
      )
    )
  }
  mapped
}

func mapFunction(fn: in FunctionDecl, m: in AstMapper): FunctionDecl {
  val body: Option[FunctionBody] = match fn.body {
    case Some(b) -> Some(value = mapFunctionBody(b, m))
    case None -> None
  }
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = mapParams(fn.params, m),
    ret = fn.ret,
    whereClause = fn.whereClause,
    contracts = mapContracts(fn.contracts, m),
    body = body,
    span = fn.span
  )
}

func mapContracts(cs: in List[ContractClause], m: in AstMapper): List[ContractClause] {
  if not m.contracts {
    return cs
  }
  val mapped: List[ContractClause] = newList()
  var i = 0
  while i < cs.count {
    mapped.add(
      match cs[i] {
        case CCRequires(e, sp) -> CCRequires(expr = mapExprWith(e, m), span = sp)
        case CCEnsures(e, sp) -> CCEnsures(expr = mapExprWith(e, m), span = sp)
        case CCWhen(e, sp) -> CCWhen(expr = mapExprWith(e, m), span = sp)
        case CCDecreases(e, sp) -> CCDecreases(expr = mapExprWith(e, m), span = sp)
        case other -> other
      }
    )
    i = i + 1
  }
  mapped
}

func mapFunctionBody(b: in FunctionBody, m: in AstMapper): FunctionBody {
  match b {
    case FBExpr(e) -> FBExpr(expr = mapExprWith(e, m))
    case FBBlock(blk) -> FBBlock(block = mapBlockWith(blk, m))
  }
}

func mapExprOpt(eo: in Option[Expr], m: in AstMapper): Option[Expr] {
  match eo {
    case Some(e) -> Some(value = mapExprWith(e, m))
    case None -> None
  }
}

func mapExprList(xs: in List[Expr], m: in AstMapper): List[Expr] {
  val acc: List[Expr] = newList()
  var i = 0
  while i < xs.count {
    acc.add(mapExprWith(xs[i], m))
    i = i + 1
  }
  acc
}

func mapEob(eob: in ExprOrBlock, m: in AstMapper): ExprOrBlock {
  match eob {
    case EOBExpr(e) -> EOBExpr(expr = mapExprWith(e, m))
    case EOBBlock(blk) -> EOBBlock(block = mapBlockWith(blk, m))
  }
}

func mapRange(rb: in RangeBound, m: in AstMapper): RangeBound {
  match rb {
    case RBClosed(lo, hi) -> RBClosed(lo = mapExprWith(lo, m), hi = mapExprWith(hi, m))
    case RBHalfOpen(lo, hi, bare) -> RBHalfOpen(lo = mapExprWith(lo, m), hi = mapExprWith(hi, m), bareDotDot = bare)
    case RBLowerOpen(hi) -> RBLowerOpen(hi = mapExprWith(hi, m))
    case RBUpperOpen(lo) -> RBUpperOpen(lo = mapExprWith(lo, m))
  }
}

func mapExprWith(e: in Expr, m: in AstMapper): Expr {
  val sp = e.span
  val rebuilt: Expr = match e.kind {
    case EInterpolated(segs) -> {
      val acc: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISText(t, tsp) -> acc.add(ISText(text = t, span = tsp))
          case ISExpr(x) -> acc.add(ISExpr(expr = mapExprWith(x, m)))
        }
        i = i + 1
      }
      mkExpr(EInterpolated(segments = acc), sp)
    }
    case EParen(inner) -> mkExpr(EParen(inner = mapExprWith(inner, m)), sp)
    case ETuple(xs) -> mkExpr(ETuple(exprs = mapExprList(xs, m)), sp)
    case EList(xs) -> mkExpr(EList(exprs = mapExprList(xs, m)), sp)
    case EIf(cond, thenB, elseB, thenForm) -> {
      val newElse: Option[ExprOrBlock] = match elseB { case Some(eb) -> Some(value = mapEob(eb, m)); case None -> None }
      mkExpr(EIf(cond = mapExprWith(cond, m), thenBranch = mapEob(thenB, m), elseBranch = newElse, thenForm = thenForm), sp)
    }
    case EMatch(scrut, arms) -> {
      val acc: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        acc.add(
          MatchArm(
            pattern = mapPat(arm.pattern, m),
            guard = mapExprOpt(arm.guard, m),
            body = mapEob(arm.body, m),
            span = arm.span
          )
        )
        i = i + 1
      }
      mkExpr(EMatch(scrutinee = mapExprWith(scrut, m), arms = acc), sp)
    }
    case EAwait(inner) -> mkExpr(EAwait(inner = mapExprWith(inner, m)), sp)
    case EYield(inner) -> mkExpr(EYield(inner = mapExprWith(inner, m)), sp)
    case ESpawn(inner) -> mkExpr(ESpawn(inner = mapExprWith(inner, m)), sp)
    case ETry(inner) -> mkExpr(ETry(inner = mapExprWith(inner, m)), sp)
    case EOld(inner) -> mkExpr(EOld(inner = mapExprWith(inner, m)), sp)
    case EForall(bs, w, body, bf) -> mkExpr(
      EForall(
        binders = bs,
        whereExpr = mapExprOpt(w, m),
        body = mapExprWith(body, m),
        bodyForm = bf
      ),
      sp
    )
    case EExists(bs, w, body, bf) -> mkExpr(
      EExists(
        binders = bs,
        whereExpr = mapExprOpt(w, m),
        body = mapExprWith(body, m),
        bodyForm = bf
      ),
      sp
    )
    case ELambda(ps, body) -> mkExpr(ELambda(lambdaParams = ps, body = mapBlockWith(body, m)), sp)
    case ECall(fn, args) -> {
      val acc: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(n, v, asp) -> acc.add(CANamed(name = n, value = mapExprWith(v, m), span = asp))
          case CAPositional(v) -> acc.add(CAPositional(expr = mapExprWith(v, m)))
        }
        i = i + 1
      }
      mkExpr(ECall(fn = mapExprWith(fn, m), args = acc), sp)
    }
    case ETypeApp(fn, targs) -> mkExpr(ETypeApp(fn = mapExprWith(fn, m), args = targs), sp)
    case EIndex(recv, idx) -> mkExpr(
      EIndex(
        receiver = mapExprWith(recv, m),
        indices = mapExprList(idx, m)
      ),
      sp
    )
    case EMember(recv, mname) -> mkExpr(
      EMember(receiver = mapExprWith(recv, m), memberName = mname),
      sp
    )
    case EPropagate(inner) -> mkExpr(EPropagate(inner = mapExprWith(inner, m)), sp)
    case EPrefix(op, x) -> mkExpr(EPrefix(op = op, operand = mapExprWith(x, m)), sp)
    case EBinop(op, l, r) -> mkExpr(
      EBinop(op = op, lhs = mapExprWith(l, m), rhs = mapExprWith(r, m)),
      sp
    )
    case ERange(rb) -> mkExpr(ERange(bound = mapRange(rb, m)), sp)
    case EAssign(t, op, v) -> mkExpr(
      EAssign(
        target = mapExprWith(t, m),
        op = op,
        value = mapExprWith(v, m)
      ),
      sp
    )
    case EBlock(blk) -> mkExpr(EBlock(block = mapBlockWith(blk, m)), sp)
    case EUnsafe(blk) -> mkExpr(EUnsafe(block = mapBlockWith(blk, m)), sp)
    case _ -> e
  }
  val fe = m.expr
  fe(Expr(kind = rebuilt.kind, span = rebuilt.span, nodeId = e.nodeId))
}

func mapBlockWith(blk: in Block, m: in AstMapper): Block {
  val acc: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    acc.add(mapStmt(blk.statements[i], m))
    i = i + 1
  }
  Block(statements = acc, span = blk.span)
}

func mapBinding(b: in LocalBinding, m: in AstMapper): LocalBinding {
  match b {
    case LBVal(pat, ty, init) -> LBVal(pat = mapPat(pat, m), ty = ty, init = mapExprWith(init, m))
    case LBLet(n, ty, init) -> LBLet(name = n, ty = ty, init = mapExprWith(init, m))
    case LBVar(n, ty, init) -> LBVar(name = n, ty = ty, init = mapExprOpt(init, m))
  }
}

func mapStmt(s: in Statement, m: in AstMapper): Statement {
  val sp = s.span
  val rebuilt = match s.kind {
    case SLocal(b) -> mkStmt(SLocal(binding = mapBinding(b, m)), sp)
    case SAssign(t, op, v) -> mkStmt(
      SAssign(target = mapExprWith(t, m), op = op, value = mapExprWith(v, m)),
      sp
    )
    case SReturn(v) -> mkStmt(SReturn(value = mapExprOpt(v, m)), sp)
    case SThrow(x) -> mkStmt(SThrow(expr = mapExprWith(x, m)), sp)
    case STry(body, catches, fin) -> {
      val acc: List[CatchClause] = newList()
      var i = 0
      while i < catches.count {
        val c = catches[i]
        acc.add(CatchClause(typeName = c.typeName, bindName = c.bindName, body = mapBlockWith(c.body, m), span = c.span))
        i = i + 1
      }
      val newFin: Option[Block] = match fin { case Some(fb) -> Some(value = mapBlockWith(fb, m)); case None -> None }
      mkStmt(STry(body = mapBlockWith(body, m), catches = acc, finally_ = newFin), sp)
    }
    case SDefer(body) -> mkStmt(SDefer(body = mapBlockWith(body, m)), sp)
    case SScope(b, body) -> mkStmt(SScope(binding = b, body = mapBlockWith(body, m)), sp)
    case SFor(label, pat, iter, body) -> mkStmt(
      SFor(
        label = label,
        pat = mapPat(pat, m),
        iter = mapExprWith(iter, m),
        body = mapBlockWith(body, m)
      ),
      sp
    )
    case SWhile(label, cond, body) -> mkStmt(
      SWhile(
        label = label,
        cond = mapExprWith(cond, m),
        body = mapBlockWith(body, m)
      ),
      sp
    )
    case SLoop(label, body) -> mkStmt(SLoop(label = label, body = mapBlockWith(body, m)), sp)
    case SInvariant(x) -> mkStmt(SInvariant(expr = mapExprWith(x, m)), sp)
    case SExpr(x) -> mkStmt(SExpr(expr = mapExprWith(x, m)), sp)
    case SRule(l, r) -> mkStmt(SRule(lhs = mapExprWith(l, m), rhs = mapExprWith(r, m)), sp)
    case _ -> s
  }
  val fs = m.stmt
  fs(Statement(kind = rebuilt.kind, span = rebuilt.span, nodeId = s.nodeId))
}

/// True when `p` holds for some expression `mapExprsInFile` would visit in
/// `file` (the same reach, contract clauses excluded), stopping at the first
/// one.  Nothing is rebuilt.  A statement-level assignment is also offered to
/// `p` as an `EAssign` expression.
pub func anyExprInFile(file: in SourceFile, p: in (Expr) -> Bool): Bool {
  for it in file.items {
    if anyInItem(it, p) {
      return true
    }
  }
  false
}

func anyInItem(it: in Item, p: in (Expr) -> Bool): Bool {
  match it.kind {
    case IFunc(fn) -> anyInFunction(fn, p)
    case IRecord(decl) -> anyInRecordDecl(decl, p)
    case IExposedRec(decl) -> anyInRecordDecl(decl, p)
    case IOpaque(decl) -> {
      for mem in decl.members {
        match mem {
          case OMField(fd) -> if anyInExprOpt(fd.dflt, p) { return true }
          case _ -> ()
        }
      }
      false
    }
    case IImpl(decl) -> {
      for mem in decl.members {
        match mem {
          case IMplFunc(fn) -> if anyInFunction(fn, p) { return true }
          case _ -> ()
        }
      }
      false
    }
    case IInterface(decl) -> {
      for mem in decl.members {
        match mem {
          case IMFunc(fn) -> if anyInFunction(fn, p) { return true }
          case _ -> ()
        }
      }
      false
    }
    case IProtected(decl) -> {
      for mem in decl.members {
        val hit = match mem {
          case PMEntry(ed) -> anyInFunctionBody(ed.body, p)
          case PMFunc(fn) -> anyInFunction(fn, p)
          case PMField(pf) -> match pf {
            case PFVar(_, _, init, _, _, _) -> anyInExprOpt(init, p)
            case PFLet(_, _, init, _, _, _) -> anyInExprOpt(init, p)
            case PFImmutable(fd) -> anyInExprOpt(fd.dflt, p)
          }
          case _ -> false
        }
        if hit {
          return true
        }
      }
      false
    }
    case IVal(decl) -> anyInExpr(decl.init, p)
    case IConst(decl) -> anyInExpr(decl.init, p)
    case ITest(decl) -> anyInBlock(decl.body, p)
    case IProperty(decl) -> anyInExprOpt(decl.guardExpr, p) or anyInBlock(decl.body, p)
    case _ -> false
  }
}

func anyInRecordDecl(decl: in RecordDecl, p: in (Expr) -> Bool): Bool {
  for mem in decl.members {
    val hit = match mem {
      case RMField(fd) -> anyInExprOpt(fd.dflt, p)
      case RMFunc(fn) -> anyInFunction(fn, p)
      case _ -> false
    }
    if hit {
      return true
    }
  }
  false
}

func anyInFunction(fn: in FunctionDecl, p: in (Expr) -> Bool): Bool {
  match fn.body {
    case Some(b) -> anyInFunctionBody(b, p)
    case None -> false
  }
}

func anyInFunctionBody(b: in FunctionBody, p: in (Expr) -> Bool): Bool {
  match b {
    case FBExpr(e) -> anyInExpr(e, p)
    case FBBlock(blk) -> anyInBlock(blk, p)
  }
}

func anyInExprOpt(eo: in Option[Expr], p: in (Expr) -> Bool): Bool {
  match eo {
    case Some(e) -> anyInExpr(e, p)
    case None -> false
  }
}

func anyInExprs(xs: in List[Expr], p: in (Expr) -> Bool): Bool {
  for x in xs {
    if anyInExpr(x, p) {
      return true
    }
  }
  false
}

func anyInEob(eob: in ExprOrBlock, p: in (Expr) -> Bool): Bool {
  match eob {
    case EOBExpr(e) -> anyInExpr(e, p)
    case EOBBlock(blk) -> anyInBlock(blk, p)
  }
}

/// True when `p` holds for `e` or an expression within it; stops at the
/// first hit.
pub func anyInExpr(e: in Expr, p: in (Expr) -> Bool): Bool {
  if p(e) {
    return true
  }
  match e.kind {
    case EInterpolated(segs) -> {
      for seg in segs {
        match seg {
          case ISExpr(x) -> if anyInExpr(x, p) { return true }
          case ISText(_, _) -> ()
        }
      }
      false
    }
    case EParen(inner) -> anyInExpr(inner, p)
    case ETuple(xs) -> anyInExprs(xs, p)
    case EList(xs) -> anyInExprs(xs, p)
    case EIf(cond, thenB, elseB, _) -> anyInExpr(cond, p) or anyInEob(thenB, p) or
      (match elseB { case Some(eb) -> anyInEob(eb, p); case None -> false })
    case EMatch(scrut, arms) -> {
      if anyInExpr(scrut, p) {
        return true
      }
      for arm in arms {
        if anyInExprOpt(arm.guard, p) or anyInEob(arm.body, p) {
          return true
        }
      }
      false
    }
    case EAwait(inner) -> anyInExpr(inner, p)
    case EYield(inner) -> anyInExpr(inner, p)
    case ESpawn(inner) -> anyInExpr(inner, p)
    case ETry(inner) -> anyInExpr(inner, p)
    case EOld(inner) -> anyInExpr(inner, p)
    case EForall(_, w, body, _) -> anyInExprOpt(w, p) or anyInExpr(body, p)
    case EExists(_, w, body, _) -> anyInExprOpt(w, p) or anyInExpr(body, p)
    case ELambda(_, body) -> anyInBlock(body, p)
    case ECall(fn, args) -> {
      if anyInExpr(fn, p) {
        return true
      }
      for a in args {
        val v = match a { case CANamed(_, x, _) -> x; case CAPositional(x) -> x }
        if anyInExpr(v, p) {
          return true
        }
      }
      false
    }
    case ETypeApp(fn, _) -> anyInExpr(fn, p)
    case EIndex(recv, idx) -> anyInExpr(recv, p) or anyInExprs(idx, p)
    case EMember(recv, _) -> anyInExpr(recv, p)
    case EPropagate(inner) -> anyInExpr(inner, p)
    case EPrefix(_, x) -> anyInExpr(x, p)
    case EBinop(_, l, r) -> anyInExpr(l, p) or anyInExpr(r, p)
    case ERange(rb) -> match rb {
      case RBClosed(lo, hi) -> anyInExpr(lo, p) or anyInExpr(hi, p)
      case RBHalfOpen(lo, hi, _) -> anyInExpr(lo, p) or anyInExpr(hi, p)
      case RBLowerOpen(hi) -> anyInExpr(hi, p)
      case RBUpperOpen(lo) -> anyInExpr(lo, p)
    }
    case EAssign(t, _, v) -> anyInExpr(t, p) or anyInExpr(v, p)
    case EBlock(blk) -> anyInBlock(blk, p)
    case EUnsafe(blk) -> anyInBlock(blk, p)
    case _ -> false
  }
}

/// True when `p` holds for an expression within `blk`; stops at the first
/// hit.
pub func anyInBlock(blk: in Block, p: in (Expr) -> Bool): Bool {
  for s in blk.statements {
    if anyInStmt(s, p) {
      return true
    }
  }
  false
}

func anyInStmt(s: in Statement, p: in (Expr) -> Bool): Bool {
  match s.kind {
    case SLocal(b) -> match b {
      case LBVal(_, _, init) -> anyInExpr(init, p)
      case LBLet(_, _, init) -> anyInExpr(init, p)
      case LBVar(_, _, init) -> anyInExprOpt(init, p)
    }
    // A statement-level assignment is offered to `p` as the `EAssign` it would
    // be in expression position, so a predicate on assignment operators (`s += x`
    // as a statement, #8652) sees it.
    case SAssign(t, op, v) -> p(Expr(kind = EAssign(target = t, op = op, value = v), span = s.span)) or anyInExpr(t, p) or
      anyInExpr(v, p)
    case SReturn(v) -> anyInExprOpt(v, p)
    case SThrow(x) -> anyInExpr(x, p)
    case STry(body, catches, fin) -> {
      if anyInBlock(body, p) {
        return true
      }
      for c in catches {
        if anyInBlock(c.body, p) {
          return true
        }
      }
      match fin {
        case Some(fb) -> anyInBlock(fb, p)
        case None -> false
      }
    }
    case SDefer(body) -> anyInBlock(body, p)
    case SScope(_, body) -> anyInBlock(body, p)
    case SFor(_, _, iter, body) -> anyInExpr(iter, p) or anyInBlock(body, p)
    case SWhile(_, cond, body) -> anyInExpr(cond, p) or anyInBlock(body, p)
    case SLoop(_, body) -> anyInBlock(body, p)
    case SInvariant(x) -> anyInExpr(x, p)
    case SExpr(x) -> anyInExpr(x, p)
    case SRule(l, r) -> anyInExpr(l, p) or anyInExpr(r, p)
    case _ -> false
  }
}

func mapPat(p: in Pattern, m: in AstMapper): Pattern {
  match m.pat {
    case None -> p
    case Some(f) -> {
      val rebuilt = mapPatChildren(p, m)
      f(Pattern(kind = rebuilt.kind, span = rebuilt.span, nodeId = p.nodeId))
    }
  }
}

func mapPats(ps: in List[Pattern], m: in AstMapper): List[Pattern] {
  val res: List[Pattern] = newList()
  for q in ps {
    res.add(mapPat(q, m))
  }
  res
}

func mapPatChildren(p: in Pattern, m: in AstMapper): Pattern {
  val sp = p.span
  match p.kind {
    case PRange(lo, inc, hi, bare) -> mkPat(
      PRange(
        lo = mapExprWith(lo, m),
        inclusive = inc,
        hi = mapExprWith(hi, m),
        bareDotDot = bare
      ),
      sp
    )
    case PBinding(name, inner) -> {
      val ni = match inner { case Some(ip) -> Some(mapPat(ip, m)); case None -> None }
      mkPat(PBinding(name = name, inner = ni), sp)
    }
    case PConstructor(head, args) -> mkPat(PConstructor(head = head, args = mapPats(args, m)), sp)
    case PRecord(head, fields, rest) -> {
      val nf: List[RecordPatternField] = newList()
      for f in fields {
        match f {
          case RPFNamed(name, fp, fsp) -> nf.add(RPFNamed(name = name, pattern = mapPat(fp, m), span = fsp))
          case RPFShort(name, fsp) -> nf.add(RPFShort(name = name, span = fsp))
        }
      }
      mkPat(PRecord(head = head, fields = nf, ignoreRest = rest), sp)
    }
    case PTuple(ps) -> mkPat(PTuple(patterns = mapPats(ps, m)), sp)
    case PParen(inner) -> mkPat(PParen(inner = mapPat(inner, m)), sp)
    case PTypeTest(inner, ty) -> mkPat(PTypeTest(inner = mapPat(inner, m), ty = ty), sp)
    case POr(ps) -> mkPat(POr(patterns = mapPats(ps, m)), sp)
    case _ -> p
  }
}
