//! mono_expr.l - Lyric.Tir.Mono: the rewrite of a body (docs/70 §7.2, D500).
//!
//! One traversal serves both a non-generic body (nothing to substitute: its generic calls and
//! constructions become instances) and a generic body read at its arguments (`Subst`).  Every
//! type goes through `mTy`; a call, global, construction, field, case pattern and method index
//! that names a generic declaration is redirected to the instance the node's own types and type
//! arguments fix.
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build

func mLocal(c: in MCtx, s: in Subst, d: in LocalDecl): LocalDecl {
  LocalDecl(id = d.id, name = d.name, ty = mTy(c, s, d.ty), mutable = d.mutable)
}

func mLocals(c: in MCtx, s: in Subst, ds: in List[LocalDecl]): List[LocalDecl] {
  val res: List[LocalDecl] = newList()
  for d in ds {
    res.add(mLocal(c, s, d))
  }
  res
}

func mOptExpr(c: in MCtx, s: in Subst, o: in Option[TExpr]): Option[TExpr] {
  match o {
    case Some(e) -> Some(value = mExpr(c, s, e))
    case None -> None
  }
}

func mExprs(c: in MCtx, s: in Subst, xs: in List[TExpr]): List[TExpr] {
  val res: List[TExpr] = newList()
  for x in xs {
    res.add(mExpr(c, s, x))
  }
  res
}

func mHost(c: in MCtx, s: in Subst, m: in HostMemberRef): HostMemberRef {
  m.copy(
    owner = HostTypeRef(name = m.owner.name, args = mTys(c, s, m.owner.args)),
    params = mParamTys(c, s, m.params),
    ret = mTy(c, s, m.ret),
    typeArgs = mTys(c, s, m.typeArgs)
  )
}

/// The record or case symbol `sym` as the instance the type `ty` (read at `s`) fixes: a case of a
/// union applied to arguments is that union instance's case, a record applied to arguments the
/// record instance, anything else `sym`.
func instCtorSym(c: in MCtx, s: in Subst, sym: in SymbolId, ty: in Ty): SymbolId {
  match sTy(s, ty) {
    case TNamed(tsym, targs) -> {
      if targs.count == 0 {
        return sym
      }
      val a = iTys(c, targs)
      match mapGet(c.caseParent, sym.id) {
        case Some(parent) -> instCase(c, parent, sym, a)
        case None -> match instType(c, tsym, a) { case Some(i) -> i; case None -> sym }
      }
    }
    case _ -> sym
  }
}

/// The field `f` of a value of type `recvTy`: when that type is an instance of the field's owner the
/// owner is the instance.
func mField(c: in MCtx, s: in Subst, recvTy: in Ty, f: in FieldRef): FieldRef {
  match sTy(s, recvTy) {
    case TNamed(tsym, targs) -> if targs.count > 0 and symbolIdEq(tsym, f.owner) {
      match instType(c, tsym, iTys(c, targs)) {
        case Some(i) -> FieldRef(owner = i, name = f.name, index = f.index)
        case None -> f
      }
    } else {
      f
    }
    case _ -> f
  }
}

func mIndexKind(c: in MCtx, s: in Subst, recvTy: in Ty, how: in IndexKind): IndexKind {
  match how {
    case IkMethod(sym) -> match sTy(s, recvTy) {
      case TNamed(_, targs) -> match instCallee(c, sym, iTys(c, targs)) {
        case Some(i) -> IkMethod(sym = i)
        case None -> how
      }
      case _ -> how
    }
    case IkHost(m) -> IkHost(member = mHost(c, s, m))
    case _ -> how
  }
}

func mCallee(c: in MCtx, s: in Subst, callee: in Callee): Callee {
  match callee {
    case Direct(sym, targs) -> {
      val ta = mTys(c, s, targs)
      match instCallee(c, sym, ta) {
        case Some(i) -> Direct(sym = i, typeArgs = newList())
        case None -> Direct(sym = sym, typeArgs = ta)
      }
    }
    case Interface(iface, ifaceArgs, method, targs) -> {
      val ia = mTys(c, s, ifaceArgs)
      val ta = mTys(c, s, targs)
      if ia.count == 0 {
        return Interface(iface = iface, ifaceArgs = ia, method = method, typeArgs = ta)
      }
      // The call names the instance of the interface and of its method: no interface argument is left.
      if not anyParam(ia) {
        match instType(c, iface, ia) {
          case Some(ii) -> match instIfaceMethod(c, iface, ia, method) {
            case Some(mi) -> return Interface(iface = ii, ifaceArgs = newList(), method = mi, typeArgs = ta)
            case None -> ()
          }
          case None -> ()
        }
      }
      noteUnresolved(c, "generic interface call")
      Interface(iface = iface, ifaceArgs = ia, method = method, typeArgs = ta)
    }
    case Indirect(fv) -> Indirect(fnValue = mExpr(c, s, fv))
    case Extern(m) -> Extern(member = mHost(c, s, m))
    case Intrinsic(_) -> callee
  }
}

/// A call through an interface method at closed type arguments is noted for `instantiateIfaceMethods` (D901).
func noteIfaceCallee(c: in MCtx, callee: in Callee): Unit {
  match callee {
    case Interface(iface, ifaceArgs, method, targs) -> {
      if targs.count == 0 or ifaceArgs.count > 0 or anyParam(targs) {
        return
      }
      val key = tyKeys(c, targs)
      val ck = toString(iface.id) + "." + toString(method.id) + "[" + key + "]"
      if not c.ifaceCallKeys.containsKey(ck) {
        c.ifaceCallKeys.add(ck, true)
        c.ifaceCalls.add(IfaceCallInfo(iface = iface, method = method, typeArgs = targs, key = key))
      }
    }
    case _ -> ()
  }
}

func mArg(c: in MCtx, s: in Subst, a: in TArg): TArg {
  match a {
    case TArgIn(v) -> TArgIn(value = mExpr(c, s, v))
    case TArgOut(p) -> TArgOut(place = mPlace(c, s, p))
    case TArgInout(p) -> TArgInout(place = mPlace(c, s, p))
  }
}

func mPlace(c: in MCtx, s: in Subst, p: in TPlace): TPlace {
  val k: TPlaceKind = match p.kind {
    case PlLocal(_) -> p.kind
    case PlGlobal(_) -> p.kind
    case PlField(recv, f) -> PlField(recv = mExpr(c, s, recv), field = mField(c, s, recv.ty, f))
    case PlIndex(recv, idx, how) -> PlIndex(
      recv = mExpr(c, s, recv),
      idx = mExpr(c, s, idx),
      how = mIndexKind(c, s, recv.ty, how)
    )
  }
  TPlace(ty = mTy(c, s, p.ty), kind = k, span = p.span, rangeSubject = p.rangeSubject)
}

func mConv(c: in MCtx, s: in Subst, k: in ConvKind): ConvKind {
  match k {
    case CvBoxToHost(h) -> CvBoxToHost(host = HostTypeRef(name = h.name, args = mTys(c, s, h.args)))
    case _ -> k
  }
}

/// An upcast to an instance of a generic interface names the instance, as `Callee.Interface` does (D513): the node's
/// type is the instance once mapped, so the interface the conversion carries follows it.
func mUpcastIface(c: in MCtx, s: in Subst, k: in ConvKind, ty: in Ty): ConvKind {
  match k {
    case CvUpcast(i) -> match ty {
      case TNamed(orig, oargs) -> if symbolIdEq(orig, i) and oargs.count > 0 {
        match mTy(c, s, ty) {
          case TNamed(inst, _) -> CvUpcast(iface = inst)
          case _ -> k
        }
      } else {
        mConv(c, s, k)
      }
      case _ -> mConv(c, s, k)
    }
    case _ -> mConv(c, s, k)
  }
}

func mLit(c: in MCtx, s: in Subst, e: in TExpr, owner: in SymbolId, index: in Int): TExprKind {
  if symbolIdEq(owner, s.owner) and index >= 0 and index < s.args.count {
    match s.args[index] {
      case TLen(n) -> return XLit(lit = TLInt(value = n.toLong()))
      case _ -> ()
    }
  }
  // A member of a generic type that the JVM policy keeps as declared (`MonoFunctionsOnly`, one erased member of its class) is rewritten
  // under no substitution, so its value parameter keeps its reference: no instance exists for it to have a length in.
  if c.functionsOnly and s.owner.id <= 0 {
    return e.kind
  }
  addDiag(
    c,
    "I0007",
    "a value-generic parameter " + toString(index) + " of " + symKey(c, owner) + " has no length in this instance",
    Some(value = owner)
  )
  e.kind
}

func mArms(c: in MCtx, s: in Subst, arms: in List[TArm]): List[TArm] {
  val res: List[TArm] = newList()
  for a in arms {
    res.add(TArm(pat = mPat(c, s, a.pat), guard = mOptExpr(c, s, a.guard), body = mExpr(c, s, a.body)))
  }
  res
}

func mPat(c: in MCtx, s: in Subst, p: in TPat): TPat {
  val k: TPatKind = match p.kind {
    case TpWild -> p.kind
    case TpBind(d, inner) -> TpBind(
      decl = mLocal(c, s, d),
      inner = match inner {
        case Some(i) -> Some(value = mPat(c, s, i))
        case None -> None
      }
    )
    case TpLit(_) -> p.kind
    case TpRange(_, _, _) -> p.kind
    case TpCtor(sym, args) -> {
      val subs: List[TPat] = newList()
      for a in args {
        subs.add(mPat(c, s, a))
      }
      TpCtor(sym = instCtorSym(c, s, sym, p.ty), args = subs)
    }
    case TpRecord(sym, fields) -> {
      val fs: List[TFieldPat] = newList()
      for f in fields {
        fs.add(TFieldPat(field = mField(c, s, p.ty, f.field), pat = mPat(c, s, f.pat)))
      }
      TpRecord(sym = instCtorSym(c, s, sym, p.ty), fields = fs)
    }
    case TpTuple(elems) -> {
      val es: List[TPat] = newList()
      for e in elems {
        es.add(mPat(c, s, e))
      }
      TpTuple(elems = es)
    }
    case TpTypeTest(inner, ty) -> TpTypeTest(inner = mPat(c, s, inner), ty = mTy(c, s, ty))
    case TpOr(alts) -> {
      val altList: List[TPat] = newList()
      for a in alts {
        altList.add(mPat(c, s, a))
      }
      TpOr(alts = altList)
    }
    case TpConst(_) -> p.kind
  }
  TPat(id = nid(c, s, p.id), ty = mTy(c, s, p.ty), span = p.span, kind = k)
}

/// Whether `t` was written as a type parameter.
func isTyParamTy(t: in Ty): Bool {
  match t {
    case TParam(_, _) -> true
    case _ -> false
  }
}

/// Whether `e` reads an array out of a place that a later write could change.
func isArrayPlaceRead(e: in TExpr): Bool {
  match e.ty {
    case TArray(_, _) -> match e.kind {
      case XLocal(_) -> true
      case XField(_, _) -> true
      case XIndex(_, _, _) -> true
      case _ -> false
    }
    case _ -> false
  }
}

/// The mapped expression `m` as the value of a store: an array read of a place is copied, and a `{ }` block, an `if` or a
/// `match` yielding one is copied at each branch's value.
func copyStored(c: in MCtx, m: in TExpr): TExpr {
  if isArrayPlaceRead(m) {
    return TExpr(id = freshNode(c), ty = m.ty, span = m.span, kind = XArrayCopy(inner = m))
  }
  match m.kind {
    case XBlock(stmts, tail) -> match tail {
      case Some(t) -> m.copy(
        kind = XBlock(stmts = stmts, tail = Some(value = copyStored(c, t)))
      )
      case None -> m
    }
    case XIf(cond, t, f) -> m.copy(
      kind = XIf(
        cond = cond,
        thenBranch = copyStored(c, t),
        elseBranch = match f {
          case Some(x) -> Some(value = copyStored(c, x))
          case None -> None
        }
      )
    )
    case XMatch(scrut, arms, exh) -> {
      val copied: List[TArm] = newList()
      for a in arms {
        copied.add(TArm(pat = a.pat, guard = a.guard, body = copyStored(c, a.body)))
      }
      m.copy(kind = XMatch(scrutinee = scrut, arms = copied, exhaustive = exh))
    }
    case _ -> m
  }
}

/// `v` copied the value of a store (an initialiser, an assignment, a field of a record, a returned value).  The checker marks
/// the array copy sites (D167) of a body it sees at an array type; a generic body is checked at `T`, where nothing is
/// marked, so an instance at `T = array[N, E]` whose stored value is a read of a place copies it here, as the AST path's
/// re-check of the specialisation does, and the stored array never shares storage with its source.
func mStored(c: in MCtx, s: in Subst, v: in TExpr): TExpr {
  val m = mExpr(c, s, v)
  match m.ty {
    case TArray(_, _) -> if isTyParamTy(v.ty) { copyStored(c, m) } else { m }
    case _ -> m
  }
}

func mStoredOpt(c: in MCtx, s: in Subst, o: in Option[TExpr]): Option[TExpr] {
  match o {
    case Some(e) -> Some(value = mStored(c, s, e))
    case None -> None
  }
}

func mStoredList(c: in MCtx, s: in Subst, xs: in List[TExpr]): List[TExpr] {
  val res: List[TExpr] = newList()
  for x in xs {
    res.add(mStored(c, s, x))
  }
  res
}

func mStmt(c: in MCtx, s: in Subst, st: in TStmt): TStmt {
  val k: TStmtKind = match st.kind {
    case TsLet(pat, init) -> TsLet(pat = mPat(c, s, pat), init = mStored(c, s, init))
    case TsVar(d, init) -> TsVar(decl = mLocal(c, s, d), init = mStoredOpt(c, s, init))
    case TsExpr(e) -> TsExpr(expr = mExpr(c, s, e))
    case TsReturn(v) -> TsReturn(value = mStoredOpt(c, s, v))
    case TsBreak(_) -> st.kind
    case TsContinue(_) -> st.kind
    case TsThrow(e) -> TsThrow(expr = mExpr(c, s, e))
    case TsTry(body, catches, fin) -> {
      val cs: List[TCatch] = newList()
      for ct in catches {
        cs.add(
          TCatch(
            binding = match ct.binding { case Some(b) -> Some(value = mLocal(c, s, b)); case None -> None },
            exceptionType = ct.exceptionType,
            body = mExpr(c, s, ct.body)
          )
        )
      }
      TsTry(body = mExpr(c, s, body), catches = cs, finallyBody = mOptExpr(c, s, fin))
    }
    case TsDefer(b) -> TsDefer(body = mExpr(c, s, b))
    case TsScope(b, body) -> TsScope(
      binding = match b {
        case Some(d) -> Some(value = mLocal(c, s, d))
        case None -> None
      },
      body = mExpr(c, s, body)
    )
    case TsFor(label, pat, iter, body) -> TsFor(
      label = label,
      pat = mPat(c, s, pat),
      iter = mExpr(c, s, iter),
      body = mExpr(c, s, body)
    )
    case TsWhile(label, cond, body) -> TsWhile(
      label = label,
      cond = mExpr(c, s, cond),
      body = mExpr(c, s, body)
    )
    case TsLoop(label, body) -> TsLoop(label = label, body = mExpr(c, s, body))
    case TsInvariant(e, t) -> TsInvariant(expr = mExpr(c, s, e), text = t)
  }
  TStmt(id = nid(c, s, st.id), span = st.span, kind = k)
}

/// The instance `inst` of a generic type, if the pass made one.
func instanceInfoOf(c: in MCtx, inst: in SymbolId): Option[InstanceInfo] {
  for i in c.instList {
    if symbolIdEq(i.inst, inst) {
      return Some(value = i)
    }
  }
  None
}

/// Whether a generic record's structural `==` can compare a field of type `t` once a type argument is bound to it
/// (D889): a scalar (a `Float`/`Double` leaf is given the `NaN` rule of D172 by `floatLeafEq`), a `List` or a slice (the
/// backends compare it by contents, at the type, as they do where it is written), a record with an `__lyric_eq_`
/// function, or an instance of a generic record whose arguments are all such.  An array, a tuple, a union or a distinct
/// type is compared by shape, so those keep the built-in `IoEq`.
func eqPlainAt(c: in MCtx, t: in Ty): Bool {
  match t {
    case TPrim(_) -> true
    case TSlice(_) -> true
    case TExtern(h) -> isSome(collectionNameOfHost(h.name))
    case TNamed(sym, targs) -> {
      if targs.count > 0 {
        return isSome(eqAppliedTemplate(c, sym, targs))
      }
      match mapGet(c.eqFns, sym.id) {
        case Some(fd) -> return fd.typeParams.count == 0
        case None -> ()
      }
      match instanceInfoOf(c, sym) {
        case Some(info) -> match mapGet(c.eqFns, info.origin.id) {
          case Some(tmpl) -> {
            if tmpl.typeParams.count != info.args.count {
              return false
            }
            for a in info.args {
              if not eqPlainAt(c, a) {
                return false
              }
            }
            true
          }
          case None -> false
        }
        case None -> false
      }
    }
    case _ -> false
  }
}

/// The equality template of the generic record `rec` applied to `targs`, when the application is closed and every argument compares
/// plainly: under the functions-only policies a generic record stays one type (`Box[Int]` is `TNamed(Box, [Int])`), so no instance
/// symbol names it.
func eqAppliedTemplate(c: in MCtx, rec: in SymbolId, targs: in List[Ty]): Option[TFnDecl] {
  // The JVM's lowering compares an application of a generic record by its own structural rules, and has no class for the function.
  if c.functionsOnly and not c.ownParamInstances {
    return None
  }
  val tmpl = match mapGet(c.eqFns, rec.id) { case Some(t) -> t; case None -> return None }
  if tmpl.typeParams.count != targs.count or anyParam(targs) {
    return None
  }
  for a in targs {
    if not eqPlainAt(c, a) {
      return None
    }
  }
  Some(value = tmpl)
}

/// The equality function of `rec` applied to `targs` (functions-only policies): the template instantiated at them, named by the
/// arguments and a number per distinct application so two applications that spell alike stay apart (D889).
func eqFnOfApplied(c: in MCtx, rec: in SymbolId, targs: in List[Ty]): Option[SymbolId] {
  val tmpl = match eqAppliedTemplate(c, rec, targs) { case Some(t) -> t; case None -> return None }
  val appKey = symKey(c, rec) + "|" + tyKeys(c, targs)
  val num = match mapGet(c.eqApplied, appKey) {
    case Some(n) -> n
    case None -> {
      val n = c.eqApplied.count + 1
      c.eqApplied.add(appKey, n)
      n
    }
  }
  val fsym = match eqInstSym(c, tmpl, targs, SymbolId(id = num)) { case Some(f) -> f; case None -> return None }
  if not c.eqUsed.containsKey(fsym.id) {
    addEqFn(c, fsym, Subst(owner = tmpl.sym, args = targs, fresh = true), tmpl)
  }
  Some(value = fsym)
}

/// `key` with every character that is not a letter or a digit replaced by `_`.
func sanitizedKey(key: in String): String {
  var res = ""
  var i = 0
  while i < key.length {
    val ch = key.substring(i, 1)
    val keep = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9")
    res = res + (if keep { ch } else { "_" })
    i = i + 1
  }
  res
}

/// The symbol of the equality function of the record instance `info`: the generic one's key with the arguments in its
/// name (`Pkg::__lyric_eq_Box__Int_412(Box,Box)`), a top-level function key.  The characters of a type key that are not
/// letters or digits are lost in the name, so two instances could spell alike; the instance's own symbol id, which is
/// unique, ends the name and makes it injective.  None for a key of another shape.
func eqInstSym(c: in MCtx, tmpl: in TFnDecl, args: in List[Ty], inst: in SymbolId): Option[SymbolId] {
  val base = symKey(c, tmpl.sym)
  var sep = -1
  var open = -1
  var i = 0
  while i < base.length and open < 0 {
    val ch = base.substring(i, 1)
    if ch == "(" {
      open = i
    } else if ch == ":" and sep < 0 {
      sep = i
    }
    i = i + 1
  }
  if sep < 0 or open <= sep + 2 {
    return None
  }
  val key = base.substring(0, open) + "__" + sanitizedKey(tyKeys(c, args)) + "_" + toString(inst.id) +
    base.substring(open, base.length - open)
  Some(value = internDefPathKey(c.interner, key))
}

/// `emitted` added to the output once, with its signature entry, under the name `sym`.
func addEqFn(c: in MCtx, sym: in SymbolId, s: in Subst, d: in TFnDecl): Unit {
  c.eqUsed.add(sym.id, true)
  // `cur` is the symbol whose body is being rewritten; writing this function changes it, and an unresolved generic met
  // after this call must still be charged to the function the call is in.
  val here = c.cur[0]
  val wasEq = c.inEqFn[0]
  c.inEqFn[0] = true
  val emitted = mFnDecl(c, s, sym, d)
  c.inEqFn[0] = wasEq
  c.cur[0] = here
  val ps: List[TParamTy] = newList()
  for p in emitted.params {
    ps.add(TParamTy(mode = p.mode, ty = p.local.ty))
  }
  c.outFns.add(emitted)
  c.outSyms.add(
    TSymEntry(
      sym = sym,
      kind = TSkFunc,
      typeParamCount = 0,
      sig = Some(value = TSig(typeParamCount = 0, params = ps, ret = emitted.ret, isAsync = false)),
      fields = newList(),
      ty = None,
      mutable = false
    )
  )
  c.outNames.add(sym.id, symKey(c, sym))
}

/// The equality function a record type `rec` has, as the symbol to call: the record's own `__lyric_eq_` function, or,
/// for an instance of a generic record whose arguments compare plainly, that function instantiated at them (D889).
func eqFnOf(c: in MCtx, rec: in SymbolId): Option[SymbolId] {
  match mapGet(c.eqFns, rec.id) {
    case Some(fd) -> {
      if fd.typeParams.count > 0 {
        return None
      }
      if not c.eqUsed.containsKey(fd.sym.id) {
        addEqFn(c, fd.sym, Subst(owner = fd.sym, args = newList(), fresh = true), fd)
      }
      return Some(value = fd.sym)
    }
    case None -> ()
  }
  val info = match instanceInfoOf(c, rec) { case Some(i) -> i; case None -> return None }
  val tmpl = match mapGet(c.eqFns, info.origin.id) { case Some(t) -> t; case None -> return None }
  if tmpl.typeParams.count != info.args.count or not eqPlainAt(c, TNamed(sym = rec, args = newList())) {
    return None
  }
  val fsym = match eqInstSym(c, tmpl, info.args, rec) { case Some(f) -> f; case None -> return None }
  if not c.eqUsed.containsKey(fsym.id) {
    addEqFn(c, fsym, Subst(owner = tmpl.sym, args = info.args, fresh = true), tmpl)
  }
  Some(value = fsym)
}

/// `a == b` on two arrays whose elements are records (or arrays of them): a backend compares the elements through each record's own
/// `__lyric_eq_` function, so the function is added to the output here, as a call of it would have.
func noteArrayEqRecords(c: in MCtx, callee: in Callee, args: in List[TArg]): Unit {
  match callee {
    case Intrinsic(op) -> match op { case IoEq -> (); case IoNeq -> (); case _ -> return }
    case _ -> return
  }
  if args.count != 2 {
    return
  }
  match args[0] {
    case TArgIn(v) -> noteArrayElemEq(c, v.ty)
    case _ -> ()
  }
}

func noteArrayElemEq(c: in MCtx, t: in Ty): Unit {
  match t {
    case TArray(_, el) -> match el {
      case TNamed(sym, targs) -> if targs.count == 0 {
        match eqFnOf(c, sym) {
          case Some(_) -> ()
          case None -> ()
        }
      }
      case TArray(_, _) -> noteArrayElemEq(c, el)
      case _ -> ()
    }
    case _ -> ()
  }
}

func freshMonoLocal(c: in MCtx, name: in String, ty: in Ty): LocalDecl {
  val n = c.nextLocal[0]
  c.nextLocal[0] = n + 1
  LocalDecl(id = LocalId(id = n), name = name, ty = ty, mutable = false)
}

func eqCall(c: in MCtx, a: in TExpr, b: in TExpr, sp: in Span): TExpr {
  val two: List[TArg] = newList()
  two.add(TArgIn(value = a))
  two.add(TArgIn(value = b))
  TExpr(id = freshNode(c), ty = tyBool(), span = sp, kind = XCall(callee = Intrinsic(op = IoEq), args = two))
}

func notCall(c: in MCtx, x: in TExpr, sp: in Span): TExpr {
  val one: List[TArg] = newList()
  one.add(TArgIn(value = x))
  TExpr(id = freshNode(c), ty = tyBool(), span = sp, kind = XCall(callee = Intrinsic(op = IoNot), args = one))
}

func localRead(c: in MCtx, d: in LocalDecl, sp: in Span): TExpr {
  TExpr(id = freshNode(c), ty = d.ty, span = sp, kind = XLocal(local = d.id))
}

func letLocal(c: in MCtx, d: in LocalDecl, init: in TExpr): TStmt {
  val pat = TPat(id = freshNode(c), ty = d.ty, span = init.span, kind = TpBind(decl = d, inner = None))
  TStmt(id = freshNode(c), span = init.span, kind = TsLet(pat = pat, init = init))
}

/// A leaf of a record's structural `==` written at a type parameter (the builder wrote one `IoEq` at `T`), where `T` is now
/// a `Float` or `Double`: equal when `==` holds or both are `NaN` (D172), as `Lyric.Tir.Build.floatEqCore` writes a leaf
/// declared `Float`.  Only inside an instance of the record's equality function: a user's `a == b` at `T` keeps the IEEE rule.
func floatLeafEq(
  c: in MCtx, e: in TExpr, callee: in Callee, args: in List[TArg], mc: in Callee, mapped: in List[TArg]
): Option[TExprKind] {
  if not c.inEqFn[0] {
    return None
  }
  val negate = match mc {
    case Intrinsic(op) -> match op { case IoEq -> false; case IoNeq -> true; case _ -> return None }
    case _ -> return None
  }
  if args.count != 2 or mapped.count != 2 {
    return None
  }
  val orig = match args[0] { case TArgIn(v) -> v; case _ -> return None }
  match orig.ty {
    case TParam(_, _) -> ()
    case _ -> return None
  }
  val a = match mapped[0] { case TArgIn(v) -> v; case _ -> return None }
  val b = match mapped[1] { case TArgIn(v) -> v; case _ -> return None }
  match a.ty {
    case TPrim(k) -> match k { case TPFloat -> (); case TPDouble -> (); case _ -> return None }
    case _ -> return None
  }
  val sp = e.span
  val ad = freshMonoLocal(c, "__feq_a", a.ty)
  val bd = freshMonoLocal(c, "__feq_b", b.ty)
  val stmts: List[TStmt] = newList()
  stmts.add(letLocal(c, ad, a))
  stmts.add(letLocal(c, bd, b))
  val same = eqCall(c, localRead(c, ad, sp), localRead(c, bd, sp), sp)
  val aNan = notCall(c, eqCall(c, localRead(c, ad, sp), localRead(c, ad, sp), sp), sp)
  val bNan = notCall(c, eqCall(c, localRead(c, bd, sp), localRead(c, bd, sp), sp), sp)
  val bothNan = TExpr(id = freshNode(c), ty = tyBool(), span = sp, kind = XShort(op = ShAnd, lhs = aNan, rhs = bNan))
  val res = TExpr(id = freshNode(c), ty = tyBool(), span = sp, kind = XShort(op = ShOr, lhs = same, rhs = bothNan))
  val blk = TExpr(id = freshNode(c), ty = tyBool(), span = sp, kind = XBlock(stmts = stmts, tail = Some(value = res)))
  if negate {
    Some(value = XCall(callee = Intrinsic(op = IoNot), args = singleArgIn(blk)))
  } else {
    Some(value = blk.kind)
  }
}

func singleArgIn(x: in TExpr): List[TArg] {
  val one: List[TArg] = newList()
  one.add(TArgIn(value = x))
  one
}

/// `a == b` or `a != b` whose operands, once a type parameter is replaced, are a record with a structural
/// `__lyric_eq_` function (`Lyric.Tir.Build.buildRecordEqFn`, D888, D889): a call of that function, negated for `!=`.
/// The builder expanded the comparison where the operands were a record already, so a generic body is the one place an
/// `IoEq` meets one; a record the builder wrote no function for (identity, a function field) keeps the `IoEq`.  The
/// function is added to the output the first time it is called.
func eqAtRecord(c: in MCtx, e: in TExpr, callee: in Callee, args: in List[TArg]): Option[TExprKind] {
  val negate = match callee {
    case Intrinsic(op) -> match op { case IoEq -> false; case IoNeq -> true; case _ -> return None }
    case _ -> return None
  }
  if args.count != 2 {
    return None
  }
  val a = match args[0] { case TArgIn(v) -> v; case _ -> return None }
  val b = match args[1] { case TArgIn(v) -> v; case _ -> return None }
  if not tyEq(a.ty, b.ty) {
    return None
  }
  val fsym = match a.ty {
    case TNamed(sym, targs) -> if targs.count == 0 {
      match eqFnOf(c, sym) {
        case Some(f) -> f
        case None -> return None
      }
    } else {
      match eqFnOfApplied(c, sym, targs) {
        case Some(f) -> f
        case None -> return None
      }
    }
    case _ -> return None
  }
  val call = XCall(callee = Direct(sym = fsym, typeArgs = newList()), args = args)
  if not negate {
    return Some(value = call)
  }
  val inner = TExpr(id = freshNode(c), ty = tyBool(), span = e.span, kind = call)
  val one: List[TArg] = newList()
  one.add(TArgIn(value = inner))
  Some(value = XCall(callee = Intrinsic(op = IoNot), args = one))
}

/// `a == b` or `a != b` in a generic body whose operands, once the parameters are replaced, are a tuple, union, distinct
/// type, array or generic record that neither backend compares by contents on its own: the checker wrote no `EqShape` for
/// it, because it saw no concrete type.  The pair is noted for the pipeline (`MonoResult.showRequests`), and when the
/// pipeline has written the comparing function (`MCtx.showFns`) the comparison becomes a call of it, negated for `!=`.
func eqAtShape(
  c: in MCtx,
  s: in Subst,
  e: in TExpr,
  callee: in Callee,
  args: in List[TArg],
  mc: in Callee,
  mapped: in List[TArg],
): Option[TExprKind] {
  val negate = match mc {
    case Intrinsic(op) -> match op { case IoEq -> false; case IoNeq -> true; case _ -> return None }
    case _ -> return None
  }
  if args.count != 2 or mapped.count != 2 {
    return None
  }
  val orig = match args[0] { case TArgIn(v) -> v; case _ -> return None }
  if not hasParam(orig.ty) {
    return None
  }
  val st = uTy(c, sTy(s, orig.ty))
  if hasParam(st) or not isShapeCompared(st) {
    return None
  }
  val key = "==" + tyKey(c, st)
  if not c.showSeen.containsKey(key) {
    c.showSeen.add(key, true)
    c.showRequests.add(ShowRequest(key = key, ty = st, isEq = true))
  }
  val helper = match mapGet(c.showFns, key) { case Some(h) -> h; case None -> return None }
  val call = XCall(callee = Direct(sym = helper, typeArgs = newList()), args = mapped)
  if not negate {
    return Some(value = call)
  }
  val inner = TExpr(id = freshNode(c), ty = tyBool(), span = e.span, kind = call)
  Some(value = XCall(callee = Intrinsic(op = IoNot), args = singleArgIn(inner)))
}

/// Whether `==` on a `t` can depend on how the type is shaped: a tuple, an array or a named type that is not a scalar.
func isShapeCompared(t: in Ty): Bool {
  match t {
    case TTuple(_) -> true
    case TArray(_, _) -> true
    case TNamed(sym, _) -> not isBuiltinSymbol(sym)
    case _ -> false
  }
}

/// Whether `t`, an instance's type, is one a structural renderer is written for: a record, a union, an enum, a collection, a
/// tuple, a slice or an array.  A scalar, a `String`, an extern or a function is rendered by the host.
func isShowable(t: in Ty): Bool {
  match t {
    case TTuple(_) -> true
    case TSlice(_) -> true
    case TArray(_, _) -> true
    case TNamed(sym, _) -> not isBuiltinSymbol(sym)
    case TExtern(h) -> isSome(collectionNameOfHost(h.name))
    case _ -> false
  }
}

/// `toString(x)` in a generic body, where `x` has a type that is a parameter or mentions one (D1093): the checker recorded
/// no renderer for it, because it saw no concrete type.  In an instance the type is concrete, so the call is noted for the
/// pipeline (`MonoResult.showRequests`), and when the pipeline has written the renderer (`MCtx.showFns`) it becomes
/// `__lyric_str_N(x, 0)`, as the checker spells a concrete site.  A type with no renderer keeps the built-in.
func showAtInstance(
  c: in MCtx, s: in Subst, callee: in Callee, args: in List[TArg], mapped: in List[TArg], sp: in Span
): Option[TExprKind] {
  match callee {
    case Intrinsic(op) -> match op {
      case IoBuiltin(name) -> if name != "toString" and not name.endsWith(".toString") {
        return None
      }
      case _ -> return None
    }
    case _ -> return None
  }
  if args.count != 1 or mapped.count != 1 {
    return None
  }
  val a = match args[0] { case TArgIn(v) -> v; case _ -> return None }
  if not hasParam(a.ty) {
    return None
  }
  val st = uTy(c, sTy(s, a.ty))
  if hasParam(st) or not isShowable(st) {
    return None
  }
  val key = tyKey(c, st)
  if not c.showSeen.containsKey(key) {
    c.showSeen.add(key, true)
    c.showRequests.add(ShowRequest(key = key, ty = st))
  }
  match mapGet(c.showFns, key) {
    case Some(helper) -> {
      val zero = TExpr(id = freshNode(c), ty = tyInt(), span = sp, kind = XLit(lit = TLInt(value = 0i64)))
      val callArgs: List[TArg] = newList()
      callArgs.add(mapped[0])
      callArgs.add(TArgIn(value = zero))
      Some(value = XCall(callee = Direct(sym = helper, typeArgs = newList()), args = callArgs))
    }
    case None -> None
  }
}

/// A literal node of type `ty`.
func zeroLit(c: in MCtx, ty: in Ty, sp: in Span, lit: in TLit): TExpr {
  TExpr(id = freshNode(c), ty = ty, span = sp, kind = XLit(lit = lit))
}

/// The zero value of `ty` written as ordinary nodes: a scalar's literal, `""`, a distinct type's wrapped underlying zero,
/// a record built with each field at its literal default or its own zero.  None for any other type (a generic record
/// instance, a union, a collection, an extern type), and for a record whose field has none.
func zeroExpr(c: in MCtx, ty: in Ty, sp: in Span, depth: in Int): Option[TExpr] {
  if depth > 8 {
    return None
  }
  if depth == 0 {
    c.zeroBudget[0] = maxExpandedArrayNodes()
  }
  match ty {
    case TPrim(k) -> match k {
      case TPString -> Some(value = zeroLit(c, ty, sp, TLString(text = "")))
      case TPBool -> Some(value = zeroLit(c, ty, sp, TLBool(value = false)))
      case TPChar -> Some(value = zeroLit(c, ty, sp, TLChar(codepoint = 0)))
      case TPFloat -> Some(value = zeroLit(c, ty, sp, TLFloat(value = 0.0)))
      case TPDouble -> Some(value = zeroLit(c, ty, sp, TLFloat(value = 0.0)))
      case TPUnit -> None
      case _ -> Some(value = zeroLit(c, ty, sp, TLInt(value = 0i64)))
    }
    case TNamed(sym, args) -> {
      if args.count > 0 {
        return None
      }
      match mapGet(c.entries, sym.id) {
        case None -> None
        case Some(en) -> match en.ty {
          case Some(under) -> match zeroExpr(c, under, sp, depth + 1) {
            case Some(inner) -> Some(
              value = TExpr(
                id = freshNode(c),
                ty = ty,
                span = sp,
                kind = XConvert(
                  kind = CvWrapDistinct(sym = sym),
                  inner = inner
                )
              )
            )
            case None -> None
          }
          case None -> {
            match enumZeroCase(c, sym, en) {
              case Some(first) -> return Some(value = TExpr(id = freshNode(c), ty = ty, span = sp, kind = XConstruct(sym = first, fields = newList())))
              case None -> ()
            }
            // A record with a field whose default is an expression is not marked `isRecord`; its built defaults
            // are in `fieldDefaults` (D902).
            val defs = mapGet(c.fieldDefaults, sym.id)
            if (not en.isRecord and defs.isNone()) or en.typeParamCount > 0 or en.fields.count == 0 {
              return None
            }
            val fields: List[TExpr] = newList()
            for f in en.fields {
              val declared: Option[TExpr] = match defs {
                case Some(dm) -> match mapGet(dm, f.name) {
                  case Some(x) -> Some(
                    value = mExpr(
                      c,
                      Subst(
                        owner = sym,
                        args = newList(),
                        fresh = true
                      ),
                      x
                    )
                  )
                  case None -> None
                }
                case None -> None
              }
              match declared {
                case Some(x) -> fields.add(x)
                case None -> match f.dflt {
                  case Some(l) -> fields.add(zeroLit(c, f.ty, sp, l))
                  case None -> match zeroExpr(c, f.ty, sp, depth + 1) {
                    case Some(z) -> fields.add(z)
                    case None -> return None
                  }
                }
              }
            }
            Some(value = TExpr(id = freshNode(c), ty = ty, span = sp, kind = XConstruct(sym = sym, fields = fields)))
          }
        }
      }
    }
    // An array field of a record, or the array a distinct type wraps, under the policy that expands zero arrays: the zero array as a node
    // of its own (a primitive element keeps `XZeroValue`, which the backend makes as a typed array; any other is written out).
    case TArray(len, el) -> {
      if not c.expandArrayZeros {
        return None
      }
      match el {
        case TPrim(k) -> match k {
          case TPString -> ()
          case TPUnit -> return None
          case _ -> return Some(value = TExpr(id = freshNode(c), ty = ty, span = sp, kind = XZeroValue(ty = ty)))
        }
        case _ -> ()
      }
      wholeArrayZero(c, ty, sp, depth + 1)
    }
    case _ -> None
  }
}

/// `T.default()` in a generic body (the built-in `default` typed by the parameter `T`) at a type argument that is a
/// `String`, a distinct type or a record: the zero value as ordinary nodes, as the AST monomorphiser writes it (#8531), so
/// a backend lowers a construction, not a zero it cannot make.  A scalar argument keeps the built-in.
func paramDefaultAt(c: in MCtx, s: in Subst, e: in TExpr): Option[TExpr] {
  match e.kind {
    case XCall(Intrinsic(IoBuiltin(name)), args) -> {
      if name != "default" or args.count != 0 {
        return None
      }
    }
    case _ -> return None
  }
  match e.ty {
    case TParam(_, _) -> ()
    case _ -> return None
  }
  val at = mTy(c, s, e.ty)
  match at {
    case TPrim(k) -> match k { case TPString -> zeroExpr(c, at, e.span, 0); case _ -> None }
    case _ -> zeroExpr(c, at, e.span, 0)
  }
}

/// The first case of the enum `sym`, its zero value (D1362), under the policy that expands zero arrays: the JVM holds an array of enums as a
/// list and has no zero element of its own.  A union or enum with a payload, or a generic one, has no zero here.
/// The flag is the JVM policy's switch for every zero value written as nodes (it is not specific to arrays): on MSIL and native `T.default()` at an
/// enum stays the built-in, which those backends lower themselves.
func enumZeroCase(c: in MCtx, sym: in SymbolId, en: in TSymEntry): Option[SymbolId] {
  if not c.expandArrayZeros or en.typeParamCount > 0 or en.isRecord {
    return None
  }
  match mapGet(c.cases, sym.id) {
    case None -> None
    case Some(cs) -> {
      if cs.count == 0 {
        return None
      }
      for cx in cs {
        match mapGet(c.entries, cx.id) {
          case Some(ce) -> {
            if ce.fields.count > 0 {
              return None
            }
            match ce.sig {
              case Some(sg) -> if sg.params.count > 0 { return None }
              case None -> ()
            }
          }
          case None -> return None
        }
      }
      Some(value = cs[0])
    }
  }
}

/// The longest `array[N, T]` whose zero is written out as `N` nodes, and the most nodes a nested one may write (one row of a 256 by 256
/// array is already as large as the former limit).
func maxExpandedArrayLen(): Int = 256

func maxExpandedArrayNodes(): Int = 4096

/// The `N` zero elements of the `array[N, T]` `t` when the policy expands them (`MCtx.expandArrayZeros`): `T` a record or a distinct
/// type whose zero `zeroExpr` writes as ordinary nodes, or an array of such written the same way (`array[2, array[3, Cell]]`, each
/// row a list literal of its own), and `N` small enough to write out.  None leaves the zero value as it is.
func expandedArrayZero(c: in MCtx, t: in Ty, sp: in Span): Option[List[TExpr]] {
  if not c.expandArrayZeros {
    return None
  }
  c.zeroBudget[0] = maxExpandedArrayNodes()
  expandedArrayZeroAt(c, t, sp, 0)
}

/// The zero of the `array[N, T]` `t` as one expression: written out when `expandedArrayZeroAt` can (a list literal), else the loop of `arrayFillZero`.
func wholeArrayZero(c: in MCtx, t: in Ty, sp: in Span, depth: in Int): Option[TExpr] {
  match expandedArrayZeroAt(c, t, sp, depth) {
    case Some(row) -> Some(value = TExpr(id = freshNode(c), ty = t, span = sp, kind = XListLit(elems = row)))
    case None -> arrayFillZero(c, t, sp, depth)
  }
}

/// The zero value of an `array[N, T]` too long or too wide to write out element by element (D1370): the builtin `arrayFill(N, zero)`, whose second
/// operand is the zero of ONE element and which the JVM lowering evaluates `N` times in a loop, so each element is a fresh value.  `T` is a
/// record, distinct type or enum (`zeroExpr`), or an array of such; an array of primitives stays `XZeroValue` (a typed Java array).
/// The element zero is evaluated once per element at run time, so it is not charged to `MCtx.zeroBudget`, which bounds only the nodes written out.
func arrayFillZero(c: in MCtx, t: in Ty, sp: in Span, depth: in Int): Option[TExpr] {
  if not c.expandArrayZeros or depth > 8 {
    return None
  }
  match t {
    case TArray(len, el) -> match len {
      case ALKnown(n) -> {
        if n <= 0 {
          return None
        }
        val elemZero: Option[TExpr] = match el {
          case TNamed(_, _) -> zeroExpr(c, el, sp, depth + 1)
          case TArray(_, inner) -> match inner {
            case TPrim(_) -> None
            case _ -> wholeArrayZero(c, el, sp, depth + 1)
          }
          case _ -> None
        }
        match elemZero {
          case Some(z) -> Some(
            value = TExpr(
              id = freshNode(c),
              ty = t,
              span = sp,
              kind = XCall(
                callee = Intrinsic(op = IoBuiltin(name = "arrayFill")),
                args = [
                  TArgIn(value = zeroLit(c, tyInt(), sp, TLInt(value = n.toLong()))),
                  TArgIn(value = z)
                ]
              )
            )
          )
          case None -> None
        }
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// `depth` is how many arrays and records the zero value is already inside (a record whose array field holds the record again
/// stops at `zeroExpr`'s limit), and `MCtx.zeroBudget` the elements all of them together may still write: each array takes its `N`
/// from it before writing its elements, so nested arrays and record fields share one `maxExpandedArrayNodes`.
func expandedArrayZeroAt(c: in MCtx, t: in Ty, sp: in Span, depth: in Int): Option[List[TExpr]] {
  if depth > 8 {
    return None
  }
  match t {
    case TArray(len, el) -> match len {
      case ALKnown(n) -> {
        if n <= 0 or n > maxExpandedArrayLen() or n > c.zeroBudget[0] {
          return None
        }
        c.zeroBudget[0] = c.zeroBudget[0] - n
        val elems: List[TExpr] = newList()
        var i = 0
        while i < n {
          match el {
            case TNamed(_, _) -> match zeroExpr(c, el, sp, depth + 1) { case Some(z) -> elems.add(z); case None -> return None }
            case TArray(_, _) -> match expandedArrayZeroAt(c, el, sp, depth + 1) {
              case Some(row) -> elems.add(
                TExpr(
                  id = freshNode(c),
                  ty = el,
                  span = sp,
                  kind = XListLit(elems = row)
                )
              )
              case None -> return None
            }
            case _ -> return None
          }
          i = i + 1
        }
        Some(value = elems)
      }
      case _ -> None
    }
    case _ -> None
  }
}

func mExpr(c: in MCtx, s: in Subst, e: in TExpr): TExpr {
  val outer: List[Span] = newList()
  for sp in c.curSpan {
    outer.add(sp)
  }
  c.curSpan.clear()
  c.curSpan.add(e.span)
  val r = mExprCore(c, s, e)
  c.curSpan.clear()
  for sp in outer {
    c.curSpan.add(sp)
  }
  r
}

func mExprCore(c: in MCtx, s: in Subst, e: in TExpr): TExpr {
  match paramDefaultAt(c, s, e) {
    case Some(z) -> return z
    case None -> ()
  }
  val k: TExprKind = match e.kind {
    case XLit(_) -> e.kind
    case XLocal(_) -> e.kind
    case XGlobal(sym, targs) -> {
      val ta = mTys(c, s, targs)
      match instCallee(c, sym, ta) {
        case Some(i) -> XGlobal(sym = i, typeArgs = newList())
        case None -> XGlobal(sym = sym, typeArgs = ta)
      }
    }
    case XValueParam(owner, index) -> mLit(c, s, e, owner, index)
    case XCall(callee, args) -> {
      val argList: List[TArg] = newList()
      for a in args {
        argList.add(mArg(c, s, a))
      }
      val mc = mCallee(c, s, callee)
      noteIfaceCallee(c, mc)
      match showAtInstance(c, s, callee, args, argList, e.span) {
        case Some(shown) -> shown
        case None -> match floatLeafEq(c, e, callee, args, mc, argList) {
          case Some(rewritten) -> rewritten
          case None -> match eqAtRecord(c, e, mc, argList) {
            case Some(rewritten) -> rewritten
            case None -> match eqAtShape(c, s, e, callee, args, mc, argList) {
              case Some(rewritten) -> rewritten
              case None -> {
                noteArrayEqRecords(c, mc, argList)
                XCall(callee = mc, args = argList)
              }
            }
          }
        }
      }
    }
    case XConstruct(sym, fields) -> XConstruct(
      sym = instCtorSym(c, s, sym, e.ty),
      fields = mStoredList(c, s, fields)
    )
    case XField(recv, f) -> XField(recv = mExpr(c, s, recv), field = mField(c, s, recv.ty, f))
    case XCopy(base, updates) -> {
      val us: List[TFieldUpdate] = newList()
      for u in updates {
        us.add(TFieldUpdate(field = mField(c, s, base.ty, u.field), value = mStored(c, s, u.value)))
      }
      XCopy(base = mExpr(c, s, base), updates = us)
    }
    case XArrayCopy(inner) -> XArrayCopy(inner = mExpr(c, s, inner))
    case XZeroValue(ty) -> {
      val zt = mTy(c, s, ty)
      match expandedArrayZero(c, zt, e.span) {
        case Some(elems) -> XListLit(elems = elems)
        case None -> match arrayFillZero(c, zt, e.span, 0) {
          case Some(fill) -> fill.kind
          case None -> XZeroValue(ty = zt)
        }
      }
    }
    case XIndex(recv, idx, how) -> XIndex(
      recv = mExpr(c, s, recv),
      idx = mExpr(c, s, idx),
      how = mIndexKind(c, s, recv.ty, how)
    )
    case XConvert(kind, inner) -> {
      val mi = mExpr(c, s, inner)
      val box = match kind { case CvBoxToHost(_) -> true; case _ -> false }
      // A generic body that boxes a `T` for a host parameter of that host type, read at `T` = that type, converts
      // a value to the type it has: the conversion is gone.  Only boxing can become an identity this way: the
      // other kinds change the type by their own rule (a widening, a wrap, an upcast to an interface), and
      // a substituted type never makes the two sides equal.
      if box and tyEq(mi.ty, mTy(c, s, e.ty)) {
        return mi
      }
      XConvert(kind = mUpcastIface(c, s, kind, e.ty), inner = mi)
    }
    case XTuple(elems) -> XTuple(elems = mStoredList(c, s, elems))
    case XListLit(elems) -> XListLit(elems = mStoredList(c, s, elems))
    case XInterp(parts) -> XInterp(parts = mExprs(c, s, parts))
    case XRange(lo, hi, inc) -> XRange(lo = mExpr(c, s, lo), hi = mExpr(c, s, hi), inclusive = inc)
    case XShort(op, l, r) -> XShort(op = op, lhs = mExpr(c, s, l), rhs = mExpr(c, s, r))
    case XIf(cond, t, f) -> XIf(
      cond = mExpr(c, s, cond),
      thenBranch = mExpr(c, s, t),
      elseBranch = mOptExpr(c, s, f)
    )
    case XMatch(scrut, arms, exh) -> XMatch(
      scrutinee = mExpr(c, s, scrut),
      arms = mArms(c, s, arms),
      exhaustive = exh
    )
    case XBlock(stmts, tail) -> {
      val ss: List[TStmt] = newList()
      for st in stmts {
        ss.add(mStmt(c, s, st))
      }
      XBlock(stmts = ss, tail = mOptExpr(c, s, tail))
    }
    case XUnsafe(b) -> XUnsafe(body = mExpr(c, s, b))
    case XLambda(ps, caps, body) -> XLambda(
      params = mLocals(c, s, ps),
      captures = caps,
      body = mExpr(c, s, body)
    )
    case XAwait(i) -> XAwait(inner = mExpr(c, s, i))
    case XSpawn(i) -> XSpawn(inner = mExpr(c, s, i))
    case XYield(i) -> XYield(inner = mExpr(c, s, i))
    case XPropagate(i) -> XPropagate(inner = mExpr(c, s, i))
    case XOld(i) -> XOld(inner = mExpr(c, s, i))
    case XResult -> e.kind
    case XForall(bs, w, body) -> XForall(
      binders = mLocals(c, s, bs),
      whereExpr = mOptExpr(c, s, w),
      body = mExpr(c, s, body)
    )
    case XExists(bs, w, body) -> XExists(
      binders = mLocals(c, s, bs),
      whereExpr = mOptExpr(c, s, w),
      body = mExpr(c, s, body)
    )
    case XAssign(p, op, v) -> XAssign(
      place = mPlace(c, s, p),
      op = op,
      value = if op == AkSet { mStored(c, s, v) } else { mExpr(c, s, v) }
    )
  }
  TExpr(id = nid(c, s, e.id), ty = mTy(c, s, e.ty), span = e.span, kind = k)
}

func mParamDecl(c: in MCtx, s: in Subst, p: in TParamDecl): TParamDecl {
  TParamDecl(local = mLocal(c, s, p.local), mode = p.mode, dflt = mOptExpr(c, s, p.dflt))
}

/// The body of `d`; where `d` returns a type parameter, its value is a stored value (`mStored`).
func mBody(c: in MCtx, s: in Subst, d: in TFnDecl): Option[TExpr] {
  match d.body {
    case None -> None
    case Some(b) -> if isTyParamTy(d.ret) { Some(value = mStored(c, s, b)) } else { Some(value = mExpr(c, s, b)) }
  }
}

/// `d` read at `s` and named `sym`: the declaration of an instance (generic parameters substituted,
/// every node renumbered) or of a non-generic function (nothing substituted).
func mFnDecl(c: in MCtx, s: in Subst, sym: in SymbolId, d: in TFnDecl): TFnDecl {
  c.cur[0] = sym.id
  val ps: List[TParamDecl] = newList()
  for p in d.params {
    ps.add(mParamDecl(c, s, p))
  }
  TFnDecl(
    sym = sym,
    typeParams = newList(),
    params = ps,
    ret = mTy(c, s, d.ret),
    isAsync = d.isAsync,
    preconds = mExprs(c, s, d.preconds),
    postconds = mExprs(c, s, d.postconds),
    body = mBody(c, s, d),
    span = d.span,
    barrier = mOptExpr(c, s, d.barrier),
    ownerParamCount = 0,
    isGenerator = d.isGenerator,
    externTarget = d.externTarget,
    externHint = d.externHint,
    isPublic = d.isPublic,
    isInternal = d.isInternal,
    annotated = d.annotated,
    invariants = mExprs(c, s, d.invariants),
    invariantTexts = d.invariantTexts,
    requiresPublic = d.requiresPublic,
    entryChecks = d.entryChecks
  )
}
