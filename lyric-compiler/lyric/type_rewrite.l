//! lyric/type_rewrite.l — Lyric.TypeRewrite: a whole-file rewrite of the type
//! expressions of an AST, and of the constructions and case patterns that
//! name them.
//!
//! `TypeRewrite` says what to rewrite:
//!   - `aliases`: each named alias is replaced by its target, transitively
//!     (`Lyric.TypeAliasResolve`);
//!   - `arraysAsLists`: on a backend whose arrays are lists, `array[N, T]` is
//!     `List[T]` and `buffer[T]` its handle over one (D167, D185);
//!     `primitiveArrays` keeps an array of primitives an array (#8041);
//!   - `arrayLens`: the length the checker resolved for an `array[N, T]`,
//!     keyed by the type expression's `recordCopySiteKey` (D167);
//!   - `valueRecords`: an instance of a value-generic record or union names
//!     its specialisation, or loses its value arguments where the target
//!     erases them (D169, D173).
//!
//! Not rewritten: `alias` declarations themselves, a generic parameter's own
//! name (it shadows an outer alias), `extern` boundaries, `where` bounds and a
//! value parameter's constraint (checker-only surfaces), and an aspect's
//! `matches:`/`wraps:`/`inside:`/`from` predicates, which name no type.
//! Contract clauses are rewritten: they lower into runtime asserts.
package Lyric.TypeRewrite

import Std.Core
import Std.Collections
import Lyric.Parser
import Lyric.Lexer.{IntSuffix, Span}

/// One specialisation a rewrite named: the value-generic record `recordName`
/// at `lengths`.
pub record ValueRecordUse {
  recordName: String
  lengths: List[Int]
  /// The first reference that named it.
  span: Span
}

/// The value-generic records and unions of a rewrite (D169).
pub record ValueRecordTable {
  /// Each record's generic parameters by position: `true` for a value parameter.
  params: Map[String, List[Bool]]
  /// The length a constant argument folds to, by its `recordCopySiteKey`.
  constArgs: Map[String, Int]
  /// The target erases value parameters (D173): an instance becomes the
  /// record over its type arguments only, with no specialisation.  The
  /// records may be another package's, so a qualified head matches by its
  /// last segment.
  erase: Bool
  /// Out: each specialisation named, by its `valueRecordSpecName`.
  uses: Map[String, ValueRecordUse]
}

pub record TypeRewrite {
  aliases: Map[String, TypeExpr]
  arraysAsLists: Bool
  primitiveArrays: Bool
  arrayLens: Map[String, Int]
  valueRecords: ValueRecordTable
}

pub func emptyValueRecordTable(): ValueRecordTable {
  ValueRecordTable(params = newMap(), constArgs = newMap(), erase = false, uses = newMap())
}

pub func aliasRewrite(aliases: in Map[String, TypeExpr]): TypeRewrite {
  TypeRewrite(
    aliases = aliases,
    arraysAsLists = false,
    primitiveArrays = false,
    arrayLens = newMap(),
    valueRecords = emptyValueRecordTable()
  )
}

pub func arraysAsListsRewrite(primitiveArrays: in Bool): TypeRewrite {
  TypeRewrite(
    aliases = newMap(),
    arraysAsLists = true,
    primitiveArrays = primitiveArrays,
    arrayLens = newMap(),
    valueRecords = emptyValueRecordTable()
  )
}

pub func arrayLenRewrite(lens: in Map[String, Int]): TypeRewrite {
  TypeRewrite(
    aliases = newMap(),
    arraysAsLists = false,
    primitiveArrays = false,
    arrayLens = lens,
    valueRecords = emptyValueRecordTable()
  )
}

pub func valueRecordRewrite(table: in ValueRecordTable): TypeRewrite {
  TypeRewrite(
    aliases = newMap(),
    arraysAsLists = false,
    primitiveArrays = false,
    arrayLens = newMap(),
    valueRecords = table
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §1. Small helpers.
// ─────────────────────────────────────────────────────────────────────────────
func unionNames(a: in List[String], b: in List[String]): List[String] {
  val merged: List[String] = newList()
  var i = 0
  while i < a.count {
    merged.add(a[i])
    i = i + 1
  }
  var j = 0
  while j < b.count {
    if not listContains(merged, b[j]) {
      merged.add(b[j])
    }
    j = j + 1
  }
  merged
}

func genericParamNamesOf(generics: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match generics {
    case Some(gp) -> {
      var i = 0
      while i < gp.params.count {
        match gp.params[i] {
          case GPType(name, _) -> names.add(name)
          case GPValue(name, _, _) -> names.add(name)
        }
        i = i + 1
      }
    }
    case None -> {
    }
  }
  names
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. TypeExpr / TypeArg resolution.
// ─────────────────────────────────────────────────────────────────────────────
// A value-generic record's instance whose lengths are all known (D169), as
// a reference to its specialisation, which is recorded in
// `rw.valueRecords.uses`.  `args` are the rewritten arguments and `origArgs`
// the written ones, whose spans key a constant's length.
func valueRecordRef(
  rw: in TypeRewrite, head: in ModulePath, args: in List[TypeArg], origArgs: in List[TypeArg]
): Option[TypeExprKind] {
  if rw.valueRecords.erase {
    return erasedValueRecordRef(rw, head, args)
  }
  if head.segments.count != 1 {
    return None
  }
  val name = head.segments[0]
  val isValue = match mapGet(rw.valueRecords.params, name) { case Some(ps) -> ps; case None -> return None }
  if isValue.count != args.count {
    return None
  }
  val lengths: List[Int] = newList()
  val typeArgs: List[TypeArg] = newList()
  var i = 0
  while i < args.count {
    if isValue[i] {
      match valueArgLength(rw, args[i], origArgs[i]) {
        case Some(n) -> lengths.add(n)
        case None -> return None
      }
    } else {
      typeArgs.add(args[i])
    }
    i = i + 1
  }
  val spec = noteValueRecordUse(rw, name, lengths, head.span)
  val segs: List[String] = newList()
  segs.add(spec)
  val path = ModulePath(segments = segs, span = head.span)
  if typeArgs.count == 0 {
    Some(value = TRef(path = path))
  } else {
    Some(value = TGenericApp(head = path, args = typeArgs))
  }
}

// The type arguments of `args` that fill a type parameter, `isValue` marking
// the value parameters' positions.
func typeArgsOnly(isValue: in List[Bool], args: in List[TypeArg]): List[TypeArg] {
  val typeArgs: List[TypeArg] = newList()
  var i = 0
  while i < args.count {
    if not isValue[i] {
      typeArgs.add(args[i])
    }
    i = i + 1
  }
  typeArgs
}

// A value-generic record's instance with its value arguments dropped, on a
// target that erases them (D173): `Ints[3]` is `Ints`, `FixedVec[T, 3]` is
// `FixedVec[T]`.
func erasedValueRecordRef(rw: in TypeRewrite, head: in ModulePath, args: in List[TypeArg]): Option[TypeExprKind] {
  if head.segments.count == 0 {
    return None
  }
  val isValue = match mapGet(rw.valueRecords.params, head.segments[head.segments.count - 1]) {
    case Some(ps) -> ps
    case None -> return None
  }
  if isValue.count != args.count {
    return None
  }
  val typeArgs = typeArgsOnly(isValue, args)
  if typeArgs.count == 0 {
    Some(value = TRef(path = head))
  } else {
    Some(value = TGenericApp(head = head, args = typeArgs))
  }
}

// A construction the middle end marked with its instance's lengths
// (`FixedVec[3](...)`), as a construction of the specialisation (D169).  A
// union case is marked through its union (`Shape.Poly[3](...)` is
// `Shape__V3.Poly(...)`, #8149).
func valueRecordCtor(rw: in TypeRewrite, fn: in Expr, args: in List[TypeArg]): Option[ExprKind] {
  if rw.valueRecords.erase {
    return erasedValueRecordCtor(rw, fn, args)
  }
  val fnPath = match fn.kind {
    case EPath(p) -> if p.segments.count == 1 or p.segments.count == 2 { p } else { return None }
    case _ -> return None
  }
  val name = fnPath.segments[0]
  val fnSpan = fnPath.span
  if not rw.valueRecords.params.containsKey(name) {
    return None
  }
  val lengths: List[Int] = newList()
  for a in args {
    match valueArgLength(rw, a, a) {
      case Some(n) -> lengths.add(n)
      case None -> return None
    }
  }
  val spec = noteValueRecordUse(rw, name, lengths, fnSpan)
  val specSegs: List[String] = newList()
  specSegs.add(spec)
  if fnPath.segments.count == 2 {
    specSegs.add(fnPath.segments[1])
  }
  Some(value = EPath(path = ModulePath(segments = specSegs, span = fnSpan)))
}

// A case pattern qualified by a value-generic union (`Shape.Poly(p)`) where
// each length is its own union (`Shape__V3`): the case alone, which the
// scrutinee's type resolves (#8149).
func valueUnionPatternHead(rw: in TypeRewrite, head: in ModulePath): ModulePath {
  if rw.valueRecords.erase or head.segments.count < 2 {
    return head
  }
  if not rw.valueRecords.params.containsKey(head.segments[head.segments.count - 2]) {
    return head
  }
  val segs: List[String] = newList()
  segs.add(head.segments[head.segments.count - 1])
  ModulePath(segments = segs, span = head.span)
}

// A construction of a value-generic record on a target that erases value
// parameters (D173): the middle end's length marks (`Ints[3](...)`) are
// dropped, and type arguments written with the lengths are kept.
func erasedValueRecordCtor(rw: in TypeRewrite, fn: in Expr, args: in List[TypeArg]): Option[ExprKind] {
  val p = match fn.kind { case EPath(fp) -> fp; case _ -> return None }
  if p.segments.count == 0 {
    return None
  }
  val isValue = match mapGet(rw.valueRecords.params, p.segments[p.segments.count - 1]) {
    case Some(ps) -> ps
    case None -> return None
  }
  if isValue.count != args.count {
    return Some(value = fn.kind)
  }
  val typeArgs = typeArgsOnly(isValue, args)
  if typeArgs.count == 0 {
    Some(value = fn.kind)
  } else {
    Some(value = ETypeApp(fn = fn, args = typeArgs))
  }
}

func valueArgLength(rw: in TypeRewrite, arg: in TypeArg, orig: in TypeArg): Option[Int] {
  match arg {
    case TAValue(ve) -> match ve.kind {
      case ELiteral(lit) -> match lit {
        case LInt(v, _, _) -> return Some(value = v.toInt())
        case _ -> ()
      }
      case _ -> ()
    }
    case TAType(_) -> ()
  }
  val sp = match orig { case TAType(t) -> t.span; case TAValue(ve) -> ve.span }
  mapGet(rw.valueRecords.constArgs, recordCopySiteKey(sp))
}

func noteValueRecordUse(rw: in TypeRewrite, name: in String, lengths: in List[Int], span: in Span): String {
  val spec = valueRecordSpecName(name, lengths)
  if not rw.valueRecords.uses.containsKey(spec) {
    rw.valueRecords.uses.add(spec, ValueRecordUse(recordName = name, lengths = lengths, span = span))
  }
  spec
}

// `TRef` to an alias recurses into the target, so a chain (`alias A = B;
// alias B = Long`) and an alias nested in the target (`alias Ints =
// List[Meters]`) both bottom out.  `genericNames` are the type parameters in
// scope: they shadow an alias of the same name.  CYCLE GUARD (#6410): the walk
// runs before the type checker on some paths, so a cyclic alias (`alias A = B;
// alias B = A`, `alias A = List[A]`) reaches it before T0017 rejects it; every
// recursive walker threads `depth`, including the path through a value
// expression's own type annotation (#6416), and past the bound the node is
// returned unchanged.  The reference site's span stays on the result.
pub func rewriteTypeExpr(rw: in TypeRewrite, genericNames: in List[String], te: in TypeExpr): TypeExpr {
  rewriteTypeExprAt(rw, genericNames, te, 0)
}

func rewriteTypeExprAt(rw: in TypeRewrite, genericNames: in List[String], te: in TypeExpr, depth: in Int): TypeExpr {
  if depth > 64 {
    return te
  }
  // #6418: `aliasNameOut` captures the alias name the user wrote AT THIS
  // reference site (the outermost hop of a possibly multi-hop chain), for
  // `Lyric.TypeChecker.renderTypeExpr` to render instead of the bare
  // resolved name. Set only by the `TRef` substitution arm below — every
  // other `TypeExprKind` arm (generic-application args, array elements,
  // tuple members, ...) leaves it `None`; a nested alias reference inside
  // one of those composite shapes still gets its OWN display name, because
  // the recursive `rewriteTypeArgAt`/`rewriteTypeExprAt` calls that build
  // those nested `TypeExpr`s run this same function again for each nested
  // node.
  var aliasNameOut: Option[String] = None
  val kind = match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 and not listContains(genericNames, path.segments[0]) {
        match mapGet(rw.aliases, path.segments[0]) {
          case Some(rhs) -> {
            aliasNameOut = Some(value = path.segments[0])
            rewriteTypeExprAt(rw, genericNames, rhs, depth + 1).kind
          }
          case None -> TRef(path = path)
        }
      } else {
        TRef(path = path)
      }
    }
    case TGenericApp(head, args) -> {
      val args2: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        args2.add(rewriteTypeArgAt(rw, genericNames, args[i], depth + 1))
        i = i + 1
      }
      // A single-segment alias in HEAD position (`alias M = SomeMap` used as
      // `M[K, V]`) substitutes only when the alias bottoms out in a plain
      // `TRef` — any other resolved shape can't be expressed as a
      // `ModulePath` head and is left unresolved (parameterized aliases are
      // never registered at all; see the collector's guard).
      val head2 = if head.segments.count == 1 and not listContains(genericNames, head.segments[0]) {
        match mapGet(rw.aliases, head.segments[0]) {
          case Some(rhs) -> {
            match rewriteTypeExprAt(rw, genericNames, rhs, depth + 1).kind {
              case TRef(rp) -> rp
              case _ -> head
            }
          }
          case None -> head
        }
      } else {
        head
      }
      // `buffer[T]` on a backend whose buffer is a `List[T]` (D185).
      val isBuffer = head2.segments.count == 1 and head2.segments[0] == "buffer" and args2.count == 1
      if isBuffer and rw.arraysAsLists {
        // A handle over its storage (`Lyric.ContractElaborator`'s buffer
        // handle): the storage is `List[T]`, the handle a `List` of it.
        val lsegs: List[String] = newList()
        lsegs.add("List")
        val storage = TypeExpr(
          kind = TGenericApp(head = ModulePath(segments = lsegs, span = head2.span), args = args2),
          span = te.span
        )
        val hargs: List[TypeArg] = newList()
        hargs.add(TAType(ty = storage))
        TGenericApp(head = ModulePath(segments = lsegs, span = head2.span), args = hargs)
      } else {
        match valueRecordRef(rw, head2, args2, args) {
          case Some(k) -> k
          case None -> TGenericApp(head = head2, args = args2)
        }
      }
    }
    case TArray(size, element) -> {
      val element2 = rewriteTypeExprAt(rw, genericNames, element, depth + 1)
      val keepArray = rw.primitiveArrays and primitiveArrayElement(element2)
      if rw.arraysAsLists and not keepArray {
        // A backend whose `array[N, T]` is a `List[T]` (D167).
        val segs: List[String] = newList()
        segs.add("List")
        val targs: List[TypeArg] = newList()
        targs.add(TAType(ty = element2))
        TGenericApp(head = ModulePath(segments = segs, span = te.span), args = targs)
      } else {
        val resolvedLen = match mapGet(rw.arrayLens, recordCopySiteKey(te.span)) {
          case Some(n) -> TAValue(
            expr = Expr(
              kind = ELiteral(lit = LInt(value = n.toLong(), suffix = I32, raw = "")),
              span = te.span
            )
          )
          case None -> size
        }
        TArray(size = rewriteTypeArgAt(rw, genericNames, resolvedLen, depth + 1), element = element2)
      }
    }
    case TSlice(element) -> TSlice(element = rewriteTypeExprAt(rw, genericNames, element, depth + 1))
    // `TRefined.underlying` is a bare `ModulePath`, not a `TypeExpr` — it
    // can only be replaced in place when the fully-resolved alias target is
    // itself a plain `TRef` (e.g. `alias Meters = Long; type Age = Meters
    // range 0 ..= 150`). Any other resolved shape (generic, tuple, ...)
    // can't be expressed as a `ModulePath`; left untouched in that rare
    // case exactly as before this pass existed.
    case TRefined(underlying, range) -> {
      if underlying.segments.count == 1 and not listContains(genericNames, underlying.segments[0]) {
        match mapGet(rw.aliases, underlying.segments[0]) {
          case Some(rhs) -> {
            val resolved = rewriteTypeExprAt(rw, genericNames, rhs, depth + 1)
            match resolved.kind {
              case TRef(rp) -> TRefined(underlying = rp, range = range)
              case _ -> TRefined(underlying = underlying, range = range)
            }
          }
          case None -> TRefined(underlying = underlying, range = range)
        }
      } else {
        TRefined(underlying = underlying, range = range)
      }
    }
    case TTuple(types) -> {
      val xs: List[TypeExpr] = newList()
      var i = 0
      while i < types.count {
        xs.add(rewriteTypeExprAt(rw, genericNames, types[i], depth + 1))
        i = i + 1
      }
      TTuple(types = xs)
    }
    case TNullable(inner) -> TNullable(inner = rewriteTypeExprAt(rw, genericNames, inner, depth + 1))
    case TFunction(parameters, retTy) -> {
      val ps: List[TypeExpr] = newList()
      var i = 0
      while i < parameters.count {
        ps.add(rewriteTypeExprAt(rw, genericNames, parameters[i], depth + 1))
        i = i + 1
      }
      TFunction(parameters = ps, retTy = rewriteTypeExprAt(rw, genericNames, retTy, depth + 1))
    }
    case TParen(inner) -> TParen(inner = rewriteTypeExprAt(rw, genericNames, inner, depth + 1))
    case TUnit -> TUnit
    case TSelf -> TSelf
    case TNever -> TNever
    case TError -> TError
  }
  TypeExpr(kind = kind, span = te.span, aliasName = aliasNameOut)
}

// Contract clauses are lowered into REAL runtime asserts by
// `Lyric.ContractElaborator` in `@runtime_checked` modules, so their
// expressions get JVM-compiled like any other code — an alias inside a
// clause (a type-test pattern, an explicit generic instantiation, a
// quantifier binder annotation) must resolve like everywhere else.
func rewriteContracts(
  rw: in TypeRewrite, genericNames: in List[String], cs: in List[ContractClause]
): List[ContractClause] {
  val out2: List[ContractClause] = newList()
  var i = 0
  while i < cs.count {
    val resolved = match cs[i] {
      case CCRequires(e, sp) -> CCRequires(expr = rewriteExpr(rw, genericNames, e), span = sp)
      case CCEnsures(e, sp) -> CCEnsures(expr = rewriteExpr(rw, genericNames, e), span = sp)
      case CCWhen(e, sp) -> CCWhen(expr = rewriteExpr(rw, genericNames, e), span = sp)
      case CCDecreases(e, sp) -> CCDecreases(expr = rewriteExpr(rw, genericNames, e), span = sp)
      case CCRaises(types, sp) -> {
        val ts: List[TypeExpr] = newList()
        var ti = 0
        while ti < types.count {
          ts.add(rewriteTypeExpr(rw, genericNames, types[ti]))
          ti = ti + 1
        }
        CCRaises(types = ts, span = sp)
      }
    }
    out2.add(resolved)
    i = i + 1
  }
  out2
}

func rewriteOptType(rw: in TypeRewrite, genericNames: in List[String], oty: in Option[TypeExpr]): Option[TypeExpr] {
  rewriteOptTypeAt(rw, genericNames, oty, 0)
}

func rewriteOptTypeAt(
  rw: in TypeRewrite, genericNames: in List[String], oty: in Option[TypeExpr], depth: in Int
): Option[TypeExpr] {
  match oty {
    case Some(te) -> Some(value = rewriteTypeExprAt(rw, genericNames, te, depth))
    case None -> oty
  }
}

func rewriteTypeArg(rw: in TypeRewrite, genericNames: in List[String], a: in TypeArg): TypeArg {
  rewriteTypeArgAt(rw, genericNames, a, 0)
}

// #6416: `TAValue`'s expr can itself carry a `TypeExpr` arbitrarily far below
// (a lambda param annotation, a nested `array[...]` size, a `match`
// type-test pattern), and the whole point of `rewriteExpr` re-entering the
// type family here is that a cycle CAN be routed through it (`alias A =
// array[0.f((x: A) -> x), Int]`). `rewriteExprAt` (below) threads `depth`
// through the entire expr/pattern/statement/block walk for exactly this
// reason — passing it through here instead of the depth-0 `rewriteExpr`
// wrapper is what makes the depth-64 bound in `rewriteTypeExprAt` actually
// see every hop of such a cycle instead of restarting at 0 on each re-entry.
func rewriteTypeArgAt(rw: in TypeRewrite, genericNames: in List[String], a: in TypeArg, depth: in Int): TypeArg {
  match a {
    case TAType(ty) -> TAType(ty = rewriteTypeExprAt(rw, genericNames, ty, depth))
    case TAValue(e) -> TAValue(expr = rewriteExprAt(rw, genericNames, e, depth))
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Pattern resolution (only `PTypeTest` carries a literal `TypeExpr`;
// the rest is a structural walk to reach any nested occurrence). Depth is
// threaded (not reset) so a `TypeExpr` reached from inside a `TAValue`
// expr (via `rewriteExprAt`) keeps counting against the SAME cycle-guard
// bound instead of restarting at 0 — see `rewriteTypeArgAt`'s doc comment.
// ─────────────────────────────────────────────────────────────────────────────
func rewritePattern(rw: in TypeRewrite, genericNames: in List[String], p: in Pattern): Pattern {
  rewritePatternAt(rw, genericNames, p, 0)
}

func rewritePatternAt(rw: in TypeRewrite, genericNames: in List[String], p: in Pattern, depth: in Int): Pattern {
  val kind = match p.kind {
    case PConstructor(head, args) -> {
      val ps: List[Pattern] = newList()
      var i = 0
      while i < args.count {
        ps.add(rewritePatternAt(rw, genericNames, args[i], depth))
        i = i + 1
      }
      PConstructor(head = valueUnionPatternHead(rw, head), args = ps)
    }
    case PRecord(head, fields, ignoreRest) -> {
      val fs: List[RecordPatternField] = newList()
      var i = 0
      while i < fields.count {
        fs.add(
          match fields[i] {
            case RPFNamed(name, pattern, span) -> RPFNamed(
              name = name,
              pattern = rewritePatternAt(rw, genericNames, pattern, depth),
              span = span
            )
            case RPFShort(name, span) -> RPFShort(name = name, span = span)
          }
        )
        i = i + 1
      }
      PRecord(head = valueUnionPatternHead(rw, head), fields = fs, ignoreRest = ignoreRest)
    }
    case PTuple(patterns) -> {
      val ps: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        ps.add(rewritePatternAt(rw, genericNames, patterns[i], depth))
        i = i + 1
      }
      PTuple(patterns = ps)
    }
    case PParen(inner) -> PParen(inner = rewritePatternAt(rw, genericNames, inner, depth))
    case PTypeTest(inner, ty) -> PTypeTest(
      inner = rewritePatternAt(rw, genericNames, inner, depth),
      ty = rewriteTypeExprAt(rw, genericNames, ty, depth)
    )
    case POr(patterns) -> {
      val ps: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        ps.add(rewritePatternAt(rw, genericNames, patterns[i], depth))
        i = i + 1
      }
      POr(patterns = ps)
    }
    case PBinding(name, inner) -> {
      val inner2 = match inner {
        case Some(p2) -> Some(value = rewritePatternAt(rw, genericNames, p2, depth))
        case None -> inner
      }
      PBinding(name = name, inner = inner2)
    }
    case PRange(lo, inclusive, hi, bareDotDot) -> PRange(
      lo = rewriteExprAt(rw, genericNames, lo, depth),
      inclusive = inclusive,
      hi = rewriteExprAt(rw, genericNames, hi, depth),
      bareDotDot = bareDotDot
    )
    case PWildcard -> PWildcard
    case PLiteral(lit) -> PLiteral(lit = lit)
    case PConstRef(name) -> PConstRef(name = name)
    case PError -> PError
  }
  Pattern(kind = kind, span = p.span)
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Block / Statement / Expr resolution — structural walk to reach every
// local `val`/`var`/`let` annotation, lambda param annotation, explicit
// type-application arg, and type-test pattern nested inside a function body.
// `genericNames` never changes within a body (Lyric has no generic lambdas),
// so it is threaded unchanged all the way down. `depth` is threaded the same
// way as `genericNames` (unchanged through pure expr/stmt/block structure);
// it only matters at the points that re-enter `rewriteTypeExprAt`/
// `rewriteTypeArgAt`, which is why the public 3-arg wrappers (used by every
// OTHER caller in this file — item/field/param entry points, which are each
// a fresh top-level resolution, same as before this fix) start at depth 0.
// ─────────────────────────────────────────────────────────────────────────────
func rewriteBlock(rw: in TypeRewrite, genericNames: in List[String], b: in Block): Block {
  rewriteBlockAt(rw, genericNames, b, 0)
}

func rewriteBlockAt(rw: in TypeRewrite, genericNames: in List[String], b: in Block, depth: in Int): Block {
  val ss: List[Statement] = newList()
  var i = 0
  while i < b.statements.count {
    ss.add(rewriteStatementAt(rw, genericNames, b.statements[i], depth))
    i = i + 1
  }
  Block(statements = ss, span = b.span)
}

func rewriteLocalBinding(rw: in TypeRewrite, genericNames: in List[String], lb: in LocalBinding): LocalBinding {
  rewriteLocalBindingAt(rw, genericNames, lb, 0)
}

func rewriteLocalBindingAt(
  rw: in TypeRewrite, genericNames: in List[String], lb: in LocalBinding, depth: in Int
): LocalBinding {
  match lb {
    case LBVal(pat, ty, init) -> LBVal(
      pat = rewritePatternAt(rw, genericNames, pat, depth),
      ty = rewriteOptTypeAt(rw, genericNames, ty, depth),
      init = rewriteExprAt(rw, genericNames, init, depth)
    )
    case LBVar(name, ty, init) -> {
      val ni = match init { case Some(e) -> Some(value = rewriteExprAt(rw, genericNames, e, depth)); case None -> None }
      LBVar(name = name, ty = rewriteOptTypeAt(rw, genericNames, ty, depth), init = ni)
    }
    case LBLet(name, ty, init) -> LBLet(
      name = name,
      ty = rewriteOptTypeAt(rw, genericNames, ty, depth),
      init = rewriteExprAt(rw, genericNames, init, depth)
    )
  }
}

func rewriteCatch(rw: in TypeRewrite, genericNames: in List[String], c: in CatchClause): CatchClause {
  rewriteCatchAt(rw, genericNames, c, 0)
}

func rewriteCatchAt(rw: in TypeRewrite, genericNames: in List[String], c: in CatchClause, depth: in Int): CatchClause {
  CatchClause(
    typeName = c.typeName,
    bindName = c.bindName,
    body = rewriteBlockAt(rw, genericNames, c.body, depth),
    span = c.span
  )
}

func rewriteStatement(rw: in TypeRewrite, genericNames: in List[String], stmt: in Statement): Statement {
  rewriteStatementAt(rw, genericNames, stmt, 0)
}

func rewriteStatementAt(rw: in TypeRewrite, genericNames: in List[String], stmt: in Statement, depth: in Int): Statement {
  val k = match stmt.kind {
    case SLocal(binding) -> SLocal(binding = rewriteLocalBindingAt(rw, genericNames, binding, depth))
    case SAssign(target, op, value) -> SAssign(
      target = rewriteExprAt(rw, genericNames, target, depth),
      op = op,
      value = rewriteExprAt(rw, genericNames, value, depth)
    )
    case SReturn(value) -> {
      match value {
        case Some(e) -> SReturn(value = Some(value = rewriteExprAt(rw, genericNames, e, depth)))
        case None -> SReturn(value = None)
      }
    }
    case SBreak(label) -> SBreak(label = label)
    case SContinue(label) -> SContinue(label = label)
    case SThrow(expr) -> SThrow(expr = rewriteExprAt(rw, genericNames, expr, depth))
    case STry(body, catches, finally_) -> {
      val newCatches: List[CatchClause] = newList()
      var i = 0
      while i < catches.count {
        newCatches.add(rewriteCatchAt(rw, genericNames, catches[i], depth))
        i = i + 1
      }
      val newFin = match finally_ {
        case Some(b) -> Some(value = rewriteBlockAt(rw, genericNames, b, depth))
        case None -> None
      }
      STry(body = rewriteBlockAt(rw, genericNames, body, depth), catches = newCatches, finally_ = newFin)
    }
    case SDefer(body) -> SDefer(body = rewriteBlockAt(rw, genericNames, body, depth))
    case SScope(binding, body) -> SScope(
      binding = binding,
      body = rewriteBlockAt(rw, genericNames, body, depth)
    )
    case SFor(label, pat, iter, body) -> SFor(
      label = label,
      pat = rewritePatternAt(rw, genericNames, pat, depth),
      iter = rewriteExprAt(rw, genericNames, iter, depth),
      body = rewriteBlockAt(rw, genericNames, body, depth)
    )
    case SWhile(label, cond, body) -> SWhile(
      label = label,
      cond = rewriteExprAt(rw, genericNames, cond, depth),
      body = rewriteBlockAt(rw, genericNames, body, depth)
    )
    case SLoop(label, body) -> SLoop(label = label, body = rewriteBlockAt(rw, genericNames, body, depth))
    case SInvariant(expr) -> SInvariant(expr = rewriteExprAt(rw, genericNames, expr, depth))
    case SExpr(expr) -> SExpr(expr = rewriteExprAt(rw, genericNames, expr, depth))
    case SRule(lhs, rhs) -> SRule(
      lhs = rewriteExprAt(rw, genericNames, lhs, depth),
      rhs = rewriteExprAt(rw, genericNames, rhs, depth)
    )
    case SItem(item) -> SItem(item = rewriteItem(rw, item))
  }
  Statement(kind = k, span = stmt.span)
}

func rewriteExprOrBlock(rw: in TypeRewrite, genericNames: in List[String], eob: in ExprOrBlock): ExprOrBlock {
  rewriteExprOrBlockAt(rw, genericNames, eob, 0)
}

func rewriteExprOrBlockAt(
  rw: in TypeRewrite, genericNames: in List[String], eob: in ExprOrBlock, depth: in Int
): ExprOrBlock {
  match eob {
    case EOBExpr(e) -> EOBExpr(expr = rewriteExprAt(rw, genericNames, e, depth))
    case EOBBlock(b) -> EOBBlock(block = rewriteBlockAt(rw, genericNames, b, depth))
  }
}

func rewriteExpr(rw: in TypeRewrite, genericNames: in List[String], expr: in Expr): Expr {
  rewriteExprAt(rw, genericNames, expr, 0)
}

// An index of `f[Count](...)`, the surface spelling of an explicit type
// application, that names a type alias: the alias's target path, so the
// middle end's specialisation key is built from the real type (#8562).  Any
// other index (a value, or a name that is no alias) is resolved as an ordinary
// expression.
func rewriteIndexAt(rw: in TypeRewrite, genericNames: in List[String], idx: in Expr, depth: in Int): Expr {
  match idx.kind {
    case EPath(p) -> {
      if p.segments.count == 1 and rw.aliases.containsKey(p.segments[0]) and not genericNames.contains(p.segments[0]) {
        val resolved = rewriteTypeExprAt(rw, genericNames, TypeExpr(kind = TRef(path = p), span = idx.span), depth)
        match resolved.kind {
          case TRef(rp) -> return Expr(kind = EPath(path = rp), span = idx.span)
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  rewriteExprAt(rw, genericNames, idx, depth)
}

func rewriteExprAt(rw: in TypeRewrite, genericNames: in List[String], expr: in Expr, depth: in Int): Expr {
  val k = match expr.kind {
    case EParen(inner) -> EParen(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case ETuple(es) -> {
      val ne: List[Expr] = newList()
      var i = 0
      while i < es.count {
        ne.add(rewriteExprAt(rw, genericNames, es[i], depth))
        i = i + 1
      }
      ETuple(exprs = ne)
    }
    case EList(es) -> {
      val ne: List[Expr] = newList()
      var i = 0
      while i < es.count {
        ne.add(rewriteExprAt(rw, genericNames, es[i], depth))
        i = i + 1
      }
      EList(exprs = ne)
    }
    case EIf(cond, thenBranch, elseBranch, thenForm) -> {
      val ne = match elseBranch {
        case Some(eb) -> Some(value = rewriteExprOrBlockAt(rw, genericNames, eb, depth))
        case None -> None
      }
      EIf(
        cond = rewriteExprAt(rw, genericNames, cond, depth),
        thenBranch = rewriteExprOrBlockAt(rw, genericNames, thenBranch, depth),
        elseBranch = ne,
        thenForm = thenForm
      )
    }
    case EMatch(scrutinee, arms) -> {
      val na: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        val ng = match arm.guard {
          case Some(g) -> Some(value = rewriteExprAt(rw, genericNames, g, depth))
          case None -> None
        }
        na.add(
          MatchArm(
            pattern = rewritePatternAt(rw, genericNames, arm.pattern, depth),
            guard = ng,
            body = rewriteExprOrBlockAt(rw, genericNames, arm.body, depth),
            span = arm.span
          )
        )
        i = i + 1
      }
      EMatch(scrutinee = rewriteExprAt(rw, genericNames, scrutinee, depth), arms = na)
    }
    case EAwait(inner) -> EAwait(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case EYield(inner) -> EYield(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case ESpawn(inner) -> ESpawn(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case ETry(inner) -> ETry(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case EOld(inner) -> EOld(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case ELambda(lambdaParams, body) -> {
      val nps: List[LambdaParam] = newList()
      var i = 0
      while i < lambdaParams.count {
        val lp = lambdaParams[i]
        nps.add(LambdaParam(name = lp.name, ty = rewriteOptTypeAt(rw, genericNames, lp.ty, depth), span = lp.span))
        i = i + 1
      }
      ELambda(lambdaParams = nps, body = rewriteBlockAt(rw, genericNames, body, depth))
    }
    case ECall(fn, args) -> {
      val na: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(e) -> na.add(CAPositional(expr = rewriteExprAt(rw, genericNames, e, depth)))
          case CANamed(n, e, span) -> na.add(
            CANamed(name = n, value = rewriteExprAt(rw, genericNames, e, depth), span = span)
          )
        }
        i = i + 1
      }
      ECall(fn = rewriteExprAt(rw, genericNames, fn, depth), args = na)
    }
    case ETypeApp(fn, args) -> {
      val na: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        na.add(rewriteTypeArgAt(rw, genericNames, args[i], depth))
        i = i + 1
      }
      match valueRecordCtor(rw, fn, na) {
        case Some(k) -> k
        case None -> ETypeApp(fn = rewriteExprAt(rw, genericNames, fn, depth), args = na)
      }
    }
    case EIndex(receiver, indices) -> {
      val ni: List[Expr] = newList()
      var i = 0
      while i < indices.count {
        ni.add(rewriteIndexAt(rw, genericNames, indices[i], depth))
        i = i + 1
      }
      EIndex(receiver = rewriteExprAt(rw, genericNames, receiver, depth), indices = ni)
    }
    case EMember(receiver, memberName) -> EMember(
      receiver = rewriteExprAt(rw, genericNames, receiver, depth),
      memberName = memberName
    )
    case EPropagate(inner) -> EPropagate(inner = rewriteExprAt(rw, genericNames, inner, depth))
    case EPrefix(op, operand) -> EPrefix(op = op, operand = rewriteExprAt(rw, genericNames, operand, depth))
    case EBinop(op, lhs, rhs) -> EBinop(
      op = op,
      lhs = rewriteExprAt(rw, genericNames, lhs, depth),
      rhs = rewriteExprAt(rw, genericNames, rhs, depth)
    )
    case ERange(bound) -> {
      val nb = match bound {
        case RBClosed(lo, hi) -> RBClosed(
          lo = rewriteExprAt(rw, genericNames, lo, depth),
          hi = rewriteExprAt(rw, genericNames, hi, depth)
        )
        case RBHalfOpen(lo, hi, bareDotDot) -> RBHalfOpen(
          lo = rewriteExprAt(rw, genericNames, lo, depth),
          hi = rewriteExprAt(rw, genericNames, hi, depth),
          bareDotDot = bareDotDot
        )
        case RBLowerOpen(hi) -> RBLowerOpen(hi = rewriteExprAt(rw, genericNames, hi, depth))
        case RBUpperOpen(lo) -> RBUpperOpen(lo = rewriteExprAt(rw, genericNames, lo, depth))
      }
      ERange(bound = nb)
    }
    case EAssign(target, op, value) -> EAssign(
      target = rewriteExprAt(rw, genericNames, target, depth),
      op = op,
      value = rewriteExprAt(rw, genericNames, value, depth)
    )
    case EBlock(block) -> EBlock(block = rewriteBlockAt(rw, genericNames, block, depth))
    case EUnsafe(block) -> EUnsafe(block = rewriteBlockAt(rw, genericNames, block, depth))
    case EInterpolated(segments) -> {
      val ns: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segments.count {
        match segments[i] {
          case ISText(text, span) -> ns.add(ISText(text = text, span = span))
          case ISExpr(e) -> ns.add(ISExpr(expr = rewriteExprAt(rw, genericNames, e, depth)))
        }
        i = i + 1
      }
      EInterpolated(segments = ns)
    }
    // Remaining ExprKind variants (ELiteral, EPath, ESelf, EResult, ...)
    // carry no TypeExpr and no nested Block/Expr — pass through unchanged.
    case EForall(binders, whereExpr, body, bf) -> {
      val bs: List[PropertyBinder] = newList()
      var bi = 0
      while bi < binders.count {
        bs.add(
          PropertyBinder(
            name = binders[bi].name,
            ty = rewriteTypeExprAt(rw, genericNames, binders[bi].ty, depth),
            span = binders[bi].span
          )
        )
        bi = bi + 1
      }
      val w2 = match whereExpr {
        case Some(w) -> Some(value = rewriteExprAt(rw, genericNames, w, depth))
        case None -> None
      }
      EForall(binders = bs, whereExpr = w2, body = rewriteExprAt(rw, genericNames, body, depth), bodyForm = bf)
    }
    case EExists(binders, whereExpr, body, bf) -> {
      val bs: List[PropertyBinder] = newList()
      var bi = 0
      while bi < binders.count {
        bs.add(
          PropertyBinder(
            name = binders[bi].name,
            ty = rewriteTypeExprAt(rw, genericNames, binders[bi].ty, depth),
            span = binders[bi].span
          )
        )
        bi = bi + 1
      }
      val w2 = match whereExpr {
        case Some(w) -> Some(value = rewriteExprAt(rw, genericNames, w, depth))
        case None -> None
      }
      EExists(binders = bs, whereExpr = w2, body = rewriteExprAt(rw, genericNames, body, depth), bodyForm = bf)
    }
    case _ -> expr.kind
  }
  Expr(kind = k, span = expr.span)
}

func rewriteFunctionBody(rw: in TypeRewrite, genericNames: in List[String], b: in FunctionBody): FunctionBody {
  match b {
    case FBExpr(e) -> FBExpr(expr = rewriteExpr(rw, genericNames, e))
    case FBBlock(block) -> FBBlock(block = rewriteBlock(rw, genericNames, block))
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Item-level resolution.
// ─────────────────────────────────────────────────────────────────────────────
func rewriteParam(rw: in TypeRewrite, genericNames: in List[String], p: in Param): Param {
  val d = match p.dflt { case Some(e) -> Some(value = rewriteExpr(rw, genericNames, e)); case None -> p.dflt }
  Param(
    mode = p.mode,
    modeExplicit = p.modeExplicit,
    name = p.name,
    ty = rewriteTypeExpr(rw, genericNames, p.ty),
    dflt = d,
    annotations = p.annotations,
    span = p.span
  )
}

func rewriteParams(rw: in TypeRewrite, genericNames: in List[String], params: in List[Param]): List[Param] {
  val ps: List[Param] = newList()
  var i = 0
  while i < params.count {
    ps.add(rewriteParam(rw, genericNames, params[i]))
    i = i + 1
  }
  ps
}

func rewriteFieldDecl(rw: in TypeRewrite, genericNames: in List[String], f: in FieldDecl): FieldDecl {
  val d = match f.dflt { case Some(e) -> Some(value = rewriteExpr(rw, genericNames, e)); case None -> f.dflt }
  FieldDecl(
    docComments = f.docComments,
    annotations = f.annotations,
    visibility = f.visibility,
    isMutable = f.isMutable,
    name = f.name,
    ty = rewriteTypeExpr(rw, genericNames, f.ty),
    dflt = d,
    span = f.span,
    trailingAnnotationCount = f.trailingAnnotationCount
  )
}

// A top-level `FunctionDecl`'s own generics are its scope; a MEMBER
// function's scope is its own generics unioned with the enclosing
// type's (`outerGenerics`) — a record/protected/interface/impl method may
// reference the enclosing declaration's type parameters.
func rewriteFunctionDecl(rw: in TypeRewrite, outerGenerics: in List[String], fn: in FunctionDecl): FunctionDecl {
  val ownGenerics = genericParamNamesOf(fn.generics)
  val fnScope = unionNames(outerGenerics, ownGenerics)
  val ret = rewriteOptType(rw, fnScope, fn.ret)
  val body = match fn.body { case Some(b) -> Some(value = rewriteFunctionBody(rw, fnScope, b)); case None -> fn.body }
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = rewriteParams(rw, fnScope, fn.params),
    ret = ret,
    whereClause = fn.whereClause,
    contracts = rewriteContracts(rw, fnScope, fn.contracts),
    body = body,
    span = fn.span
  )
}

func rewriteEntryDecl(rw: in TypeRewrite, outerGenerics: in List[String], ed: in EntryDecl): EntryDecl {
  EntryDecl(
    docComments = ed.docComments,
    annotations = ed.annotations,
    visibility = ed.visibility,
    name = ed.name,
    params = rewriteParams(rw, outerGenerics, ed.params),
    ret = rewriteOptType(rw, outerGenerics, ed.ret),
    contracts = rewriteContracts(rw, outerGenerics, ed.contracts),
    body = rewriteFunctionBody(rw, outerGenerics, ed.body),
    span = ed.span,
    hasBody = ed.hasBody
  )
}

func rewriteFunctionSig(rw: in TypeRewrite, outerGenerics: in List[String], sig: in FunctionSig): FunctionSig {
  val sigScope = unionNames(outerGenerics, genericParamNamesOf(sig.generics))
  FunctionSig(
    docComments = sig.docComments,
    isAsync = sig.isAsync,
    name = sig.name,
    generics = sig.generics,
    params = rewriteParams(rw, sigScope, sig.params),
    ret = rewriteOptType(rw, sigScope, sig.ret),
    whereClause = sig.whereClause,
    contracts = rewriteContracts(rw, sigScope, sig.contracts),
    span = sig.span,
    annotations = sig.annotations
  )
}

func rewriteRecordDecl(rw: in TypeRewrite, d: in RecordDecl): RecordDecl {
  val ownGenerics = genericParamNamesOf(d.generics)
  val ms: List[RecordMember] = newList()
  var i = 0
  while i < d.members.count {
    ms.add(
      match d.members[i] {
        case RMField(field) -> RMField(field = rewriteFieldDecl(rw, ownGenerics, field))
        case RMInvariant(inv) -> RMInvariant(inv = inv)
        case RMFunc(fn) -> RMFunc(fn = rewriteFunctionDecl(rw, ownGenerics, fn))
      }
    )
    i = i + 1
  }
  RecordDecl(
    name = d.name,
    generics = d.generics,
    whereClause = d.whereClause,
    members = ms,
    span = d.span,
    isForeign = d.isForeign,
    isRef = d.isRef
  )
}

func rewriteUnionField(rw: in TypeRewrite, genericNames: in List[String], f: in UnionField): UnionField {
  match f {
    case UFNamed(name, ty, span) -> UFNamed(name = name, ty = rewriteTypeExpr(rw, genericNames, ty), span = span)
    case UFPos(ty, span) -> UFPos(ty = rewriteTypeExpr(rw, genericNames, ty), span = span)
  }
}

func rewriteUnionDecl(rw: in TypeRewrite, d: in UnionDecl): UnionDecl {
  val ownGenerics = genericParamNamesOf(d.generics)
  val cs: List[UnionCase] = newList()
  var i = 0
  while i < d.cases.count {
    val c = d.cases[i]
    val fs: List[UnionField] = newList()
    var j = 0
    while j < c.fields.count {
      fs.add(rewriteUnionField(rw, ownGenerics, c.fields[j]))
      j = j + 1
    }
    cs.add(UnionCase(docComments = c.docComments, annotations = c.annotations, name = c.name, fields = fs, span = c.span))
    i = i + 1
  }
  UnionDecl(name = d.name, generics = d.generics, whereClause = d.whereClause, cases = cs, span = d.span)
}

func rewriteOpaqueTypeDecl(rw: in TypeRewrite, d: in OpaqueTypeDecl): OpaqueTypeDecl {
  val ownGenerics = genericParamNamesOf(d.generics)
  val ms: List[OpaqueMember] = newList()
  var i = 0
  while i < d.members.count {
    ms.add(
      match d.members[i] {
        case OMField(field) -> OMField(field = rewriteFieldDecl(rw, ownGenerics, field))
        case OMInvariant(inv) -> OMInvariant(inv = inv)
      }
    )
    i = i + 1
  }
  OpaqueTypeDecl(
    name = d.name,
    generics = d.generics,
    whereClause = d.whereClause,
    annotations = d.annotations,
    members = ms,
    hasBody = d.hasBody,
    span = d.span
  )
}

func rewriteProtectedField(rw: in TypeRewrite, genericNames: in List[String], pf: in ProtectedField): ProtectedField {
  match pf {
    case PFVar(name, ty, init, docComments, annotations, span) -> {
      val ni = match init { case Some(e) -> Some(value = rewriteExpr(rw, genericNames, e)); case None -> init }
      PFVar(
        name = name,
        ty = rewriteTypeExpr(rw, genericNames, ty),
        init = ni,
        docComments = docComments,
        annotations = annotations,
        span = span
      )
    }
    case PFLet(name, ty, init, docComments, annotations, span) -> {
      val ni = match init { case Some(e) -> Some(value = rewriteExpr(rw, genericNames, e)); case None -> init }
      PFLet(
        name = name,
        ty = rewriteTypeExpr(rw, genericNames, ty),
        init = ni,
        docComments = docComments,
        annotations = annotations,
        span = span
      )
    }
    case PFImmutable(field) -> PFImmutable(field = rewriteFieldDecl(rw, genericNames, field))
  }
}

func rewriteProtectedTypeDecl(rw: in TypeRewrite, d: in ProtectedTypeDecl): ProtectedTypeDecl {
  val ownGenerics = genericParamNamesOf(d.generics)
  val ms: List[ProtectedMember] = newList()
  var i = 0
  while i < d.members.count {
    ms.add(
      match d.members[i] {
        case PMField(field) -> PMField(field = rewriteProtectedField(rw, ownGenerics, field))
        case PMInvariant(inv) -> PMInvariant(inv = inv)
        case PMEntry(entryDecl) -> PMEntry(entryDecl = rewriteEntryDecl(rw, ownGenerics, entryDecl))
        case PMFunc(fn) -> PMFunc(fn = rewriteFunctionDecl(rw, ownGenerics, fn))
      }
    )
    i = i + 1
  }
  ProtectedTypeDecl(name = d.name, generics = d.generics, whereClause = d.whereClause, members = ms, span = d.span)
}

func rewriteInterfaceDecl(rw: in TypeRewrite, d: in InterfaceDecl): InterfaceDecl {
  val ownGenerics = genericParamNamesOf(d.generics)
  val ms: List[InterfaceMember] = newList()
  var i = 0
  while i < d.members.count {
    ms.add(
      match d.members[i] {
        case IMSig(sig) -> IMSig(sig = rewriteFunctionSig(rw, ownGenerics, sig))
        case IMFunc(fn) -> IMFunc(fn = rewriteFunctionDecl(rw, ownGenerics, fn))
        case IMAssoc(assoc) -> IMAssoc(
          assoc = AssociatedTypeDecl(
            name = assoc.name,
            dflt = rewriteOptType(rw, ownGenerics, assoc.dflt),
            span = assoc.span
          )
        )
      }
    )
    i = i + 1
  }
  InterfaceDecl(name = d.name, generics = d.generics, whereClause = d.whereClause, members = ms, span = d.span)
}

// Resolve a `ConstraintRef` (an interface reference: `impl <iface> for ...`,
// where-clause bounds). Its `head` is a bare `ModulePath`, not a `TypeExpr`,
// so — exactly like `TGenericApp`'s head substitution — a single-segment
// alias head substitutes only when the alias chain bottoms out in a plain
// `TRef`; any other resolved shape can't be expressed as a `ModulePath` and
// is left unresolved. Type/value args resolve like any other `TypeArg`.
func rewriteConstraintRef(rw: in TypeRewrite, genericNames: in List[String], c: in ConstraintRef): ConstraintRef {
  val args2: List[TypeArg] = newList()
  var i = 0
  while i < c.args.count {
    args2.add(rewriteTypeArg(rw, genericNames, c.args[i]))
    i = i + 1
  }
  val head2 = if c.head.segments.count == 1 and not listContains(genericNames, c.head.segments[0]) {
    match mapGet(rw.aliases, c.head.segments[0]) {
      case Some(rhs) -> {
        match rewriteTypeExpr(rw, genericNames, rhs).kind {
          case TRef(rp) -> rp
          case _ -> c.head
        }
      }
      case None -> c.head
    }
  } else {
    c.head
  }
  ConstraintRef(head = head2, args = args2, span = c.span)
}

// `ImplDecl.target` (the concrete type an `impl <iface> for <target>` block
// implements for) and `ImplDecl.iface` both reach backend naming directly
// WITHOUT the MSIL `cctx.aliasTargets` layer (`implTargetNameMsil` and JVM's
// `typeExprToJvmClass` pattern-match the raw AST), so an alias in either
// header position must resolve here or it miscompiles on both targets
// (#6414: silent wrong-name emission on MSIL, `NoClassDefFoundError` on JVM).
func rewriteImplDecl(rw: in TypeRewrite, d: in ImplDecl): ImplDecl {
  val ownGenerics = genericParamNamesOf(d.generics)
  val ms: List[ImplMember] = newList()
  var i = 0
  while i < d.members.count {
    ms.add(
      match d.members[i] {
        case IMplFunc(fn) -> IMplFunc(fn = rewriteFunctionDecl(rw, ownGenerics, fn))
        case IMplAssoc(assoc) -> IMplAssoc(
          assoc = AssociatedTypeDecl(
            name = assoc.name,
            dflt = rewriteOptType(rw, ownGenerics, assoc.dflt),
            span = assoc.span
          )
        )
      }
    )
    i = i + 1
  }
  ImplDecl(
    generics = d.generics,
    iface = rewriteConstraintRef(rw, ownGenerics, d.iface),
    target = rewriteTypeExpr(rw, ownGenerics, d.target),
    whereClause = d.whereClause,
    members = ms,
    span = d.span
  )
}

func rewriteWireMember(rw: in TypeRewrite, m: in WireMember): WireMember {
  val noGenerics: List[String] = newList()
  match m {
    case WMProvided(name, ty, span) -> WMProvided(name = name, ty = rewriteTypeExpr(rw, noGenerics, ty), span = span)
    case WMSingleton(name, ty, init, span) -> WMSingleton(
      name = name,
      ty = rewriteTypeExpr(rw, noGenerics, ty),
      init = rewriteExpr(rw, noGenerics, init),
      span = span
    )
    case WMScoped(scopeName, name, ty, init, span) -> WMScoped(
      scopeName = scopeName,
      name = name,
      ty = rewriteTypeExpr(rw, noGenerics, ty),
      init = rewriteExpr(rw, noGenerics, init),
      span = span
    )
    case WMBind(iface, provider, span) -> WMBind(
      iface = rewriteTypeExpr(rw, noGenerics, iface),
      provider = rewriteExpr(rw, noGenerics, provider),
      span = span
    )
    case WMExpose(name, span) -> WMExpose(name = name, span = span)
    case WMLocal(name, ty, init, span) -> WMLocal(
      name = name,
      ty = rewriteOptType(rw, noGenerics, ty),
      init = rewriteExpr(rw, noGenerics, init),
      span = span
    )
    case WMContributes(iface, name, init, ordering, isSealed, form, span) -> WMContributes(
      iface = rewriteTypeExpr(
        rw,
        noGenerics,
        iface
      ),
      name = name,
      init = rewriteExpr(rw, noGenerics, init),
      ordering = ordering,
      isSealed = isSealed,
      form = form,
      span = span
    )
    case WMInclude(path, aliasName, adjustments, hasBody, span) -> WMInclude(
      path = path,
      aliasName = aliasName,
      adjustments = rewriteIncludeAdjusts(
        rw,
        adjustments
      ),
      hasBody = hasBody,
      span = span
    )
    case WMOverridable(names, span) -> WMOverridable(names = names, span = span)
    case WMConfigInst(decl, span) -> WMConfigInst(decl = rewriteConfigDecl(rw, decl), span = span)
  }
}

func rewriteIncludeAdjusts(rw: in TypeRewrite, xs: in List[IncludeAdjust]): List[IncludeAdjust] {
  val noGenerics: List[String] = newList()
  val ys: List[IncludeAdjust] = newList()
  var i = 0
  while i < xs.count {
    match xs[i] {
      case IAProvided(name, value, span) -> ys.add(
        IAProvided(
          name = name,
          value = rewriteExpr(rw, noGenerics, value),
          span = span
        )
      )
      case IAConfigOverride(name, fields, span) -> {
        val fs: List[ConfigFieldOverride] = newList()
        var j = 0
        while j < fields.count {
          fs.add(
            ConfigFieldOverride(
              name = fields[j].name,
              value = rewriteExpr(rw, noGenerics, fields[j].value),
              span = fields[j].span
            )
          )
          j = j + 1
        }
        ys.add(IAConfigOverride(name = name, fields = fs, span = span))
      }
      case IAReplace(name, value, span) -> ys.add(
        IAReplace(
          name = name,
          value = rewriteExpr(rw, noGenerics, value),
          span = span
        )
      )
      case IARemove(name, span) -> ys.add(IARemove(name = name, span = span))
      case IAReorder(name, ordering, span) -> ys.add(IAReorder(name = name, ordering = ordering, span = span))
    }
    i = i + 1
  }
  ys
}

func rewriteWireDecl(rw: in TypeRewrite, d: in WireDecl): WireDecl {
  val noGenerics: List[String] = newList()
  val ms: List[WireMember] = newList()
  var i = 0
  while i < d.members.count {
    ms.add(rewriteWireMember(rw, d.members[i]))
    i = i + 1
  }
  WireDecl(name = d.name, params = rewriteParams(rw, noGenerics, d.params), members = ms, span = d.span)
}

func rewriteConfigField(rw: in TypeRewrite, f: in ConfigField): ConfigField {
  val noGenerics: List[String] = newList()
  val d = match f.default { case Some(e) -> Some(value = rewriteExpr(rw, noGenerics, e)); case None -> f.default }
  ConfigField(
    docComments = f.docComments,
    annotations = f.annotations,
    name = f.name,
    ty = rewriteTypeExpr(rw, noGenerics, f.ty),
    default = d,
    span = f.span,
    trailingAnnotationCount = f.trailingAnnotationCount
  )
}

func rewriteConfigDecl(rw: in TypeRewrite, d: in ConfigDecl): ConfigDecl {
  val fs: List[ConfigField] = newList()
  var i = 0
  while i < d.fields.count {
    fs.add(rewriteConfigField(rw, d.fields[i]))
    i = i + 1
  }
  ConfigDecl(name = d.name, from = d.from, fields = fs, span = d.span)
}

func rewriteTestDecl(rw: in TypeRewrite, d: in TestDecl): TestDecl {
  val noGenerics: List[String] = newList()
  TestDecl(title = d.title, body = rewriteBlock(rw, noGenerics, d.body), span = d.span)
}

func rewritePropertyDecl(rw: in TypeRewrite, d: in PropertyDecl): PropertyDecl {
  val noGenerics: List[String] = newList()
  val bs: List[PropertyBinder] = newList()
  var i = 0
  while i < d.forAll.count {
    val pb = d.forAll[i]
    bs.add(PropertyBinder(name = pb.name, ty = rewriteTypeExpr(rw, noGenerics, pb.ty), span = pb.span))
    i = i + 1
  }
  val g = match d.guardExpr { case Some(e) -> Some(value = rewriteExpr(rw, noGenerics, e)); case None -> d.guardExpr }
  PropertyDecl(title = d.title, forAll = bs, guardExpr = g, body = rewriteBlock(rw, noGenerics, d.body), span = d.span)
}

func rewriteFixtureDecl(rw: in TypeRewrite, d: in FixtureDecl): FixtureDecl {
  val noGenerics: List[String] = newList()
  FixtureDecl(
    name = d.name,
    nameSpan = d.nameSpan,
    ty = rewriteOptType(rw, noGenerics, d.ty),
    init = rewriteExpr(rw, noGenerics, d.init),
    span = d.span
  )
}

// #6416: an aspect's advice body is ordinary code the weaver splices into a
// woven wrapper (`around(call) { ... }`), and its anonymous `config { }`
// block / `requires:`/`ensures:` contracts are the same clause shapes
// `rewriteContracts`/`rewriteConfigField` already handle for every other
// item — an alias reference in any of the three must resolve here, or it
// reaches the weaver/codegen unresolved (the same failure class #6404 fixed
// for non-aspect code). `matches:`/`except name in {...}`/`wraps:`/
// `inside:`/`from` carry no `TypeExpr` (glob/name-set predicates and a bare
// `ModulePath`) and pass through unchanged. Aspects are never generic
// (`docs/26` has no `aspect<T>` form), so the scope is always `noGenerics` —
// matching `rewriteTestDecl`/`rewritePropertyDecl` above. Because each
// package resolves its OWN file's aliases before its items are collected
// into `CollectedTemplate` (both bridges: `rewriteTypeAliases`/
// `rewriteTypeAliasesMsil` runs before `Weaver.collectAspectTemplates`),
// this also transparently satisfies the "declaring file's alias table, not
// the consumer's" requirement for `from`-instance library aspect templates
// (docs/55) without any extra plumbing.
func rewriteAspectDecl(rw: in TypeRewrite, d: in AspectDecl): AspectDecl {
  val noGenerics: List[String] = newList()
  val cfg: List[ConfigField] = newList()
  var i = 0
  while i < d.config.count {
    cfg.add(rewriteConfigField(rw, d.config[i]))
    i = i + 1
  }
  val around2 = match d.around {
    case Some(a) -> {
      // #6469: the row clause's field types (`where TArgs has { f: T }`,
      // docs/56) are real `TypeExpr`s the weaver's row-satisfaction check
      // compares BY NAME against the matched function's already-resolved
      // parameter types (`bmodeTypeExprKey`) — an unresolved alias here
      // spuriously key-mismatches (A0047) and drops the field.  Resolve
      // them like every other aspect surface.
      val argsRow2: Option[List[ArgsRowField]] = match a.argsRow {
        case Some(fields) -> {
          val rf: List[ArgsRowField] = newList()
          var ri = 0
          while ri < fields.count {
            val f = fields[ri]
            rf.add(ArgsRowField(name = f.name, ty = rewriteTypeExpr(rw, noGenerics, f.ty), span = f.span))
            ri = ri + 1
          }
          Some(value = rf)
        }
        case None -> a.argsRow
      }
      Some(
        value = AspectAround(
          argsName = a.argsName,
          retName = a.retName,
          argsRow = argsRow2,
          body = rewriteBlock(rw, noGenerics, a.body),
          span = a.span
        )
      )
    }
    case None -> d.around
  }
  AspectDecl(
    name = d.name,
    from = d.from,
    config = cfg,
    matches = d.matches,
    exceptNames = d.exceptNames,
    around = around2,
    contracts = rewriteContracts(rw, noGenerics, d.contracts),
    wraps = d.wraps,
    inside = d.inside,
    orderOffset = d.orderOffset,
    span = d.span
  )
}

// Resolve one `Item`. `ITypeAlias` declarations pass through unchanged (the
// alias table is derived from them; rewriting their rhs is pointless churn),
// as do `extern`-boundary items (`IExtern`/`IExternType`/`IExternFunc`).
// `IAspect` bodies ARE resolved (`rewriteAspectDecl`, #6416) — see that
// function's doc comment. `IDistinctType` keeps
// its own NAME nominal (a distinct type is never resolved away) but its
// UNDERLYING representation type must resolve like any other annotation —
// `type Distance = Meters` where `Meters` is an alias otherwise reaches
// codegen unresolved and emits a nonexistent class on JVM (#6412).
pub func rewriteItem(rw: in TypeRewrite, it: in Item): Item {
  val noGenerics: List[String] = newList()
  val k = match it.kind {
    case IConst(decl) -> IConst(
      decl = ConstDecl(
        name = decl.name,
        ty = rewriteTypeExpr(rw, noGenerics, decl.ty),
        init = rewriteExpr(rw, noGenerics, decl.init),
        span = decl.span
      )
    )
    case IVal(decl) -> IVal(
      decl = ValDecl(
        pattern = rewritePattern(rw, noGenerics, decl.pattern),
        ty = rewriteOptType(rw, noGenerics, decl.ty),
        init = rewriteExpr(rw, noGenerics, decl.init),
        span = decl.span
      )
    )
    case IFunc(decl) -> IFunc(decl = rewriteFunctionDecl(rw, noGenerics, decl))
    case ITypeAlias(decl) -> ITypeAlias(decl = decl)
    case IDistinctType(decl) -> IDistinctType(
      decl = DistinctTypeDecl(
        name = decl.name,
        generics = decl.generics,
        underlying = rewriteTypeExpr(
          rw,
          genericParamNamesOf(decl.generics),
          decl.underlying
        ),
        rangeClause = decl.rangeClause,
        derives = decl.derives,
        span = decl.span
      )
    )
    case IRecord(decl) -> IRecord(decl = rewriteRecordDecl(rw, decl))
    case IExposedRec(decl) -> IExposedRec(decl = rewriteRecordDecl(rw, decl))
    case IUnion(decl) -> IUnion(decl = rewriteUnionDecl(rw, decl))
    case IEnum(decl) -> IEnum(decl = decl)
    case IOpaque(decl) -> IOpaque(decl = rewriteOpaqueTypeDecl(rw, decl))
    case IProtected(decl) -> IProtected(decl = rewriteProtectedTypeDecl(rw, decl))
    case IInterface(decl) -> IInterface(decl = rewriteInterfaceDecl(rw, decl))
    case IImpl(decl) -> IImpl(decl = rewriteImplDecl(rw, decl))
    case IWire(decl) -> IWire(decl = rewriteWireDecl(rw, decl))
    case IScopeKind(decl) -> IScopeKind(decl = decl)
    case IExtern(decl) -> IExtern(decl = decl)
    case IExternType(decl) -> IExternType(decl = decl)
    case IExternFunc(decl) -> IExternFunc(decl = decl)
    case ITest(decl) -> ITest(decl = rewriteTestDecl(rw, decl))
    case IProperty(decl) -> IProperty(decl = rewritePropertyDecl(rw, decl))
    case IFixture(decl) -> IFixture(decl = rewriteFixtureDecl(rw, decl))
    case IConfig(decl) -> IConfig(decl = rewriteConfigDecl(rw, decl))
    case IAspect(decl) -> IAspect(decl = rewriteAspectDecl(rw, decl))
    case IError -> IError
  }
  Item(docComments = it.docComments, annotations = it.annotations, visibility = it.visibility, kind = k, span = it.span)
}

pub func rewriteTypesInFile(rw: in TypeRewrite, file: in SourceFile): SourceFile {
  val items: List[Item] = newList()
  for it in file.items {
    items.add(rewriteItem(rw, it))
  }
  file.copy(items = items)
}
