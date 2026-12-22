//! parser_ast.l — AST type definitions for the self-hosted Lyric parser.
//! Mirrors compiler/src/Lyric.Parser/Ast.fs.  All types are pub so the
//! compiler pipeline can import Lyric.Parser and access them.
package Lyric.Parser

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer

// ─────────────────────────────────────────────────────────────────────────────
// §1. Paths, visibility, doc-comments, annotations, literals.
// ─────────────────────────────────────────────────────────────────────────────
pub record ModulePath {
  segments: List[String]
  span: Span
}

/// Join module-path segments with `.` (e.g. `["Std", "Core"]` ->
/// `"Std.Core"`); an empty list yields `""`.
pub func modulePathJoin(segs: in List[String]): String {
  if segs.count == 0 {
    return ""
  }
  var s = segs[0]
  var i = 1
  while i < segs.count {
    s = s + "." + segs[i]
    i = i + 1
  }
  s
}

/// The qualifier of a qualified name, every segment but the last joined with `.` (`["Web", "Worker"]` -> `"Web"`); a name of one
/// segment, or none, has the qualifier `""`.  What a backend compares to a file's imported packages to tell a name a package
/// re-exports from a declared type's own full name (D1461, D1479).
pub func modulePathQualifier(segs: in List[String]): String {
  if segs.count < 2 {
    return ""
  }
  var s = segs[0]
  var i = 1
  while i < segs.count - 1 {
    s = s + "." + segs[i]
    i = i + 1
  }
  s
}

pub union Visibility {
  case VisPub(span: Span)
  case VisInternal(span: Span)
}

pub record DocComment {
  isModule: Bool
  text: String
  span: Span
}

pub union AnnotationValue {
  case AVInt(value: Long, span: Span)
  case AVString(value: String, span: Span)
  case AVBool(value: Bool, span: Span)
  case AVIdent(value: String, span: Span)
}

pub union AnnotationArg {
  case AAName(name: String, value: AnnotationValue, span: Span)
  case ABare(name: String, span: Span)
  /// A nested call-shaped argument, `any(feature = "a", feature = "b")`:
  /// the head name, its arguments, and the span of the whole call.
  case AACall(name: String, args: List[AnnotationArg], span: Span)
  case ALiteral(value: AnnotationValue, span: Span)
}

pub record Annotation {
  name: ModulePath
  args: List[AnnotationArg]
  span: Span
}

pub union Literal {
  // `raw` is the verbatim source spelling (e.g. `0xFF`, `100_000`,
  // `2.99`, `1i64`) so the formatter can round-trip it instead of
  // re-rendering the parsed value (which would canonicalise `0xFF` to
  // `255` and `2.99` to `2.9899999999999998`).  Empty for literals the
  // compiler synthesises (no source text).
  case LInt(value: Long, suffix: IntSuffix, raw: String)
  case LFloat(value: Double, suffix: FloatSuffix, raw: String)
  case LChar(codepoint: Int)
  case LString(text: String)
  case LTripleString(text: String)
  case LRawString(text: String)
  case LBool(value: Bool)
  case LUnit
  // ─────────────────────────────────────────────────────────────────────────────
  // §2. Type arguments and range bounds (forward-reference Expr).
  // ─────────────────────────────────────────────────────────────────────────────
}

pub union RangeBound {
  case RBClosed(lo: Expr, hi: Expr)
  /// `bareDotDot` records which of the two synonymous half-open spellings
  /// (grammar §4.2.1: `..` is a synonym for `..<`) the source actually
  /// used — true for `lo .. hi`, false for `lo ..< hi` — so the formatter
  /// can reproduce it instead of always normalizing to `..<` (#2280).
  case RBHalfOpen(lo: Expr, hi: Expr, bareDotDot: Bool)
  case RBLowerOpen(hi: Expr)
  case RBUpperOpen(lo: Expr)
}

/// A range bound folded to a number: a numeric literal, optionally negated
/// (`ok` is false for anything else).  Used where a range must be checked
/// against constants, such as a `config` field's refinement (#7229).
pub record LiteralBound {
  pub ok: Bool
  pub isFloat: Bool
  pub l: Long
  pub d: Double
  // The bound as a `Float`: the literal rounded to binary32 (D155), held
  // exactly.  A range over `Float` checks against this value.
  pub f32: Double = 0.0
}

pub func foldLiteralBound(e: in Expr): LiteralBound {
  val none = LiteralBound(ok = false, isFloat = false, l = 0i64, d = 0.0)
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, _, _) -> LiteralBound(
        ok = true,
        isFloat = false,
        l = v,
        d = v.toDouble(),
        f32 = float32LiteralValue(toString(v), v.toDouble())
      )
      case LFloat(v, sfx, raw) -> LiteralBound(
        ok = true,
        isFloat = true,
        l = 0i64,
        d = v,
        f32 = match sfx {
          case F32 -> v
          case _ -> float32LiteralValue(raw, v)
        }
      )
      case _ -> none
    }
    case EPrefix(op, inner) -> match op {
      case PreNeg -> {
        val b = foldLiteralBound(inner)
        if b.ok {
          // The lexer accepts `9223372036854775808` only under a unary minus
          // and carries it as Long.MinValue; the wrapping negation below maps
          // that back to Long.MinValue, which is the value the user wrote.
          LiteralBound(ok = true, isFloat = b.isFloat, l = 0i64 - b.l, d = 0.0 - b.d, f32 = 0.0 - b.f32)
        } else {
          none
        }
      }
      case _ -> none
    }
    case _ -> none
  }
}

/// `x < b` (`strict`) or `x <= b`, comparing as floating point when either
/// side is.
pub func literalBoundBelow(x: in LiteralBound, b: in LiteralBound, strict: in Bool): Bool {
  if x.isFloat or b.isFloat {
    if strict {
      x.d < b.d
    } else {
      x.d <= b.d
    }
  } else {
    if strict {
      x.l < b.l
    } else {
      x.l <= b.l
    }
  }
}

/// Whether the folded value `v` lies inside `rb`.  Every bound of `rb` must
/// fold (callers check that first).
pub func literalInRange(v: in LiteralBound, rb: in RangeBound): Bool {
  match rb {
    case RBClosed(lo, hi) -> literalBoundBelow(foldLiteralBound(lo), v, false) and
      literalBoundBelow(v, foldLiteralBound(hi), false)
    case RBHalfOpen(lo, hi, _) -> literalBoundBelow(foldLiteralBound(lo), v, false) and
      literalBoundBelow(v, foldLiteralBound(hi), true)
    case RBLowerOpen(hi) -> literalBoundBelow(v, foldLiteralBound(hi), false)
    case RBUpperOpen(lo) -> literalBoundBelow(foldLiteralBound(lo), v, false)
  }
}

/// The lower bound of a range refinement, when it has one.
pub func rangeLowerExpr(rb: in RangeBound): Option[Expr] {
  match rb {
    case RBClosed(lo, _) -> Some(value = lo)
    case RBHalfOpen(lo, _, _) -> Some(value = lo)
    case RBLowerOpen(_) -> None
    case RBUpperOpen(lo) -> Some(value = lo)
  }
}

/// The upper bound of a range refinement, when it has one.
pub func rangeUpperExpr(rb: in RangeBound): Option[Expr] {
  match rb {
    case RBClosed(_, hi) -> Some(value = hi)
    case RBHalfOpen(_, hi, _) -> Some(value = hi)
    case RBLowerOpen(hi) -> Some(value = hi)
    case RBUpperOpen(_) -> None
  }
}

/// Whether folded bounds `lo`/`hi` can be compared against a value of the
/// numeric type `tyName`: floating bounds only on Float/Double, integer
/// bounds on Int only within Int's width.
pub func literalBoundsFitType(tyName: in String, lo: in LiteralBound, hi: in LiteralBound): Bool {
  if tyName == "Float" or tyName == "Double" {
    return true
  }
  if tyName != "Int" and tyName != "Long" {
    return false
  }
  if lo.isFloat or hi.isFloat {
    return false
  }
  if tyName == "Int" {
    val minInt = 0i64 - 2147483648i64
    return lo.l >= minInt and lo.l <= 2147483647i64 and hi.l >= minInt and hi.l <= 2147483647i64
  }
  true
}

/// Why a range refinement on a config field of base type `tyName` is
/// malformed (#7229), or `""` when it is well formed: the base type must be
/// Int, Long, Float or Double, the bounds numeric literals that fit it, and
/// the range non-empty.  Shared by the type checker (config blocks, aspect
/// config) and `Lyric.WireExpand` (config templates), which report it as
/// G0009.
pub func configRangeProblem(tyName: in String, rb: in RangeBound): String {
  if tyName != "Int" and tyName != "Long" and tyName != "Float" and tyName != "Double" {
    return "has a range on type " + tyName + "; a range is allowed only on Int, Long, Float or Double"
  }
  val zero = LiteralBound(ok = true, isFloat = false, l = 0i64, d = 0.0)
  val loE = rangeLowerExpr(rb)
  val hiE = rangeUpperExpr(rb)
  val lo = match loE { case Some(e) -> foldLiteralBound(e); case None -> zero }
  val hi = match hiE { case Some(e) -> foldLiteralBound(e); case None -> zero }
  if not lo.ok or not hi.ok {
    return "has a range bound that is not a numeric literal"
  }
  if not literalBoundsFitType(tyName, lo, hi) {
    return "has a range bound that does not fit " + tyName
  }
  val bothBounds = match loE {
    case Some(_) -> match hiE { case Some(_) -> true; case None -> false }
    case None -> false
  }
  val halfOpen = match rb { case RBHalfOpen(_, _, _) -> true; case _ -> false }
  if bothBounds and not literalBoundBelow(lo, hi, halfOpen) {
    return "has an empty range"
  }
  ""
}

pub union TypeArg {
  case TAType(ty: TypeExpr)
  case TAValue(expr: Expr)
  // ─────────────────────────────────────────────────────────────────────────────
  // §3. Type expressions.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record TypeExpr {
  kind: TypeExprKind
  span: Span
  /// The `alias` name the user actually wrote at THIS reference site, when
  /// `kind` is the alias's fully-resolved underlying shape (#6418). Set only
  /// by `Lyric.TypeAliasResolve.resolveTypeExprAt`'s `TRef` substitution arm
  /// — every OTHER `TypeExpr` in the compiler (every parser-produced node,
  /// every other AST-transform pass) carries `None` via this field's
  /// default, so the ~250 existing `TypeExpr(kind = ..., span = ...)`
  /// construction sites across the compiler need no change. Display-only:
  /// no type-system logic (equivalence, resolution, codegen) reads it —
  /// `Lyric.TypeChecker.renderTypeExpr` is the sole consumer, rendering
  /// `"<aliasName> (aka <underlying>)"` instead of the bare underlying name
  /// wherever a checker diagnostic has both the original annotation
  /// `TypeExpr` and its resolved `Type` in hand.
  aliasName: Option[String] = None
}

pub union TypeExprKind {
  case TRef(path: ModulePath)
  case TGenericApp(head: ModulePath, args: List[TypeArg])
  case TArray(size: TypeArg, element: TypeExpr)
  case TSlice(element: TypeExpr)
  case TRefined(underlying: ModulePath, range: RangeBound)
  case TTuple(types: List[TypeExpr])
  case TNullable(inner: TypeExpr)
  case TFunction(parameters: List[TypeExpr], retTy: TypeExpr)
  case TUnit
  case TSelf
  case TNever
  case TParen(inner: TypeExpr)
  case TError
  // ─────────────────────────────────────────────────────────────────────────────
  // §4. Patterns.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub union RecordPatternField {
  case RPFNamed(name: String, pattern: Pattern, span: Span)
  case RPFShort(name: String, span: Span)
}

pub record Pattern {
  kind: PatternKind
  span: Span
  /// The node's id within its package (docs/70 §6.1): 0 until `Lyric.Resolve.renumberNodeIds`
  /// numbers the package; a pass that rebuilds a node leaves the new one at 0.
  nodeId: Int = 0
}

pub union PatternKind {
  case PWildcard
  case PLiteral(lit: Literal)
  /// `bareDotDot` records which of the two synonymous non-inclusive
  /// spellings (grammar §5.1's RangePattern: `..` is a synonym for `..<`)
  /// the source actually used — true for `lo .. hi`, false for
  /// `lo ..< hi` — mirroring `RangeBound.RBHalfOpen`'s field of the same
  /// name, so the formatter can reproduce it instead of always
  /// normalizing to bare `..` (#2280). Meaningless when `inclusive`.
  case PRange(lo: Expr, inclusive: Bool, hi: Expr, bareDotDot: Bool)
  case PBinding(name: String, inner: Option[Pattern])
  case PConstructor(head: ModulePath, args: List[Pattern])
  case PRecord(head: ModulePath, fields: List[RecordPatternField], ignoreRest: Bool)
  case PTuple(patterns: List[Pattern])
  case PParen(inner: Pattern)
  case PTypeTest(inner: Pattern, ty: TypeExpr)
  case POr(patterns: List[Pattern])
  case PConstRef(name: String)
  case PError
  // ─────────────────────────────────────────────────────────────────────────────
  // §5. Contracts.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record InvariantClause {
  expr: Expr
  span: Span
  // The text of a same-line `@message("...")` after the expression: the
  // user-facing wording a form generator reports when the invariant fails
  // (docs/65 §11.4, D138 Q-UI-004).
  message: Option[String] = None
}

pub union ContractClause {
  case CCRequires(expr: Expr, span: Span)
  case CCEnsures(expr: Expr, span: Span)
  case CCWhen(expr: Expr, span: Span)
  case CCDecreases(expr: Expr, span: Span)
  case CCRaises(types: List[TypeExpr], span: Span)
  // ─────────────────────────────────────────────────────────────────────────────
  // §6. Generics, where-clauses, parameters.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record PropertyBinder {
  name: String
  ty: TypeExpr
  span: Span
}

pub record ConstraintRef {
  head: ModulePath
  args: List[TypeArg]
  span: Span
}

pub record WhereBound {
  name: String
  constraints: List[ConstraintRef]
  span: Span
}

pub record WhereClause {
  bounds: List[WhereBound]
  span: Span
}

pub union GenericParam {
  case GPType(name: String, span: Span)
  case GPValue(name: String, constraint: TypeExpr, span: Span)
}

pub record GenericParams {
  params: List[GenericParam]
  span: Span
  /// True when the source spelled this as the legacy `generic[T, U]`
  /// prefix form (before the declared name) rather than the preferred
  /// bare-bracket form immediately after it (grammar §5.1: "Both forms
  /// are accepted"). Carried so `lyric fmt` can reproduce the original
  /// spelling instead of silently normalizing it — dropping the `generic`
  /// keyword and its bracket list from the legacy form corrupted the
  /// token sequence (#2280 item 4).
  legacyPrefixForm: Bool
  /// Meaningful only when `legacyPrefixForm` is true: true when the source
  /// wrote the `generic[T]` prefix BEFORE `pub`/`internal` (e.g.
  /// `generic[T] pub func foo() {…}`) rather than after (the canonical
  /// `pub generic[T] func foo() {…}`). The item-modifier collection loop
  /// (`parser_items.l`) accepts either order; without recording it the
  /// formatter always rendered `pub generic[T] func …` regardless of the
  /// source order, which `formatSourceChecked`'s positional token
  /// comparison flags as a structural change for the non-canonical
  /// ordering — `lyric fmt --write` refused to write, same failure mode
  /// as the original #2280 item 4 bug, just for this one ordering
  /// (review finding on #6827).
  legacyPrefixBeforeVis: Bool = false
}

pub union ParamMode {
  case PMIn
  case PMOut
  case PMInout
}

pub record Param {
  mode: ParamMode
  // `true` when the source wrote an explicit `in`/`out`/`inout` keyword.
  // Omitting the mode is sugar for `in`; this flag lets the formatter
  // round-trip the bare form instead of synthesising an `in`.
  modeExplicit: Bool
  name: String
  ty: TypeExpr
  dflt: Option[Expr]
  // Leading annotations written before the parameter name, e.g.
  // `@body req: in CreateRequest` (consumed by lyric-web's body binding).
  // The grammar's `Param` production carries `{ Annotation }` ahead of the
  // name; an omitted annotation list is the empty list.
  annotations: List[Annotation]
  span: Span
  // ─────────────────────────────────────────────────────────────────────────────
  // §7. Expressions.
  // ─────────────────────────────────────────────────────────────────────────────
}

/// How a `forall`/`exists` quantifier's body was written (#8305): in braces
/// (`forall (k: Byte) { e }`, whose body is an `EBlock`), after `implies`
/// (`forall (k: Byte) where g implies e`), or bare (`forall (k: Byte) e`).
/// A braced body after `implies` (`forall (k: Byte) implies { e }`, #8322)
/// is `QBodyImplies` with an `EBlock` body: a body read after `implies` is
/// an `EBlock` only when it was written in braces.
/// The forms mean the same thing; the form is kept so `lyric fmt` can write
/// the body back as it was written.  `QBodyBraced` is also the form of a
/// quantifier a compiler pass builds: a printer writes it in braces, which
/// re-parse to the same body wherever the quantifier sits.
pub union QuantBodyForm {
  case QBodyBraced
  case QBodyImplies
  case QBodyBare
}

pub union PrefixOp {
  case PreNeg
  case PreNot
  case PreRef
}

pub union BinOp {
  case BAdd
  case BSub
  case BMul
  case BDiv
  case BMod
  case BAnd
  case BOr
  case BXor
  case BEq
  case BNeq
  case BLt
  case BLte
  case BGt
  case BGte
  case BCoalesce
  case BImplies
}

pub union AssignOp {
  case AssEq
  case AssPlus
  case AssMinus
  case AssStar
  case AssSlash
  case AssPercent
}

pub union ExprOrBlock {
  case EOBExpr(expr: Expr)
  case EOBBlock(block: Block)
}

pub union InterpolatedSegment {
  case ISText(text: String, span: Span)
  case ISExpr(expr: Expr)
}

pub union CallArg {
  case CANamed(name: String, value: Expr, span: Span)
  case CAPositional(expr: Expr)
}

pub record LambdaParam {
  name: String
  ty: Option[TypeExpr]
  span: Span
  /// The brace lambda spelled its parameter list in parentheses,
  /// `{ (a: T, b: U) -> … }`, rather than `{ a: T, b: U -> … }`.  Both
  /// parse to the same parameters; the formatter keeps the spelling so its
  /// token loss-check holds.
  parenthesized: Bool = false
}

pub record MatchArm {
  pattern: Pattern
  guard: Option[Expr]
  body: ExprOrBlock
  span: Span
}

pub record Expr {
  kind: ExprKind
  span: Span
  /// The node's id within its package (docs/70 §6.1): 0 until `Lyric.Resolve.renumberNodeIds`
  /// numbers the package; a pass that rebuilds a node leaves the new one at 0.
  nodeId: Int = 0
}

pub union ExprKind {
  case ELiteral(lit: Literal)
  case EInterpolated(segments: List[InterpolatedSegment])
  case EPath(path: ModulePath)
  case EParen(inner: Expr)
  case ETuple(exprs: List[Expr])
  case EList(exprs: List[Expr])
  case EIf(cond: Expr, thenBranch: ExprOrBlock, elseBranch: Option[ExprOrBlock], thenForm: Bool)
  case EMatch(scrutinee: Expr, arms: List[MatchArm])
  case EAwait(inner: Expr)
  case EYield(inner: Expr)
  case ESpawn(inner: Expr)
  case ETry(inner: Expr)
  case EOld(inner: Expr)
  case EForall(binders: List[PropertyBinder], whereExpr: Option[Expr], body: Expr, bodyForm: QuantBodyForm)
  case EExists(binders: List[PropertyBinder], whereExpr: Option[Expr], body: Expr, bodyForm: QuantBodyForm)
  case ESelf
  case EResult
  case ELambda(lambdaParams: List[LambdaParam], body: Block)
  case ECall(fn: Expr, args: List[CallArg])
  case ETypeApp(fn: Expr, args: List[TypeArg])
  case EIndex(receiver: Expr, indices: List[Expr])
  case EMember(receiver: Expr, memberName: String)
  case EPropagate(inner: Expr)
  case EPrefix(op: PrefixOp, operand: Expr)
  case EBinop(op: BinOp, lhs: Expr, rhs: Expr)
  case ERange(bound: RangeBound)
  case EAssign(target: Expr, op: AssignOp, value: Expr)
  case EBlock(block: Block)
  case EUnsafe(block: Block)
  case EError
  // ─────────────────────────────────────────────────────────────────────────────
  // §8. Blocks and statements.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record Block {
  statements: List[Statement]
  span: Span
}

pub union LocalBinding {
  case LBVal(pat: Pattern, ty: Option[TypeExpr], init: Expr)
  case LBVar(name: String, ty: Option[TypeExpr], init: Option[Expr])
  case LBLet(name: String, ty: Option[TypeExpr], init: Expr)
}

pub record CatchClause {
  typeName: String
  bindName: Option[String]
  body: Block
  span: Span
}

pub union StatementKind {
  case SLocal(binding: LocalBinding)
  case SAssign(target: Expr, op: AssignOp, value: Expr)
  case SReturn(value: Option[Expr])
  case SBreak(label: Option[String])
  case SContinue(label: Option[String])
  case SThrow(expr: Expr)
  case STry(body: Block, catches: List[CatchClause], finally_: Option[Block])
  case SDefer(body: Block)
  case SScope(binding: Option[String], body: Block)
  case SFor(label: Option[String], pat: Pattern, iter: Expr, body: Block)
  case SWhile(label: Option[String], cond: Expr, body: Block)
  case SLoop(label: Option[String], body: Block)
  case SInvariant(expr: Expr)
  case SExpr(expr: Expr)
  case SRule(lhs: Expr, rhs: Expr)
  case SItem(item: Item)
}

pub record Statement {
  kind: StatementKind
  span: Span
  /// The node's id within its package (docs/70 §6.1): 0 until `Lyric.Resolve.renumberNodeIds`
  /// numbers the package; a pass that rebuilds a node leaves the new one at 0.
  nodeId: Int = 0
  // ─────────────────────────────────────────────────────────────────────────────
  // §9. Declaration types.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record FieldDecl {
  docComments: List[DocComment]
  // The LEADING annotations (`RecordMember`'s own `{ Annotation }`, before
  // the field) and the TRAILING ones (grammar's `FieldDecl`-final
  // `[Annotation]`, e.g. `passwordHash: String @hidden`, parsed by
  // `parseSameLineTrailingAnnotations`) are concatenated into this one
  // list — leading first, then trailing — with `trailingAnnotationCount`
  // recording how many of the tail belong to the trailing position, so
  // the formatter can render each group in its own place instead of
  // treating every entry as leading (#2280).
  annotations: List[Annotation]
  visibility: Option[Visibility]
  // `true` when the field was declared `var` (a mutable record/opaque field,
  // language reference §3.4).  Plain fields are immutable.
  isMutable: Bool
  name: String
  ty: TypeExpr
  dflt: Option[Expr]
  span: Span
  trailingAnnotationCount: Int = 0
}

pub union RecordMember {
  case RMField(field: FieldDecl)
  case RMInvariant(inv: InvariantClause)
  case RMFunc(fn: FunctionDecl)
}

pub record RecordDecl {
  name: String
  generics: Option[GenericParams]
  whereClause: Option[WhereClause]
  members: List[RecordMember]
  span: Span
  /// `foreign record` (D188, docs/67 §4.7): a C-layout struct of a kernel file.
  isForeign: Bool = false
  /// `ref record` (D222): a record with `var` fields that declares its identity
  /// semantics. Without it, a record with a `var` field draws W0031.
  isRef: Bool = false
}

pub union UnionField {
  case UFNamed(name: String, ty: TypeExpr, span: Span)
  case UFPos(ty: TypeExpr, span: Span)
}

pub record UnionCase {
  docComments: List[DocComment]
  annotations: List[Annotation]
  name: String
  fields: List[UnionField]
  span: Span
}

pub record UnionDecl {
  name: String
  generics: Option[GenericParams]
  whereClause: Option[WhereClause]
  cases: List[UnionCase]
  span: Span
}

pub record EnumCase {
  docComments: List[DocComment]
  annotations: List[Annotation]
  name: String
  span: Span
}

pub record EnumDecl {
  name: String
  cases: List[EnumCase]
  span: Span
}

pub union OpaqueMember {
  case OMField(field: FieldDecl)
  case OMInvariant(inv: InvariantClause)
}

pub record OpaqueTypeDecl {
  name: String
  generics: Option[GenericParams]
  whereClause: Option[WhereClause]
  annotations: List[Annotation]
  members: List[OpaqueMember]
  hasBody: Bool
  span: Span
}

pub union ProtectedField {
  case PFVar(name: String, ty: TypeExpr, init: Option[Expr], docComments: List[DocComment], annotations: List[Annotation], span: Span)
  case PFLet(name: String, ty: TypeExpr, init: Option[Expr], docComments: List[DocComment], annotations: List[Annotation], span: Span)
  case PFImmutable(field: FieldDecl)
}

pub union FunctionBody {
  case FBExpr(expr: Expr)
  case FBBlock(block: Block)
}

pub record FunctionDecl {
  docComments: List[DocComment]
  annotations: List[Annotation]
  visibility: Option[Visibility]
  isAsync: Bool
  name: String
  generics: Option[GenericParams]
  params: List[Param]
  ret: Option[TypeExpr]
  whereClause: Option[WhereClause]
  contracts: List[ContractClause]
  body: Option[FunctionBody]
  span: Span
}

pub record EntryDecl {
  docComments: List[DocComment]
  annotations: List[Annotation]
  visibility: Option[Visibility]
  name: String
  params: List[Param]
  ret: Option[TypeExpr]
  contracts: List[ContractClause]
  body: FunctionBody
  span: Span
  /// False for a head with no body, which only a `@contract_source` file
  /// carries (#8261): `body` is then an empty block no pass should check.
  hasBody: Bool = true
}

pub union ProtectedMember {
  case PMField(field: ProtectedField)
  case PMInvariant(inv: InvariantClause)
  case PMEntry(entryDecl: EntryDecl)
  case PMFunc(fn: FunctionDecl)
}

pub record ProtectedTypeDecl {
  name: String
  generics: Option[GenericParams]
  whereClause: Option[WhereClause]
  members: List[ProtectedMember]
  span: Span
}

pub record TypeAliasDecl {
  name: String
  generics: Option[GenericParams]
  rhs: TypeExpr
  span: Span
}

pub record DistinctTypeDecl {
  name: String
  generics: Option[GenericParams]
  underlying: TypeExpr
  rangeClause: Option[RangeBound]
  derives: List[String]
  span: Span
}

pub record FunctionSig {
  // Doc comments on a body-less signature (interface method).  Extern
  // members carry their docs on the `ExternMemberDecl` wrapper instead, so
  // this is empty for `EMSig`.
  docComments: List[DocComment]
  isAsync: Bool
  name: String
  generics: Option[GenericParams]
  params: List[Param]
  ret: Option[TypeExpr]
  whereClause: Option[WhereClause]
  contracts: List[ContractClause]
  span: Span
  // `@pure` on an interface method signature (#7410); other annotations are
  // carried through unchanged.
  annotations: List[Annotation] = newList()
}

pub record AssociatedTypeDecl {
  name: String
  dflt: Option[TypeExpr]
  span: Span
}

pub union InterfaceMember {
  case IMSig(sig: FunctionSig)
  case IMFunc(fn: FunctionDecl)
  case IMAssoc(assoc: AssociatedTypeDecl)
}

pub record InterfaceDecl {
  name: String
  generics: Option[GenericParams]
  whereClause: Option[WhereClause]
  members: List[InterfaceMember]
  span: Span
}

pub union ImplMember {
  case IMplFunc(fn: FunctionDecl)
  case IMplAssoc(assoc: AssociatedTypeDecl)
}

pub record ImplDecl {
  generics: Option[GenericParams]
  iface: ConstraintRef
  target: TypeExpr
  whereClause: Option[WhereClause]
  members: List[ImplMember]
  span: Span
}

/// Ordering clause on a `contributes[T]` entry or a `reorder` include
/// adjustment (docs/58 §4.1 / §5.5, D121).  Reuses the aspect vocabulary
/// literally: `wraps: X` places this entry outside (before) `X` in the
/// collection order; `inside: X` places it inside (after) `X`.
pub union WireOrdering {
  case WOWraps(name: String, span: Span)
  case WOInside(name: String, span: Span)
}

/// One `field = value` override inside an `include` body's config-override
/// adjustment (docs/58 §5, D121).  Unlike a module-level `config … from …`
/// instantiation the field is untyped here — the type comes from the
/// template's declaration and is validated by the wire expander.
pub record ConfigFieldOverride {
  name: String
  value: Expr
  span: Span
}

/// One adjustment inside an `include Pkg.Module { ... }` body (docs/58 §5,
/// D121).  Replace/remove are gated by the template's `overridable`
/// allow-list; reorder is allowed on any non-`sealed` collection.
pub union IncludeAdjust {
  /// `@provided name: expr` — maps a template `@provided` input to an
  /// includer-side expression (only needed when the bare name differs).
  case IAProvided(name: String, value: Expr, span: Span)
  /// `Name { field = value, ... }` — overrides fields of a config-template
  /// instantiation declared inside the included module.
  case IAConfigOverride(name: String, fields: List[ConfigFieldOverride], span: Span)
  /// `name = expr` — replaces a named entry's value.
  case IAReplace(name: String, value: Expr, span: Span)
  /// `remove name` — drops a named entry entirely.
  case IARemove(name: String, span: Span)
  /// `reorder name wraps:/inside: other` — repositions an existing entry
  /// within its `contributes[T]` collection, keeping its implementation.
  case IAReorder(name: String, ordering: List[WireOrdering], span: Span)
}

/// Shape of a `contributes[T]` entry (docs/58 §4, docs/69 §14).
pub union ContribForm {
  /// `contributes[T] name = expr`: one value joins the collection.
  case CFSingle
  /// `contributes[T] each name = expr`: `expr` is a `List[T]` whose elements
  /// join the collection as one block, in list order.
  case CFEach
  /// `contributes[T] key "k" name = expr`: one value that joins the
  /// collection and is also reachable under `k` in the graph's
  /// `Map[String, T]` (named `<T>ByKey`).
  case CFKeyed(key: String, keySpan: Span)
}

pub union WireMember {
  case WMProvided(name: String, ty: TypeExpr, span: Span)
  case WMSingleton(name: String, ty: TypeExpr, init: Expr, span: Span)
  case WMScoped(scopeName: String, name: String, ty: TypeExpr, init: Expr, span: Span)
  case WMBind(iface: TypeExpr, provider: Expr, span: Span)
  case WMExpose(name: String, span: Span)
  case WMLocal(name: String, ty: Option[TypeExpr], init: Expr, span: Span)
  /// `[sealed] contributes[T] [each | key "k"] name = expr [wraps:/inside: other]`
  /// — one named entry of the ordered multi-value collection for `T`
  /// (docs/58 §4, D121; the `each` and `key` forms are docs/69 §14).
  case WMContributes(iface: TypeExpr, name: String, init: Expr, ordering: List[WireOrdering], isSealed: Bool, form: ContribForm, span: Span)
  /// `include Pkg.Module [as Alias] [{ adjustments }]` — splices a `pub wire`
  /// template into this wire (docs/58 §5, D121).  `hasBody` records whether
  /// the source wrote an (possibly empty) adjustment block, so the formatter
  /// can round-trip `include X { }` vs `include X` token-faithfully.
  case WMInclude(path: ModulePath, aliasName: Option[String], adjustments: List[IncludeAdjust], hasBody: Bool, span: Span)
  /// `overridable name, name, ...` — the template's allow-list of entries a
  /// consumer may replace or remove (docs/58 §5.5, D121).
  case WMOverridable(names: List[String], span: Span)
  /// `config Name from Pkg.Template { overrides }` declared inside a wire
  /// body — a config-template instantiation hoisted to module scope by the
  /// wire expander (docs/58 §5, D121).
  case WMConfigInst(decl: ConfigDecl, span: Span)
}

pub record WireDecl {
  name: String
  params: List[Param]
  members: List[WireMember]
  span: Span
}

pub record ScopeKindDecl {
  name: String
  span: Span
}

pub union ExternMember {
  case EMRecord(decl: RecordDecl)
  case EMExposedRec(decl: RecordDecl)
  case EMUnion(decl: UnionDecl)
  case EMEnum(decl: EnumDecl)
  case EMOpaque(decl: OpaqueTypeDecl)
  case EMSig(sig: FunctionSig)
  case EMTypeAlias(decl: TypeAliasDecl)
  case EMDistinctType(decl: DistinctTypeDecl)
}

/// An extern-package member together with the leading doc comments,
/// annotations, and `pub`/`internal` visibility the source wrote in front
/// of it.  The bare `ExternMember` union carries only the declaration; the
/// surrounding metadata lives here so the formatter can round-trip it.
pub record ExternMemberDecl {
  docComments: List[DocComment]
  annotations: List[Annotation]
  visibility: Option[Visibility]
  kind: ExternMember
  span: Span
}

pub record ExternPackageDecl {
  path: ModulePath
  annotations: List[Annotation]
  members: List[ExternMemberDecl]
  span: Span
}

pub record ExternTypeDecl {
  name: String
  generics: Option[GenericParams]
  clrName: String
  // True when the source spelled `clrName` as a quoted string literal
  // (`extern type X = "Foo.Bar"`), false for the unquoted dotted-path form
  // (`extern type X = Foo.Bar`, docs/47).  The formatter needs this to
  // preserve the source's chosen syntax rather than always canonicalizing
  // to one form (#5472) — `lyric fmt`'s loss-checker rejects an output that
  // silently rewrites a bare dotted path into a string literal.
  clrNameQuoted: Bool
  // True when the parser itself appended the `` `<arity> `` generic-arity
  // suffix to `clrName` (because the source's quoted string had no backtick
  // of its own) — false when the source already spelled the suffix out
  // explicitly, or when there's no suffix to speak of (unquoted form,
  // non-generic, or a synthetic decl with no formatter presence, #5476).
  // Distinguishing this from `clrName`'s own content is required because a
  // user-authored quoted string can legitimately end in exactly
  // `` `<arity> `` (matching what the parser would have appended anyway) —
  // the formatter cannot tell the two apart by string-inspection alone.
  arityAppended: Bool
  span: Span
}

/// `extern func <name>(<params>): <ret> = "<symbol>"` — a C-ABI foreign
/// function declaration for the native target (D-N-007).  `symbol` is the
/// bare C symbol name the native backend `declare`s and calls; parallel
/// to (not reusing) the BCL-specific `@externTarget` machinery.  Only
/// `_kernel_native/` packages may declare these (mode checker N0100).
pub record ExternFuncDecl {
  name: String
  params: List[Param]
  ret: Option[TypeExpr]
  symbol: String
  span: Span
}

pub record TestDecl {
  title: String
  body: Block
  span: Span
}

pub record PropertyDecl {
  title: String
  forAll: List[PropertyBinder]
  guardExpr: Option[Expr]
  body: Block
  span: Span
}

pub record FixtureDecl {
  name: String
  nameSpan: Span
  ty: Option[TypeExpr]
  init: Expr
  span: Span
  // ─────────────────────────────────────────────────────────────────────────────
  // §10. Items.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record ConstDecl {
  name: String
  ty: TypeExpr
  init: Expr
  span: Span
}

pub record ValDecl {
  pattern: Pattern
  ty: Option[TypeExpr]
  init: Expr
  span: Span
}

pub union ItemKind {
  case IConst(decl: ConstDecl)
  case IVal(decl: ValDecl)
  case IFunc(decl: FunctionDecl)
  case ITypeAlias(decl: TypeAliasDecl)
  case IDistinctType(decl: DistinctTypeDecl)
  case IRecord(decl: RecordDecl)
  case IExposedRec(decl: RecordDecl)
  case IUnion(decl: UnionDecl)
  case IEnum(decl: EnumDecl)
  case IOpaque(decl: OpaqueTypeDecl)
  case IProtected(decl: ProtectedTypeDecl)
  case IInterface(decl: InterfaceDecl)
  case IImpl(decl: ImplDecl)
  case IWire(decl: WireDecl)
  case IScopeKind(decl: ScopeKindDecl)
  case IExtern(decl: ExternPackageDecl)
  case IExternType(decl: ExternTypeDecl)
  /// `extern func ... = "symbol"` C-ABI declaration (native target, D-N-007).
  case IExternFunc(decl: ExternFuncDecl)
  case ITest(decl: TestDecl)
  case IProperty(decl: PropertyDecl)
  case IFixture(decl: FixtureDecl)
  /// Module-scope `config Name { ... }` per `docs/25-config-blocks.md` (D046).
  case IConfig(decl: ConfigDecl)
  /// Module-scope `aspect Name { ... }` per `docs/26-aspects.md` (D047).
  case IAspect(decl: AspectDecl)
  case IError
}

/// One field inside a `config { ... }` block (D046).  `default` is
/// `None` for required fields (the runtime aborts at startup if the
/// env var is unset / unparseable); a literal default of the
/// declared type otherwise.
pub record ConfigField {
  docComments: List[DocComment]
  // Leading then trailing, same shape and same reason as
  // `FieldDecl.annotations`/`trailingAnnotationCount` (#2280).
  annotations: List[Annotation]
  name: String
  ty: TypeExpr
  default: Option[Expr]
  span: Span
  trailingAnnotationCount: Int = 0
}

pub record ConfigDecl {
  name: String
  /// `config Name from Pkg.Template { ... }` — the config template this
  /// block instantiates (docs/58 §3, D121).  `None` for an ordinary
  /// (non-template-derived) config block and for `pub config` template
  /// declarations themselves.
  from: Option[ModulePath]
  fields: List[ConfigField]
  span: Span
}

/// `matches:` predicate for D047 aspect blocks.  All predicates within
/// a `matches:` clause are AND'd; the `except name in { ... }` exclusion
/// list lives on AspectDecl.
pub union AspectMatcher {
  case AMNameLike(glob: String, span: Span)
  /// `name in { fn1, fn2 }` — matches when the function's short name is one
  /// of the listed identifiers (set membership).  The positive counterpart
  /// of the `except name in { … }` exclusion list.
  case AMNameIn(names: List[String], span: Span)
  case AMAnnotated(annotName: String, span: Span)
  case AMVisibility(vis: String, span: Span)
  case AMSignatureReturns(typeGlob: String, span: Span)
}

/// One `name: Type` member of a `where TArgs has { ... }` row constraint
/// (docs/56).  `TArgs` is a fixed, compiler-recognised pseudo-name — never
/// a user-declared generic parameter — so this list is the row constraint's
/// entire surface: no nesting, no row variables the user can name.
pub record ArgsRowField {
  name: String
  ty: TypeExpr
  span: Span
}

pub record AspectAround {
  argsName: String
  retName: Option[String]
  /// `where TArgs has { field: Type, ... }` (docs/56 D115) — `None` when no
  /// row clause is present.  Gates B'-mode `args.<field>` access on a
  /// `from`-instance template: the weaver checks each matched function's
  /// parameter list against this field list at specialisation time (A0047
  /// on mismatch) instead of unconditionally rejecting `args.<field>` with
  /// A0046.
  argsRow: Option[List[ArgsRowField]]
  body: Block
  span: Span
}

pub record AspectDecl {
  name: String
  /// `from Pkg.Template` — present only on instantiation-form aspects (D051).
  from: Option[ModulePath]
  /// Anonymous `config { }` block inside the aspect body (D047/D051).
  config: List[ConfigField]
  /// Predicates that all must hold (AND) for a function to be matched.
  matches: List[AspectMatcher]
  /// Short names excluded from matching even when all predicates hold.
  exceptNames: List[String]
  around: Option[AspectAround]
  contracts: List[ContractClause]
  // §5 composition: requires:/ensures: on aspect body
  wraps: List[String]
  // §6 ordering: this aspect wraps the named aspects
  inside: List[String]
  // §6 ordering: this aspect runs inside the named aspects
  /// Source offset of the first `wraps:` / `inside:` clause, `-1` when the
  /// aspect has neither.  Lets the formatter keep the clause's source
  /// position relative to `matches:` (#8605).
  orderOffset: Int = -1
  span: Span
  // D046 / D047 self-hosted parser dispatch + bodies are added in
  // `parser_items.l` alongside the AST shapes above.
}

pub record Item {
  docComments: List[DocComment]
  annotations: List[Annotation]
  visibility: Option[Visibility]
  kind: ItemKind
  span: Span
  // ─────────────────────────────────────────────────────────────────────────────
  // §11. Imports and source file.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub record ImportItem {
  name: String
  asAlias: Option[String]
  span: Span
}

pub union ImportSelector {
  case ISSingle(item: ImportItem)
  case ISGroup(items: List[ImportItem])
}

pub record ImportDecl {
  path: ModulePath
  selector: Option[ImportSelector]
  asAlias: Option[String]
  isPubUse: Bool
  isExtern: Bool
  span: Span
}

pub record PackageDecl {
  path: ModulePath
  span: Span
}

/// One file of a package as written: its own header (docs/70 §4.1).  Its
/// items are the package's items whose span names this file.
pub record FileHeader {
  path: String
  moduleDoc: List[DocComment]
  fileAnnotations: List[Annotation]
  packageDecl: PackageDecl
  imports: List[ImportDecl]
  span: Span
  /// The package offset this file's offsets start at (see
  /// `Lyric.Lexer.Position`).
  offsetBase: Int
}

/// A package: its items and the header every file shares.  `imports` is
/// the union of the files' imports; `files` keeps each file's own, in the
/// order `fileId` numbers them.
pub record SourceFile {
  moduleDoc: List[DocComment]
  fileAnnotations: List[Annotation]
  packageDecl: PackageDecl
  imports: List[ImportDecl]
  items: List[Item]
  span: Span
  files: List[FileHeader]
}

pub record ParseResult {
  file: SourceFile
  diagnostics: List[Diagnostic]
  /// Concrete syntax tree — lossless red/green representation that
  /// preserves every byte of the original source (including comments
  /// and whitespace).  Built alongside the AST; downstream consumers
  /// that only care about semantics can ignore it, while a formatter
  /// or LSP walks it to render or refactor without losing trivia.
  /// See `parser_cst.l` for the data model and `nodeSourceText` for
  /// byte-faithful reconstruction.
  cst: GreenNode
  /// Original source string (post CR/LF normalisation by `lex`).
  /// Carried alongside the CST so callers can render token text via
  /// `tokenSourceText` / `nodeSourceText` without retaining the file
  /// contents themselves.
  source: String
}

// ─────────────────────────────────────────────────────────────────────────────
// §X. Same-package Option constructors for cross-package rewriters.
// ─────────────────────────────────────────────────────────────────────────────
/// Build `Some(around)` inside the declaring package.  The stage-0
/// bootstrap emitter miscompiles `Option[AspectAround]` construction in a
/// *third* package (e.g. `Lyric.AliasRewriter`): the resulting value
/// matches neither `Some` nor `None` in consuming packages, so an aspect
/// rebuilt by such a rewriter silently loses its `around` body and the
/// weaver stops matching it (#1298 investigation).  Routing the
/// construction through this helper keeps the generic instantiation in
/// `Lyric.Parser`, where the parser's own construction is known-good.
/// Bootstrap-emitter workaround -- expected to become dead code once the
/// stage-0 F# emitter is retired; see docs/23-fsharp-shim-elimination.md.
pub func someAspectAround(a: in AspectAround): Option[AspectAround] {
  Some(value = a)
}

/// The first annotation of `anns` whose (single-segment) name is `name`.
pub func findAnnotation(anns: in List[Annotation], name: in String): Option[Annotation] {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == name {
      return Some(value = a)
    }
  }
  None
}

/// The string of `@name("text")`: `a`'s one argument when it is a string
/// literal, None when it has none, several, or a non-string one.
pub func annotationStringArg(a: in Annotation): Option[String] {
  if a.args.count != 1 {
    return None
  }
  match a.args[0] {
    case ALiteral(value, _) -> match value { case AVString(s, _) -> Some(value = s); case _ -> None }
    case _ -> None
  }
}

/// The leading string literal of `@name("text", flag, ...)`: `a`'s first argument
/// when it is a string literal, None when it has none or a non-string one.
pub func annotationLeadingString(a: in Annotation): Option[String] {
  if a.args.count == 0 {
    return None
  }
  match a.args[0] {
    case ALiteral(value, _) -> match value { case AVString(s, _) -> Some(value = s); case _ -> None }
    case _ -> None
  }
}

/// The bare flags that follow the leading argument of `@name("text", flag, ...)`.
/// Any other trailing argument is spelled "?" so a caller can reject it.
pub func annotationTrailingFlags(a: in Annotation): List[String] {
  val flags: List[String] = newList()
  var i = 1
  while i < a.args.count {
    match a.args[i] {
      case ABare(n, _) -> flags.add(n)
      case _ -> flags.add("?")
    }
    i = i + 1
  }
  flags
}

// ─── Reserved compiler annotations ──────────────────────────────────────────
/// The prefix of every annotation name the compiler reserves for the markers
/// its own passes attach (`__lyric_origin`, `__lyric_self_resolved`, ...).
/// Source cannot spell one (P0346): each changes how a body is compiled.
pub func reservedAnnotationPrefix(): String {
  "__lyric_"
}

/// The reserved annotation naming the package a generic function was
/// declared in.  Its body is specialised into whichever package calls it, so
/// `Lyric.Mono` uses the origin to resolve QUALIFIED call sites
/// (`Pkg.f(...)`, `Pkg.f[T](...)`) to the right declaration, and codegen uses
/// it to resolve the unqualified names inside a specialised copy against the
/// declaring package's scope rather than the calling package's
/// (D-progress-946).
pub func originAnnotationName(): String {
  "__lyric_origin"
}

/// The reserved annotation listing the imports of the package a generic
/// function was declared in, beside `originAnnotationName()`: one string per
/// import, `P` for a whole import and `P::f` for each name imported
/// selectively.  A call in a specialised copy was type-checked in the
/// declaring package's scope, so `Lyric.Mono` breaks a tie between same-named
/// candidates by these imports, as the type checker did.
pub func originImportsAnnotationName(): String {
  "__lyric_origin_imports"
}

/// The reserved annotation `Lyric.SelfFields` puts on a member body whose
/// field references it wrote as `self.<name>` (#8264).  Every bare name left
/// in such a body is a binding of the body or a module-level name, so codegen
/// does not fall back to the receiver's fields for it.
pub func selfResolvedAnnotationName(): String {
  "__lyric_self_resolved"
}

/// True when `e` is the implicit receiver `Lyric.SelfFields` wrote in place
/// of a bare field reference (`count` read as `self.count`, #8264): a `self`
/// with an empty span.  A `self` the author wrote spans its four characters,
/// so the two never mix.  Passes that treat the two spellings differently
/// (the mode checker's V0015 does not check a bare field write) read it.
pub func isImplicitSelf(e: in Expr): Bool {
  match e.kind {
    case ESelf -> e.span.endPos.offset == e.span.startPos.offset
    case _ -> false
  }
}

/// The reserved annotation `Lyric.ImplDefaults` puts on the copy of an
/// interface default method it adds to an `impl`.  The copy's body was
/// written against the interface, which has no fields, so the target's fields
/// are not in its scope (#8264).
pub func inheritedDefaultAnnotationName(): String {
  "__lyric_inherited_default"
}

/// True when `anns` holds the reserved marker annotation `name`.
pub func hasMarkerAnnotation(anns: in List[Annotation], name: in String): Bool {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == name {
      return true
    }
  }
  false
}

/// `anns` with the reserved marker annotation `name` added once.
pub func withMarkerAnnotation(anns: in List[Annotation], name: in String, sp: in Span): List[Annotation] {
  if hasMarkerAnnotation(anns, name) {
    return anns
  }
  val acc: List[Annotation] = newList()
  for a in anns {
    acc.add(a)
  }
  val segs: List[String] = newList()
  segs.add(name)
  val noArgs: List[AnnotationArg] = newList()
  acc.add(Annotation(name = ModulePath(segments = segs, span = sp), args = noArgs, span = sp))
  acc
}

/// The origin package recorded by `Lyric.Mono.withOriginPkgMono`, or "".
pub func originPkgOf(anns: in List[Annotation]): String {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count == 1 and segs[0] == originAnnotationName() and anns[i].args.count == 1 {
      match anns[i].args[0] {
        case ALiteral(v, _) -> match v { case AVString(s, _) -> return s; case _ -> () }
        case _ -> ()
      }
    }
    i = i + 1
  }
  ""
}

/// A validated record `.copy(...)` call site, recorded by the type checker
/// (`SymbolTable.recordCopySites`) and desugared into a full constructor call
/// by `Lyric.Mono.desugarRecordCopiesFile` (docs/01 §2.4): the record's
/// constructor path (dotted; package-qualified when the record is imported),
/// its field names in declaration order, and the call's start offset.
/// `conflicting` marks a key two different validated sites shared (only
/// possible for synthesized, span-less code); such a site is reported, never
/// desugared by guesswork.
pub record RecordCopySite {
  recordName: String
  fields: List[String]
  /// Each field's type at the receiver's instantiation, when it has a source
  /// spelling at the use site; the desugar annotates the argument's temporary
  /// with it so a bare `None` or `newList()` argument is built at the field's
  /// type.
  fieldTypes: List[Option[TypeExpr]]
  startOffset: Int
  conflicting: Bool
}

/// Derived component-wise arithmetic on a homogeneous numeric record (D155):
/// `a + b` (or `a += b`) where both operands are one record type that
/// derives `Add` (or `Sub`).  `recordName` is the constructor path (qualified
/// by the declaring package when the record is imported), `fields` the
/// fields in declaration order, `recordType` the type to annotate the
/// operand temporaries with, and `op` the field-level operator.
pub record RecordArithSite {
  recordName: String
  fields: List[String]
  recordType: Option[TypeExpr]
  op: BinOp
}

/// `a == b` / `a != b` on a record that compares field by field (D164):
/// `paths` lists the member paths compared at the leaves (a nested
/// structural record expanded into its fields, a distinct type read through
/// `value`), `levelTypes` the type of each nested record the expansion goes
/// through, keyed by its dotted member path (`inner`, `inner.p`), so each
/// level is bound to a typed temporary, `recordType` the type to annotate the
/// operand temporaries with,
/// and `negate` is set for `!=`.
pub record RecordEqSite {
  paths: List[List[String]]
  levelTypes: Map[String, TypeExpr]
  recordType: Option[TypeExpr]
  negate: Bool
  /// The leaves of `paths` that are arrays, keyed by dotted path: they are
  /// compared element by element (D167), not with `==`.
  arrayLeaves: Map[String, ArrayEqSite]
  /// The leaves of `paths` that are a tuple, union or distinct type holding an
  /// array, keyed by dotted path: compared by their `EqShape`.
  wrapLeaves: Map[String, EqShape]
  /// The leaves of `paths` that are `Float`/`Double`, keyed by dotted path
  /// (true for a 32-bit `Float`): equal when `==` holds or both are `NaN`
  /// (D172).
  floatLeaves: Map[String, Bool]
}

/// How `==` compares one element of an array (D167): with the element
/// type's own `==`, through the `value` of a distinct type, as a structural
/// record, or, for an array of arrays, as a nested array.
pub union ArrayEqElem {
  case AEPlain
  case AEValue
  /// A `Float` (`single`) or `Double` element, read through `value` when
  /// `viaValue` is set: equal when `==` holds or both are `NaN` (D172).
  case AEFloat(viaValue: Bool, single: Bool)
  case AERecord(site: RecordEqSite)
  case AEArray(site: ArrayEqSite)
  case AEShape(shape: EqShape)
}

/// How `==` compares a value whose type is a tuple, a union (`Option` and
/// `Result` included) or a distinct type that holds an array (D167), where the
/// host's own equality would compare the array by reference.
pub union EqShape {
  case ESPlain
  /// A `Float` (`single`) or `Double`: equal when `==` holds or both are
  /// `NaN` (D172).
  case ESFloat(single: Bool)
  case ESArray(site: ArrayEqSite)
  case ESRecord(site: RecordEqSite)
  case ESDistinct(inner: EqShape)
  case ESTuple(elems: List[EqShape])
  case ESUnion(cases: List[EqUnionCase])
}

/// One case of a union compared by `ESUnion`: the path the case is written
/// with in a pattern, and how each payload field is compared.
pub record EqUnionCase {
  head: List[String]
  fields: List[EqShape]
}

/// `==` / `!=` on a value of `valueType` compared by `shape`.
pub record WrapEqSite {
  shape: EqShape
  valueType: Option[TypeExpr]
  negate: Bool
}

/// `a == b` / `a != b` on `array[len, T]` operands (D167): an element-wise
/// comparison of `len` elements; `arrayType` and `elemType` annotate the
/// operand and element temporaries, and `negate` is set for `!=`.
pub record ArrayEqSite {
  len: Int
  arrayType: Option[TypeExpr]
  elemType: Option[TypeExpr]
  elem: ArrayEqElem
  negate: Bool
}

/// An access `a[i]` on an `array[len, T]` (D167).  `elide` is set when the
/// index's type proves it lies in `0 ..< len`, so no bounds check is needed;
/// `unwrap` when the index is a distinct type read through `.value`, `wide`
/// when the integer is not an `Int` (range checked as a `Long`, then narrowed).
pub record ArrayIndexSite {
  len: Int
  elide: Bool
  unwrap: Bool
  wide: Bool
  /// The element type of a `buffer[T]` receiver, spelled for the lowering that
  /// binds a value to be stored before the write (docs/67 §4.4); `None` for an
  /// array and where the type cannot be spelled.
  elem: Option[TypeExpr] = None
}

/// The intrinsics `Lyric.TypeChecker` and `Lyric.ContractElaborator.lowerArrays`
/// spell array operations with (D167):
///
/// - `__lyric_array_fill[array[N, T]](z)` builds an `array[N, T]` of `N`
///   fresh evaluations of `z`;
/// - `__lyric_array_copy[array[N, T]](a)` is a copy of `a`, elements that are
///   arrays copied in turn;
/// - `a[__lyric_unchecked(i)]` is an access whose bounds the lowering has
///   already checked (or proven), so the backend emits no check of its own.
pub func arrayFillIntrinsic(): String = "__lyric_array_fill"

pub func arrayCopyIntrinsic(): String = "__lyric_array_copy"

/// The members `Std.Buffer` uses to move between a buffer and the `List` that
/// represents it on a managed target (D185); lowered to the identity.
pub func bufferAsListMember(): String = "__lyric_buffer_as_list"

pub func bufferFromListMember(): String = "__lyric_buffer_from_list"

/// `__lyric_buffer_items_copy[buffer[T]](items)` is a deep copy of a buffer
/// handle's storage, spelled by the write lowering and expanded to loops once
/// the backend's array representation is known.
pub func bufferItemsCopyIntrinsic(): String = "__lyric_buffer_items_copy"

/// `__lyric_buffer_unique(b)`: the buffer a write to the place `b` may modify
/// (the native backend's copy-on-write step, docs/67 §4.4).
pub func bufferUniqueIntrinsic(): String = "__lyric_buffer_unique"

pub func arrayUncheckedIntrinsic(): String = "__lyric_unchecked"

/// The reserved key that puts `Lyric.TypeAliasResolve.resolveAliasesInFile`
/// in its array-to-`List` mode: every `array[N, T]` type expression becomes
/// `List[T]`, for a backend whose arrays are lists.
pub func arraysAsListsKey(): String = "__lyric_arrays_as_lists"

/// The reserved key that, beside `arraysAsListsKey`, keeps an `array[N, T]`
/// whose element is a primitive (`primitiveArrayElement`) an array: the JVM
/// represents it as the matching typed Java array (#8041).
pub func primitiveArraysKey(): String = "__lyric_primitive_arrays"

/// The intrinsic a backend with typed primitive arrays builds a bracket
/// literal of an `array[N, T]` with: `__lyric_array_of[array[N, T]](e0, ...)`.
pub func arrayOfIntrinsic(): String = "__lyric_array_of"

/// Whether `te`, the element type of an `array[N, T]`, is one a JVM array
/// holds unboxed: `Int`, `Long`, `Float`, `Double`, `Byte`, `Bool`, `Char`,
/// `UInt`, `ULong`, `Nat`, or an inline range of one of them.
pub func primitiveArrayElement(te: in TypeExpr): Bool {
  match te.kind {
    case TParen(inner) -> primitiveArrayElement(inner)
    case TRef(p) -> p.segments.count == 1 and primitiveArrayElementName(p.segments[0])
    case TRefined(u, _) -> u.segments.count == 1 and primitiveArrayElementName(u.segments[0])
    case _ -> false
  }
}

func primitiveArrayElementName(n: in String): Bool {
  n == "Int" or n == "Long" or n == "Float" or n == "Double" or n == "Byte" or n == "Bool" or n == "Char" or n == "UInt" or
    n == "ULong" or
    n == "Nat"
}

/// The prefix of the keys that give `Lyric.TypeAliasResolve.resolveAliasesInFile`
/// the resolved length of an `array[N, T]` type expression: the key is the
/// prefix followed by `recordCopySiteKey` of the type expression and the value
/// an `array[<literal>, ()]` type carrying the length (D167).
pub func arrayLenMarkerPrefix(): String = "__lyric_alen:"

/// Value-generic records (D169) in `Lyric.TypeAliasResolve`'s alias map:
/// - `valueRecordMarkerPrefix() + name` marks the record `name`, as a
///   `name[...]` type whose arguments are a `TAValue` at each value generic
///   parameter's position and a `TAType` at each type parameter's;
/// - `valueArgMarkerPrefix() + recordCopySiteKey(span)` gives the length a
///   constant argument at `span` folds to, as `array[<literal>, ()]`;
/// - `valueRecordUsePrefix() + specName` is added by the pass for each
///   specialisation it names, as `name[<lengths>]`.
/// The pass renames each instance with literal lengths to its
/// specialisation (`valueRecordSpecName`), and each construction marked
/// `name[<lengths>](...)` to a construction of it.
pub func valueRecordMarkerPrefix(): String = "__lyric_vrec:"

pub func valueArgMarkerPrefix(): String = "__lyric_varg:"

pub func valueRecordUsePrefix(): String = "__lyric_vuse:"

/// Present in the alias map when the target erases value parameters (D173):
/// each instance `name[<args>]` becomes `name` over its type arguments only,
/// and each marked construction a construction of `name`, with no
/// specialisation.  The marked records may be declared in another package,
/// so a qualified head is matched by its last segment.
pub func valueRecordEraseKey(): String = "__lyric_verase"

/// The specialisation of value-generic record `name` at `lengths` (D169):
/// `FixedVec__V3`, `Grid__V4__V2`.
pub func valueRecordSpecName(name: in String, lengths: in List[Int]): String {
  var s = name
  for n in lengths {
    s = s + "__V" + toString(n)
  }
  s
}

/// An `array[len, T]` operand whose spelled type the array lowering needs
/// (a `for` iterable, a `.toSlice()` receiver, a copied place read).
pub record ArraySite {
  len: Int
  arrayType: Option[TypeExpr]
  elemType: Option[TypeExpr]
  span: Span
}

/// The types of the temporaries an overflow-checked compound assignment
/// (`xs[f()] += 1`, `g().count += 1`, D163) binds its target's receiver and
/// index to, so the target is evaluated once.  `None` where the target has
/// no such part (a field target has no index).
pub record CompoundTemps {
  recvType: Option[TypeExpr]
  indexType: Option[TypeExpr]
  arrayChain: Bool
}

/// A reference to another package's function used as a VALUE (not called),
/// recorded by the type checker (`SymbolTable.funcRefSites`, keyed by
/// `recordCopySiteKey` of the reference's span) and desugared by
/// `Lyric.Mono.desugarRecordCopiesFile` into the typed forwarding lambda
/// `{ p0: T0, ... -> Pkg.f(p0, ...) }`: `calleeSegs` is the function's
/// package path plus its name, `paramTypes` its parameter types rendered
/// fully qualified.
pub record FuncRefSite {
  calleeSegs: List[String]
  paramTypes: List[TypeExpr]
  /// The function's result type rendered the same way, when it has one.
  retType: Option[TypeExpr]
  startOffset: Int
}

/// An expression the type checker converted implicitly, made explicit as
/// `expr.<method>()` by `Lyric.Mono.desugarCheckedFile`: a numeric widening
/// the backends cannot see (`Int` for a `Long` parameter of a call through a
/// function value, D-progress-964; a widening to `ULong`, #7805), or the
/// identity `.toUInt()`/`.toULong()` on a `UInt`/`ULong` operand whose
/// lowering depends on signedness (#7812).
/// A value the type checker found flowing into an inline range type at a
/// position nothing else checks (#8031): a record or union field, an element,
/// an argument through a function value.  `Lyric.ContractElaborator`
/// wraps the value in a range check that fails with
/// `RangeViolated: <subject> must be in <type>`.  `lo`/`hi` are the folded
/// integer bounds (`None` when a bound is open or not an integer, when the
/// bounds of `source` are read instead).
pub record RangeCheckSite {
  subject: String
  source: TypeExpr
  lo: Option[Long]
  hi: Option[Long]
  hiInclusive: Bool
}

pub record ArgConversionSite {
  method: String
  startOffset: Int
}

/// The `ArgConversionSite.method` marking an unsuffixed float literal that
/// adopts `Float` from its context (D155): it is rewritten to its `f32` form
/// rather than wrapped in a conversion call.
pub func floatLiteralSiteMethod(): String = "__f32_literal"

/// The `ArgConversionSite.method` marking an unsuffixed integer literal that
/// adopts `Byte`, `UInt` or `ULong` from its context (#7841): it is rewritten
/// to its `u8`/`u32`/`u64` form, so every backend sizes the constant by the
/// type it initialises.
pub func intLiteralSiteMethod(suffix: in IntSuffix): String {
  match suffix {
    case U8 -> "__u8_literal"
    case U32 -> "__u32_literal"
    case U64 -> "__u64_literal"
    case _ -> ""
  }
}

/// The suffix an `intLiteralSiteMethod` site gives its literal.
pub func intLiteralSiteSuffix(method: in String): Option[IntSuffix] {
  if method == "__u8_literal" {
    Some(value = U8)
  } else if method == "__u32_literal" {
    Some(value = U32)
  } else if method == "__u64_literal" {
    Some(value = U64)
  } else {
    None
  }
}

/// A call through a function value that the type checker typed: `calleeType`
/// is the callee's checked function type spelled as source.  A backend that
/// erases function values to a uniform boxed delegate must know a call's
/// result type to unbox it, whatever bound the callee (a loop variable, a
/// pattern, a list element), so `Lyric.Mono.desugarCheckedFile` binds the
/// callee to a local annotated with this type and calls that (#7716).
/// `rendered` identifies the type; two checked calls sharing one source
/// position (synthesized code) with different types are `conflicting` and
/// left as written.
pub record FuncValueCallSite {
  calleeType: TypeExpr
  rendered: String
  conflicting: Bool
  startOffset: Int
}

/// A name a tuple pattern binds, with the element type the type checker gave
/// it spelled as source.  Both backends represent a tuple as a list of boxed
/// elements, so an element read back through a pattern is an erased object
/// unless the backend can see the tuple's element types at that point (a
/// `for` over a list, a tuple parameter, a nested tuple); `Lyric.Mono.
/// desugarCheckedFile` binds the pattern position to a fresh name and the
/// source name to a local annotated with this type (#7728, #7730).  The
/// variable of a `for` over a generator is recorded the same way: the JVM
/// reads each generated element back through an erased iterator (#7750).
/// `rendered` identifies the type; two checked patterns sharing one source
/// position (synthesized code) with different types are `conflicting` and
/// left as written.
pub record TuplePatternBindingSite {
  bindingType: TypeExpr
  rendered: String
  conflicting: Bool
  startOffset: Int
}

/// A list literal the type checker typed with no collection type expected
/// of it, with its checked type (`slice[<joined element type>]`) spelled as
/// source.  A backend with reified generics (MSIL) has no type to build such
/// a literal at, so it built `[Some(1), None]` as a `List<object>` of an
/// `Option<int>` and an `Option<object>`, and read its elements back as
/// `object`; `Lyric.Mono.desugarCheckedFile` binds the literal to a local
/// annotated with this type (#7818).  `rendered` identifies the type; a
/// literal also checked where a `List` is expected, or two checked literals
/// sharing one source position (synthesized code) with different types, are
/// `conflicting` and left as written.  A literal that is an element of
/// another bracket literal whose elements are slices (`[[1], [5, 6]]` as a
/// `List[slice[Int]]`) is recorded too, at its slice type, with
/// `shapeRequired` set: the enclosing literal says nothing of its elements'
/// shape where it is built, so a backend that builds a bracket literal as a
/// list until its position says otherwise (the JVM) binds such a literal
/// even when it binds no other (#8192).
pub record ListLiteralTypeSite {
  literalType: TypeExpr
  rendered: String
  conflicting: Bool
  startOffset: Int
  shapeRequired: Bool
}

/// An operand evaluated before an `await` or a `?` in the same expression,
/// with the type the type checker gave its position spelled as source.
/// `Lyric.AwaitHoist` and `Lyric.Propagate`'s hoist bind such an operand to a
/// fresh local, which had no annotation, so a backend with reified generics
/// built a hoisted `None`, `Ok(2)` or `newList()` from the value alone
/// (`Option<object>` for a `None` passed as an `Option[Int]`).
/// `Lyric.Mono.desugarCheckedFile` binds the operand to a local annotated
/// with this type, which the hoist keeps on its fresh local (#7823).  An
/// argument of a generic constructor whose own type is open (`None` for an
/// `Option[T]` field) is recorded the same way, since a backend with reified
/// generics builds it before choosing the constructor's instantiation
/// (#7844).  Two checks of one source position with different types
/// (synthesized code) are `conflicting` and left as written.
///
/// `operandKind` is the operand's `exprKindTag`: synthesized code can give
/// one span to an expression and the expressions inside it (the
/// `buildInfo()` accessor gives its `BuildInfo(...)` call and the call's
/// `features` list literal the file's span), so a site applies only to an
/// expression of the kind it was recorded for, and two recorded for one
/// span at different kinds are `conflicting`.
pub record HoistOperandTypeSite {
  operandType: TypeExpr
  rendered: String
  conflicting: Bool
  startOffset: Int
  operandKind: String
}

/// The name of `e`'s expression form (`"EList"`, `"ECall"`, ...), which
/// tells apart expressions that share one span (see `HoistOperandTypeSite`).
pub func exprKindTag(e: in Expr): String {
  match e.kind {
    case ELiteral(_) -> "ELiteral"
    case EInterpolated(_) -> "EInterpolated"
    case EPath(_) -> "EPath"
    case EParen(_) -> "EParen"
    case ETuple(_) -> "ETuple"
    case EList(_) -> "EList"
    case EIf(_, _, _, _) -> "EIf"
    case EMatch(_, _) -> "EMatch"
    case EAwait(_) -> "EAwait"
    case EYield(_) -> "EYield"
    case ESpawn(_) -> "ESpawn"
    case ETry(_) -> "ETry"
    case EOld(_) -> "EOld"
    case EForall(_, _, _, _) -> "EForall"
    case EExists(_, _, _, _) -> "EExists"
    case ESelf -> "ESelf"
    case EResult -> "EResult"
    case ELambda(_, _) -> "ELambda"
    case ECall(_, _) -> "ECall"
    case ETypeApp(_, _) -> "ETypeApp"
    case EIndex(_, _) -> "EIndex"
    case EMember(_, _) -> "EMember"
    case EPropagate(_) -> "EPropagate"
    case EPrefix(_, _) -> "EPrefix"
    case EBinop(_, _, _) -> "EBinop"
    case ERange(_) -> "ERange"
    case EAssign(_, _, _) -> "EAssign"
    case EBlock(_) -> "EBlock"
    case EUnsafe(_) -> "EUnsafe"
    case EError -> "EError"
  }
}

/// A `?` whose operand's error type widens to the enclosing function's
/// (`Int` into a `Result[_, Long]`, #8181): `Lyric.Propagate` binds the
/// operand's error to a local of type `fromType` and re-wraps
/// `<local>.<method>()`, so every backend converts a value of a known type
/// (the JVM reads an erased payload as `fromType` first).
pub record PropagateErrWidening {
  method: String
  fromType: TypeExpr
}

/// A call whose arguments must be evaluated into temporaries, left to right
/// as written, before they are passed in parameter order (D171): the
/// backends evaluate them in parameter order, and here that is observably
/// different (`callArgsNeedSourceOrder`).  `bound[i]` says whether argument
/// `i` is evaluated into a temporary; an inert one (`exprIsInert`) and the
/// place an `out`/`inout` argument names are left in the call.  `bindRecv`
/// says whether the method call's receiver, which runs before every
/// argument, is evaluated into one too.  `byRef[i]` says whether argument `i`
/// is passed to an `out`/`inout` parameter: the computed indices of such a
/// place left in the call are evaluated into temporaries at its position,
/// while a by-value argument left in the call runs there whole (#8171).
/// `elemCopy[i]` says whether argument `i` is an element of an array passed
/// to an `out`/`inout` parameter (#8180): it is copied into a temporary,
/// typed `elemTypes[i]` when `elemTyped[i]`, after every argument has run,
/// the call writes the temporary, and the temporary is stored back into the
/// element after the call.  `resultKind` is the call's result: 0 a value,
/// kept in a temporary across the store, 1 `Unit`, 2 `Never` (no store).
/// The temporary is annotated with `resultType`'s one entry, when it has one
/// (a generic
/// instantiation, which a backend with reified generics cannot recover from
/// the call alone, #7823).
/// `Lyric.Mono.desugarCheckedFile` rewrites the call, keyed by
/// `recordCopySiteKey` of its span.
pub record ArgOrderSite {
  bound: List[Bool]
  byRef: List[Bool]
  bindRecv: Bool
  startOffset: Int
  elemCopy: List[Bool] = newList()
  elemTypes: List[TypeExpr] = newList()
  elemTyped: List[Bool] = newList()
  resultKind: Int = 0
  resultType: List[TypeExpr] = newList()
}

/// The type arguments the type checker resolved for a call to a generic
/// function, spelled as source, in the order of the callee's `typeParams`.
/// `Lyric.Mono` infers a call's type arguments from its argument
/// expressions, which it cannot always type (a lambda whose body reads an
/// unannotated module `val`, or ends in an `if` or a block); it falls back to
/// these, so such a call specialises instead of failing with `M0002` (#7865).
/// Two checks of one call at different type arguments are `conflicting` and
/// never used. A call in a generic body whose type arguments name the body's
/// own type parameters is `mentionsVars`: the arguments are only meaningful
/// to a pass that substitutes those parameters (the native lambda spelling,
/// #8301), so `Lyric.Mono`'s fallback does not read it.
pub record GenericCallTypeArgsSite {
  typeParams: List[String]
  typeArgs: List[TypeExpr]
  rendered: String
  conflicting: Bool
  mentionsVars: Bool = false
}

/// The types a lambda's unannotated parameters took from the function type
/// the type checker checked the lambda against, spelled as source, in
/// parameter order; `known[i]` is false for a parameter that is annotated or
/// whose type is not closed.  A backend that types an unannotated parameter
/// from the lambda alone erases it (the JVM's `Object`), so a method call or a
/// widening on it fails there; `Lyric.Mono` writes each known type onto its
/// parameter as the annotation (#7865).  Two checks of one lambda that type a
/// parameter differently are `conflicting` and left as written.
pub record LambdaParamTypesSite {
  paramTypes: List[TypeExpr]
  known: List[Bool]
  rendered: String
  conflicting: Bool
}

/// The key of a record-copy call site: its span's start and end offsets.
pub func recordCopySiteKey(sp: in Span): String = spanKey(sp)

/// The `SymbolTable.memberRecvClasses` key of a method call whose receiver,
/// at `sp`, is the stdlib `List` (#8668): its own prefix keeps it apart from
/// the receiver-class entry of the same span.
pub func stdListRecvSiteKey(sp: in Span): String = "stdlist|" + spanKey(sp)

/// The `SymbolTable.memberRecvClasses` key of a call through a generic interface
/// whose result type the instantiation fixes (`Holder[Int].get()`, #9459): the
/// value is the result's primitive name (`Int`, `String`, ...).  The JVM erases
/// the interface method's result to `Object`; codegen narrows it to this type
/// right after the call, so an operator over the result sees the concrete type.
pub func ifaceResultSiteKey(sp: in Span): String = "ifaceres|" + spanKey(sp)

/// The key of a method call site in `SymbolTable.methodCallArities`: the
/// span of its callee with any parentheses or explicit type arguments
/// removed (`o.m`, or `m` for a bare call to a sibling method), and the
/// method's name, so that every backend finds the entry from the callee it
/// dispatches on (#7828).
pub func methodCallSiteKey(callee: in Expr): String {
  match callee.kind {
    case EParen(inner) -> methodCallSiteKey(inner)
    case ETypeApp(inner, _) -> methodCallSiteKey(inner)
    case EMember(_, name) -> recordCopySiteKey(callee.span) + ":" + name
    case EPath(path) -> methodCallPathKey(path)
    case _ -> recordCopySiteKey(callee.span)
  }
}

/// `methodCallSiteKey` of a bare call to a sibling method, from its path.
pub func methodCallPathKey(path: in ModulePath): String {
  val last = if path.segments.count == 0 { "" } else { path.segments[path.segments.count - 1] }
  recordCopySiteKey(path.span) + ":" + last
}

/// The number of parameters in a rendered DefPath `Pkg::name(P1,P2)` (or its
/// tail `name(P1,P2)`), counted at the top nesting level: `Map[String,Int]`,
/// `(A,B)` and `(Int)->Int` are one parameter each.  -1 when there is no
/// parameter list.  The `>` of a function type's `->` closes nothing.
pub func defPathParamCount(dp: in String): Int {
  val open = match Str.indexOf(dp, "(") { case Some(i) -> i; case None -> return -1 }
  if not Str.endsWith(dp, ")") {
    return -1
  }
  val inner = Str.substring(dp, open + 1, dp.length - open - 2)
  if inner.length == 0 {
    return 0
  }
  var depth = 0
  var n = 1
  var i = 0
  while i < inner.length {
    val c = Str.substring(inner, i, 1)
    if c == "[" or c == "(" {
      depth = depth + 1
    } else if c == "]" or c == ")" {
      depth = depth - 1
    } else if c == "," and depth == 0 {
      n = n + 1
    }
    i = i + 1
  }
  n
}

/// The callee a method call binds to, as the type checker resolved it: a
/// dot-named function (`func T.m(self, ...)`) or the receiver type's own
/// method, and its parameter count with the receiver not counted.
pub record MethodCallTarget {
  dotNamed: Bool
  arity: Int
}

/// The `SymbolTable.methodCallArities` entry for a call resolved to
/// `target`: its parameter count for the type's own method, and `-1 - count`
/// for a dot-named function (#7828, #8098).
pub func methodCallTargetCode(target: in MethodCallTarget): Int {
  if target.dotNamed {
    -1 - target.arity
  } else {
    target.arity
  }
}

/// The callee a method call binds to: the one the type checker resolved
/// (`arities`, from `SymbolTable.methodCallArities`, under the call's
/// `methodCallSiteKey`), else the type's own method taking the `written`
/// number of arguments.  Every backend dispatches the call to it, keying a
/// method's overloads by its parameter count (#7828) and taking a dot-named
/// function over a same-named method of the type when the checker resolved
/// the call to it (#8098).
pub func methodCallTarget(arities: in Map[String, Int], siteKey: in String, written: in Int): MethodCallTarget {
  match mapGet(arities, siteKey) {
    case Some(code) -> if code < 0 {
      MethodCallTarget(dotNamed = true, arity = -1 - code)
    } else {
      MethodCallTarget(dotNamed = false, arity = code)
    }
    case None -> MethodCallTarget(dotNamed = false, arity = written)
  }
}

/// `methodCallTarget`'s parameter count.
pub func methodCallArity(arities: in Map[String, Int], siteKey: in String, written: in Int): Int {
  methodCallTarget(arities, siteKey, written).arity
}

/// A call's arguments in the callee's parameter order with every omitted
/// defaulted parameter filled from its declared default: the argument list
/// every backend lowers, whatever the callee is (a free function, a record,
/// `impl` or interface method, a dot-named or protected-type member, #1503,
/// #7820).  `paramNames` and `defaults` describe the callee's parameters
/// after the first `skip` (a method's receiver, when the parameter lists
/// include it; the receiver itself is never among `args`).  Arguments pair
/// with parameters as the type checker pairs them: each named argument goes
/// to its parameter, then the positional ones fill the free parameters left
/// to right.  The type checker rejects every call whose arguments cannot be
/// paired this way (T0042: too many arguments, a name naming no parameter or
/// given twice or after a positional argument took its parameter, a
/// parameter with no default left unsupplied; #7820, #7846), so reaching a
/// backend with one is a compiler bug, reported by `panic` rather than
/// lowered as some backend-specific guess.  `callee` names the function the
/// backend resolved the call to, for that message.  A named argument
/// followed by a positional one (`f(b = 1, 2)`) is accepted: the positional
/// one takes the first parameter left free.  `lyric prove` pairs through
/// `pairCallArgs` the same way; `verifier_self_test.l` pins the two together.
pub func argsWithDefaults(
  callee: in String,
  paramNames: in List[String],
  defaults: in List[Option[Expr]],
  skip: in Int,
  args: in List[CallArg],
): List[CallArg] {
  val total = paramNames.count - skip
  if total < 0 or defaults.count != paramNames.count {
    panic(
      "internal compiler error: the parameters registered for '" + callee + "' are inconsistent: " +
        toString(paramNames.count) +
        " parameter name(s), " +
        toString(defaults.count) +
        " default slot(s), skipping " +
        toString(skip)
    )
  }
  val slots: List[Int] = match pairCallArgs(paramNames, skip, args) {
    case Ok(paired) -> paired
    case Err(why) -> {
      unpairableCallArgs(callee, why, paramNames)
      newList()
    }
  }
  val filled: List[CallArg] = newList()
  var k = 0
  while k < total {
    if slots[k] >= 0 {
      filled.add(args[slots[k]])
    } else {
      match defaults[skip + k] {
        case Some(d) -> filled.add(CAPositional(expr = d))
        case None -> unpairableCallArgs(
          callee,
          "parameter '" + paramNames[skip + k] + "' has no argument and no default",
          paramNames
        )
      }
    }
    k = k + 1
  }
  filled
}

/// Pair a call's arguments with the callee's parameters after the first
/// `skip`, as the type checker pairs them (`argsWithDefaults`): each named
/// argument goes to its parameter, then the positional ones fill the free
/// parameters left to right.  The result holds, for each of those
/// parameters in order, the index in `args` of its argument, or -1 when the
/// call leaves it out.  `Err` says why the arguments cannot be paired.  For a
/// consumer that sees calls the type checker has not accepted (`lyric
/// prove`, #7873), where `argsWithDefaults` would treat that as a compiler
/// bug.
pub func pairCallArgs(paramNames: in List[String], skip: in Int, args: in List[CallArg]): Result[List[Int], String] {
  val total = paramNames.count - skip
  if total < 0 {
    return Err(error = "the parameter list is shorter than its receiver prefix")
  }
  if args.count > total {
    return Err(error = "expected at most " + toString(total) + " argument(s), got " + toString(args.count))
  }
  val slots: List[Int] = newList()
  var s = 0
  while s < total {
    slots.add(-1)
    s = s + 1
  }
  var ai = 0
  while ai < args.count {
    match args[ai] {
      case CANamed(nm, _, _) -> {
        var found = -1
        var pi = 0
        while pi < total and found < 0 {
          if paramNames[skip + pi] == nm {
            found = pi
          }
          pi = pi + 1
        }
        if found < 0 {
          return Err(error = "no parameter named '" + nm + "'")
        }
        if slots[found] >= 0 {
          return Err(error = "parameter '" + nm + "' is given more than once")
        }
        slots[found] = ai
      }
      case CAPositional(_) -> ()
    }
    ai = ai + 1
  }
  var next = 0
  ai = 0
  while ai < args.count {
    match args[ai] {
      case CAPositional(_) -> {
        while next < total and slots[next] >= 0 {
          next = next + 1
        }
        if next >= total {
          return Err(error = "a positional argument has no free parameter")
        }
        slots[next] = ai
        next = next + 1
      }
      case CANamed(_, _, _) -> ()
    }
    ai = ai + 1
  }
  Ok(value = slots)
}

/// How many of a callee's parameters after the first `skip` a call leaves to
/// their defaults, or -1 when the call does not fit it: the arguments cannot
/// be paired (`pairCallArgs`) or a parameter left out has no default.
/// `hasDefault[k]` says whether parameter `k` of `paramNames` has a default.
/// This is the shape of a call against a declaration, which the overload rule
/// of calls resolving through defaults compares (#8355, D210): every
/// consumer (type checker, `Lyric.Mono`, mode, stability and verifier
/// checks) decides which declaration a call binds from it.
pub func callDefaultsFilled(
  paramNames: in List[String], hasDefault: in List[Bool], skip: in Int, args: in List[CallArg]
): Int {
  if hasDefault.count != paramNames.count {
    return -1
  }
  val slots: List[Int] = match pairCallArgs(paramNames, skip, args) {
    case Ok(paired) -> paired
    case Err(_) -> return -1
  }
  var filled = 0
  var k = 0
  while k < slots.count {
    if slots[k] < 0 {
      if not hasDefault[skip + k] {
        return -1
      }
      filled = filled + 1
    }
    k = k + 1
  }
  filled
}

/// The positions in `fills` (`callDefaultsFilled` of each candidate
/// declaration, -1 for one the call does not fit) of the declarations a call
/// binds before their parameter types are looked at: those leaving the fewest
/// parameters to their defaults.  A declaration the call supplies in full
/// (0) wins over every one filling a default, and a declaration is not
/// chosen for the types of its parameters over one that fills fewer
/// defaults.  Empty when the call fits none.
pub func fewestDefaultsCandidates(fills: in List[Int]): List[Int] {
  var best = -1
  for f in fills {
    if f >= 0 and (best < 0 or f < best) {
      best = f
    }
  }
  val chosen: List[Int] = newList()
  if best < 0 {
    return chosen
  }
  var i = 0
  while i < fills.count {
    if fills[i] == best {
      chosen.add(i)
    }
    i = i + 1
  }
  chosen
}

/// Whether evaluating `e` can neither cause an effect nor observe one, so
/// it gives the same value wherever it runs among a call's arguments
/// (D171): a literal, a negated literal, a lambda (building a closure runs
/// none of its body) and a name.  A caller that sees locals decides for
/// itself whether a single-segment name is a binding that can change.
pub func exprIsInert(e: in Expr): Bool {
  match e.kind {
    case ELiteral(_) -> true
    case ELambda(_, _) -> true
    case EPath(_) -> true
    case EParen(inner) -> exprIsInert(inner)
    case EPrefix(op, operand) -> match op {
      case PreNeg -> match operand.kind { case ELiteral(_) -> true; case _ -> false }
      case _ -> false
    }
    case _ -> false
  }
}

/// Whether a call must evaluate its explicit arguments into temporaries,
/// left to right as written, before passing them in parameter order (D171).
/// `slots` pairs each parameter with its argument (`pairCallArgs`: an index
/// into the call's `argCount` arguments, or -1 for an omitted parameter),
/// `argEffect[i]` says whether argument `i` may cause or observe an effect,
/// and `defaultEffect[k]` whether parameter `k`'s default may.  The backends
/// evaluate a call's arguments, and the defaults of the omitted parameters,
/// in parameter order; that differs observably from source order, with every
/// default after every explicit argument, exactly when two of those effectful
/// evaluations meet in the other order.
pub func callArgsNeedSourceOrder(
  slots: in List[Int],
  argCount: in Int,
  argEffect: in List[Bool],
  defaultEffect: in List[Bool],
): Bool {
  var latest = -1
  var k = 0
  while k < slots.count {
    val ai = slots[k]
    val pos = if ai >= 0 { ai } else { argCount }
    val effect = if ai >= 0 {
      ai < argEffect.count and argEffect[ai]
    } else {
      k < defaultEffect.count and defaultEffect[k]
    }
    if effect {
      if pos < latest {
        return true
      }
      latest = pos
    }
    k = k + 1
  }
  false
}

func unpairableCallArgs(callee: in String, why: in String, paramNames: in List[String]): Unit {
  var names = ""
  for nm in paramNames {
    names = if names.length == 0 { nm } else { names + ", " + nm }
  }
  panic(
    "internal compiler error: a call to '" + callee + "' (parameters: " + names +
      ") reached code generation with arguments " +
      "the type checker should have rejected (T0042): " +
      why
  )
}

/// The kind of callable a default thunk belongs to (`defaultThunkName`).
pub union DefaultThunkKind {
  /// A free function, or a dot-named one (`func T.m`): no owner.
  case DTFunction
  /// A method of a record or exposed record: the owner is the type.
  case DTRecordMethod
  /// An interface member: the owner is the interface.
  case DTInterfaceMember
  /// An `impl` method: the owner is the target type, then the interface.
  case DTImplMethod
  /// An `entry` or `func` of a protected type: the owner is the type.
  case DTProtectedMember
}

/// The name of the thunk a package compiles the default of parameter
/// `param` of one of its public callables into (`Lyric.ContractElaborator.
/// synthesizeDefaultThunks`, #7827); `params` are the callable's parameters,
/// receiver included.  The synthesiser and the contract renderer both
/// compute it from the declaration, so it does not depend on declaration
/// order.
///
/// The encoding is injective (#8085, #8097): after the prefix come a letter
/// for the kind (`f`, `m`, `i`, `p`), the owner's names, the callable's name
/// split at its dots, the parameter count and each parameter's type
/// (`thunkTypeKey`), then the parameter's name.  Every name is written as
/// its length, `_` and its text, every list as its count and `_` before its
/// items, and every type starts with a letter for its form, so no two
/// distinct callables, overloads or parameters share a thunk:
/// `func scaled(self: in Acc, k: in Int = 3)` in `record Acc` is
/// `__lyric_default__m1_3_Acc1_6_scaled2_r1_3_Accr1_3_Int1_k`, and the
/// dot-named `func Acc.scaled` with the same parameters is
/// `__lyric_default__f0_2_3_Acc6_scaled2_r1_3_Accr1_3_Int1_k`.
pub func defaultThunkName(
  kind: in DefaultThunkKind,
  owner: in List[String],
  callable: in String,
  params: in List[Param],
  param: in String,
): String {
  val kindKey = match kind {
    case DTFunction -> "f"
    case DTRecordMethod -> "m"
    case DTInterfaceMember -> "i"
    case DTImplMethod -> "p"
    case DTProtectedMember -> "q"
  }
  var acc = defaultThunkPrefix() + kindKey + thunkNamesKey(owner) + thunkNamesKey(dottedSegments(callable)) +
    thunkCountKey(params.count)
  for p in params {
    acc = acc + thunkTypeKey(p.ty)
  }
  acc + thunkNameKey(param)
}

/// True when an `impl` is generic: it declares type parameters, or its
/// target is a generic type's instantiation.  Such an impl's methods export
/// no default thunks (D168 item 4, #8099).
pub func implIsGeneric(decl: in ImplDecl): Bool {
  val ownGenerics = match decl.generics { case Some(gps) -> gps.params.count > 0; case None -> false }
  ownGenerics or (match decl.target.kind { case TGenericApp(_, _) -> true; case _ -> false })
}

/// The prefix every `defaultThunkName` starts with.
pub func defaultThunkPrefix(): String {
  "__lyric_default__"
}

/// The thunk name a contract gives a default that has no thunk (its type
/// names a type parameter or `Self`, #8076): no real `defaultThunkName`
/// can equal it, since those continue with a kind letter and a length.  A
/// consumer that omits such an argument is told the default exists but
/// cannot be used across the package boundary (T0218).
pub func unexportedDefaultThunkName(): String {
  defaultThunkPrefix() + "unexported"
}

/// True when `e` is the call a contract writes for a default that has no
/// thunk (`unexportedDefaultThunkName`).
pub func isUnexportedDefaultCall(e: in Expr): Bool {
  match stripExprParens(e).kind {
    case ECall(fn, args) -> args.count == 0 and
      (
        match fn.kind {
          case EPath(p) -> p.segments.count > 0 and
            p.segments[p.segments.count - 1] == unexportedDefaultThunkName()
          case EMember(_, m) -> m == unexportedDefaultThunkName()
          case _ -> false
        }
      )
    case _ -> false
  }
}

// `name`'s dot-separated parts (`Acc.scaled` -> `Acc`, `scaled`).
func dottedSegments(name: in String): List[String] {
  val acc: List[String] = newList()
  for part in Str.split(name, ".") {
    acc.add(part)
  }
  acc
}

func thunkTypeArgKey(a: in TypeArg): String {
  match a {
    case TAType(t) -> "t" + thunkTypeKey(t)
    case TAValue(e) -> "v" + thunkExprKey(e)
  }
}

func thunkRangeKey(r: in RangeBound): String {
  match r {
    case RBClosed(lo, hi) -> "c" + thunkExprKey(lo) + thunkExprKey(hi)
    case RBHalfOpen(lo, hi, _) -> "h" + thunkExprKey(lo) + thunkExprKey(hi)
    case RBLowerOpen(hi) -> "l" + thunkExprKey(hi)
    case RBUpperOpen(lo) -> "u" + thunkExprKey(lo)
  }
}

/// The `defaultThunkName` spelling of an expression a type may hold (an
/// array length, a value type argument, a range bound): a letter for its
/// form, then its parts (`i` integer literal with its suffix, `f`
/// floating-point literal, `h` character, `b` boolean, `p` name, `m` member,
/// `s` string, `u` unit, `g` negation, `k` logical not, `y` binary
/// operator, `c` call, `t` tuple; parentheses add nothing).  Every form a
/// compile-time constant (T0160) can take has its own spelling; `z` stands
/// for a form no type can hold, and a collision through it is caught by
/// the thunk synthesiser's internal-compiler-error check.
pub func thunkExprKey(e: in Expr): String {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, suffix, _) -> "i" + thunkNameKey(toString(v)) + thunkIntSuffixKey(suffix)
      case LFloat(v, suffix, _) -> "f" + thunkNameKey(toString(v)) + thunkFloatSuffixKey(suffix)
      case LChar(cp) -> "h" + thunkCountKey(cp)
      case LString(text) -> "s" + thunkNameKey(text)
      case LTripleString(text) -> "s" + thunkNameKey(text)
      case LRawString(text) -> "s" + thunkNameKey(text)
      case LBool(b) -> if b { "b1" } else { "b0" }
      case LUnit -> "u"
    }
    case EPath(path) -> "p" + thunkNamesKey(path.segments)
    case EMember(recv, name) -> "m" + thunkExprKey(recv) + thunkNameKey(name)
    case EPrefix(op, inner) -> match op {
      case PreNeg -> "g" + thunkExprKey(inner)
      case PreNot -> "k" + thunkExprKey(inner)
      case PreRef -> "z"
    }
    case EBinop(op, lhs, rhs) -> "y" + thunkBinOpKey(op) + thunkExprKey(lhs) + thunkExprKey(rhs)
    case EParen(inner) -> thunkExprKey(inner)
    case ECall(fn, args) -> {
      var acc = "c" + thunkExprKey(fn) + thunkCountKey(args.count)
      for a in args {
        match a {
          case CANamed(n, v, _) -> {
            acc = acc + "n" + thunkNameKey(n) + thunkExprKey(v)
          }
          case CAPositional(v) -> {
            acc = acc + "o" + thunkExprKey(v)
          }
        }
      }
      acc
    }
    case ETuple(es) -> {
      var acc = "t" + thunkCountKey(es.count)
      for x in es {
        acc = acc + thunkExprKey(x)
      }
      acc
    }
    case _ -> "z"
  }
}

func thunkFloatSuffixKey(s: in FloatSuffix): String {
  match s {
    case F32 -> "a"
    case F64 -> "b"
    case NoFloatSuffix -> "n"
  }
}

func thunkIntSuffixKey(s: in IntSuffix): String {
  match s {
    case I8 -> "a"
    case I16 -> "b"
    case I32 -> "c"
    case I64 -> "d"
    case U8 -> "e"
    case U16 -> "f"
    case U32 -> "g"
    case U64 -> "h"
    case NoIntSuffix -> "n"
  }
}

func thunkBinOpKey(op: in BinOp): String {
  match op {
    case BAdd -> "a"
    case BSub -> "s"
    case BMul -> "m"
    case BDiv -> "d"
    case BMod -> "r"
    case BAnd -> "n"
    case BOr -> "o"
    case BXor -> "x"
    case BEq -> "e"
    case BNeq -> "q"
    case BLt -> "l"
    case BLte -> "k"
    case BGt -> "g"
    case BGte -> "h"
    case BCoalesce -> "c"
    case BImplies -> "i"
  }
}

func thunkCountKey(n: in Int): String {
  toString(n) + "_"
}

func thunkNameKey(name: in String): String {
  thunkCountKey(name.length) + name
}

func thunkNamesKey(names: in List[String]): String {
  var acc = thunkCountKey(names.count)
  for n in names {
    acc = acc + thunkNameKey(n)
  }
  acc
}

/// The `defaultThunkName` spelling of a type: a letter for its form, then
/// its parts (`r` named, `g` generic application, `a` array with its length,
/// `s` slice, `n` range subtype with its bounds, `t` tuple, `o` nullable,
/// `c` function, `u` Unit, `e` Self, `x` Never, `q` an erroneous type;
/// parentheses add nothing).  A type argument is `t` and a type or `v` and
/// a value (`thunkExprKey`).
pub func thunkTypeKey(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> "r" + thunkNamesKey(path.segments)
    case TGenericApp(head, args) -> {
      var acc = "g" + thunkNamesKey(head.segments) + thunkCountKey(args.count)
      for a in args {
        acc = acc + thunkTypeArgKey(a)
      }
      acc
    }
    case TArray(size, elem) -> "a" + thunkTypeArgKey(size) + thunkTypeKey(elem)
    case TSlice(elem) -> "s" + thunkTypeKey(elem)
    case TRefined(underlying, range) -> "n" + thunkNamesKey(underlying.segments) + thunkRangeKey(range)
    case TTuple(types) -> {
      var acc = "t" + thunkCountKey(types.count)
      for t in types {
        acc = acc + thunkTypeKey(t)
      }
      acc
    }
    case TNullable(inner) -> "o" + thunkTypeKey(inner)
    case TFunction(ps, r) -> {
      var acc = "c" + thunkCountKey(ps.count)
      for p in ps {
        acc = acc + thunkTypeKey(p)
      }
      acc + thunkTypeKey(r)
    }
    case TUnit -> "u"
    case TSelf -> "e"
    case TNever -> "x"
    case TParen(inner) -> thunkTypeKey(inner)
    case TError -> "q"
  }
}

/// True when `e` calls a default thunk (`defaultThunkName`), bare or
/// package-qualified: the default of a parameter declared in a package
/// restored from its contract metadata, whose expression is not known here.
pub func isDefaultThunkCall(e: in Expr): Bool {
  match stripExprParens(e).kind {
    case ECall(fn, args) -> args.count == 0 and
      (
        match fn.kind {
          case EPath(p) -> p.segments.count > 0 and
            p.segments[p.segments.count - 1].startsWith(defaultThunkPrefix())
          case EMember(_, m) -> m.startsWith(defaultThunkPrefix())
          case _ -> false
        }
      )
    case _ -> false
  }
}

/// `e` with every enclosing `EParen` removed.  The type checker keys an open
/// tuple site by the parenthesised expression and recognises it through any
/// depth of parentheses; `Lyric.Mono` must see the same tuple to rewrite it
/// (#7863), so both strip with this one helper.
pub func stripExprParens(e: in Expr): Expr {
  match e.kind {
    case EParen(inner) -> stripExprParens(inner)
    case _ -> e
  }
}

/// True for the builtins that stringify their arguments: the positions where
/// a `UInt`/`ULong` argument must be stringified unsigned (#7812).  The type
/// checker records those arguments as conversion sites and `Lyric.Mono`
/// respells them, so both passes must agree on this one list (#7861).
pub func isStringifyingBuiltin(name: in String): Bool {
  name == "println" or name == "print" or name == "toString" or name == "format1" or name == "format2" or
    name == "format3" or
    name == "format4"
}

/// The argument count of the `format1`-`format4` builtin `name` (its
/// template not counted), or None for any other name.  The type checker
/// types these calls from it and `Lyric.Pipeline` lowers them to
/// `Std.String.formatArgs` (#7840).
pub func formatBuiltinArity(name: in String): Option[Int] {
  if name == "format1" {
    Some(value = 1)
  } else if name == "format2" {
    Some(value = 2)
  } else if name == "format3" {
    Some(value = 3)
  } else if name == "format4" {
    Some(value = 4)
  } else {
    None
  }
}

/// True when `e` already says it is unsigned: a `u32`/`u64` literal or a
/// `.toUInt()`/`.toULong()` call, possibly parenthesised.  The type checker
/// skips recording such an operand, `Lyric.Mono` skips respelling it, and the
/// MSIL and JVM backends lower exactly these as unsigned (#7812, #7861).
pub func spellsUnsigned(e: in Expr): Bool {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(_, suffix, _) -> match suffix {
        case U32 -> true
        case U64 -> true
        case _ -> false
      }
      case _ -> false
    }
    case EParen(inner) -> spellsUnsigned(inner)
    case ECall(fn, cargs) -> cargs.count == 0 and
      (match fn.kind { case EMember(_, m) -> m == "toUInt" or m == "toULong"; case _ -> false })
    case _ -> false
  }
}

/// `argsWithDefaults` over declared parameters.
pub func argsWithParamDefaults(
  callee: in String, params: in List[Param], skip: in Int, args: in List[CallArg]
): List[CallArg] {
  val names: List[String] = newList()
  val defaults: List[Option[Expr]] = newList()
  for p in params {
    names.add(p.name)
    defaults.add(p.dflt)
  }
  argsWithDefaults(callee, names, defaults, skip, args)
}

/// The reserved name of the call `Lyric.Mono` wraps the iterable of a `for`
/// over an extern type's host collection protocol in (D302).  A backend
/// lowers `for p in __lyric_host_iter(xs)` as the host's own enumerator loop
/// over `xs`.
pub func hostIterCallName(): String {
  "__lyric_host_iter"
}

/// The iterable inside `__lyric_host_iter(<iterable>)`, or None when `e` is
/// any other expression.
pub func hostIterInner(e: in Expr): Option[Expr] {
  match e.kind {
    case ECall(fn, args) -> match fn.kind {
      case EPath(path) -> if path.segments.count == 1 and path.segments[0] == hostIterCallName() and args.count == 1 {
        match args[0] {
          case CAPositional(inner) -> Some(value = inner)
          case _ -> None
        }
      } else {
        None
      }
      case _ -> None
    }
    case _ -> None
  }
}

// ---------------------------------------------------------------------------
// Layout-instance spelling (docs/70 phase 4c): how a type expression names an instance of a layout-sensitive generic.
// ---------------------------------------------------------------------------
/// The class of the layout instance the type expression `te`, read in package `pkg`, names, when `classes` (`addInstanceClass`) has one.
pub func instanceClassOfTypeExpr(classes: in Map[String, String], te: in TypeExpr, pkg: in String): Option[String] {
  if classes.count == 0 {
    return None
  }
  match te.kind {
    case TGenericApp(_, _) -> ()
    case _ -> return None
  }
  val short = match instanceTypeExprKey(te) { case Some(k) -> k; case None -> return None }
  match mapGet(classes, pkg + "::" + short) {
    case Some(cn) -> Some(value = cn)
    case None -> match mapGet(classes, short) {
      case Some(cn) -> if cn.length > 0 { Some(value = cn) } else { None }
      case None -> None
    }
  }
}

/// How `te` is spelled in an instance key, or None for a form no instance argument takes.
func instanceTypeExprKey(te: in TypeExpr): Option[String] {
  match te.kind {
    case TRef(path) -> Some(value = path.segments[path.segments.count - 1])
    case TParen(inner) -> instanceTypeExprKey(inner)
    case TGenericApp(head, args) -> {
      var res = head.segments[head.segments.count - 1] + "["
      var first = true
      for a in args {
        match a {
          case TAType(t) -> match instanceTypeExprKey(t) {
            case Some(k) -> {
              res = res + (if first { "" } else { "," }) + k
              first = false
            }
            case None -> return None
          }
          case TAValue(_) -> return None
        }
      }
      Some(value = res + "]")
    }
    case _ -> None
  }
}
