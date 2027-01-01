//! build.l - Lyric.Tir.Build: the TIR builder (docs/70 §6.3, D360).
//!
//! The builder turns a type-checked package into `Lyric.Tir`, reading what the
//! checker recorded per `NodeId` (`SymbolTable.exprTypes`) and failing with
//! I0002 on any node with no entry.  This file holds the type conversion every
//! node needs: the checker's `Type` to `Lyric.Tir.Ty`, which has no error and
//! no inference case, so a type the checker could not give is an I0002 here
//! and never a wildcard in TIR.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir
import Lyric.Tir as TirT
import Lyric.ContractElaborator
import Lyric.Iface

/// What type conversion needs beyond the type: the checker's table for
/// extern types, and the binders of the generic parameters in scope.  A
/// `TyParam`'s owner is the checker's binder key (D337); `ownerSyms` maps it to
/// the declaring symbol and `ownerParams` to the parameter names in
/// declaration order, which is the parameter's index.  `selfIface` is the
/// interface whose body is being converted, for `Self`.
pub record TyConvCtx {
  tbl: SymbolTable
  ownerSyms: Map[String, SymbolId]
  ownerParams: Map[String, List[String]]
  selfIface: Option[SymbolId]
  /// The type `Self` names inside an `impl` member being built: its target type (D476).  A
  /// one-element stack, since the context is shared by every body of the package.
  implSelf: List[Ty] = newList()
  /// A generic interface's type parameters as the `impl` member being built binds them, by parameter name (#10602).
  /// Set for the whole member; only a type parameter with no binder of its own is looked up here, so the member's own
  /// signature and body are unaffected.
  ifaceArgTys: List[IfaceArgTy] = newList()
  /// The union and enum case symbols of the table by `SymbolId`, filled on first use
  /// (`loadCases`); `casesLoaded` is a one-element flag.
  cases: Map[Int, Symbol] = newMap()
  casesLoaded: List[Bool] = newList()
  /// The defaults of the packages of the build checked before this one (D482), for a call
  /// that leaves out an argument whose default another package declares.
  dep: DepDefaults = newDepDefaults()
  /// The interfaces of `dep` read so far, by package, in this table's numbering.
  depRead: Map[String, Iface] = newMap()
  /// The package being built (a one-element stack, set by `buildPackage`), so a function is found among the table's
  /// functions of that package (D1036).
  curPkg: List[String] = newList()
}

/// One type parameter of a generic interface and the type an `impl` gives it.
pub record IfaceArgTy {
  name: String
  ty: Ty
}

/// The offset from which a span is one `Lyric.Pipeline.distinctSynthSpans` gave a synthesised node; a source file
/// is never that long.
pub func synthSpanOffsetBase(): Int {
  1000000000
}

pub func newTyConvCtx(tbl: in SymbolTable): TyConvCtx {
  TyConvCtx(tbl = tbl, ownerSyms = newMap(), ownerParams = newMap(), selfIface = None)
}

/// A context whose calls read cross-package defaults from `dep`.
pub func newTyConvCtxWith(tbl: in SymbolTable, dep: in DepDefaults): TyConvCtx {
  TyConvCtx(tbl = tbl, ownerSyms = newMap(), ownerParams = newMap(), selfIface = None, dep = dep)
}

/// Register the binder `key`: declared by `sym` with parameters `names`.
pub func tyConvBind(ctx: in TyConvCtx, key: in String, sym: in SymbolId, names: in List[String]): Unit {
  if ctx.ownerSyms.containsKey(key) {
    ctx.ownerSyms.remove(key)
    ctx.ownerParams.remove(key)
  }
  ctx.ownerSyms.add(key, sym)
  ctx.ownerParams.add(key, names)
}

/// The I0002 message for a type that cannot be converted.
func i0002Type(what: in String, t: in Type): String {
  "I0002: the checker gave no usable type for " + what + ": " + renderType(t)
}

/// The CLR primitive a host type argument names, as the Lyric type the host metadata gives it.
func clrPrimTy(name: in String): Option[Ty] {
  if name == "System.Int32" {
    return Some(value = TPrim(kind = TPInt))
  }
  if name == "System.Int64" {
    return Some(value = TPrim(kind = TPLong))
  }
  if name == "System.String" {
    return Some(value = TPrim(kind = TPString))
  }
  if name == "System.Boolean" {
    return Some(value = TPrim(kind = TPBool))
  }
  if name == "System.Double" {
    return Some(value = TPrim(kind = TPDouble))
  }
  if name == "System.Byte" {
    return Some(value = TPrim(kind = TPByte))
  }
  if name == "System.Char" {
    return Some(value = TPrim(kind = TPChar))
  }
  None
}

/// The text inside the outermost `[ ... ]` of `s`, and None when there is none or it is empty (an array
/// type, `System.Byte[]`).
func bracketBody(s: in String): Option[String] {
  var open = -1
  var i = 0
  while i < s.length {
    if s.substring(i, 1) == "[" {
      open = i
      break
    }
    i = i + 1
  }
  if open < 0 or not Str.endsWith(s, "]") {
    return None
  }
  val body = s.substring(open + 1, s.length - open - 2)
  // `System.Byte[]` and `System.Byte[,]` are array types, not names with type arguments.
  var onlyCommas = true
  var k = 0
  while k < body.length {
    val ch = body.substring(k, 1)
    if ch != "," and ch != " " {
      onlyCommas = false
    }
    k = k + 1
  }
  if onlyCommas {
    return None
  }
  Some(value = body)
}

/// `body` split at its top-level commas (a comma inside nested brackets belongs to the nested argument).
func splitTopLevel(body: in String): List[String] {
  val parts: List[String] = newList()
  var depth = 0
  var start = 0
  var i = 0
  while i < body.length {
    val c = body.substring(i, 1)
    if c == "[" {
      depth = depth + 1
    } else if c == "]" {
      depth = depth - 1
    } else if c == "," and depth == 0 {
      parts.add(Str.trim(body.substring(start, i - start)))
      start = i + 1
    }
    i = i + 1
  }
  parts.add(Str.trim(body.substring(start, body.length - start)))
  parts
}

/// One type argument written in a host name's brackets, as the host metadata would give it: a CLR primitive as
/// the Lyric scalar, any other as a host type (its own brackets read the same way).  The reflection double-bracket form
/// (`[System.String]`, or `[System.String, mscorlib, Version=...]` with an assembly qualification) names its type
/// inside the outer brackets.
func hostArgOfClrName(arg: in String): Ty {
  val name = unwrapAssemblyQualified(arg)
  match clrPrimTy(name) {
    case Some(t) -> t
    case None -> TExtern(host = hostRefOfClrName(name, newList()))
  }
}

func unwrapAssemblyQualified(arg: in String): String {
  if not (Str.startsWith(arg, "[") and Str.endsWith(arg, "]")) {
    return arg
  }
  val inner = Str.trim(arg.substring(1, arg.length - 2))
  val parts = splitTopLevel(inner)
  parts[0]
}

/// The host type an `extern type` names.  A name that carries its type arguments in brackets
/// (`System.Collections.Generic.List`1[System.Net.Security.SslApplicationProtocol]`) is the structured
/// host type the metadata gives (`List` with that argument), so a value of it and a member's result of the
/// same class are one type.  Any other name stands as written, with the arguments the checker gave.
pub func hostRefOfClrName(clr: in String, args: in List[Ty]): HostTypeRef {
  match bracketBody(clr) {
    case Some(body) -> {
      if args.count > 0 {
        return HostTypeRef(name = clr, args = args)
      }
      val conv: List[Ty] = newList()
      for part in splitTopLevel(body) {
        conv.add(hostArgOfClrName(part))
      }
      HostTypeRef(name = externHostBase(clr), args = conv)
    }
    case None -> HostTypeRef(name = clr, args = args)
  }
}

func primOf(p: in PrimType): Ty {
  match p {
    case PtBool -> TPrim(kind = TPBool)
    case PtByte -> TPrim(kind = TPByte)
    case PtInt -> TPrim(kind = TPInt)
    case PtLong -> TPrim(kind = TPLong)
    case PtUInt -> TPrim(kind = TPUInt)
    case PtULong -> TPrim(kind = TPULong)
    case PtNat -> TPrim(kind = TPNat)
    case PtFloat -> TPrim(kind = TPFloat)
    case PtDouble -> TPrim(kind = TPDouble)
    case PtChar -> TPrim(kind = TPChar)
    case PtString -> TPrim(kind = TPString)
    case PtUnit -> TPrim(kind = TPUnit)
    case PtNever -> TirT.TNever
  }
}

func convList(ctx: in TyConvCtx, ts: in List[Type]): Result[List[Ty], String] {
  val res: List[Ty] = newList()
  for t in ts {
    match tyOfType(ctx, t) {
      case Ok(v) -> res.add(v)
      case Err(e) -> return Err(error = e)
    }
  }
  Ok(value = res)
}

func paramIndex(ctx: in TyConvCtx, name: in String, owner: in String): Option[Int] {
  match mapGet(ctx.ownerParams, owner) {
    case Some(names) -> {
      var i = 0
      while i < names.count {
        if names[i] == name {
          return Some(value = i)
        }
        i = i + 1
      }
      None
    }
    case None -> None
  }
}

/// The integer bound the checker left absent (`None`) for a bound written as a named constant or a constant expression
/// (`Int range 0 ..= maxSteps`): its folded value, so the range check the builder writes is not weaker than the source.  A bound that is
/// absent in the source stays absent; one that does not fold is an I0002 message, so the function keeps the AST path, which asserts the
/// expression, instead of lowering with the check dropped.
func foldedIntBound(
  tbl: in SymbolTable, folded: in Option[Long], written: in Option[Expr]
): Result[Option[Long], String] {
  match folded {
    case Some(_) -> Ok(value = folded)
    case None -> match written {
      case None -> Ok(value = None)
      case Some(e) -> match tryFoldInt(tbl, e) {
        case FoldOk(v) -> Ok(value = Some(value = v))
        case FoldErr(_) -> match foldNamedBound(tbl, e) {
          case Some(v) -> Ok(value = Some(value = v))
          case None -> Err(
            error = "a range bound that is not a literal and does not fold"
          )
        }
      }
    }
  }
}

/// A bound that is the name of one constant or `val` of the table: its initializer, folded in the package that declares it.  The
/// checker's own lookup reads names through the file it is checking, which is gone once the package is checked.
func foldNamedBound(tbl: in SymbolTable, e: in Expr): Option[Long] {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count != 1 {
        return None
      }
      val found: List[Symbol] = newList()
      for sym in symTableTryFindAllNamed(tbl, path.segments[0]) {
        match sym.kind {
          case DKConst(_) -> found.add(sym)
          case DKVal(_) -> found.add(sym)
          case _ -> ()
        }
      }
      if found.count != 1 {
        return None
      }
      val init = match found[0].kind { case DKConst(cd) -> cd.init; case DKVal(vd) -> vd.init; case _ -> return None }
      match tryFoldIntInPackage(tbl, found[0].originPackage, init) {
        case FoldOk(v) -> Some(value = v)
        case FoldErr(_) -> None
      }
    }
    case _ -> None
  }
}

/// The floating bound written as `written`: its value when it is a literal, `None` when the end is open, and an I0002 message for a
/// bound that is a named constant or an expression, which the builder cannot record (the check would be dropped).
func floatBound(written: in Option[Expr], single: in Bool): Result[Option[Double], String] {
  match written {
    case None -> Ok(value = None)
    case Some(e) -> match exprLiteralDouble(e, single) {
      case Some(v) -> Ok(value = Some(value = v))
      case None -> Err(error = "a range over Double or Float whose bound is not a literal")
    }
  }
}

/// An inline range type over `x`: an integer range keeps its `Long` bounds (a bound written as a named constant is folded); a range over
/// `Double` or `Float` carries the bounds as `Double`s read from the type as written (`Double range 0.0 ..= 1.0`), never as `Long`s
/// (D1327).
pub func refinedTy(
  tbl: in SymbolTable,
  x: in TirT.Ty,
  lo: in Option[Long],
  hi: in Option[Long],
  hiInclusive: in Bool,
  src: in TypeExpr,
): Result[TirT.Ty, String] {
  val isFloat = match x {
    case TirT.TPrim(TirT.TPDouble) -> true
    case TirT.TPrim(TirT.TPFloat) -> true
    case _ -> false
  }
  val isSingle = match x { case TirT.TPrim(TirT.TPFloat) -> true; case _ -> false }
  val lowerExpr = refinedLowerExpr(src)
  val upperExpr = refinedUpperExpr(src)
  if isFloat {
    match floatBound(lowerExpr, isSingle) {
      case Err(e) -> Err(error = e)
      case Ok(loF) -> match floatBound(upperExpr, isSingle) {
        case Err(e) -> Err(error = e)
        case Ok(hiF) -> Ok(
          value = TirT.TRefined(
            underlying = x,
            lo = None,
            hi = None,
            hiInclusive = hiInclusive,
            loF = loF,
            hiF = hiF
          )
        )
      }
    }
  } else {
    match foldedIntBound(tbl, lo, lowerExpr) {
      case Err(e) -> Err(error = e)
      case Ok(loI) -> match foldedIntBound(tbl, hi, upperExpr) {
        case Err(e) -> Err(error = e)
        case Ok(hiI) -> Ok(
          value = TirT.TRefined(
            underlying = x,
            lo = loI,
            hi = hiI,
            hiInclusive = hiInclusive,
            loF = None,
            hiF = None
          )
        )
      }
    }
  }
}

/// The `Lyric.Tir` type of the checker's `t`, or the I0002 message saying why
/// it has none: a `TyError`, a `TyInfer` the call did not solve, or a
/// `TyParam` whose binder the builder has not registered.
pub func tyOfType(ctx: in TyConvCtx, t: in Type): Result[Ty, String] {
  match t {
    case TyPrim(p) -> Ok(value = primOf(p))
    case TyTuple(elems) -> match convList(ctx, elems) {
      case Ok(xs) -> Ok(value = TirT.TTuple(elems = xs))
      case Err(e) -> Err(error = e)
    }
    case TyNullable(inner) -> match tyOfType(ctx, inner) {
      case Ok(x) -> Ok(value = TirT.TNullable(inner = x))
      case Err(e) -> Err(error = e)
    }
    // The checker's function type has no parameter modes (D360), so each is `in`.
    case TyFunction(params, ret, isAsync) -> {
      val ps: List[TParamTy] = newList()
      for p in params {
        match tyOfType(ctx, p) {
          case Ok(x) -> ps.add(TParamTy(mode = TMIn, ty = x))
          case Err(e) -> return Err(error = e)
        }
      }
      match tyOfType(ctx, ret) {
        case Ok(r) -> Ok(value = TFunc(params = ps, ret = r, isAsync = isAsync))
        case Err(e) -> Err(error = e)
      }
    }
    case TyArray(size, element, sizeVar) -> match tyOfType(ctx, element) {
      case Err(e) -> Err(error = e)
      case Ok(el) -> match size {
        case Some(n) -> Ok(
          value = TirT.TArray(
            len = ALKnown(n = n),
            element = el
          )
        )
        case None -> match sizeVar {
          case None -> Ok(
            value = TirT.TArray(
              len = ALUnsized,
              element = el
            )
          )
          case Some(sv) -> match sv {
            case TyParam(name, owner) -> match mapGet(ctx.ownerSyms, owner) {
              case Some(osym) -> match paramIndex(ctx, name, owner) {
                case Some(i) -> Ok(
                  value = TirT.TArray(
                    len = ALParam(
                      owner = osym,
                      index = i
                    ),
                    element = el
                  )
                )
                case None -> Err(
                  error = i0002Type(
                    "an array length parameter",
                    sv
                  )
                )
              }
              case None -> Err(
                error = i0002Type(
                  "an array length parameter",
                  sv
                )
              )
            }
            case _ -> Err(
              error = i0002Type(
                "an array length",
                sv
              )
            )
          }
        }
      }
    }
    case TySlice(element) -> match tyOfType(ctx, element) {
      case Ok(x) -> Ok(value = TirT.TSlice(element = x))
      case Err(e) -> Err(error = e)
    }
    case TyUser(id, _, args) -> match convList(ctx, args) {
      case Err(e) -> Err(error = e)
      case Ok(xs) -> match symTableExternDeclOf(ctx.tbl, id) {
        case Some(decl) -> Ok(
          value = TExtern(
            host = hostRefOfClrName(
              decl.clrName,
              xs
            )
          )
        )
        case None -> Ok(value = TNamed(sym = id, args = xs))
      }
    }
    case TyRefined(underlying, lo, hi, hiInclusive, src) -> match tyOfType(ctx, underlying) {
      case Ok(x) -> refinedTy(
        ctx.tbl,
        x,
        lo,
        hi,
        hiInclusive,
        src
      )
      case Err(e) -> Err(error = e)
    }
    case TySelf -> match ctx.selfIface {
      case Some(i) -> Ok(value = tySelfOf(i))
      case None -> if ctx.implSelf.count > 0 {
        Ok(value = ctx.implSelf[ctx.implSelf.count - 1])
      } else {
        Err(
          error = i0002Type("`Self` outside an interface, or in an impl whose target type the builder could not convert", t)
        )
      }
    }
    case TyLen(n) -> Ok(value = TLen(n = n))
    case TyParam(name, owner) -> match mapGet(ctx.ownerSyms, owner) {
      case None -> {
        for a in ctx.ifaceArgTys {
          if a.name == name {
            return Ok(value = a.ty)
          }
        }
        Err(error = i0002Type("a type parameter with no registered binder", t))
      }
      case Some(osym) -> match paramIndex(ctx, name, owner) {
        case Some(i) -> Ok(value = TParam(owner = osym, index = i))
        case None -> Err(
          error = i0002Type(
            "a type parameter its binder does not declare",
            t
          )
        )
      }
    }
    case TyInfer(_) -> Err(error = i0002Type("an unsolved inference variable", t))
    case TyError(_) -> Err(error = i0002Type("an expression the checker could not type", t))
    case TyException -> Ok(value = TException)
  }
}

/// The declaration a name expression that is not a local resolved to (D368).
pub func refSite(ctx: in TyConvCtx, node: in Int): Option[RefSite] {
  mapGet(ctx.tbl.refByNode, node)
}

/// The type the checker recorded for the pattern numbered `node`, as `Ty` (D369).
pub func patTy(ctx: in TyConvCtx, node: in Int): Result[Ty, String] {
  match mapGet(ctx.tbl.patTypes, node) {
    case None -> Err(error = "I0002: the checker recorded no type for pattern node #" + toString(node))
    case Some(t) -> tyOfType(ctx, t)
  }
}

/// The case or record symbol a pattern resolved to (D369).
pub func patSym(ctx: in TyConvCtx, node: in Int): Option[SymbolId] {
  mapGet(ctx.tbl.patSymByNode, node)
}

/// Whether the checker bound this `PBinding` as a local (D369).
pub func patIsBinding(ctx: in TyConvCtx, node: in Int): Bool {
  ctx.tbl.patBindingNodes.containsKey(node)
}

/// The index of the record field `name`, for a `FieldRef` (D369).
pub func recordFieldPos(ctx: in TyConvCtx, rec: in SymbolId, name: in String): Option[Int] {
  recordFieldIndex(ctx.tbl, rec, name)
}

/// Whether the checker proved a `match` covers every value (D369); `None` when
/// it recorded no verdict.
pub func matchProved(ctx: in TyConvCtx, node: in Int): Option[Bool] {
  mapGet(ctx.tbl.matchExhaustive, node)
}

/// The type the checker recorded for the expression numbered `node`, as `Ty`,
/// or the I0002 message: no entry (the checker never typed the node) or an
/// entry with no `Ty`.
pub func exprTy(ctx: in TyConvCtx, node: in Int): Result[Ty, String] {
  match mapGet(ctx.tbl.exprTypes, node) {
    case None -> Err(error = "I0002: the checker recorded no type for expression node #" + toString(node))
    case Some(t) -> tyOfType(ctx, t)
  }
}

/// The nodes of `exprIds` with no usable recorded type, as I0002 messages, in
/// the order given.  The census the `--verify-ir` flag reports.
pub func exprTypeCensus(ctx: in TyConvCtx, exprIds: in List[Int]): List[String] {
  val res: List[String] = newList()
  for id in exprIds {
    match exprTy(ctx, id) {
      case Ok(_) -> ()
      case Err(e) -> res.add(e)
    }
  }
  res
}

/// Every expression node id of `file`, in traversal order.
pub func exprNodeIds(file: in SourceFile): List[Int] {
  val ids: List[Int] = newList()
  mapFileNodes(file, { e: Expr -> ids.add(e.nodeId); e }, { s: Statement -> s }, { p: Pattern -> p })
  ids
}

/// A call expression: its node id and where it is.
pub record CallSite {
  id: Int
  span: Span
  /// The callee as written: a path (`Pkg.f`, `Some`), a member (`.get`), or
  /// `<expr>` for a call through any other expression.
  callee: String
}

func calleeText(fn: in Expr): String {
  match fn.kind {
    case EPath(path) -> modulePathJoin(path.segments)
    case EMember(_, name) -> "." + name
    case ETypeApp(inner, _) -> calleeText(inner)
    case EParen(inner) -> calleeText(inner)
    case _ -> "<expr>"
  }
}

/// Every call expression of `file`, in traversal order.
pub func callSitesOf(file: in SourceFile): List[CallSite] {
  val sites: List[CallSite] = newList()
  mapFileNodes(
    file,
    { e: Expr ->
      match e.kind {
        case ECall(fn, _) -> sites.add(CallSite(id = e.nodeId, span = e.span, callee = calleeText(fn)))
        case _ -> ()
      }
      e
    },
    { s: Statement -> s },
    { p: Pattern -> p }
  )
  sites
}

/// Whether the checker recorded the callee of the call at `id`: a declared
/// one (`calleeByNode`), a built-in's name (`builtinByNode`, D362), a call
/// through a function value (`indirectByNode`, D364) or an extern member
/// (`externByNode`, D365).
pub func callCovered(ctx: in TyConvCtx, id: in Int): Bool {
  ctx.tbl.calleeByNode.containsKey(id) or ctx.tbl.builtinByNode.containsKey(id) or
    ctx.tbl.indirectByNode.containsKey(id) or
    ctx.tbl.externByNode.containsKey(id)
}

/// The calls of `calls` the checker recorded no resolved callee for
/// (`SymbolTable.calleeByNode`), as I0002 messages naming the call's position.
/// A call is covered by `callCovered`; interface and extern member calls are
/// counted until their route records a callee (D361).
pub func calleeCensus(ctx: in TyConvCtx, calls: in List[CallSite]): List[String] {
  val res: List[String] = newList()
  for c in calls {
    if not callCovered(ctx, c.id) {
      res.add(
        "I0002: the checker recorded no callee for the call at " + toString(c.span.startPos.line) + ":" +
          toString(c.span.startPos.column) +
          " (node #" +
          toString(c.id) +
          ") to " +
          c.callee
      )
    }
  }
  res
}

/// The callees of the uncovered calls with how many calls each has, most
/// frequent first, at most `limit` of them, as `name x count` lines: which
/// route to cover next (D361).
pub func calleeCensusByName(ctx: in TyConvCtx, calls: in List[CallSite], limit: in Int): List[String] {
  val counts: Map[String, Int] = newMap()
  for c in calls {
    if not callCovered(ctx, c.id) {
      val n = match mapGet(counts, c.callee) { case Some(k) -> k; case None -> 0 }
      if counts.containsKey(c.callee) {
        counts.remove(c.callee)
      }
      counts.add(c.callee, n + 1)
    }
  }
  val res: List[String] = newList()
  val taken: Map[String, Bool] = newMap()
  var round = 0
  while round < limit {
    var best = ""
    var bestN = 0
    for k in mapKeys(counts) {
      if not taken.containsKey(k) {
        val n = match mapGet(counts, k) { case Some(v) -> v; case None -> 0 }
        if n > bestN {
          best = k
          bestN = n
        }
      }
    }
    if bestN == 0 {
      return res
    }
    taken.add(best, true)
    res.add(best + " x " + toString(bestN))
    round = round + 1
  }
  res
}
