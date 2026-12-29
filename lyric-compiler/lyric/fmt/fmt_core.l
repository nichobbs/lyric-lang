//! fmt/fmt_core.l — helpers + line model + type/pattern/literal/expr/stmt
//! printers for the self-hosted Lyric formatter (Phase 5 §M5.3).
//!
//! Mirrors the F# bootstrap formatter at compiler/src/Lyric.Cli/Fmt.fs.
//! The split across fmt_core.l / fmt_items.l / fmt.l is for file-size
//! hygiene only; everything is a single `Lyric.Fmt` package and all
//! helpers participate in cross-file mutual recursion.
//!
//! Field-name conventions mirror parser_ast.l (e.g. `ret` not `Return`,
//! `iface` not `Interface`).
package Lyric.Fmt

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Char as Ch
import Lyric.Lexer
import Lyric.Parser

// ─────────────────────────────────────────────────────────────────────────────
// §1. Document / line model.  A `Doc` is a list of source lines (no
// trailing newline per line; blank lines are the empty string).
// ─────────────────────────────────────────────────────────────────────────────
/// Indent every non-blank line by `n` spaces.
pub func indentDoc(n: in Int, doc: in List[String]): List[String] {
  val prefix = Str.repeat(" ", n)
  val acc: List[String] = newList()
  var i = 0
  while i < doc.count {
    val line = doc[i]
    if line == "" {
      acc.add("")
    } else {
      acc.add(prefix + line)
    }
    i = i + 1
  }
  acc
}

/// Concatenate two `Doc`s.
pub func concatDoc(a: in List[String], b: in List[String]): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < a.count {
    acc.add(a[i])
    i = i + 1
  }
  i = 0
  while i < b.count {
    acc.add(b[i])
    i = i + 1
  }
  acc
}

/// Three-way concatenation; common enough to be worth the helper.
pub func concatDoc3(a: in List[String], b: in List[String], c: in List[String]): List[String] {
  concatDoc(concatDoc(a, b), c)
}

pub func singleLineDoc(s: in String): List[String] {
  val xs: List[String] = newList()
  xs.add(s)
  xs
}

pub func emptyDoc(): List[String] {
  val xs: List[String] = newList()
  xs
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Operator tables — precedence + spelling.  Mirrors Fmt.fs.
// ─────────────────────────────────────────────────────────────────────────────
@pure
pub func binPrec(op: in BinOp): Int {
  match op {
    case BImplies -> 1
    case BOr -> 2
    case BXor -> 2
    case BAnd -> 3
    case BEq -> 4
    case BNeq -> 4
    case BLt -> 4
    case BLte -> 4
    case BGt -> 4
    case BGte -> 4
    case BCoalesce -> 5
    case BAdd -> 6
    case BSub -> 6
    case BMul -> 7
    case BDiv -> 7
    case BMod -> 7
  }
}

@pure
pub func binStr(op: in BinOp): String {
  match op {
    case BImplies -> "implies"
    case BOr -> "or"
    case BXor -> "xor"
    case BAnd -> "and"
    case BEq -> "=="
    case BNeq -> "!="
    case BLt -> "<"
    case BLte -> "<="
    case BGt -> ">"
    case BGte -> ">="
    case BCoalesce -> "??"
    case BAdd -> "+"
    case BSub -> "-"
    case BMul -> "*"
    case BDiv -> "/"
    case BMod -> "%"
  }
}

@pure
pub func assignStr(op: in AssignOp): String {
  match op {
    case AssEq -> "="
    case AssPlus -> "+="
    case AssMinus -> "-="
    case AssStar -> "*="
    case AssSlash -> "/="
    case AssPercent -> "%="
  }
}

@pure
pub func intSufStr(s: in IntSuffix): String {
  match s {
    case I8 -> "i8"
    case I16 -> "i16"
    case I32 -> "i32"
    case I64 -> "i64"
    case U8 -> "u8"
    case U16 -> "u16"
    case U32 -> "u32"
    case U64 -> "u64"
    case NoIntSuffix -> ""
  }
}

@pure
pub func floatSufStr(s: in FloatSuffix): String {
  match s {
    case F32 -> "f32"
    case F64 -> "f64"
    case NoFloatSuffix -> ""
  }
}

@pure
pub func prefixStr(op: in PrefixOp): String {
  match op {
    case PreNeg -> "-"
    case PreNot -> "not "
    case PreRef -> "&"
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Char + string escape helpers.  Mirrors `escapeStr` in Fmt.fs.
// ─────────────────────────────────────────────────────────────────────────────
@pure
func charToStr(c: in Char): String {
  "" + c
}

@pure
func hexDigit(n: in Int): Char {
  if n < 10 {
    val base: Int = 48  // '0'
    val v = base + n
    intToChar(v)
  } else {
    val base: Int = 87  // 'a' - 10
    val v = base + n
    intToChar(v)
  }
}

@pure
func intToChar(n: in Int): Char {
  Ch.fromInt(n)
}

/// Format a code-point as at least four zero-padded hex digits, with no
/// escape prefix.  Callers wrap the result in `\u{…}` (the only Unicode
/// escape form the self-hosted lexer accepts — the legacy braceless
/// `\uXXXX` is an L0021 parse error — and the one that reaches
/// supplementary-plane scalars).
@pure
func uHexCp(cp: in Int): String {
  var digits = ""
  var n = cp
  while n > 0 {
    digits = charToStr(hexDigit(n % 16)) + digits
    n = n / 16
  }
  while digits.length < 4 {
    digits = "0" + digits
  }
  digits
}

/// True for code points a reader cannot see or tell apart from another
/// character when printed raw: controls (C0, DEL, C1), format characters
/// (Cf), non-ASCII whitespace and line/paragraph separators, variation
/// selectors, the combining grapheme joiner, Hangul fillers, and the
/// supplementary-plane tag and variation-selector blocks.  The formatter
/// keeps these as `\u{…}` escapes (#7303).
@pure
func isInvisibleCodepoint(cp: in Int): Bool {
  if cp < 32 or (cp >= 127 and cp <= 160) {
    return true
  }
  if cp < 173 {
    return false
  }
  cp == 173 or cp == 847 or cp == 1564 or cp == 4447 or cp == 4448 or cp == 5760 or (cp >= 6155 and cp <= 6158) or
    (cp >= 8192 and cp <= 8207) or
    (cp >= 8232 and cp <= 8239) or
    (cp >= 8287 and cp <= 8303) or
    cp == 12288 or
    cp == 12644 or
    (cp >= 65024 and cp <= 65039) or
    cp == 65279 or
    cp == 65440 or
    (cp >= 65529 and cp <= 65531) or
    (cp >= 119155 and cp <= 119162) or
    (cp >= 917504 and cp <= 917631) or
    (cp >= 917760 and cp <= 917999)
}

/// True for the combining-mark blocks (Mn/Me) that have no visible form of
/// their own and attach to the preceding character.
@pure
func isCombiningCodepoint(cp: in Int): Bool {
  (cp >= 768 and cp <= 879) or (cp >= 6832 and cp <= 6911) or (cp >= 7616 and cp <= 7679) or (cp >= 8400 and cp <= 8447) or
    (cp >= 65056 and cp <= 65071)
}

/// Escape a string for emission inside a `"…"` literal: `"`, `\`, and the
/// common whitespace escapes are translated, and every character that
/// `isInvisibleCodepoint` flags — plus a combining mark with no base
/// character before it — stays a `\u{…}` escape rather than being printed
/// raw (#7303).  A literal `${` is also escaped to `\${`: the lexer treats an
/// unescaped `${` inside a string as the start of an interpolation hole, so
/// without this a plain string whose content happens to contain `${` would
/// re-lex as an interpolated string and fail to round-trip.
@pure
pub func escapeStr(s: in String): String {
  var acc = ""
  var i = 0
  // Whether the previous character can carry a combining mark.
  var hasBase = false
  while i < s.length {
    val u = Str.codeUnitAt(s, i)
    // A supplementary-plane character is a UTF-16 surrogate pair: decode it
    // so invisible scalars (tags, variation selectors) are escaped; any
    // other pair, an emoji say, is copied raw unit by unit.
    var cp = u
    var width = 1
    if u >= 55296 and u <= 56319 and i + 1 < s.length {
      val lo = Str.codeUnitAt(s, i + 1)
      if lo >= 56320 and lo <= 57343 {
        cp = 65536 + (u - 55296) * 1024 + (lo - 56320)
        width = 2
      }
    }
    if cp == 34 {
      acc = acc + "\\\""
      hasBase = true
    } else if cp == 92 {
      acc = acc + "\\\\"
      hasBase = true
    } else if cp == 10 {
      acc = acc + "\\n"
      hasBase = false
    } else if cp == 13 {
      acc = acc + "\\r"
      hasBase = false
    } else if cp == 9 {
      acc = acc + "\\t"
      hasBase = false
    } else if cp == 36 and i + 1 < s.length and Str.codeUnitAt(s, i + 1) == 123 {
      acc = acc + "\\$"
      hasBase = true
    } else if isInvisibleCodepoint(cp) or (isCombiningCodepoint(cp) and not hasBase) {
      acc = acc + "\\u{" + uHexCp(cp) + "}"
      hasBase = false
    } else {
      acc = acc + Str.substring(s, i, width)
      hasBase = cp != 32
    }
    i = i + width
  }
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. ModulePath, doc-comments, annotations, generics, where-clauses,
// constraint refs, params, contracts.  Each returns either a `String`
// (single-line construct) or a `Doc` (`docLines` for multi-line lists).
// ─────────────────────────────────────────────────────────────────────────────
@pure
pub func pathStr(mp: in ModulePath): String {
  if mp.segments.count == 0 {
    return ""
  }
  var s = mp.segments[0]
  var i = 1
  while i < mp.segments.count {
    s = s + "." + mp.segments[i]
    i = i + 1
  }
  s
}

pub func docLines(docs: in List[DocComment]): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < docs.count {
    val d = docs[i]
    val prefix = if d.isModule { "//!" } else { "///" }
    if d.text == "" {
      acc.add(prefix)
    } else {
      acc.add(prefix + " " + d.text)
    }
    i = i + 1
  }
  acc
}

/// A raw string literal spelling for `t`: `r"…"` when the body holds no quote,
/// otherwise the fewest `#` delimiters whose closing `"##…` does not occur in
/// the body (the lexer only keeps the body, not the source's hash count).
func rawStringLit(t: in String): String {
  var hashes = ""
  while Str.contains(t, "\"" + hashes) {
    hashes = hashes + "#"
  }
  if hashes == "" and not Str.contains(t, "\"") {
    return "r\"" + t + "\""
  }
  "r" + hashes + "\"" + t + "\"" + hashes
}

pub func litStr(l: in Literal): String {
  match l {
    // Prefer the verbatim source spelling so `0xFF` / `100_000` / `2.99`
    // round-trip instead of canonicalising to `255` / `100000` /
    // `2.9899999999999998`.  Synthetic literals carry an empty `raw`.
    case LInt(v, s, raw) -> if raw != "" { raw } else { longToStr(v) + intSufStr(s) }
    case LFloat(v, s, raw) -> if raw != "" { raw } else { floatLitStr(v) + floatSufStr(s) }
    case LChar(cp) -> charLitStr(cp)
    case LString(t) -> "\"" + escapeStr(t) + "\""
    case LTripleString(t) -> "\"\"\"" + t + "\"\"\""
    case LRawString(t) -> rawStringLit(t)
    case LBool(true) -> "true"
    case LBool(false) -> "false"
    case LUnit -> "()"
  }
}

@pure
func longToStr(v: in Long): String {
  // Std.Core does not expose Long->String directly; route through the
  // BCL extern via string concat which lifts to System.String.Concat.
  "" + v
}

@pure
func floatLitStr(v: in Double): String {
  // `%g` semantics: F# uses sprintf "%g"; Lyric does not have `%g`
  // built in, so route through System.Double.ToString().  For the
  // common case (integer-valued doubles), append ".0" to keep the
  // parser distinguishing them from integers — mirroring Fmt.fs.
  val s = doubleToStr(v)
  if Str.contains(s, ".") or Str.contains(s, "e") or Str.contains(s, "E") {
    s
  } else {
    s + ".0"
  }
}

@pure
func doubleToStr(v: in Double): String {
  // The bootstrap codegen lifts string + Double through
  // System.String.Concat, which uses the invariant "G" format.
  "" + v
}

@pure
func charLitStr(cp: in Int): String {
  // Mirror Fmt.fs's char literal emission.
  if cp == 92 {
    "'\\\\'"
  } else if cp == 39 {
    "'\\''"
  } else if cp == 10 {
    "'\\n'"
  } else if cp == 13 {
    "'\\r'"
  } else if cp == 9 {
    "'\\t'"
  } else if cp < 32 or cp == 127 {
    // DEL (127) is a non-printable control character; emit as \u{007F}
    // alongside the rest of the C0 range.
    "'\\u{" + uHexCp(cp) + "}'"
  } else if cp < 127 {
    "'" + charToStr(intToChar(cp)) + "'"
  } else {
    // Non-ASCII BMP: emit as `\u{XXXX}`.  Non-BMP scalars (> U+FFFF)
    // would need surrogate pairs which Fmt.fs also does not handle.
    "'\\u{" + uHexCp(cp) + "}'"
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Type printers.  Mirrors `typeStr` and friends from Fmt.fs.
// ─────────────────────────────────────────────────────────────────────────────
pub func typeStr(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> pathStr(path)
    case TGenericApp(head, args) -> pathStr(head) + "[" + typeArgsStr(args) + "]"
    case TArray(sz, elem) -> "array[" + typeArgStr(sz) + ", " + typeStr(elem) + "]"
    case TSlice(elem) -> "slice[" + typeStr(elem) + "]"
    case TRefined(under, rb) -> pathStr(under) + " range " + rangeBoundStr(rb)
    case TTuple(types) -> "(" + typesStr(types) + ")"
    case TNullable(inner) -> typeStr(inner) + "?"
    case TFunction(params, retTy) -> "(" + typesStr(params) + ") -> " + typeStr(retTy)
    case TUnit -> "()"
    case TSelf -> "Self"
    case TNever -> "Never"
    case TParen(inner) -> "(" + typeStr(inner) + ")"
    case TError -> "<type-error>"
  }
}

pub func typesStr(ts: in List[TypeExpr]): String {
  if ts.count == 0 {
    return ""
  }
  var s = typeStr(ts[0])
  var i = 1
  while i < ts.count {
    s = s + ", " + typeStr(ts[i])
    i = i + 1
  }
  s
}

pub func typeArgStr(ta: in TypeArg): String {
  match ta {
    case TAType(ty) -> typeStr(ty)
    case TAValue(e) -> exprInline(0, e)
  }
}

pub func typeArgsStr(args: in List[TypeArg]): String {
  if args.count == 0 {
    return ""
  }
  var s = typeArgStr(args[0])
  var i = 1
  while i < args.count {
    s = s + ", " + typeArgStr(args[i])
    i = i + 1
  }
  s
}

pub func rangeBoundStr(rb: in RangeBound): String {
  match rb {
    case RBClosed(lo, hi) -> exprInline(0, lo) + " ..= " + exprInline(0, hi)
    case RBHalfOpen(lo, hi, bareDotDot) -> exprInline(0, lo) + (if bareDotDot { " .. " } else { " ..< " }) +
      exprInline(0, hi)
    case RBLowerOpen(hi) -> "..= " + exprInline(0, hi)
    case RBUpperOpen(lo) -> exprInline(0, lo) + " .."
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. Pattern printers.
// ─────────────────────────────────────────────────────────────────────────────
pub func patStr(p: in Pattern): String {
  match p.kind {
    case PWildcard -> "_"
    case PLiteral(l) -> litStr(l)
    case PRange(lo, incl, hi, bareDotDot) -> patRangeStr(lo, incl, hi, bareDotDot)
    case PBinding(n, innerP) -> patBindingStr(n, innerP)
    case PConstructor(head, args) -> patCtorStr(head, args)
    case PRecord(head, fs, rest) -> patRecordStr(head, fs, rest)
    case PTuple(patterns) -> patTupleStr(patterns)
    case PParen(innerP) -> patParenStr(innerP)
    case PTypeTest(innerP, ty) -> patTypeTestStr(innerP, ty)
    case POr(patterns) -> patOrStr(patterns)
    case PConstRef(name) -> "@" + name
    case PError -> "<pat-error>"
  }
}

func patTupleStr(ps: in List[Pattern]): String {
  "(" + patsStr(ps) + ")"
}

func patParenStr(p: in Pattern): String {
  "(" + patStr(p) + ")"
}

func patTypeTestStr(p: in Pattern, ty: in TypeExpr): String {
  patStr(p) + " is " + typeStr(ty)
}

func patOrStr(ps: in List[Pattern]): String {
  patsStrSep(ps, " | ")
}

func patRangeStr(lo: in Expr, incl: in Bool, hi: in Expr, bareDotDot: in Bool): String {
  val op = if incl { "..=" } else if bareDotDot { ".." } else { "..<" }
  exprInline(0, lo) + " " + op + " " + exprInline(0, hi)
}

func patBindingStr(n: in String, innerOpt: in Option[Pattern]): String {
  match innerOpt {
    case Some(ip) -> n + " @ " + patStr(ip)
    case None -> n
  }
}

func patCtorStr(head: in ModulePath, args: in List[Pattern]): String {
  if args.count == 0 {
    pathStr(head)
  } else {
    pathStr(head) + "(" + patsStr(args) + ")"
  }
}

func patRecordStr(head: in ModulePath, fs: in List[RecordPatternField], rest: in Bool): String {
  val parts: List[String] = newList()
  var i = 0
  while i < fs.count {
    match fs[i] {
      case RPFNamed(n, p, _) -> parts.add(n + " = " + patStr(p))
      case RPFShort(n, _) -> parts.add(n)
    }
    i = i + 1
  }
  if rest {
    parts.add("..")
  }
  pathStr(head) + " { " + joinStrings(parts, ", ") + " }"
}

pub func patsStr(ps: in List[Pattern]): String {
  patsStrSep(ps, ", ")
}

pub func patsStrSep(ps: in List[Pattern], sep: in String): String {
  if ps.count == 0 {
    return ""
  }
  var s = patStr(ps[0])
  var i = 1
  while i < ps.count {
    s = s + sep + patStr(ps[i])
    i = i + 1
  }
  s
}

pub func joinStrings(xs: in List[String], sep: in String): String {
  if xs.count == 0 {
    return ""
  }
  var s = xs[0]
  var i = 1
  while i < xs.count {
    s = s + sep + xs[i]
    i = i + 1
  }
  s
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. Generics, where-clauses, params, contracts, annotations.
// ─────────────────────────────────────────────────────────────────────────────
pub func genParamStr(gp: in GenericParam): String {
  match gp {
    case GPType(n, _) -> n
    case GPValue(n, constraint, _) -> n + ": " + typeStr(constraint)
  }
}

// Just "[T, U]" (or "" for no generics) — no legacy-prefix-form
// awareness.  Shared by `genParamsStr` (the bare-bracket-after-name form)
// and `genLegacyPrefixStr` (the legacy `generic[...]`-before-name form).
func genParamsBracketStr(gps: in Option[GenericParams]): String {
  match gps {
    case None -> ""
    case Some(g) -> {
      val parts: List[String] = newList()
      var i = 0
      while i < g.params.count {
        parts.add(genParamStr(g.params[i]))
        i = i + 1
      }
      "[" + joinStrings(parts, ", ") + "]"
    }
  }
}

/// The bare-bracket-after-name form: `"[T, U]"` immediately after the
/// declared name, or `""` for no generics OR when `gps` used the legacy
/// `generic[...]`-before-name form (that case's brackets are rendered by
/// `genLegacyPrefixStr` instead, at the item's OWN call site — never
/// both, which would duplicate the parameter list).
pub func genParamsStr(gps: in Option[GenericParams]): String {
  match gps {
    case None -> ""
    case Some(g) -> if g.legacyPrefixForm { "" } else { genParamsBracketStr(gps) }
  }
}

/// The legacy `"generic[T, U] "` prefix (trailing space included, ready
/// to prepend directly before the item's own keyword), or `""` when
/// `gps` is absent or used the bare-bracket-after-name form instead.
/// Reproduces whichever spelling the source actually used (grammar §5.1:
/// "Both forms are accepted") instead of normalizing to the bare-bracket
/// form — silently dropping the `generic` keyword and its bracket list
/// corrupted the token sequence (#2280 item 4).
pub func genLegacyPrefixStr(gps: in Option[GenericParams]): String {
  match gps {
    case None -> ""
    case Some(g) -> if g.legacyPrefixForm { "generic" + genParamsBracketStr(gps) + " " } else { "" }
  }
}

/// Combine a visibility prefix (`visStr`, e.g. `"pub "`/`"internal "`/`""`)
/// with the legacy `generic[T] ` prefix in the order the source actually
/// wrote them, instead of always rendering `visStr` first. The item-
/// modifier collection loop (`parser_items.l`) accepts `generic[T]` before
/// OR after `pub`/`internal` (e.g. both `generic[T] pub func …` and
/// `pub generic[T] func …` are valid), but the AST only records the order
/// via `GenericParams.legacyPrefixBeforeVis` — always rendering `visStr`
/// first silently reordered the non-canonical spelling, which
/// `formatSourceChecked`'s positional token comparison flags as a
/// structural change (`lyric fmt --write` refuses to write), the same
/// failure mode #2280 item 4 originally described (review finding on
/// #6827, issue #6834).
pub func visAndLegacyPrefixStr(visStr: in String, gps: in Option[GenericParams]): String {
  val legacyGens = genLegacyPrefixStr(gps)
  val beforeVis = match gps { case Some(g) -> g.legacyPrefixBeforeVis; case None -> false }
  if beforeVis {
    legacyGens + visStr
  } else {
    visStr + legacyGens
  }
}

pub func constraintRefStr(cr: in ConstraintRef): String {
  if cr.args.count == 0 {
    pathStr(cr.head)
  } else {
    pathStr(cr.head) + "[" + typeArgsStr(cr.args) + "]"
  }
}

pub func whereBoundStr(wb: in WhereBound): String {
  val parts: List[String] = newList()
  var i = 0
  while i < wb.constraints.count {
    parts.add(constraintRefStr(wb.constraints[i]))
    i = i + 1
  }
  wb.name + ": " + joinStrings(parts, " + ")
}

pub func whereClauseStr(wc: in Option[WhereClause]): String {
  match wc {
    case None -> ""
    case Some(w) -> {
      val parts: List[String] = newList()
      var i = 0
      while i < w.bounds.count {
        parts.add(whereBoundStr(w.bounds[i]))
        i = i + 1
      }
      "where " + joinStrings(parts, ", ")
    }
  }
}

pub func paramStr(p: in Param): String {
  // A bare param (`x: T`, no mode keyword) is sugar for `in`; the parser
  // records that via `modeExplicit = false` so we don't synthesise an
  // `in` the author never wrote.  `out`/`inout` are always explicit.
  val modeStr = if not p.modeExplicit {
    ""
  } else {
    match p.mode {
      case PMIn -> "in "
      // The Lyric keyword is `out`; the original `out` → `acc` rename
      // (D-progress-131 reserved-keyword cleanup) accidentally rewrote
      // this display string.  Drive the output off the source spelling
      // instead.
      case PMOut -> "out "
      case PMInout -> "inout "
    }
  }
  val defStr = match p.dflt { case None -> ""; case Some(d) -> " = " + exprInline(0, d) }
  // Leading param annotations (`@body req: T`) render inline before the name.
  var annPrefix = ""
  var ai = 0
  while ai < p.annotations.count {
    annPrefix = annPrefix + annotationStr(p.annotations[ai]) + " "
    ai = ai + 1
  }
  annPrefix + p.name + ": " + modeStr + typeStr(p.ty) + defStr
}

pub func paramsStr(ps: in List[Param]): String {
  if ps.count == 0 {
    return ""
  }
  var s = paramStr(ps[0])
  var i = 1
  while i < ps.count {
    s = s + ", " + paramStr(ps[i])
    i = i + 1
  }
  s
}

/// Width-driven multi-line parameter-list rendering.  Returns a `Doc`
/// that's either a single line "p1, p2, …, pN" (no trailing comma) or
/// a multi-line list with one parameter per line and a trailing comma
/// after every entry (Black-style "magic trailing comma" — keeps git
/// diffs tight when adding a new parameter).  Caller is responsible
/// for the surrounding `(` / `)` punctuation.
///
/// The `col` argument is the source column where the FIRST parameter
/// starts (i.e. just after the `(`).  When the inline rendering plus
/// any caller-supplied suffix length (e.g. `") -> Foo"`) overruns the
/// 120-char budget at that column, the multi-line form fires.  The
/// caller telegraphs `suffixLen` via the budget-check helper
/// `paramsFitInline`; here we just assume a 0-length suffix and let
/// the caller make the final decision when it knows what comes after
/// the closing paren.
pub func paramsAtCol(col: in Int, ctx: inout FmtCtx, ps: in List[Param]): List[String] {
  if ps.count == 0 {
    return singleLineDoc("")
  }
  val inline = paramsStr(ps)
  // Budget peek + cursor-relative trivia peek.  `lo = 0` so we catch
  // unpopped trivia anywhere up to the last param's end — including
  // comments between `(` and the FIRST param, which are in the first
  // param's leading trivia (offset < `ps[0].span.startPos.offset`).
  // Caller's `paramsFitInline` does the precise budget check.
  val lastEnd = ps[ps.count - 1].span.endPos.offset
  val triviaInside = hasTriviaInRange(ctx, 0, lastEnd)
  if not triviaInside and col + inline.length <= maxWidth() {
    return singleLineDoc(inline)
  }
  // Multi-line: each param on its own line, trailing comma.
  val acc: List[String] = newList()
  var i = 0
  while i < ps.count {
    val p = ps[i]
    appendTriviaInto(acc, ctx, p.span.startPos.offset, false)
    acc.add(paramStr(p) + ",")
    i = i + 1
  }
  acc
}

/// Companion budget check for callers who know the suffix length
/// (typically `") <retStr>"` for a function decl signature).  Returns
/// `true` when the params CAN be rendered inline given the suffix
/// budget; `false` forces the multi-line path.
@pure
pub func paramsFitInline(col: in Int, ps: in List[Param], suffixLen: in Int): Bool {
  if ps.count == 0 {
    return true
  }
  val inline = paramsStr(ps)
  col + inline.length + suffixLen <= maxWidth()
}

pub func contractStr(cc: in ContractClause): String {
  match cc {
    case CCRequires(ex, _) -> "requires: " + exprInline(0, ex)
    case CCEnsures(ex, _) -> "ensures: " + exprInline(0, ex)
    case CCWhen(ex, _) -> "when: " + exprInline(0, ex)
    case CCDecreases(ex, _) -> "decreases: " + exprInline(0, ex)
    case CCRaises(tys, _) -> "raises: " + typesStr(tys)
  }
}

/// Width-driven multi-line variant of `contractStr`.  `col` is the
/// output column where the contract line will START — i.e. the
/// caller's outer indent (e.g. the function decl indents contracts by
/// 2, so `col = 2`).  The returned `Doc` carries no leading indent;
/// the caller wraps it with `indentDoc` as usual.
pub func contractDoc(col: in Int, ctx: inout FmtCtx, cc: in ContractClause): List[String] {
  match cc {
    case CCRequires(ex, _) -> contractWithBody("requires: ", col, ctx, ex)
    case CCEnsures(ex, _) -> contractWithBody("ensures: ", col, ctx, ex)
    case CCWhen(ex, _) -> contractWithBody("when: ", col, ctx, ex)
    case CCDecreases(ex, _) -> contractWithBody("decreases: ", col, ctx, ex)
    case CCRaises(tys, _) -> singleLineDoc("raises: " + typesStr(tys))
  }
}

func contractWithBody(prefix: in String, col: in Int, ctx: inout FmtCtx, ex: in Expr): List[String] {
  prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, ex))
}

pub func annotationValueStr(av: in AnnotationValue): String {
  match av {
    case AVInt(v, _) -> longToStr(v)
    case AVString(s, _) -> "\"" + escapeStr(s) + "\""
    case AVBool(b, _) -> if b { "true" } else { "false" }
    case AVIdent(i, _) -> i
  }
}

pub func annotationArgStr(aa: in AnnotationArg): String {
  match aa {
    case AAName(n, v, _) -> n + " = " + annotationValueStr(v)
    case ABare(n, _) -> n
    case ALiteral(v, _) -> annotationValueStr(v)
    case AACall(n, inner, _) -> {
      val parts: List[String] = newList()
      for x in inner {
        parts.add(annotationArgStr(x))
      }
      n + "(" + joinStrings(parts, ", ") + ")"
    }
  }
}

pub func annotationStr(a: in Annotation): String {
  if a.args.count == 0 {
    "@" + pathStr(a.name)
  } else {
    val parts: List[String] = newList()
    var i = 0
    while i < a.args.count {
      parts.add(annotationArgStr(a.args[i]))
      i = i + 1
    }
    "@" + pathStr(a.name) + "(" + joinStrings(parts, ", ") + ")"
  }
}

pub func annotationLines(anns: in List[Annotation]): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < anns.count {
    acc.add(annotationStr(anns[i]))
    i = i + 1
  }
  acc
}

/// Renders annotations that the grammar places AFTER a declaration's
/// name/generics/where-clause instead of before it (e.g.
/// `OpaqueTypeDecl`'s `[Annotation...]` between `[WhereClause]` and the
/// body, as in `opaque type User @projectable { ... }`) as a
/// space-prefixed suffix for the header line, rather than as their own
/// leading lines — which would silently relocate them to BEFORE the
/// declaration keyword on reformat (#2280).
pub func annotationsInlineSuffix(anns: in List[Annotation]): String {
  var s = ""
  var i = 0
  while i < anns.count {
    s = s + " " + annotationStr(anns[i])
    i = i + 1
  }
  s
}

// ─────────────────────────────────────────────────────────────────────────────
// §7a. Width-driven pretty-printer infrastructure (Phase 5 §M5.3 stage 9,
// D-progress-145).
//
// The canonical line-width budget for `lyric fmt` is `MAX_WIDTH` characters.
// `exprAtCol(col, ctx, e)` returns a `Doc` (`List[String]`) for an expression
// rendered starting at source column `col`.  The decision tree is:
//
//   1. Compute the inline rendering via `exprInline`.
//   2. If `col + len(inline) <= MAX_WIDTH`, return the single-line `Doc`.
//   3. Otherwise dispatch on `ExprKind` to a per-construct multi-line layout
//      that recurses through `exprAtCol` for sub-expressions.
//
// Per-construct multi-line layouts use Black-style "magic trailing comma"
// placement: opener on the first line, items one-per-line indented by 2,
// closer on its own line at the original indent.  Operators in binary
// chains end the lhs line and the rhs starts a new indented line — keeps
// the operator visually attached to its left operand.
//
// The returned `Doc`'s first line carries no leading indent; subsequent
// lines carry indent relative to the expression's own first column (`col`).
// Outer callers (`indentDoc`, `blockLines`) add their own outer indent.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub func maxWidth(): Int {
  120
}

/// Length of a `Doc`'s first line.  Used by callers that want to know how
/// far the cursor will have moved after printing.
@pure
pub func firstLineLen(doc: in List[String]): Int {
  if doc.count == 0 {
    0
  } else {
    doc[0].length
  }
}

/// Length of a `Doc`'s last line.  Same use case as `firstLineLen` but at
/// the end of a multi-line construct.
@pure
pub func lastLineLen(doc: in List[String]): Int {
  if doc.count == 0 {
    0
  } else {
    doc[doc.count - 1].length
  }
}

/// True when the inline rendering of `e` fits within the remaining
/// width budget at column `col`.  Comments inside the expression's
/// source span force `false` so the multi-line layout can weave them in.
pub func exprFitsInline(col: in Int, ctx: in FmtCtx, e: in Expr, inline: in String): Bool {
  if col + inline.length > maxWidth() {
    return false
  }
  if hasTriviaInRange(ctx, e.span.startPos.offset, e.span.endPos.offset) {
    return false
  }
  true
}

/// True when any harvested-trivia item (comment OR blank-line marker)
/// has an offset in `[lo, hi)`.  Doesn't consume — pure peek.
@pure
pub func hasTriviaInRange(ctx: in FmtCtx, lo: in Int, hi: in Int): Bool {
  var i = ctx.cursor
  while i < ctx.items.count {
    val o = harvestedItemOffset(ctx.items[i])
    if o >= hi {
      return false
    }
    if o >= lo {
      return true
    }
    i = i + 1
  }
  false
}

@pure
func harvestedItemOffset(h: in HarvestedItem): Int {
  match h {
    case HiComment(_, o, _, _) -> o
    case HiBlank(o) -> o
  }
}

/// True when `s` is a statement the parser wraps in a single-statement
/// `EBlock` / `EOBBlock` to use it where an expression is expected (see
/// parser_exprs.l: the `return` / `throw` / `try` / `break` / `continue`
/// keyword-as-expression forms, and an assignment as a match-arm body,
/// `case p -> x = v`, #9390).  Rendering such a wrapper as `{ <stmt> }`
/// would inject braces the author never wrote (the loss guard refuses the
/// file, #10424) and collapse a multi-statement `try` body onto one line;
/// instead we unwrap and render the bare statement.
@pure
func isBraceOptionalStmt(s: in Statement): Bool {
  match s.kind {
    case STry(_, _, _) -> true
    case SThrow(_) -> true
    case SBreak(_) -> true
    case SContinue(_) -> true
    case SReturn(_) -> true
    case SAssign(_, _, _) -> true
    case _ -> false
  }
}

/// True when `b` is a parser-synthesised wrapper around a single such
/// statement *and the source wrote no braces*.  The parser gives such a
/// wrapper the bare statement's span (parser_exprs.l), whereas an
/// author-written `{ return e }` block's span starts at the `{` before the
/// statement.  Comparing the two start offsets distinguishes `return e`
/// (unwrap) from `{ return e }` (keep the braces) even though both share
/// the `Block`-of-one-statement shape.
@pure
func isBareStatementBlock(b: in Block): Bool {
  b.statements.count == 1 and isBraceOptionalStmt(b.statements[0]) and
    b.span.startPos.offset == b.statements[0].span.startPos.offset
}

/// Multi-line rendering of an `EBlock` expression.  A bare-statement
/// wrapper is unwrapped to the statement (round-tripping
/// `return try { … } catch { … }`); any other block renders as a normal
/// brace-delimited multi-line block.
func blockExprDoc(ctx: inout FmtCtx, b: in Block): List[String] {
  if isBareStatementBlock(b) {
    return stmtLines(b.statements[0], ctx)
  }
  concatDoc3(singleLineDoc("{"), indentDoc(2, blockLines(b, ctx)), singleLineDoc("}"))
}

/// Inline rendering of an `EBlock`: unwrap a bare-statement wrapper to
/// its bare form, mirroring `blockExprDoc`.
func blockExprInline(b: in Block): String {
  if isBareStatementBlock(b) {
    return stmtInline(b.statements[0])
  }
  "{ " + blockInline(b) + " }"
}

/// Width-driven multi-line entry point.  Always returns a non-empty
/// `Doc`; the first line never has leading whitespace (the caller
/// owns the outer indent).
pub func exprAtCol(col: in Int, ctx: inout FmtCtx, e: in Expr): List[String] {
  // A block with several statements has no faithful one-line form
  // (`blockInline` would fuse them with `; ` separators the source never
  // had), and a `try` is always a multi-line construct.  Route those to
  // the multi-line block printer before the width-driven inline attempt;
  // single-statement non-`try` blocks may still inline below.
  match e.kind {
    case EBlock(b) -> {
      val single = b.statements.count == 1
      val isTry = single and (match b.statements[0].kind { case STry(_, _, _) -> true; case _ -> false })
      if (not single) or isTry {
        return blockExprDoc(ctx, b)
      }
    }
    case _ -> {
    }
  }
  val inline = exprInline(0, e)
  if exprFitsInline(col, ctx, e, inline) {
    return singleLineDoc(inline)
  }
  // Doesn't fit (or has trivia inside).  Switch on `ExprKind` and pick
  // a multi-line layout per construct.  Constructs without a multi-line
  // shape (literals, paths, prefix ops over fitting operands) fall back
  // to the inline rendering even if it exceeds the budget.
  match e.kind {
    case ECall(fn, args) -> exprCallMulti(col, ctx, fn, args, e.span.endPos.offset - 1)
    case EBinop(op, lhs, rhs) -> exprBinopMulti(col, ctx, op, lhs, rhs)
    case EList(elems) -> exprListMulti(col, ctx, elems, "[", "]", e.span.endPos.offset - 1)
    case ETuple(elems) -> exprListMulti(col, ctx, elems, "(", ")", e.span.endPos.offset - 1)
    case EParen(inner) -> exprParenMulti(col, ctx, inner)
    case ELambda(ps, body) -> exprLambdaMulti(col, ctx, e.span.startPos.offset, ps, body)
    case EForall(bs, w, body, form) -> exprQuantMulti(col, ctx, "forall", bs, w, body, form)
    case EExists(bs, w, body, form) -> exprQuantMulti(col, ctx, "exists", bs, w, body, form)
    // When an if-expression (brace form) or match-expression is too wide to
    // fit inline, convert to the brace layout the statement-level formatters
    // already produce.  The `then` form (`if cond then e`) has no brace
    // layout, so it falls through to inline (which may overflow).
    case EIf(cond, thn, els, thenForm) -> {
      if thenForm {
        // A `then`-form if (`if c then x else y`) has no brace layout, so
        // it normally renders inline.  When the source carried a comment
        // BETWEEN the then-arm and the `else` (e.g. `then 3  // note`),
        // the flat inline rendering would cram that comment and any
        // trailing else-arm comment onto one line, merging two `//`
        // comments into one on re-lex.  Detect internal trivia and split
        // the arms across lines so each end-of-line comment survives as a
        // distinct comment.
        if hasTriviaInRange(ctx, e.span.startPos.offset, e.span.endPos.offset) {
          ifThenFormDoc(ctx, cond, thn, els)
        } else {
          singleLineDoc(inline)
        }
      } else {
        ifBlockLines(cond, thn, els, ctx)
      }
    }
    case EMatch(scrut, arms) -> matchLines(col, scrut, arms, e.span.endPos.offset, ctx)
    case EBlock(b) -> blockExprDoc(ctx, b)
    case _ -> singleLineDoc(inline)
  }
}

/// `ECall` multi-line layout:
///
///     fn(
///       arg1,
///       arg2,
///       ...,
///     )
///
/// `fn` is rendered inline (calls render their head as a path / member
/// access / nested call; nested-call argument lists handle their own
/// breaking).  Each argument recursively uses `exprAtCol(col + 2, …)`
/// — the +2 reflects the per-argument indent.
func exprCallMulti(
  col: in Int, ctx: inout FmtCtx, fn: in Expr, args: in List[CallArg], closeOffset: in Int
): List[String] {
  val fnStr = exprInline(0, fn)
  val acc: List[String] = newList()
  if args.count == 0 {
    // Empty call still inline.
    return singleLineDoc(fnStr + "()")
  }
  acc.add(fnStr + "(")
  val argCol = col + 2
  var i = 0
  while i < args.count {
    val isLast = i + 1 >= args.count
    val tail = if isLast { "" } else { "," }
    // Comments and intentional blank lines that precede this arg in
    // the source.  Pop at the arg's start offset so they land between
    // the previous arg and this one — same trivia-anchoring shape
    // used at every other structural boundary in the formatter.
    appendIndentedTriviaInto(acc, ctx, callArgStartOffset(args[i]))
    val argDoc = callArgAtCol(argCol, ctx, args[i])
    var j = 0
    while j < argDoc.count {
      val isLastLine = j + 1 >= argDoc.count
      val line = argDoc[j]
      if isLastLine and not isLast {
        acc.add("  " + line + tail)
      } else if isLastLine and isLast {
        acc.add("  " + line)
      } else {
        acc.add("  " + line)
      }
      j = j + 1
    }
    i = i + 1
  }
  appendIndentedTriviaInto(acc, ctx, closeOffset)
  acc.add(")")
  acc
}

/// Pop the trivia before `hi` into `acc` as the lines of a bracketed list's
/// body: a comment that sat on the same source line as the previous element
/// stays on that element's line, any other comment is its own line indented
/// one level, and a blank line stays blank.
func appendIndentedTriviaInto(acc: in List[String], ctx: inout FmtCtx, hi: in Int): Unit {
  val start = acc.count
  appendTriviaInto(acc, ctx, hi, false)
  var k = start
  while k < acc.count {
    if acc[k] != "" {
      acc[k] = "  " + acc[k]
    }
    k = k + 1
  }
}

@pure
func callArgStartOffset(ca: in CallArg): Int {
  match ca {
    case CANamed(_, v, sp) -> sp.startPos.offset
    case CAPositional(e) -> e.span.startPos.offset
  }
}

func callArgAtCol(col: in Int, ctx: inout FmtCtx, ca: in CallArg): List[String] {
  match ca {
    case CANamed(n, v, _) -> {
      val prefix = n + " = "
      val inner = exprAtCol(col + prefix.length, ctx, v)
      val acc: List[String] = newList()
      if inner.count == 0 {
        acc.add(prefix)
      } else {
        acc.add(prefix + inner[0])
        var j = 1
        while j < inner.count {
          acc.add(inner[j])
          j = j + 1
        }
      }
      acc
    }
    case CAPositional(e) -> exprAtCol(col, ctx, e)
  }
}

/// `EBinop` multi-line layout — operator at end of LHS line, RHS on
/// its own indented line:
///
///     lhs op
///       rhs
///
/// Chained applications (left-associative) flatten naturally because
/// the lhs of an outer `BinopMulti` is itself a binary op rendered
/// recursively.
func exprBinopMulti(col: in Int, ctx: inout FmtCtx, op: in BinOp, lhs: in Expr, rhs: in Expr): List[String] {
  val prec = binPrec(op)
  // Render LHS at the same precedence so paren rules match `exprInline`.
  val lhsDoc = exprAtCol(col, ctx, lhs)
  val rhsPrec = match op { case BImplies -> prec; case BCoalesce -> prec; case _ -> prec + 1 }
  val opStr = " " + binStr(op)
  val acc: List[String] = newList()
  // LHS lines: copy verbatim except append op to the last line.
  var i = 0
  while i < lhsDoc.count {
    val isLast = i + 1 >= lhsDoc.count
    if isLast {
      acc.add(lhsDoc[i] + opStr)
    } else {
      acc.add(lhsDoc[i])
    }
    i = i + 1
  }
  // Trivia between LHS and RHS, anchored at the RHS's source start: woven
  // between the two operand renderings, or they would escape to the next
  // outer structural boundary.  A comment that followed the operator on its
  // source line stays on the operator's line.
  appendIndentedTriviaInto(acc, ctx, rhs.span.startPos.offset)
  val rhsDoc = exprAtCol(col + 2, ctx, rhs)
  // RHS lines: indent every line by 2 (relative to col).
  i = 0
  while i < rhsDoc.count {
    acc.add("  " + rhsDoc[i])
    i = i + 1
  }
  // Precedence-driven outer paren is left to the caller — the inline
  // path's `exprInline` handles it; for the multi-line path, an outer
  // construct that needs paren-wrapping calls `exprParenMulti` itself.
  acc
}

/// `EList` / `ETuple` multi-line layout — same shape as a call:
///
///     [
///       elem1,
///       elem2,
///     ]
func exprListMulti(
  col: in Int,
  ctx: inout FmtCtx,
  elems: in List[Expr],
  opener: in String,
  closer: in String,
  closeOffset: in Int,
): List[String] {
  val acc: List[String] = newList()
  if elems.count == 0 {
    return singleLineDoc(opener + closer)
  }
  acc.add(opener)
  val elemCol = col + 2
  var i = 0
  while i < elems.count {
    val isLast = i + 1 >= elems.count
    val tail = if isLast { "" } else { "," }
    // Comments / intentional blank lines that sit before this element
    // in the source.  Same per-arg pattern used in `exprCallMulti` —
    // anchors the trivia between the previous element and this one
    // instead of letting it escape to the next outer boundary.
    appendIndentedTriviaInto(acc, ctx, elems[i].span.startPos.offset)
    val elemDoc = exprAtCol(elemCol, ctx, elems[i])
    var j = 0
    while j < elemDoc.count {
      val isLastLine = j + 1 >= elemDoc.count
      val line = elemDoc[j]
      if isLastLine {
        acc.add("  " + line + tail)
      } else {
        acc.add("  " + line)
      }
      j = j + 1
    }
    i = i + 1
  }
  appendIndentedTriviaInto(acc, ctx, closeOffset)
  acc.add(closer)
  acc
}

/// `EParen` multi-line: just unwrap one layer and let the inner
/// expression decide.  Black-style elision of redundant parens around
/// already-multi-line content.
func exprParenMulti(col: in Int, ctx: inout FmtCtx, inner: in Expr): List[String] {
  val innerDoc = exprAtCol(col + 1, ctx, inner)
  if innerDoc.count <= 1 {
    return singleLineDoc("(" + (if innerDoc.count == 0 { "" } else { innerDoc[0] }) + ")")
  }
  val acc: List[String] = newList()
  acc.add("(")
  var i = 0
  while i < innerDoc.count {
    acc.add("  " + innerDoc[i])
    i = i + 1
  }
  acc.add(")")
  acc
}

/// Detects the paren-arrow expression-bodied lambda spelling
/// (`(params) -> expr`, no `{ }`).  `parseArrowLambdaTail` wraps a bare
/// expression body in a synthetic single-statement `Block` whose span is
/// exactly the expression's own span (no surrounding braces); a real
/// `{ … }` block body is always produced by `parseBlock`, whose span
/// starts at the `{` token and therefore strictly precedes its first
/// statement. That span equality reliably distinguishes the two
/// AST-identical spellings without adding a field to `ELambda` (which
/// would ripple through every one of its ~40 match sites across both
/// backends).  Rendering a paren-arrow lambda back in brace form changes
/// its code-token sequence (`(`/`)` vs `{`/`}`), which
/// `formatSourceChecked`'s loss-check correctly refuses — see #6869.
func lambdaBodyIsBareExpr(body: in Block): Option[Expr] {
  if body.statements.count != 1 {
    return None
  }
  match body.statements[0].kind {
    case SExpr(e) -> {
      if e.span.startPos.offset == body.span.startPos.offset and e.span.endPos.offset == body.span.endPos.offset {
        Some(value = e)
      } else {
        None
      }
    }
    case _ -> None
  }
}

/// Detects the paren-arrow lambda whose body is an explicit braced block
/// (`(params) -> { ... }`, #7151).  `parseArrowLambdaTail` builds it from
/// `parseBlock`, so it is AST-identical to the brace form `{ params -> ... }`
/// except for spans: a brace-form lambda's body block starts at the lambda's
/// own opening `{` (the two spans coincide), whereas here the lambda starts
/// at `(` and the block's `{` comes strictly later.  `lambdaStart` is the
/// lambda expression's own start offset; callers rule out the bare-expression
/// spelling first with `lambdaBodyIsBareExpr`.
@pure
func lambdaIsParenBlock(lambdaStart: in Int, body: in Block): Bool {
  body.span.startPos.offset > lambdaStart
}

/// `ELambda` multi-line layout:
///
///     { param1, param2 ->
///       stmt1
///       stmt2
///     }
///
/// The lambda body is a `Block`, so `blockLines` (already trivia-aware)
/// handles per-statement comments and blank-line preservation inside.
/// Zero-param lambdas keep the `->` arrow to distinguish from a block expression:
///
///     { ->
///       stmt
///     }
///
/// A paren-arrow expression-bodied lambda (`(params) -> expr`, see
/// `lambdaBodyIsBareExpr`) has no brace pair to break onto its own line,
/// so it gets its own layout in `exprArrowLambdaMulti` instead.
func exprLambdaMulti(
  col: in Int, ctx: inout FmtCtx, lambdaStart: in Int, ps: in List[LambdaParam], body: in Block
): List[String] {
  match lambdaBodyIsBareExpr(body) {
    case Some(e) -> return exprArrowLambdaMulti(col, ctx, ps, e)
    case None -> {
    }
  }
  val opener = if lambdaIsParenBlock(lambdaStart, body) {
    "(" + lambdaParamsStr(ps) + ") -> {"
  } else if ps.count == 0 {
    "{ ->"
  } else {
    "{ " + braceLambdaHead(ps) + " ->"
  }
  val acc: List[String] = newList()
  acc.add(opener)
  val bd = indentDoc(2, blockLines(body, ctx))
  var i = 0
  while i < bd.count {
    acc.add(bd[i])
    i = i + 1
  }
  acc.add("}")
  acc
}

/// Multi-line layout for a paren-arrow expression-bodied lambda
/// (`(params) -> expr`) whose inline form overflows the width budget:
/// the `(params) ->` opener stays on its own line and the body
/// expression is indented beneath it, mirroring `exprQuantMulti`'s
/// where-guard/body split. Never introduces a brace pair — see
/// `lambdaBodyIsBareExpr` for why that would be lossy.
func exprArrowLambdaMulti(col: in Int, ctx: inout FmtCtx, ps: in List[LambdaParam], body: in Expr): List[String] {
  val opener = "(" + lambdaParamsStr(ps) + ") ->"
  val acc: List[String] = newList()
  acc.add(opener)
  val bd = indentDoc(2, exprAtCol(col + 2, ctx, body))
  var i = 0
  while i < bd.count {
    acc.add(bd[i])
    i = i + 1
  }
  acc
}

/// A brace lambda's parameter list as it was spelled: parenthesised
/// (`(a: T, b: U)`) or bare (`a: T, b: U`).  Rewriting one spelling as the
/// other changes the code-token sequence, which the loss-check refuses.
@pure
func braceLambdaHead(ps: in List[LambdaParam]): String {
  if ps.count > 0 and ps[0].parenthesized {
    "(" + lambdaParamsStr(ps) + ")"
  } else {
    lambdaParamsStr(ps)
  }
}

@pure
func lambdaParamsStr(ps: in List[LambdaParam]): String {
  val parts: List[String] = newList()
  var i = 0
  while i < ps.count {
    val lp = ps[i]
    match lp.ty {
      case Some(t) -> parts.add(lp.name + ": " + typeStr(t))
      case None -> parts.add(lp.name)
    }
    i = i + 1
  }
  joinStrings(parts, ", ")
}

/// Shared multi-line layout for `EForall` / `EExists`.  The body keeps the
/// form it was written in (#8305): a braced body is laid out as
///
///     forall (a: Int, b: Int) where guard {
///       body
///     }
///
/// a bare body goes on the lines below the binders, and an `implies` body
/// on the lines below them after `implies`:
///
///     forall (a: Int, b: Int) where guard
///       implies body
///
/// When the binders + where-guard line itself overruns budget the
/// multi-line break still puts the body on a separate line — that's
/// the highest-leverage break, since contracts with quantifiers
/// usually have long bodies.  Threading multi-line layouts through
/// the binder tuple and the where-guard expression as well is a
/// follow-up; for now they render inline.
func exprQuantMulti(
  col: in Int,
  ctx: inout FmtCtx,
  kw: in String,
  bs: in List[PropertyBinder],
  w: in Option[Expr],
  body: in Expr,
  form: in QuantBodyForm,
): List[String] {
  val head = quantifierHead(kw, bs, w)
  val acc: List[String] = newList()
  match body.kind {
    // When the body was parsed as `{ … }` the parser wraps it in EBlock.
    // Render the block contents directly to avoid double braces.
    case EBlock(b) -> {
      acc.add(head + braceOpener(form))
      appendLines(acc, indentDoc(2, blockLines(b, ctx)))
      acc.add("}")
    }
    case _ -> {
      // Comments between the binders (or `where` guard) and the body, an
      // `implies` included, go on their own lines above the body; left in
      // the context they would escape to the enclosing function (#8305).
      val lead = indentDoc(2, popTriviaBefore(ctx, body.span.startPos.offset))
      match quantBodyLayout(w, body, form) {
        case QBodyImplies -> {
          acc.add(head)
          appendLines(acc, lead)
          appendLines(acc, indentDoc(2, prependPrefix("implies ", exprAtCol(col + 2 + 8, ctx, body))))
        }
        case QBodyBare -> {
          acc.add(head)
          appendLines(acc, lead)
          appendLines(acc, indentDoc(2, exprAtCol(col + 2, ctx, body)))
        }
        case QBodyBraced -> {
          acc.add(head + " {")
          appendLines(acc, lead)
          appendLines(acc, indentDoc(2, exprAtCol(col + 2, ctx, body)))
          acc.add("}")
        }
      }
    }
  }
  acc
}

/// What opens a block body after the quantifier's head: ` {`, or
/// ` implies {` for a block written after `implies` (#8322).
func braceOpener(form: in QuantBodyForm): String {
  match form {
    case QBodyImplies -> " implies {"
    case _ -> " {"
  }
}

func appendLines(acc: List[String], lines: in List[String]): Unit {
  var j = 0
  while j < lines.count {
    acc.add(lines[j])
    j = j + 1
  }
}

/// `forall (a: Int, b: Int)` plus ` where guard` when there is one.
func quantifierHead(kw: in String, bs: in List[PropertyBinder], w: in Option[Expr]): String {
  val parts: List[String] = newList()
  var i = 0
  while i < bs.count {
    parts.add(bs[i].name + ": " + typeStr(bs[i].ty))
    i = i + 1
  }
  val whereStr = match w { case Some(we) -> " where " + exprInline(0, we); case None -> "" }
  kw + " (" + joinStrings(parts, ", ") + ")" + whereStr
}

/// The form a non-block quantifier body is printed in.  It is the form it
/// was written in, except that a bare body is braced when, written bare, it
/// would not parse back as the body: one that opens with `{` or `implies`
/// (it would read as the other forms), or, after a `where` guard, one whose
/// first token could continue the guard (`-`, `(`, `[`, `.`, an infix
/// operator word).  A body the parser read bare never has such a start,
/// since the parser would have read it the other way; only a body a
/// compiler pass rewrote can, and braces keep it the body.
func quantBodyLayout(w: in Option[Expr], body: in Expr, form: in QuantBodyForm): QuantBodyForm {
  match form {
    case QBodyBare -> if bareQuantBodyParsesBack(w, exprInline(0, body)) { QBodyBare } else { QBodyBraced }
    case QBodyImplies -> QBodyImplies
    case QBodyBraced -> QBodyBraced
  }
}

func bareQuantBodyParsesBack(w: in Option[Expr], bodyStr: in String): Bool {
  if bodyStr.length == 0 {
    return false
  }
  val first = Str.charAtOrReplacement(bodyStr, 0)
  if first == '{' {
    return false
  }
  val word = leadingWord(bodyStr)
  if word == "implies" {
    return false
  }
  match w {
    case None -> true
    case Some(_) -> {
      val startsWord = Ch.isLetter(first) or first == '_' or Ch.isDigit(first)
      val startsLiteral = first == '"' or first == '\''
      if startsLiteral {
        true
      } else if not startsWord {
        false
      } else {
        not (word == "and" or word == "or" or word == "xor" or word == "is" or word == "as" or word == "in")
      }
    }
  }
}

/// The identifier-like run at the start of `s` (letters, digits, `_`).
func leadingWord(s: in String): String {
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    if not (Ch.isLetter(c) or Ch.isDigit(c) or c == '_') {
      return Str.substring(s, 0, i)
    }
    i = i + 1
  }
  s
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. Inline expression printer.  `minPrec` is the minimum precedence the
// caller is willing to accept without wrapping in parens.
// ─────────────────────────────────────────────────────────────────────────────
pub func exprInline(minPrec: in Int, e: in Expr): String {
  match e.kind {
    case ELiteral(l) -> litStr(l)
    case EInterpolated(segs) -> interpolatedStr(segs)
    case EPath(mp) -> pathStr(mp)
    case EParen(inner) -> "(" + exprInline(0, inner) + ")"
    case ETuple(exprs) -> "(" + exprsStr(exprs) + ")"
    case EList(exprs) -> "[" + exprsStr(exprs) + "]"
    case EIf(cond, thn, els, thenForm) -> ifInlineStr(cond, thn, els, thenForm)
    case EMatch(scrut, arms) -> matchInlineStr(scrut, arms)
    case EAwait(inner) -> "await " + exprInline(0, inner)
    case EYield(inner) -> "yield " + exprInline(0, inner)
    case ESpawn(inner) -> "spawn " + exprInline(0, inner)
    case ETry(inner) -> "try " + exprInline(0, inner)
    case EOld(inner) -> "old(" + exprInline(0, inner) + ")"
    case EForall(bs, w, body, form) -> quantifierStr("forall", bs, w, body, form)
    case EExists(bs, w, body, form) -> quantifierStr("exists", bs, w, body, form)
    case ESelf -> "self"
    case EResult -> "result"
    case ELambda(ps, body) -> lambdaInlineStr(e.span.startPos.offset, ps, body)
    case ECall(fn, args) -> exprInline(0, fn) + "(" + callArgsStr(args) + ")"
    case ETypeApp(fn, args) -> exprInline(0, fn) + "[" + typeArgsStr(args) + "]"
    case EIndex(recv, idx) -> exprInline(0, recv) + "[" + exprsStr(idx) + "]"
    case EMember(recv, name) -> exprInline(0, recv) + "." + name
    case EPropagate(inner) -> exprInline(0, inner) + "?"
    case EPrefix(op, inner) -> prefixStr(op) + exprInline(0, inner)
    case EBinop(op, lhs, rhs) -> binopInlineStr(minPrec, op, lhs, rhs)
    case ERange(rb) -> rangeBoundStr(rb)
    case EAssign(t, op, v) -> exprInline(0, t) + " " + assignStr(op) + " " + exprInline(0, v)
    case EBlock(b) -> blockExprInline(b)
    case EUnsafe(b) -> "unsafe { " + blockInline(b) + " }"
    case EError -> "<error>"
  }
}

func interpolatedStr(segs: in List[InterpolatedSegment]): String {
  var acc = ""
  var i = 0
  while i < segs.count {
    match segs[i] {
      case ISText(text, _) -> {
        acc = acc + escapeStr(text)
      }
      case ISExpr(e) -> {
        acc = acc + "\${" + exprInline(0, e) + "}"
      }
    }
    i = i + 1
  }
  "\"" + acc + "\""
}

func ifInlineStr(cond: in Expr, thn: in ExprOrBlock, els: in Option[ExprOrBlock], thenForm: in Bool): String {
  val condStr = exprInline(0, cond)
  val thenStr = eobInline(thn)
  val elseStr = match els { case Some(eb) -> " else " + eobInline(eb); case None -> "" }
  if thenForm {
    "if " + condStr + " then " + thenStr + elseStr
  } else {
    "if " + condStr + " " + thenStr + elseStr
  }
}

func matchInlineStr(scrut: in Expr, arms: in List[MatchArm]): String {
  val parts: List[String] = newList()
  var i = 0
  while i < arms.count {
    val a = arms[i]
    val guard = match a.guard { case Some(g) -> " if " + exprInline(0, g); case None -> "" }
    parts.add("case " + patStr(a.pattern) + guard + " -> " + eobInline(a.body))
    i = i + 1
  }
  "match " + exprInline(0, scrut) + " { " + joinStrings(parts, "; ") + " }"
}

func quantifierStr(
  kw: in String, bs: in List[PropertyBinder], w: in Option[Expr], body: in Expr, form: in QuantBodyForm
): String {
  val head = quantifierHead(kw, bs, w)
  match body.kind {
    // When the body was parsed as `{ … }` the parser wraps it in EBlock.
    // Render the block contents directly to avoid double braces.
    case EBlock(b) -> head + braceOpener(form) + " " + blockInline(b) + " }"
    case _ -> {
      val bodyStr = exprInline(0, body)
      match quantBodyLayout(w, body, form) {
        case QBodyImplies -> head + " implies " + bodyStr
        case QBodyBare -> head + " " + bodyStr
        case QBodyBraced -> head + " { " + bodyStr + " }"
      }
    }
  }
}

func lambdaInlineStr(lambdaStart: in Int, ps: in List[LambdaParam], body: in Block): String {
  match lambdaBodyIsBareExpr(body) {
    case Some(e) -> return "(" + lambdaParamsStr(ps) + ") -> " + exprInline(0, e)
    case None -> {
    }
  }
  if lambdaIsParenBlock(lambdaStart, body) {
    return "(" + lambdaParamsStr(ps) + ") -> { " + blockInline(body) + " }"
  }
  if ps.count == 0 {
    "{ -> " + blockInline(body) + " }"
  } else {
    "{ " + braceLambdaHead(ps) + " -> " + blockInline(body) + " }"
  }
}

func binopInlineStr(minPrec: in Int, op: in BinOp, lhs: in Expr, rhs: in Expr): String {
  val prec = binPrec(op)
  val lhsStr = exprInline(prec, lhs)
  val rhsPrec = match op { case BImplies -> prec; case BCoalesce -> prec; case _ -> prec + 1 }
  val rhsStr = exprInline(rhsPrec, rhs)
  val s = lhsStr + " " + binStr(op) + " " + rhsStr
  if prec < minPrec {
    "(" + s + ")"
  } else {
    s
  }
}

func eobInline(eob: in ExprOrBlock): String {
  match eob {
    case EOBExpr(e) -> exprInline(0, e)
    case EOBBlock(b) -> blockExprInline(b)
  }
}

func blockInline(b: in Block): String {
  val parts: List[String] = newList()
  var i = 0
  while i < b.statements.count {
    parts.add(stmtInline(b.statements[i]))
    i = i + 1
  }
  joinStrings(parts, "; ")
}

pub func exprsStr(es: in List[Expr]): String {
  if es.count == 0 {
    return ""
  }
  var s = exprInline(0, es[0])
  var i = 1
  while i < es.count {
    s = s + ", " + exprInline(0, es[i])
    i = i + 1
  }
  s
}

func callArgStr(ca: in CallArg): String {
  match ca {
    case CANamed(n, v, _) -> n + " = " + exprInline(0, v)
    case CAPositional(e) -> exprInline(0, e)
  }
}

func callArgsStr(args: in List[CallArg]): String {
  if args.count == 0 {
    return ""
  }
  var s = callArgStr(args[0])
  var i = 1
  while i < args.count {
    s = s + ", " + callArgStr(args[i])
    i = i + 1
  }
  s
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. Inline statement printer.  Mirrors `stmtInline` in Fmt.fs.
// ─────────────────────────────────────────────────────────────────────────────
pub func stmtInline(s: in Statement): String {
  match s.kind {
    case SLocal(lb) -> localBindingStr(lb)
    case SAssign(t, op, v) -> exprInline(0, t) + " " + assignStr(op) + " " + exprInline(0, v)
    case SReturn(value) -> returnStr(value)
    case SBreak(label) -> labelKwStr("break", label)
    case SContinue(label) -> labelKwStr("continue", label)
    case SThrow(e) -> "throw " + exprInline(0, e)
    case STry(body, catches, finally_) -> tryInlineStr(body, catches, finally_)
    case SDefer(b) -> "defer { " + blockInline(b) + " }"
    case SScope(bindStr, body) -> scopeInlineStr(bindStr, body)
    case SFor(lbl, p, it, b) -> forInlineStr(lbl, p, it, b)
    case SWhile(lbl, c, b) -> whileInlineStr(lbl, c, b)
    case SLoop(lbl, b) -> loopInlineStr(lbl, b)
    case SInvariant(e) -> "invariant: " + exprInline(0, e)
    case SExpr(e) -> exprInline(0, e)
    case SRule(lhs, rhs) -> exprInline(0, lhs) + " -> " + exprInline(0, rhs)
    case SItem(item) -> itemInlineFallback(item)
  }
}

/// Width-driven multi-line variants for the statement constructs whose
/// payload is a single expression.  Each prepends the keyword/prefix to
/// the first line of the expression's `Doc` and emits subsequent lines
/// verbatim (the expression's `Doc` already carries its own indent
/// relative to the prefix's right edge).
pub func localBindingDoc(col: in Int, ctx: inout FmtCtx, lb: in LocalBinding): List[String] {
  match lb {
    case LBVal(p, ty, init) -> {
      val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
      val prefix = "val " + patStr(p) + tyStr + " = "
      prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, init))
    }
    case LBVar(name, ty, init) -> {
      val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
      match init {
        case Some(e) -> {
          val prefix = "var " + name + tyStr + " = "
          prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, e))
        }
        case None -> singleLineDoc("var " + name + tyStr)
      }
    }
    case LBLet(name, ty, init) -> {
      val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
      val prefix = "let " + name + tyStr + " = "
      prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, init))
    }
  }
}

pub func returnDoc(col: in Int, ctx: inout FmtCtx, value: in Option[Expr]): List[String] {
  match value {
    case Some(e) -> {
      val prefix = "return "
      prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, e))
    }
    case None -> singleLineDoc("return")
  }
}

pub func assignDoc(col: in Int, ctx: inout FmtCtx, target: in Expr, op: in AssignOp, value: in Expr): List[String] {
  val tgtInline = exprInline(0, target)
  val prefix = tgtInline + " " + assignStr(op) + " "
  prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, value))
}

pub func throwDoc(col: in Int, ctx: inout FmtCtx, e: in Expr): List[String] {
  val prefix = "throw "
  prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, e))
}

pub func bareExprDoc(col: in Int, ctx: inout FmtCtx, e: in Expr): List[String] {
  exprAtCol(col, ctx, e)
}

/// Concatenate `prefix` with the first line of `body`, leaving body's
/// subsequent lines untouched.  Used to attach a keyword (`val ` /
/// `return ` / `throw `) to a multi-line expression rendering.
@pure
func prependPrefix(prefix: in String, body: in List[String]): List[String] {
  val acc: List[String] = newList()
  if body.count == 0 {
    acc.add(prefix)
    return acc
  }
  acc.add(prefix + body[0])
  var i = 1
  while i < body.count {
    acc.add(body[i])
    i = i + 1
  }
  acc
}

func localBindingStr(lb: in LocalBinding): String {
  match lb {
    case LBVal(p, ty, init) -> {
      val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
      "val " + patStr(p) + tyStr + " = " + exprInline(0, init)
    }
    case LBVar(name, ty, init) -> {
      val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
      val initStr = match init { case Some(e) -> " = " + exprInline(0, e); case None -> "" }
      "var " + name + tyStr + initStr
    }
    case LBLet(name, ty, init) -> {
      val tyStr = match ty { case Some(t) -> ": " + typeStr(t); case None -> "" }
      "let " + name + tyStr + " = " + exprInline(0, init)
    }
  }
}

func returnStr(value: in Option[Expr]): String {
  match value {
    case Some(e) -> "return " + exprInline(0, e)
    case None -> "return"
  }
}

func labelKwStr(kw: in String, label: in Option[String]): String {
  match label {
    case Some(l) -> kw + " " + l
    case None -> kw
  }
}

func tryInlineStr(body: in Block, catches: in List[CatchClause], finally_: in Option[Block]): String {
  val parts: List[String] = newList()
  var i = 0
  while i < catches.count {
    val c = catches[i]
    val bindStr = match c.bindName { case Some(b) -> " as " + b; case None -> "" }
    parts.add("catch " + c.typeName + bindStr + " { " + blockInline(c.body) + " }")
    i = i + 1
  }
  val finStr = match finally_ { case None -> ""; case Some(fb) -> "finally { " + blockInline(fb) + " }" }
  val tail = if parts.count > 0 {
    " " + joinStrings(parts, " ") + (if finStr.length > 0 { " " + finStr } else { "" })
  } else if finStr.length > 0 {
    " " + finStr
  } else {
    ""
  }
  "try { " + blockInline(body) + " }" + tail
}

func scopeInlineStr(bindStr: in Option[String], body: in Block): String {
  val bs = match bindStr { case Some(n) -> " " + n; case None -> "" }
  "scope" + bs + " { " + blockInline(body) + " }"
}

// Loop invariants live in the source *header* — between the loop
// condition (`while`) or iterator (`for … in …`) and the opening brace —
// but the parser stores them as leading `SInvariant` statements at the
// top of the body (see `prependLoopInvariants` in the parser).  The
// formatter must re-emit them in the header: a bare `invariant:`
// statement inside a `{ }` block is not something the parser accepts
// (it produces a P0050 "expected an expression").  These two helpers
// peel the leading contiguous run of `SInvariant` statements off a loop
// body so the loop printers can place them back in the header.
func leadingInvariantExprs(b: in Block): List[Expr] {
  val acc: List[Expr] = newList()
  var i = 0
  var stop = false
  while i < b.statements.count and not stop {
    match b.statements[i].kind {
      case SInvariant(e) -> {
        acc.add(e)
        i = i + 1
      }
      case _ -> {
        stop = true
      }
    }
  }
  acc
}

func bodyWithoutLeadingInvariants(b: in Block): Block {
  val rest: List[Statement] = newList()
  var i = 0
  var stop = false
  while i < b.statements.count {
    if stop {
      rest.add(b.statements[i])
    } else {
      match b.statements[i].kind {
        case SInvariant(_) -> {
        }
        case _ -> {
          stop = true
          rest.add(b.statements[i])
        }
      }
    }
    i = i + 1
  }
  Block(statements = rest, span = b.span)
}

func invariantsInlineStr(invs: in List[Expr]): String {
  var s = ""
  var i = 0
  while i < invs.count {
    s = s + " invariant: " + exprInline(0, invs[i])
    i = i + 1
  }
  s
}

func forInlineStr(lbl: in Option[String], p: in Pattern, it: in Expr, b: in Block): String {
  val ls = match lbl { case Some(l) -> l + ": "; case None -> "" }
  val invStr = invariantsInlineStr(leadingInvariantExprs(b))
  val rest = bodyWithoutLeadingInvariants(b)
  ls + "for " + patStr(p) + " in " + exprInline(0, it) + invStr + " { " + blockInline(rest) + " }"
}

func whileInlineStr(lbl: in Option[String], c: in Expr, b: in Block): String {
  val ls = match lbl { case Some(l) -> l + ": "; case None -> "" }
  val invStr = invariantsInlineStr(leadingInvariantExprs(b))
  val rest = bodyWithoutLeadingInvariants(b)
  ls + "while " + exprInline(0, c) + invStr + " { " + blockInline(rest) + " }"
}

func loopInlineStr(lbl: in Option[String], b: in Block): String {
  val ls = match lbl { case Some(l) -> l + ": "; case None -> "" }
  ls + "do { " + blockInline(b) + " }"
}

func itemInlineFallback(item: in Item): String {
  // Items that appear inline (e.g. inside a stmt list) are uncommon
  // but Fmt.fs joins their multi-line form with "; ".  Mirror that.
  // The inline form has no opportunity to weave in inter-construct
  // comments, so we hand `itemDoc` a fresh, empty `FmtCtx`.
  val empty: List[HarvestedItem] = newList()
  var ctx = newFmtCtx(empty)
  joinStrings(itemDoc(item, ctx), "; ")
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. Multi-line block printer.  Mirrors `blockLines` and `stmtLines` from
// the F# `Fmt.fs`, but threads `ctx: inout FmtCtx` so item-internal comments
// (between statements, inside `if`/`for`/`while`/`match` bodies, etc.) get
// woven in at every structural boundary.  The cursor advances monotonically
// in source order; statements parse in source order, blocks contain
// statements in source order, so the iteration in `blockLines` lines up
// with the comment list naturally.
// ─────────────────────────────────────────────────────────────────────────────
/// True when expression `e` renders starting with `(` or `[`.  Used to
/// decide whether a preceding statement needs an explicit `;`: the lexer
/// synthesises no STMT_END inside `{ }`, so on re-parse the postfix-call /
/// index parser would otherwise swallow such a leading bracket as a call /
/// index of the previous statement's trailing expression.
@pure
func exprStartsWithBracket(e: in Expr): Bool {
  match e.kind {
    case ELiteral(lit) -> match lit { case LUnit -> true; case _ -> false }
    case EParen(_) -> true
    case ETuple(_) -> true
    case EList(_) -> true
    case ECall(fn, _) -> exprStartsWithBracket(fn)
    case ETypeApp(fn, _) -> exprStartsWithBracket(fn)
    case EIndex(r, _) -> exprStartsWithBracket(r)
    case EMember(r, _) -> exprStartsWithBracket(r)
    case EPropagate(inner) -> exprStartsWithBracket(inner)
    case EBinop(_, lhs, _) -> exprStartsWithBracket(lhs)
    // A paren-arrow lambda (`(params) -> expr` or `(params) -> { ... }`, see
    // `lambdaBodyIsBareExpr` / `lambdaIsParenBlock`) starts with `(` just like `EParen`/`ETuple`; a brace-form lambda
    // starts with `{` and is not part of this hazard.
    case ELambda(_, body) -> match lambdaBodyIsBareExpr(body) {
      case Some(_) -> true
      case None -> lambdaIsParenBlock(e.span.startPos.offset, body)
    }
    case _ -> false
  }
}

@pure
func statementStartsWithBracket(s: in Statement): Bool {
  match s.kind {
    case SExpr(e) -> exprStartsWithBracket(e)
    case SAssign(t, _, _) -> exprStartsWithBracket(t)
    case _ -> false
  }
}

pub func blockLines(b: in Block, ctx: inout FmtCtx): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < b.statements.count {
    val s = b.statements[i]
    appendTriviaInto(acc, ctx, s.span.startPos.offset, false)
    val sl = stmtLines(s, ctx)
    var j = 0
    while j < sl.count {
      acc.add(sl[j])
      j = j + 1
    }
    // The two statements were separated by `;` in the source (the lexer
    // emits no STMT_END inside `{ }`).  If the next statement renders
    // starting with `(` / `[`, re-emit that `;` so re-parsing does not
    // merge it into a call / index of this statement's trailing
    // expression.  Any trailing comment is appended after the `;` by the
    // next iteration's `appendTriviaInto`.
    if i + 1 < b.statements.count and statementStartsWithBracket(b.statements[i + 1]) and acc.count > 0 {
      acc[acc.count - 1] = acc[acc.count - 1] + ";"
    }
    i = i + 1
  }
  // Comments before the block's closing brace.  `dropBlanks = true`: a
  // blank line immediately before `}` should not become a trailing empty
  // line in the formatted body — the closing brace already provides a
  // visual terminator.  A trailing comment on the last statement is
  // re-attached to its line rather than emitted before `}`.
  appendTriviaInto(acc, ctx, b.span.endPos.offset, true)
  acc
}

pub func stmtLines(s: in Statement, ctx: inout FmtCtx): List[String] {
  // Width-budget reference column.  Most blocks are nested 1 level
  // deep (function body, lambda body), placing statements at output
  // col 2.  Deeper nestings (statement inside an `if` inside a `for`)
  // run a touch over budget by a few chars per nesting level — close
  // enough for the budget to catch real overruns without threading
  // `col` through every signature in the multi-line printer family.
  val col = 2
  match s.kind {
    case SLocal(lb) -> localBindingDoc(col, ctx, lb)
    case SAssign(t, op, v) -> assignDoc(col, ctx, t, op, v)
    case SReturn(value) -> returnDoc(col, ctx, value)
    case SBreak(_) -> singleLineDoc(stmtInline(s))
    case SContinue(_) -> singleLineDoc(stmtInline(s))
    case SThrow(e) -> throwDoc(col, ctx, e)
    case SInvariant(e) -> invariantDoc(col, ctx, e)
    case SRule(_, _) -> singleLineDoc(stmtInline(s))
    case SExpr(e) -> stmtExprLines(s, e, ctx)
    case SFor(lbl, p, it, b) -> forLines(lbl, p, it, b, ctx)
    case SWhile(lbl, c, b) -> whileLines(lbl, c, b, ctx)
    case SLoop(lbl, b) -> loopLines(lbl, b, ctx)
    case STry(body, catches, finally_) -> tryLines(body, catches, finally_, ctx)
    case SDefer(b) -> deferLines(b, ctx)
    case SScope(bindStr, b) -> scopeLines(bindStr, b, ctx)
    case SItem(item) -> itemDoc(item, ctx)
  }
}

pub func invariantDoc(col: in Int, ctx: inout FmtCtx, e: in Expr): List[String] {
  val prefix = "invariant: "
  prependPrefix(prefix, exprAtCol(col + prefix.length, ctx, e))
}

func stmtExprLines(s: in Statement, e: in Expr, ctx: inout FmtCtx): List[String] {
  match e.kind {
    case EMatch(scrut, arms) -> matchLines(2, scrut, arms, e.span.endPos.offset, ctx)
    case EIf(cond, thn, els, thenForm) -> {
      // Route the `then`-form through the ctx-aware expression printer so
      // that internal comments (e.g. `then x  // note`) are preserved
      // rather than merged by the flat inline rendering.  Without trivia
      // inside, `exprAtCol` still produces the single-line form.
      if thenForm {
        bareExprDoc(2, ctx, e)
      } else {
        ifBlockLines(cond, thn, els, ctx)
      }
    }
    case _ -> bareExprDoc(2, ctx, e)
  }
}

func matchLines(col: in Int, scrut: in Expr, arms: in List[MatchArm], matchEnd: in Int, ctx: inout FmtCtx): List[String] {
  val head = singleLineDoc("match " + exprInline(0, scrut) + " {")
  val armLines: List[String] = newList()
  // Absolute column each arm's body starts rendering at, once this whole
  // `Doc` lands at `col` (the "match" keyword's own column) and the arm
  // lines below get `indentDoc(2, armLines)`'d relative to it — the same
  // "+2 per nesting level" convention `exprCallMulti`/`exprBinopMulti` use
  // for their own recursive `col` threading.
  val armCol = col + 2
  var i = 0
  while i < arms.count {
    val a = arms[i]
    appendTriviaInto(armLines, ctx, a.span.startPos.offset, false)
    val guard = match a.guard { case Some(g) -> " if " + exprInline(0, g); case None -> "" }
    match a.body {
      case EOBExpr(body) -> {
        val arrow = "case " + patStr(a.pattern) + guard + " -> "
        // An expression arm body renders inline only when it both carries
        // no interior comment (e.g. a `then`-form if whose then-arm has a
        // trailing `// note` must render through the ctx-aware printer so
        // the comment is woven in rather than dropped by the flat
        // `exprInline`) AND fits the width budget at the arrow's REAL
        // absolute column (`armCol + arrow.length`, not `arrow.length`
        // alone — the latter undercounts by the arm's own indentation at
        // every nesting level) — a nested `match`/`if` arm body that
        // overflows must fall back to its own multi-line layout
        // (`exprAtCol` dispatches on `ExprKind` recursively) rather than
        // being collapsed onto one line.
        val bodyCol = armCol + arrow.length
        val inlineBody = exprInline(0, body)
        if exprFitsInline(bodyCol, ctx, body, inlineBody) {
          armLines.add(arrow + inlineBody)
        } else {
          val bd = exprAtCol(bodyCol, ctx, body)
          if bd.count > 0 {
            armLines.add(arrow + bd[0])
            var j = 1
            while j < bd.count {
              armLines.add(bd[j])
              j = j + 1
            }
          }
        }
      }
      case EOBBlock(blk) -> {
        if isBareStatementBlock(blk) {
          // Bare statement-as-arm-body: the parser wraps `-> return e` /
          // `-> throw …` in a single-statement block.  Render the bare
          // statement without injecting braces the source never had.
          val sl = stmtLines(blk.statements[0], ctx)
          val arrow = "case " + patStr(a.pattern) + guard + " -> "
          armLines.add(arrow + sl[0])
          var j = 1
          while j < sl.count {
            armLines.add(sl[j])
            j = j + 1
          }
        } else {
          armLines.add("case " + patStr(a.pattern) + guard + " -> {")
          val inner = indentDoc(2, blockLines(blk, ctx))
          var j = 0
          while j < inner.count {
            armLines.add(inner[j])
            j = j + 1
          }
          armLines.add("}")
        }
      }
    }
    i = i + 1
  }
  // A trailing comment on the LAST arm (between its body and the match's
  // closing `}`) is not "before" any arm, so the per-arm
  // `appendTriviaInto` above never consumes it; without this it bubbles up
  // to the enclosing construct's next boundary — relocating the comment and
  // flipping a nested match between multi-line and inline across format
  // passes (an idempotency break).  Mirror `blockLines`: drain trivia up to
  // the closing brace, re-attaching a same-line trailing comment to the
  // last arm.
  appendTriviaInto(armLines, ctx, matchEnd, true)
  concatDoc3(head, indentDoc(2, armLines), singleLineDoc("}"))
}

/// Source offset of the first token of an `ExprOrBlock`.
@pure
func eobStartOffset(eob: in ExprOrBlock): Int {
  match eob {
    case EOBExpr(e) -> e.span.startPos.offset
    case EOBBlock(b) -> b.span.startPos.offset
  }
}

/// Trivia-aware multi-line rendering of a `then`-form if expression
/// (`if cond then X else Y`).  Used when the source carried a comment
/// inside the expression that the flat inline rendering would merge with
/// adjacent content.  The arms render inline (a `then`-form if has no
/// brace layout); the value of this layout is that the `else` starts a new
/// line, so a trailing comment on the then-arm and a trailing comment on
/// the else-arm each stay on their own output line:
///
///     if cond then X  // comment on then-arm
///     else Y          // comment on else-arm
///
/// The then-arm's trailing comment (the trivia between the then-arm and
/// the `else` keyword) is woven in here via `appendTriviaInto`; the
/// else-arm's trailing comment sits AFTER the if-expression's own span, so
/// it is left for the enclosing block / match-arm printer to re-attach to
/// the final `else Y` line.  An `else if` chain recurses so its inner
/// comments are preserved too.
func ifThenFormDoc(ctx: inout FmtCtx, cond: in Expr, thn: in ExprOrBlock, els: in Option[ExprOrBlock]): List[String] {
  val acc: List[String] = newList()
  acc.add("if " + exprInline(0, cond) + " then " + eobInline(thn))
  match els {
    case None -> {
    }
    case Some(elseEob) -> {
      // Comments / blank lines between the then-arm and the `else`
      // keyword.  A trailing comment re-attaches to the `then` line; a
      // standalone comment becomes its own line before `else`.
      appendTriviaInto(acc, ctx, eobStartOffset(elseEob), false)
      match elseEob {
        case EOBExpr(e2) -> {
          match e2.kind {
            case EIf(c2, t2, e3, true) -> {
              val inner = ifThenFormDoc(ctx, c2, t2, e3)
              if inner.count > 0 {
                acc.add("else " + inner[0])
                var i = 1
                while i < inner.count {
                  acc.add(inner[i])
                  i = i + 1
                }
              }
            }
            case _ -> acc.add("else " + exprInline(0, e2))
          }
        }
        case EOBBlock(b) -> acc.add("else " + blockExprInline(b))
      }
    }
  }
  acc
}

func ifBlockLines(cond: in Expr, thn: in ExprOrBlock, els: in Option[ExprOrBlock], ctx: inout FmtCtx): List[String] {
  val condStr = exprInline(0, cond)
  val thenDoc = match thn { case EOBBlock(b) -> blockLines(b, ctx); case EOBExpr(e) -> singleLineDoc(exprInline(0, e)) }
  val acc: List[String] = newList()
  acc.add("if " + condStr + " {")
  val ind = indentDoc(2, thenDoc)
  var i = 0
  while i < ind.count {
    acc.add(ind[i])
    i = i + 1
  }
  // Else
  match els {
    case None -> {
      acc.add("}")
    }
    case Some(EOBBlock(b)) -> {
      acc.add("} else {")
      val eb = indentDoc(2, blockLines(b, ctx))
      i = 0
      while i < eb.count {
        acc.add(eb[i])
        i = i + 1
      }
      acc.add("}")
    }
    case Some(EOBExpr(e2)) -> {
      // If the else expression is itself a brace-form `if`, splice it in
      // as an `} else if` chain to mirror Fmt.fs.
      match e2.kind {
        case EIf(c2, t2, eb2, false) -> {
          val inner = ifBlockLines(c2, t2, eb2, ctx)
          if inner.count == 0 {
            acc.add("}")
          } else {
            acc.add("} else " + inner[0])
            i = 1
            while i < inner.count {
              acc.add(inner[i])
              i = i + 1
            }
          }
        }
        case _ -> {
          acc.add("} else {")
          val eb = indentDoc(2, singleLineDoc(exprInline(0, e2)))
          i = 0
          while i < eb.count {
            acc.add(eb[i])
            i = i + 1
          }
          acc.add("}")
        }
      }
    }
  }
  acc
}

// Emit a multi-line loop, lifting any leading `invariant:` clauses out of
// the body and back into the header (between `headStr` and the opening
// brace), each on its own line indented 2 columns under the loop keyword:
//
//     while i < n
//       invariant: i >= 0
//     {
//       …
//     }
func loopLinesWithInvariants(headStr: in String, b: in Block, ctx: inout FmtCtx): List[String] {
  val invs = leadingInvariantExprs(b)
  if invs.count == 0 {
    val head = singleLineDoc(headStr + " {")
    return concatDoc3(head, indentDoc(2, blockLines(b, ctx)), singleLineDoc("}"))
  }
  val acc: List[String] = newList()
  acc.add(headStr)
  var i = 0
  while i < invs.count {
    val invLines = indentDoc(2, invariantDoc(2, ctx, invs[i]))
    var k = 0
    while k < invLines.count {
      acc.add(invLines[k])
      k = k + 1
    }
    i = i + 1
  }
  acc.add("{")
  val rest = bodyWithoutLeadingInvariants(b)
  val bd = indentDoc(2, blockLines(rest, ctx))
  var j = 0
  while j < bd.count {
    acc.add(bd[j])
    j = j + 1
  }
  acc.add("}")
  acc
}

func forLines(lbl: in Option[String], p: in Pattern, it: in Expr, b: in Block, ctx: inout FmtCtx): List[String] {
  val ls = match lbl { case Some(l) -> l + ": "; case None -> "" }
  loopLinesWithInvariants(ls + "for " + patStr(p) + " in " + exprInline(0, it), b, ctx)
}

func whileLines(lbl: in Option[String], c: in Expr, b: in Block, ctx: inout FmtCtx): List[String] {
  val ls = match lbl { case Some(l) -> l + ": "; case None -> "" }
  loopLinesWithInvariants(ls + "while " + exprInline(0, c), b, ctx)
}

func loopLines(lbl: in Option[String], b: in Block, ctx: inout FmtCtx): List[String] {
  val ls = match lbl { case Some(l) -> l + ": "; case None -> "" }
  val head = singleLineDoc(ls + "do {")
  concatDoc3(head, indentDoc(2, blockLines(b, ctx)), singleLineDoc("}"))
}

func tryLines(
  body: in Block, catches: in List[CatchClause], finally_: in Option[Block], ctx: inout FmtCtx
): List[String] {
  val acc: List[String] = newList()
  acc.add("try {")
  val bd = indentDoc(2, blockLines(body, ctx))
  var i = 0
  while i < bd.count {
    acc.add(bd[i])
    i = i + 1
  }
  i = 0
  while i < catches.count {
    val c = catches[i]
    val bindStr = match c.bindName { case Some(b) -> " as " + b; case None -> "" }
    acc.add("} catch " + c.typeName + bindStr + " {")
    val cb = indentDoc(2, blockLines(c.body, ctx))
    var j = 0
    while j < cb.count {
      acc.add(cb[j])
      j = j + 1
    }
    i = i + 1
  }
  match finally_ {
    case None -> {
    }
    case Some(fb) -> {
      acc.add("} finally {")
      val fb2 = indentDoc(2, blockLines(fb, ctx))
      var k = 0
      while k < fb2.count {
        acc.add(fb2[k])
        k = k + 1
      }
    }
  }
  acc.add("}")
  acc
}

func deferLines(b: in Block, ctx: inout FmtCtx): List[String] {
  val head = singleLineDoc("defer {")
  concatDoc3(head, indentDoc(2, blockLines(b, ctx)), singleLineDoc("}"))
}

func scopeLines(bindStr: in Option[String], b: in Block, ctx: inout FmtCtx): List[String] {
  val bs = match bindStr { case Some(n) -> " " + n; case None -> "" }
  val head = singleLineDoc("scope" + bs + " {")
  concatDoc3(head, indentDoc(2, blockLines(b, ctx)), singleLineDoc("}"))
}
