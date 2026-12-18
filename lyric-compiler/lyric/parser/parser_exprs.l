//! parser_exprs.l — generic params, where-clauses, type expressions,
//! patterns, and the full expression/block/statement grammar.
//! Mirrors the corresponding sections of compiler/src/Lyric.Parser/Parser.fs.
package Lyric.Parser

import Std.Core
import Std.Collections
import Lyric.Lexer

// ─────────────────────────────────────────────────────────────────────────────
// AST constructor helpers.
// ─────────────────────────────────────────────────────────────────────────────
pub func mkExpr(kind: in ExprKind, span: in Span): Expr {
  Expr(kind = kind, span = span)
}

pub func mkType(kind: in TypeExprKind, span: in Span): TypeExpr {
  TypeExpr(kind = kind, span = span)
}

pub func mkPat(kind: in PatternKind, span: in Span): Pattern {
  Pattern(kind = kind, span = span)
}

pub func mkStmt(kind: in StatementKind, span: in Span): Statement {
  Statement(kind = kind, span = span)
}

// Must appear before parsePrimaryExpr: Lyric's resolver does not support forward references.
func isQuantifierContext(st: in ParseState): Bool {
  val tokAfterName = peekAt(st, 1)
  if not isPunct(tokAfterName.token, LParen) {
    false
  } else {
    val tokAfterParen = peekAt(st, 2)
    match tokAfterParen.token {
      case TIdent(_) -> {
        val tokAfterIdent = peekAt(st, 3)
        isPunct(tokAfterIdent.token, Colon)
      }
      case _ -> false
    }
  }
}

// exprAsLambdaParam / exprListAsLambdaParams: reinterpret a parenthesised
// expression (or expression list) as a `LambdaParams` list when it turns
// out to be followed by `->`.  Used by `parsePrimaryExpr`'s `LParen` case
// to support a bare lambda literal directly in call-argument position
// (e.g. `f((k, v) -> k + v)`) without requiring the `{ ... }` wrapper form
// (#4748).  Only plain bare identifiers (`EPath` with a single segment)
// qualify; anything else means the parenthesised group really was a
// tuple/grouped expression, so the caller falls back to building that
// instead, leaving the unexpected `->` for whatever parses next to error
// on — unchanged from prior behaviour.
func exprAsLambdaParam(e: in Expr): Option[LambdaParam] {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        Some(value = LambdaParam(name = path.segments[0], ty = None, span = e.span))
      } else {
        None
      }
    }
    case _ -> None
  }
}

func exprListAsLambdaParams(items: in List[Expr]): Option[List[LambdaParam]] {
  val ps: List[LambdaParam] = newList()
  var ok = true
  var i = 0
  while i < items.count and ok {
    match exprAsLambdaParam(items[i]) {
      case Some(p) -> {
        ps.add(p)
      }
      case None -> {
        ok = false
      }
    }
    i = i + 1
  }
  if ok {
    Some(value = ps)
  } else {
    None
  }
}

// After a parenthesised group is confirmed to be a lambda parameter list
// (the next token is `->`), consume the arrow and parse the body: either a
// `{ ... }` block, or a single expression wrapped into a one-statement
// block (mirroring how a bodyless match arm is handled elsewhere).
func parseArrowLambdaTail(st: inout ParseState, startSpan: in Span, lambdaParams: in List[LambdaParam]): Expr {
  val _ = advance(st)  // '->'
  val body = if isPunct(peekToken(st), LBrace) {
    parseBlock(st)
  } else {
    val e = parseExpr(st)
    val stmts: List[Statement] = newList()
    stmts.add(mkStmt(SExpr(expr = e), e.span))
    Block(statements = stmts, span = e.span)
  }
  mkExpr(ELambda(lambdaParams = lambdaParams, body = body), joinSpans(startSpan, body.span))
}

// ─────────────────────────────────────────────────────────────────────────────
// Generic parameters.
// ─────────────────────────────────────────────────────────────────────────────
func parseGenericParam(st: inout ParseState): GenericParam {
  val nameTok = peek(st)
  match tryEatIdent(st) {
    case Some(ns) -> {
      if isPunct(peekToken(st), Colon) {
        val _ = advance(st)
        val ty = parseTypeExpr(st)
        GPValue(name = ns.name, constraint = ty, span = joinSpans(ns.span, ty.span))
      } else {
        GPType(name = ns.name, span = ns.span)
      }
    }
    case None -> {
      emitErr(st, "P0090", "expected an identifier in generic parameter list", nameTok.span)
      if not isAtEnd(st) {
        val _ = advance(st)
      }
      GPType(name = "<error>", span = nameTok.span)
    }
  }
}

pub func parseGenericParamsOpt(
  st: inout ParseState, visAlreadyParsed: in Bool, allowLegacyKw: in Bool
): Option[GenericParams] {
  // Two forms: bare-bracket `[T, U]` or legacy `generic[T, U]`. The legacy
  // `generic` keyword spelling is grammar-scoped to the prefix (head-modifier)
  // position only (docs/grammar.ebnf); suffix (after-name) call sites pass
  // `allowLegacyKw = false` so `record Foo generic[T] { ... }` is rejected.
  val isGenericKw = isKw(peekToken(st), KwGeneric)
  val isBracket = isPunct(peekToken(st), LBracket)
  if not isGenericKw and not isBracket {
    None
  } else {
    val startTok = peek(st)
    if isGenericKw {
      if not allowLegacyKw {
        emitErr(
          st,
          "P0096",
          "the legacy 'generic[...]' keyword form is only allowed before the item's declaration keyword, not after its name; use '[T]' here",
          startTok.span
        )
      }
      val _ = advance(st)
    }
    match tryEatPunct(st, LBracket) {
      case Some(_) -> {
      }
      case None -> {
        emitErr(st, "P0091", "expected '[' to open generic parameter list", peekSpan(st))
      }
    }
    val xs: List[GenericParam] = newList()
    if not isPunct(peekToken(st), RBracket) {
      xs.add(parseGenericParam(st))
      var keepGoing = true
      while keepGoing {
        if isPunct(peekToken(st), Comma) {
          val _ = advance(st)
          if not isPunct(peekToken(st), RBracket) {
            xs.add(parseGenericParam(st))
          }
        } else {
          keepGoing = false
        }
      }
    }
    val endSpan = match tryEatPunct(st, RBracket) {
      case Some(t) -> t.span
      case None -> {
        emitErr(st, "P0092", "expected ']' to close generic parameter list", peekSpan(st))
        startTok.span
      }
    }
    Some(
      value = GenericParams(
        params = xs,
        span = joinSpans(startTok.span, endSpan),
        legacyPrefixForm = isGenericKw,
        legacyPrefixBeforeVis = isGenericKw and not visAlreadyParsed
      )
    )
  }
}

pub func parseConstraintRef(st: inout ParseState): ConstraintRef {
  val head = parseModulePath(st)
  if isPunct(peekToken(st), LBracket) {
    val args = parseTypeArgs(st)
    val closed = st.pos > 0 and isPunct(st.tokens[st.pos - 1].token, RBracket)
    val lastSpan = if closed {
      st.tokens[st.pos - 1].span
    } else if args.count == 0 {
      head.span
    } else {
      match args[args.count - 1] {
        case TAType(ty) -> ty.span
        case TAValue(e) -> e.span
      }
    }
    ConstraintRef(head = head, args = args, span = joinSpans(head.span, lastSpan))
  } else {
    val emptyArgs: List[TypeArg] = newList()
    ConstraintRef(head = head, args = emptyArgs, span = head.span)
  }
}

pub func parseWhereClauseOpt(st: inout ParseState): Option[WhereClause] {
  if not isKw(peekToken(st), KwWhere) {
    None
  } else {
    val startTok = advance(st)
    val xs: List[WhereBound] = newList()
    // First bound.
    val nameTok = peek(st)
    val name = match tryEatIdent(st) {
      case Some(ns) -> ns
      case None -> {
        emitErr(st, "P0093", "expected an identifier in where-bound", nameTok.span)
        NameAndSpan(name = "<error>", span = nameTok.span)
      }
    }
    match tryEatPunct(st, Colon) {
      case Some(_) -> {
      }
      case None -> {
        emitErr(st, "P0094", "expected ':' after the bound's type variable", peekSpan(st))
      }
    }
    val constraints: List[ConstraintRef] = newList()
    constraints.add(parseConstraintRef(st))
    var keepGoing = true
    while keepGoing {
      if isPunct(peekToken(st), Plus) {
        val _ = advance(st)
        constraints.add(parseConstraintRef(st))
      } else {
        keepGoing = false
      }
    }
    val lastSp = constraints[constraints.count - 1].span
    xs.add(WhereBound(name = name.name, constraints = constraints, span = joinSpans(name.span, lastSp)))
    // Additional bounds separated by commas.
    var keepBounds = true
    while keepBounds {
      if isPunct(peekToken(st), Comma) {
        val _ = advance(st)
        val nb = peek(st)
        val n2 = match tryEatIdent(st) {
          case Some(ns) -> ns
          case None -> {
            emitErr(st, "P0093", "expected an identifier in where-bound", nb.span)
            NameAndSpan(name = "<error>", span = nb.span)
          }
        }
        match tryEatPunct(st, Colon) {
          case Some(_) -> {
          }
          case None -> {
            emitErr(st, "P0094", "expected ':' after the bound's type variable", peekSpan(st))
          }
        }
        val cs: List[ConstraintRef] = newList()
        cs.add(parseConstraintRef(st))
        var keepCs = true
        while keepCs {
          if isPunct(peekToken(st), Plus) {
            val _ = advance(st)
            cs.add(parseConstraintRef(st))
          } else {
            keepCs = false
          }
        }
        val ls2 = cs[cs.count - 1].span
        xs.add(WhereBound(name = n2.name, constraints = cs, span = joinSpans(n2.span, ls2)))
      } else {
        keepBounds = false
      }
    }
    val endSpan = xs[xs.count - 1].span
    Some(value = WhereClause(bounds = xs, span = joinSpans(startTok.span, endSpan)))
  }
}

pub func parseInvariantClause(st: inout ParseState): InvariantClause {
  val startTok = advance(st)  // 'invariant'
  match tryEatPunct(st, Colon) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0095", "expected ':' after 'invariant'", peekSpan(st))
    }
  }
  val prevQuant = st.quantifierAllowed
  st.quantifierAllowed = true
  val expr = parseExpr(st)
  st.quantifierAllowed = prevQuant
  // A same-line `@message("...")` names the invariant's user-facing message;
  // no other annotation may follow an invariant.
  var message: Option[String] = None
  var endSpan = expr.span
  for ann in parseSameLineTrailingAnnotations(st) {
    val annName = modulePathJoin(ann.name.segments)
    var text: Option[String] = None
    if ann.args.count == 1 {
      match ann.args[0] {
        case ALiteral(v, _) -> match v { case AVString(s, _) -> { text = Some(value = s) }; case _ -> () }
        case _ -> ()
      }
    }
    if annName != "message" {
      emitErr(st, "P0345", "only @message(\"...\") may follow an invariant, not @" + annName, ann.span)
    } else if message.isSome {
      emitErr(st, "P0345", "an invariant takes one @message", ann.span)
    } else {
      match text {
        case Some(_) -> {
          message = text
        }
        case None -> emitErr(
          st,
          "P0345",
          "@message on an invariant takes one string, as in @message(\"Name is required\")",
          ann.span
        )
      }
    }
    endSpan = ann.span
  }
  InvariantClause(expr = expr, span = joinSpans(startTok.span, endSpan), message = message)
}

pub func parseLoopInvariants(st: inout ParseState): List[InvariantClause] {
  val xs: List[InvariantClause] = newList()
  var keepGoing = true
  while keepGoing {
    val _ = skipStmtEnds(st)
    if isKw(peekToken(st), KwInvariant) {
      xs.add(parseInvariantClause(st))
    } else {
      keepGoing = false
    }
  }
  xs
}

pub func prependLoopInvariants(invs: in List[InvariantClause], body: in Block): Block {
  if invs.count == 0 {
    body
  } else {
    val newStmts: List[Statement] = newList()
    var i = 0
    while i < invs.count {
      newStmts.add(Statement(kind = SInvariant(expr = invs[i].expr), span = invs[i].span))
      i = i + 1
    }
    var j = 0
    while j < body.statements.count {
      newStmts.add(body.statements[j])
      j = j + 1
    }
    Block(statements = newStmts, span = body.span)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Range bounds.
// ─────────────────────────────────────────────────────────────────────────────
pub func parseRangeBound(st: inout ParseState): RangeBound {
  if isPunct(peekToken(st), DotDotEq) {
    val _ = advance(st)
    val hi = parseExpr(st)
    RBLowerOpen(hi = hi)
  } else if isPunct(peekToken(st), DotDot) or isPunct(peekToken(st), DotDotLt) {
    val bareDotDot = isPunct(peekToken(st), DotDot)
    val opTok = advance(st)
    val hi = parseExpr(st)
    val lo = mkExpr(ELiteral(lit = LInt(value = 0i64, suffix = NoIntSuffix, raw = "")), opTok.span)
    RBHalfOpen(lo = lo, hi = hi, bareDotDot = bareDotDot)
  } else {
    val lo = parseExpr(st)
    if isPunct(peekToken(st), DotDotEq) {
      val _ = advance(st)
      val hi = parseExpr(st)
      RBClosed(lo = lo, hi = hi)
    } else if isPunct(peekToken(st), DotDotLt) {
      val _ = advance(st)
      val hi = parseExpr(st)
      RBHalfOpen(lo = lo, hi = hi, bareDotDot = false)
    } else if isPunct(peekToken(st), DotDot) {
      val _ = advance(st)
      // `lo ..` (upper-open) or `lo .. hi` (half-open).
      val nextTok = peekToken(st)
      val isEnd = match nextTok {
        case TStmtEnd -> true
        case TPunct(p) -> {
          match p {
            case Comma -> true
            case RParen -> true
            case RBracket -> true
            case RBrace -> true
            case Eq -> true
            case _ -> false
          }
        }
        case TEof -> true
        case _ -> false
      }
      if isEnd {
        RBUpperOpen(lo = lo)
      } else {
        val hi = parseExpr(st)
        RBHalfOpen(lo = lo, hi = hi, bareDotDot = true)
      }
    } else {
      emitErr(st, "P0060", "expected '..', '..<', or '..=' in range bound", peekSpan(st))
      RBClosed(lo = lo, hi = lo)
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Type arguments and type expressions.
// ─────────────────────────────────────────────────────────────────────────────
func parseTypeArg(st: inout ParseState): TypeArg {
  match peekToken(st) {
    case TInt(_, _, _) -> TAValue(expr = parseExpr(st))
    case TFloat(_, _, _) -> TAValue(expr = parseExpr(st))
    case TChar(_) -> TAValue(expr = parseExpr(st))
    case TString(_) -> TAValue(expr = parseExpr(st))
    case TTripleString(_) -> TAValue(expr = parseExpr(st))
    case TRawString(_) -> TAValue(expr = parseExpr(st))
    case TBool(_) -> TAValue(expr = parseExpr(st))
    case TPunct(p) -> {
      match p {
        case Minus -> TAValue(expr = parseExpr(st))
        case _ -> TAType(ty = parseTypeExpr(st))
      }
    }
    case _ -> TAType(ty = parseTypeExpr(st))
  }
}

pub func parseTypeArgs(st: inout ParseState): List[TypeArg] {
  val _ = advance(st)  // '['
  val xs: List[TypeArg] = newList()
  if not isPunct(peekToken(st), RBracket) {
    xs.add(parseTypeArg(st))
    var keepGoing = true
    while keepGoing {
      if isPunct(peekToken(st), Comma) {
        val _ = advance(st)
        if not isPunct(peekToken(st), RBracket) {
          xs.add(parseTypeArg(st))
        }
      } else {
        keepGoing = false
      }
    }
  }
  match tryEatPunct(st, RBracket) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0061", "expected ']' to close type-argument list", peekSpan(st))
    }
  }
  xs
}

func applyNullableSuffix(st: inout ParseState, t: in TypeExpr): TypeExpr {
  if isPunct(peekToken(st), Question) {
    val qTok = advance(st)
    mkType(TNullable(inner = t), joinSpans(t.span, qTok.span))
  } else {
    t
  }
}

func parseTypeListUntilRParen(st: inout ParseState): List[TypeExpr] {
  val xs: List[TypeExpr] = newList()
  if not isPunct(peekToken(st), RParen) {
    xs.add(parseTypeExpr(st))
    var keepGoing = true
    while keepGoing {
      if isPunct(peekToken(st), Comma) {
        val _ = advance(st)
        if not isPunct(peekToken(st), RParen) {
          xs.add(parseTypeExpr(st))
        }
      } else {
        keepGoing = false
      }
    }
  }
  xs
}

func parseAtomNonParenType(st: inout ParseState): TypeExpr {
  val tok = peek(st)
  match tok.token {
    case TIdent(name) -> {
      if name == "Self" {
        val _ = advance(st)
        mkType(TSelf, tok.span)
      } else if name == "Never" {
        val _ = advance(st)
        mkType(TNever, tok.span)
      } else if name == "array" and isPunct(peekAt(st, 1).token, LBracket) {
        val _ = advance(st)
        val _ = advance(st)  // '['
        val size = parseTypeArg(st)
        match tryEatPunct(st, Comma) {
          case Some(_) -> {
          }
          case None -> {
            emitErr(st, "P0062", "expected ',' between size and element type in array[...]", peekSpan(st))
          }
        }
        val elem = parseTypeExpr(st)
        val endSpan = match tryEatPunct(st, RBracket) {
          case Some(t) -> t.span
          case None -> {
            emitErr(st, "P0061", "expected ']' to close array[...]", peekSpan(st))
            elem.span
          }
        }
        mkType(TArray(size = size, element = elem), joinSpans(tok.span, endSpan))
      } else if name == "slice" and isPunct(peekAt(st, 1).token, LBracket) {
        val _ = advance(st)
        val _ = advance(st)  // '['
        val elem = parseTypeExpr(st)
        val endSpan = match tryEatPunct(st, RBracket) {
          case Some(t) -> t.span
          case None -> {
            emitErr(st, "P0061", "expected ']' to close slice[...]", peekSpan(st))
            elem.span
          }
        }
        mkType(TSlice(element = elem), joinSpans(tok.span, endSpan))
      } else {
        val path = parseModulePath(st)
        if isPunct(peekToken(st), LBracket) {
          val args = parseTypeArgs(st)
          // The span ends at the closing `]` (so the type's source text,
          // which generators receive, is the whole application), or at the
          // last argument when the `]` is missing.
          val closed = st.pos > 0 and isPunct(st.tokens[st.pos - 1].token, RBracket)
          val lastSpan = if closed {
            st.tokens[st.pos - 1].span
          } else if args.count == 0 {
            path.span
          } else {
            match args[args.count - 1] {
              case TAType(ty) -> ty.span
              case TAValue(e) -> e.span
            }
          }
          mkType(TGenericApp(head = path, args = args), joinSpans(path.span, lastSpan))
        } else if identStr(peekToken(st)) == "range" {
          val _ = advance(st)
          val bound = parseRangeBound(st)
          val endSpan = match bound {
            case RBClosed(_, hi) -> hi.span
            case RBHalfOpen(_, hi, _) -> hi.span
            case RBLowerOpen(hi) -> hi.span
            case RBUpperOpen(lo) -> lo.span
          }
          mkType(TRefined(underlying = path, range = bound), joinSpans(path.span, endSpan))
        } else {
          mkType(TRef(path = path), path.span)
        }
      }
    }
    case _ -> {
      emitErr(st, "P0050", "expected a type", tok.span)
      if not isAtEnd(st) {
        val _ = advance(st)
      }
      mkType(TError, tok.span)
    }
  }
}

// parseTypeExprNoArrow: parse a type without consuming a trailing '->'.
pub func parseTypeExprNoArrow(st: inout ParseState): TypeExpr {
  val startSpan = peekSpan(st)
  if isPunct(peekToken(st), LParen) {
    val _ = advance(st)
    val inner = parseTypeListUntilRParen(st)
    val closeSpan = match tryEatPunct(st, RParen) {
      case Some(t) -> t.span
      case None -> {
        emitErr(st, "P0063", "expected ')' to close parenthesised type", peekSpan(st))
        startSpan
      }
    }
    val span = joinSpans(startSpan, closeSpan)
    val nodeKind = if inner.count == 0 {
      TUnit
    } else if inner.count == 1 {
      TParen(inner = inner[0])
    } else {
      TTuple(types = inner)
    }
    applyNullableSuffix(st, mkType(nodeKind, span))
  } else {
    val atom = parseAtomNonParenType(st)
    applyNullableSuffix(st, atom)
  }
}

pub func parseTypeExpr(st: inout ParseState): TypeExpr {
  val startSpan = peekSpan(st)
  if isPunct(peekToken(st), LParen) {
    val _ = advance(st)
    val inner = parseTypeListUntilRParen(st)
    val closeSpan = match tryEatPunct(st, RParen) {
      case Some(t) -> t.span
      case None -> {
        emitErr(st, "P0063", "expected ')' to close parenthesised type", peekSpan(st))
        startSpan
      }
    }
    if isPunct(peekToken(st), Arrow) {
      val _ = advance(st)
      val retTy = parseTypeExpr(st)
      mkType(TFunction(parameters = inner, retTy = retTy), joinSpans(startSpan, retTy.span))
    } else {
      val span = joinSpans(startSpan, closeSpan)
      val nodeKind = if inner.count == 0 {
        TUnit
      } else if inner.count == 1 {
        TParen(inner = inner[0])
      } else {
        TTuple(types = inner)
      }
      applyNullableSuffix(st, mkType(nodeKind, span))
    }
  } else {
    val atom = parseAtomNonParenType(st)
    val withSuffix = applyNullableSuffix(st, atom)
    if isPunct(peekToken(st), Arrow) {
      val _ = advance(st)
      val retTy = parseTypeExpr(st)
      val paramList: List[TypeExpr] = newList()
      paramList.add(withSuffix)
      mkType(TFunction(parameters = paramList, retTy = retTy), joinSpans(withSuffix.span, retTy.span))
    } else {
      withSuffix
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Patterns.
// ─────────────────────────────────────────────────────────────────────────────
// Helper record to return (fields, ignoreRest) without a tuple.
record RecordPatternResult {
  fields: List[RecordPatternField]
  ignoreRest: Bool
}

func parseRecordPatternFields(st: inout ParseState): RecordPatternResult {
  val _ = advance(st)  // '{'
  val fields: List[RecordPatternField] = newList()
  var ignoreRest = false
  var keepGoing = true
  while keepGoing {
    if isPunct(peekToken(st), RBrace) {
      keepGoing = false
    } else if isPunct(peekToken(st), DotDot) {
      val _ = advance(st)
      ignoreRest = true
      keepGoing = false
    } else {
      match peekToken(st) {
        case TIdent(name) -> {
          val nameTok = advance(st)
          if isPunct(peekToken(st), Eq) {
            val _ = advance(st)
            val pat = parsePattern(st)
            fields.add(RPFNamed(name = name, pattern = pat, span = joinSpans(nameTok.span, pat.span)))
          } else {
            fields.add(RPFShort(name = name, span = nameTok.span))
          }
          if isPunct(peekToken(st), Comma) {
            val _ = advance(st)
          }
        }
        case _ -> {
          emitErr(st, "P0070", "expected a field name or '..' in record pattern", peekSpan(st))
          keepGoing = false
        }
      }
    }
  }
  match tryEatPunct(st, RBrace) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0071", "expected '}' to close record pattern", peekSpan(st))
    }
  }
  RecordPatternResult(fields = fields, ignoreRest = ignoreRest)
}

func parsePatternArgs(st: inout ParseState): List[Pattern] {
  val _ = advance(st)  // '('
  val xs: List[Pattern] = newList()
  if not isPunct(peekToken(st), RParen) {
    xs.add(parsePattern(st))
    var keepGoing = true
    while keepGoing {
      if isPunct(peekToken(st), Comma) {
        val _ = advance(st)
        if not isPunct(peekToken(st), RParen) {
          xs.add(parsePattern(st))
        }
      } else {
        keepGoing = false
      }
    }
  }
  match tryEatPunct(st, RParen) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0072", "expected ')' to close constructor-pattern arguments", peekSpan(st))
    }
  }
  xs
}

func parsePrimaryPattern(st: inout ParseState): Pattern {
  val tok = peek(st)
  match tok.token {
    case TIdent(name) -> {
      if name == "_" {
        val _ = advance(st)
        mkPat(PWildcard, tok.span)
      } else {
        val path = parseModulePath(st)
        if isPunct(peekToken(st), LParen) {
          val args = parsePatternArgs(st)
          val lastSpan = if args.count == 0 { path.span } else { args[args.count - 1].span }
          mkPat(PConstructor(head = path, args = args), joinSpans(path.span, lastSpan))
        } else if isPunct(peekToken(st), LBrace) {
          val res = parseRecordPatternFields(st)
          mkPat(PRecord(head = path, fields = res.fields, ignoreRest = res.ignoreRest), joinSpans(path.span, peekSpan(st)))
        } else if isPunct(peekToken(st), At) and path.segments.count == 1 {
          val _ = advance(st)
          val inner = parsePrimaryPattern(st)
          mkPat(PBinding(name = path.segments[0], inner = Some(value = inner)), joinSpans(path.span, inner.span))
        } else if path.segments.count == 1 {
          // RETAINED for #1891: hoisting `None` into a typed `noInner` local is
          // load-bearing here, not stylistic.  When the self-hosted compiler
          // compiles *this* parser, an inline `inner = None` makes the produced
          // parser miscompile single-segment patterns (notably `case None`),
          // so exhaustiveness later reports spurious T0016 missing-`None`.  The
          // codegen fix landed for typed PConstructor *bindings* but does not
          // cover inline-`None`-into-an-`Option[Pattern]` field, so this hoist
          // stays until that path is fixed.  Tracked under #1891.
          val noInner: Option[Pattern] = None
          mkPat(PBinding(name = path.segments[0], inner = noInner), path.span)
        } else {
          mkPat(PConstructor(head = path, args = newList()), path.span)
        }
      }
    }
    case TKeyword(k) -> {
      match k {
        case KwResult -> {
          val _ = advance(st)
          mkPat(PBinding(name = "result", inner = None), tok.span)
        }
        case _ -> match contextualIdentKeyword(k) {
          // A pure position-introducer keyword (`entry`, `type`, …) used as a
          // `val`/`match` binding name binds like any identifier (D093).
          case Some(name) -> {
            val _ = advance(st)
            mkPat(PBinding(name = name, inner = None), tok.span)
          }
          case None -> {
            // A reserved keyword (not a contextual identifier) in pattern
            // position — name it explicitly rather than mis-parsing it as a
            // literal (D093).
            emitErr(
              st,
              "P0051",
              "'" + keywordSpelling(k) + "' is a reserved keyword and cannot be used as a binding name",
              tok.span
            )
            val _ = advance(st)
            mkPat(PWildcard, tok.span)
          }
        }
      }
    }
    case TInt(_, _, _) -> {
      val firstExpr = parseExpr(st)
      parseLiteralOrRangePat(st, firstExpr)
    }
    case TFloat(_, _, _) -> {
      val firstExpr = parseExpr(st)
      parseLiteralOrRangePat(st, firstExpr)
    }
    case TChar(_) -> {
      val firstExpr = parseExpr(st)
      parseLiteralOrRangePat(st, firstExpr)
    }
    case TString(_) -> {
      val firstExpr = parseExpr(st)
      parseLiteralOrRangePat(st, firstExpr)
    }
    case TBool(b) -> {
      val _ = advance(st)
      mkPat(PLiteral(lit = LBool(value = b)), tok.span)
    }
    case TTripleString(_) -> {
      val firstExpr = parseExpr(st)
      parseLiteralOrRangePat(st, firstExpr)
    }
    case TRawString(_) -> {
      val firstExpr = parseExpr(st)
      parseLiteralOrRangePat(st, firstExpr)
    }
    case TPunct(p) -> {
      match p {
        case Minus -> {
          val firstExpr = parseExpr(st)
          parseLiteralOrRangePat(st, firstExpr)
        }
        case LParen -> {
          val _ = advance(st)
          if isPunct(peekToken(st), RParen) {
            val endTok = advance(st)
            val emptyPats: List[Pattern] = newList()
            mkPat(PTuple(patterns = emptyPats), joinSpans(tok.span, endTok.span))
          } else {
            val first = parsePattern(st)
            if isPunct(peekToken(st), Comma) {
              val items: List[Pattern] = newList()
              items.add(first)
              var keepGoing = true
              while keepGoing {
                if isPunct(peekToken(st), Comma) {
                  val _ = advance(st)
                  if not isPunct(peekToken(st), RParen) {
                    items.add(parsePattern(st))
                  }
                } else {
                  keepGoing = false
                }
              }
              val endSpan = match tryEatPunct(st, RParen) {
                case Some(t) -> t.span
                case None -> {
                  emitErr(st, "P0074", "expected ')' to close tuple pattern", peekSpan(st))
                  first.span
                }
              }
              mkPat(PTuple(patterns = items), joinSpans(tok.span, endSpan))
            } else {
              val endSpan = match tryEatPunct(st, RParen) {
                case Some(t) -> t.span
                case None -> {
                  emitErr(st, "P0074", "expected ')' to close paren pattern", peekSpan(st))
                  first.span
                }
              }
              mkPat(PParen(inner = first), joinSpans(tok.span, endSpan))
            }
          }
        }
        case At -> {
          val atSpan = tok.span
          val _ = advance(st)
          match tryEatIdent(st) {
            case Some(ns) -> mkPat(PConstRef(name = ns.name), joinSpans(atSpan, ns.span))
            case None -> {
              emitErr(st, "P0076", "expected an identifier after '@' in const pattern", peekSpan(st))
              mkPat(PError, atSpan)
            }
          }
        }
        case _ -> {
          emitErr(st, "P0075", "expected a pattern", tok.span)
          if not isAtEnd(st) {
            val _ = advance(st)
          }
          mkPat(PError, tok.span)
        }
      }
    }
    case _ -> {
      emitErr(st, "P0075", "expected a pattern", tok.span)
      if not isAtEnd(st) {
        val _ = advance(st)
      }
      mkPat(PError, tok.span)
    }
  }
}

// Helper: given a parsed expression, check for a range suffix or
// convert to a literal pattern.
func parseLiteralOrRangePat(st: inout ParseState, firstExpr: in Expr): Pattern {
  if isPunct(peekToken(st), DotDotEq) {
    val _ = advance(st)
    val hi = parseExpr(st)
    mkPat(PRange(lo = firstExpr, inclusive = true, hi = hi, bareDotDot = false), joinSpans(firstExpr.span, hi.span))
  } else if isPunct(peekToken(st), DotDot) or isPunct(peekToken(st), DotDotLt) {
    val bareDotDot = isPunct(peekToken(st), DotDot)
    val _ = advance(st)
    val hi = parseExpr(st)
    mkPat(PRange(lo = firstExpr, inclusive = false, hi = hi, bareDotDot = bareDotDot), joinSpans(firstExpr.span, hi.span))
  } else {
    match firstExpr.kind {
      case ELiteral(lit) -> mkPat(PLiteral(lit = lit), firstExpr.span)
      case EPrefix(op, inner) -> {
        match op {
          case PreNeg -> {
            match inner.kind {
              case ELiteral(lit) -> {
                match lit {
                  case LInt(v, sfx, innerRaw) -> {
                    val negV = 0i64 - v
                    val negRaw = if innerRaw != "" { "-" + innerRaw } else { "" }
                    mkPat(PLiteral(lit = LInt(value = negV, suffix = sfx, raw = negRaw)), firstExpr.span)
                  }
                  case LFloat(v, sfx, innerRaw) -> {
                    val negV = 0.0 - v
                    val negRaw = if innerRaw != "" { "-" + innerRaw } else { "" }
                    mkPat(PLiteral(lit = LFloat(value = negV, suffix = sfx, raw = negRaw)), firstExpr.span)
                  }
                  case _ -> {
                    emitErr(st, "P0073", "expected a literal pattern", firstExpr.span)
                    mkPat(PError, firstExpr.span)
                  }
                }
              }
              case _ -> {
                emitErr(st, "P0073", "expected a literal pattern", firstExpr.span)
                mkPat(PError, firstExpr.span)
              }
            }
          }
          case _ -> {
            emitErr(st, "P0073", "expected a literal pattern", firstExpr.span)
            mkPat(PError, firstExpr.span)
          }
        }
      }
      case _ -> {
        emitErr(st, "P0073", "expected a literal pattern", firstExpr.span)
        mkPat(PError, firstExpr.span)
      }
    }
  }
}

func parseTypeTestPattern(st: inout ParseState): Pattern {
  val primary = parsePrimaryPattern(st)
  if isKw(peekToken(st), KwIs) {
    val _ = advance(st)
    // `parseTypeExprNoArrow`, not `parseTypeExpr`: a match arm's `->` follows the
    // type-test pattern (`case x is T -> body`), so consuming a trailing `->` as
    // a function-type arrow would swallow the arm separator (P0202).
    val ty = parseTypeExprNoArrow(st)
    mkPat(PTypeTest(inner = primary, ty = ty), joinSpans(primary.span, ty.span))
  } else {
    primary
  }
}

pub func parsePattern(st: inout ParseState): Pattern {
  val first = parseTypeTestPattern(st)
  if isPunct(peekToken(st), Pipe) {
    val alts: List[Pattern] = newList()
    alts.add(first)
    var keepGoing = true
    while keepGoing {
      if isPunct(peekToken(st), Pipe) {
        val _ = advance(st)
        alts.add(parseTypeTestPattern(st))
      } else {
        keepGoing = false
      }
    }
    val lastSpan = alts[alts.count - 1].span
    mkPat(POr(patterns = alts), joinSpans(first.span, lastSpan))
  } else {
    first
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Expressions — primary, postfix, prefix, binary precedence cascade.
// ─────────────────────────────────────────────────────────────────────────────
// Parses a sub-expression that is unambiguously delimited by its own
// enclosing syntax — a call argument, a list/index element, a tuple or
// parenthesised-group item, a string-interpolation hole, `old(...)`'s
// operand, an `if`/`match`'s own cond/scrutinee/then-branch, or a match
// arm's body — never by the arrow-sensitive guard/statement boundary that
// `parseArrowSensitiveExpr`/`parseStatementLeadExpr` protect via
// `suppressArrowLambda`. (Its statement-level counterpart,
// `parseDelimitedStmt` below, covers the same class of caller-bounded
// context for a `Statement` rather than an `Expr` — a block's own
// statements, and a match arm's `return`/`throw`/`break`/`continue` body.)
//
// #5672: a global on/off `suppressArrowLambda` held for an entire retry
// parse (the #5667/#5668 fix) correctly stops a trailing bare-paren-group
// from swallowing the guard/statement's own `->`, but it also incorrectly
// suppresses a LEGITIMATE nested lambda call argument reached along the
// way (e.g. the `(v) -> v > 0` in `xs.any((v) -> v > 0) and (flag)`),
// because `parsePrimaryExpr`'s `LParen` case reads the flag as a single
// process-wide value with no notion of *where* in the expression it is.
//
// #6601: the same leak reaches any OTHER caller-bounded context too — not
// just call-argument-shaped ones — e.g. a block's statements (`if flag {
// val f = (x) -> x > 0; f(y) } else { false } and (flag) -> 1` as a guard:
// the trailing `(flag)` swallows the arm's `->`, triggering a suppressed
// retry, and without delimiting the block's own statements that suppression
// wrongly reaches the legitimate `(x) -> x > 0` lambda inside `val f = …`).
// `parseIfExpr`'s `cond`/ternary `thenExpr`, `parseMatchExpr`'s `scrutinee`,
// and `parseMatchArmBody`'s bodies are the same shape: each stops at a
// keyword/punct that is never a valid expression continuation (`then`/`{`
// for `cond`; the mandatory `else` for `thenExpr`; `{` for `scrutinee`; the
// arm separator/`}` for arm bodies), so none of them can themselves be the
// tail-position paren-group an ancestor retry is suppressing. The ternary
// `elseExpr` is the one exception left un-delimited on purpose — see the
// comment at its call site in `parseIfExpr`.
//
// The fix: any recursive `parseExpr`/`parseStatement` call that parses
// content the caller already bounds with its own terminator (a
// `)`/`]`/`,`/`}`/keyword distinct from the guard/statement's `->`) is not
// part of the ambiguity at all — the terminator resolves it regardless of
// suppression — so entering such a context clears suppression for its
// duration and restores the prior value afterward.  This scopes suppression
// to genuine *tail* position (an unparenthesised operand reachable straight
// from the guard/statement's start through binary/prefix operators only,
// never through a bracketed/keyword-bounded sub-expression or statement)
// without needing separate lookahead bookkeeping: the outer paren-group's
// own reinterpretation decision (`parsePrimaryExpr`'s `LParen` case, `not
// suppressArrowLambda` checks) already reads a `val` snapshotted at
// function entry — before any nested `parseDelimitedExpr`/`parseDelimitedStmt`
// call can mutate the live field — so clearing/restoring it around a
// nested delimited parse never disturbs an enclosing tail-position
// decision either.
func parseDelimitedExpr(st: inout ParseState): Expr {
  val saved = st.suppressArrowLambda
  st.suppressArrowLambda = false
  val e = parseExpr(st)
  st.suppressArrowLambda = saved
  e
}

// #6601: a block's statements sit in exactly the kind of caller-bounded
// context `parseDelimitedExpr` already covers — each statement is
// terminated by `TStmtEnd`/`;`/the block's own closing `}`, distinct from
// any enclosing guard/statement's `->` — so a statement reached while an
// OUTER `parseArrowSensitiveExpr`/`parseStatementLeadExpr` retry holds
// `suppressArrowLambda` for its own tail-position ambiguity (e.g.
// `if flag { val f = (x) -> x > 0; f(y) } else { false } and (flag) -> 1`
// as a match-arm guard, where the trailing `(flag)` swallows the arm's
// `->` and triggers the retry) must not have that suppression leak into a
// LEGITIMATE nested lambda inside one of its own statements — the block's
// `{`/`}` and each statement's own terminator resolve the block's content
// regardless of an ancestor's suppression. Clearing/restoring around each
// statement parse (mirroring `parseDelimitedExpr`) scopes suppression back
// to genuine tail position the same way it already does for call
// arguments/list items/tuple items/interpolation holes/`old(...)`. Any
// arrow-sensitive construct nested inside the statement (a further guard,
// or the statement's own `parseStatementLeadExpr`/SRule retry) manages its
// own suppression save/restore independently, so clearing here can't
// disturb it.
func parseDelimitedStmt(st: inout ParseState): Statement {
  val saved = st.suppressArrowLambda
  st.suppressArrowLambda = false
  val s = parseStatement(st)
  st.suppressArrowLambda = saved
  s
}

pub func parsePrimaryExpr(st: inout ParseState): Expr {
  // #5667/#5668: see the field doc on `ParseState.suppressArrowLambda` and
  // `parseArrowSensitiveExpr` for why this is a plain read, not a
  // read-and-clear — the caller (`parseArrowSensitiveExpr`) owns the
  // flag's lifetime for its entire speculative-retry parse.
  val suppressArrowLambda = st.suppressArrowLambda
  val tok = peek(st)
  match tok.token {
    case TInt(_, _, _) -> {
      val t = advance(st)
      match t.token {
        case TInt(v, sfx, raw) -> mkExpr(ELiteral(lit = LInt(value = v, suffix = sfx, raw = raw)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TFloat(_, _, _) -> {
      val t = advance(st)
      match t.token {
        case TFloat(v, sfx, raw) -> mkExpr(ELiteral(lit = LFloat(value = v, suffix = sfx, raw = raw)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TChar(_) -> {
      val t = advance(st)
      match t.token {
        case TChar(cp) -> mkExpr(ELiteral(lit = LChar(codepoint = cp)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TString(_) -> {
      val t = advance(st)
      match t.token {
        case TString(s) -> mkExpr(ELiteral(lit = LString(text = s)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TTripleString(_) -> {
      val t = advance(st)
      match t.token {
        case TTripleString(s) -> mkExpr(ELiteral(lit = LTripleString(text = s)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TRawString(_) -> {
      val t = advance(st)
      match t.token {
        case TRawString(s) -> mkExpr(ELiteral(lit = LRawString(text = s)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TBool(_) -> {
      val t = advance(st)
      match t.token {
        case TBool(b) -> mkExpr(ELiteral(lit = LBool(value = b)), t.span)
        case _ -> mkExpr(EError, t.span)
      }
    }
    case TStringStart -> {
      val startTok = advance(st)
      val segs: List[InterpolatedSegment] = newList()
      var closed = false
      while not closed {
        match peekToken(st) {
          case TStringPart(s) -> {
            val t = advance(st)
            if s.length > 0 {
              segs.add(ISText(text = s, span = t.span))
            }
          }
          case TStringHoleStart -> {
            val _ = advance(st)
            val inner = parseDelimitedExpr(st)
            segs.add(ISExpr(expr = inner))
            match tryEatPunct(st, RBrace) {
              case Some(_) -> {
              }
              case None -> {
                emitErr(st, "P0150", "expected '}' to close interpolation hole", peekSpan(st))
              }
            }
          }
          case TStringEnd -> {
            val _ = advance(st)
            closed = true
          }
          case _ -> {
            emitErr(st, "P0151", "unexpected token inside interpolated string", peekSpan(st))
            closed = true
          }
        }
      }
      mkExpr(EInterpolated(segments = segs), joinSpans(startTok.span, peekSpan(st)))
    }
    case TPunct(p) -> {
      match p {
        case LParen -> {
          // Check for `(Ident range ...)`  type-as-expression form.
          val isTypeExpr = (match peekAt(st, 1).token { case TIdent(_) -> true; case _ -> false }) and
            (identStr(peekAt(st, 2).token) == "range")
          if isTypeExpr {
            val _ = advance(st)
            val ty = parseTypeExprNoArrow(st)
            val _ = match tryEatPunct(st, RParen) {
              case Some(t) -> t.span
              case None -> {
                emitErr(st, "P0051", "expected ')' to close parenthesised type expression", peekSpan(st))
                ty.span
              }
            }
            val head = match ty.kind {
              case TRefined(mp, _) -> mp
              case TRef(mp) -> mp
              case _ -> ModulePath(segments = newList(), span = ty.span)
            }
            mkExpr(EPath(path = head), joinSpans(tok.span, ty.span))
          } else {
            val _ = advance(st)
            if isPunct(peekToken(st), RParen) {
              val endTok = advance(st)
              // `() -> expr` is the zero-param bare lambda literal (#4748,
              // #5646): a following `->` reinterprets the just-consumed
              // empty parens as an empty `LambdaParams` list instead of the
              // Unit literal `()` would otherwise be.  Suppressed (#5667)
              // in a match-arm guard / `SRule` LHS, where the `->` belongs
              // to the enclosing construct, not a lambda.
              if (not suppressArrowLambda) and isPunct(peekToken(st), Arrow) {
                val noParams: List[LambdaParam] = newList()
                parseArrowLambdaTail(st, tok.span, noParams)
              } else {
                mkExpr(ELiteral(lit = LUnit), joinSpans(tok.span, endTok.span))
              }
            } else {
              val inner = parseDelimitedExpr(st)
              if isPunct(peekToken(st), Comma) {
                val items: List[Expr] = newList()
                items.add(inner)
                var keepGoing = true
                while keepGoing {
                  if isPunct(peekToken(st), Comma) {
                    val _ = advance(st)
                    if not isPunct(peekToken(st), RParen) {
                      items.add(parseDelimitedExpr(st))
                    }
                  } else {
                    keepGoing = false
                  }
                }
                val endSpan = match tryEatPunct(st, RParen) {
                  case Some(t) -> t.span
                  case None -> {
                    emitErr(st, "P0051", "expected ')' to close tuple expression", peekSpan(st))
                    items[items.count - 1].span
                  }
                }
                if (not suppressArrowLambda) and isPunct(peekToken(st), Arrow) {
                  match exprListAsLambdaParams(items) {
                    case Some(ps) -> parseArrowLambdaTail(st, tok.span, ps)
                    case None -> mkExpr(ETuple(exprs = items), joinSpans(tok.span, endSpan))
                  }
                } else {
                  mkExpr(ETuple(exprs = items), joinSpans(tok.span, endSpan))
                }
              } else {
                val endSpan = match tryEatPunct(st, RParen) {
                  case Some(t) -> t.span
                  case None -> {
                    emitErr(st, "P0051", "expected ')' to close parenthesised expression", peekSpan(st))
                    inner.span
                  }
                }
                if (not suppressArrowLambda) and isPunct(peekToken(st), Arrow) {
                  match exprAsLambdaParam(inner) {
                    case Some(p) -> {
                      val ps: List[LambdaParam] = newList()
                      ps.add(p)
                      parseArrowLambdaTail(st, tok.span, ps)
                    }
                    case None -> mkExpr(EParen(inner = inner), joinSpans(tok.span, endSpan))
                  }
                } else {
                  mkExpr(EParen(inner = inner), joinSpans(tok.span, endSpan))
                }
              }
            }
          }
        }
        case LBracket -> {
          val startTok = advance(st)
          val xs: List[Expr] = newList()
          if not isPunct(peekToken(st), RBracket) {
            xs.add(parseDelimitedExpr(st))
            var keepGoing = true
            while keepGoing {
              if isPunct(peekToken(st), Comma) {
                val _ = advance(st)
                if not isPunct(peekToken(st), RBracket) {
                  xs.add(parseDelimitedExpr(st))
                }
              } else {
                keepGoing = false
              }
            }
          }
          val endSpan = match tryEatPunct(st, RBracket) {
            case Some(t) -> t.span
            case None -> {
              emitErr(st, "P0192", "expected ']' to close list literal", peekSpan(st))
              startTok.span
            }
          }
          mkExpr(EList(exprs = xs), joinSpans(startTok.span, endSpan))
        }
        case LBrace -> parseLambdaExpr(st)
        case _ -> {
          emitErr(st, "P0050", "expected an expression", tok.span)
          val _ = advance(st)
          mkExpr(EError, tok.span)
        }
      }
    }
    case TKeyword(k) -> {
      match k {
        case KwSelf -> {
          val _ = advance(st)
          mkExpr(ESelf, tok.span)
        }
        case KwResult -> {
          val _ = advance(st)
          // Bare `result` only means the reserved contract-result value
          // inside a `requires:`/`ensures:`/`when:` clause's own expression
          // body (`ParseState.inContractClauseExpr`, set by
          // `parseContractClauseExpr`).  Everywhere else it is a plain
          // identifier reference — a local `var`/`val` bound to the name
          // `result` (already accepted as a binding name by
          // `tryEatIdentOrContextual` / pattern parsing) must resolve back
          // to that binding, not silently become `EResult` (#5735: doing so
          // let a local named `result` be declared but never referenced by
          // name again, since every later mention miscompiled as the
          // contract keyword).
          if st.inContractClauseExpr {
            mkExpr(EResult, tok.span)
          } else {
            val segs: List[String] = newList()
            segs.add("result")
            mkExpr(EPath(path = ModulePath(segments = segs, span = tok.span)), tok.span)
          }
        }
        case KwIf -> parseIfExpr(st)
        case KwMatch -> parseMatchExpr(st)
        case KwAwait -> {
          val opTok = advance(st)
          val inner = parsePostfixExpr(st)
          mkExpr(EAwait(inner = inner), joinSpans(opTok.span, inner.span))
        }
        case KwYield -> {
          val opTok = advance(st)
          // `yield` uses expression (assignment) precedence so `yield a * 2`
          // parses as `yield (a * 2)`, matching the spec §7.2 and D071.
          // `await` and `spawn` use postfix precedence (parsePostfixExpr).
          val inner = parseExpr(st)
          mkExpr(EYield(inner = inner), joinSpans(opTok.span, inner.span))
        }
        case KwSpawn -> {
          val opTok = advance(st)
          val inner = parsePostfixExpr(st)
          mkExpr(ESpawn(inner = inner), joinSpans(opTok.span, inner.span))
        }
        case KwOld -> {
          val opTok = advance(st)
          match tryEatPunct(st, LParen) {
            case Some(_) -> {
            }
            case None -> {
              emitErr(st, "P0190", "expected '(' after 'old'", peekSpan(st))
            }
          }
          val inner = parseDelimitedExpr(st)
          val endSpan = match tryEatPunct(st, RParen) {
            case Some(t) -> t.span
            case None -> {
              emitErr(st, "P0191", "expected ')' to close 'old(...)'", peekSpan(st))
              inner.span
            }
          }
          mkExpr(EOld(inner = inner), joinSpans(opTok.span, endSpan))
        }
        case KwReturn -> {
          val stmt = parseStatement(st)
          val blk = Block(statements = singletonList(stmt), span = stmt.span)
          mkExpr(EBlock(block = blk), stmt.span)
        }
        case KwThrow -> {
          val stmt = parseStatement(st)
          val blk = Block(statements = singletonList(stmt), span = stmt.span)
          mkExpr(EBlock(block = blk), stmt.span)
        }
        case KwTry -> {
          val stmt = parseStatement(st)
          val blk = Block(statements = singletonList(stmt), span = stmt.span)
          mkExpr(EBlock(block = blk), stmt.span)
        }
        case _ -> match contextualIdentKeyword(k) {
          // A pure position-introducer keyword (`entry`, `type`, …) used as a
          // value is an ordinary identifier reference (D093).
          case Some(name) -> {
            val nameTok = advance(st)
            val segs: List[String] = newList()
            segs.add(name)
            mkExpr(EPath(path = ModulePath(segments = segs, span = nameTok.span)), nameTok.span)
          }
          case None -> {
            // A genuinely reserved keyword in expression position: name it
            // explicitly rather than emitting a bare "expected an expression",
            // so the author sees the actual cause (D093).
            emitErr(
              st,
              "P0051",
              "'" + keywordSpelling(k) + "' is a reserved keyword and cannot be used as an identifier or value here",
              tok.span
            )
            val _ = advance(st)
            mkExpr(EError, tok.span)
          }
        }
      }
    }
    case TIdent(name) -> {
      if name == "unsafe" {
        val opTok = advance(st)
        val body = parseBlock(st)
        mkExpr(EUnsafe(block = body), joinSpans(opTok.span, body.span))
      } else if name == "forall" and isQuantifierContext(st) {
        parseQuantifierExpr(st, true)
      } else if name == "exists" and isQuantifierContext(st) {
        parseQuantifierExpr(st, false)
      } else if name == "break" {
        val stmt = parseStatement(st)
        val blk = Block(statements = singletonList(stmt), span = stmt.span)
        mkExpr(EBlock(block = blk), stmt.span)
      } else if name == "continue" {
        val stmt = parseStatement(st)
        val blk = Block(statements = singletonList(stmt), span = stmt.span)
        mkExpr(EBlock(block = blk), stmt.span)
      } else {
        val nameTok = advance(st)
        val nm = identStr(nameTok.token)
        val segs: List[String] = newList()
        segs.add(nm)
        val path = ModulePath(segments = segs, span = nameTok.span)
        mkExpr(EPath(path = path), nameTok.span)
      }
    }
    case _ -> {
      emitErr(st, "P0050", "expected an expression", tok.span)
      val _ = advance(st)
      mkExpr(EError, tok.span)
    }
  }
}

// Small helper: make a list with a single element (avoids newList + add dance
// in expression position where the list is not used again).
func singletonList(stmt: in Statement): List[Statement] {
  val xs: List[Statement] = newList()
  xs.add(stmt)
  xs
}

// True when the next token begins on the same line the last consumed token
// ended on.  A `(` / `[` postfix continuation (call arguments, index) must be
// line-adjacent to the expression it extends: the lexer never inserts
// statement ends inside braces (`maybeEmitStmtEnd` is gated on bracket depth
// 0), so without this check a statement-initial parenthesized expression on
// the next line — `val cp = toInt(c)` followed by `(cp >= 48 and cp <= 57)
// or …` — silently parsed as a CALL of the previous line's value
// (`toInt(c)(…)`), the #5572 mis-parse.  `.`-chains and leading binary
// operators still continue across newlines: only the two bracketing postfix
// forms are line-gated, mirroring the language reference's
// statements-terminate-at-newlines rule.
func postfixOnSameLine(st: in ParseState): Bool {
  lastSpan(st).endPos.line == peek(st).span.startPos.line
}

pub func parsePostfixExpr(st: inout ParseState): Expr {
  parsePostfixTail(st, parsePrimaryExpr(st))
}

// The calls, member accesses, `?`s and indexings that follow `base`.
func parsePostfixTail(st: inout ParseState, base: in Expr): Expr {
  var e = base
  var keep = true
  while keep {
    if isPunct(peekToken(st), LParen) and postfixOnSameLine(st) {
      val _ = advance(st)
      val args: List[CallArg] = newList()
      if not isPunct(peekToken(st), RParen) {
        args.add(parseCallArg(st))
        var keepArgs = true
        while keepArgs {
          if isPunct(peekToken(st), Comma) {
            val _ = advance(st)
            if not isPunct(peekToken(st), RParen) {
              args.add(parseCallArg(st))
            }
          } else {
            keepArgs = false
          }
        }
      }
      val endSpan = match tryEatPunct(st, RParen) {
        case Some(t) -> t.span
        case None -> {
          emitErr(st, "P0080", "expected ')' to close call argument list", peekSpan(st))
          e.span
        }
      }
      e = mkExpr(ECall(fn = e, args = args), joinSpans(e.span, endSpan))
    } else if isPunct(peekToken(st), Dot) {
      val _ = advance(st)
      match tryEatMemberName(st) {
        case Some(ns) -> {
          e = mkExpr(EMember(receiver = e, memberName = ns.name), joinSpans(e.span, ns.span))
        }
        case None -> {
          emitErr(st, "P0081", "expected an identifier after '.'", peekSpan(st))
          keep = false
        }
      }
    } else if isPunct(peekToken(st), Question) {
      val qTok = advance(st)
      e = mkExpr(EPropagate(inner = e), joinSpans(e.span, qTok.span))
    } else if isPunct(peekToken(st), LBracket) and postfixOnSameLine(st) {
      val _ = advance(st)
      val xs: List[Expr] = newList()
      if not isPunct(peekToken(st), RBracket) {
        xs.add(parseDelimitedExpr(st))
        var keepIdx = true
        while keepIdx {
          if isPunct(peekToken(st), Comma) {
            val _ = advance(st)
            if not isPunct(peekToken(st), RBracket) {
              xs.add(parseDelimitedExpr(st))
            }
          } else {
            keepIdx = false
          }
        }
      }
      val endSpan = match tryEatPunct(st, RBracket) {
        case Some(t) -> t.span
        case None -> {
          emitErr(st, "P0083", "expected ']' to close index expression", peekSpan(st))
          e.span
        }
      }
      e = mkExpr(EIndex(receiver = e, indices = xs), joinSpans(e.span, endSpan))
    } else {
      keep = false
    }
  }
  e
}

func parseCallArg(st: inout ParseState): CallArg {
  val saved = mark(st)
  match peekToken(st) {
    case TIdent(name) -> {
      val nameTok = advance(st)
      if isPunct(peekToken(st), Eq) {
        val _ = advance(st)
        val value = parseDelimitedExpr(st)
        CANamed(name = name, value = value, span = joinSpans(nameTok.span, value.span))
      } else {
        reset(st, saved)
        CAPositional(expr = parseDelimitedExpr(st))
      }
    }
    case _ -> CAPositional(expr = parseDelimitedExpr(st))
  }
}

pub func parseIfExpr(st: inout ParseState): Expr {
  val startTok = advance(st)  // 'if'
  // #6601: `cond` is bounded by `then`/`{` (never a valid binary/postfix
  // continuation), so a legitimate nested lambda reached here can never
  // itself be the tail-position paren-group an ancestor retry is
  // suppressing — clear suppression for `cond`'s duration, same reasoning
  // as `parseDelimitedExpr`.
  val cond = parseDelimitedExpr(st)
  if isKw(peekToken(st), KwThen) {
    val _ = advance(st)
    // `thenExpr` is likewise bounded — it always stops at the mandatory
    // `else` keyword, which isn't a valid expression continuation either.
    val thenExpr = parseDelimitedExpr(st)
    match tryEatKw(st, KwElse) {
      case Some(_) -> {
      }
      case None -> {
        emitErr(st, "P0200", "expected 'else' in `if … then … else …` expression", peekSpan(st))
      }
    }
    // `elseExpr` is deliberately left as a plain `parseExpr` (NOT
    // `parseDelimitedExpr`): unlike `cond`/`thenExpr`, it has no closing
    // token of its own — it's the last component of the ternary form, so
    // it extends via ordinary precedence climbing exactly like the tail
    // of an enclosing guard/statement would (e.g. `if a then b else c and
    // (flag) -> 1`, where the ambiguous `(flag)` is parsed from INSIDE
    // this very call). It must keep inheriting the ambient
    // `suppressArrowLambda` so an enclosing `parseArrowSensitiveExpr`/
    // `parseStatementLeadExpr` retry can still resolve its own trailing
    // `->` correctly — delimiting it here would reintroduce the
    // #5667/#5668 bug for the ternary-if-else tail position.
    val elseExpr = parseExpr(st)
    mkExpr(
      EIf(
        cond = cond,
        thenBranch = EOBExpr(expr = thenExpr),
        elseBranch = Some(value = EOBExpr(expr = elseExpr)),
        thenForm = true
      ),
      joinSpans(startTok.span, elseExpr.span)
    )
  } else {
    val thenBlock = parseBlock(st)
    val elseBranch: Option[ExprOrBlock] = if isKw(peekToken(st), KwElse) {
      val _ = advance(st)
      if isKw(peekToken(st), KwIf) {
        val elseIf = parseIfExpr(st)
        Some(value = EOBExpr(expr = elseIf))
      } else {
        val blk = parseBlock(st)
        Some(value = EOBBlock(block = blk))
      }
    } else {
      None
    }
    val endSpan = match elseBranch {
      case Some(eob) -> {
        match eob {
          case EOBExpr(e) -> e.span
          case EOBBlock(b) -> b.span
        }
      }
      case None -> thenBlock.span
    }
    mkExpr(
      EIf(cond = cond, thenBranch = EOBBlock(block = thenBlock), elseBranch = elseBranch, thenForm = false),
      joinSpans(startTok.span, endSpan)
    )
  }
}

// parseArrowSensitiveExpr: parse an expression whose immediately-following
// `->` belongs to something else — a match-arm guard's own arm separator
// (`case x if <this> -> body`), or an `SRule` statement's rule arrow
// (`<this> -> rhs`) — so the bare-parenthesised-lambda reinterpretation
// (#4748/#5646) must not swallow it.
//
// A simple "suppress for the first primary expression only" flag (the
// original #5667 fix) isn't enough: `parseExpr`'s precedence-climbing
// parses the guard/statement's LEFTMOST operand first, so a compound
// expression like `flag and (cond) -> 1` clears the suppression while
// parsing `flag`, leaving `(cond) -> 1` free to misparse as a lambda by
// the time the parser reaches it (#5668).
//
// Instead: parse normally first (full lambda support, so a legitimate
// nested lambda call argument anywhere in the expression — e.g.
// `list.any((v) -> v > 0) and flag` — still works, since a call's own
// `)` naturally separates it from whatever follows). Only if the `->`
// this function's caller needs turns out to be missing afterward — proof
// some trailing paren-group swallowed it — reset to the start and re-parse
// with suppression held for the retry.
//
// #5672: suppression alone would also break a legitimate nested lambda
// call argument that happens to sit alongside a later ambiguous trailing
// paren-group in the SAME expression (e.g.
// `xs.any((v) -> v > 0) and (flag)`) — the retry needs `(v) -> v > 0` to
// keep forming a lambda while `(flag)` does not. `suppressArrowLambda` is
// still a single flag, but `parseDelimitedExpr` (see its doc) clears it
// for the duration of any recursive parse the caller already bounds with
// its own terminator — a call argument, list/index element, tuple item,
// interpolation hole — so only a bare *tail-position* paren-group (one
// reachable from this function's own top-level `parseExpr` call without
// passing through such a delimiter) is ever affected by the retry's
// suppression.
func parseArrowSensitiveExpr(st: inout ParseState): Expr {
  val savedPos = mark(st)
  val savedDiagsCount = st.diags.count
  val savedCstEventsCount = st.cstEvents.count
  val e = parseExpr(st)
  if isPunct(peekToken(st), Arrow) {
    e
  } else {
    reset(st, savedPos)
    while st.diags.count > savedDiagsCount {
      st.diags.removeAt(st.diags.count - 1)
    }
    // Unlike `reset`'s own token-position rewind, `parseExpr` (unique among
    // this parser's other mark/reset speculation, which only does raw
    // token matching — see `parseLambdaExpr`'s tentative paren-list scan)
    // emits real `cstStart`/`cstFinish` events for the abandoned attempt.
    // Those events are unreachable by any current CST consumer (`Lyric.Fmt`'s
    // `itemNodes`/`harvestTrivia` walk stops at the first `SkItem` boundary
    // and never descends into expression-level nodes), but leaving them in
    // place would still corrupt `buildGreenTree`'s reconstruction for any
    // future consumer that does look that deep — so truncate them too.
    while st.cstEvents.count > savedCstEventsCount {
      st.cstEvents.removeAt(st.cstEvents.count - 1)
    }
    // Save/restore (not hardcode false) so a guard nested inside another
    // guard's own retry (reachable only through a `parseDelimitedExpr`-
    // cleared context, e.g. a call-argument lambda body) can't clobber an
    // enclosing retry's suppression once this one finishes.
    val savedSuppress = st.suppressArrowLambda
    st.suppressArrowLambda = true
    val e2 = parseExpr(st)
    st.suppressArrowLambda = savedSuppress
    e2
  }
}

// #6601: every branch here is a match arm's BODY, reached only after the
// arm's own `->` has already been consumed by `parseMatchArm` — none of
// these forms carries a trailing-arrow ambiguity of its own, and each is
// bounded by the arm separator (`TStmtEnd`/`,`) or the match's closing
// `}`, exactly like the already-delimited call-argument/list-item sites.
// So each is parsed with `parseDelimitedExpr`/`parseDelimitedStmt` to
// stop an ancestor guard/statement's retry-held `suppressArrowLambda`
// from leaking into a legitimate nested lambda inside the body.
func parseMatchArmBody(st: inout ParseState): ExprOrBlock {
  if isPunct(peekToken(st), LBrace) {
    EOBBlock(block = parseBlock(st))
  } else if isKw(peekToken(st), KwReturn) or isKw(peekToken(st), KwThrow) {
    val stmt = parseDelimitedStmt(st)
    val stmts: List[Statement] = newList()
    stmts.add(stmt)
    EOBBlock(block = Block(statements = stmts, span = stmt.span))
  } else if identStr(peekToken(st)) == "break" or identStr(peekToken(st)) == "continue" {
    val stmt = parseDelimitedStmt(st)
    val stmts: List[Statement] = newList()
    stmts.add(stmt)
    EOBBlock(block = Block(statements = stmts, span = stmt.span))
  } else {
    val startSpan = peekSpan(st)
    val e = parseDelimitedExpr(st)
    if isAssignPunct(peekToken(st)) {
      // `case p -> x = v`: an assignment is a statement, not an expression,
      // so the arm body is the one-statement block (#9390).
      val stmt = finishExprStatement(st, e, startSpan)
      val stmts: List[Statement] = newList()
      stmts.add(stmt)
      EOBBlock(block = Block(statements = stmts, span = stmt.span))
    } else {
      EOBExpr(expr = e)
    }
  }
}

func parseMatchArm(st: inout ParseState): MatchArm {
  val startSpan = peekSpan(st)
  match tryEatKw(st, KwCase) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0201", "expected 'case' to start a match arm", peekSpan(st))
    }
  }
  val pat = parsePattern(st)
  val guard: Option[Expr] = if isKw(peekToken(st), KwWhere) or isKw(peekToken(st), KwIf) {
    val _ = advance(st)
    // #5667/#5668: a guard ending in a parenthesised bare-identifier group
    // (`if (y) -> body`, or the compound `if flag and (cond) -> body`)
    // must not let the bare-lambda reinterpretation (#4748/#5646) swallow
    // the match arm's own `->` separator — see `parseArrowSensitiveExpr`.
    Some(value = parseArrowSensitiveExpr(st))
  } else {
    None
  }
  match tryEatPunct(st, Arrow) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0202", "expected '->' after match-arm pattern", peekSpan(st))
    }
  }
  val body = parseMatchArmBody(st)
  val endSpan = match body { case EOBExpr(e) -> e.span; case EOBBlock(b) -> b.span }
  MatchArm(pattern = pat, guard = guard, body = body, span = joinSpans(startSpan, endSpan))
}

pub func parseMatchExpr(st: inout ParseState): Expr {
  val startTok = advance(st)  // 'match'
  // #6601: `scrutinee` is bounded by the mandatory `{` that starts the arm
  // list (never a valid expression continuation), so — like `parseIfExpr`'s
  // `cond` — it can't itself be the tail-position paren-group an ancestor
  // retry is suppressing. Clear suppression for its duration.
  val scrutinee = parseDelimitedExpr(st)
  match tryEatPunct(st, LBrace) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0203", "expected '{' to start match arms", peekSpan(st))
    }
  }
  val _ = skipStmtEnds(st)
  val arms: List[MatchArm] = newList()
  while not isPunct(peekToken(st), RBrace) and not isAtEnd(st) {
    val before = mark(st)
    arms.add(parseMatchArm(st))
    if peekToken(st) == TStmtEnd or isPunct(peekToken(st), Comma) {
      val _ = advance(st)
      val _ = skipStmtEnds(st)
    } else {
      match peekToken(st) {
        case TStmtEnd -> {
          val _ = advance(st)
          val _ = skipStmtEnds(st)
        }
        case TPunct(p) -> {
          match p {
            case Comma -> {
              val _ = advance(st)
              val _ = skipStmtEnds(st)
            }
            case _ -> {
            }
          }
        }
        case _ -> {
        }
      }
    }
    forceAdvanceIfStuck(st, before)
  }
  val endSpan = match tryEatPunct(st, RBrace) {
    case Some(t) -> t.span
    case None -> {
      emitErr(st, "P0204", "expected '}' to close match expression", peekSpan(st))
      scrutinee.span
    }
  }
  mkExpr(EMatch(scrutinee = scrutinee, arms = arms), joinSpans(startTok.span, endSpan))
}

func parseQuantifierBinder(st: inout ParseState): PropertyBinder {
  val nameTok = peek(st)
  val ns = match tryEatIdent(st) {
    case Some(n) -> n
    case None -> {
      emitErr(st, "P0300", "expected an identifier in quantifier binder", nameTok.span)
      NameAndSpan(name = "<error>", span = nameTok.span)
    }
  }
  match tryEatPunct(st, Colon) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0301", "expected ':' in quantifier binder", peekSpan(st))
    }
  }
  val ty = parseTypeExpr(st)
  PropertyBinder(name = ns.name, ty = ty, span = joinSpans(ns.span, ty.span))
}

func parseQuantifierExpr(st: inout ParseState, isForall: in Bool): Expr {
  val startTok = advance(st)  // 'forall' or 'exists'
  if not st.quantifierAllowed {
    emitErr(
      st,
      "P0344",
      "`" + (if isForall { "forall" } else { "exists" }) +
        "` may only appear in a contract clause (requires:, ensures:, invariant:); it cannot be evaluated as an ordinary expression",
      startTok.span
    )
  }
  match tryEatPunct(st, LParen) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0302", "expected '(' after quantifier", peekSpan(st))
    }
  }
  val binders: List[PropertyBinder] = newList()
  if not isPunct(peekToken(st), RParen) {
    binders.add(parseQuantifierBinder(st))
    var keepGoing = true
    while keepGoing {
      if isPunct(peekToken(st), Comma) {
        val _ = advance(st)
        if not isPunct(peekToken(st), RParen) {
          binders.add(parseQuantifierBinder(st))
        }
      } else {
        keepGoing = false
      }
    }
  }
  match tryEatPunct(st, RParen) {
    case Some(_) -> {
    }
    case None -> {
      emitErr(st, "P0303", "expected ')' to close quantifier binder list", peekSpan(st))
    }
  }
  val _ = skipStmtEnds(st)
  val whereExpr: Option[Expr] = if isKw(peekToken(st), KwWhere) {
    val _ = advance(st)
    Some(value = parseOrExpr(st))
  } else {
    None
  }
  val _ = skipStmtEnds(st)
  var bodyForm: QuantBodyForm = QBodyBare
  val body = if identStr(peekToken(st)) == "implies" {
    val _ = advance(st)
    // `implies` cannot end the quantifier: its body may start on the next
    // line.
    val _ = skipStmtEnds(st)
    bodyForm = QBodyImplies
    // `implies { e }` is a braced body after `implies` (#8322); read as an
    // expression, the `{` would open a lambda.
    if isPunct(peekToken(st), LBrace) {
      val blk = parseBlock(st)
      val blockExpr = mkExpr(EBlock(block = blk), blk.span)
      rejectBracedImpliesContinuation(st, blockExpr)
      blockExpr
    } else {
      parseExpr(st)
    }
  } else if isPunct(peekToken(st), LBrace) {
    bodyForm = QBodyBraced
    val blk = parseBlock(st)
    mkExpr(EBlock(block = blk), blk.span)
  } else {
    parseExpr(st)
  }
  val kind = if isForall {
    EForall(binders = binders, whereExpr = whereExpr, body = body, bodyForm = bodyForm)
  } else {
    EExists(binders = binders, whereExpr = whereExpr, body = body, bodyForm = bodyForm)
  }
  mkExpr(kind, joinSpans(startTok.span, body.span))
}

pub func parseLambdaExpr(st: inout ParseState): Expr {
  val startTok = advance(st)  // '{'
  val saved = mark(st)
  val _ = skipStmtEnds(st)

  // Try to detect lambda params: comma-separated `name [: type]` list
  // followed by `->`.
  val lambdaParams: List[LambdaParam] = newList()
  var hasArrow = false

  if isPunct(peekToken(st), Arrow) {
    // `{ -> body }` — zero params.
    val _ = advance(st)
    hasArrow = true
  } else if isPunct(peekToken(st), LParen) {
    // Parenthesised param list: `( name [: type] {, name [: type]} ) ->`
    // (grammar.ebnf `LambdaParams` alternative 3, e.g. `{ (k, v) -> ... }`).
    // Tentatively parse it; if it doesn't resolve to `) ->`, this wasn't a
    // param list after all (e.g. a tuple expression opening the lambda
    // body) — back all the way out to `saved` and fall through to
    // body-block parsing, exactly like the no-params case below.
    val parenSavePos = mark(st)
    val lambdaParamsSaveCount = lambdaParams.count
    val _ = advance(st)  // '('
    var parenHeadOk = true
    if not isPunct(peekToken(st), RParen) {
      var keepTryingParen = true
      while keepTryingParen and parenHeadOk {
        match peekToken(st) {
          case TIdent(pname) -> {
            val pNameTok = advance(st)
            val pTy: Option[TypeExpr] = if isPunct(peekToken(st), Colon) {
              val _ = advance(st)
              Some(value = parseTypeExprNoArrow(st))
            } else {
              None
            }
            val pEndSp = match pTy { case Some(t) -> t.span; case None -> pNameTok.span }
            lambdaParams.add(LambdaParam(name = pname, ty = pTy, span = joinSpans(pNameTok.span, pEndSp), parenthesized = true))
            if isPunct(peekToken(st), Comma) {
              val _ = advance(st)
            } else {
              keepTryingParen = false
            }
          }
          case _ -> {
            parenHeadOk = false
            keepTryingParen = false
          }
        }
      }
    }
    if parenHeadOk and isPunct(peekToken(st), RParen) {
      val _ = advance(st)  // ')'
      if isPunct(peekToken(st), Arrow) {
        val _ = advance(st)
        hasArrow = true
      } else {
        reset(st, parenSavePos)
        while lambdaParams.count > lambdaParamsSaveCount {
          lambdaParams.removeAt(lambdaParams.count - 1)
        }
      }
    } else {
      reset(st, parenSavePos)
      while lambdaParams.count > lambdaParamsSaveCount {
        lambdaParams.removeAt(lambdaParams.count - 1)
      }
    }
  } else {
    // Try comma-separated ident [: type] list.
    val savePos = mark(st)
    var headOk = true
    var keepTrying = true
    while keepTrying and headOk {
      match peekToken(st) {
        case TIdent(name) -> {
          val nameTok = advance(st)
          val ty: Option[TypeExpr] = if isPunct(peekToken(st), Colon) {
            val _ = advance(st)
            Some(value = parseTypeExprNoArrow(st))
          } else {
            None
          }
          val endSp = match ty { case Some(t) -> t.span; case None -> nameTok.span }
          lambdaParams.add(LambdaParam(name = name, ty = ty, span = joinSpans(nameTok.span, endSp)))
          if isPunct(peekToken(st), Comma) {
            val _ = advance(st)
          } else {
            keepTrying = false
          }
        }
        case _ -> {
          headOk = false
          keepTrying = false
        }
      }
    }
    if headOk and isPunct(peekToken(st), Arrow) {
      val _ = advance(st)
      hasArrow = true
    } else {
      reset(st, savePos)
      // Clear lambdaParams since we backtracked.
      var ci = lambdaParams.count - 1
      while ci >= 0 {
        // No clear() on List in stdlib; remove by rebuilding.
        ci = -1  // break
      }
      // Re-create empty list effect: we just leave lambdaParams as-is
      // but won't use it since hasArrow = false.
    }
  }

  val stmts: List[Statement] = newList()
  val _ = skipStmtEnds(st)
  while not isPunct(peekToken(st), RBrace) and not isAtEnd(st) {
    val before = mark(st)
    stmts.add(parseDelimitedStmt(st))
    match peekToken(st) {
      case TStmtEnd -> {
        val _ = advance(st)
        val _ = skipStmtEnds(st)
      }
      case TPunct(p) -> {
        match p {
          case Semi -> {
            val _ = advance(st)
            val _ = skipStmtEnds(st)
          }
          case _ -> {
          }
        }
      }
      case _ -> {
      }
    }
    forceAdvanceIfStuck(st, before)
  }
  val endSpan = match tryEatPunct(st, RBrace) {
    case Some(t) -> t.span
    case None -> {
      emitErr(st, "P0205", "expected '}' to close lambda / block", peekSpan(st))
      startTok.span
    }
  }
  val body = Block(statements = stmts, span = joinSpans(startTok.span, endSpan))
  if hasArrow {
    mkExpr(ELambda(lambdaParams = lambdaParams, body = body), joinSpans(startTok.span, endSpan))
  } else if st.blockBraces {
    // Synthesised contract source: an arrow-less brace expression is a
    // block expression (see `ParseState.blockBraces`).
    mkExpr(EBlock(block = body), joinSpans(startTok.span, endSpan))
  } else {
    val emptyParams: List[LambdaParam] = newList()
    mkExpr(ELambda(lambdaParams = emptyParams, body = body), joinSpans(startTok.span, endSpan))
  }
}

/// True iff `v` with suffix `sfx` is the magnitude of a signed type's
/// minimum (`9223372036854775808`, carried as Long.MinValue's pattern, or
/// `2147483648i32`, `32768i16`, `128i8`): the one magnitude past the type's
/// maximum that the lexer admits, well-formed only under a unary minus.
func isSignedMinMagnitude(v: in Long, sfx: in IntSuffix): Bool {
  match sfx {
    case NoIntSuffix -> v == -9223372036854775808i64
    case I64 -> v == -9223372036854775808i64
    case I32 -> v == 2147483648i64
    case I16 -> v == 32768i64
    case I8 -> v == 128i64
    case _ -> false
  }
}

// #425 item 5 / #1174 / #7847: when `parsePrefixExpr` collapses a `-`
// token followed by a signed minimum's magnitude (`9223372036854775808`,
// `128i8`, ...) into PreNeg + LInt, the lexer's L0010 against the bare
// literal is a false positive — the wrapper makes the value well-formed
// (the type's minimum).  Walk the diagnostics in reverse order so we drop
// the most recent L0010 whose span ends exactly at the inner literal's
// end, leaving any earlier unrelated L0010 in place.
func cancelMinValueDiagIfWrapped(st: inout ParseState, inner: in Expr): Unit {
  match inner.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, sfx, _) -> {
        if isSignedMinMagnitude(v, sfx) {
          val innerEnd = inner.span.endPos.offset
          var i = st.diags.count - 1
          var done = false
          while not done and i >= 0 {
            val d = st.diags[i]
            if d.code == "L0010" and d.span.endPos.offset == innerEnd {
              st.diags.removeAt(i)
              done = true
            }
            i = i - 1
          }
        }
      }
      case _ -> {
      }
    }
    case _ -> {
    }
  }
}

pub func parsePrefixExpr(st: inout ParseState): Expr {
  if isPunct(peekToken(st), Minus) {
    val opTok = advance(st)
    val inner = parsePrefixExpr(st)
    // #425 item 5 / #1174 / #7847: the lexer fires L0010 against a
    // bare signed minimum's magnitude (`9223372036854775808`, `128i8`).
    // As the operand of a unary minus the pair is the type's minimum
    // and well-formed, so cancel the lexer's diagnostic here.
    cancelMinValueDiagIfWrapped(st, inner)
    mkExpr(EPrefix(op = PreNeg, operand = inner), joinSpans(opTok.span, inner.span))
  } else if isKw(peekToken(st), KwNot) {
    val opTok = advance(st)
    val inner = parsePrefixExpr(st)
    mkExpr(EPrefix(op = PreNot, operand = inner), joinSpans(opTok.span, inner.span))
  } else if isPunct(peekToken(st), Amp) {
    val opTok = advance(st)
    val inner = parsePrefixExpr(st)
    mkExpr(EPrefix(op = PreRef, operand = inner), joinSpans(opTok.span, inner.span))
  } else {
    parsePostfixExpr(st)
  }
}

func parseMulExpr(st: inout ParseState): Expr {
  var lhs = parsePrefixExpr(st)
  var keep = true
  while keep {
    if isPunct(peekToken(st), Star) {
      val _ = advance(st)
      val rhs = parsePrefixExpr(st)
      lhs = mkExpr(EBinop(op = BMul, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else if isPunct(peekToken(st), Slash) {
      val _ = advance(st)
      val rhs = parsePrefixExpr(st)
      lhs = mkExpr(EBinop(op = BDiv, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else if isPunct(peekToken(st), Percent) {
      val _ = advance(st)
      val rhs = parsePrefixExpr(st)
      lhs = mkExpr(EBinop(op = BMod, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else {
      keep = false
    }
  }
  lhs
}

func parseAddExpr(st: inout ParseState): Expr {
  var lhs = parseMulExpr(st)
  var keep = true
  while keep {
    if isPunct(peekToken(st), Plus) {
      val _ = advance(st)
      val rhs = parseMulExpr(st)
      lhs = mkExpr(EBinop(op = BAdd, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else if isPunct(peekToken(st), Minus) {
      val _ = advance(st)
      val rhs = parseMulExpr(st)
      lhs = mkExpr(EBinop(op = BSub, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else {
      keep = false
    }
  }
  lhs
}

func parseCoalesceExpr(st: inout ParseState): Expr {
  val lhs = parseAddExpr(st)
  val savedPos = mark(st)
  val _ = skipStmtEnds(st)
  if isPunct(peekToken(st), QuestionQuestion) {
    val _ = advance(st)
    val rhs = parseCoalesceExpr(st)
    mkExpr(EBinop(op = BCoalesce, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
  } else {
    reset(st, savedPos)
    lhs
  }
}

func parseCompareExpr(st: inout ParseState): Expr {
  val lhs = parseCoalesceExpr(st)
  var op: Option[BinOp] = None
  if isPunct(peekToken(st), EqEq) {
    op = Some(value = BEq)
  } else if isPunct(peekToken(st), NotEq) {
    op = Some(value = BNeq)
  } else if isPunct(peekToken(st), Lt) {
    op = Some(value = BLt)
  } else if isPunct(peekToken(st), LtEq) {
    op = Some(value = BLte)
  } else if isPunct(peekToken(st), Gt) {
    op = Some(value = BGt)
  } else if isPunct(peekToken(st), GtEq) {
    op = Some(value = BGte)
  }
  match op {
    case None -> lhs
    case Some(binop) -> {
      val _ = advance(st)
      val rhs = parseCoalesceExpr(st)
      // Detect chained comparison.
      var chainOp: Option[BinOp] = None
      if isPunct(peekToken(st), EqEq) {
        chainOp = Some(value = BEq)
      } else if isPunct(peekToken(st), NotEq) {
        chainOp = Some(value = BNeq)
      } else if isPunct(peekToken(st), Lt) {
        chainOp = Some(value = BLt)
      } else if isPunct(peekToken(st), LtEq) {
        chainOp = Some(value = BLte)
      } else if isPunct(peekToken(st), Gt) {
        chainOp = Some(value = BGt)
      } else if isPunct(peekToken(st), GtEq) {
        chainOp = Some(value = BGte)
      }
      match chainOp {
        case Some(_) -> {
          emitErr(st, "P0082", "comparison operators do not chain (use parentheses)", peekSpan(st))
        }
        case None -> {
        }
      }
      mkExpr(EBinop(op = binop, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    }
  }
}

func parseAndExpr(st: inout ParseState): Expr {
  var lhs = parseCompareExpr(st)
  var keep = true
  while keep {
    if isKw(peekToken(st), KwAnd) {
      val _ = advance(st)
      val rhs = parseCompareExpr(st)
      lhs = mkExpr(EBinop(op = BAnd, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else {
      keep = false
    }
  }
  lhs
}

// parseOrExpr: handles `or` and `xor` but NOT `implies`.
// Used by quantifier `where` clauses so they don't absorb the trailing
// `implies BODY`.
pub func parseOrExpr(st: inout ParseState): Expr {
  var lhs = parseAndExpr(st)
  var keep = true
  while keep {
    if isKw(peekToken(st), KwOr) {
      val _ = advance(st)
      val rhs = parseAndExpr(st)
      lhs = mkExpr(EBinop(op = BOr, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else if isKw(peekToken(st), KwXor) {
      val _ = advance(st)
      val rhs = parseAndExpr(st)
      lhs = mkExpr(EBinop(op = BXor, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
    } else {
      keep = false
    }
  }
  lhs
}

// A braced `implies` body, `a implies { b }` or a quantifier's
// `implies { e }`, ends the expression: an operator or postfix after the
// closing brace would extend an expression the brace already closed, and
// giving the block a precedence would make `a implies { b } and c` read
// differently from `a implies b and c` (#8322).  It is one P0347 at that
// token; the continuation is parsed and dropped, so the clause reports
// nothing more.
func rejectBracedImpliesContinuation(st: inout ParseState, blockExpr: in Expr): Unit {
  if not continuesBracedImplies(st) {
    return
  }
  emitErr(
    st,
    "P0347",
    "a braced `implies` body ends its expression; parenthesise the `implies` to continue it, as in `(a implies { b }) and c`",
    peekSpan(st)
  )
  var keep = true
  while keep {
    val before = mark(st)
    if continuesAsPostfix(st) {
      val _ = parsePostfixTail(st, blockExpr)
    } else if continuesBracedImplies(st) {
      val _ = advance(st)
      val _ = skipStmtEnds(st)
      val _ = parseImpliesExpr(st)
    } else {
      keep = false
    }
    if mark(st) == before {
      keep = false
    }
  }
}

func continuesAsPostfix(st: in ParseState): Bool {
  val t = peekToken(st)
  isPunct(t, Dot) or isPunct(t, Question) or ((isPunct(t, LParen) or isPunct(t, LBracket)) and postfixOnSameLine(st))
}

// Whether the next token would continue the expression before it: a binary
// operator, a range operator, or a postfix.
func continuesBracedImplies(st: in ParseState): Bool {
  val t = peekToken(st)
  continuesAsPostfix(st) or isKw(t, KwAnd) or isKw(t, KwOr) or isKw(t, KwXor) or identStr(t) == "implies" or
    isPunct(t, EqEq) or
    isPunct(t, NotEq) or
    isPunct(t, Lt) or
    isPunct(t, LtEq) or
    isPunct(t, Gt) or
    isPunct(t, GtEq) or
    isPunct(t, QuestionQuestion) or
    isPunct(t, Plus) or
    isPunct(t, Minus) or
    isPunct(t, Star) or
    isPunct(t, Slash) or
    isPunct(t, Percent) or
    isPunct(t, DotDot) or
    isPunct(t, DotDotEq) or
    isPunct(t, DotDotLt)
}

func parseImpliesExpr(st: inout ParseState): Expr {
  val lhs = parseOrExpr(st)
  if identStr(peekToken(st)) == "implies" {
    val _ = advance(st)
    // `implies` cannot end an expression: its right operand may start on
    // the next line.
    val _ = skipStmtEnds(st)
    // `a implies { b }`: the braces hold a block, as after a quantifier's
    // `implies`, never a lambda (#8322).
    val rhs = if isPunct(peekToken(st), LBrace) {
      val blk = parseBlock(st)
      val blockExpr = mkExpr(EBlock(block = blk), blk.span)
      rejectBracedImpliesContinuation(st, blockExpr)
      blockExpr
    } else {
      parseImpliesExpr(st)
    }
    mkExpr(EBinop(op = BImplies, lhs = lhs, rhs = rhs), joinSpans(lhs.span, rhs.span))
  } else {
    lhs
  }
}

pub func parseExpr(st: inout ParseState): Expr {
  // Wrap each `parseExpr` invocation as an `SkExpr` node so the CST
  // mirrors the recursive structure of the AST.  Sub-expression
  // recursions (e.g. operands of a binary op) reach this same entry
  // point and produce nested `SkExpr` children.  The single internal
  // helper `parseImpliesExpr` is *not* wrapped — it's the precedence-
  // climbing seam, not a distinct expression node.
  cstStart(st, SkExpr)
  val e = parseImpliesExpr(st)
  cstFinish(st)
  e
}

// ─────────────────────────────────────────────────────────────────────────────
// Blocks and statements.
// ─────────────────────────────────────────────────────────────────────────────
pub func parseBlock(st: inout ParseState): Block {
  // Each `{ … }` block becomes an `SkBlock` CST node, regardless of
  // whether it's a function body, lambda body, or control-flow
  // body.  Children are the `{` token, statement nodes (each
  // `SkStatement`), `TStmtEnd` separators consumed inline, and the
  // `}` token.
  cstStart(st, SkBlock)
  val startSpan = peekSpan(st)
  val result = match tryEatPunct(st, LBrace) {
    case None -> {
      emitErr(st, "P0230", "expected '{' to start block", peekSpan(st))
      val emptyStmts: List[Statement] = newList()
      Block(statements = emptyStmts, span = startSpan)
    }
    case Some(_) -> {
      val _ = skipStmtEnds(st)
      val stmts: List[Statement] = newList()
      while not isPunct(peekToken(st), RBrace) and not isAtEnd(st) {
        val before = mark(st)
        stmts.add(parseDelimitedStmt(st))
        match peekToken(st) {
          case TStmtEnd -> {
            val _ = advance(st)
            val _ = skipStmtEnds(st)
          }
          case TPunct(p) -> {
            match p {
              case Semi -> {
                val _ = advance(st)
                val _ = skipStmtEnds(st)
              }
              case _ -> {
              }
            }
          }
          case _ -> {
          }
        }
        forceAdvanceIfStuck(st, before)
      }
      val endSpan = match tryEatPunct(st, RBrace) {
        case Some(t) -> t.span
        case None -> {
          emitErr(st, "P0231", "expected '}' to close block", peekSpan(st))
          startSpan
        }
      }
      Block(statements = stmts, span = joinSpans(startSpan, endSpan))
    }
  }
  cstFinish(st)
  result
}

pub func parseStatement(st: inout ParseState): Statement {
  // Wrap every statement as an `SkStatement` node.  Inner expression
  // / block / contract recursion produces nested CST nodes of the
  // matching kind.
  cstStart(st, SkStatement)
  val s = parseStatementInner(st)
  cstFinish(st)
  s
}

func isLoopLabelPrefix(st: in ParseState): Bool {
  if not isPunct(peekAt(st, 1).token, Colon) {
    return false
  }
  match peekAt(st, 2).token {
    case TKeyword(k) -> {
      match k {
        case KwFor -> true
        case KwWhile -> true
        case KwDo -> true
        case _ -> false
      }
    }
    case _ -> false
  }
}

func parseStatementInner(st: inout ParseState): Statement {
  val startSpan = peekSpan(st)
  match peekToken(st) {
    case TKeyword(k) -> {
      match k {
        case KwVal -> {
          val lb = parseLocalBinding(st)
          mkStmt(SLocal(binding = lb), joinSpans(startSpan, peekSpan(st)))
        }
        case KwVar -> {
          val lb = parseLocalBinding(st)
          mkStmt(SLocal(binding = lb), joinSpans(startSpan, peekSpan(st)))
        }
        case KwLet -> {
          val lb = parseLocalBinding(st)
          mkStmt(SLocal(binding = lb), joinSpans(startSpan, peekSpan(st)))
        }
        case KwReturn -> {
          val _ = advance(st)
          val value: Option[Expr] = match peekToken(st) {
            case TStmtEnd -> None
            case TPunct(p) -> {
              match p {
                case RBrace -> None
                case Semi -> None
                case _ -> Some(value = parseExpr(st))
              }
            }
            case TEof -> None
            case _ -> Some(value = parseExpr(st))
          }
          val endSpan = match value { case Some(e) -> e.span; case None -> startSpan }
          mkStmt(SReturn(value = value), joinSpans(startSpan, endSpan))
        }
        case KwThrow -> {
          val _ = advance(st)
          val e = parseExpr(st)
          mkStmt(SThrow(expr = e), joinSpans(startSpan, e.span))
        }
        case KwTry -> {
          val _ = advance(st)
          val body = parseBlock(st)
          val catches: List[CatchClause] = newList()
          var keepGoing = true
          while keepGoing {
            if identStr(peekToken(st)) == "catch" {
              catches.add(parseCatchClause(st))
            } else {
              keepGoing = false
            }
          }
          val finally_: Option[Block] = if identStr(peekToken(st)) == "finally" {
            val _ = advance(st)
            Some(parseBlock(st))
          } else {
            None
          }
          val endSpan = match finally_ {
            case Some(fb) -> fb.span
            case None -> if catches.count > 0 { catches[catches.count - 1].span } else { body.span }
          }
          mkStmt(STry(body = body, catches = catches, finally_ = finally_), joinSpans(startSpan, endSpan))
        }
        case KwDo -> {
          val _ = advance(st)
          val body = parseBlock(st)
          mkStmt(SLoop(label = None, body = body), joinSpans(startSpan, body.span))
        }
        case KwScope -> {
          val _ = advance(st)
          val body = parseBlock(st)
          mkStmt(SScope(binding = None, body = body), joinSpans(startSpan, body.span))
        }
        case KwFor -> {
          val _ = advance(st)
          val pat = parsePattern(st)
          match tryEatKw(st, KwIn) {
            case Some(_) -> {
            }
            case None -> {
              emitErr(st, "P0221", "expected 'in' in for-loop", peekSpan(st))
            }
          }
          // The iterator may be a plain collection expression (`for x in xs`)
          // or a range (`for i in lo .. hi` / `lo ..= hi` / `lo ..< hi`).
          // `parseExpr` stops at the range operator, so check for one here and
          // wrap the bounds in an `ERange` (#1478).  `..` / `..<` are half-open
          // (hi excluded); `..=` is closed.
          val iterLo = parseExpr(st)
          val iter = if isPunct(peekToken(st), DotDotEq) {
            val _ = advance(st)
            val hi = parseExpr(st)
            mkExpr(ERange(bound = RBClosed(lo = iterLo, hi = hi)), joinSpans(iterLo.span, hi.span))
          } else if isPunct(peekToken(st), DotDotLt) {
            val _ = advance(st)
            val hi = parseExpr(st)
            mkExpr(ERange(bound = RBHalfOpen(lo = iterLo, hi = hi, bareDotDot = false)), joinSpans(iterLo.span, hi.span))
          } else if isPunct(peekToken(st), DotDot) {
            val _ = advance(st)
            val hi = parseExpr(st)
            mkExpr(ERange(bound = RBHalfOpen(lo = iterLo, hi = hi, bareDotDot = true)), joinSpans(iterLo.span, hi.span))
          } else {
            iterLo
          }
          val invs = parseLoopInvariants(st)
          val rawBody = parseBlock(st)
          val body = prependLoopInvariants(invs, rawBody)
          mkStmt(SFor(label = None, pat = pat, iter = iter, body = body), joinSpans(startSpan, body.span))
        }
        case KwWhile -> {
          val _ = advance(st)
          val cond = parseExpr(st)
          val invs = parseLoopInvariants(st)
          val rawBody = parseBlock(st)
          val body = prependLoopInvariants(invs, rawBody)
          mkStmt(SWhile(label = None, cond = cond, body = body), joinSpans(startSpan, body.span))
        }
        // A brace-terminated `if`/`match` in *statement* position is a complete
        // statement: it does not become the left operand of a trailing binary
        // operator (the "expr-with-block" rule, mirroring Rust).  Inside a block
        // the lexer emits no STMT_END separators (it relies on the block parser),
        // so without this an idiomatic
        //     if cond { return x }
        //     -1
        // would mis-parse as `(if cond { return x }) - 1` — a single `EBinop`
        // that silently miscompiles the fall-through value (#1943).  Value
        // position is unaffected: `val x = if c { a } else { b } - 1` still goes
        // through the `KwVal` path's `parseExpr`, where the `if` is an ordinary
        // operand.
        case KwIf -> {
          val e = parseIfExpr(st)
          mkStmt(SExpr(expr = e), joinSpans(startSpan, e.span))
        }
        case KwMatch -> {
          val e = parseMatchExpr(st)
          mkStmt(SExpr(expr = e), joinSpans(startSpan, e.span))
        }
        case _ -> {
          parseExprStatement(st, startSpan)
        }
      }
    }
    case TIdent(name) -> {
      if isLoopLabelPrefix(st) {
        // `label: for|while|do { ... }` (grammar ForStmt/WhileStmt/LoopStmt).
        // Only an identifier immediately followed by `:` and a loop keyword is
        // a label, so no expression statement is reinterpreted (#7349).
        val _ = advance(st)
        val _ = advance(st)
        val loop = parseStatementInner(st)
        val labelled = match loop.kind {
          case SFor(_, pat, iter, body) -> SFor(label = Some(name), pat = pat, iter = iter, body = body)
          case SWhile(_, cond, body) -> SWhile(label = Some(name), cond = cond, body = body)
          case SLoop(_, body) -> SLoop(label = Some(name), body = body)
          case other -> other
        }
        mkStmt(labelled, joinSpans(startSpan, loop.span))
      } else if name == "break" {
        val _ = advance(st)
        val label: Option[String] = match tryEatIdent(st) { case Some(ns) -> Some(value = ns.name); case None -> None }
        mkStmt(SBreak(label = label), joinSpans(startSpan, peekSpan(st)))
      } else if name == "continue" {
        val _ = advance(st)
        val label: Option[String] = match tryEatIdent(st) { case Some(ns) -> Some(value = ns.name); case None -> None }
        mkStmt(SContinue(label = label), joinSpans(startSpan, peekSpan(st)))
      } else if name == "defer" {
        val _ = advance(st)
        val body = parseBlock(st)
        mkStmt(SDefer(body = body), joinSpans(startSpan, body.span))
      } else {
        parseExprStatement(st, startSpan)
      }
    }
    case _ -> parseExprStatement(st, startSpan)
  }
}

// parseStatementLeadExpr: parse an expression statement's leading
// expression, correctly distinguishing a bare `(x) -> rhs` `SRule` (a
// "stub-builder rule" — see weaver.l/wire_expand.l/alias_rewriter.l, which
// synthesize and re-parse this shape internally) from the bare-
// parenthesised-lambda-literal reinterpretation (#4748/#5646/#5667).
//
// Unlike a match-arm guard (which always has a `->` immediately after it —
// see `parseArrowSensitiveExpr`), a plain statement usually has NO trailing
// `->` at all, so "retry when the arrow is missing" is the wrong signal
// here: it would misfire on every ordinary statement and, worse, retrying
// with suppression held for the whole expression would break a legitimate
// nested lambda call argument elsewhere in that statement (e.g.
// `list.forEach((x) -> print(x))`, which has no trailing arrow either).
//
// Instead: parse normally first. Retry (reset + suppressed re-parse) only
// if the result is itself a bare top-level `ELambda` — a plain statement
// naturally never produces one intentionally (a discarded closure that's
// immediately thrown away does nothing), so this can only mean the
// bare-paren reinterpretation just consumed what should have been an
// `SRule`'s `(pattern) ->`. A genuinely-intended discarded `{ x -> ... }`
// block-form lambda statement round-trips through the retry unaffected,
// since `suppressArrowLambda` only affects the `LParen` case, not
// `parseLambdaExpr`'s `{ }` form.
//
// #5672: this condition already can't misfire on a nested lambda call
// argument (`list.forEach((x) -> print(x))` parses to a top-level `ECall`,
// not `ELambda`, so no retry triggers), but the retry itself still used a
// single process-wide `suppressArrowLambda` flag — see `parseDelimitedExpr`
// and the matching note on `parseArrowSensitiveExpr` for why that flag is
// now scoped to genuine tail position rather than the whole retry parse.
func parseStatementLeadExpr(st: inout ParseState): Expr {
  val savedPos = mark(st)
  val savedDiagsCount = st.diags.count
  val savedCstEventsCount = st.cstEvents.count
  val e = parseExpr(st)
  match e.kind {
    case ELambda(_, _) -> {
      reset(st, savedPos)
      while st.diags.count > savedDiagsCount {
        st.diags.removeAt(st.diags.count - 1)
      }
      // See the matching comment in `parseArrowSensitiveExpr`: truncate the
      // abandoned attempt's cstEvents too, not just diags.
      while st.cstEvents.count > savedCstEventsCount {
        st.cstEvents.removeAt(st.cstEvents.count - 1)
      }
      val savedSuppress = st.suppressArrowLambda
      st.suppressArrowLambda = true
      val e2 = parseExpr(st)
      st.suppressArrowLambda = savedSuppress
      e2
    }
    case _ -> e
  }
}

func parseExprStatement(st: inout ParseState, startSpan: in Span): Statement {
  val e = parseStatementLeadExpr(st)
  finishExprStatement(st, e, startSpan)
}

func isAssignPunct(tok: Token): Bool {
  isPunct(tok, Eq) or isPunct(tok, PlusEq) or isPunct(tok, MinusEq) or isPunct(tok, StarEq) or isPunct(tok, SlashEq) or
    isPunct(tok, PercentEq)
}

func finishExprStatement(st: inout ParseState, e: Expr, startSpan: in Span): Statement {
  // Distinguish: assignment, stub-builder rule (`->`), or plain expression.
  if isPunct(peekToken(st), Eq) or isPunct(peekToken(st), PlusEq) or isPunct(peekToken(st), MinusEq) or isPunct(peekToken(st), StarEq) or isPunct(peekToken(st), SlashEq) or isPunct(peekToken(st), PercentEq) {
    var assignOp = AssEq
    match peekToken(st) {
      case TPunct(p) -> {
        match p {
          case Eq -> {
            assignOp = AssEq
          }
          case PlusEq -> {
            assignOp = AssPlus
          }
          case MinusEq -> {
            assignOp = AssMinus
          }
          case StarEq -> {
            assignOp = AssStar
          }
          case SlashEq -> {
            assignOp = AssSlash
          }
          case PercentEq -> {
            assignOp = AssPercent
          }
          case _ -> {
          }
        }
      }
      case _ -> {
      }
    }
    val _ = advance(st)
    val value = parseExpr(st)
    mkStmt(SAssign(target = e, op = assignOp, value = value), joinSpans(startSpan, value.span))
  } else if isPunct(peekToken(st), Arrow) {
    val _ = advance(st)
    val rhs = parseExpr(st)
    mkStmt(SRule(lhs = e, rhs = rhs), joinSpans(startSpan, rhs.span))
  } else {
    mkStmt(SExpr(expr = e), joinSpans(startSpan, e.span))
  }
}

pub func parseLocalBinding(st: inout ParseState): LocalBinding {
  match peekToken(st) {
    case TKeyword(k) -> {
      match k {
        case KwVal -> {
          val _ = advance(st)
          val pat = parsePattern(st)
          val ty: Option[TypeExpr] = if isPunct(peekToken(st), Colon) {
            val _ = advance(st)
            Some(value = parseTypeExpr(st))
          } else {
            None
          }
          match tryEatPunct(st, Eq) {
            case Some(_) -> {
            }
            case None -> {
              emitErr(st, "P0210", "expected '=' in 'val' binding", peekSpan(st))
            }
          }
          val init = parseExpr(st)
          LBVal(pat = pat, ty = ty, init = init)
        }
        case KwVar -> {
          val _ = advance(st)
          val ns = readIdent(st, "var binding")
          val ty: Option[TypeExpr] = if isPunct(peekToken(st), Colon) {
            val _ = advance(st)
            Some(value = parseTypeExpr(st))
          } else {
            None
          }
          val init: Option[Expr] = if isPunct(peekToken(st), Eq) {
            val _ = advance(st)
            Some(value = parseExpr(st))
          } else {
            None
          }
          LBVar(name = ns.name, ty = ty, init = init)
        }
        case KwLet -> {
          val _ = advance(st)
          val ns = readIdent(st, "let binding")
          val ty: Option[TypeExpr] = if isPunct(peekToken(st), Colon) {
            val _ = advance(st)
            Some(value = parseTypeExpr(st))
          } else {
            None
          }
          match tryEatPunct(st, Eq) {
            case Some(_) -> {
            }
            case None -> {
              emitErr(st, "P0211", "expected '=' in 'let' binding", peekSpan(st))
            }
          }
          val init = parseExpr(st)
          LBLet(name = ns.name, ty = ty, init = init)
        }
        case _ -> {
          emitErr(st, "P0212", "expected 'val', 'var', or 'let'", peekSpan(st))
          val sp = peekSpan(st)
          val errPat = mkPat(PError, sp)
          val errExpr = mkExpr(EError, sp)
          LBVal(pat = errPat, ty = None, init = errExpr)
        }
      }
    }
    case _ -> {
      emitErr(st, "P0212", "expected 'val', 'var', or 'let'", peekSpan(st))
      val sp = peekSpan(st)
      val errPat = mkPat(PError, sp)
      val errExpr = mkExpr(EError, sp)
      LBVal(pat = errPat, ty = None, init = errExpr)
    }
  }
}

func parseCatchClause(st: inout ParseState): CatchClause {
  val startTok = advance(st)  // 'catch'
  val ns = readIdent(st, "catch type")
  val bindName: Option[String] = if isKw(peekToken(st), KwAs) {
    val _ = advance(st)
    match tryEatIdent(st) {
      case Some(n) -> Some(value = n.name)
      case None -> {
        emitErr(st, "P0220", "expected identifier after 'as' in catch", peekSpan(st))
        None
      }
    }
  } else {
    None
  }
  val body = parseBlock(st)
  CatchClause(typeName = ns.name, bindName = bindName, body = body, span = joinSpans(startTok.span, body.span))
}

// isPunct for TStmtEnd — small helper used in parseMatchExpr above.
func isPunctOrStmtEnd(tok: in Token, p: in Punct): Bool {
  match tok {
    case TStmtEnd -> false
    case TPunct(q) -> q == p
    case _ -> false
  }
}
