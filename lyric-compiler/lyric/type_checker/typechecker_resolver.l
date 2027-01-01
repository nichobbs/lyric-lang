//! typechecker_resolver.l — resolves parser TypeExpr to checker Type.
//! Mirrors compiler/src/Lyric.TypeChecker/Resolver.fs.
package Lyric.TypeChecker

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols
import Lyric.Resolve.{UseType}

// ─────────────────────────────────────────────────────────────────────────────
// §1. Public entry point.
// ─────────────────────────────────────────────────────────────────────────────
pub func resolveType(tbl: in SymbolTable, ctx: in GenericContext, diag: in List[Diagnostic], te: in TypeExpr): Type {
  match te.kind {
    case TUnit -> TyPrim(pt = PtUnit)
    case TSelf -> TySelf
    case TNever -> TyPrim(pt = PtNever)
    case TError -> tyErrorSilent()
    case TParen(inner) -> resolveType(tbl, ctx, diag, inner)

    case TTuple(elems) -> {
      val ts: List[Type] = newList()
      var i = 0
      while i < elems.count {
        ts.add(resolveType(tbl, ctx, diag, elems[i]))
        i = i + 1
      }
      TyTuple(elems = ts)
    }

    case TNullable(inner) -> TyNullable(inner = resolveType(tbl, ctx, diag, inner))

    case TFunction(ps, rte) -> {
      val pts: List[Type] = newList()
      var i = 0
      while i < ps.count {
        pts.add(resolveType(tbl, ctx, diag, ps[i]))
        i = i + 1
      }
      val rt = resolveType(tbl, ctx, diag, rte)
      TyFunction(params = pts, ret = rt, isAsync = false)
    }

    case TArray(size, elem) -> {
      val len = resolveArrayLength(tbl, ctx, size)
      if (match len { case Some(_) -> false; case None -> true }) and not arrayLengthIsTypeParam(ctx, size) {
        diag.add(
          errorDiagnostic(
            "T0160",
            "the length of an `array[N, T]` must be a compile-time constant integer from 0 to 2147483647 (a literal, a constant or a constant expression) or a value generic parameter",
            te.span
          )
        )
      }
      noteArrayTypeLength(tbl, te, size, len)
      val lenVar = match len { case Some(_) -> None; case None -> arrayLengthParamType(ctx, size) }
      TyArray(size = len, element = resolveType(tbl, ctx, diag, elem), sizeVar = lenVar)
    }

    case TSlice(elem) -> TySlice(element = resolveType(tbl, ctx, diag, elem))

    case TRef(path) -> {
      val args: List[Type] = newList()
      resolveTypePath(tbl, ctx, diag, path, te.span, args)
    }

    case TGenericApp(head, argsList) -> {
      // A type with value generic parameters (D169) takes a length at each
      // value parameter's position and a type at every other.
      val params = typeHeadGenericParams(tbl, head)
      val anyValue = genericParamsHaveValue(params)
      val resolvedArgs: List[Type] = newList()
      var i = 0
      while i < argsList.count {
        val valuePos = anyValue and i < params.count and genericParamIsValue(params[i])
        if valuePos {
          resolvedArgs.add(resolveLengthArg(tbl, ctx, diag, argsList[i], genericParamName(params[i]), head, te.span))
        } else {
          match argsList[i] {
            case TAType(t) -> resolvedArgs.add(resolveType(tbl, ctx, diag, t))
            case TAValue(ve) -> {
              if anyValue {
                diag.add(
                  errorDiagnostic(
                    "T0163",
                    "a value is given where '" + modulePathJoin(head.segments) + "' takes a type argument",
                    ve.span
                  )
                )
              } else {
                diag.add(errorDiagnostic("T0109", "value expression used as type argument", ve.span))
              }
              resolvedArgs.add(tyErrorSilent())
            }
          }
        }
        i = i + 1
      }
      resolveTypePath(tbl, ctx, diag, head, te.span, resolvedArgs)
    }

    case TRefined(under, range) -> {
      val args: List[Type] = newList()
      val baseTy = resolveTypePath(tbl, ctx, diag, under, te.span, args)
      checkRangeBoundNegations(tbl, diag, range)
      match unrefine(baseTy) {
        case TyPrim(pt) -> checkRangeBoundsFitBase(tbl, diag, "range type over " + primName(pt), primName(pt), range)
        case _ -> ()
      }
      val lo = rangeLo(range)
      val hi = rangeHi(range)
      val inc = rangeHiInclusive(range)
      TyRefined(underlying = baseTy, lo = lo, hi = hi, hiInclusive = inc, source = te)
    }
  }
}

// Records the resolved length of an `array[N, T]` type expression whose `N`
// is not a literal, for the pipeline to write back (see
// `SymbolTable.arrayTypeLens`).
func noteArrayTypeLength(tbl: in SymbolTable, te: in TypeExpr, size: in TypeArg, len: in Option[Int]): Unit {
  val isLiteral = match size {
    case TAValue(ve) -> match ve.kind { case ELiteral(_) -> true; case _ -> false }
    case TAType(_) -> false
  }
  if isLiteral or tbl.arrayLenPkg.count == 0 or symTableScopePkg(tbl) != tbl.arrayLenPkg[0] {
    return
  }
  match len {
    case Some(n) -> {
      val key = recordCopySiteKey(te.span)
      if not tbl.arrayTypeLens.containsKey(key) {
        tbl.arrayTypeLens.add(key, n)
      }
    }
    case None -> ()
  }
}

// The length `N` of an `array[N, T]` (D167) when it is a compile-time
// integer: a literal, or a constant expression or `val` that folds to one.
// `None` when it names a value generic parameter or does not fold; such an
// array has no known length until it is bound at a use (item 6 of D167).
func arrayLengthIsTypeParam(ctx: in GenericContext, size: in TypeArg): Bool {
  match size {
    case TAType(te) -> match te.kind {
      case TRef(path) -> path.segments.count == 1 and gctxIsTypeParam(ctx, path.segments[0])
      case _ -> false
    }
    case TAValue(ve) -> match ve.kind {
      case EPath(path) -> path.segments.count == 1 and gctxIsTypeParam(ctx, path.segments[0])
      case _ -> false
    }
  }
}

// The generic parameters of the type a head names, when it is a record,
// exposed record, opaque type, protected type or union; empty otherwise.  Lets `resolveType` tell a value
// parameter's position from a type parameter's (D169).
func typeHeadGenericParams(tbl: in SymbolTable, head: in ModulePath): List[GenericParam] {
  val none: List[GenericParam] = newList()
  if head.segments.count == 0 {
    return none
  }
  val name = head.segments[head.segments.count - 1]
  for sym in symTableTryFindAllVisible(tbl, name) {
    val gOpt = match sym.kind {
      case DKRecord(_, rd) -> rd.generics
      case DKExposedRec(_, rd) -> rd.generics
      case DKOpaque(_, od) -> od.generics
      case DKUnion(_, ud) -> ud.generics
      case DKProtected(_, pd) -> pd.generics
      case _ -> None
    }
    match gOpt {
      case Some(g) -> return g.params
      case None -> ()
    }
  }
  none
}

pub func genericParamsHaveValue(params: in List[GenericParam]): Bool {
  for p in params {
    if genericParamIsValue(p) {
      return true
    }
  }
  false
}

pub func genericParamIsValue(p: in GenericParam): Bool {
  match p {
    case GPValue(_, _, _) -> true
    case GPType(_, _) -> false
  }
}

pub func genericParamName(p: in GenericParam): String {
  match p {
    case GPValue(n, _, _) -> n
    case GPType(n, _) -> n
  }
}

// The argument at a value generic parameter's position: a known length
// (`TyLen`), or a value generic parameter of the enclosing declaration
// (`TyParam`).  Anything else is T0163.
func resolveLengthArg(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  arg: in TypeArg,
  paramName: in String,
  head: in ModulePath,
  span: in Span,
): Type {
  val pname = arrayLengthParamName(ctx, arg)
  if pname.length > 0 {
    return TyParam(name = pname, owner = gctxOwnerOf(ctx, pname))
  }
  match resolveArrayLength(tbl, ctx, arg) {
    case Some(n) -> {
      val isLiteral = match arg {
        case TAValue(ve) -> match ve.kind { case ELiteral(_) -> true; case _ -> false }
        case TAType(_) -> false
      }
      if not isLiteral {
        val asp = match arg { case TAType(t) -> t.span; case TAValue(ve) -> ve.span }
        val key = recordCopySiteKey(asp)
        if not tbl.valueTypeArgSites.containsKey(key) {
          tbl.valueTypeArgSites.add(key, n)
        }
      }
      TyLen(n = n)
    }
    case None -> {
      val asp = match arg { case TAType(t) -> t.span; case TAValue(ve) -> ve.span }
      diag.add(
        errorDiagnostic(
          "T0163",
          "the argument for the value generic parameter '" + paramName + "' of '" + modulePathJoin(head.segments) +
            "' must be a compile-time constant integer from 0 to 2147483647 or a value generic parameter",
          asp
        )
      )
      tyErrorFor(diag)
    }
  }
}

// The value generic parameter, with its binder, that an `array[N, T]`'s length
// names (`None` when it names none).
func arrayLengthParamType(ctx: in GenericContext, size: in TypeArg): Option[Type] {
  val name = arrayLengthParamName(ctx, size)
  if name.length == 0 {
    return None
  }
  Some(value = TyParam(name = name, owner = gctxOwnerOf(ctx, name)))
}

// The name of the value generic parameter an `array[N, T]`'s length names, or "".
func arrayLengthParamName(ctx: in GenericContext, size: in TypeArg): String {
  if not arrayLengthIsTypeParam(ctx, size) {
    return ""
  }
  match size {
    case TAType(te) -> match te.kind { case TRef(path) -> path.segments[0]; case _ -> "" }
    case TAValue(ve) -> match ve.kind { case EPath(path) -> path.segments[0]; case _ -> "" }
  }
}

pub func resolveArrayLength(tbl: in SymbolTable, ctx: in GenericContext, size: in TypeArg): Option[Int] {
  val folded = match size {
    case TAValue(ve) -> tryFoldInt(tbl, ve)
    case TAType(te) -> match te.kind {
      case TRef(path) -> if path.segments.count == 1 and not gctxIsTypeParam(ctx, path.segments[0]) {
        tryFoldInt(tbl, Expr(kind = EPath(path = path), span = te.span))
      } else {
        FoldErr(error = FENotConstant)
      }
      case _ -> FoldErr(error = FENotConstant)
    }
  }
  match folded {
    case FoldOk(v) -> if v >= 0i64 and v <= 2147483647i64 { Some(value = v.toInt()) } else { None }
    case FoldErr(_) -> None
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §1a. Range-bound extraction (for inline refined types `T range lo .. hi`).
// ─────────────────────────────────────────────────────────────────────────────
// A `ULong` value from 2^63 to 2^64-1 (`18446744073709551615u64`, #7839)
// is carried in a `Long` as its two's-complement pattern.  These helpers
// order and render such a pattern as the unsigned value it stands for.
pub func ulongLessThan(a: in Long, b: in Long): Bool {
  if (a < 0i64) == (b < 0i64) {
    a < b
  } else {
    b < 0i64
  }
}

pub func ulongPatternToString(v: in Long): String {
  if v >= 0i64 {
    return toString(v)
  }
  // v + 2^64 = h + 2^63 with h = v + 2^63 in [0, 2^63); 2^63 is
  // 922337203685477580 * 10 + 8.
  val h = v + 9223372036854775807i64 + 1i64
  val lowSum = h % 10i64 + 8i64
  val q = h / 10i64 + 922337203685477580i64 + lowSum / 10i64
  toString(q) + toString(lowSum % 10i64)
}

// Extract a compile-time integer value from a bound expression, peeling a
// unary minus and parentheses.  Returns `None` for any non-integer-literal
// endpoint (those are out of scope for the inline range check; named
// distinct range subtypes with computed bounds are Band-4 work).
pub func exprLiteralLong(e: in Expr): Option[Long] {
  match e.kind {
    case ELiteral(lit) -> match lit { case LInt(v, _, _) -> Some(value = v); case _ -> None }
    case EParen(inner) -> exprLiteralLong(inner)
    case EPrefix(op, operand) -> match op {
      // A negated unsigned literal has no value of its type (T0147, #7854).
      case PreNeg -> match unsignedLiteralTypeName(operand) {
        case Some(_) -> None
        case None -> match exprLiteralLong(operand) {
          case Some(v) -> Some(value = 0i64 - v)
          case None -> None
        }
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// The value of a literal bound, negation and parentheses folded, as a `Double`: the bounds of a `Double` or `Float` range type
/// (`Double range 0.0 ..= 1.0`, `Float range -1.5 ..= 1.5`).  An integer literal is read as the float it denotes; with `single` the
/// bound is the value rounded to binary32, which a `Float` range checks against (D155).
pub func exprLiteralDouble(e: in Expr, single: in Bool): Option[Double] {
  val b = foldLiteralBound(e)
  if not b.ok {
    None
  } else if single {
    Some(value = b.f32)
  } else {
    Some(value = b.d)
  }
}

/// The lower bound of a floating range as a `Double`, absent for an open end.
pub func rangeLoDouble(rb: in RangeBound, single: in Bool): Option[Double] {
  match rb {
    case RBClosed(lo, _) -> exprLiteralDouble(lo, single)
    case RBHalfOpen(lo, _, _) -> exprLiteralDouble(lo, single)
    case RBLowerOpen(_) -> None
    case RBUpperOpen(lo) -> exprLiteralDouble(lo, single)
  }
}

/// The upper bound of a floating range as a `Double`, absent for an open end.
pub func rangeHiDouble(rb: in RangeBound, single: in Bool): Option[Double] {
  match rb {
    case RBClosed(_, hi) -> exprLiteralDouble(hi, single)
    case RBHalfOpen(_, hi, _) -> exprLiteralDouble(hi, single)
    case RBLowerOpen(hi) -> exprLiteralDouble(hi, single)
    case RBUpperOpen(_) -> None
  }
}

/// The lower bound of the inline range type spelled by `src` as a `Double`; absent when `src` is no range or the end is open.
pub func refinedLoDouble(src: in TypeExpr, single: in Bool): Option[Double] {
  match src.kind {
    case TRefined(_, rb) -> rangeLoDouble(rb, single)
    case _ -> None
  }
}

/// The upper bound of the inline range type spelled by `src` as a `Double`.
pub func refinedHiDouble(src: in TypeExpr, single: in Bool): Option[Double] {
  match src.kind {
    case TRefined(_, rb) -> rangeHiDouble(rb, single)
    case _ -> None
  }
}

/// The lower bound as written in the inline range type spelled by `src`, when it has one.
pub func refinedLowerExpr(src: in TypeExpr): Option[Expr] {
  match src.kind {
    case TRefined(_, rb) -> rangeLowerExpr(rb)
    case _ -> None
  }
}

/// The upper bound as written in the inline range type spelled by `src`, when it has one.
pub func refinedUpperExpr(src: in TypeExpr): Option[Expr] {
  match src.kind {
    case TRefined(_, rb) -> rangeUpperExpr(rb)
    case _ -> None
  }
}

func unsignedLiteralTypeName(e: in Expr): Option[String] {
  match e.kind {
    case EParen(inner) -> unsignedLiteralTypeName(inner)
    case ELiteral(lit) -> match lit { case LInt(_, sfx, _) -> unsignedSuffixTypeName(sfx); case _ -> None }
    case _ -> None
  }
}

// An inline range's bounds are folded here rather than type-checked, so a
// unary minus on an unsigned constant in one is reported here (#7854).
func checkRangeBoundNegations(tbl: in SymbolTable, diag: in List[Diagnostic], rb: in RangeBound): Unit {
  match rb {
    case RBClosed(lo, hi) -> {
      checkBoundNegation(tbl, diag, lo)
      checkBoundNegation(tbl, diag, hi)
    }
    case RBHalfOpen(lo, hi, _) -> {
      checkBoundNegation(tbl, diag, lo)
      checkBoundNegation(tbl, diag, hi)
    }
    case RBLowerOpen(hi) -> checkBoundNegation(tbl, diag, hi)
    case RBUpperOpen(lo) -> checkBoundNegation(tbl, diag, lo)
  }
}

func checkBoundNegation(tbl: in SymbolTable, diag: in List[Diagnostic], e: in Expr): Unit {
  match tryFoldInt(tbl, e) {
    case FoldErr(fe) -> match fe {
      case FEUnsignedNegation(tn, negSpan) -> if spanWithin(negSpan, e.span) {
        diag.add(errorDiagnostic("T0147", unsignedNegationMessage(tn), negSpan))
      }
      case _ -> ()
    }
    case FoldOk(_) -> ()
  }
}

// A bound is written as a negation when it is `-x` after peeling parentheses.
// A `ULong` bound above `Long.MaxValue` folds to a negative two's-complement
// pattern (#7839), so the sign of the folded value alone cannot tell
// `18446744073709551615u64` from `-1`.
func boundIsNegated(e: in Expr): Bool {
  match e.kind {
    case EParen(inner) -> boundIsNegated(inner)
    case EPrefix(op, _) -> match op { case PreNeg -> true; case _ -> false }
    case _ -> false
  }
}

record BaseLimits {
  lo: Long
  hi: Long
}

// The inclusive limits of the integer base `name`, or `None` when every
// folded bound is representable (`Long`, `ULong` handled by sign, floats).
func baseBoundLimits(name: in String): Option[BaseLimits] {
  if name == "Byte" {
    return Some(value = BaseLimits(lo = 0i64, hi = 255i64))
  }
  if name == "Int" {
    return Some(value = BaseLimits(lo = -2147483648i64, hi = 2147483647i64))
  }
  if name == "UInt" {
    return Some(value = BaseLimits(lo = 0i64, hi = 4294967295i64))
  }
  if name == "Nat" {
    return Some(value = BaseLimits(lo = 0i64, hi = 9223372036854775807i64))
  }
  None
}

func baseRangeText(name: in String): String {
  if name == "ULong" {
    return "0 ..= 18446744073709551615"
  }
  match baseBoundLimits(name) {
    case Some(l) -> toString(l.lo) + " ..= " + toString(l.hi)
    case None -> ""
  }
}

// True when the folded bound `v` (written as `e`) cannot be a value of the
// base type `name`.  An exclusive upper bound may be one past the maximum.
func boundOutsideBase(name: in String, v: in Long, e: in Expr, isExclusiveHi: in Bool): Bool {
  if name == "ULong" {
    return boundIsNegated(e) and v != 0i64
  }
  match baseBoundLimits(name) {
    case None -> false
    case Some(l) -> {
      if v < l.lo {
        return true
      }
      if v > l.hi {
        return true
      }
      false
    }
  }
}

func checkOneBoundFits(
  tbl: in SymbolTable,
  diag: in List[Diagnostic],
  typeLabel: in String,
  baseName: in String,
  e: in Expr,
  isExclusiveHi: in Bool,
): Unit {
  match tryFoldInt(tbl, e) {
    case FoldErr(_) -> ()
    case FoldOk(v) -> {
      // `lo ..< hi` may name one past the base's maximum as its exclusive end.
      val onePastMax = isExclusiveHi and baseName != "ULong" and
        match baseBoundLimits(baseName) {
          case Some(l) -> l.hi < 9223372036854775807i64 and v == l.hi + 1i64
          case None -> false
        }
      if not onePastMax and boundOutsideBase(baseName, v, e, isExclusiveHi) {
        val shown = if baseName == "ULong" { "negative bound " + toString(v) } else { "bound " + toString(v) }
        diag.add(
          errorDiagnostic(
            "T0190",
            typeLabel + ": " + shown + " does not fit the base type " + baseName + " (" + baseRangeText(baseName) + ")",
            e.span
          )
        )
      }
    }
  }
}

// Every folded bound of a range over the integer base `baseName` must be a
// value the base type can hold; the runtime range check compares in the
// base type, so an unrepresentable bound would silently never (or always)
// fire (#7900).  `typeLabel` names the type in the message.
pub func checkRangeBoundsFitBase(
  tbl: in SymbolTable,
  diag: in List[Diagnostic],
  typeLabel: in String,
  baseName: in String,
  rb: in RangeBound,
): Unit {
  match rb {
    case RBClosed(lo, hi) -> {
      checkOneBoundFits(tbl, diag, typeLabel, baseName, lo, false)
      checkOneBoundFits(tbl, diag, typeLabel, baseName, hi, false)
    }
    case RBHalfOpen(lo, hi, _) -> {
      checkOneBoundFits(tbl, diag, typeLabel, baseName, lo, false)
      checkOneBoundFits(tbl, diag, typeLabel, baseName, hi, true)
    }
    case RBLowerOpen(hi) -> checkOneBoundFits(tbl, diag, typeLabel, baseName, hi, false)
    case RBUpperOpen(lo) -> checkOneBoundFits(tbl, diag, typeLabel, baseName, lo, false)
  }
}

func rangeLo(rb: in RangeBound): Option[Long] {
  match rb {
    case RBClosed(lo, _) -> exprLiteralLong(lo)
    case RBHalfOpen(lo, _, _) -> exprLiteralLong(lo)
    case RBLowerOpen(_) -> None
    case RBUpperOpen(lo) -> exprLiteralLong(lo)
  }
}

func rangeHi(rb: in RangeBound): Option[Long] {
  match rb {
    case RBClosed(_, hi) -> exprLiteralLong(hi)
    case RBHalfOpen(_, hi, _) -> exprLiteralLong(hi)
    case RBLowerOpen(hi) -> exprLiteralLong(hi)
    case RBUpperOpen(_) -> None
  }
}

// `..=` / `..= b` are inclusive; `..` / `..< b` are half-open.  An
// upper-open bound (`a ..`) has no hi endpoint, so inclusivity is moot —
// report `true` (the `MAX` end is inclusive).
func rangeHiInclusive(rb: in RangeBound): Bool {
  match rb {
    case RBClosed(_, _) -> true
    case RBHalfOpen(_, _, _) -> false
    case RBLowerOpen(_) -> true
    case RBUpperOpen(_) -> true
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Path resolution helper.
// ─────────────────────────────────────────────────────────────────────────────
// Resolve a symbol found in type position to a `Type`.  A `pub alias X = Y`
// type-alias re-export (`DKTypeAlias`) is followed to its target `Y` — this is
// how the stdlib re-exports an extern type for callers (`pub alias Random =
// Std.RandomHost.Random`).  Concrete type symbols (records, unions, extern
// types, …) resolve to their `TyUser`; a non-type symbol is a T0013.
func symbolToType(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  sym: in Symbol,
  args: in List[Type],
  span: in Span,
): Type {
  match sym.kind {
    case DKTypeAlias(decl) -> {
      checkImportedVisibility(tbl, sym, span, diag)
      resolveAliasDecl(tbl, ctx, diag, sym, decl, 0, args, span)
    }
    case _ -> match symbolTypeIdOpt(sym) {
      case Some(tid) -> {
        checkImportedVisibility(tbl, sym, span, diag)
        TyUser(id = tid, name = sym.name, args = args)
      }
      case None -> {
        diag.add(errorDiagnostic("T0013", "'" + sym.name + "' is not a type", span))
        tyErrorFor(diag)
      }
    }
  }
}

// Follow a type alias's right-hand side to a concrete `Type`.  `depth` counts
// how many alias hops have been followed on this chain.  Real alias chains are
// a handful of links deep; passing the bound (64, see `resolveAliasPath`) means
// the chain is cyclic (`alias A = B` / `alias B = A`) — a malformed program —
// so it stops with a clean T0017 rather than recursing to a stack overflow.  A
// bounded counter is used instead of a visited-name set because the F# stage-0
// bootstrap emitter (which compiles this file) cannot yet codegen the
// `List[String]` threading that would require; this mirrors the depth-bound the
// YAML/JSON parser uses for nested collections.  `args` are the type arguments
// supplied at the use site (empty for the non-generic re-export form the stdlib
// uses).
func resolveAliasRhs(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  decl: in TypeAliasDecl,
  depth: in Int,
  args: in List[Type],
  span: in Span,
): Type {
  match decl.rhs.kind {
    case TRef(path) -> resolveAliasPath(tbl, ctx, diag, path, depth, args, span)
    case TGenericApp(head, argsList) -> {
      val resolvedArgs: List[Type] = newList()
      var i = 0
      while i < argsList.count {
        match argsList[i] {
          case TAType(t) -> resolvedArgs.add(resolveType(tbl, ctx, diag, t))
          case TAValue(ve) -> {
            diag.add(errorDiagnostic("T0109", "value expression used as type argument in alias", ve.span))
            resolvedArgs.add(tyErrorSilent())
          }
        }
        i = i + 1
      }
      resolveAliasPath(tbl, ctx, diag, head, depth, resolvedArgs, span)
    }
    case _ -> resolveType(tbl, ctx, diag, decl.rhs)
  }
}

// The target of the alias `sym` declares, read in the scope of the package
// that declares it: `import P.{Apply}` brings the alias, not the names its
// target uses (#8894).  A generic alias's target is read with its parameters
// bound, then the arguments written at the use replace them (#10530).
func resolveAliasDecl(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  sym: in Symbol,
  decl: in TypeAliasDecl,
  depth: in Int,
  args: in List[Type],
  span: in Span,
): Type {
  val names = extractGenericNames(decl.generics)
  if names.count > 0 and args.count != names.count {
    diag.add(
      errorDiagnostic(
        "T0270",
        "type alias '" + decl.name + "' takes " + toString(names.count) + " type argument(s) but " + toString(args.count) +
          " are given",
        span
      )
    )
    return tyErrorFor(diag)
  }
  val saved = enterDeclaringScopeIfForeign(tbl, sym)
  val result = if names.count == 0 {
    resolveAliasRhs(tbl, ctx, diag, decl, depth, args, span)
  } else {
    val owner = sym.originPackage + "." + decl.name
    val aliasCtx = newGenericContext()
    gctxPushOwned(aliasCtx, names, owner)
    val noArgs: List[Type] = newList()
    val target = resolveGenericAliasRhs(tbl, aliasCtx, diag, decl, depth, noArgs, span)
    val owners: List[String] = newList()
    for _ in names {
      owners.add(owner)
    }
    substituteTyParamsOwned(target, names, owners, args)
  }
  restoreScope(tbl, saved)
  result
}

// `resolveAliasRhs` for a generic alias, whose target may be one of its own
// parameters (`alias Id[T] = T`).
func resolveGenericAliasRhs(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  decl: in TypeAliasDecl,
  depth: in Int,
  args: in List[Type],
  span: in Span,
): Type {
  match decl.rhs.kind {
    case TRef(path) -> if path.segments.count == 1 and gctxIsTypeParam(ctx, path.segments[0]) {
      resolveType(tbl, ctx, diag, decl.rhs)
    } else {
      resolveAliasRhs(tbl, ctx, diag, decl, depth, args, span)
    }
    case _ -> resolveAliasRhs(tbl, ctx, diag, decl, depth, args, span)
  }
}

// The `TyUser` for `sym` when it is a concrete type symbol, else `None`.
// Helper for `resolveAliasPath`'s scope-priority lookup (#2611).
func concreteAliasTarget(
  tbl: in SymbolTable,
  sym: in Symbol,
  args: in List[Type],
  span: in Span,
  diag: in List[Diagnostic],
): Option[Type] {
  match symbolTypeIdOpt(sym) {
    case Some(tid) -> {
      checkImportedVisibility(tbl, sym, span, diag)
      Some(value = TyUser(id = tid, name = sym.name, args = args))
    }
    case None -> None
  }
}

// Resolve an alias target path to a `Type`, preferring a concrete (non-alias)
// type symbol of the path's final segment so the lookup cannot loop back on
// the alias being expanded.  Falls through to a chained alias (bounded to 64
// hops so a cycle yields a T0017 rather than unbounded recursion), then to a
// primitive, then to T0013.
func resolveAliasPath(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  path: in ModulePath,
  depth: in Int,
  args: in List[Type],
  span: in Span,
): Type {
  val last = path.segments[path.segments.count - 1]
  match primFromString(last) {
    case Some(prim) -> {
      if args.count > 0 {
        diag.add(errorDiagnostic("T0012", "primitive type '" + last + "' does not take type arguments", span))
      }
      return TyPrim(pt = prim)
    }
    case None -> {
    }
  }
  // A qualified target (`alias X = PA.Thing`, rewritten to `PkgA.Thing`)
  // names its package: resolve there, never through a same-named type the
  // file sees bare.
  if path.segments.count > 1 {
    return resolveQualifiedAliasPath(tbl, ctx, diag, path, depth, args, span)
  }
  // Scope-priority first (#2611): `symTableTryFindOne` honours the current
  // resolution scope (current package > imports > any), so an alias target
  // sharing its name with a type from another package resolves to the
  // scope-closest declaration — mirroring `resolveTypePath`.  Only a concrete
  // type symbol is taken here; an alias (no `SymbolId`) falls through to the
  // insertion-order scan below, which prefers concrete types so the lookup
  // cannot loop back on the alias being expanded.
  match symTableTryFindOne(tbl, last) {
    case Some(scopedSym) -> {
      match concreteAliasTarget(tbl, scopedSym, args, span, diag) {
        case Some(t) -> {
          return t
        }
        case None -> {
        }
      }
    }
    case None -> {
    }
  }
  // Only what the file's import rule lets it name bare (docs/01 §9.2).
  val all = symTableTryFindAllVisible(tbl, last)
  // Then, any concrete type (record / union / extern type / …).
  var i = 0
  while i < all.count {
    match symbolTypeIdOpt(all[i]) {
      case Some(tid) -> {
        checkImportedVisibility(tbl, all[i], span, diag)
        return TyUser(id = tid, name = all[i].name, args = args)
      }
      case None -> {
      }
    }
    i = i + 1
  }
  // Then, a chained alias — but stop at the depth bound so a cycle
  // (`alias A = B` / `alias B = A`) produces a clean diagnostic instead of
  // recursing to a stack overflow.
  var j = 0
  while j < all.count {
    match all[j].kind {
      case DKTypeAlias(d2) -> {
        if depth >= 64 {
          diag.add(
            errorDiagnostic("T0017", "type alias '" + d2.name + "' is part of a cycle and does not resolve to a type", span)
          )
          return tyErrorFor(diag)
        }
        return resolveAliasDecl(tbl, ctx, diag, all[j], d2, depth + 1, args, span)
      }
      case _ -> {
      }
    }
    j = j + 1
  }
  if all.count == 0 {
    diag.add(errorDiagnostic("T0010", "unknown type name '" + last + "'" + symTableHiddenImportHint(tbl, last), span))
    return tyErrorFor(diag)
  }
  diag.add(errorDiagnostic("T0013", "'" + last + "' is not a type", span))
  tyErrorFor(diag)
}

// #7548: type-position counterpart of `checkQualifiedPackageRef`
// (typechecker_exprs.l) — a multi-segment TYPE path's qualifier names a
// package exactly the way a qualified expression path does (docs/01
// §9.2), so a qualifier outside the file's import closure (directly or
// transitively via `qualifiedPkgReachable`) is T0020 here too, with the
// same message shape and the same `Std.Core`/same-package exemptions.
// Only fires when the qualifier is a package the checker actually loaded
// (`symTablePackageHasAnySymbol`/an `extern package` block), mirroring the
// expression-position guard against a deferred host path (`System.Console`).
//
// Privacy (T0097) is NOT this function's job: `symbolToType` already calls
// `checkImportedVisibility` for every type symbol this path resolves to
// (single- and multi-segment alike — see the `#1957`/`visibility multi
// segment private type rejected` test), so adding a second T0097 site here
// would double-report. Type-expr grammar also has no `Scope`: a `TypeExpr`
// path is always a dotted type name, never a local's own field chain, so
// this needs only the reachability test, not
// `checkQualifiedPackageRef`'s scope-root / local-shadow guard.
func checkQualifiedTypePackageRef(
  tbl: in SymbolTable,
  pkgSegs: in List[String],
  member: in String,
  span: in Span,
  diag: in List[Diagnostic],
): Bool {
  val curPkg = symTableScopePkg(tbl)
  // The import rule is the checked file's: a dependency's own signatures were
  // checked against its imports when it was built, and a restored one carries
  // its types fully qualified without the aliases that made them reachable.
  if curPkg.length == 0 or pkgSegs.count == 0 or not symTableImportRuleApplies(tbl, curPkg) or symTableQualifiedRuleLifted(tbl) {
    return false
  }
  val pkg = modulePathJoin(pkgSegs)
  if pkg == curPkg or pkg == "Std.Core" {
    return false
  }
  if not (symTablePackageHasAnySymbol(tbl, pkg) or symTablePackageHasAnyExternBlockMember(tbl, pkg)) {
    return false
  }
  // #7499 parity: a package-private type is T0097, never T0020, whether or
  // not its declaring package is imported — adding an import cannot make a
  // private type nameable. Checked before reachability (mirroring
  // `checkUnimportedTypeReceiver`'s ordering), leaving the actual T0097 to
  // the normal `symbolToType` → `checkImportedVisibility` flow below so it
  // fires exactly once instead of being pre-empted by a T0020 here.
  match symTableTryFindInPackage(tbl, pkg, member) {
    case Some(sym) -> if symbolIsType(sym) and symbolIsPackagePrivateBinding(sym) { return false }
    case None -> ()
  }
  if not qualifiedPkgReachable(tbl, curPkg, pkg) {
    addDiagnosticOnce(
      diag,
      errorDiagnostic(
        "T0020",
        "unknown name '" + pkg + "." + member + "' (package " + pkg + " is not imported; add `import " + pkg + "`)",
        span
      )
    )
    return true
  }
  symTableNoteQualifiedUse(tbl, pkg, member, span, true)
  false
}

// An alias target qualified by its package: a type, or a chained alias,
// declared by that package; the trailing segment alone never resolves it
// elsewhere.  A package that re-exports the name through its own imports (the
// kernel/host idiom) is followed like `resolveTypePath`'s qualified arm.
func resolveQualifiedAliasPath(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  path: in ModulePath,
  depth: in Int,
  args: in List[Type],
  span: in Span,
): Type {
  val last = path.segments[path.segments.count - 1]
  val ownerSegs: List[String] = newList()
  var i = 0
  while i < path.segments.count - 1 {
    ownerSegs.add(path.segments[i])
    i = i + 1
  }
  val ownerPkg = modulePathJoin(ownerSegs)
  val owners: List[String] = newList()
  owners.add(ownerPkg)
  match mapGet(tbl.packageImports, ownerPkg) {
    case Some(reexported) -> {
      for r in reexported {
        owners.add(r)
      }
    }
    case None -> ()
  }
  for owner in owners {
    match symTableTryFindInPackage(tbl, owner, last) {
      case Some(sym) -> {
        match concreteAliasTarget(tbl, sym, args, span, diag) {
          case Some(t) -> return t
          case None -> ()
        }
        match sym.kind {
          case DKTypeAlias(d2) -> {
            if depth >= 64 {
              diag.add(
                errorDiagnostic("T0017", "type alias '" + d2.name + "' is part of a cycle and does not resolve to a type", span)
              )
              return tyErrorFor(diag)
            }
            return resolveAliasDecl(tbl, ctx, diag, sym, d2, depth + 1, args, span)
          }
          case _ -> ()
        }
      }
      case None -> ()
    }
  }
  diag.add(
    errorDiagnostic(
      "T0014",
      "unknown qualified type '" + modulePathJoin(path.segments) + "' ('" + last + "' not found in " + ownerPkg + ")",
      span
    )
  )
  tyErrorFor(diag)
}

// Whether `Task[X]` names the built-in task type here (docs/68 §3): the bare
// name `Task` resolves to nothing, to the `System.Threading.Tasks.Task` extern
// every kernel declares, or to the JVM kernel's `Std.Task` record. A package's
// own type called `Task` still wins.
func taskNameIsBuiltin(tbl: in SymbolTable): Bool {
  match symTableTryFindOne(tbl, "Task") {
    case None -> true
    case Some(sym) -> match sym.kind {
      case DKExternType(_, decl) -> decl.clrName == "System.Threading.Tasks.Task"
      case DKRecord(_, _) -> sym.originPackage == "Std.Task"
      case _ -> false
    }
  }
}

// `buffer[T]` is the built-in buffer type unless a type called `buffer` is in
// scope.
func bufferNameIsBuiltin(tbl: in SymbolTable): Bool {
  match symTableTryFindOne(tbl, "buffer") {
    case None -> true
    case Some(_) -> false
  }
}

// `buffer[element]`, whose element must be `Plain` (T0173): foreign code writes
// buffer memory without running construction checks, so only a type whose bit
// pattern is its whole meaning may be an element.  An element that is still a
// type variable or not yet resolved is checked where it is instantiated.
func resolveBufferType(tbl: in SymbolTable, diag: in List[Diagnostic], element: in Type, span: in Span): Type {
  match element {
    case TyParam(_, _) -> ()
    case TyError(_) -> ()
    case _ -> match plainViolation(tbl, element) {
      case Some(why) -> diag.add(
        errorDiagnostic(
          "T0173",
          "'" + renderType(element) + "' cannot be a buffer element: " + why,
          span
        )
      )
      case None -> ()
    }
  }
  bufferType(element)
}

func resolveTypePath(
  tbl: in SymbolTable,
  ctx: in GenericContext,
  diag: in List[Diagnostic],
  path: in ModulePath,
  span: in Span,
  args: in List[Type],
): Type {
  if path.segments.count == 0 {
    diag.add(errorDiagnostic("T0010", "empty module path in type position", span))
    return tyErrorFor(diag)
  }
  if path.segments.count == 1 {
    val name = path.segments[0]
    match primFromString(name) {
      case Some(prim) -> {
        if args.count > 0 {
          diag.add(errorDiagnostic("T0012", "primitive type '" + name + "' does not take type arguments", span))
        }
        return TyPrim(pt = prim)
      }
      case None -> {
      }
    }
    if gctxIsTypeParam(ctx, name) and args.count == 0 {
      return TyParam(name = name, owner = gctxOwnerOf(ctx, name))
    }
    if name == "Task" and args.count == 1 and taskNameIsBuiltin(tbl) {
      return taskType(args[0])
    }
    if name == "buffer" and args.count == 1 and bufferNameIsBuiltin(tbl) {
      return resolveBufferType(tbl, diag, args[0], span)
    }
    match symTableTryFindOne(tbl, name) {
      case Some(sym) -> {
        if symbolIsType(sym) {
          symTableNoteBareUse(tbl, sym, span)
          return symbolToType(tbl, ctx, diag, sym, args, span)
        }
        // The scope-resolved symbol is not a type (e.g. a union case or
        // function sharing a type's name — `Insn.Token` vs a sibling
        // record `Token` in a flattened restored-contract source).  In
        // type position a *type* symbol of the same name must win, so
        // scan the full candidate set before reporting T0013 — mirrors
        // `resolveAliasPath`'s concrete-type-first preference.
        val all = symTableTryFindAllVisible(tbl, name)
        var ti = 0
        while ti < all.count {
          if symbolIsType(all[ti]) {
            symTableNoteBareUse(tbl, all[ti], span)
            return symbolToType(tbl, ctx, diag, all[ti], args, span)
          }
          ti = ti + 1
        }
        match expandedTypeHead(tbl, path, span) {
          case Some(full) -> return resolveTypePath(tbl, ctx, diag, full, span, args)
          case None -> ()
        }
        return symbolToType(tbl, ctx, diag, sym, args, span)
      }
      case None -> {
        match expandedTypeHead(tbl, path, span) {
          case Some(full) -> return resolveTypePath(tbl, ctx, diag, full, span, args)
          case None -> ()
        }
        diag.add(errorDiagnostic("T0010", "unknown type name '" + name + "'" + symTableHiddenImportHint(tbl, name), span))
        return tyErrorFor(diag)
      }
    }
  }
  match expandedTypeHead(tbl, path, span) {
    case Some(full) -> return resolveTypePath(tbl, ctx, diag, full, span, args)
    case None -> ()
  }
  // Multi-segment: resolve against the symbol table using the last segment.
  // Types from checkWithImports are registered by simple name, so
  // `Std.Collections.List` resolves to the same entry as `List` when `List`
  // was imported.  Fall through to primitive check, then T0014.
  val last = path.segments[path.segments.count - 1]
  // A multi-segment path names its owning package EXPLICITLY — either
  // written literally, or expanded by the checker from
  // `import X as Y` + `Y.Type`.  When `symTableTryFindOne`'s scope-priority
  // tie-break below would pick a symbol from a DIFFERENT package (it prefers
  // the CURRENT package's own same-short-name symbol — correct only for a
  // BARE unqualified reference), re-resolve against a candidate whose
  // `originPackage` matches the written owner instead.  Without this, a
  // qualified reference to an imported type whose short name collides with
  // a type declared in the referencing package's OWN package silently
  // resolved to the wrong (local) type — #6338.
  //
  // The override is GATED on the default pick actually mismatching the
  // owner: when the tie-break already resolves to the owning package, that
  // exact symbol entry must be used — `symTableTryFindAll`'s candidate
  // order can hold more than one entry for the same conceptual type
  // (multi-package builds register cross-package decls per consumer), and
  // taking a different entry than every bare reference resolves to breaks
  // nominal type identity (two `Result[Unit, SecretsError]`s that print
  // identically but compare unequal — the lyric-aws-secrets T0065/
  // InvalidProgramException regression this gate fixed).
  val ownerSegs: List[String] = newList()
  var osi = 0
  while osi < path.segments.count - 1 {
    ownerSegs.add(path.segments[osi])
    osi = osi + 1
  }
  val ownerPkg = modulePathJoin(ownerSegs)
  // #7548: an unimported qualifier is T0020 before any lookup — otherwise a
  // package the checker "knows" only because `Lyric.Pipeline` preloaded
  // every stdlib package's signatures (D-progress-1011) would resolve
  // silently here just as it did for the expression-position case.
  if checkQualifiedTypePackageRef(tbl, ownerSegs, last, span, diag) {
    return tyErrorSilent()
  }
  match symTableDepPath(tbl, path.segments, UseType) {
    case Some(sym) -> if symbolIsType(sym) { return symbolToType(tbl, ctx, diag, sym, args, span) }
    case None -> ()
  }
  match symTableQualifiedType(tbl, path.segments) {
    case Some(sym) -> return symbolToType(tbl, ctx, diag, sym, args, span)
    case None -> ()
  }
  // A dependency's signatures: a restored contract names its types fully
  // qualified and carries no import for the package that declares them, so
  // there is no scope to resolve the owner in; its own build checked what it
  // names (D333).
  match dependencyQualifiedType(tbl, ownerPkg, last) {
    case Some(sym) -> return symbolToType(tbl, ctx, diag, sym, args, span)
    case None -> ()
  }
  // A package-private type named through its package is T0097 whether or not
  // the file imports the package (#7548); `symbolToType` reports it.
  match symTableTryFindInPackage(tbl, ownerPkg, last) {
    case Some(sym) -> if symbolIsType(sym) and symbolIsPackagePrivateBinding(sym) {
      return symbolToType(tbl, ctx, diag, sym, args, span)
    }
    case None -> ()
  }
  val defaultPick = symTableTryFindOne(tbl, last)
  match defaultPick {
    case Some(sym) -> {
      if symbolIsType(sym) and qualifiedTypeOwnerAccepts(tbl, ownerPkg, sym) {
        return symbolToType(tbl, ctx, diag, sym, args, span)
      }
    }
    case None -> {
    }
  }
  match primFromString(last) {
    case Some(prim) -> {
      if args.count > 0 {
        diag.add(errorDiagnostic("T0012", "primitive type '" + last + "' does not take type arguments", span))
      }
      TyPrim(pt = prim)
    }
    case None -> {
      val joined = modulePathJoin(path.segments)
      diag.add(
        errorDiagnostic("T0014", "unknown qualified type '" + joined + "' ('" + last + "' not found in scope)", span)
      )
      tyErrorFor(diag)
    }
  }
}

// `path` with its import alias or rename expanded (`symTableExpandImportHead`),
// when the file being checked is the checked package's own.  A head only a
// sibling file binds expands too, with T0219.  The typed IR builder resolves
// annotations again with the qualified-package rule lifted, and needs the
// same expansion.
func expandedTypeHead(tbl: in SymbolTable, path: in ModulePath, span: in Span): Option[ModulePath] {
  if not symTableImportRuleApplies(tbl, symTableScopePkg(tbl)) {
    return None
  }
  match symTableExpandImportHead(tbl, path.segments, span) {
    case Some(full) -> Some(value = path.copy(segments = full))
    case None -> None
  }
}

// The type `Owner.Name` names in a dependency's own signatures when the
// dependency's scope cannot judge it: the newest type called `name` declared
// by `ownerPkg`, or by a package `ownerPkg` re-exports.  `None` for the
// checked package, whose files' imports decide (`symTableQualifiedType`).
func dependencyQualifiedType(tbl: in SymbolTable, ownerPkg: in String, name: in String): Option[Symbol] {
  val curPkg = symTableScopePkg(tbl)
  if curPkg.length == 0 or (symTableImportRuleApplies(tbl, curPkg) and not symTableQualifiedRuleLifted(tbl)) {
    return None
  }
  val owners: List[String] = newList()
  owners.add(ownerPkg)
  for q in symTableReexportClosure(tbl, ownerPkg) {
    owners.add(q)
  }
  val cands = symTableTryFindAllNamed(tbl, name)
  for owner in owners {
    var i = cands.count - 1
    while i >= 0 {
      if symbolIsType(cands[i]) and cands[i].originPackage == owner {
        return Some(value = cands[i])
      }
      i = i - 1
    }
  }
  None
}

// Whether a qualified type reference `Owner.Name` may resolve to `sym`: the
// qualifier must name the type's own package, or a package that re-exports it
// through its imports (the kernel/host idiom).  A host-namespace qualifier on
// an extern type (`System.Text.StringBuilder`) names no Lyric package and is
// accepted, as is an import alias in a dependency's own signatures.  Anything
// else is the wrong type, picked only because its last segment matches, so it
// is reported instead (docs/70 §4.3).
func qualifiedTypeOwnerAccepts(tbl: in SymbolTable, ownerPkg: in String, sym: in Symbol): Bool {
  if sym.originPackage.length == 0 or sym.originPackage == ownerPkg {
    return true
  }
  if symTablePackageHasAnySymbol(tbl, ownerPkg) {
    return false
  }
  match sym.kind {
    case DKExternType(_, _) -> true
    case _ -> {
      // A dependency's own signatures are resolved before its aliases are
      // rewritten (only the file being checked goes through the alias
      // rewriter), so there an owner that is no package is one of its import
      // aliases; the dependency's own build checked what it names.
      val curPkg = symTableScopePkg(tbl)
      curPkg.length > 0 and not symTableImportRuleApplies(tbl, curPkg)
    }
  }
}

// #1484: enforce visibility at use sites.  A reference to an *imported*
// (cross-package) symbol is rejected (T0097) only when the symbol is
// package-private (no modifier) — per language reference §3.1, `pub` and
// `internal` are both visible across packages within a project, while an
// unmarked declaration is visible only inside its own package.  The
// cross-*project* hiding of `internal` is enforced at the link/restore layer
// (only `pub` symbols are published in a package's external contract), so it is
// out of scope here.  Same-package references (`isImported = false`) are
// unaffected — a package is checked as one unit, so every sibling-file symbol
// is in-package.  (The `V0007`/`V0008` codes suggested in #1484 are already
// owned by the verifier; visibility uses the type-checker code T0097.)
func checkImportedVisibility(tbl: in SymbolTable, sym: in Symbol, span: in Span, diag: in List[Diagnostic]): Unit {
  // A reference resolved while checking the declaring package's own items
  // (its signatures and impls, which are registered before any body is
  // checked) is not a cross-package reference.
  val scopePkg = symTableScopePkg(tbl)
  if scopePkg.length > 0 and sym.originPackage == scopePkg {
    return
  }
  if sym.isImported {
    // Extern types / extern packages are host-binding (FFI boundary)
    // declarations: the pub/internal/package-private tiers do not apply to
    // them.  Collection types such as `List`/`Map` are `extern type` aliases
    // (no `pub` modifier) yet are referenced directly across every package, so
    // they must not be flagged.  Their cross-package accessibility is governed
    // by the kernel-boundary convention, not the visibility check.
    val isExternBinding = match sym.kind { case DKExternType(_, _) -> true; case DKExtern(_) -> true; case _ -> false }
    if not isExternBinding {
      match sym.visibility {
        case Some(_) -> {
        }
        // pub or internal — visible cross-package in a project
        case None -> diag.add(
          errorDiagnostic(
            "T0097",
            "'" + sym.name + "' is package-private and cannot be referenced from " +
              "another package (mark it `pub` or `internal`)",
            span
          )
        )
      }
    }
  }
}

func joinPackageNames(pkgs: in List[String]): String {
  var result = ""
  var i = 0
  while i < pkgs.count {
    if i > 0 {
      result = result + ", "
    }
    result = result + "'" + pkgs[i] + "'"
    i = i + 1
  }
  result
}

// #6287 (bare-name ambiguity): a bare reference to `name` that resolves
// against two or more distinct imported packages' `pub`/`internal`
// declarations is genuinely ambiguous — silently picking the last-registered
// one hid a real collision (the issue's headline symptom). Call at every
// authoritative bare-name resolution site (never from an internal helper
// that merely probes whether a name exists, to avoid double-emitting the
// same diagnostic for one source reference). Returns `true` (and emits
// T0123) when ambiguous, so the caller can short-circuit to `TyError`/`None`
// instead of also reporting a misleading downstream error against whichever
// candidate it would otherwise have picked.
pub func checkBareNameAmbiguity(tbl: in SymbolTable, diag: in List[Diagnostic], name: in String, span: in Span): Bool {
  val pkgs = symTableAmbiguousImportPackages(tbl, name)
  if pkgs.count >= 2 {
    diag.add(
      errorDiagnostic(
        "T0123",
        "'" + name + "' is ambiguous: it is declared by " + joinPackageNames(pkgs) +
          (
            if not symTableFileImportsAll(tbl, pkgs, span) {
              ", imported by the files of this package (a bare name means one declaration in every file of a package until #8690)"
            } else if symTableIsDirectImport(tbl, pkgs[0]) {
              ", all imported here"
            } else {
              ", all reached through this file's imports"
            }
          ) +
          " — qualify the reference (e.g. '" +
          pkgs[0] +
          "." +
          name +
          "')",
        span
      )
    )
    true
  } else {
    false
  }
}
