//! ifacebuild_walk.l - the interface producer (docs/70 §9.2, §9.3): builds a
//! package's `Lyric.Iface.Iface` from its checked source.
//!
//! The declarations come from the same walk over the items that the resolver
//! makes (`Lyric.Resolve`, `resolve_collect.l`), with the same DefPaths, so an
//! interface and the resolver's table agree on what a package declares.  Each
//! declaration's written types are resolved by the checker (`resolveType`
//! against the checked package's symbol table) and converted to `Ty`
//! (`Lyric.IfaceConv`).  Only what a consumer can name is recorded: `pub` and
//! `internal` declarations, and extern types.  Default values, contracts and
//! bodies are not recorded yet (D327).
package Lyric.IfaceBuild

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols
import Lyric.Tir.{Ty, TTypeParam, TLit, TExpr}
import Lyric.Tir.Build.{buildHiddenBodies, buildMemberBodies, calleeKeysOfBody, buildPackageBodies, buildPackageContracts, buildPackageInvariants, buildPackageDefaults, dottedToMemberKey, newDepDefaults, newTyConvCtx, newTyConvCtxWith, DepDefaults}
import Lyric.Iface
import Lyric.IfaceConv
import Lyric.Version.{VERSION, BUILD_ID}
import Lyric.VerifierIface.{ProofInput, ProvenCandidate, OwnFnInfo, resolveProven, verifierVersion}
import Lyric.ModeChecker
import Lyric.Resolve.{funcDefPath, implDefPath, methodDefPath, reexportsOf, typeDefPath}
import Lyric.TypeChecker.{CheckResult, functionIsGenerator, GenericContext, newGenericContext, gctxPushOwned, resolveType}

func visOf(v: in Option[Visibility]): IfVis {
  match v {
    case Some(vis) -> match vis { case VisPub(_) -> IfPublic; case VisInternal(_) -> IfInternal }
    case None -> IfPrivate
  }
}

func isVisible(v: in IfVis): Bool {
  match v {
    case IfPrivate -> false
    case IfHidden -> false
    case _ -> true
  }
}

func genericNamesOf(gps: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match gps {
    case None -> ()
    case Some(g) -> {
      for gp in g.params {
        match gp {
          case GPType(name, _) -> names.add(name)
          case GPValue(name, _, _) -> names.add(name)
        }
      }
    }
  }
  names
}

// A frame for a declaration at `path` with the generics `gps`.
func frameOf(bc: in BuildCtx, path: in DefPath, gps: in Option[GenericParams]): ConvFrame {
  ConvFrame(owner = internDefPath(bc.tbl.interner, path), names = genericNamesOf(gps))
}

func withFrame(frames: in List[ConvFrame], f: in ConvFrame): List[ConvFrame] {
  val res: List[ConvFrame] = newList()
  for x in frames {
    res.add(x)
  }
  res.add(f)
  res
}

// `te` as the checker resolves it, with the generics of `frames` in scope.
func resolveTy(bc: in BuildCtx, frames: in List[ConvFrame], selfTy: in Option[Ty], te: in TypeExpr, what: in String): Ty {
  val ctx = newGenericContext()
  for f in frames {
    gctxPushOwned(ctx, f.names, "#" + toString(f.owner.id))
  }
  val diag: List[Diagnostic] = newList()
  val t = resolveType(bc.tbl, ctx, diag, te)
  if diag.count > 0 {
    buildFail(bc, what + ": " + diag[0].message)
  }
  tyOf(bc, frames, selfTy, t, what)
}

func constraintTypeArgs(bc: in BuildCtx, frames: in List[ConvFrame], cr: in ConstraintRef, what: in String): List[Ty] {
  val res: List[Ty] = newList()
  for a in cr.args {
    match a {
      case TAType(te) -> res.add(resolveTy(bc, frames, None, te, what))
      case TAValue(_) -> buildFail(bc, what + ": a value argument in a constraint is not recorded")
    }
  }
  res
}

func boundsFor(
  bc: in BuildCtx, frames: in List[ConvFrame], wc: in Option[WhereClause], name: in String, what: in String
): List[Ty] {
  val res: List[Ty] = newList()
  match wc {
    case None -> ()
    case Some(clause) -> {
      for b in clause.bounds {
        if b.name == name {
          for cr in b.constraints {
            res.add(boundTy(bc, modulePathJoin(cr.head.segments), constraintTypeArgs(bc, frames, cr, what)))
          }
        }
      }
    }
  }
  res
}

func typeParamsOf(
  bc: in BuildCtx,
  frames: in List[ConvFrame],
  gps: in Option[GenericParams],
  wc: in Option[WhereClause],
  what: in String,
): List[TTypeParam] {
  val res = mkTypeParams()
  match gps {
    case None -> ()
    case Some(g) -> {
      for gp in g.params {
        match gp {
          case GPType(name, _) -> res.add(mkTypeParam(name, boundsFor(bc, frames, wc, name, what), None))
          case GPValue(name, constraint, _) -> {
            val vt = resolveTy(bc, frames, None, constraint, what)
            res.add(mkTypeParam(name, boundsFor(bc, frames, wc, name, what), Some(value = vt)))
          }
        }
      }
    }
  }
  res
}

// ── Functions ────────────────────────────────────────────────────────────────
func annotationNamed(anns: in List[Annotation], name: in String): Bool {
  for a in anns {
    if modulePathJoin(a.name.segments) == name {
      return true
    }
  }
  false
}

func ifVerifOf(v: in VerificationLevel): IfVerif {
  match v {
    case VLRuntimeChecked -> IfRuntimeChecked
    case VLProofRequired -> IfProofRequired
    case VLProofRequiredUnsafe -> IfProofRequiredUnsafe
    case VLProofRequiredChecked -> IfProofRequiredChecked
    case VLAxiom -> IfAxiom
  }
}

// The built default of parameter `name` of the function keyed `fnKey`, when the interface can record it.
func builtDefault(bc: in BuildCtx, fnKey: in String, name: in String): Option[IfDefault] {
  match mapGet(bc.defaults, fnKey) {
    case Some(byName) -> match mapGet(byName, name) {
      case Some(d) -> if defaultCarriable(d.expr) { Some(value = d) } else { None }
      case None -> None
    }
    case None -> None
  }
}

func paramsOf(
  bc: in BuildCtx,
  frames: in List[ConvFrame],
  selfTy: in Option[Ty],
  ps: in List[Param],
  what: in String,
  dfltKey: in String,
): List[IfParam] {
  val res: List[IfParam] = newList()
  for p in ps {
    val mode = match p.mode { case PMIn -> 0; case PMOut -> 1; case PMInout -> 2 }
    val hasDefault = match p.dflt { case Some(_) -> true; case None -> false }
    val param = mkParam(p.name, mode, resolveTy(bc, frames, selfTy, p.ty, what), hasDefault)
    match builtDefault(bc, dfltKey, p.name) {
      case Some(d) -> res.add(param.copy(dflt = Some(value = d.expr), dfltEntries = d.entries))
      case None -> res.add(param)
    }
  }
  res
}

// A callable's detail.  `outer` are the frames of the owner (a type's generics
// for a method); `path` the callable's own DefPath, whose generics make the
// innermost frame.
func callableDetail(
  bc: in BuildCtx,
  outer: in List[ConvFrame],
  selfTy: in Option[Ty],
  path: in DefPath,
  gps: in Option[GenericParams],
  wc: in Option[WhereClause],
  ps: in List[Param],
  ret: in Option[TypeExpr],
  isAsync: in Bool,
  isAxiom: in Bool,
  isPure: in Bool,
  isGenerator: in Bool,
  // The key the builder holds this callable's defaults under, when it is not `path`'s: a dot-named function is declared
  // here as `Owner::name(..)` and built as `Owner.name(..)`.
  dfltPath: in Option[DefPath] = None,
): IfDetail {
  val what = defPathKey(path)
  val dfltKey = match dfltPath { case Some(p) -> defPathKey(p); case None -> what }
  val frames = withFrame(outer, frameOf(bc, path, gps))
  val result = match ret { case Some(te) -> resolveTy(bc, frames, selfTy, te, what); case None -> tyUnitValue() }
  IfDFunc(
    typeParams = typeParamsOf(bc, frames, gps, wc, what),
    params = paramsOf(bc, frames, selfTy, ps, what, dfltKey),
    ret = result,
    isAsync = isAsync,
    isAxiom = isAxiom,
    isPure = isPure,
    isGenerator = isGenerator
  )
}

func funcDetail(
  bc: in BuildCtx,
  outer: in List[ConvFrame],
  selfTy: in Option[Ty],
  path: in DefPath,
  fn: in FunctionDecl,
  fileLevel: in VerificationLevel,
  dfltPath: in Option[DefPath] = None,
): IfDetail {
  val level = levelOfFunction(fileLevel, fn)
  callableDetail(
    bc,
    outer,
    selfTy,
    path,
    fn.generics,
    fn.whereClause,
    fn.params,
    fn.ret,
    fn.isAsync,
    vlIsAxiom(level),
    isFuncPure(fn),
    functionIsGenerator(fn),
    dfltPath
  )
}

func sigDetail(
  bc: in BuildCtx, outer: in List[ConvFrame], selfTy: in Option[Ty], path: in DefPath, sig: in FunctionSig
): IfDetail {
  callableDetail(
    bc,
    outer,
    selfTy,
    path,
    sig.generics,
    sig.whereClause,
    sig.params,
    sig.ret,
    sig.isAsync,
    false,
    annotationNamed(sig.annotations, "pure"),
    false
  )
}

func emit(acc: in List[IfDecl], path: in DefPath, kind: in IfKind, vis: in IfVis, detail: in IfDetail) {
  acc.add(IfDecl(path = path, kind = kind, vis = vis, detail = detail))
}

func addMethod(
  bc: in BuildCtx,
  acc: in List[IfDecl],
  outer: in List[ConvFrame],
  selfTy: in Option[Ty],
  owner: in DefPath,
  fn: in FunctionDecl,
  vis: in IfVis,
  fileLevel: in VerificationLevel,
) {
  val path = methodDefPath(owner, fn.name, fn.params)
  emit(acc, path, IfKMethod, vis, funcDetail(bc, outer, selfTy, path, fn, fileLevel))
}

// ── Fields and cases ─────────────────────────────────────────────────────────
func fieldsOfRecord(
  bc: in BuildCtx, frames: in List[ConvFrame], members: in List[RecordMember], what: in String
): List[IfField] {
  val res: List[IfField] = newList()
  for m in members {
    match m {
      case RMField(f) -> {
        val hasDefault = match f.dflt { case Some(_) -> true; case None -> false }
        val field = mkField(f.name, resolveTy(bc, frames, None, f.ty, what + "." + f.name), f.isMutable, hasDefault)
        match builtDefault(bc, what, f.name) {
          case Some(d) -> res.add(field.copy(dflt = Some(value = d.expr), dfltEntries = d.entries))
          case None -> res.add(field)
        }
      }
      case _ -> ()
    }
  }
  res
}

/// A protected type's fields, with the default each initialiser gives (`SessionRegistry()` leaves them out).
func fieldsOfProtected(
  bc: in BuildCtx, frames: in List[ConvFrame], members: in List[ProtectedMember], what: in String
): List[IfField] {
  val res: List[IfField] = newList()
  for m in members {
    match m {
      case PMField(pf) -> {
        val name = match pf {
          case PFVar(n, _, _, _, _, _) -> n
          case PFLet(n, _, _, _, _, _) -> n
          case PFImmutable(fd) -> fd.name
        }
        val tyExpr = match pf {
          case PFVar(_, t, _, _, _, _) -> t
          case PFLet(_, t, _, _, _, _) -> t
          case PFImmutable(fd) -> fd.ty
        }
        val mutable = match pf {
          case PFVar(_, _, _, _, _, _) -> true
          case PFLet(_, _, _, _, _, _) -> false
          case PFImmutable(fd) -> fd.isMutable
        }
        val hasDefault = match pf {
          case PFVar(_, _, i, _, _, _) -> isSome(i)
          case PFLet(_, _, i, _, _, _) -> isSome(i)
          case PFImmutable(fd) -> isSome(fd.dflt)
        }
        val field = mkField(name, resolveTy(bc, frames, None, tyExpr, what + "." + name), mutable, hasDefault)
        match builtDefault(bc, what, name) {
          case Some(d) -> res.add(field.copy(dflt = Some(value = d.expr), dfltEntries = d.entries))
          case None -> res.add(field)
        }
      }
      case _ -> ()
    }
  }
  res
}

func fieldsOfCase(
  bc: in BuildCtx, frames: in List[ConvFrame], fields: in List[UnionField], what: in String
): List[IfField] {
  val res: List[IfField] = newList()
  var i = 0
  for f in fields {
    match f {
      case UFNamed(name, ty, _) -> res.add(mkField(name, resolveTy(bc, frames, None, ty, what), false, false))
      case UFPos(ty, _) -> res.add(mkField("_" + toString(i), resolveTy(bc, frames, None, ty, what), false, false))
    }
    i = i + 1
  }
  res
}

// ── Constants ────────────────────────────────────────────────────────────────
// The literal an initialiser is, or `None`: only a plain literal is recorded as
// a constant's value.
func literalOf(e: in Expr): Option[TLit] {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, _, _) -> Some(value = mkLitInt(v))
      case LFloat(v, _, _) -> Some(value = mkLitFloat(v))
      case LChar(cp) -> Some(value = mkLitChar(cp))
      case LString(t) -> Some(value = mkLitString(t))
      case LTripleString(t) -> Some(value = mkLitString(t))
      case LRawString(t) -> Some(value = mkLitString(t))
      case LBool(b) -> Some(value = mkLitBool(b))
      case LUnit -> None
    }
    case EPrefix(op, inner) -> match op {
      case PreNeg -> match inner.kind {
        case ELiteral(lit) -> match lit {
          case LInt(v, _, _) -> Some(
            value = mkLitInt(
              0i64 - v
            )
          )
          case LFloat(v, _, _) -> Some(
            value = mkLitFloat(
              0.0 - v
            )
          )
          case _ -> None
        }
        case _ -> None
      }
      case _ -> None
    }
    case EParen(inner) -> literalOf(inner)
    case _ -> None
  }
}

// ── Range bounds ─────────────────────────────────────────────────────────────
func boundLong(bc: in BuildCtx, e: in Expr, what: in String): Option[Long] {
  val b = foldLiteralBound(e)
  if b.ok and not b.isFloat {
    Some(value = b.l)
  } else {
    buildFail(bc, what + ": a range bound that is not an integer literal cannot be recorded")
    None
  }
}

func boundDouble(bc: in BuildCtx, e: in Expr, single: in Bool, what: in String): Option[Double] {
  val b = foldLiteralBound(e)
  if b.ok {
    Some(value = if single { b.f32 } else { b.d })
  } else {
    buildFail(bc, what + ": a range bound that is not a numeric literal cannot be recorded")
    None
  }
}

func refinedOf(bc: in BuildCtx, base: in Ty, rb: in RangeBound, what: in String): Ty {
  if tyIsFloatValue(base) {
    val single = tyIsSingleValue(base)
    match rb {
      case RBClosed(lo, hi) -> mkRefinedFloat(
        base,
        boundDouble(bc, lo, single, what),
        boundDouble(bc, hi, single, what),
        true
      )
      case RBHalfOpen(lo, hi, _) -> mkRefinedFloat(
        base,
        boundDouble(bc, lo, single, what),
        boundDouble(bc, hi, single, what),
        false
      )
      case RBLowerOpen(hi) -> mkRefinedFloat(base, None, boundDouble(bc, hi, single, what), true)
      case RBUpperOpen(lo) -> mkRefinedFloat(base, boundDouble(bc, lo, single, what), None, false)
    }
  } else {
    match rb {
      case RBClosed(lo, hi) -> mkRefined(base, boundLong(bc, lo, what), boundLong(bc, hi, what), true)
      case RBHalfOpen(lo, hi, _) -> mkRefined(base, boundLong(bc, lo, what), boundLong(bc, hi, what), false)
      case RBLowerOpen(hi) -> mkRefined(base, None, boundLong(bc, hi, what), true)
      case RBUpperOpen(lo) -> mkRefined(base, boundLong(bc, lo, what), None, false)
    }
  }
}

// ── Items ────────────────────────────────────────────────────────────────────
func addRecordLike(
  bc: in BuildCtx,
  acc: in List[IfDecl],
  decl: in RecordDecl,
  kind: in IfKind,
  vis: in IfVis,
  fileLevel: in VerificationLevel,
) {
  val path = typeDefPath(bc.pkg, decl.name)
  val frame = frameOf(bc, path, decl.generics)
  val frames = withFrame(newList(), frame)
  val what = defPathKey(path)
  emit(
    acc,
    path,
    kind,
    vis,
    IfDRecord(
      typeParams = typeParamsOf(bc, frames, decl.generics, decl.whereClause, what),
      fields = fieldsOfRecord(bc, frames, decl.members, what)
    )
  )
  for m in decl.members {
    match m {
      case RMFunc(fn) -> addMethod(
        bc,
        acc,
        frames,
        Some(value = selfOfType(frame.owner, frame.names.count)),
        path,
        fn,
        vis,
        fileLevel
      )
      case _ -> ()
    }
  }
}

func implMemberDeclaresDefault(fn: in FunctionDecl): Bool {
  for p in fn.params {
    if isSome(p.dflt) {
      return true
    }
  }
  false
}

// A non-generic `impl` member that declares a default: a call on the concrete type takes the `impl`
// method's own default, not the interface's (language reference 6.1), so the member needs a declaration for
// the default to be carried.  An `impl` has no visibility of its own and applies wherever its type is
// visible, so this runs before the visibility gate.  A generic `impl` exports none (#8099).
func addImplDefaults(bc: in BuildCtx, acc: in List[IfDecl], decl: in ImplDecl, fileLevel: in VerificationLevel) {
  if isSome(decl.generics) {
    return
  }
  val implPath = implDefPath(bc.pkg, decl)
  val selfTy = Some(value = resolveTy(bc, newList(), None, decl.target, defPathKey(implPath)))
  for m in decl.members {
    match m {
      case IMplFunc(fn) -> if implMemberDeclaresDefault(fn) {
        addMethod(bc, acc, newList(), selfTy, implPath, fn, IfPublic, fileLevel)
      }
      case IMplAssoc(_) -> ()
    }
  }
}

// The simple name of an impl's target type, or "" for a target that is not a named type.
func implTargetName(decl: in ImplDecl): String {
  match decl.target.kind {
    case TRef(path) -> path.segments[path.segments.count - 1]
    case TGenericApp(h, _) -> h.segments[h.segments.count - 1]
    case _ -> ""
  }
}

// Whether `t` is a type the package itself declares: its DefPath is under the package's.
func declaredByPackage(bc: in BuildCtx, t: in Ty): Bool {
  match t {
    case TNamed(sym, _) -> match defPathKeyOf(bc.tbl.interner, sym) {
      case Some(k) -> k.startsWith(bc.pkg + "::")
      case None -> false
    }
    case _ -> false
  }
}

// An `impl Iface for Target` of a type the package declares `pub`.  The impl has no visibility of its own.
func addImpl(bc: in BuildCtx, acc: in List[IfDecl], decl: in ImplDecl, fileLevel: in VerificationLevel) {
  if not bc.pubTypes.contains(implTargetName(decl)) {
    return
  }
  val path = implDefPath(bc.pkg, decl)
  val frames = withFrame(newList(), frameOf(bc, path, decl.generics))
  val what = defPathKey(path)
  // The name matched a `pub` type of this package; the resolved target must be that type, not a type of
  // another package that shares its simple name.
  val target = resolveTy(bc, frames, None, decl.target, what)
  if not declaredByPackage(bc, target) {
    return
  }
  val ifaceTy = boundTy(bc, modulePathJoin(decl.iface.head.segments), constraintTypeArgs(bc, frames, decl.iface, what))
  emit(
    acc,
    path,
    IfKImpl,
    IfPublic,
    IfDImpl(
      typeParams = typeParamsOf(bc, frames, decl.generics, decl.whereClause, what),
      iface = ifaceTy,
      target = target
    )
  )
  // The members of a generic `impl` that have a body are method declarations under the impl, so a consumer
  // can find the body each carries (D1227).  A non-generic `impl` declares one only for a default.
  if isSome(decl.generics) {
    val selfTy = Some(value = target)
    for m in decl.members {
      match m {
        case IMplFunc(fn) -> if isSome(fn.body) { addMethod(bc, acc, frames, selfTy, path, fn, IfPublic, fileLevel) }
        case IMplAssoc(_) -> ()
      }
    }
  }
}

func addItem(bc: in BuildCtx, acc: in List[IfDecl], it: in Item, fileLevel: in VerificationLevel) {
  val vis = visOf(it.visibility)
  val pkg = bc.pkg
  match it.kind {
    case IExternType(decl) -> {
      val path = if decl.clrName.length > 0 { externTypeDefPath(decl.clrName) } else { typeDefPath(pkg, decl.name) }
      val frames = withFrame(newList(), frameOf(bc, path, decl.generics))
      emit(
        acc,
        path,
        IfKExternType,
        IfPublic,
        IfDExtern(typeParams = typeParamsOf(bc, frames, decl.generics, None, defPathKey(path)), host = decl.clrName)
      )
    }
    case IImpl(decl) -> {
      addImpl(bc, acc, decl, fileLevel)
      addImplDefaults(bc, acc, decl, fileLevel)
    }
    case _ -> if isVisible(vis) { addVisibleItem(bc, acc, it, vis, fileLevel) }
  }
}

func addVisibleItem(bc: in BuildCtx, acc: in List[IfDecl], it: in Item, vis: in IfVis, fileLevel: in VerificationLevel) {
  val pkg = bc.pkg
  match it.kind {
    case IRecord(decl) -> addRecordLike(bc, acc, decl, IfKRecord, vis, fileLevel)
    case IExposedRec(decl) -> addRecordLike(bc, acc, decl, IfKExposedRecord, vis, fileLevel)
    case IUnion(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val frames = withFrame(newList(), frameOf(bc, path, decl.generics))
      val what = defPathKey(path)
      emit(acc, path, IfKUnion, vis, IfDType(typeParams = typeParamsOf(bc, frames, decl.generics, decl.whereClause, what)))
      for c in decl.cases {
        val cpath = memberDefPath(path, c.name)
        emit(acc, cpath, IfKUnionCase, vis, IfDCase(fields = fieldsOfCase(bc, frames, c.fields, defPathKey(cpath))))
      }
    }
    case IEnum(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      emit(acc, path, IfKEnum, vis, IfDType(typeParams = mkTypeParams()))
      for c in decl.cases {
        emit(acc, memberDefPath(path, c.name), IfKEnumCase, vis, IfDCase(fields = newList()))
      }
    }
    case IOpaque(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val frames = withFrame(newList(), frameOf(bc, path, decl.generics))
      emit(
        acc,
        path,
        IfKOpaque,
        vis,
        IfDType(typeParams = typeParamsOf(bc, frames, decl.generics, decl.whereClause, defPathKey(path)))
      )
    }
    case IProtected(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val pframe = frameOf(bc, path, decl.generics)
      val frames = withFrame(newList(), pframe)
      emit(
        acc,
        path,
        IfKProtected,
        vis,
        IfDRecord(
          typeParams = typeParamsOf(bc, frames, decl.generics, decl.whereClause, defPathKey(path)),
          fields = fieldsOfProtected(bc, frames, decl.members, defPathKey(path))
        )
      )
      for m in decl.members {
        match m {
          case PMFunc(fn) -> addMethod(
            bc,
            acc,
            frames,
            Some(value = selfOfType(pframe.owner, pframe.names.count)),
            path,
            fn,
            vis,
            fileLevel
          )
          case PMEntry(e) -> {
            val epath = methodDefPath(path, e.name, e.params)
            emit(
              acc,
              epath,
              IfKMethod,
              vis,
              callableDetail(bc, frames, None, epath, None, None, e.params, e.ret, false, false, false, false)
            )
          }
          case _ -> ()
        }
      }
    }
    case IDistinctType(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val frames = withFrame(newList(), frameOf(bc, path, decl.generics))
      val what = defPathKey(path)
      val base = resolveTy(bc, frames, None, decl.underlying, what)
      val underlying = match decl.rangeClause { case Some(rb) -> refinedOf(bc, base, rb, what); case None -> base }
      emit(
        acc,
        path,
        IfKDistinct,
        vis,
        IfDAlias(typeParams = typeParamsOf(bc, frames, decl.generics, None, what), underlying = underlying)
      )
    }
    case ITypeAlias(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val frames = withFrame(newList(), frameOf(bc, path, decl.generics))
      val what = defPathKey(path)
      emit(
        acc,
        path,
        IfKAlias,
        vis,
        IfDAlias(
          typeParams = typeParamsOf(bc, frames, decl.generics, None, what),
          underlying = resolveTy(bc, frames, None, decl.rhs, what)
        )
      )
    }
    case IInterface(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val frame = frameOf(bc, path, decl.generics)
      val frames = withFrame(newList(), frame)
      emit(
        acc,
        path,
        IfKInterface,
        vis,
        IfDType(typeParams = typeParamsOf(bc, frames, decl.generics, decl.whereClause, defPathKey(path)))
      )
      val selfSome = Some(value = selfOfInterface(frame.owner))
      for m in decl.members {
        match m {
          case IMSig(sig) -> {
            val mpath = methodDefPath(path, sig.name, sig.params)
            emit(acc, mpath, IfKMethod, vis, sigDetail(bc, frames, selfSome, mpath, sig))
          }
          case IMFunc(fn) -> addMethod(bc, acc, frames, selfSome, path, fn, vis, fileLevel)
          case IMAssoc(_) -> ()
        }
      }
    }
    case IFunc(decl) -> {
      val dot = indexOfDot(decl.name)
      if dot > 0 {
        val owner = typeDefPath(pkg, decl.name.substring(0, dot))
        val member = decl.name.substring(dot + 1)
        val path = methodDefPath(owner, member, decl.params)
        val ownerSelf = match mapGet(bc.owners, decl.name.substring(0, dot)) {
          case Some(n) -> Some(value = selfOfType(internDefPath(bc.tbl.interner, owner), n))
          case None -> None
        }
        val built = funcDefPath(pkg, decl.name, decl.params)
        emit(acc, path, IfKMethod, vis, funcDetail(bc, newList(), ownerSelf, path, decl, fileLevel, Some(value = built)))
      } else {
        val path = funcDefPath(pkg, decl.name, decl.params)
        emit(acc, path, IfKFunc, vis, funcDetail(bc, newList(), None, path, decl, fileLevel))
      }
    }
    case IExternFunc(decl) -> {
      val path = funcDefPath(pkg, decl.name, decl.params)
      emit(
        acc,
        path,
        IfKFunc,
        vis,
        callableDetail(bc, newList(), None, path, None, None, decl.params, decl.ret, false, false, false, false)
      )
    }
    case IConst(decl) -> {
      val what = pkg + "::" + decl.name
      emit(
        acc,
        topDefPath(pkg, decl.name),
        IfKConst,
        vis,
        IfDValue(ty = resolveTy(bc, newList(), None, decl.ty, what), mutable = false, value = literalOf(decl.init))
      )
    }
    case IVal(decl) -> {
      match decl.pattern.kind {
        case PBinding(name, None) -> {
          val what = pkg + "::" + name
          match decl.ty {
            case Some(te) -> emit(
              acc,
              topDefPath(pkg, name),
              IfKVal,
              vis,
              IfDValue(
                ty = resolveTy(bc, newList(), None, te, what),
                mutable = false,
                value = literalOf(decl.init)
              )
            )
            case None -> match mapGet(bc.tbl.moduleValTypes, name) {
              case Some(checked) -> emit(
                acc,
                topDefPath(pkg, name),
                IfKVal,
                vis,
                IfDValue(
                  ty = resolveTy(bc, newList(), None, checked, what),
                  mutable = false,
                  value = literalOf(decl.init)
                )
              )
              case None -> buildFail(bc, what + ": the checker recorded no type for this pub val")
            }
          }
        }
        case _ -> ()
      }
    }
    case IWire(decl) -> emit(acc, topDefPath(pkg, decl.name), IfKWire, vis, IfDNone)
    case IScopeKind(decl) -> emit(acc, topDefPath(pkg, decl.name), IfKScope, vis, IfDNone)
    case IConfig(decl) -> emit(acc, topDefPath(pkg, decl.name), IfKConfig, vis, IfDNone)
    case IAspect(decl) -> emit(acc, topDefPath(pkg, decl.name), IfKAspect, vis, IfDNone)
    case _ -> ()
  }
}

// The name of a `pub` type, or of an extern type, the package declares.
func notePubType(bc: in BuildCtx, it: in Item) {
  val isPub = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
  match it.kind {
    case IRecord(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IExposedRec(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IUnion(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IEnum(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IInterface(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IDistinctType(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IOpaque(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IProtected(d) -> if isPub { bc.pubTypes.add(d.name) }
    case IExternType(d) -> bc.pubTypes.add(d.name)
    case _ -> ()
  }
}

// The generic parameter count of a type the package declares.
func noteOwner(bc: in BuildCtx, it: in Item) {
  match it.kind {
    case IRecord(d) -> bc.owners.add(d.name, genericNamesOf(d.generics).count)
    case IExposedRec(d) -> bc.owners.add(d.name, genericNamesOf(d.generics).count)
    case IUnion(d) -> bc.owners.add(d.name, genericNamesOf(d.generics).count)
    case IOpaque(d) -> bc.owners.add(d.name, genericNamesOf(d.generics).count)
    case IProtected(d) -> bc.owners.add(d.name, genericNamesOf(d.generics).count)
    case IEnum(d) -> bc.owners.add(d.name, 0)
    case _ -> ()
  }
}

func indexOfDot(s: in String): Int {
  var i = 0
  while i < s.length {
    if s.substring(i, 1) == "." {
      return i
    }
    i = i + 1
  }
  -1
}

// A function's own verification level, proof status and contract (docs/70 §9.2, §10.3).  An `@axiom` function
// is trusted; any other takes the package's level and is unproven until `lyric prove` records it.  A function
// whose contract was not built (an interface method's signature) has none recorded.
func withFuncExtras(d: in IfDecl, contracts: in Map[String, IfContracts], pkgLevel: in IfVerif): IfDecl {
  match d.detail {
    case IfDFunc(_, _, _, _, isAxiom, _, _) -> d.copy(
      level = if isAxiom then IfAxiom else pkgLevel,
      proof = if isAxiom then IfPAxiom else IfPNone,
      contracts = mapGet(contracts, defPathKey(d.path))
    )
    case _ -> d
  }
}

// ── Attributes (format 10) ───────────────────────────────────────────────────
func derivesOfAnns(anns: in List[Annotation]): List[String] {
  val res: List[String] = newList()
  for ann in anns {
    if ann.name.segments.count == 1 and ann.name.segments[0] == "derive" {
      for a in ann.args {
        match a {
          case ABare(nm, _) -> res.add(nm)
          case AAName(nm, _, _) -> res.add(nm)
          case _ -> ()
        }
      }
    }
  }
  res
}

func externTargetOfAnns(anns: in List[Annotation]): String {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == "externTarget" {
      for arg in a.args {
        match arg {
          case ALiteral(v, _) -> match v { case AVString(s, _) -> { return s }; case _ -> () }
          case AAName(_, v, _) -> match v { case AVString(s, _) -> { return s }; case _ -> () }
          case _ -> ()
        }
      }
    }
  }
  ""
}

func externHintOfAnns(anns: in List[Annotation]): String {
  if annotationNamed(anns, "externStatic") {
    return "static"
  }
  if annotationNamed(anns, "externInstance") {
    return "instance"
  }
  ""
}

func funcAttrs(fn: in FunctionDecl, inBody: in Bool): IfAttrs {
  noAttrs(0).copy(
    isIo = annotationNamed(fn.annotations, "io"),
    inBody = inBody,
    externTarget = externTargetOfAnns(fn.annotations),
    externHint = externHintOfAnns(fn.annotations)
  )
}

func recordHasVarField(decl: in RecordDecl): Bool {
  for m in decl.members {
    match m {
      case RMField(f) -> if f.isMutable { return true }
      case _ -> ()
    }
  }
  false
}

/// The attributes of each declaration the package makes, by DefPath key.
func attrsByKey(pkg: in String, file: in SourceFile): Map[String, IfAttrs] {
  val m: Map[String, IfAttrs] = newMap()
  for it in file.items {
    match it.kind {
      case IRecord(d) -> {
        val path = typeDefPath(pkg, d.name)
        m.add(
          defPathKey(path),
          noAttrs(0).copy(
            isRef = d.isRef or recordHasVarField(d),
            isForeign = d.isForeign,
            derives = derivesOfAnns(it.annotations),
            sendable = annotationNamed(it.annotations, "sendable")
          )
        )
        for mem in d.members {
          match mem {
            case RMFunc(fn) -> m.add(defPathKey(methodDefPath(path, fn.name, fn.params)), funcAttrs(fn, true))
            case _ -> ()
          }
        }
      }
      case IExposedRec(d) -> m.add(
        defPathKey(typeDefPath(pkg, d.name)),
        noAttrs(0).copy(
          derives = derivesOfAnns(it.annotations),
          sendable = annotationNamed(it.annotations, "sendable")
        )
      )
      case IUnion(d) -> m.add(
        defPathKey(typeDefPath(pkg, d.name)),
        noAttrs(0).copy(derives = derivesOfAnns(it.annotations))
      )
      case IOpaque(d) -> m.add(
        defPathKey(typeDefPath(pkg, d.name)),
        noAttrs(0).copy(sendable = annotationNamed(it.annotations, "sendable"))
      )
      case IDistinctType(d) -> m.add(defPathKey(typeDefPath(pkg, d.name)), noAttrs(0).copy(derives = d.derives))
      case IProtected(d) -> {
        val path = typeDefPath(pkg, d.name)
        for mem in d.members {
          match mem {
            case PMFunc(fn) -> m.add(defPathKey(methodDefPath(path, fn.name, fn.params)), funcAttrs(fn, true))
            case PMEntry(e) -> m.add(
              defPathKey(methodDefPath(path, e.name, e.params)),
              noAttrs(0).copy(inBody = true, isEntry = true)
            )
            case _ -> ()
          }
        }
      }
      case IInterface(d) -> {
        val path = typeDefPath(pkg, d.name)
        for mem in d.members {
          match mem {
            case IMFunc(fn) -> m.add(defPathKey(methodDefPath(path, fn.name, fn.params)), funcAttrs(fn, true))
            case IMSig(sig) -> m.add(
              defPathKey(methodDefPath(path, sig.name, sig.params)),
              noAttrs(0).copy(isIo = annotationNamed(sig.annotations, "io"))
            )
            case _ -> ()
          }
        }
      }
      case IFunc(fn) -> {
        val dot = indexOfDot(fn.name)
        if dot > 0 {
          val owner = typeDefPath(pkg, fn.name.substring(0, dot))
          m.add(defPathKey(methodDefPath(owner, fn.name.substring(dot + 1), fn.params)), funcAttrs(fn, false))
        } else {
          m.add(defPathKey(funcDefPath(pkg, fn.name, fn.params)), funcAttrs(fn, false))
        }
      }
      case IExternFunc(d) -> m.add(defPathKey(funcDefPath(pkg, d.name, d.params)), noAttrs(0).copy(symbol = d.symbol))
      case IExternType(d) -> {
        val path = if d.clrName.length > 0 { externTypeDefPath(d.clrName) } else { typeDefPath(pkg, d.name) }
        m.add(
          defPathKey(path),
          noAttrs(0).copy(declName = d.name, clrQuoted = d.clrNameQuoted, arityAppended = d.arityAppended)
        )
      }
      case _ -> ()
    }
  }
  m
}

func withAttrs(d: in IfDecl, attrs: in Map[String, IfAttrs], position: in Int): IfDecl {
  val a = match mapGet(attrs, defPathKey(d.path)) { case Some(x) -> x; case None -> noAttrs(0) }
  d.copy(attrs = a.copy(position = position))
}

/// A dot-named generic function (`func Vec.total[N: Nat]`, the form a value-generic record's method takes, D173) is built under the key the
/// checker gives it (`Pkg::Vec.total(Vec[N])`) and declared in the interface as a method of its first name (`Pkg::Vec::total(Vec[N])`), so its
/// body and clauses are also recorded under the declaration's key, which is where a consumer reads them (D1492).
func declareDottedBodies(bodies: in Map[String, IfBody], contracts: in Map[String, IfContracts]): Unit {
  for k in mapKeys(bodies) {
    match dottedToMemberKey(k) {
      case Some(mk) -> {
        match mapGet(bodies, k) {
          case Some(b) -> if not bodies.containsKey(mk) {
            bodies.add(mk, b)
            match mapGet(contracts, k) {
              case Some(c) -> if not contracts.containsKey(mk) { contracts.add(mk, c) }
              case None -> ()
            }
          }
          case None -> ()
        }
      }
      case None -> ()
    }
  }
}

// The bodies the codec can write: a body that names a symbol with no DefPath, or reads a local no
// declaration introduces, is left out (the interface then carries none for the function) rather than
// failing the write of the whole interface.
func recordableBodies(it: in DefPathInterner, bodies: in Map[String, IfBody]): Map[String, IfBody] {
  val res: Map[String, IfBody] = newMap()
  for k in mapKeys(bodies) {
    match mapGet(bodies, k) {
      case Some(b) -> {
        val w = newIfaceWriter()
        putBody(w, it, b)
        if w.err.length == 0 {
          res.add(k, b)
        }
      }
      case None -> ()
    }
  }
  res
}

// ── Hidden exports (docs/70 §9.4) ────────────────────────────────────────────
/// The deepest chain of private callees (a carried body reaches a private function whose body reaches
/// another) the closure follows before it reports T0223 rather than truncate silently.
pub val hiddenExportRounds: Int = 64

// The private functions a carried body reaches, transitively through the bodies that are carried: each is
// a declaration of the interface with hidden visibility, and a generic one carries its own body (a consumer
// specialises it like a `pub` generic).  A non-generic one has its signature only: the library's binary
// has it.  Returns the bodies of the generic ones, by DefPath key.
func addHiddenExports(
  bc: in BuildCtx,
  res: in CheckResult,
  file: in SourceFile,
  decls: in List[IfDecl],
  bodies: in Map[String, IfBody],
  fileLevel: in VerificationLevel,
): Map[String, IfBody] {
  val pkg = bc.pkg
  val tbl = res.symbols
  val priv: Map[String, Item] = newMap()
  for it in file.items {
    match it.kind {
      case IFunc(fd) -> if not isSome(it.visibility) and not isSome(fd.visibility) and indexOfDot(fd.name) < 0 and isSome(fd.body) {
        if not annotationNamed(fd.annotations, "externTarget") {
          priv.add(defPathKey(funcDefPath(pkg, fd.name, fd.params)), it)
        }
      }
      case _ -> ()
    }
  }
  val hidden: Map[String, Bool] = newMap()
  val made: Map[String, IfBody] = newMap()
  var frontier: List[String] = newList()
  for bk in mapKeys(bodies) {
    match mapGet(bodies, bk) {
      case Some(b) -> {
        for ck in calleeKeysOfBody(tbl, b.body) {
          frontier.add(ck)
        }
      }
      case None -> ()
    }
  }
  var rounds = 0
  while frontier.count > 0 and rounds < hiddenExportRounds {
    rounds = rounds + 1
    val fresh: Map[String, Bool] = newMap()
    for k in frontier {
      if priv.containsKey(k) and not hidden.containsKey(k) and not fresh.containsKey(k) {
        fresh.add(k, true)
      }
    }
    val next: List[String] = newList()
    if fresh.count > 0 {
      for k in mapKeys(fresh) {
        hidden.add(k, true)
      }
      val built = recordableBodies(tbl.interner, buildHiddenBodies(newTyConvCtx(tbl), tbl, file, fresh))
      for bk in mapKeys(built) {
        match mapGet(built, bk) {
          case Some(b) -> {
            made.add(bk, b)
            for ck in calleeKeysOfBody(tbl, b.body) {
              next.add(ck)
            }
          }
          case None -> ()
        }
      }
    }
    frontier = next
  }
  if frontier.count > 0 {
    buildFail(
      bc,
      pkg + ": the private functions carried bodies reach chain deeper than " + toString(hiddenExportRounds) +
        " levels, so their hidden exports cannot all be recorded"
    )
  }
  for k in mapKeys(hidden) {
    match mapGet(priv, k) {
      case Some(it) -> addVisibleItem(bc, decls, it, IfHidden, fileLevel)
      case None -> ()
    }
  }
  // A private protected type is named by public signatures (the one kind a `pub` signature may name
  // without being `pub`): it is a hidden declaration, so its name resolves for a consumer.
  for it in file.items {
    match it.kind {
      case IProtected(_) -> if not isSome(it.visibility) { addVisibleItem(bc, decls, it, IfHidden, fileLevel) }
      case _ -> ()
    }
  }
  made
}

// The `Proven` status of each function of the package a `--prove` build decided (`resolveProven`), by DefPath key.
func provenOf(
  proofs: in Option[ProofInput], decls: in List[IfDecl], contracts: in Map[String, IfContracts]
): Map[String, IfProof] {
  val none: Map[String, IfProof] = newMap()
  val pi = match proofs { case Some(x) -> x; case None -> return none }
  val own: Map[String, OwnFnInfo] = newMap()
  for d in decls {
    match d.detail {
      case IfDFunc(_, _, _, _, isAxiom, _, _) -> {
        val k = defPathKey(d.path)
        val assumes = match mapGet(contracts, k) { case Some(c) -> c.post.count > 0 or not c.postComplete; case None -> true }
        own.add(k, OwnFnInfo(assumesPost = assumes, isAxiom = isAxiom))
      }
      case _ -> ()
    }
  }
  val cands: List[ProvenCandidate] = newList()
  for df in pi.proofs.discharged {
    if own.containsKey(df.key) {
      val calls: List[String] = match mapGet(pi.calls, df.key) { case Some(c) -> c; case None -> newList() }
      cands.add(ProvenCandidate(key = df.key, goalHash = df.goalHash, calls = calls))
    }
  }
  resolveProven(cands, own, pi.imported)
}

// ── Entry point ──────────────────────────────────────────────────────────────
/// The interface of the checked package `res`: its declarations, re-exports
/// and header.  `builtAgainst` and `targets` are what the build knows (the
/// interfaces of its dependencies, the backends it produces).  Errors name each
/// declaration whose types could not be recorded.
pub func buildIface(
  res: in CheckResult, builtAgainst: in List[IfBuiltAgainst], targets: in List[String]
): Result[Iface, List[String]] {
  buildIfaceWithProofs(res, builtAgainst, targets, None)
}

/// `buildIface` for a `lyric build --prove` build (docs/70 §10.3, D1187): with `proofs`, each function whose own
/// goals discharged and whose assumed callees are Proven or axioms records `IfPProven`, and the header records
/// the verifier version.
pub func buildIfaceWithProofs(
  res: in CheckResult,
  builtAgainst: in List[IfBuiltAgainst],
  targets: in List[String],
  proofs: in Option[ProofInput],
  // The defaults of the packages checked before this one, for a default that constructs another package's record
  // and leaves an argument out.
  deps: in DepDefaults = newDepDefaults(),
): Result[Iface, List[String]] {
  val file = res.file
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  val bc = newBuildCtx(res.symbols, pkg)
  val levelDiags: List[Diagnostic] = newList()
  val fileLevel = levelOfFile(file, levelDiags)
  val decls: List[IfDecl] = newList()
  for it in file.items {
    noteOwner(bc, it)
    notePubType(bc, it)
  }
  bc.defaults = buildPackageDefaults(newTyConvCtxWith(res.symbols, deps), res.symbols, file)
  for it in file.items {
    addItem(bc, decls, it, fileLevel)
  }
  if bc.errs.count > 0 {
    return Err(error = bc.errs)
  }
  val contracts = buildPackageContracts(newTyConvCtxWith(res.symbols, deps), res.symbols, file)
  val typeInvariants = buildPackageInvariants(newTyConvCtxWith(res.symbols, deps), res.symbols, file)
  val allBodies = buildPackageBodies(newTyConvCtxWith(res.symbols, deps), res.symbols, file).bodies
  declareDottedBodies(allBodies, contracts)
  val memberBodies = buildMemberBodies(newTyConvCtxWith(res.symbols, deps), res.symbols, file)
  // The two sets are disjoint (a function's key and a member's differ), so an existing key never hides a member body.
  for mk in mapKeys(memberBodies) {
    match mapGet(memberBodies, mk) {
      case Some(mb) -> if not allBodies.containsKey(mk) { allBodies.add(mk, mb) }
      case None -> ()
    }
  }
  val bodies = recordableBodies(res.symbols.interner, allBodies)
  val hidden = addHiddenExports(bc, res, file, decls, bodies, fileLevel)
  if bc.errs.count > 0 {
    return Err(error = bc.errs)
  }
  for hk in mapKeys(hidden) {
    match mapGet(hidden, hk) {
      case Some(hb) -> bodies.add(hk, hb)
      case None -> ()
    }
  }
  val withExtras: List[IfDecl] = newList()
  val proven = provenOf(proofs, decls, contracts)
  val attrs = attrsByKey(pkg, file)
  var position = 0
  for d in decls {
    val full = withAttrs(withFuncExtras(d, contracts, ifVerifOf(fileLevel)), attrs, position)
    val withProof = match mapGet(proven, defPathKey(d.path)) { case Some(p) -> full.copy(proof = p); case None -> full }
    withExtras.add(
      withProof.copy(body = mapGet(bodies, defPathKey(d.path)), invariants = mapGet(typeInvariants, defPathKey(d.path)))
    )
    position = position + 1
  }
  val anns: List[String] = newList()
  if annotationNamed(file.fileAnnotations, "pure") {
    anns.add("pure")
  }
  if annotationNamed(file.fileAnnotations, "io") {
    anns.add("io")
  }
  Ok(
    value = Iface(
      header = IfHeader(
        formatVersion = ifaceFormatVersion,
        pkg = pkg,
        builtAgainst = builtAgainst,
        verification = ifVerifOf(fileLevel),
        consumerAnnotations = anns,
        targets = targets,
        verifier = match proofs { case Some(_) -> verifierVersion(); case None -> "" },
        compilerBuild = VERSION(),
        compilerBuildId = BUILD_ID()
      ),
      decls = withoutAmbiguousDefaults(withExtras),
      reexports = reexportsOf(file.imports)
    )
  )
}

// The keys `decls` declares a callable under more than once: a record method and a dot-named function of one signature.
func sharedCallableKeys(decls: in List[IfDecl]): Map[String, Bool] {
  val seen: Map[String, Bool] = newMap()
  val shared: Map[String, Bool] = newMap()
  for d in decls {
    match d.detail {
      case IfDFunc(_, _, _, _, _, _, _) -> {
        val key = defPathKey(d.path)
        if seen.containsKey(key) {
          if not shared.containsKey(key) {
            shared.add(key, true)
          }
        } else {
          seen.add(key, true)
        }
      }
      case _ -> ()
    }
  }
  shared
}

// A consumer reads a default by its callable's key, so two callables of one key cannot each have their own: neither is
// recorded, and a consumer takes the package's defaults from its contract metadata.
func withoutAmbiguousDefaults(decls: in List[IfDecl]): List[IfDecl] {
  val shared = sharedCallableKeys(decls)
  if shared.count == 0 {
    return decls
  }
  val res: List[IfDecl] = newList()
  for d in decls {
    match d.detail {
      case IfDFunc(tps, ps, ret, isAsync, isAxiom, isPure, isGenerator) if shared.containsKey(defPathKey(d.path)) -> {
        val bare: List[IfParam] = newList()
        for p in ps {
          bare.add(p.copy(dflt = None, dfltEntries = newList()))
        }
        res.add(
          d.copy(
            detail = IfDFunc(
              typeParams = tps,
              params = bare,
              ret = ret,
              isAsync = isAsync,
              isAxiom = isAxiom,
              isPure = isPure,
              isGenerator = isGenerator
            )
          )
        )
      }
      case _ -> res.add(d)
    }
  }
  res
}

// ── Outcome, validation and diagnostics ──────────────────────────────────────
/// A built interface: its canonical bytes and their hash.
pub record BuiltIface {
  bytes: slice[Byte]
  hash: String
}

/// What building a package's interface came to.  `IOUnrecordable` is a
/// declaration the interface cannot record (T0223); `IORoundTrip` is a producer
/// bug, the written interface not reading back as the one built (I0005,
/// docs/70 §9.3).
pub union IfaceOutcome {
  case IOBuilt(built: BuiltIface)
  case IOUnrecordable(reasons: List[String])
  case IORoundTrip(message: String)
}

/// Builds the interface of `res`, writes it, reads it back with a fresh
/// interner and compares: the "consumer sees exactly what the library's checker
/// saw" property of docs/70 §9.3.
pub func buildIfaceOutcome(
  res: in CheckResult, builtAgainst: in List[IfBuiltAgainst], targets: in List[String]
): IfaceOutcome {
  buildIfaceOutcomeWithProofs(res, builtAgainst, targets, None)
}

/// `buildIfaceOutcome` for a `--prove` build (`buildIfaceWithProofs`).
pub func buildIfaceOutcomeWithProofs(
  res: in CheckResult,
  builtAgainst: in List[IfBuiltAgainst],
  targets: in List[String],
  proofs: in Option[ProofInput],
  // The defaults of the packages checked before this one, for a default that constructs another package's record
  // and leaves an argument out.
  deps: in DepDefaults = newDepDefaults(),
): IfaceOutcome {
  match buildIfaceWithProofs(res, builtAgainst, targets, proofs, deps) {
    case Err(reasons) -> IOUnrecordable(reasons = reasons)
    case Ok(iface) -> {
      val it = res.symbols.interner
      match encodeIface(iface, it) {
        case Err(msg) -> {
          val reasons: List[String] = newList()
          reasons.add(msg)
          IOUnrecordable(reasons = reasons)
        }
        case Ok(bytes) -> {
          val other = newDefPathInterner()
          match decodeIface(bytes, other) {
            case Err(msg) -> IORoundTrip(message = "the interface does not read back: " + msg)
            case Ok(back) -> if dumpIface(back, other) != dumpIface(iface, it) {
              IORoundTrip(message = "the interface read back differs from the one built")
            } else {
              IOBuilt(built = BuiltIface(bytes = bytes, hash = ifaceHash(bytes)))
            }
          }
        }
      }
    }
  }
}

/// Whether the file declares `main`: the package is an executable, which no
/// other package depends on, so it embeds no interface.
pub func isExecutable(file: in SourceFile): Bool {
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if decl.name == "main" { return true }
      case _ -> ()
    }
  }
  false
}

/// The `pub` parameter and field defaults of `i` that it records without their expression (`I0015`): a consumer
/// cannot take such a default.
func uncarriedPubDefaults(i: in Iface): List[String] {
  val res: List[String] = newList()
  val shared = sharedCallableKeys(i.decls)
  for d in i.decls {
    // A protected type's field defaults are applied by its own constructor, never placed by a consumer.
    if ifVisCode(d.vis) == ifVisCode(IfPublic) and ifKindCode(d.kind) != ifKindCode(IfKProtected) {
      match d.detail {
        case IfDFunc(_, params, _, _, _, _, _) -> {
          for p in params {
            if p.hasDefault and not isSome(p.dflt) and not shared.containsKey(defPathKey(d.path)) {
              res.add("parameter '" + p.name + "' of " + defPathKey(d.path))
            }
          }
        }
        case IfDRecord(_, fields) -> {
          for f in fields {
            if f.hasDefault and not isSome(f.dflt) {
              res.add("field '" + f.name + "' of " + defPathKey(d.path))
            }
          }
        }
        case _ -> ()
      }
    }
  }
  res
}

/// The diagnostics of an outcome: I0015 for each `pub` default the interface cannot carry, T0223 for each declaration a library's
/// interface cannot record, I0005 for a round trip that fails.
pub func outcomeDiagnostics(o: in IfaceOutcome, file: in SourceFile): List[Diagnostic] {
  val res: List[Diagnostic] = newList()
  match o {
    case IOBuilt(b) -> match decodeIface(b.bytes, newDefPathInterner()) {
      case Ok(iface) -> {
        for what in uncarriedPubDefaults(iface) {
          res.add(
            errorDiagnostic(
              "I0015",
              "the package interface cannot carry the default of " + what +
                ": it uses a loop, `return`, `var` or another statement, mentions the type's generic parameters, or does not build; " +
                "use an expression the interface can record, or remove the default",
              file.span
            )
          )
        }
      }
      // An interface that does not read back is I0005 already (`buildIfaceOutcomeWithProofs`).
      case Err(_) -> ()
    }
    case IOUnrecordable(reasons) -> {
      for r in reasons {
        res.add(errorDiagnostic("T0223", "the package interface cannot record " + r, file.span))
      }
    }
    case IORoundTrip(msg) -> res.add(errorDiagnostic("I0005", "internal: " + msg, file.span))
  }
  res
}

/// The canonical bytes of the interface the outcomes built, if one was.  A
/// pipeline call checks one package, so there is at most one built outcome and
/// the first is the only one.
pub func builtBytesOf(outcomes: in List[IfaceOutcome]): Option[slice[Byte]] {
  for o in outcomes {
    match o {
      case IOBuilt(b) -> return Some(value = b.bytes)
      case _ -> ()
    }
  }
  None
}

/// `bytes`, an interface a package built, with the `layoutSensitive` attribute set on each declaration whose DefPath key (`Pkg::Box`) is in
/// `typeKeys` (docs/70 §9.5, D1544, D1525): the generic types `Tir.Mono` found layout-sensitive, which a consumer's fixpoint over restored types
/// reads from the declaration.  The result is canonical bytes of the same format; bytes of a format before 13 come back as an error.
pub func withLayoutSensitiveBytes(bytes: in slice[Byte], typeKeys: in List[String]): Result[slice[Byte], String] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if i.header.formatVersion < 13 {
        return Err(
          error = "the interface is format " + toString(i.header.formatVersion) +
            ", which records no layout-sensitive bit"
        )
      }
      val wanted: Map[String, Bool] = newMap()
      for k in typeKeys {
        wanted.add(k, true)
      }
      val decls: List[IfDecl] = newList()
      for d in i.decls {
        if wanted.containsKey(defPathKey(d.path)) and d.path.segments.count == 1 {
          decls.add(d.copy(attrs = d.attrs.copy(layoutSensitive = true)))
        } else {
          decls.add(d)
        }
      }
      encodeIface(i.copy(decls = decls), it)
    }
    case Err(msg) -> Err(error = msg)
  }
}

/// `bytes`, an interface a package built, with the linkage `tables` of the targets it was emitted for recorded in it
/// (docs/70 §9.5, D1544): a backend knows the names it gave only once it has emitted, after the interface was built, so
/// it appends them here before embedding the bytes.  A table replaces the interface's own table of its target.  The
/// result is canonical bytes of the same format; it fails when `bytes` do not decode or the format predates linkage.
pub func withLinkageBytes(bytes: in slice[Byte], tables: in List[IfLinkTable]): Result[slice[Byte], String] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if i.header.formatVersion < 13 {
        return Err(error = "the interface is format " + toString(i.header.formatVersion) + ", which records no linkage")
      }
      var cur = i
      for t in tables {
        cur = withLinkTable(cur, t)
      }
      encodeIface(cur, it)
    }
    case Err(msg) -> Err(error = msg)
  }
}
