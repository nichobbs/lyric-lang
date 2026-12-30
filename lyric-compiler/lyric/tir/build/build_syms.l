//! build_syms.l - the `TSymEntry` of every declaration the builder uses
//! (docs/70 §6.2, §6.4): the oracle `Lyric.Tir.Verify` checks calls and
//! constructions against.  Entries come from the signatures the checker
//! recorded per call, so a package's table holds exactly the declarations its
//! bodies reach.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir

func modeOfParam(m: in ParamMode): TMode {
  match m {
    case PMIn -> TMIn
    case PMOut -> TMOut
    case PMInout -> TMInout
  }
}

/// The signature `sig` as a `TSig` declared by `sym`, its generic parameters
/// owned by `sym`.  The conversion uses its own context: the binder keys the
/// checker gives (`fn.name`) are not unique across packages, so they must not
/// replace the ones the body being built has registered.  `recv` is a method's
/// receiver, a leading parameter the checker keeps apart.
func tsigOf(
  tbl: in SymbolTable,
  sym: in SymbolId,
  sig: in ResolvedSignature,
  recv: in Option[Type],
  recvMode: in Option[ParamMode],
  outer: in TyConvCtx,
): Result[TSig, String] {
  val ctx = forkBinders(tbl, outer)
  if sig.genericOwners.count > 0 {
    for o in sig.genericOwners {
      tyConvBind(ctx, o, sym, sig.generics)
    }
  }
  val ps: List[TParamTy] = newList()
  match recv {
    case Some(rt) -> match tyOfType(ctx, rt) {
      case Ok(t) -> {
        val m = match recvMode { case Some(x) -> modeOfParam(x); case None -> TMIn }
        ps.add(TParamTy(mode = m, ty = t))
      }
      case Err(msg) -> return Err(error = msg)
    }
    case None -> ()
  }
  for p in sig.params {
    match tyOfType(ctx, p.ty) {
      case Ok(t) -> ps.add(TParamTy(mode = modeOfParam(p.mode), ty = t))
      case Err(msg) -> return Err(error = msg)
    }
  }
  match tyOfType(ctx, sig.returnTy) {
    case Ok(r) -> Ok(
      value = TSig(
        typeParamCount = sig.generics.count,
        params = ps,
        ret = r,
        isAsync = sig.isAsync,
        isGenerator = sig.isGenerator
      )
    )
    case Err(msg) -> Err(error = msg)
  }
}

/// A conversion context for `tbl` that knows the binders `outer` holds: the signature of a call made inside a generic
/// function can name that function's own type parameters (`x.pk(y)` on a `T` bounded by the interface has the
/// receiver's `T` for each `Self`).  The binders are copied, so binding the callee's own owners leaves `outer` alone.
func forkBinders(tbl: in SymbolTable, outer: in TyConvCtx): TyConvCtx {
  val ctx = newTyConvCtx(tbl)
  for k in mapKeys(outer.ownerSyms) {
    match mapGet(outer.ownerSyms, k) {
      case Some(s) -> ctx.ownerSyms.add(k, s)
      case None -> ()
    }
  }
  for k in mapKeys(outer.ownerParams) {
    match mapGet(outer.ownerParams, k) {
      case Some(ps) -> ctx.ownerParams.add(k, ps)
      case None -> ()
    }
  }
  ctx
}

/// The signature of a method of a generic type with the owner's type parameters in front of the method's own, as
/// the call's type arguments are laid out (the owner's, then the method's).  The owner is the type of the receiver
/// `recv` (`Bx[Int]` for a call on a `Bx[T]`'s method): its parameters are the generics its declaration names, each
/// keyed by the type that declares it.  A signature that already counts them, or a method of a type with none, is
/// unchanged (D767).
func withOwnerGenerics(
  tbl: in SymbolTable, sig: in ResolvedSignature, recv: in Option[Type], typeParamCount: in Int
): ResolvedSignature {
  if typeParamCount <= sig.generics.count {
    return sig
  }
  val owner: Option[(SymbolId, String)] = match recv {
    case Some(TyUser(id, nm, _)) -> Some(value = (id, nm))
    case _ -> None
  }
  val (oid, oname) = match owner { case Some(o) -> o; case None -> return sig }
  val ownerNames = recordGenericNamesOf(tbl, oid)
  if ownerNames.count + sig.generics.count != typeParamCount {
    return sig
  }
  val names: List[String] = newList()
  val owners: List[String] = newList()
  for n in ownerNames {
    names.add(n)
    owners.add(oname)
  }
  for g in sig.generics {
    names.add(g)
  }
  for o in sig.genericOwners {
    owners.add(o)
  }
  sig.copy(generics = names, genericOwners = owners)
}

/// Record the function `sym` the body being built calls.  A signature that
/// cannot be converted leaves no entry, so the verifier reports the callee
/// undefined rather than the builder failing the body.
func noteFuncSym(
  env: in BuildEnv,
  sym: in SymbolId,
  sig: in ResolvedSignature,
  recv: in Option[Type],
  recvMode: in Option[ParamMode],
  kind: in TSymKind,
): Unit {
  noteFuncSymN(env, sym, sig, recv, recvMode, kind, sig.generics.count)
}

/// `noteFuncSym` for a callee whose type-parameter space is larger than its signature's
/// `generics`: a method of a generic type counts the owner's parameters too (D579).
func noteFuncSymN(
  env: in BuildEnv,
  sym: in SymbolId,
  sig: in ResolvedSignature,
  recv: in Option[Type],
  recvMode: in Option[ParamMode],
  kind: in TSymKind,
  typeParamCount: in Int,
): Unit {
  if env.syms.containsKey(sym.id) {
    return
  }
  match tsigOf(env.ctx.tbl, sym, withOwnerGenerics(env.ctx.tbl, sig, recv, typeParamCount), recv, recvMode, env.ctx) {
    case Ok(ts) -> env.syms.add(
      sym.id,
      TSymEntry(
        sym = sym,
        kind = kind,
        typeParamCount = typeParamCount,
        sig = Some(value = ts.copy(typeParamCount = typeParamCount)),
        fields = newList(),
        ty = None,
        mutable = false
      )
    )
    case Err(_) -> ()
  }
}

/// Record the method `sym` of the generic interface `ifaceId` that a call through a `Holder[Int]`
/// value dispatches (#7791): its signature as declared, over the interface's own parameters (owned
/// by the interface) and its own, so the verifier substitutes the call's `ifaceArgs` for the
/// former.  `site.sig` is already instantiated at the receiver's arguments and cannot serve.
func noteGenericIfaceMethodSym(
  env: in BuildEnv,
  sym: in SymbolId,
  ifaceId: in SymbolId,
  memberName: in String,
  site: in MethodCallSite,
): Bool {
  if env.syms.containsKey(sym.id) {
    return true
  }
  val tbl = env.ctx.tbl
  var found: Option[MethodEntry] = None
  for en in symTableMethodSigs(tbl, ifaceId, memberName) {
    if sameSpan(en.sig.span, site.sig.span) {
      found = Some(value = en)
    }
  }
  val entry = match found { case Some(en) -> en; case None -> return false }
  // `Self` in a declared parameter is the interface's own (`TParam(iface, -1)`), not the receiver type of the first call that
  // recorded the entry (a bound call's `T`), which a later instance of the caller does not reach (#9981).
  val ctx = newTyConvCtx(tbl).copy(selfIface = Some(value = ifaceId))
  tyConvBind(ctx, entry.ownerName, ifaceId, entry.ownerGenerics)
  for o in entry.sig.genericOwners {
    tyConvBind(ctx, o, sym, entry.sig.generics)
  }
  val ps: List[TParamTy] = newList()
  val ownerArgs: List[Type] = newList()
  for g in entry.ownerGenerics {
    ownerArgs.add(TyParam(name = g, owner = entry.ownerName))
  }
  match tyOfType(ctx, TyUser(id = ifaceId, name = entry.ownerName, args = ownerArgs)) {
    case Ok(t) -> ps.add(
      TParamTy(
        mode = match site.sig.recvMode { case Some(m) -> modeOfParam(m); case None -> TMIn },
        ty = t
      )
    )
    case Err(msg) -> {
      env.errors.add(msg)
      return true
    }
  }
  for p in entry.sig.params {
    match tyOfType(ctx, p.ty) {
      case Ok(t) -> ps.add(TParamTy(mode = modeOfParam(p.mode), ty = t))
      case Err(msg) -> {
        env.errors.add(msg)
        return true
      }
    }
  }
  match tyOfType(ctx, entry.sig.returnTy) {
    case Ok(r) -> env.syms.add(
      sym.id,
      TSymEntry(
        sym = sym,
        kind = TSkInterfaceMethod,
        typeParamCount = entry.sig.generics.count,
        sig = Some(
          value = TSig(
            typeParamCount = entry.sig.generics.count,
            params = ps,
            ret = r,
            isAsync = entry.sig.isAsync,
            isGenerator = entry.sig.isGenerator
          )
        ),
        fields = newList(),
        ty = None,
        mutable = false
      )
    )
    case Err(msg) -> env.errors.add(msg)
  }
  true
}

/// Record the member `sym` of the generic type `ownerId` that a call on a `Box[Int]` value resolves to, from the member's declaration:
/// its signature over the owner's parameters (owned by `sym`, as the calls' type arguments are laid out, D579) and its own.  `site.sig`
/// is already instantiated at the receiver's arguments and would make the first call's arguments the member's declared signature,
/// which every later call at other arguments then fails to verify against (#9952).  A member the declaration lookup does not find
/// leaves no entry, and the caller records it from the call as before.
func noteGenericOwnerMethodSym(
  env: in BuildEnv,
  sym: in SymbolId,
  ownerId: in SymbolId,
  memberName: in String,
  site: in MethodCallSite,
  recvMode: in Option[ParamMode],
  kind: in TSymKind,
): Unit {
  if env.syms.containsKey(sym.id) {
    return
  }
  var found: Option[MethodEntry] = None
  for en in symTableMethodSigs(env.ctx.tbl, ownerId, memberName) {
    if sameSpan(en.sig.span, site.sig.span) {
      found = Some(value = en)
    }
  }
  val entry = match found { case Some(en) -> en; case None -> return }
  if entry.ownerGenerics.count == 0 {
    return
  }
  // The owner's parameters lead the member's generic space, bound under the key the signature uses (an
  // `impl`'s own key, not the type's name).
  val ownerArgs: List[Type] = newList()
  val names: List[String] = newList()
  val owners: List[String] = newList()
  for g in entry.ownerGenerics {
    ownerArgs.add(TyParam(name = g, owner = entry.ownerKey))
    names.add(g)
    owners.add(entry.ownerKey)
  }
  for g in entry.sig.generics {
    names.add(g)
  }
  for o in entry.sig.genericOwners {
    owners.add(o)
  }
  val openRecv: Type = TyUser(id = ownerId, name = entry.ownerName, args = ownerArgs)
  noteFuncSymN(
    env,
    sym,
    entry.sig.copy(generics = names, genericOwners = owners),
    Some(value = openRecv),
    recvMode,
    kind,
    names.count
  )
}

/// The names of the `var` fields of the record or non-generic protected type `sid` (a plain field is
/// immutable, language reference §3.4), read from its declaration.  Every field of a `foreign record` is
/// writable in place (T0180 judges the write, language reference §3.4).  Any other symbol has none.
func varFieldNames(tbl: in SymbolTable, sid: in SymbolId): Map[String, Bool] {
  val names: Map[String, Bool] = newMap()
  for s in tbl.symbols {
    val decl: Option[RecordDecl] = match s.kind {
      case DKRecord(i, d) -> if i.id == sid.id { Some(value = d) } else { None }
      case DKExposedRec(i, d) -> if i.id == sid.id { Some(value = d) } else { None }
      case _ -> None
    }
    match decl {
      case Some(rd) -> {
        for m in rd.members {
          match m {
            case RMField(fd) -> if (fd.isMutable or rd.isForeign) and not names.containsKey(fd.name) {
              names.add(fd.name, true)
            }
            case _ -> ()
          }
        }
      }
      case None -> ()
    }
  }
  for fd in ownOpaqueFields(tbl, sid) {
    if fd.isMutable and not names.containsKey(fd.name) {
      names.add(fd.name, true)
    }
  }
  for pf in protectedFieldsOf(tbl, sid) {
    if pf.mutable and not names.containsKey(pf.name) {
      names.add(pf.name, true)
    }
  }
  names
}

/// The literal a field's declared default is, as the TIR records it (`TFieldSig.dflt`), when it is one of the
/// field's own scalar kind: an integer literal for an integer field, a float literal for a `Float` or `Double`,
/// a `Bool`, a `Char` or a `String`.  None for any other default.
func literalDefaultOf(fieldTy: in Ty, d: in Option[Expr]): Option[TLit] {
  val x = match d { case Some(e) -> e; case None -> return None }
  var negated = false
  var inner = x
  match x.kind {
    case EPrefix(PreNeg, operand) -> {
      negated = true
      inner = operand
    }
    case _ -> ()
  }
  val lit = match inner.kind { case ELiteral(l) -> l; case _ -> return None }
  match fieldTy {
    case TPrim(k) -> match lit {
      case LInt(v, _, _) -> match k {
        case TPByte -> Some(
          value = TLInt(
            value = if negated { 0i64 - v } else { v }
          )
        )
        case TPInt -> Some(
          value = TLInt(value = if negated { 0i64 - v } else { v })
        )
        case TPLong -> Some(
          value = TLInt(
            value = if negated { 0i64 - v } else { v }
          )
        )
        case TPUInt -> Some(
          value = TLInt(
            value = if negated { 0i64 - v } else { v }
          )
        )
        case TPULong -> Some(
          value = TLInt(
            value = if negated { 0i64 - v } else { v }
          )
        )
        case _ -> None
      }
      case LFloat(v, _, _) -> match k {
        case TPFloat -> Some(
          value = TLFloat(
            value = if negated { 0.0 - v } else { v }
          )
        )
        case TPDouble -> Some(
          value = TLFloat(
            value = if negated { 0.0 - v } else { v }
          )
        )
        case _ -> None
      }
      case LBool(v) -> if negated {
        None
      } else {
        match k {
          case TPBool -> Some(value = TLBool(value = v))
          case _ -> None
        }
      }
      case LString(t) -> if negated {
        None
      } else {
        match k {
          case TPString -> Some(value = TLString(text = t))
          case _ -> None
        }
      }
      case LChar(cp) -> if negated {
        None
      } else {
        match k {
          case TPChar -> Some(value = TLChar(codepoint = cp))
          case _ -> None
        }
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// `en`, the entry of the type `sym`, marked as a record's when `sym` is a record or exposed record, with the
/// literal default of each field that has one.
func withRecordInfo(tbl: in SymbolTable, sym: in SymbolId, en: in TSymEntry): TSymEntry {
  var members: Option[List[RecordMember]] = None
  var recordName = ""
  for s in tbl.symbols {
    match s.kind {
      case DKRecord(did, rd) -> if symbolIdEq(did, sym) { members = Some(value = rd.members); recordName = rd.name }
      case DKExposedRec(did, rd) -> if symbolIdEq(did, sym) { members = Some(value = rd.members); recordName = rd.name }
      case _ -> ()
    }
  }
  match members {
    case None -> en
    case Some(ms) -> {
      val fs: List[TFieldSig] = newList()
      var opaqueDefault = false
      for f in en.fields {
        var d: Option[TLit] = None
        for m in ms {
          match m {
            case RMField(fd) -> if fd.name == f.name {
              d = literalDefaultOf(f.ty, fd.dflt)
              if fd.dflt.isSome() and d.isNone() {
                opaqueDefault = true
              }
            }
            case _ -> ()
          }
        }
        fs.add(f.copy(dflt = d))
      }
      // A field whose declared default is any other expression cannot be written by a pass that has only literals:
      // the record is not marked, so its zero is left to the backend (`T.default()` keeps the built-in).
      val identity = not isStructuralEqRecord(tbl, TyUser(id = sym, name = recordName, args = newList()))
      en.copy(fields = fs, isRecord = not opaqueDefault, identityEq = identity)
    }
  }
}

/// Record the record or case `sym` a non-generic construction builds: its
/// fields are the constructor signature's parameters.
func noteCtorSym(env: in BuildEnv, sym: in SymbolId, sig: in ResolvedSignature): Unit {
  if env.syms.containsKey(sym.id) {
    return
  }
  val ctx = newTyConvCtx(env.ctx.tbl)
  val fs: List[TFieldSig] = newList()
  val vars = varFieldNames(env.ctx.tbl, sym)
  for p in sig.params {
    match tyOfType(ctx, p.ty) {
      case Ok(t) -> fs.add(TFieldSig(name = p.name, ty = t, mutable = vars.containsKey(p.name)))
      case Err(_) -> return
    }
  }
  env.syms.add(
    sym.id,
    withRecordInfo(
      env.ctx.tbl,
      sym,
      TSymEntry(sym = sym, kind = TSkType, typeParamCount = 0, sig = None, fields = fs, ty = None, mutable = false)
    )
  )
}

/// Record the non-generic record `sym` built by a construction the builder makes up (the field-by-field
/// expansion of a derived operator): its fields are the record's own.
func noteRecordSym(env: in BuildEnv, sym: in SymbolId): Unit {
  if env.syms.containsKey(sym.id) {
    return
  }
  val ctx = newTyConvCtx(env.ctx.tbl)
  val fs: List[TFieldSig] = newList()
  val vars = varFieldNames(env.ctx.tbl, sym)
  for f in fieldsOfRecord(env.ctx.tbl, sym) {
    match tyOfType(ctx, f.ty) {
      case Ok(t) -> fs.add(TFieldSig(name = f.name, ty = t, mutable = vars.containsKey(f.name)))
      case Err(_) -> return
    }
  }
  env.syms.add(
    sym.id,
    withRecordInfo(
      env.ctx.tbl,
      sym,
      TSymEntry(sym = sym, kind = TSkType, typeParamCount = 0, sig = None, fields = fs, ty = None, mutable = false)
    )
  )
}

/// The entry of a function the package declares, from its built declaration.
func ownFnEntry(f: in TFnDecl): TSymEntry {
  val ps: List[TParamTy] = newList()
  for p in f.params {
    ps.add(TParamTy(mode = p.mode, ty = p.local.ty))
  }
  TSymEntry(
    sym = f.sym,
    kind = TSkFunc,
    typeParamCount = f.typeParams.count,
    sig = Some(
      value = TSig(
        typeParamCount = f.typeParams.count,
        params = ps,
        ret = f.ret,
        isAsync = f.isAsync,
        isGenerator = f.isGenerator
      )
    ),
    fields = newList(),
    ty = None,
    mutable = false
  )
}

/// Fill `ctx.cases` once: every union and enum case symbol of the table by the
/// `SymbolId` the checker gives it.
func loadCases(ctx: in TyConvCtx): Unit {
  if ctx.casesLoaded.count > 0 {
    return
  }
  ctx.casesLoaded.add(true)
  for s in ctx.tbl.symbols {
    match s.kind {
      case DKUnionCase(pid, uc) -> match caseSymbolId(ctx.tbl, s, pid, uc.name) {
        case Some(id) -> if not ctx.cases.containsKey(id.id) { ctx.cases.add(id.id, s) }
        case None -> ()
      }
      case DKEnumCase(pid, ec) -> match caseSymbolId(ctx.tbl, s, pid, ec.name) {
        case Some(id) -> if not ctx.cases.containsKey(id.id) { ctx.cases.add(id.id, s) }
        case None -> ()
      }
      case _ -> ()
    }
  }
}

/// The payload-free case `name` of the union or enum `parent`, when it has one.
func nullaryCaseOf(env: in BuildEnv, parent: in SymbolId, name: in String): Option[SymbolId] {
  loadCases(env.ctx)
  for s in env.ctx.tbl.symbols {
    match s.kind {
      case DKUnionCase(pid, uc) -> if pid.id == parent.id and uc.name == name and uc.fields.count == 0 {
        return caseSymbolId(env.ctx.tbl, s, pid, uc.name)
      }
      case DKEnumCase(pid, ec) -> if pid.id == parent.id and ec.name == name {
        return caseSymbolId(env.ctx.tbl, s, pid, ec.name)
      }
      case _ -> ()
    }
  }
  None
}

/// The union case `name` of the union `parent` that has a payload, when it has one.
func payloadCaseOf(env: in BuildEnv, parent: in SymbolId, name: in String): Option[SymbolId] {
  loadCases(env.ctx)
  for s in env.ctx.tbl.symbols {
    match s.kind {
      case DKUnionCase(pid, uc) -> if pid.id == parent.id and uc.name == name and uc.fields.count > 0 {
        return caseSymbolId(env.ctx.tbl, s, pid, uc.name)
      }
      case _ -> ()
    }
  }
  None
}

/// The result type of a case of the union or enum `parent` with `n` type parameters.
func caseResultTy(parent: in SymbolId, n: in Int): Ty {
  val args: List[Ty] = newList()
  var i = 0
  while i < n {
    args.add(TParam(owner = parent, index = i))
    i = i + 1
  }
  TNamed(sym = parent, args = args)
}

/// Record the union or enum case `sym`, when it is one: a payload as parameters and
/// fields, the union (under its own parameters) as the result.  The payload types are
/// converted in a context where the union's parameters belong to the union.  A case
/// whose payload cannot be converted leaves no entry.
func noteCaseSym(env: in BuildEnv, sym: in SymbolId): Unit {
  if env.syms.containsKey(sym.id) {
    return
  }
  loadCases(env.ctx)
  val s = match mapGet(env.ctx.cases, sym.id) { case Some(x) -> x; case None -> return }
  val tbl = env.ctx.tbl
  match s.kind {
    case DKEnumCase(pid, _) -> env.syms.add(
      sym.id,
      TSymEntry(
        sym = sym,
        kind = TSkCase,
        typeParamCount = 0,
        sig = Some(
          value = TSig(
            typeParamCount = 0,
            params = newList(),
            ret = caseResultTy(pid, 0),
            isAsync = false
          )
        ),
        fields = newList(),
        ty = None,
        mutable = false
      )
    )
    case DKUnionCase(pid, uc) -> {
      val decl = match parentUnionDeclOf(tbl, pid) { case Some(d) -> d; case None -> return }
      val names = unionDeclGenericNames(decl)
      val ctx = newTyConvCtx(tbl)
      val gc = GenericContext(params = newList(), owners = newList(), stackDepths = newList())
      if names.count > 0 {
        tyConvBind(ctx, decl.name, pid, names)
        gctxPushOwned(gc, names, decl.name)
      }
      val diag: List[Diagnostic] = newList()
      val ps: List[TParamTy] = newList()
      val fs: List[TFieldSig] = newList()
      var i = 0
      // The payload names the declaring package's own types, resolved in its scope
      // whatever the reading file imports.
      val saved = enterDeclaringScopeIfForeign(tbl, s)
      for f in uc.fields {
        val fname = match f { case UFNamed(n, _, _) -> n; case UFPos(_, _) -> "_" + toString(i) }
        val te = match f { case UFNamed(_, t, _) -> t; case UFPos(t, _) -> t }
        match tyOfType(ctx, resolveType(tbl, gc, diag, te)) {
          case Ok(t) -> {
            ps.add(TParamTy(mode = TMIn, ty = t))
            fs.add(TFieldSig(name = fname, ty = t, mutable = false))
          }
          case Err(_) -> {
            restoreScope(tbl, saved)
            return
          }
        }
        i = i + 1
      }
      restoreScope(tbl, saved)
      env.syms.add(
        sym.id,
        TSymEntry(
          sym = sym,
          kind = TSkCase,
          typeParamCount = names.count,
          sig = Some(
            value = TSig(
              typeParamCount = names.count,
              params = ps,
              ret = caseResultTy(pid, names.count),
              isAsync = false
            )
          ),
          fields = fs,
          ty = None,
          mutable = false
        )
      )
    }
    case _ -> ()
  }
}

/// `p` after recording the case `sym` it matches.
func withCaseSym(env: in BuildEnv, sym: in SymbolId, p: in TPat): TPat {
  noteCaseSym(env, sym)
  p
}

func typeEntry(sym: in SymbolId, n: in Int, fields: in List[TFieldSig]): TSymEntry {
  TSymEntry(sym = sym, kind = TSkType, typeParamCount = n, sig = None, fields = fields, ty = None, mutable = false)
}

/// A field of a protected type: its name, declared type and whether it is `var`.
pub record ProtField {
  name: String
  ty: TypeExpr
  mutable: Bool
}

/// The fields of the non-generic protected type `sid`, in declaration order.  A generic protected
/// type and any other symbol have none here.
pub func protectedFieldsOf(tbl: in SymbolTable, sid: in SymbolId): List[ProtField] {
  val res: List[ProtField] = newList()
  for s in tbl.symbols {
    match s.kind {
      case DKProtected(i, d) -> {
        if i.id == sid.id and res.count == 0 {
          for m in d.members {
            match m {
              case PMField(pf) -> {
                match pf {
                  case PFVar(n, t, _, _, _, _) -> res.add(ProtField(name = n, ty = t, mutable = true))
                  case PFLet(n, t, _, _, _, _) -> res.add(ProtField(name = n, ty = t, mutable = false))
                  case PFImmutable(fd) -> res.add(ProtField(name = fd.name, ty = fd.ty, mutable = fd.isMutable))
                }
              }
              case _ -> ()
            }
          }
        }
      }
      case _ -> ()
    }
  }
  res
}

/// The type parameters of the protected type `sid`, in order; empty when it is not generic.
func protectedGenericNames(tbl: in SymbolTable, sid: in SymbolId): List[String] {
  for s in tbl.symbols {
    match s.kind {
      case DKProtected(i, d) -> if i.id == sid.id { return extractGenericNames(d.generics) }
      case _ -> ()
    }
  }
  newList()
}

/// The checker's binder key for the protected type `sid`: its name.
func protectedKey(tbl: in SymbolTable, sid: in SymbolId): String {
  for s in tbl.symbols {
    match s.kind {
      case DKProtected(i, d) -> if i.id == sid.id { return d.name }
      case _ -> ()
    }
  }
  ""
}

/// The field signatures of the protected type `sid` for its type entry; empty when a field's type
/// cannot be converted (a use of the field is then reported, not checked against a partial list).
func protectedFieldSigs(tbl: in SymbolTable, sid: in SymbolId): List[TFieldSig] {
  val fs: List[TFieldSig] = newList()
  val ctx = newTyConvCtx(tbl)
  val gc = GenericContext(params = newList(), owners = newList(), stackDepths = newList())
  val names = protectedGenericNames(tbl, sid)
  if names.count > 0 {
    val key = protectedKey(tbl, sid)
    tyConvBind(ctx, key, sid, names)
    gctxPushOwned(gc, names, key)
  }
  val diag: List[Diagnostic] = newList()
  for pf in protectedFieldsOf(tbl, sid) {
    match tyOfType(ctx, resolveType(tbl, gc, diag, pf.ty)) {
      case Ok(t) -> fs.add(TFieldSig(name = pf.name, ty = t, mutable = pf.mutable))
      case Err(_) -> return newList()
    }
  }
  fs
}

/// The fields of the opaque type `sid` declared in this package, in declaration order: its
/// representation is readable only here.  An imported opaque type has none.
pub func ownOpaqueFields(tbl: in SymbolTable, sid: in SymbolId): List[FieldDecl] {
  val res: List[FieldDecl] = newList()
  for s in tbl.symbols {
    match s.kind {
      case DKOpaque(i, d) -> if i.id == sid.id and not s.isImported and res.count == 0 {
        for m in d.members {
          match m {
            case OMField(fd) -> res.add(fd)
            case OMInvariant(_) -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  res
}

/// The type entry of the opaque type `sid` declared in this package: its parameters and fields.
func opaqueEntry(tbl: in SymbolTable, sid: in SymbolId, s: in Symbol, d: in OpaqueTypeDecl): Option[TSymEntry] {
  val names = extractGenericNames(d.generics)
  val ctx = newTyConvCtx(tbl)
  if names.count > 0 {
    tyConvBind(ctx, d.name, sid, names)
  }
  val gc = newGenericContext()
  gctxPushOwned(gc, names, d.name)
  val fs: List[TFieldSig] = newList()
  for fd in ownOpaqueFields(tbl, sid) {
    val diag: List[Diagnostic] = newList()
    match tyOfType(ctx, resolveType(tbl, gc, diag, fd.ty)) {
      case Ok(t) -> fs.add(TFieldSig(name = fd.name, ty = t, mutable = fd.isMutable))
      case Err(_) -> return None
    }
  }
  // An opaque type is never a structural record, so `==` on it (and on an instance of a generic one) is identity.
  Some(value = typeEntry(sid, names.count, fs).copy(identityEq = true))
}

/// The entry of every type the table declares, records with their fields: the
/// oracle for a `TNamed` in any type and for a field read.  A record whose field
/// types cannot be converted gets no entry, so a use of it is reported rather than
/// checked against a partial field list.
pub func typeEntries(tbl: in SymbolTable): List[TSymEntry] {
  val res: List[TSymEntry] = newList()
  val seen: Map[Int, Bool] = newMap()
  for s in tbl.symbols {
    var id: Option[SymbolId] = None
    var isRecord = false
    match s.kind {
      case DKRecord(i, _) -> {
        id = Some(value = i)
        isRecord = true
      }
      case DKExposedRec(i, _) -> {
        id = Some(value = i)
        isRecord = true
      }
      case DKUnion(i, _) -> {
        id = Some(value = i)
      }
      case DKEnum(i, _) -> {
        id = Some(value = i)
      }
      case DKOpaque(i, _) -> {
        id = Some(value = i)
      }
      case DKProtected(i, _) -> {
        id = Some(value = i)
      }
      case DKDistinctType(i, _) -> {
        id = Some(value = i)
      }
      case DKInterface(i, _) -> {
        id = Some(value = i)
      }
      case DKExternType(i, _) -> {
        id = Some(value = i)
      }
      case _ -> ()
    }
    match id {
      case Some(sid) -> if not seen.containsKey(sid.id) {
        seen.add(sid.id, true)
        if isRecord {
          val names = recordGenericNamesOf(tbl, sid)
          val ctx = newTyConvCtx(tbl)
          if names.count > 0 {
            tyConvBind(ctx, s.name, sid, names)
          }
          val fs: List[TFieldSig] = newList()
          val vars = varFieldNames(tbl, sid)
          var ok = true
          for f in fieldsOfRecord(tbl, sid) {
            match tyOfType(ctx, f.ty) {
              case Ok(t) -> fs.add(TFieldSig(name = f.name, ty = t, mutable = vars.containsKey(f.name)))
              case Err(_) -> {
                ok = false
              }
            }
          }
          if ok {
            res.add(withRecordInfo(tbl, sid, typeEntry(sid, names.count, fs)))
          }
        } else {
          match s.kind {
            case DKOpaque(_, d) -> if not s.isImported {
              match opaqueEntry(tbl, sid, s, d) {
                case Some(en) -> res.add(en)
                case None -> ()
              }
            } else {
              res.add(typeEntry(sid, 0, newList()))
            }
            case DKUnion(_, _) -> {
              val n = match parentUnionDeclOf(tbl, sid) { case Some(d) -> unionDeclGenericNames(d).count; case None -> 0 }
              res.add(typeEntry(sid, n, newList()))
            }
            // An interface's parameters are what its instances are made at (docs/70 phase 3c, mono slice 2).
            case DKInterface(_, d) -> res.add(
              typeEntry(sid, extractGenericNames(d.generics).count, newList()).copy(
                isInterface = true
              )
            )
            // A distinct type records its underlying type (a pass writes its zero as `X.from(zero)`).
            case DKDistinctType(_, _) -> {
              val bare = typeEntry(sid, 0, newList())
              match distinctUnderlyingOf(tbl, TyUser(id = sid, name = s.name, args = newList())) {
                case Some(u) -> match tyOfType(newTyConvCtx(tbl), u) {
                  case Ok(t) -> res.add(bare.copy(ty = Some(value = t)))
                  case Err(_) -> res.add(bare)
                }
                case None -> res.add(bare)
              }
            }
            case _ -> res.add(typeEntry(sid, protectedGenericNames(tbl, sid).count, protectedFieldSigs(tbl, sid)))
          }
        }
      }
      case None -> ()
    }
  }
  res
}

/// The entry of a module value the package declares: its kind says `val` or `const` (a read of it noted `TSkVal`).
func noteModuleValSym(env: in BuildEnv, sym: in SymbolId, ty: in Ty, isConst: in Bool): Unit {
  if env.syms.containsKey(sym.id) {
    env.syms.remove(sym.id)
  }
  env.syms.add(
    sym.id,
    TSymEntry(
      sym = sym,
      kind = if isConst { TSkConst } else { TSkVal },
      typeParamCount = 0,
      sig = None,
      fields = newList(),
      ty = Some(value = ty),
      mutable = false
    )
  )
}

/// Record the module value or function value `sym` a body reads, with the type the checker
/// gave the reading.  A `val` and a `const` are not assignable.
func noteGlobalSym(env: in BuildEnv, sym: in SymbolId, ty: in Ty): Unit {
  if env.syms.containsKey(sym.id) {
    return
  }
  env.syms.add(
    sym.id,
    TSymEntry(
      sym = sym,
      kind = TSkVal,
      typeParamCount = 0,
      sig = None,
      fields = newList(),
      ty = Some(value = ty),
      mutable = false
    )
  )
}
