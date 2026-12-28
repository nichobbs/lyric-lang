//! build_types.l - the declarations of a file a backend builds its headers from (docs/70 §6.2, §8, #8894): its
//! types, `extern func`s and `config` blocks as `TTypeDecl`, `TExternFuncDecl` and `TConfigDecl`.
//!
//! The written types are resolved by the checker (`resolveType`) in the file each item is declared in, with the
//! declaration's own type parameters in scope, and converted by `tyOfType`.  A declaration with a type that does
//! not convert is left out and counted as uncovered, never listed with a part missing.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.Resolve
import Lyric.TypeChecker
import Lyric.Tir
import Lyric.Tir as TirT

/// The declarations of one file, each list in declaration order.
pub record DeclTables {
  types: List[TTypeDecl]
  externFuncs: List[TExternFuncDecl]
  configs: List[TConfigDecl]
}

/// The type parameters in scope while a declaration is converted, and what did not convert in it.
record DeclScope {
  ctx: TyConvCtx
  gc: GenericContext
  errs: List[String]
}

/// `Self` is the `Self` parameter of `selfTy`, as in an interface, so a signature keeps where it was written.
func newDeclScope(tbl: in SymbolTable, selfTy: in Option[SymbolId], errs: in List[String]): DeclScope {
  DeclScope(ctx = newTyConvCtx(tbl).copy(selfIface = selfTy), gc = newGenericContext(), errs = errs)
}

func bindDeclParams(ds: in DeclScope, key: in String, sym: in SymbolId, names: in List[String]): Unit {
  tyConvBind(ds.ctx, key, sym, names)
  gctxPushOwned(ds.gc, names, key)
}

/// `te` as a `Ty`.  A type that does not convert is noted in `ds.errs`, which drops the whole declaration, so the
/// `Never` returned for it is never seen.
func declTy(ds: in DeclScope, te: in TypeExpr): Ty {
  val diag: List[Diagnostic] = newList()
  match tyOfType(ds.ctx, resolveType(ds.ctx.tbl, ds.gc, diag, te)) {
    case Ok(t) -> t
    case Err(msg) -> {
      ds.errs.add(msg)
      TirT.TNever
    }
  }
}

func declRetTy(ds: in DeclScope, ret: in Option[TypeExpr]): Ty {
  match ret {
    case Some(te) -> declTy(ds, te)
    case None -> tyUnit()
  }
}

/// The type a `where` constraint names, as the package interface records it (`Lyric.IfaceConv.boundTy`): the interface it
/// resolves to, a derive marker, or the path `marker::<name>` for any other name.
func declBoundTy(ds: in DeclScope, cr: in ConstraintRef): Ty {
  val args: List[Ty] = newList()
  for a in cr.args {
    match a {
      case TAType(te) -> args.add(declTy(ds, te))
      case TAValue(_) -> ds.errs.add("a value argument in a constraint")
    }
  }
  val tbl = ds.ctx.tbl
  val written = modulePathJoin(cr.head.segments)
  val declared: Option[SymbolId] = match constraintInterfaceSym(tbl, written) {
    case Some(s) -> symbolTypeIdOpt(s)
    case None -> None
  }
  match declared {
    case Some(id) -> TNamed(sym = id, args = args)
    case None -> if isMarkerName(written) and args.count == 0 {
      TNamed(sym = markerSymbolOf(tbl.interner, written), args = args)
    } else {
      TNamed(sym = internDefPath(tbl.interner, topDefPath("marker", written)), args = args)
    }
  }
}

func declBounds(ds: in DeclScope, wc: in Option[WhereClause], name: in String): List[Ty] {
  val res: List[Ty] = newList()
  match wc {
    case Some(clause) -> {
      for b in clause.bounds {
        if b.name == name {
          for cr in b.constraints {
            res.add(declBoundTy(ds, cr))
          }
        }
      }
    }
    case None -> ()
  }
  res
}

func declTypeParams(ds: in DeclScope, gps: in Option[GenericParams], wc: in Option[WhereClause]): List[TTypeParam] {
  val res: List[TTypeParam] = newList()
  match gps {
    case Some(g) -> {
      for gp in g.params {
        match gp {
          case GPType(name, _) -> res.add(TTypeParam(name = name, bounds = declBounds(ds, wc, name), valueTy = None))
          case GPValue(name, constraint, _) -> {
            val vt = declTy(ds, constraint)
            res.add(TTypeParam(name = name, bounds = declBounds(ds, wc, name), valueTy = Some(value = vt)))
          }
        }
      }
    }
    case None -> ()
  }
  res
}

/// The parameters of a signature, without the receiver a member spells as a leading `self`.
func declParams(ds: in DeclScope, params: in List[Param], isMember: in Bool): List[TMemberParam] {
  val res: List[TMemberParam] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    if not (isMember and i == 0 and p.name == "self") {
      res.add(TMemberParam(name = p.name, mode = modeOfParam(p.mode), ty = declTy(ds, p.ty)))
    }
    i = i + 1
  }
  res
}

/// The type a member is converted for: its path, name, symbol and parameter names.
record DeclOwner {
  tbl: SymbolTable
  path: DefPath
  name: String
  sym: SymbolId
  typeParams: List[String]
  errs: List[String]
}

func declMember(
  ow: in DeclOwner,
  name: in String,
  gps: in Option[GenericParams],
  wc: in Option[WhereClause],
  params: in List[Param],
  ret: in Option[TypeExpr],
  isAsync: in Bool,
  hasBody: in Bool,
  isEntry: in Bool,
): TMemberDecl {
  val sym = internDefPath(ow.tbl.interner, methodDefPath(ow.path, name, params))
  val ds = newDeclScope(ow.tbl, Some(value = ow.sym), ow.errs)
  bindDeclParams(ds, ow.name, ow.sym, ow.typeParams)
  bindDeclParams(ds, ow.name + "." + name, sym, extractGenericNames(gps))
  TMemberDecl(
    sym = sym,
    name = name,
    typeParams = declTypeParams(ds, gps, wc),
    params = declParams(ds, params, true),
    ret = declRetTy(ds, ret),
    isAsync = isAsync,
    hasBody = hasBody,
    isEntry = isEntry
  )
}

func declFuncMember(ow: in DeclOwner, fn: in FunctionDecl, isEntry: in Bool): TMemberDecl {
  declMember(ow, fn.name, fn.generics, fn.whereClause, fn.params, fn.ret, fn.isAsync, isSome(fn.body), isEntry)
}

func declField(ds: in DeclScope, fd: in FieldDecl): TFieldDecl {
  TFieldDecl(name = fd.name, ty = declTy(ds, fd.ty), mutable = fd.isMutable, hasDefault = isSome(fd.dflt))
}

func declProtectedField(ds: in DeclScope, pf: in ProtectedField): TFieldDecl {
  match pf {
    case PFVar(name, ty, init, _, _, _) -> TFieldDecl(
      name = name,
      ty = declTy(ds, ty),
      mutable = true,
      hasDefault = isSome(init)
    )
    case PFLet(name, ty, init, _, _, _) -> TFieldDecl(
      name = name,
      ty = declTy(ds, ty),
      mutable = false,
      hasDefault = isSome(init)
    )
    case PFImmutable(fd) -> declField(ds, fd)
  }
}

func declCaseFields(ds: in DeclScope, fields: in List[UnionField]): List[TFieldDecl] {
  val res: List[TFieldDecl] = newList()
  var i = 0
  for f in fields {
    match f {
      case UFNamed(name, ty, _) -> res.add(
        TFieldDecl(name = name, ty = declTy(ds, ty), mutable = false, hasDefault = false)
      )
      case UFPos(ty, _) -> res.add(
        TFieldDecl(
          name = "_" + toString(i),
          ty = declTy(ds, ty),
          mutable = false,
          hasDefault = false
        )
      )
    }
    i = i + 1
  }
  res
}

/// The underlying type of a distinct type, with the bounds of its range clause.
func declUnderlying(ds: in DeclScope, decl: in DistinctTypeDecl): Ty {
  val base = declTy(ds, decl.underlying)
  val rb = match decl.rangeClause { case Some(r) -> r; case None -> return base }
  val lo = rangeLowerExpr(rb)
  val hi = rangeUpperExpr(rb)
  val hiInclusive = match rb { case RBClosed(_, _) -> true; case RBLowerOpen(_) -> true; case _ -> false }
  val isSingle = match base { case TPrim(TPFloat) -> true; case _ -> false }
  val isDouble = match base { case TPrim(TPDouble) -> true; case _ -> false }
  if isSingle or isDouble {
    TirT.TRefined(
      underlying = base,
      lo = None,
      hi = None,
      hiInclusive = hiInclusive,
      loF = okOrNote(ds, floatBound(lo, isSingle)),
      hiF = okOrNote(ds, floatBound(hi, isSingle))
    )
  } else {
    TirT.TRefined(
      underlying = base,
      lo = okOrNoteLong(ds, foldedIntBound(ds.ctx.tbl, None, lo)),
      hi = okOrNoteLong(ds, foldedIntBound(ds.ctx.tbl, None, hi)),
      hiInclusive = hiInclusive,
      loF = None,
      hiF = None
    )
  }
}

func okOrNote(ds: in DeclScope, r: in Result[Option[Double], String]): Option[Double] {
  match r {
    case Ok(v) -> v
    case Err(msg) -> {
      ds.errs.add(msg)
      None
    }
  }
}

func okOrNoteLong(ds: in DeclScope, r: in Result[Option[Long], String]): Option[Long] {
  match r {
    case Ok(v) -> v
    case Err(msg) -> {
      ds.errs.add(msg)
      None
    }
  }
}

/// The markers `@derive(...)` lists on the type `sym`, as the checker recorded them, without the mark it files
/// `@sendable` under.
func declDerives(tbl: in SymbolTable, sym: in SymbolId): List[String] {
  val res: List[String] = newList()
  match symTableTypeSymbolOf(tbl, sym) {
    case Some(s) -> {
      for d in s.derives {
        if d != sendableMark() {
          res.add(d)
        }
      }
    }
    case None -> ()
  }
  res
}

/// The type `it` declares, or `None` when it declares none.  `errs` collects the types that did not convert.
func buildTypeDecl(tbl: in SymbolTable, pkg: in String, it: in Item, errs: in List[String]): Option[TTypeDecl] {
  val isExported = isSome(it.visibility)
  match it.kind {
    case IRecord(decl) -> Some(value = declRecord(tbl, pkg, decl, false, isExported, errs))
    case IExposedRec(decl) -> Some(value = declRecord(tbl, pkg, decl, true, isExported, errs))
    case IUnion(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val sym = internDefPath(tbl.interner, path)
      val ds = newDeclScope(tbl, None, errs)
      bindDeclParams(ds, decl.name, sym, extractGenericNames(decl.generics))
      val cases: List[TCaseDecl] = newList()
      for c in decl.cases {
        cases.add(
          TCaseDecl(
            sym = internDefPath(tbl.interner, memberDefPath(path, c.name)),
            name = c.name,
            fields = declCaseFields(ds, c.fields)
          )
        )
      }
      Some(
        value = TTypeDecl(
          sym = sym,
          name = decl.name,
          kind = TdUnion,
          typeParams = declTypeParams(ds, decl.generics, decl.whereClause),
          fields = newList(),
          cases = cases,
          members = newList(),
          derives = declDerives(tbl, sym),
          isExported = isExported
        )
      )
    }
    case IEnum(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val cases: List[TCaseDecl] = newList()
      for c in decl.cases {
        cases.add(
          TCaseDecl(sym = internDefPath(tbl.interner, memberDefPath(path, c.name)), name = c.name, fields = newList())
        )
      }
      Some(
        value = TTypeDecl(
          sym = internDefPath(tbl.interner, path),
          name = decl.name,
          kind = TdEnum,
          typeParams = newList(),
          fields = newList(),
          cases = cases,
          members = newList(),
          derives = newList(),
          isExported = isExported
        )
      )
    }
    case IOpaque(decl) -> {
      val sym = internDefPath(tbl.interner, typeDefPath(pkg, decl.name))
      val ds = newDeclScope(tbl, None, errs)
      bindDeclParams(ds, decl.name, sym, extractGenericNames(decl.generics))
      val fields: List[TFieldDecl] = newList()
      for m in decl.members {
        match m {
          case OMField(fd) -> fields.add(declField(ds, fd))
          case OMInvariant(_) -> ()
        }
      }
      val dtor: Option[String] = match findAnnotation(decl.annotations, "nativeDtor") {
        case Some(a) -> match annotationStringArg(a) {
          case Some(s) -> Some(value = s)
          case None -> Some(value = "")
        }
        case None -> None
      }
      Some(
        value = TTypeDecl(
          sym = sym,
          name = decl.name,
          kind = TdOpaque(
            hasBody = decl.hasBody,
            isProjectable = isSome(findAnnotation(decl.annotations, "projectable")) or
              isSome(findAnnotation(it.annotations, "projectable")),
            nativeDtor = dtor
          ),
          typeParams = declTypeParams(ds, decl.generics, decl.whereClause),
          fields = fields,
          cases = newList(),
          members = newList(),
          derives = newList(),
          isExported = isExported
        )
      )
    }
    case IProtected(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val sym = internDefPath(tbl.interner, path)
      val names = extractGenericNames(decl.generics)
      val ds = newDeclScope(tbl, Some(value = sym), errs)
      bindDeclParams(ds, decl.name, sym, names)
      val ow = DeclOwner(tbl = tbl, path = path, name = decl.name, sym = sym, typeParams = names, errs = errs)
      val fields: List[TFieldDecl] = newList()
      val members: List[TMemberDecl] = newList()
      for m in decl.members {
        match m {
          case PMField(pf) -> fields.add(declProtectedField(ds, pf))
          case PMEntry(ed) -> members.add(declFuncMember(ow, entryAsFunction(ed), true))
          case PMFunc(fn) -> members.add(declFuncMember(ow, fn, false))
          case PMInvariant(_) -> ()
        }
      }
      Some(
        value = TTypeDecl(
          sym = sym,
          name = decl.name,
          kind = TdProtected,
          typeParams = declTypeParams(ds, decl.generics, decl.whereClause),
          fields = fields,
          cases = newList(),
          members = members,
          derives = newList(),
          isExported = isExported
        )
      )
    }
    case IInterface(decl) -> {
      val path = typeDefPath(pkg, decl.name)
      val sym = internDefPath(tbl.interner, path)
      val names = extractGenericNames(decl.generics)
      val ds = newDeclScope(tbl, Some(value = sym), errs)
      bindDeclParams(ds, decl.name, sym, names)
      val ow = DeclOwner(tbl = tbl, path = path, name = decl.name, sym = sym, typeParams = names, errs = errs)
      val members: List[TMemberDecl] = newList()
      for m in decl.members {
        match m {
          case IMSig(sg) -> members.add(
            declMember(
              ow,
              sg.name,
              sg.generics,
              sg.whereClause,
              sg.params,
              sg.ret,
              sg.isAsync,
              false,
              false
            )
          )
          case IMFunc(fn) -> members.add(declFuncMember(ow, fn, false))
          case IMAssoc(_) -> ()
        }
      }
      Some(
        value = TTypeDecl(
          sym = sym,
          name = decl.name,
          kind = TdInterface,
          typeParams = declTypeParams(ds, decl.generics, decl.whereClause),
          fields = newList(),
          cases = newList(),
          members = members,
          derives = newList(),
          isExported = isExported
        )
      )
    }
    case IDistinctType(decl) -> {
      val sym = internDefPath(tbl.interner, typeDefPath(pkg, decl.name))
      val ds = newDeclScope(tbl, None, errs)
      bindDeclParams(ds, decl.name, sym, extractGenericNames(decl.generics))
      Some(
        value = TTypeDecl(
          sym = sym,
          name = decl.name,
          kind = TdDistinct(underlying = declUnderlying(ds, decl)),
          typeParams = declTypeParams(ds, decl.generics, None),
          fields = newList(),
          cases = newList(),
          members = newList(),
          derives = decl.derives,
          isExported = isExported
        )
      )
    }
    case IExternType(decl) -> {
      val path = if decl.clrName.length > 0 { externTypeDefPath(decl.clrName) } else { typeDefPath(pkg, decl.name) }
      val sym = internDefPath(tbl.interner, path)
      val ds = newDeclScope(tbl, None, errs)
      bindDeclParams(ds, decl.name, sym, extractGenericNames(decl.generics))
      Some(
        value = TTypeDecl(
          sym = sym,
          name = decl.name,
          kind = TdExtern(host = decl.clrName),
          typeParams = declTypeParams(ds, decl.generics, None),
          fields = newList(),
          cases = newList(),
          members = newList(),
          derives = newList(),
          isExported = isExported
        )
      )
    }
    case _ -> None
  }
}

func declRecord(
  tbl: in SymbolTable,
  pkg: in String,
  decl: in RecordDecl,
  isExposed: in Bool,
  isExported: in Bool,
  errs: in List[String],
): TTypeDecl {
  val path = typeDefPath(pkg, decl.name)
  val sym = internDefPath(tbl.interner, path)
  val names = extractGenericNames(decl.generics)
  val ds = newDeclScope(tbl, Some(value = sym), errs)
  bindDeclParams(ds, decl.name, sym, names)
  val ow = DeclOwner(tbl = tbl, path = path, name = decl.name, sym = sym, typeParams = names, errs = errs)
  val fields: List[TFieldDecl] = newList()
  val members: List[TMemberDecl] = newList()
  var isRef = decl.isRef
  for m in decl.members {
    match m {
      case RMField(fd) -> {
        fields.add(declField(ds, fd))
        if fd.isMutable {
          isRef = true
        }
      }
      case RMFunc(fn) -> members.add(declFuncMember(ow, fn, false))
      case RMInvariant(_) -> ()
    }
  }
  TTypeDecl(
    sym = sym,
    name = decl.name,
    kind = TdRecord(isExposed = isExposed, isRef = isRef, isForeign = decl.isForeign),
    typeParams = declTypeParams(ds, decl.generics, decl.whereClause),
    fields = fields,
    cases = newList(),
    members = members,
    derives = declDerives(tbl, sym),
    isExported = isExported
  )
}

func buildExternFuncDecl(
  tbl: in SymbolTable,
  pkg: in String,
  it: in Item,
  decl: in ExternFuncDecl,
  errs: in List[String],
): TExternFuncDecl {
  val ds = newDeclScope(tbl, None, errs)
  val libraries: List[String] = newList()
  for a in it.annotations {
    if a.name.segments.count == 1 and a.name.segments[0] == "library" {
      match annotationStringArg(a) {
        case Some(lib) -> libraries.add(lib)
        case None -> ()
      }
    }
  }
  val wasm: Option[TWasmImport] = match findAnnotation(it.annotations, "wasmImport") {
    case Some(a) -> Some(
      value = TWasmImport(
        module = annotationLeadingString(a),
        flags = annotationTrailingFlags(a)
      )
    )
    case None -> None
  }
  TExternFuncDecl(
    sym = internDefPath(tbl.interner, funcDefPath(pkg, decl.name, decl.params)),
    name = decl.name,
    symbol = decl.symbol,
    params = declParams(ds, decl.params, false),
    ret = declRetTy(ds, decl.ret),
    libraries = libraries,
    wasmImport = wasm
  )
}

/// The literal default of a config field of type `ty`, rounded to the field's type: an integer literal defaults a
/// `Double` or `Float` field too.
func configDefault(ty: in Ty, dflt: in Option[Expr]): Option[TLit] {
  val x = match dflt { case Some(e) -> e; case None -> return None }
  match ty {
    case TirT.TRefined(under, _, _, _, _, _) -> configDefault(under, dflt)
    case TPrim(TPDouble) -> {
      val b = foldLiteralBound(x)
      if b.ok {
        Some(value = TLFloat(value = b.d))
      } else {
        None
      }
    }
    case TPrim(TPFloat) -> {
      val b = foldLiteralBound(x)
      if b.ok {
        Some(value = TLFloat(value = b.f32))
      } else {
        None
      }
    }
    case _ -> literalDefaultOf(ty, dflt)
  }
}

func buildConfigDecl(tbl: in SymbolTable, pkg: in String, decl: in ConfigDecl, errs: in List[String]): TConfigDecl {
  val ds = newDeclScope(tbl, None, errs)
  val fields: List[TConfigField] = newList()
  for f in decl.fields {
    val ty = declTy(ds, f.ty)
    val dflt = configDefault(ty, f.default)
    if isSome(f.default) and not isSome(dflt) {
      errs.add("a config default that is not a literal of the field's type")
    }
    fields.add(
      TConfigField(
        sym = internDefPath(tbl.interner, memberDefPath(topDefPath(pkg, decl.name), f.name)),
        name = f.name,
        ty = ty,
        dflt = dflt
      )
    )
  }
  TConfigDecl(name = decl.name, fields = fields)
}

/// The declarations of `file` a backend builds headers from.
func buildDeclTables(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  sums: in Map[String, Int],
  sites: in Map[String, String],
  pkg: in String,
  file: in SourceFile,
): DeclTables {
  val res = DeclTables(types = newList(), externFuncs = newList(), configs = newList())
  val tbl = ctx.tbl
  val env = newBuildEnvSharing(ctx, counter)
  // Two `extern type`s of one host type are one declaration (docs/70 §4.2): the first stands for both.
  val seen: Map[Int, Bool] = newMap()
  val savedFile = symTableCurrentFile(tbl)
  for it in file.items {
    symTableEnterSpanFile(tbl, it.span)
    val errs: List[String] = newList()
    match it.kind {
      case IExternFunc(decl) -> {
        val d = buildExternFuncDecl(tbl, pkg, it, decl, errs)
        if errs.count == 0 {
          res.externFuncs.add(d)
        }
      }
      case IConfig(decl) -> {
        val d = buildConfigDecl(tbl, pkg, decl, errs)
        if errs.count == 0 {
          res.configs.add(d)
        }
      }
      case _ -> match buildTypeDecl(tbl, pkg, it, errs) {
        case Some(d) -> if errs.count == 0 and not seen.containsKey(d.sym.id) {
          seen.add(d.sym.id, true)
          res.types.add(d)
        }
        case None -> ()
      }
    }
    if errs.count > 0 {
      noteUncoveredAt(env, "a declaration whose types do not convert: " + errs[0], it.span)
    }
  }
  symTableEnterFile(tbl, savedFile)
  absorbEnv(env, syms, sums, sites)
  res
}
