//! fmt/fmt_items.l — item printers for the self-hosted Lyric formatter.
//! Mirrors the `itemDoc`, `funcDoc`, `recordDoc`, `unionDoc`, `enumDoc`,
//! and `protectedMemberDoc` rec-group helpers from Fmt.fs.
package Lyric.Fmt

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser

// ─────────────────────────────────────────────────────────────────────────────
// Field decl (used by record / opaque / extern / protected immutable).
// ─────────────────────────────────────────────────────────────────────────────
/// Build a function-signature `Doc` from a `prefix` (e.g.
/// `"pub func foo("`), a `suffix` (e.g. `"): Int"`), the column where
/// the first param starts (`paramsCol`, = `prefix.length` at item-
/// indent 0), and the parameter list.  Inline if the inline rendering
/// fits the 120-char budget given `suffix.length`; otherwise multi-
/// line with one param per line and the closing paren + suffix on
/// its own line.
pub func funcSigDocFromParts(
  prefix: in String,
  suffix: in String,
  paramsCol: in Int,
  ctx: inout FmtCtx,
  params: in List[Param],
): List[String] {
  if paramsFitInline(paramsCol, params, suffix.length) and not hasTriviaBetweenParams(ctx, params) {
    val inline = paramsStr(params)
    return singleLineDoc(prefix + inline + suffix)
  }
  val pd = paramsAtCol(paramsCol, ctx, params)
  // Multi-line: prefix on first line, params indented by 2, suffix
  // on its own line at the prefix's indent (== col 0 of the sigDoc).
  val acc: List[String] = newList()
  acc.add(prefix)
  var i = 0
  while i < pd.count {
    val line = pd[i]
    if line == "" {
      acc.add("")
    } else {
      acc.add("  " + line)
    }
    i = i + 1
  }
  acc.add(suffix)
  acc
}

@pure
func hasTriviaBetweenParams(ctx: in FmtCtx, ps: in List[Param]): Bool {
  if ps.count == 0 {
    return false
  }
  // Use the cursor's current position as the lower bound rather than
  // `ps[0].span.startPos.offset`: a parameter's `span` starts at the
  // parameter's first token (the name), so comments living BEFORE the
  // first param (e.g. between `(` and `// x is the input`) are not
  // covered by `[firstStart, lastEnd)`.  If any unpopped trivia falls
  // before the last param's end, force multi-line.
  val last = ps[ps.count - 1].span.endPos.offset
  if ctx.cursor >= ctx.items.count {
    return false
  }
  // Compare against `harvestedItemOffset` of the next unpopped item.
  // `hasTriviaInRange(ctx, lo, hi)` does the right thing when `lo` is
  // already at-or-below the cursor's first item — since the function
  // walks the cursor forward and stops at `hi`.  Pass `lo = 0`: any
  // unpopped item with offset `< last` triggers multi-line.
  hasTriviaInRange(ctx, 0, last)
}

/// Append `suffix` to the last line of `doc`.  Used to attach
/// `" = expr"` / `" {"` / etc. to a multi-line signature whose last
/// line is the closing paren + return-type segment.
@pure
pub func appendToLastLine(doc: in List[String], suffix: in String): List[String] {
  if doc.count == 0 {
    return singleLineDoc(suffix)
  }
  val acc: List[String] = newList()
  var i = 0
  while i < doc.count - 1 {
    acc.add(doc[i])
    i = i + 1
  }
  acc.add(doc[doc.count - 1] + suffix)
  acc
}

@pure
func contractClauseStartOffset(cc: in ContractClause): Int {
  match cc {
    case CCRequires(_, sp) -> sp.startPos.offset
    case CCEnsures(_, sp) -> sp.startPos.offset
    case CCWhen(_, sp) -> sp.startPos.offset
    case CCDecreases(_, sp) -> sp.startPos.offset
    case CCRaises(_, sp) -> sp.startPos.offset
  }
}

/// Append `popTriviaBefore` output to `acc`, prefixing each non-blank
/// line with the contract-clause indent (`  `).  Blank-line markers
/// stay literally `""` so `joinLines`' `trimEnd` doesn't try to
/// strip indented whitespace.
func appendIndentedTrivia(acc: in List[String], items: in List[String]): Unit {
  var k = 0
  while k < items.count {
    val line = items[k]
    if line == "" {
      acc.add("")
    } else {
      acc.add("  " + line)
    }
    k = k + 1
  }
}

/// Append every line of `items` to `acc` in order, verbatim.
func appendDoc(acc: in List[String], items: in List[String]): Unit {
  var k = 0
  while k < items.count {
    acc.add(items[k])
    k = k + 1
  }
}

/// Visibility prefix (`pub ` / `internal ` / none) shared by every
/// vis-bearing declaration form (#6039: the collapsing two-way match
/// `Some(_) -> "pub "` used across this file silently rewrote every
/// `internal` declaration to `pub`, tripping the formatter's own
/// loss-check).
@pure
pub func visibilityPrefixStr(vis: in Option[Visibility]): String {
  match vis {
    case Some(VisPub(_)) -> "pub "
    case Some(VisInternal(_)) -> "internal "
    case None -> ""
  }
}

pub func fieldDeclStr(fd: in FieldDecl): String {
  val vis = visibilityPrefixStr(fd.visibility)
  val defStr = match fd.dflt { case Some(e) -> " = " + exprInline(0, e); case None -> "" }
  val mutStr = if fd.isMutable { "var " } else { "" }
  vis + mutStr + fd.name + ": " + typeStr(fd.ty) + defStr
}

// ─────────────────────────────────────────────────────────────────────────────
// Function signature (sig-only form, no body).
// ─────────────────────────────────────────────────────────────────────────────
pub func funcSigStr(sg: in FunctionSig): String {
  val asyncStr = if sg.isAsync { "async " } else { "" }
  val legacyGens = genLegacyPrefixStr(sg.generics)
  val gens = genParamsStr(sg.generics)
  val params = paramsStr(sg.params)
  val retStr = match sg.ret { case Some(t) -> ": " + typeStr(t); case None -> "" }
  legacyGens + asyncStr + "func " + sg.name + gens + "(" + params + ")" + retStr
}

// A body-less signature's `where` clause goes on the line after it, before its contract clauses, as in `funcDoc`.
func appendSigWhereClause(acc: in List[String], ctx: inout FmtCtx, sg: in FunctionSig): Unit {
  match sg.whereClause {
    case Some(wc) -> {
      appendIndentedTrivia(acc, popTriviaBefore(ctx, wc.span.startPos.offset))
      acc.add("  " + whereClauseStr(Some(value = wc)))
    }
    case None -> ()
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Function decl.  Mirrors `funcDoc`.
// ─────────────────────────────────────────────────────────────────────────────
pub func funcDoc(visStr: in String, fn: in FunctionDecl, ctx: inout FmtCtx): List[String] {
  val annoLines = annotationLines(fn.annotations)
  val fnDocLs = docLines(fn.docComments)
  val asyncStr = if fn.isAsync { "async " } else { "" }
  val visLegacyGens = visAndLegacyPrefixStr(visStr, fn.generics)
  val gens = genParamsStr(fn.generics)
  val retStr = match fn.ret { case Some(t) -> ": " + typeStr(t); case None -> "" }
  // Width-driven multi-line signature: keep inline when budget +
  // trivia-peek allow, otherwise break on the parameter list with
  // Black-style "magic trailing comma".  Item col is 0 (top-level)
  // or 2 (member of a record/protected type body); we use 0 here as
  // the conservative default — funcs nested 1 level deep run a few
  // chars under budget rather than over.
  val sigPrefix = visLegacyGens + asyncStr + "func " + fn.name + gens + "("
  val sigSuffix = ")" + retStr
  val paramsCol = sigPrefix.length
  val paramsFiltered: List[Param] = newList()
  var pIdx = 0
  while pIdx < fn.params.count {
    val p = fn.params[pIdx]
    // `offset == 0` is reliable here because `injectSelfIfNeeded`
    // (parser_items.l) is the only producer of a `self` param without
    // a real source location, and it always builds that param's span via
    // `syntheticSpan()`, which is hardcoded to offset 0 — no real source
    // token can start at byte offset 0 of a file (the file starts with
    // `package ...`, itself preceded by any leading trivia the lexer
    // attaches to the first real token). This couples the formatter to
    // that invariant (#3890); if `syntheticSpan()` ever stops using
    // offset 0, or a second synthetic-param producer appears, this check
    // must move to an explicit `isSynthetic`-style marker instead.
    val isInjectedSelf = p.name == "self" and p.span.startPos.offset == 0
    if not isInjectedSelf {
      paramsFiltered.add(p)
    }
    pIdx = pIdx + 1
  }
  // A plain `//` comment between the docs / annotations and `func` stays
  // above the signature instead of drifting into the parameter list (#7903).
  val leadComments = popCommentsBefore(ctx, fn.span.startPos.offset)
  val sig = funcSigDocFromParts(sigPrefix, sigSuffix, paramsCol, ctx, paramsFiltered)

  // Order on the wire: signature → where? → contracts → body.
  // The self-hosted parser accepts `where` only BEFORE the contract
  // clauses (see `parseFunctionDeclBody`), so emitting them in the
  // reverse order would round-trip the formatter's own output into a
  // P0040 parse error.  Pop trivia and emit lines in source order so
  // the `FmtCtx` cursor advances monotonically too.
  val whereLines: List[String] = newList()
  match fn.whereClause {
    case Some(wc) -> {
      val pre = popTriviaBefore(ctx, wc.span.startPos.offset)
      appendIndentedTrivia(whereLines, pre)
      whereLines.add("  " + whereClauseStr(Some(value = wc)))
    }
    case None -> {
    }
  }
  val contractLines: List[String] = newList()
  var i = 0
  while i < fn.contracts.count {
    val c = fn.contracts[i]
    val pre = popTriviaBefore(ctx, contractClauseStartOffset(c))
    appendIndentedTrivia(contractLines, pre)
    val cd = indentDoc(2, contractDoc(2, ctx, c))
    var k = 0
    while k < cd.count {
      contractLines.add(cd[k])
      k = k + 1
    }
    i = i + 1
  }
  val extras = concatDoc(whereLines, contractLines)
  val body: List[String] = match fn.body {
    case None -> {
      val acc: List[String] = newList()
      var j = 0
      while j < sig.count {
        acc.add(sig[j])
        j = j + 1
      }
      j = 0
      while j < extras.count {
        acc.add(extras[j])
        j = j + 1
      }
      acc
    }
    case Some(FBExpr(e)) -> {
      if extras.count == 0 {
        appendToLastLine(sig, " = " + exprInline(0, e))
      } else {
        val acc: List[String] = newList()
        var j = 0
        while j < sig.count {
          acc.add(sig[j])
          j = j + 1
        }
        j = 0
        while j < extras.count {
          acc.add(extras[j])
          j = j + 1
        }
        acc.add("  = " + exprInline(0, e))
        acc
      }
    }
    case Some(FBBlock(b)) -> {
      if extras.count == 0 {
        val head = appendToLastLine(sig, " {")
        concatDoc3(head, indentDoc(2, blockLines(b, ctx)), singleLineDoc("}"))
      } else {
        val acc: List[String] = newList()
        var j = 0
        while j < sig.count {
          acc.add(sig[j])
          j = j + 1
        }
        j = 0
        while j < extras.count {
          acc.add(extras[j])
          j = j + 1
        }
        acc.add("{")
        val bd = indentDoc(2, blockLines(b, ctx))
        j = 0
        while j < bd.count {
          acc.add(bd[j])
          j = j + 1
        }
        acc.add("}")
        acc
      }
    }
  }
  concatDoc3(fnDocLs, annoLines, concatDoc(leadComments, body))
}

// ─────────────────────────────────────────────────────────────────────────────
// Record-shaped declarations (record / exposed record).
// ─────────────────────────────────────────────────────────────────────────────
// The line that opens a declaration's body: a `where` clause sits between the header and the `{`.
func addOpening(acc: in List[String], header: in String, whereL: in List[String]): Unit {
  if whereL.count == 0 {
    acc.add(header + " {")
    return
  }
  acc.add(header)
  for line in whereL {
    acc.add(line)
  }
  acc.add("{")
}

func whereClauseLines(wc: in Option[WhereClause]): List[String] {
  val s = whereClauseStr(wc)
  if s == "" {
    emptyDoc()
  } else {
    singleLineDoc("  " + s)
  }
}

pub func recordMemberLines(m: in RecordMember, ctx: inout FmtCtx): List[String] {
  match m {
    case RMField(field) -> fieldMemberLines(field)
    case RMInvariant(inv) -> singleLineDoc("invariant: " + exprInline(0, inv.expr) + invariantMessageSuffix(inv))
    case RMFunc(fn) -> funcDoc(visibilityPrefixStr(fn.visibility), fn, ctx)
  }
}

/// Render a record/opaque field with its leading `///` doc comments and
/// `@annotation` lines.  The parser binds these into `FieldDecl`
/// (`docComments` / `annotations`); unlike union and enum cases — whose
/// `unionDoc` / `enumDoc` printers already emit them — the field printer
/// historically dropped them, silently losing per-field documentation
/// on every `lyric fmt` pass.
func fieldMemberLines(field: in FieldDecl): List[String] {
  val acc: List[String] = newList()
  val docs = docLines(field.docComments)
  var i = 0
  while i < docs.count {
    acc.add(docs[i])
    i = i + 1
  }
  // `field.annotations` is leading annotations followed by TRAILING ones
  // (grammar's `FieldDecl`-final `[Annotation]`, e.g. `x: Int @hidden`) —
  // `trailingAnnotationCount` marks the split. Leading render as their
  // own lines above the field, same as before; trailing render inline
  // after the field itself, or they'd be silently hoisted to a leading
  // position on reformat (#2280).
  val leadCount = field.annotations.count - field.trailingAnnotationCount
  val leadAnnos: List[Annotation] = newList()
  i = 0
  while i < leadCount {
    leadAnnos.add(field.annotations[i])
    i = i + 1
  }
  val trailAnnos: List[Annotation] = newList()
  i = leadCount
  while i < field.annotations.count {
    trailAnnos.add(field.annotations[i])
    i = i + 1
  }
  val annos = annotationLines(leadAnnos)
  i = 0
  while i < annos.count {
    acc.add(annos[i])
    i = i + 1
  }
  acc.add(fieldDeclStr(field) + annotationsInlineSuffix(trailAnnos))
  acc
}

@pure
func recordMemberStartOffset(m: in RecordMember): Int {
  match m {
    case RMField(field) -> field.span.startPos.offset
    case RMInvariant(inv) -> inv.span.startPos.offset
    case RMFunc(fn) -> fn.span.startPos.offset
  }
}

pub func recordDoc(
  visStr: in String,
  kw: in String,
  name: in String,
  gens: in Option[GenericParams],
  wc: in Option[WhereClause],
  members: in List[RecordMember],
  bodyEnd: in Int,
  ctx: inout FmtCtx,
): List[String] {
  val genStr = genParamsStr(gens)
  val whereL = whereClauseLines(wc)
  val mLines: List[String] = newList()
  var i = 0
  while i < members.count {
    val m = members[i]
    appendTriviaInto(mLines, ctx, recordMemberStartOffset(m), false)
    val ml = recordMemberLines(m, ctx)
    var j = 0
    while j < ml.count {
      mLines.add(ml[j])
      j = j + 1
    }
    i = i + 1
  }
  // Trailing comments before the closing brace; a trailing comment on the
  // last member is re-attached to its line rather than split onto its own.
  appendTriviaInto(mLines, ctx, bodyEnd, true)

  val acc: List[String] = newList()
  addOpening(acc, visStr + kw + " " + name + genStr, whereL)
  val ind = indentDoc(2, mLines)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// Union decl.
// ─────────────────────────────────────────────────────────────────────────────
@pure
func unionFieldStr(f: in UnionField): String {
  match f {
    case UFNamed(n, ty, _) -> n + ": " + typeStr(ty)
    case UFPos(ty, _) -> typeStr(ty)
  }
}

@pure
func unionFieldStart(f: in UnionField): Int {
  match f {
    case UFNamed(_, _, sp) -> sp.startPos.offset
    case UFPos(_, sp) -> sp.startPos.offset
  }
}

/// Multi-line rendering of a union case's field list, used when the field
/// region carries interior trivia (trailing `// note` comments on individual
/// named fields).  Mirrors the magic-trailing-comma layout used for params /
/// call args: opener on the `case` line, one field per line indented by 2
/// with a trailing comma, closer on its own line.  A trailing comment after
/// the `(` re-attaches to the opener line; a trailing comment on a field
/// re-attaches to that field's line; a trailing comment after the closing
/// `)` (which sits after the case's own span) is left for the enclosing
/// `unionDoc` case / closing-brace boundary to re-attach.
func unionCaseMultiLines(c: in UnionCase, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  acc.add("case " + c.name + "(")
  var fi = 0
  while fi < c.fields.count {
    // Trivia before this field: the opener-line trailing comment (first
    // field) or the previous field's trailing comment.
    appendTriviaInto(acc, ctx, unionFieldStart(c.fields[fi]), false)
    acc.add("  " + unionFieldStr(c.fields[fi]) + ",")
    fi = fi + 1
  }
  // Any comment between the last field and the case's own `)` (rare; the
  // usual trailing comment sits after `)` and is popped by the caller).
  appendTriviaInto(acc, ctx, c.span.endPos.offset, false)
  acc.add(")")
  acc
}

pub func unionDoc(visStr: in String, ud: in UnionDecl, ctx: inout FmtCtx): List[String] {
  val gens = genParamsStr(ud.generics)
  val whereL = whereClauseLines(ud.whereClause)
  val cases: List[String] = newList()
  var i = 0
  while i < ud.cases.count {
    val c = ud.cases[i]
    appendTriviaInto(cases, ctx, c.span.startPos.offset, false)
    val cd = docLines(c.docComments)
    val ca = annotationLines(c.annotations)
    var j = 0
    while j < cd.count {
      cases.add(cd[j])
      j = j + 1
    }
    j = 0
    while j < ca.count {
      cases.add(ca[j])
      j = j + 1
    }
    if c.fields.count == 0 {
      cases.add("case " + c.name)
    } else if hasTriviaInRange(ctx, c.span.startPos.offset, c.span.endPos.offset) {
      // The field list carries interior comments / blank lines (e.g. a
      // trailing `// note` per named field).  Render multi-line so each
      // comment survives on its own field's line rather than being merged
      // or dropped by the flat single-line form.
      val ml = unionCaseMultiLines(c, ctx)
      var ki = 0
      while ki < ml.count {
        cases.add(ml[ki])
        ki = ki + 1
      }
    } else {
      val fields: List[String] = newList()
      var ki = 0
      while ki < c.fields.count {
        fields.add(unionFieldStr(c.fields[ki]))
        ki = ki + 1
      }
      cases.add("case " + c.name + "(" + joinStrings(fields, ", ") + ")")
    }
    i = i + 1
  }
  // Trailing comments before the closing brace; a trailing comment on the
  // last case is re-attached to its line rather than split onto its own.
  appendTriviaInto(cases, ctx, ud.span.endPos.offset, true)

  val acc: List[String] = newList()
  addOpening(acc, visStr + "union " + ud.name + gens, whereL)
  val ind = indentDoc(2, cases)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// Enum decl.
// ─────────────────────────────────────────────────────────────────────────────
pub func enumDoc(visStr: in String, ed: in EnumDecl, ctx: inout FmtCtx): List[String] {
  val cases: List[String] = newList()
  var i = 0
  while i < ed.cases.count {
    val c = ed.cases[i]
    appendTriviaInto(cases, ctx, c.span.startPos.offset, false)
    val cd = docLines(c.docComments)
    val ca = annotationLines(c.annotations)
    var j = 0
    while j < cd.count {
      cases.add(cd[j])
      j = j + 1
    }
    j = 0
    while j < ca.count {
      cases.add(ca[j])
      j = j + 1
    }
    cases.add("case " + c.name)
    i = i + 1
  }
  // Trailing comments before the closing brace; a trailing comment on the
  // last case is re-attached to its line rather than split onto its own.
  appendTriviaInto(cases, ctx, ed.span.endPos.offset, true)

  val acc: List[String] = newList()
  acc.add(visStr + "enum " + ed.name + " {")
  val ind = indentDoc(2, cases)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// Protected member.
// ─────────────────────────────────────────────────────────────────────────────
func protectedFieldStr(pf: in ProtectedField): List[String] {
  match pf {
    case PFVar(n, ty, init, docs, anns, _) -> {
      val initStr = match init { case Some(e) -> " = " + exprInline(0, e); case None -> "" }
      val acc = docLines(docs)
      val annLines = annotationLines(anns)
      var i = 0
      while i < annLines.count {
        acc.add(annLines[i])
        i = i + 1
      }
      acc.add("var " + n + ": " + typeStr(ty) + initStr)
      acc
    }
    case PFLet(n, ty, init, docs, anns, _) -> {
      val initStr = match init { case Some(e) -> " = " + exprInline(0, e); case None -> "" }
      val acc = docLines(docs)
      val annLines = annotationLines(anns)
      var i = 0
      while i < annLines.count {
        acc.add(annLines[i])
        i = i + 1
      }
      acc.add("let " + n + ": " + typeStr(ty) + initStr)
      acc
    }
    case PFImmutable(field) -> fieldMemberLines(field)
  }
}

// Render an entry with its leading `///` doc comments and `@annotation`s
// (`entryDoc` used to drop `ed.docComments` entirely — the parser attaches
// them fine, but nothing here ever printed them back out, so `lyric fmt`
// silently lost per-entry documentation on every pass; #5574's fmt
// round-trip test caught this once doc-before-non-first-entry could parse
// at all. `ed.annotations` had the identical gap — #5815's fmt round-trip
// test covers it — even though `parseEntryDecl` always harvested them
// correctly; mirrors `funcDoc`'s docs-then-annotations ordering).
func entryDoc(ed: in EntryDecl, ctx: inout FmtCtx): List[String] {
  val docLs = docLines(ed.docComments)
  val annoLines = annotationLines(ed.annotations)
  val vStr = visibilityPrefixStr(ed.visibility)
  val params = paramsStr(ed.params)
  val retStr = match ed.ret { case Some(t) -> ": " + typeStr(t); case None -> "" }
  val sig = vStr + "entry " + ed.name + "(" + params + ")" + retStr
  val conLines: List[String] = newList()
  var i = 0
  while i < ed.contracts.count {
    val c = ed.contracts[i]
    val pre = popTriviaBefore(ctx, contractClauseStartOffset(c))
    appendIndentedTrivia(conLines, pre)
    val cd = indentDoc(2, contractDoc(2, ctx, c))
    var k = 0
    while k < cd.count {
      conLines.add(cd[k])
      k = k + 1
    }
    i = i + 1
  }
  // An expression body keeps its `= expr` form, as `funcDoc` does; wrapping
  // it in braces changed the token sequence and the loss check refused it.
  match ed.body {
    case FBExpr(e) -> {
      val acc: List[String] = newList()
      var j = 0
      while j < docLs.count {
        acc.add(docLs[j])
        j = j + 1
      }
      j = 0
      while j < annoLines.count {
        acc.add(annoLines[j])
        j = j + 1
      }
      if conLines.count == 0 {
        acc.add(sig + " = " + exprInline(0, e))
      } else {
        acc.add(sig)
        j = 0
        while j < conLines.count {
          acc.add(conLines[j])
          j = j + 1
        }
        acc.add("  = " + exprInline(0, e))
      }
      return acc
    }
    case FBBlock(_) -> ()
  }
  val bodyLines: List[String] = match ed.body {
    case FBBlock(b) -> blockLines(b, ctx)
    case FBExpr(e) -> singleLineDoc(exprInline(0, e))
  }
  if conLines.count == 0 {
    val head = singleLineDoc(sig + " {")
    concatDoc3(docLs, annoLines, concatDoc3(head, indentDoc(2, bodyLines), singleLineDoc("}")))
  } else {
    val acc: List[String] = newList()
    i = 0
    while i < docLs.count {
      acc.add(docLs[i])
      i = i + 1
    }
    i = 0
    while i < annoLines.count {
      acc.add(annoLines[i])
      i = i + 1
    }
    acc.add(sig)
    i = 0
    while i < conLines.count {
      acc.add(conLines[i])
      i = i + 1
    }
    acc.add("{")
    val bd = indentDoc(2, bodyLines)
    i = 0
    while i < bd.count {
      acc.add(bd[i])
      i = i + 1
    }
    acc.add("}")
    acc
  }
}

pub func protectedMemberDoc(pm: in ProtectedMember, ctx: inout FmtCtx): List[String] {
  match pm {
    case PMField(pf) -> protectedFieldStr(pf)
    case PMInvariant(ic) -> singleLineDoc("invariant: " + exprInline(0, ic.expr) + invariantMessageSuffix(ic))
    case PMEntry(ed) -> entryDoc(ed, ctx)
    case PMFunc(fn) -> funcDoc(visibilityPrefixStr(fn.visibility), fn, ctx)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Top-level item dispatch.  Mirrors `itemDoc` in Fmt.fs.
// ─────────────────────────────────────────────────────────────────────────────
/// Source offset of the declaration proper (its `pub`/keyword, after any
/// docs and annotations), or -1 for kinds whose span is not known to start
/// there.  `Item.span` starts at the doc comments, so it cannot serve.
func declStartOffset(item: in Item): Int {
  match item.kind {
    case IRecord(rd) -> rd.span.startPos.offset
    case IExposedRec(rd) -> rd.span.startPos.offset
    case IUnion(ud) -> ud.span.startPos.offset
    case IEnum(ed) -> ed.span.startPos.offset
    case IDistinctType(dt) -> dt.span.startPos.offset
    case ITypeAlias(ta) -> ta.span.startPos.offset
    case IProtected(pd) -> pd.span.startPos.offset
    case IInterface(id) -> id.span.startPos.offset
    case IConst(cd) -> cd.span.startPos.offset
    case IVal(vd) -> vd.span.startPos.offset
    case _ -> -1
  }
}

pub func itemDoc(item: in Item, ctx: inout FmtCtx): List[String] {
  val visStr = visibilityPrefixStr(item.visibility)
  val annoLines = annotationLines(item.annotations)
  // A plain `//` comment written between the `///` docs / annotations and
  // the declaration keyword belongs to the declaration, not to whatever
  // sits first inside its body or parameter list (#7903).
  val lead = popCommentsBefore(ctx, declStartOffset(item))
  val header = concatDoc3(docLines(item.docComments), annoLines, lead)
  match item.kind {
    case IFunc(fn) -> itemFunc(visStr, fn, ctx)
    case IRecord(rd) -> concatDoc(
      header,
      recordDoc(
        visAndLegacyPrefixStr(visStr, rd.generics),
        if rd.isForeign { "foreign record" } else if rd.isRef { "ref record" } else { "record" },
        rd.name,
        rd.generics,
        rd.whereClause,
        rd.members,
        rd.span.endPos.offset,
        ctx
      )
    )
    case IExposedRec(rd) -> concatDoc(
      header,
      recordDoc(
        visAndLegacyPrefixStr(visStr, rd.generics),
        "exposed record",
        rd.name,
        rd.generics,
        rd.whereClause,
        rd.members,
        rd.span.endPos.offset,
        ctx
      )
    )
    case IUnion(ud) -> concatDoc(header, unionDoc(visAndLegacyPrefixStr(visStr, ud.generics), ud, ctx))
    case IEnum(ed) -> concatDoc(header, enumDoc(visStr, ed, ctx))
    case IOpaque(od) -> opaqueDoc(visAndLegacyPrefixStr(visStr, od.generics), item, od, ctx)
    case IDistinctType(dt) -> concatDoc(header, distinctDoc(visAndLegacyPrefixStr(visStr, dt.generics), dt))
    case ITypeAlias(ta) -> concatDoc(header, typeAliasDoc(visAndLegacyPrefixStr(visStr, ta.generics), ta))
    case IProtected(pd) -> concatDoc(header, protectedTypeDoc(visAndLegacyPrefixStr(visStr, pd.generics), pd, ctx))
    case IInterface(id) -> concatDoc(header, interfaceDoc(visAndLegacyPrefixStr(visStr, id.generics), id, ctx))
    case IImpl(id) -> concatDoc(header, implDoc(id, ctx))
    case IWire(wd) -> concatDoc(header, wireDoc(visStr, wd, ctx))
    case IScopeKind(sd) -> concatDoc(header, singleLineDoc("scope_kind " + sd.name))
    case IConst(cd) -> concatDoc(header, constDoc(visStr, cd))
    case IVal(vd) -> concatDoc(header, valDoc(visStr, vd))
    case IExtern(ep) -> externDoc(item, ep, ctx)
    case IExternType(et) -> concatDoc(header, externTypeDoc(visStr, et))
    case IExternFunc(ef) -> concatDoc(header, externFuncDoc(visStr, ef))
    case ITest(td) -> concatDoc(header, testDoc(td, ctx))
    case IProperty(pd) -> concatDoc(header, propertyDoc(pd, ctx))
    case IFixture(fd) -> concatDoc(header, fixtureDoc(fd))
    case IConfig(cd) -> concatDoc(header, configDoc(visStr, cd, ctx))
    case IAspect(ad) -> concatDoc(header, aspectDoc(visStr, ad, ctx))
    case IError -> singleLineDoc("// <parse-error>")
  }
}

func itemFunc(visStr: in String, fn: in FunctionDecl, ctx: inout FmtCtx): List[String] {
  // funcDoc already prepends doc comments + annotations from `fn`
  // itself; we don't re-emit `item.DocComments` because Item's doc
  // comments are the same list (see parser).
  funcDoc(visStr, fn, ctx)
}

@pure
func opaqueMemberStartOffset(m: in OpaqueMember): Int {
  match m {
    case OMField(fd) -> fd.span.startPos.offset
    case OMInvariant(ic) -> ic.span.startPos.offset
  }
}

func opaqueDoc(visStr: in String, item: in Item, od: in OpaqueTypeDecl, ctx: inout FmtCtx): List[String] {
  // `itemDoc` dispatches to `opaqueDoc` WITHOUT prepending the shared
  // `header` (unlike record/union/etc.), so the item's leading
  // annotations (`@stable`, …) must be emitted here or they are dropped.
  // `od.annotations` is the distinct set of TRAILING annotations the
  // grammar places after the name/generics/where-clause (e.g.
  // `@projectable` in `opaque type User @projectable { ... }`,
  // `parseTrailingAnnotations`) — rendered inline on the header line via
  // `annotationsInlineSuffix`, not as leading lines like `leadAnnos`
  // (which would relocate them to BEFORE `opaque type`, #2280).
  val leadAnnos = annotationLines(item.annotations)
  val odAnnosSuffix = annotationsInlineSuffix(od.annotations)
  val gens = genParamsStr(od.generics)
  val whereL = whereClauseLines(od.whereClause)
  val docL = docLines(item.docComments)
  if not od.hasBody {
    concatDoc(concatDoc(docL, leadAnnos), singleLineDoc(visStr + "opaque type " + od.name + gens + odAnnosSuffix))
  } else {
    val mLines: List[String] = newList()
    var i = 0
    while i < od.members.count {
      appendTriviaInto(mLines, ctx, opaqueMemberStartOffset(od.members[i]), false)
      match od.members[i] {
        case OMField(fd) -> {
          val fl = fieldMemberLines(fd)
          var z = 0
          while z < fl.count {
            mLines.add(fl[z])
            z = z + 1
          }
        }
        case OMInvariant(ic) -> mLines.add("invariant: " + exprInline(0, ic.expr) + invariantMessageSuffix(ic))
      }
      i = i + 1
    }
    // A comment in an otherwise empty or trailing body (e.g.
    // `opaque type T { // note }`) lives before the closing brace.
    appendTriviaInto(mLines, ctx, item.span.endPos.offset, true)
    val acc: List[String] = newList()
    var j = 0
    while j < docL.count {
      acc.add(docL[j])
      j = j + 1
    }
    j = 0
    while j < leadAnnos.count {
      acc.add(leadAnnos[j])
      j = j + 1
    }
    addOpening(acc, visStr + "opaque type " + od.name + gens + odAnnosSuffix, whereL)
    val ind = indentDoc(2, mLines)
    j = 0
    while j < ind.count {
      acc.add(ind[j])
      j = j + 1
    }
    acc.add("}")
    acc
  }
}

func distinctDoc(visStr: in String, dt: in DistinctTypeDecl): List[String] {
  val gens = genParamsStr(dt.generics)
  val rangeStr = match dt.rangeClause { case Some(rb) -> " range " + rangeBoundStr(rb); case None -> "" }
  val derivesStr = if dt.derives.count == 0 { "" } else { " derives " + joinStrings(dt.derives, ", ") }
  singleLineDoc(visStr + "type " + dt.name + gens + " = " + typeStr(dt.underlying) + rangeStr + derivesStr)
}

func typeAliasDoc(visStr: in String, ta: in TypeAliasDecl): List[String] {
  singleLineDoc(visStr + "alias " + ta.name + genParamsStr(ta.generics) + " = " + typeStr(ta.rhs))
}

@pure
func protectedFieldStartOffset(pf: in ProtectedField): Int {
  match pf {
    case PFVar(_, _, _, _, _, sp) -> sp.startPos.offset
    case PFLet(_, _, _, _, _, sp) -> sp.startPos.offset
    case PFImmutable(fd) -> fd.span.startPos.offset
  }
}

@pure
func protectedMemberStartOffset(pm: in ProtectedMember): Int {
  match pm {
    case PMField(pf) -> protectedFieldStartOffset(pf)
    case PMInvariant(ic) -> ic.span.startPos.offset
    case PMEntry(ed) -> ed.span.startPos.offset
    case PMFunc(fn) -> fn.span.startPos.offset
  }
}

func protectedTypeDoc(visStr: in String, pd: in ProtectedTypeDecl, ctx: inout FmtCtx): List[String] {
  val gens = genParamsStr(pd.generics)
  val whereL = whereClauseLines(pd.whereClause)
  val mLines: List[String] = newList()
  var i = 0
  while i < pd.members.count {
    // Consume trivia between the previous member and this one.  Without
    // this, blank-line markers left in the `ctx` cursor would be dumped
    // into the next member's body by `blockLines`' leading
    // `appendTriviaInto` (a member with a body — an `entry` or `func`),
    // and two source blank-runs landing adjacent there collapse to one on
    // the next pass.  Comments are re-emitted as leading member lines;
    // blank markers are dropped (canonical protected bodies carry no
    // inter-member blank).
    val pre = popCommentsBefore(ctx, protectedMemberStartOffset(pd.members[i]))
    var p = 0
    while p < pre.count {
      mLines.add(pre[p])
      p = p + 1
    }
    val ml = protectedMemberDoc(pd.members[i], ctx)
    var j = 0
    while j < ml.count {
      mLines.add(ml[j])
      j = j + 1
    }
    i = i + 1
  }
  val acc: List[String] = newList()
  addOpening(acc, visStr + "protected type " + pd.name + gens, whereL)
  val ind = indentDoc(2, mLines)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

@pure
func interfaceMemberStartOffset(m: in InterfaceMember): Int {
  match m {
    case IMSig(sg) -> sg.span.startPos.offset
    case IMFunc(fn) -> fn.span.startPos.offset
    case IMAssoc(a) -> a.span.startPos.offset
  }
}

func interfaceDoc(visStr: in String, id: in InterfaceDecl, ctx: inout FmtCtx): List[String] {
  val gens = genParamsStr(id.generics)
  val whereL = whereClauseLines(id.whereClause)
  val mLines: List[String] = newList()
  var i = 0
  while i < id.members.count {
    appendTriviaInto(mLines, ctx, interfaceMemberStartOffset(id.members[i]), false)
    match id.members[i] {
      case IMSig(sg) -> {
        // A body-less signature: doc comments + the signature + its
        // contract clauses (`requires:` / `ensures:` / …), mirroring how
        // an extern-package member is rendered.
        appendDoc(mLines, docLines(sg.docComments))
        appendDoc(mLines, annotationLines(sg.annotations))
        mLines.add(funcSigStr(sg))
        appendSigWhereClause(mLines, ctx, sg)
        var ci = 0
        while ci < sg.contracts.count {
          val c = sg.contracts[ci]
          val cpre = popTriviaBefore(ctx, contractClauseStartOffset(c))
          appendIndentedTrivia(mLines, cpre)
          appendDoc(mLines, indentDoc(2, contractDoc(2, ctx, c)))
          ci = ci + 1
        }
      }
      case IMFunc(fn) -> {
        val fd = funcDoc("", fn, ctx)
        var j = 0
        while j < fd.count {
          mLines.add(fd[j])
          j = j + 1
        }
      }
      case IMAssoc(a) -> {
        match a.dflt {
          case Some(t) -> mLines.add("type " + a.name + " = " + typeStr(t))
          case None -> mLines.add("type " + a.name)
        }
      }
    }
    i = i + 1
  }
  appendTriviaInto(mLines, ctx, id.span.endPos.offset, true)
  val acc: List[String] = newList()
  addOpening(acc, visStr + "interface " + id.name + gens, whereL)
  val ind = indentDoc(2, mLines)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

@pure
func implMemberStartOffset(m: in ImplMember): Int {
  match m {
    case IMplFunc(fn) -> fn.span.startPos.offset
    case IMplAssoc(a) -> a.span.startPos.offset
  }
}

func implDoc(id: in ImplDecl, ctx: inout FmtCtx): List[String] {
  val legacyGens = genLegacyPrefixStr(id.generics)
  val gens = genParamsStr(id.generics)
  val target = typeStr(id.target)
  val ifStr = constraintRefStr(id.iface)
  val whereL = whereClauseLines(id.whereClause)
  val mLines: List[String] = newList()
  var i = 0
  while i < id.members.count {
    // Pop inter-member trivia (blank lines + comments) before each member
    // so it is not left for the function-signature printer to mistake for
    // a comment inside the parameter list (which would force a spurious
    // multi-line break with a blank line after `(`), and so member
    // comments are preserved rather than dropped.
    appendTriviaInto(mLines, ctx, implMemberStartOffset(id.members[i]), false)
    match id.members[i] {
      case IMplFunc(fn) -> {
        val fd = funcDoc("", fn, ctx)
        var j = 0
        while j < fd.count {
          mLines.add(fd[j])
          j = j + 1
        }
      }
      case IMplAssoc(a) -> {
        match a.dflt {
          case Some(t) -> mLines.add("type " + a.name + " = " + typeStr(t))
          case None -> mLines.add("type " + a.name)
        }
      }
    }
    i = i + 1
  }
  appendTriviaInto(mLines, ctx, id.span.endPos.offset, true)
  val acc: List[String] = newList()
  addOpening(acc, legacyGens + "impl" + gens + " " + ifStr + " for " + target, whereL)
  val ind = indentDoc(2, mLines)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

func wireOrderingStr(o: in WireOrdering): String {
  match o {
    case WOWraps(n, _) -> "wraps: " + n
    case WOInside(n, _) -> "inside: " + n
  }
}

func includeAdjustLines(a: in IncludeAdjust): List[String] {
  val acc: List[String] = newList()
  match a {
    case IAProvided(n, value, _) -> acc.add("@provided " + n + ": " + exprInline(0, value))
    case IAConfigOverride(n, fields, _) -> {
      acc.add(n + " {")
      var i = 0
      while i < fields.count {
        acc.add("  " + fields[i].name + " = " + exprInline(0, fields[i].value))
        i = i + 1
      }
      acc.add("}")
    }
    case IAReplace(n, value, _) -> acc.add(n + " = " + exprInline(0, value))
    case IARemove(n, _) -> acc.add("remove " + n)
    case IAReorder(n, ordering, _) -> {
      var line = "reorder " + n
      var i = 0
      while i < ordering.count {
        line = line + " " + wireOrderingStr(ordering[i])
        i = i + 1
      }
      acc.add(line)
    }
  }
  acc
}

func wireDoc(visStr: in String, wd: in WireDecl, ctx: inout FmtCtx): List[String] {
  val params = paramsStr(wd.params)
  val mLines: List[String] = newList()
  var i = 0
  while i < wd.members.count {
    match wd.members[i] {
      case WMProvided(n, ty, _) -> mLines.add("@provided " + n + ": " + typeStr(ty))
      case WMSingleton(n, ty, init, _) -> mLines.add("singleton " + n + ": " + typeStr(ty) + " = " + exprInline(0, init))
      case WMScoped(sk, n, ty, init, _) -> mLines.add(
        "scoped[" + sk + "] " + n + ": " + typeStr(ty) + " = " + exprInline(0, init)
      )
      case WMBind(iface, prov, _) -> mLines.add("bind " + typeStr(iface) + " -> " + exprInline(0, prov))
      case WMExpose(n, _) -> mLines.add("expose " + n)
      case WMLocal(n, ty, init, _) -> {
        val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
        mLines.add("val " + n + tyStr + " = " + exprInline(0, init))
      }
      case WMContributes(iface, n, init, ordering, isSealed, form, _) -> {
        val sealedStr = if isSealed { "sealed " } else { "" }
        val formStr = match form {
          case CFSingle -> ""
          case CFEach -> "each "
          case CFKeyed(k, _) -> "key \"" + escapeStr(k) + "\" "
        }
        mLines.add(sealedStr + "contributes[" + typeStr(iface) + "] " + formStr + n + " = " + exprInline(0, init))
        var oi = 0
        while oi < ordering.count {
          mLines.add("  " + wireOrderingStr(ordering[oi]))
          oi = oi + 1
        }
      }
      case WMInclude(path, aliasName, adjustments, hasBody, _) -> {
        val aliasStr = match aliasName { case Some(a) -> " as " + a; case None -> "" }
        if not hasBody {
          mLines.add("include " + pathStr(path) + aliasStr)
        } else if adjustments.count == 0 {
          mLines.add("include " + pathStr(path) + aliasStr + " {")
          mLines.add("}")
        } else {
          mLines.add("include " + pathStr(path) + aliasStr + " {")
          var ai = 0
          while ai < adjustments.count {
            val aLines = includeAdjustLines(adjustments[ai])
            var li = 0
            while li < aLines.count {
              mLines.add("  " + aLines[li])
              li = li + 1
            }
            ai = ai + 1
          }
          mLines.add("}")
        }
      }
      case WMOverridable(names, _) -> mLines.add("overridable " + joinStrings(names, ", "))
      case WMConfigInst(decl, _) -> {
        val fromStr = match decl.from { case Some(mp) -> " from " + pathStr(mp); case None -> "" }
        mLines.add("config " + decl.name + fromStr + " {")
        var fi = 0
        while fi < decl.fields.count {
          mLines.add("  " + configFieldLine(decl.fields[fi]))
          fi = fi + 1
        }
        mLines.add("}")
      }
    }
    i = i + 1
  }
  val acc: List[String] = newList()
  val wireHeader = if params.length > 0 {
    visStr + "wire " + wd.name + "(" + params + ") {"
  } else {
    visStr + "wire " + wd.name + " {"
  }
  acc.add(wireHeader)
  val ind = indentDoc(2, mLines)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

func constDoc(visStr: in String, cd: in ConstDecl): List[String] {
  singleLineDoc(visStr + "const " + cd.name + ": " + typeStr(cd.ty) + " = " + exprInline(0, cd.init))
}

func valDoc(visStr: in String, vd: in ValDecl): List[String] {
  val tyStr = match vd.ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
  singleLineDoc(visStr + "val " + patStr(vd.pattern) + tyStr + " = " + exprInline(0, vd.init))
}

/// True when an opaque decl's annotation list carries the synthetic
/// "exposed" tag the parser injects for an `exposed type` extern member.
@pure
func annotationsHaveExposedTag(anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count == 1 and segs[0] == "exposed" {
      return true
    }
    i = i + 1
  }
  false
}

/// Visibility prefix for an extern member (`pub ` / `internal ` / none).
@pure
func externVisStr(vis: in Option[Visibility]): String = visibilityPrefixStr(vis)

/// One extern-package member: leading non-doc trivia, its captured doc
/// comments and annotations, then the declaration itself rendered at full
/// fidelity (visibility + signature + contracts for a func, the full body
/// for a record).  Mirrors the order the source wrote them so the
/// `FmtCtx` cursor advances monotonically.
///
/// The `genLegacyPrefixStr(...)` calls in the `match` below are always a
/// no-op today: `parseExternMemberOpt` (parser_items.l) never pre-parses
/// a `generic[...]` keyword prefix for an extern member — it calls
/// `parseRecordBody` / `parseUnionBody` / `parseOpaqueTypeBody` /
/// `parseTypeAliasBody` / `parseDistinctTypeBody` with a hardcoded
/// `None` genericsPrefix — so `legacyPrefixForm` can never be `true` on
/// a member's `GenericParams` and these calls always render `""`. Kept
/// for parity with `itemDoc`'s top-level arms (same call shape, same
/// eventual behavior if extern members ever gain their own
/// legacy-prefix syntax) rather than as dead code to prune.
func externMemberLines(emd: in ExternMemberDecl, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  val pre = popTriviaBefore(ctx, emd.span.startPos.offset)
  appendDoc(acc, pre)
  appendDoc(acc, docLines(emd.docComments))
  appendDoc(acc, annotationLines(emd.annotations))
  val visStr = externVisStr(emd.visibility)
  match emd.kind {
    case EMSig(sg) -> {
      acc.add(visStr + funcSigStr(sg))
      appendSigWhereClause(acc, ctx, sg)
      var ci = 0
      while ci < sg.contracts.count {
        val c = sg.contracts[ci]
        val cpre = popTriviaBefore(ctx, contractClauseStartOffset(c))
        appendIndentedTrivia(acc, cpre)
        appendDoc(acc, indentDoc(2, contractDoc(2, ctx, c)))
        ci = ci + 1
      }
    }
    case EMExposedRec(r) -> appendDoc(
      acc,
      recordDoc(
        visAndLegacyPrefixStr(visStr, r.generics),
        "exposed record",
        r.name,
        r.generics,
        r.whereClause,
        r.members,
        r.span.endPos.offset,
        ctx
      )
    )
    case EMRecord(r) -> appendDoc(
      acc,
      recordDoc(
        visAndLegacyPrefixStr(visStr, r.generics),
        "record",
        r.name,
        r.generics,
        r.whereClause,
        r.members,
        r.span.endPos.offset,
        ctx
      )
    )
    case EMUnion(u) -> appendDoc(acc, unionDoc(visAndLegacyPrefixStr(visStr, u.generics), u, ctx))
    case EMEnum(e) -> appendDoc(acc, enumDoc(visStr, e, ctx))
    case EMOpaque(o) -> {
      // The parser models a `exposed type X` extern member as an opaque
      // decl carrying a synthetic "exposed" annotation tag; reverse it.
      val kw = if annotationsHaveExposedTag(o.annotations) { "exposed type " } else { "opaque type " }
      acc.add(visAndLegacyPrefixStr(visStr, o.generics) + kw + o.name + genParamsStr(o.generics))
    }
    case EMTypeAlias(ta) -> appendDoc(acc, typeAliasDoc(visAndLegacyPrefixStr(visStr, ta.generics), ta))
    case EMDistinctType(d) -> appendDoc(acc, distinctDoc(visAndLegacyPrefixStr(visStr, d.generics), d))
  }
  acc
}

func externDoc(item: in Item, ep: in ExternPackageDecl, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  appendDoc(acc, docLines(item.docComments))
  appendDoc(acc, annotationLines(ep.annotations))
  acc.add("extern package " + pathStr(ep.path) + " {")
  val mLines: List[String] = newList()
  var i = 0
  while i < ep.members.count {
    appendDoc(mLines, externMemberLines(ep.members[i], ctx))
    i = i + 1
  }
  // Pop any trailing comments before the closing brace into `mLines`
  // first (so a trailing comment on the last member stays on its line),
  // then indent the whole body.
  appendTriviaInto(mLines, ctx, ep.span.endPos.offset, true)
  appendDoc(acc, indentDoc(2, mLines))
  acc.add("}")
  acc
}

func externTypeDoc(visStr: in String, et: in ExternTypeDecl): List[String] {
  if et.clrNameQuoted {
    // Quoted form: unlike the unquoted dotted-path form, a quoted string
    // literal *can* legitimately contain a user-typed backtick (e.g. the
    // user spells out ``"System.Collections.Generic.List`1"`` themselves) —
    // including one that happens to end in exactly `` `<arity> ``, the same
    // shape the parser itself would have appended. String-inspection alone
    // can't disambiguate those two cases, so `et.arityAppended` (set by
    // `parseExternTypeBody`, parser_items.l) carries the parser's own
    // ground truth: strip the suffix only when the parser is the one that
    // put it there (#5476).
    val quotedDisplayName = if et.arityAppended {
      match et.generics {
        case Some(gps) -> {
          val suffix = "`" + toString(gps.params.count)
          if et.clrName.endsWith(suffix) {
            et.clrName.substring(0, et.clrName.length - suffix.length)
          } else {
            et.clrName
          }
        }
        case None -> et.clrName
      }
    } else {
      et.clrName
    }
    singleLineDoc(visStr + "extern type " + et.name + genParamsStr(et.generics) + " = \"" + quotedDisplayName + "\"")
  } else {
    // Unquoted dotted-path form (docs/47): `et.clrName` may carry a
    // compiler-appended `` `N `` generic-arity suffix (parser_items.l's
    // `parseExternTypeBody`) that never appeared in the source — a bare
    // dotted identifier path cannot contain a backtick — so strip it back
    // off to reproduce the original unquoted spelling (#5472).
    val bt = Str.lastIndexOfRaw(et.clrName, "`")
    val displayName = if bt >= 0 { et.clrName.substring(0, bt) } else { et.clrName }
    singleLineDoc(visStr + "extern type " + et.name + genParamsStr(et.generics) + " = " + displayName)
  }
}

func externFuncDoc(visStr: in String, ef: in ExternFuncDecl): List[String] {
  val retStr = match ef.ret { case Some(t) -> ": " + typeStr(t); case None -> "" }
  singleLineDoc(
    visStr + "extern func " + ef.name + "(" + paramsStr(ef.params) + ")" + retStr + " = \"" + ef.symbol + "\""
  )
}

func testDoc(td: in TestDecl, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  acc.add("test \"" + escapeStr(td.title) + "\" {")
  val ind = indentDoc(2, blockLines(td.body, ctx))
  var i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

func propertyDoc(pd: in PropertyDecl, ctx: inout FmtCtx): List[String] {
  val parts: List[String] = newList()
  var i = 0
  while i < pd.forAll.count {
    val b = pd.forAll[i]
    parts.add(b.name + ": " + typeStr(b.ty))
    i = i + 1
  }
  val whereStr = match pd.guardExpr { case Some(w) -> " where " + exprInline(0, w); case None -> "" }
  val acc: List[String] = newList()
  acc.add("property \"" + escapeStr(pd.title) + "\" forall (" + joinStrings(parts, ", ") + ")" + whereStr + " {")
  val ind = indentDoc(2, blockLines(pd.body, ctx))
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

func fixtureDoc(fd: in FixtureDecl): List[String] {
  val tyStr = match fd.ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
  singleLineDoc("fixture " + fd.name + tyStr + " = " + exprInline(0, fd.init))
}

// ─────────────────────────────────────────────────────────────────────────────
// D046 config block render.
// ─────────────────────────────────────────────────────────────────────────────
func configFieldLine(f: in ConfigField): String {
  // Leading annotations render on their own preceding lines (emitted by
  // `configDoc`); the field itself is one line with `name: T = default?`
  // plus any TRAILING annotations (`f.trailingAnnotationCount`) inline,
  // or they'd be silently hoisted to a leading position on reformat
  // (#2280, same fix as `fieldMemberLines`).
  val dflt = match f.default { case Some(e) -> " = " + exprInline(0, e); case None -> "" }
  val leadCount = f.annotations.count - f.trailingAnnotationCount
  val trailAnnos: List[Annotation] = newList()
  var i = leadCount
  while i < f.annotations.count {
    trailAnnos.add(f.annotations[i])
    i = i + 1
  }
  f.name + ": " + typeStr(f.ty) + dflt + annotationsInlineSuffix(trailAnnos)
}

func configDoc(visStr: in String, cd: in ConfigDecl, ctx: inout FmtCtx): List[String] {
  val mLines: List[String] = newList()
  var i = 0
  while i < cd.fields.count {
    val f = cd.fields[i]
    appendTriviaInto(mLines, ctx, f.span.startPos.offset, false)
    val leadCount = f.annotations.count - f.trailingAnnotationCount
    val leadAnnos: List[Annotation] = newList()
    var lc = 0
    while lc < leadCount {
      leadAnnos.add(f.annotations[lc])
      lc = lc + 1
    }
    val annLines = annotationLines(leadAnnos)
    var k = 0
    while k < annLines.count {
      mLines.add(annLines[k])
      k = k + 1
    }
    mLines.add(configFieldLine(f))
    i = i + 1
  }
  // Trailing trivia before the closing brace; a trailing comment on the
  // last field is re-attached to its line rather than split onto its own.
  appendTriviaInto(mLines, ctx, cd.span.endPos.offset, true)
  val acc: List[String] = newList()
  // Instantiation form (docs/58, D121): `config Name from Pkg.Template { … }`.
  val fromStr = match cd.from { case Some(mp) -> " from " + pathStr(mp); case None -> "" }
  acc.add(visStr + "config " + cd.name + fromStr + " {")
  val ind = indentDoc(2, mLines)
  i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// D047 aspect block render.
// ─────────────────────────────────────────────────────────────────────────────
func aspectMatcherPred(m: in AspectMatcher): String {
  match m {
    case AMNameLike(g, _) -> "name like \"" + g + "\""
    case AMNameIn(names, _) -> "name in { " + joinStrings(names, ", ") + " }"
    case AMAnnotated(n, _) -> "annotated: @" + n
    case AMVisibility(v, _) -> "visibility: " + v
    case AMSignatureReturns(t, _) -> "signature: returns \"" + t + "\""
  }
}

// Return the source start-offset of an AspectMatcher for source-order detection (#3584).
func aspectMatcherSpanOffset(m: in AspectMatcher): Int {
  match m {
    case AMNameLike(_, s) -> s.startPos.offset
    case AMNameIn(_, s) -> s.startPos.offset
    case AMAnnotated(_, s) -> s.startPos.offset
    case AMVisibility(_, s) -> s.startPos.offset
    case AMSignatureReturns(_, s) -> s.startPos.offset
  }
}

// Produce the `  matches: …` line(s) for an aspect.  Empty list when there are no matchers.
func aspectMatchesLines(ad: in AspectDecl): List[String] {
  val acc: List[String] = newList()
  if ad.matches.count > 0 {
    val preds: List[String] = newList()
    var i = 0
    while i < ad.matches.count {
      preds.add(aspectMatcherPred(ad.matches[i]))
      i = i + 1
    }
    val body = joinStrings(preds, " and ")
    val ex = if ad.exceptNames.count > 0 { " except name in { " + joinStrings(ad.exceptNames, ", ") + " }" } else { "" }
    acc.add("  matches: " + body + ex)
  }
  acc
}

// Produce the `  config { … }` block lines for an aspect.  Empty list when there are no config fields.
func aspectConfigBlockLines(ad: in AspectDecl, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  if ad.config.count > 0 {
    acc.add("  config {")
    val cfgLines: List[String] = newList()
    var fi = 0
    while fi < ad.config.count {
      val f = ad.config[fi]
      appendTriviaInto(cfgLines, ctx, f.span.startPos.offset, false)
      val annLines = annotationLines(f.annotations)
      var ak = 0
      while ak < annLines.count {
        cfgLines.add(annLines[ak])
        ak = ak + 1
      }
      cfgLines.add(configFieldLine(f))
      fi = fi + 1
    }
    // Trailing trivia after the last config field is left for subsequent
    // element handling (contracts or around block) — the aspect config
    // block's closing brace offset is not stored in the AST.
    val cfgInd = indentDoc(4, cfgLines)
    var ci2 = 0
    while ci2 < cfgInd.count {
      acc.add(cfgInd[ci2])
      ci2 = ci2 + 1
    }
    acc.add("  }")
  }
  acc
}

func emitAspectOrderLines(ad: in AspectDecl, acc: in List[String]): Unit {
  if ad.wraps.count > 0 {
    val wrapStr: String = joinStrings(ad.wraps, ", ")
    acc.add("  wraps: " + wrapStr)
  }
  if ad.inside.count > 0 {
    val insideStr: String = joinStrings(ad.inside, ", ")
    acc.add("  inside: " + insideStr)
  }
}

func aspectDoc(visStr: in String, ad: in AspectDecl, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  // Instantiation form (D051): `aspect Name from Pkg.Template { … }`.  The
  // `from` clause is matched on the `ad.from` field directly (a single match,
  // not a nested re-match of a sub-field), so it lowers correctly under the
  // stage-0 emitter — unlike the `around` advice, which is routed through
  // `aspectAroundLines` for that reason.
  val fromStr = match ad.from { case Some(mp) -> " from " + pathStr(mp); case None -> "" }
  acc.add(visStr + "aspect " + ad.name + fromStr + " {")
  // §6 ordering: emit wraps:/inside: before matches:, unless the source put
  // them after it (the loss check refuses a token reorder, #8605).
  val orderAfter = ad.orderOffset >= 0 and ad.matches.count > 0 and
    ad.orderOffset > aspectMatcherSpanOffset(ad.matches[0])
  if not orderAfter {
    emitAspectOrderLines(ad, acc)
  }
  // §8 config / matches ordering: preserve source order when both are present.
  // docs/26 §8 defines `matches:` then `config { }` as canonical, but the
  // formatter must not reorder when the author wrote `config { }` first —
  // the loss-check detects the token-sequence change and refuses to write
  // (#3584).  Compare the first config-field span vs the first matcher span
  // to detect source order; when only one is present the ordering is trivial.
  val configFirst = ad.config.count > 0 and ad.matches.count > 0 and
    ad.config[0].span.startPos.offset < aspectMatcherSpanOffset(ad.matches[0])
  if configFirst {
    val cfgOut = aspectConfigBlockLines(ad, ctx)
    var cfgI = 0
    while cfgI < cfgOut.count {
      acc.add(cfgOut[cfgI])
      cfgI = cfgI + 1
    }
    val mOut = aspectMatchesLines(ad)
    var mI = 0
    while mI < mOut.count {
      acc.add(mOut[mI])
      mI = mI + 1
    }
  } else {
    val mOut = aspectMatchesLines(ad)
    var mI = 0
    while mI < mOut.count {
      acc.add(mOut[mI])
      mI = mI + 1
    }
    val cfgOut = aspectConfigBlockLines(ad, ctx)
    var cfgI = 0
    while cfgI < cfgOut.count {
      acc.add(cfgOut[cfgI])
      cfgI = cfgI + 1
    }
  }
  if orderAfter {
    emitAspectOrderLines(ad, acc)
  }
  // §5 contract augmentation: emit requires:/ensures: before the around block.
  var ci = 0
  while ci < ad.contracts.count {
    val cd = indentDoc(2, contractDoc(2, ctx, ad.contracts[ci]))
    var k = 0
    while k < cd.count {
      acc.add(cd[k])
      k = k + 1
    }
    ci = ci + 1
  }
  val al = aspectAroundLines(ad.around, ctx)
  var ai = 0
  while ai < al.count {
    acc.add(al[ai])
    ai = ai + 1
  }
  acc.add("}")
  acc
}

// docs/56 / D115 — ` where TArgs has { field: Type, ... }` row constraint,
// rendered inline after the return binder and before `{`.  Empty string
// when the around advice carries no row clause.
func argsRowClauseStr(rowOpt: in Option[List[ArgsRowField]]): String {
  match rowOpt {
    case None -> ""
    case Some(fields) -> {
      val parts: List[String] = newList()
      var i = 0
      while i < fields.count {
        parts.add(fields[i].name + ": " + typeStr(fields[i].ty))
        i = i + 1
      }
      " where TArgs has { " + joinStrings(parts, ", ") + " }"
    }
  }
}

// The `around(args) -> ret { … }` advice block.  The `Option[AspectAround]`
// is matched here as a *function parameter* rather than via
// `match ad.around { … }` in the caller: the stage-0 bootstrap emitter
// type-erases `ad` to `Object`, and a nested `match` whose binding came
// from matching a *field* of that erased value (`ar` from `ad.around`)
// then re-matching one of *its* fields (`ar.retName`) silently yields the
// fallback arm — which dropped the `-> ret` return binder.  Matching the
// parameter directly (mirroring how `itemDoc` hands a decl to `funcDoc`)
// lowers `match ar.retName` correctly.
func aspectAroundLines(aroundOpt: in Option[AspectAround], ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  match aroundOpt {
    case None -> {
    }
    case Some(ar) -> {
      // Consume any trivia between the preceding aspect member (config /
      // matches / a contract clause) and the `around` keyword.  `aspectDoc`
      // emits members without popping the trivia between them, so without
      // this the leftover blank-line markers would be dumped into the
      // around body by `blockLines`' leading `appendTriviaInto` — and two
      // separate source blank-runs landing adjacent there collapse to one
      // on the next pass (an idempotency break).  Comments are re-emitted
      // as leading lines; blank-line markers are dropped (canonical aspect
      // bodies carry no inter-member blank).
      val pre = popCommentsBefore(ctx, ar.span.startPos.offset)
      var pk = 0
      while pk < pre.count {
        acc.add("  " + pre[pk])
        pk = pk + 1
      }
      val retStr = match ar.retName { case Some(r) -> " -> " + r; case None -> "" }
      val rowStr = argsRowClauseStr(ar.argsRow)
      acc.add("  around(" + ar.argsName + ")" + retStr + rowStr + " {")
      val body = blockLines(ar.body, ctx)
      var k = 0
      while k < body.count {
        acc.add("    " + body[k])
        k = k + 1
      }
      acc.add("  }")
    }
  }
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// Imports.
// ─────────────────────────────────────────────────────────────────────────────
pub func importDoc(imp: in ImportDecl): List[String] {
  val selStr = match imp.selector {
    case None -> ""
    case Some(ISSingle(item)) -> {
      val a = match item.asAlias { case Some(a) -> " as " + a; case None -> "" }
      "." + item.name + a
    }
    case Some(ISGroup(items)) -> {
      val parts: List[String] = newList()
      var i = 0
      while i < items.count {
        val it = items[i]
        match it.asAlias {
          case Some(a) -> parts.add(it.name + " as " + a)
          case None -> parts.add(it.name)
        }
        i = i + 1
      }
      ".{" + joinStrings(parts, ", ") + "}"
    }
  }
  val aliasStr = match imp.asAlias { case Some(a) -> " as " + a; case None -> "" }
  val kw = if imp.isPubUse { "pub use" } else { "import" }
  val externKw = if imp.isExtern { " extern" } else { "" }
  singleLineDoc(kw + externKw + " " + pathStr(imp.path) + selStr + aliasStr)
}

// ` @message("...")` when the invariant carries one.
func invariantMessageSuffix(inv: in InvariantClause): String {
  match inv.message {
    case Some(m) -> " @message(\"" + escapeStr(m) + "\")"
    case None -> ""
  }
}
