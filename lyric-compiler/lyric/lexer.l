//! lyric/lexer.l — self-hosted Lyric lexer (Phase 5 §M5.1 stage 2b).
//!
//! Mirrors the F# bootstrap lexer at compiler/src/Lyric.Lexer/Lexer.fs:
//! produces the same token stream over a UTF-8 source string, applies
//! the same statement-terminator-insertion rules, and records the same
//! diagnostic codes for malformed input.  This file is the reusable
//! `Lyric.Lexer` library; the in-process self-test that exercises it
//! lives at `compiler/lyric/lyric/lexer_self_test.l`.
//!
//! Phase 5 §M5.1 stage 3 (this file): string interpolation, triple-
//! quoted and raw strings landed; the new tokens (TStringStart,
//! TStringPart, TStringHoleStart, TStringEnd, TTripleString,
//! TRawString) plus the InString / InHole mode stack mirror
//! `compiler/src/Lyric.Lexer/Lexer.fs` 1:1.
//!
//! Phase 5 §M5.1 stage 4 (this file): full UAX #31 identifier
//! support — NFC normalisation of lexemes via
//! `System.String.Normalize` (BCL instance method), the L0040
//! reserved-name diagnostic for `_X` identifiers, and non-ASCII
//! XID_Start / XID_Continue acceptance via `Std.UnicodeHost`'s
//! `System.Char.GetUnicodeCategory` extern.  The category integers
//! match `System.Globalization.UnicodeCategory`'s enum ordering;
//! see `compiler/lyric/std/_kernel/unicode_host.l` for the constants.
//!
//! Scope still deferred:
//!   * Non-BMP `\u{…}` escapes in **char literals** (Char is a single
//!     UTF-16 code unit; widening TChar is a separate follow-up).
//!     String literals (plain, interpolated, triple-quoted) now accept
//!     non-BMP via surrogate-pair emission into the text buffer (#3299).
//!
//! Everything else from the F# lexer's grammar §1 implementation lives
//! here: identifiers, the full keyword table, decimal/hex/octal/binary
//! integer literals (with underscore separators and type suffixes), float
//! literals (with optional exponent and `f32`/`f64` suffix), single-quoted
//! string literals with the common escape set, character literals, the
//! full punctuation table, line + nested block comments, doc/module-doc
//! comments, and statement-end insertion with the same suppression set
//! used by the bootstrap.
package Lyric.Lexer

import Std.Core
import Std.Collections
import Std.String as Str
import Std.UnicodeHost
import Std.CharHost as CharHost
import Std.Encoding as Encoding
import Std.Parse

// ─────────────────────────────────────────────────────────────────────────────
// Position and Span — mirror compiler/src/Lyric.Lexer/Span.fs.
// ─────────────────────────────────────────────────────────────────────────────
/// A position in source.  `line` and `column` are 1-based within the file
/// `fileId` names (docs/70 §4.1).  `offset` is a 0-based UTF-16 code-unit
/// offset into the (already CR/LF-normalised) source of the package: each
/// file of a package is lexed at an offset base past the end of the files
/// before it, so offsets identify a position across the whole package and
/// `offset - base` indexes the file's own text.  A single file has base 0.
@stable(since = "0.1")
pub record Position {
  offset: Int
  line: Int
  column: Int
  fileId: Int = 0
}

@stable(since = "0.1")
pub func initialPosition(): Position {
  Position(offset = 0, line = 1, column = 1)
}

/// A half-open span `[startPos, endPos)` over the source.
@stable(since = "0.1")
pub record Span {
  startPos: Position
  endPos: Position
  /// Zero for source the parser read.  A node an expansion pass generated (docs/70 section 7.1) carries the real
  /// positions of the declaration that caused it, and a number of its own here, so that the checker's span-keyed tables
  /// tell generated nodes apart from each other and from the source (D1707).
  gen: Int = 0
}

@stable(since = "0.1")
pub func makeSpan(startP: in Position, endP: in Position): Span {
  Span(startPos = startP, endPos = endP)
}

/// A key naming span `sp` among every span of its package, whose offsets
/// are unique across the package's files (see `Position`).
pub func spanKey(sp: in Span): String {
  val range = toString(sp.startPos.offset) + ":" + toString(sp.endPos.offset)
  if sp.gen == 0 {
    range
  } else {
    range + "#" + toString(sp.gen)
  }
}

/// `sp` as part of a name a pass synthesizes: distinct for distinct spans of a package, generated ones included.
pub func spanTag(sp: in Span): String {
  val range = toString(sp.startPos.offset) + "_" + toString(sp.endPos.offset)
  if sp.gen == 0 {
    range
  } else {
    range + "_" + toString(sp.gen)
  }
}

/// Whether `a` and `b` cover the same source range of the same file.
pub func sameSpan(a: in Span, b: in Span): Bool {
  a.startPos.fileId == b.startPos.fileId and a.startPos.offset == b.startPos.offset and
    a.endPos.offset == b.endPos.offset and
    a.gen == b.gen
}

/// Whether `inner` lies within `outer`, in the same file.
pub func spanWithin(inner: in Span, outer: in Span): Bool {
  inner.startPos.fileId == outer.startPos.fileId and inner.startPos.offset >= outer.startPos.offset and
    inner.endPos.offset <= outer.endPos.offset
}

/// Zero-length span used for synthetic tokens (STMT_END, EOF).
@stable(since = "0.1")
pub func pointSpan(p: in Position): Span {
  Span(startPos = p, endPos = p)
}

/// The span carried by an AST node that a middle-end pass synthesized, and
/// which therefore corresponds to no source text at all.
///
/// Line 0 is the marker, chosen because it is the conventional "no line
/// information" value in both of the debug formats that consume these spans
/// (JVMS §4.7.12 and DWARF), and because real positions are 1-based, so it
/// cannot collide with one. Passes previously used `initialPosition()` for
/// this, which claims line 1 column 1 — a position that both *looks* real and
/// points at the package declaration, so a synthesized node was
/// indistinguishable from a genuine statement at the top of the file.
///
/// **Not** `syntheticSpan`, despite naming the same idea: `Lyric.Parser`
/// already exports a `syntheticSpan()` that returns `pointSpan(initialPosition())`
/// — line 1 — for the different purpose of anchoring a diagnostic when the
/// token stream is empty. Two public functions with one name and opposite
/// semantics would resolve by import order with no ambiguity diagnostic
/// (#6286), so this one carries a name that says what it means and collides
/// with nothing.
///
/// This is a stopgap for the provenance that docs/63 §9.3's `SpanOrigin`
/// will carry properly: it says "not real source" but not *what caused* the
/// synthesis. Consumers should ask via `isNoSourceSpan` rather than
/// comparing against this value.
@stable(since = "0.1")
pub func noSourceSpan(): Span {
  val p = Position(offset = 0, line = 0, column = 0)
  Span(startPos = p, endPos = p)
}

/// Whether `s` marks a node with no source position (see `noSourceSpan`).
///
/// Used by backends that must decide whether a node can be attributed to a
/// source line — emitting a row for a synthesized statement points a debugger
/// at whatever line the sentinel happens to name, which is worse than
/// emitting no row at all.
@pure
@stable(since = "0.1")
pub func isNoSourceSpan(s: in Span): Bool {
  s.startPos.line <= 0
}

/// Whether `s` marks code a declaration-expansion pass generated (derives,
/// the weaver; docs/70 section 7.1): it carries the line of the declaration
/// that caused it, so the checker records the sites it needs, but column 0,
/// which no real position has, so a line table gets no row for it.
@pure
@stable(since = "0.1")
pub func isGeneratedSpan(s: in Span): Bool {
  s.startPos.line > 0 and s.startPos.column == 0
}

@pure
@stable(since = "0.1")
pub func spanLength(s: in Span): Int {
  s.endPos.offset - s.startPos.offset
}

// ─────────────────────────────────────────────────────────────────────────────
// Diagnostics — mirror compiler/src/Lyric.Lexer/Diagnostics.fs.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub union DiagnosticSeverity {
  case DiagError
  case DiagWarning
}

@stable(since = "0.1")
pub record Diagnostic {
  severity: DiagnosticSeverity
  code: String
  message: String
  span: Span
}

@stable(since = "0.1")
pub func errorDiagnostic(code: in String, msg: in String, sp: in Span): Diagnostic {
  Diagnostic(severity = DiagError, code = code, message = msg, span = sp)
}

@stable(since = "0.1")
pub func warningDiagnostic(code: in String, msg: in String, sp: in Span): Diagnostic {
  Diagnostic(severity = DiagWarning, code = code, message = msg, span = sp)
}

// ─────────────────────────────────────────────────────────────────────────────
// Trivia — the lossless `red/green` foundation.  Every `SpannedToken`
// carries the run of whitespace, newlines, and (non-doc) comments that
// preceded it in source order, so a downstream consumer (a formatter,
// LSP, or refactoring tool) can reconstruct the source byte-for-byte.
// Doc and module-doc comments remain real tokens (`TDocComment` /
// `TModuleDocComment`) because the parser binds them into the AST.
// Trailing-trivia attachment (Roslyn-style split at end-of-line) is not
// performed; the entire run between two real tokens is recorded as the
// second token's `leadingTrivia`.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub union TriviaKind {
  case TKWhitespace
  case TKNewline
  case TKLineComment
  case TKBlockComment
}

@stable(since = "0.1")
pub record Trivia {
  kind: TriviaKind
  text: String
  span: Span
}

// ─────────────────────────────────────────────────────────────────────────────
// Tokens — mirror compiler/src/Lyric.Lexer/Token.fs.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub union IntSuffix {
  case I8
  case I16
  case I32
  case I64
  case U8
  case U16
  case U32
  case U64
  case NoIntSuffix
}

@stable(since = "0.1")
pub union FloatSuffix {
  case F32
  case F64
  case NoFloatSuffix
}

/// The reserved keyword set (grammar §1.5).  Constructor names carry a
/// `Kw` prefix to keep them spelling-distinct from Lyric keywords.
@stable(since = "0.1")
pub union Keyword {
  case KwAlias
  case KwAnd
  case KwAs
  case KwAsync
  case KwAwait
  case KwBind
  case KwCase
  case KwDo
  case KwElse
  case KwEnd
  case KwEnsures
  case KwEntry
  case KwEnum
  case KwExposed
  case KwExtern
  case KwFalse
  case KwFixture
  case KwFor
  case KwFunc
  case KwGeneric
  case KwIf
  case KwImpl
  case KwImport
  case KwIn
  case KwInout
  case KwInterface
  case KwInternal
  case KwInvariant
  case KwIs
  case KwLet
  case KwMatch
  case KwMut
  case KwNot
  case KwOld
  case KwOpaque
  case KwOr
  case KwOut
  case KwPackage
  case KwProperty
  case KwProtected
  case KwPub
  case KwRecord
  case KwRequires
  case KwResult
  case KwReturn
  case KwSatisfies
  case KwScope
  case KwScoped
  case KwSelf
  case KwSingleton
  case KwSpawn
  case KwTest
  case KwThen
  case KwThrow
  case KwTrue
  case KwTry
  case KwType
  case KwUnion
  case KwUse
  case KwVal
  case KwVar
  case KwWhen
  case KwWhere
  case KwWhile
  case KwWire
  case KwWith
  case KwXor
  case KwYield
}

/// Multi- and single-character punctuation/operator tokens (§1.9).
@stable(since = "0.1")
pub union Punct {
  case DotDotEq
  case DotDotLt
  case DotDot
  case Arrow
  case FatArrow
  case ColonColon
  case Question
  case QuestionQuestion
  case At
  case EqEq
  case NotEq
  case LtEq
  case GtEq
  case Lt
  case Gt
  case PlusEq
  case MinusEq
  case StarEq
  case SlashEq
  case PercentEq
  case Plus
  case Minus
  case Star
  case Slash
  case Percent
  case Eq
  case Bang
  case Pipe
  case Amp
  case LParen
  case RParen
  case LBracket
  case RBracket
  case LBrace
  case RBrace
  case Comma
  case Semi
  case Colon
  case Dot
}

/// A token produced by the lexer.  An integer literal's value is its
/// magnitude (the parser reattaches a leading `-`), carried as a `Long`.
/// A `u64` literal from 2^63 to 2^64-1 is carried as the same 64-bit
/// two's-complement pattern, which is what both backends load.  A value
/// outside its suffix's range is reported via L0010 and replaced with 0.
@stable(since = "0.1")
pub union Token {
  case TKeyword(kw: Keyword)
  case TIdent(name: String)
  // `raw` carries the verbatim source lexeme (`0xFF`, `100_000`, `1i64`)
  // so the formatter can round-trip the spelling rather than re-render
  // the parsed value.
  case TInt(value: Long, suffix: IntSuffix, raw: String)
  case TFloat(value: Double, suffix: FloatSuffix, raw: String)
  case TChar(codepoint: Int)
  /// A complete plain string literal (no interpolation).  Emitted by
  /// `lexStringLiteral` for the common case.
  case TString(text: String)
  /// Beginning of an interpolated string literal — the opening `"`.
  /// Followed by a sequence of `TStringPart` (literal chunks) and
  /// `TStringHoleStart` … `}` … (interpolation expressions), and
  /// terminated by `TStringEnd` on the closing `"`.
  case TStringStart
  /// A run of literal characters inside an interpolated string.
  /// The text has all the same escape processing as `TString`.
  case TStringPart(text: String)
  /// The `${` that opens an interpolation hole.  The expression
  /// inside is lexed by the regular dispatcher; the hole closes
  /// when bracket depth returns to its pre-hole value.
  case TStringHoleStart
  /// The closing `"` of an interpolated string.
  case TStringEnd
  /// Triple-quoted multiline string (`"""…"""`).
  case TTripleString(text: String)
  /// Raw string (`r"…"` / `r#"…"#`).  Body is captured byte-for-byte;
  /// no escape processing happens.
  case TRawString(text: String)
  case TBool(value: Bool)
  case TPunct(p: Punct)
  case TStmtEnd
  case TDocComment(text: String)
  case TModuleDocComment(text: String)
  case TEof
}

@stable(since = "0.1")
pub record SpannedToken {
  token: Token
  span: Span
  /// Whitespace, newlines, and non-doc comments that appeared in the
  /// source between the previous token's end and this token's start.
  /// Always non-null; empty for the very first token in a file (and for
  /// synthetic tokens manufactured by the parser at out-of-bounds peek
  /// positions).  See the `Trivia` union for the recognised kinds.
  leadingTrivia: List[Trivia]
}

/// Construct a `SpannedToken` with no leading trivia.  Used by helpers
/// that synthesise tokens (sentinels for out-of-bounds peeks, and
/// constructors prior to trivia capture wiring).
@stable(since = "0.1")
pub func makeSpannedToken(tok: in Token, sp: in Span): SpannedToken {
  val empty: List[Trivia] = newList()
  SpannedToken(token = tok, span = sp, leadingTrivia = empty)
}

// ─────────────────────────────────────────────────────────────────────────────
// Keyword spelling tables.  Mirrors compiler/src/Lyric.Lexer/Keywords.fs.
// ─────────────────────────────────────────────────────────────────────────────
/// Canonical source spelling for a keyword.
@pure
@stable(since = "0.1")
pub func keywordSpelling(kw: in Keyword): String {
  match kw {
    case KwAlias -> "alias"
    case KwAnd -> "and"
    case KwAs -> "as"
    case KwAsync -> "async"
    case KwAwait -> "await"
    case KwBind -> "bind"
    case KwCase -> "case"
    case KwDo -> "do"
    case KwElse -> "else"
    case KwEnd -> "end"
    case KwEnsures -> "ensures"
    case KwEntry -> "entry"
    case KwEnum -> "enum"
    case KwExposed -> "exposed"
    case KwExtern -> "extern"
    case KwFalse -> "false"
    case KwFixture -> "fixture"
    case KwFor -> "for"
    case KwFunc -> "func"
    case KwGeneric -> "generic"
    case KwIf -> "if"
    case KwImpl -> "impl"
    case KwImport -> "import"
    case KwIn -> "in"
    case KwInout -> "inout"
    case KwInterface -> "interface"
    case KwInternal -> "internal"
    case KwInvariant -> "invariant"
    case KwIs -> "is"
    case KwLet -> "let"
    case KwMatch -> "match"
    case KwMut -> "mut"
    case KwNot -> "not"
    case KwOld -> "old"
    case KwOpaque -> "opaque"
    case KwOr -> "or"
    case KwOut -> "out"
    case KwPackage -> "package"
    case KwProperty -> "property"
    case KwProtected -> "protected"
    case KwPub -> "pub"
    case KwRecord -> "record"
    case KwRequires -> "requires"
    case KwResult -> "result"
    case KwReturn -> "return"
    case KwSatisfies -> "satisfies"
    case KwScope -> "scope"
    case KwScoped -> "scoped"
    case KwSelf -> "self"
    case KwSingleton -> "singleton"
    case KwSpawn -> "spawn"
    case KwTest -> "test"
    case KwThen -> "then"
    case KwThrow -> "throw"
    case KwTrue -> "true"
    case KwTry -> "try"
    case KwType -> "type"
    case KwUnion -> "union"
    case KwUse -> "use"
    case KwVal -> "val"
    case KwVar -> "var"
    case KwWhen -> "when"
    case KwWhere -> "where"
    case KwWhile -> "while"
    case KwWire -> "wire"
    case KwWith -> "with"
    case KwYield -> "yield"
    case KwXor -> "xor"
  }
}

/// Match an identifier-shaped string against the keyword table.
/// Soft keywords (`range`, `derives`, `forall`, `exists`, `implies`,
/// `scope_kind`) are NOT recognised here — the parser resolves them
/// contextually.
@pure
@stable(since = "0.1")
pub func tryKeywordFromString(s: in String): Option[Keyword] {
  // The keyword table is closed and small; an explicit cascade keeps
  // the lookup allocation-free and its branches obvious.  Once the
  // self-hosted compiler grows a `Std.Map` with first-class hash
  // tables this can collapse to a hashed lookup.
  if s == "alias" {
    Some(value = KwAlias)
  } else if s == "and" {
    Some(value = KwAnd)
  } else if s == "as" {
    Some(value = KwAs)
  } else if s == "async" {
    Some(value = KwAsync)
  } else if s == "await" {
    Some(value = KwAwait)
  } else if s == "bind" {
    Some(value = KwBind)
  } else if s == "case" {
    Some(value = KwCase)
  } else if s == "do" {
    Some(value = KwDo)
  } else if s == "else" {
    Some(value = KwElse)
  } else if s == "end" {
    Some(value = KwEnd)
  } else if s == "ensures" {
    Some(value = KwEnsures)
  } else if s == "entry" {
    Some(value = KwEntry)
  } else if s == "enum" {
    Some(value = KwEnum)
  } else if s == "exposed" {
    Some(value = KwExposed)
  } else if s == "extern" {
    Some(value = KwExtern)
  } else if s == "false" {
    Some(value = KwFalse)
  } else if s == "fixture" {
    Some(value = KwFixture)
  } else if s == "for" {
    Some(value = KwFor)
  } else if s == "func" {
    Some(value = KwFunc)
  } else if s == "generic" {
    Some(value = KwGeneric)
  } else if s == "if" {
    Some(value = KwIf)
  } else if s == "impl" {
    Some(value = KwImpl)
  } else if s == "import" {
    Some(value = KwImport)
  } else if s == "in" {
    Some(value = KwIn)
  } else if s == "inout" {
    Some(value = KwInout)
  } else if s == "interface" {
    Some(value = KwInterface)
  } else if s == "internal" {
    Some(value = KwInternal)
  } else if s == "invariant" {
    Some(value = KwInvariant)
  } else if s == "is" {
    Some(value = KwIs)
  } else if s == "let" {
    Some(value = KwLet)
  } else if s == "match" {
    Some(value = KwMatch)
  } else if s == "mut" {
    Some(value = KwMut)
  } else if s == "not" {
    Some(value = KwNot)
  } else if s == "old" {
    Some(value = KwOld)
  } else if s == "opaque" {
    Some(value = KwOpaque)
  } else if s == "or" {
    Some(value = KwOr)
  } else if s == "out" {
    Some(value = KwOut)
  } else if s == "package" {
    Some(value = KwPackage)
  } else if s == "property" {
    Some(value = KwProperty)
  } else if s == "protected" {
    Some(value = KwProtected)
  } else if s == "pub" {
    Some(value = KwPub)
  } else if s == "record" {
    Some(value = KwRecord)
  } else if s == "requires" {
    Some(value = KwRequires)
  } else if s == "result" {
    Some(value = KwResult)
  } else if s == "return" {
    Some(value = KwReturn)
  } else if s == "satisfies" {
    Some(value = KwSatisfies)
  } else if s == "scope" {
    Some(value = KwScope)
  } else if s == "scoped" {
    Some(value = KwScoped)
  } else if s == "self" {
    Some(value = KwSelf)
  } else if s == "singleton" {
    Some(value = KwSingleton)
  } else if s == "spawn" {
    Some(value = KwSpawn)
  } else if s == "test" {
    Some(value = KwTest)
  } else if s == "then" {
    Some(value = KwThen)
  } else if s == "throw" {
    Some(value = KwThrow)
  } else if s == "true" {
    Some(value = KwTrue)
  } else if s == "try" {
    Some(value = KwTry)
  } else if s == "type" {
    Some(value = KwType)
  } else if s == "union" {
    Some(value = KwUnion)
  } else if s == "use" {
    Some(value = KwUse)
  } else if s == "val" {
    Some(value = KwVal)
  } else if s == "var" {
    Some(value = KwVar)
  } else if s == "when" {
    Some(value = KwWhen)
  } else if s == "where" {
    Some(value = KwWhere)
  } else if s == "while" {
    Some(value = KwWhile)
  } else if s == "wire" {
    Some(value = KwWire)
  } else if s == "with" {
    Some(value = KwWith)
  } else if s == "yield" {
    Some(value = KwYield)
  } else if s == "xor" {
    Some(value = KwXor)
  } else {
    None
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// LexResult and LexerState.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub record LexResult {
  tokens: List[SpannedToken]
  diagnostics: List[Diagnostic]
}

/// A lexer mode pushed onto an internal stack to track string-
/// interpolation context.  The stack is empty during normal top-
/// level lexing; the `InString` frame is pushed when a `"` opens an
/// interpolated literal, and an `InHole` frame is pushed when a
/// `${` opens an interpolation hole inside it.  Mirrors the F#
/// bootstrap's `Mode` union.
union Mode {
  /// Inside a `"…"` string.  `start` is the position of the
  /// opening `"`, used for span construction on `TStringPart` and
  /// for the unterminated-string diagnostic.
  case InString(start: Position)
  /// Inside an interpolation hole `${ … }`.  `depthBefore` is the
  /// `bracketDepth` recorded just before the hole's implicit `{`
  /// counted; when bracket depth returns to that value the hole
  /// has closed.
  case InHole(depthBefore: Int)
}

/// Internal state carried through every helper as `inout`.  Records in
/// Lyric have assignable fields once a binding is in scope, so each
/// helper can step the cursor and accumulate tokens / diagnostics
/// without reconstructing the record.
ref record LexerState {
  source: String
  fileId: Int
  offsetBase: Int
  var pos: Int
  var line: Int
  var column: Int
  // Bracket-nesting depth (parens / square / brace) gates STMT_END
  // emission: a newline inside an unclosed bracket pair is a
  // continuation, never a terminator.
  var bracketDepth: Int
  // A newline has been seen since the previous emit; the next emit
  // must consider STMT_END insertion.
  var newlinePending: Bool
  // The last non-STMT_END emit cannot terminate a statement (a binary
  // operator, opening bracket, comma/dot/at/etc.).  Tracked as a
  // single Bool — the F# lexer carries the full token but only ever
  // queries `suppressesNewlineAfter`.
  var prevSuppresses: Bool
  // The previous emit was a STMT_END (explicit `;` or synthesised);
  // a second one in a row collapses to one.
  var prevWasStmtEnd: Bool
  // True once the file has emitted at least one real token; used to
  // suppress STMT_END at start-of-file.
  var haveAnyToken: Bool
  tokens: List[SpannedToken]
  diagnostics: List[Diagnostic]
  // String / interpolation mode stack.  Empty during plain top-
  // level lexing; see the `Mode` union.
  modes: List[Mode]
  // Trivia accumulated since the previous emit; flushed onto the next
  // emitted token's `leadingTrivia` (the synthesised STMT_END if one
  // is inserted first, otherwise the real token).  Always non-null.
  var pendingTrivia: List[Trivia]
}

func newState(source: in String, fileId: in Int, offsetBase: in Int): LexerState {
  LexerState(
    source = source,
    fileId = fileId,
    offsetBase = offsetBase,
    pos = 0,
    line = 1,
    column = 1,
    bracketDepth = 0,
    newlinePending = false,
    prevSuppresses = false,
    prevWasStmtEnd = false,
    haveAnyToken = false,
    tokens = newList(),
    diagnostics = newList(),
    modes = newList(),
    pendingTrivia = newList()
  )
}

/// Drain `state.pendingTrivia` into a fresh list, leaving the buffer
/// empty.  Used by every token-emission site (real and synthetic) to
/// hand off the accumulated leading trivia atomically.
/// (`out` is a reserved parameter-mode keyword in this dialect, so the
/// local binding is named `drained`.)
func takePendingTrivia(state: inout LexerState): List[Trivia] {
  val drained = state.pendingTrivia
  state.pendingTrivia = newList()
  drained
}

/// Substring of the source covered by `[startOffset, endOffset)`.
@pure
func sourceSlice(state: in LexerState, startOffset: in Int, endOffset: in Int): String {
  Str.substring(state.source, startOffset, endOffset - startOffset)
}

// The index into this file's source of a position the lexer produced.
func posIndex(state: in LexerState, p: in Position): Int = p.offset - state.offsetBase

/// Append a captured trivia run.  `startP` was recorded before the run
/// began; the current position bounds the end.
func recordTrivia(state: inout LexerState, kind: in TriviaKind, startP: in Position): Unit {
  val sp = makeSpan(startP, currentPosition(state))
  val text = sourceSlice(state, posIndex(state, sp.startPos), posIndex(state, sp.endPos))
  state.pendingTrivia.add(Trivia(kind = kind, text = text, span = sp))
}

/// `topMode`: peek the most recently pushed mode, if any.
func topMode(state: in LexerState): Option[Mode] {
  val n = state.modes.count
  if n == 0 {
    None
  } else {
    Some(value = state.modes[n - 1])
  }
}

func pushMode(state: inout LexerState, m: in Mode): Unit {
  state.modes.add(m)
}

func popMode(state: inout LexerState): Unit {
  val n = state.modes.count
  if n > 0 {
    state.modes.removeAt(n - 1)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Cursor primitives.
// ─────────────────────────────────────────────────────────────────────────────
@pure
func isAtEnd(state: in LexerState): Bool {
  state.pos >= state.source.length
}

/// The `Char` the cursor logic sees for the code unit at `i`.  Source text
/// may hold supplementary-plane characters (emoji in a string literal or a
/// comment), stored as UTF-16 surrogate pairs; a surrogate half is not a
/// `Char` (docs/01 §2.1, D-progress-1006), so each half reads as U+FFFD
/// here.  No token dispatch keys on U+FFFD, and every path that copies
/// source text into a token (string bodies, doc comments, raw strings)
/// copies the raw units with `advanceRaw` instead of re-encoding this
/// stand-in, so the pair survives intact.
@pure
func cursorCharAt(source: in String, i: in Int): Char {
  Str.charAtOrReplacement(source, i)
}

/// True when the code unit at `i` is a UTF-16 surrogate half.
@pure
func isSurrogateUnitAt(source: in String, i: in Int): Bool {
  val u = Str.codeUnitAt(source, i)
  u >= 55296 and u <= 57343
}

/// Peek the current character.  Returns `' '` (space) at end-of-input
/// to keep predicate code branchless — the caller already gates on
/// `isAtEnd` before consuming.
@pure
func peek(state: in LexerState): Char {
  if state.pos < state.source.length {
    cursorCharAt(state.source, state.pos)
  } else {
    ' '
  }
}

@pure
func peekAt(state: in LexerState, offset: in Int): Char {
  val i = state.pos + offset
  if i >= 0 and i < state.source.length {
    cursorCharAt(state.source, i)
  } else {
    ' '
  }
}

/// Read one character and advance the cursor.  Updates line/column.
func advance(state: inout LexerState): Char {
  val c = cursorCharAt(state.source, state.pos)
  state.pos = state.pos + 1
  if c == '\n' {
    state.line = state.line + 1
    state.column = 1
  } else {
    state.column = state.column + 1
  }
  return c
}

/// Consume one code unit and return it verbatim as a one-unit String —
/// a surrogate half included, so consecutive calls rebuild a surrogate
/// pair exactly.  The content-capturing counterpart of `advance`.
func advanceRaw(state: inout LexerState): String {
  val text = Str.substring(state.source, state.pos, 1)
  advance(state)
  text
}

@pure
func currentPosition(state: in LexerState): Position {
  Position(offset = state.offsetBase + state.pos, line = state.line, column = state.column, fileId = state.fileId)
}

// ─────────────────────────────────────────────────────────────────────────────
// Character predicates (ASCII fast path; non-ASCII identifier handling
// is deferred per the file header).
// ─────────────────────────────────────────────────────────────────────────────
@pure
func isDigitChar(c: in Char): Bool {
  c >= '0' and c <= '9'
}

@pure
func isHexDigitChar(c: in Char): Bool {
  isDigitChar(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')
}

@pure
func isAsciiAlpha(c: in Char): Bool {
  (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')
}

@pure
func isAscii(c: in Char): Bool {
  CharHost.hostCharToInt(c) < 128
}

/// UAX #31 XID_Start (approximated through .NET's `UnicodeCategory`):
/// the ASCII fast path covers `[A-Za-z_]`; the non-ASCII path admits
/// any character whose category is `UppercaseLetter`,
/// `LowercaseLetter`, `TitlecaseLetter`, `ModifierLetter`,
/// `OtherLetter`, or `LetterNumber`.  Mirrors the F# bootstrap's
/// `isIdStart` (compiler/src/Lyric.Lexer/Lexer.fs lines 92-101).
@pure
func isIdStart(c: in Char): Bool {
  if isAscii(c) {
    isAsciiAlpha(c) or c == '_'
  } else {
    val cat = hostUnicodeCategory(c)
    cat == ucUppercaseLetter() or cat == ucLowercaseLetter() or cat == ucTitlecaseLetter() or cat == ucModifierLetter() or
      cat == ucOtherLetter() or
      cat == ucLetterNumber()
  }
}

/// UAX #31 XID_Continue: XID_Start plus combining marks
/// (`NonSpacingMark`, `SpacingCombiningMark`), decimal digits
/// (`DecimalDigitNumber`), and connector punctuation
/// (`ConnectorPunctuation` — i.e. `_` and friends).  Mirrors the F#
/// bootstrap's `isIdContinue` (lines 104-119).
@pure
func isIdContinue(c: in Char): Bool {
  if isAscii(c) {
    isAsciiAlpha(c) or isDigitChar(c) or c == '_'
  } else {
    val cat = hostUnicodeCategory(c)
    cat == ucUppercaseLetter() or cat == ucLowercaseLetter() or cat == ucTitlecaseLetter() or cat == ucModifierLetter() or
      cat == ucOtherLetter() or
      cat == ucLetterNumber() or
      cat == ucNonSpacingMark() or
      cat == ucSpacingCombiningMark() or
      cat == ucDecimalDigitNumber() or
      cat == ucConnectorPunctuation()
  }
}

/// Map an ASCII digit char to its numeric value 0..15, returning -1
/// for non-digits.  Lyric does not yet expose `Char` ↔ `Int`
/// arithmetic in the surface language, so the conversion is an
/// explicit table.
@pure
func digitValue(c: in Char): Int {
  match c {
    case '0' -> 0
    case '1' -> 1
    case '2' -> 2
    case '3' -> 3
    case '4' -> 4
    case '5' -> 5
    case '6' -> 6
    case '7' -> 7
    case '8' -> 8
    case '9' -> 9
    case 'a' -> 10
    case 'A' -> 10
    case 'b' -> 11
    case 'B' -> 11
    case 'c' -> 12
    case 'C' -> 12
    case 'd' -> 13
    case 'D' -> 13
    case 'e' -> 14
    case 'E' -> 14
    case 'f' -> 15
    case 'F' -> 15
    case _ -> -1
  }
}

@pure
func charToString(c: in Char): String {
  // Lyric does not yet expose a `Char` → `String` builtin; concatenating
  // an empty string with the char drives the codegen to box and lift
  // through `System.String.Concat`, which is the same path used by
  // string-interpolation fragments.
  "" + c
}

@pure
func largerOf(a: in Int, b: in Int): Int {
  if a > b {
    a
  } else {
    b
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Statement-terminator insertion (grammar §1.7).
// ─────────────────────────────────────────────────────────────────────────────
@pure
func punctSuppressesNewline(p: in Punct): Bool {
  match p {
    case Plus -> true
    case Minus -> true
    case Star -> true
    case Slash -> true
    case Percent -> true
    case Eq -> true
    case EqEq -> true
    case NotEq -> true
    case Lt -> true
    case LtEq -> true
    case Gt -> true
    case GtEq -> true
    case PlusEq -> true
    case MinusEq -> true
    case StarEq -> true
    case SlashEq -> true
    case PercentEq -> true
    case Arrow -> true
    case FatArrow -> true
    case DotDot -> true
    case DotDotEq -> true
    case DotDotLt -> true
    case Comma -> true
    case Dot -> true
    case At -> true
    case ColonColon -> true
    case Colon -> true
    case LParen -> true
    case LBracket -> true
    case LBrace -> true
    case QuestionQuestion -> true
    case _ -> false
  }
}

@pure
func keywordSuppressesNewline(kw: in Keyword): Bool {
  // Connectives and binary keywords that cannot terminate an
  // expression: a newline after them is a continuation.  Mirrors
  // `suppressesNewlineAfter` in the F# lexer.
  match kw {
    case KwAnd -> true
    case KwOr -> true
    case KwXor -> true
    case KwNot -> true
    case KwIs -> true
    case KwAs -> true
    case KwElse -> true
    case KwThen -> true
    case KwIn -> true
    case KwWhere -> true
    case _ -> false
  }
}

@pure
func tokenSuppressesNewline(tok: in Token): Bool {
  match tok {
    case TPunct(p) -> punctSuppressesNewline(p)
    case TKeyword(k) -> keywordSuppressesNewline(k)
    case _ -> false
  }
}

@pure
func bracketDelta(currentDepth: in Int, p: in Punct): Int {
  if punctIsOpenBracket(p) {
    currentDepth + 1
  } else if punctIsCloseBracket(p) {
    largerOf(0, currentDepth - 1)
  } else {
    currentDepth
  }
}

/// Update `state.bracketDepth` based on `tok` if `tok` is a punct.
func trackBracketDepthFor(state: inout LexerState, tok: in Token): Unit {
  match tok {
    case TPunct(p) -> {
      state.bracketDepth = bracketDelta(state.bracketDepth, p)
    }
    case _ -> ()
  }
}

@pure
func punctIsOpenBracket(p: in Punct): Bool {
  match p {
    case LParen -> true
    case LBracket -> true
    case LBrace -> true
    case _ -> false
  }
}

@pure
func punctIsCloseBracket(p: in Punct): Bool {
  match p {
    case RParen -> true
    case RBracket -> true
    case RBrace -> true
    case _ -> false
  }
}

/// Maybe insert a synthesised STMT_END before emitting the next token.
/// Mirrors `maybeEmitStmtEnd` in the F# lexer.  When inserted, the
/// pending trivia (the whitespace/newline/comment run that triggered
/// the boundary) attaches to the STMT_END as its leading trivia, so
/// the next real token starts with an empty trivia list.
func maybeEmitStmtEnd(state: inout LexerState): Unit {
  if state.newlinePending and state.bracketDepth == 0 {
    val suppress = state.prevWasStmtEnd or state.prevSuppresses or (not state.haveAnyToken)
    if not suppress {
      val sp = pointSpan(currentPosition(state))
      val triv = takePendingTrivia(state)
      state.tokens.add(SpannedToken(token = TStmtEnd, span = sp, leadingTrivia = triv))
      afterEmit(state, TStmtEnd, true)
    }
  }
  state.newlinePending = false
}

/// Post-emit bookkeeping.  Consolidates the bracket-depth, statement-
/// terminator-suppression, statement-end, and have-any-token state
/// updates that every token write must perform — both regular `emit`
/// and the three direct STMT_END paths (#425 item 9).
///
/// `wasStmtEnd` distinguishes a STMT_END write from a regular token:
/// the STMT_END path needs `prevWasStmtEnd = true` and
/// `prevSuppresses = false` regardless of the token shape, while a
/// regular emit lets `tokenSuppressesNewline` drive `prevSuppresses`.
func afterEmit(state: inout LexerState, tok: in Token, wasStmtEnd: in Bool): Unit {
  trackBracketDepthFor(state, tok)
  state.prevSuppresses = if wasStmtEnd { false } else { tokenSuppressesNewline(tok) }
  state.prevWasStmtEnd = wasStmtEnd
  state.haveAnyToken = true
}

/// Emit a token, threading STMT_END insertion and bracket-depth
/// bookkeeping.  All non-STMT_END token writes go through here.  Any
/// pending trivia not consumed by an inserted STMT_END is attached to
/// `tok` as its leading trivia.
func emit(state: inout LexerState, tok: in Token, startP: in Position): Unit {
  maybeEmitStmtEnd(state)
  val sp = makeSpan(startP, currentPosition(state))
  val triv = takePendingTrivia(state)
  state.tokens.add(SpannedToken(token = tok, span = sp, leadingTrivia = triv))
  // Bracket-tracking is consolidated in `afterEmit` to sidestep a
  // bootstrap codegen bug with field assignment inside a match arm
  // whose scrutinee is a discriminated-union value (see the file
  // header for the work-around scope).
  afterEmit(state, tok, false)
}

func recordError(state: inout LexerState, code: in String, msg: in String, sp: in Span): Unit {
  state.diagnostics.add(errorDiagnostic(code, msg, sp))
}

// ─────────────────────────────────────────────────────────────────────────────
// Trivia: whitespace and comments.
// ─────────────────────────────────────────────────────────────────────────────
func skipBlockComment(state: inout LexerState, startP: in Position): Unit {
  // Already past the opening `/*`.
  var depth = 1
  while depth > 0 and not isAtEnd(state) {
    if peek(state) == '/' and peekAt(state, 1) == '*' {
      advance(state)
      advance(state)
      depth = depth + 1
    } else if peek(state) == '*' and peekAt(state, 1) == '/' {
      advance(state)
      advance(state)
      depth = depth - 1
    } else {
      advance(state)
    }
  }
  if depth > 0 {
    recordError(state, "L0001", "unterminated block comment", makeSpan(startP, currentPosition(state)))
  }
}

func consumeLineToString(state: inout LexerState): String {
  // Read up to (but not including) the next `\n`.  Caller is responsible
  // for the trailing newline (it becomes a normal newline-trivia event).
  var buf = ""
  while not isAtEnd(state) and peek(state) != '\n' {
    buf = buf + advanceRaw(state)
  }
  buf
}

func emitDocComment(state: inout LexerState, startP: in Position): Unit {
  // Consume the leading `///`.
  advance(state)
  advance(state)
  advance(state)
  val raw = consumeLineToString(state)
  // The bootstrap lexer trims a single leading space; replicate it.
  val text = if Str.startsWith(raw, " ") { Str.substring(raw, 1, raw.length - 1) } else { raw }
  emit(state, TDocComment(text = text), startP)
}

func emitModuleDocComment(state: inout LexerState, startP: in Position): Unit {
  advance(state)
  advance(state)
  advance(state)
  val raw = consumeLineToString(state)
  val text = if Str.startsWith(raw, " ") { Str.substring(raw, 1, raw.length - 1) } else { raw }
  emit(state, TModuleDocComment(text = text), startP)
}

/// Skip whitespace, line/block comments, and newlines, capturing each
/// run as a `Trivia` event into `state.pendingTrivia`.  Doc comments
/// (`///` and `//!`) remain real tokens emitted via `emitDocComment` /
/// `emitModuleDocComment` (which themselves flush the pending trivia
/// onto the doc-comment token's `leadingTrivia`).  Captured trivia is
/// attached to the next emitted token; see `emit` and
/// `maybeEmitStmtEnd`.
func skipTrivia(state: inout LexerState): Unit {
  while not isAtEnd(state) {
    val c = peek(state)
    if c == ' ' or c == '\t' {
      val startP = currentPosition(state)
      while not isAtEnd(state) and (peek(state) == ' ' or peek(state) == '\t') {
        val _ = advance(state)
      }
      recordTrivia(state, TKWhitespace, startP)
    } else if c == '\n' {
      val startP = currentPosition(state)
      val _ = advance(state)
      // Each '\n' is its own trivium so a formatter can preserve
      // intentional blank lines.  The STMT_END insertion logic still
      // gates on `newlinePending`, which is set per-newline below.
      state.newlinePending = true
      recordTrivia(state, TKNewline, startP)
    } else if isLineCommentStart(state) {
      consumeLineCommentOrDocComment(state)
    } else if isBlockCommentStart(state) {
      consumeBlockComment(state)
    } else {
      return
    }
  }
}

@pure
func isAsciiWhitespace(c: in Char): Bool {
  c == ' ' or c == '\t' or c == '\n'
}

@pure
func isLineCommentStart(state: in LexerState): Bool {
  peek(state) == '/' and peekAt(state, 1) == '/'
}

@pure
func isBlockCommentStart(state: in LexerState): Bool {
  peek(state) == '/' and peekAt(state, 1) == '*'
}

func consumeLineCommentOrDocComment(state: inout LexerState): Unit {
  val third = peekAt(state, 2)
  if third == '/' {
    val startP = currentPosition(state)
    emitDocComment(state, startP)
  } else if third == '!' {
    val startP = currentPosition(state)
    emitModuleDocComment(state, startP)
  } else {
    // Plain line comment — capture the run (excluding the trailing
    // newline, which the next `skipTrivia` iteration records on its
    // own as a TKNewline trivium).
    val startP = currentPosition(state)
    while not isAtEnd(state) and peek(state) != '\n' {
      val _ = advance(state)
    }
    recordTrivia(state, TKLineComment, startP)
  }
}

func consumeBlockComment(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  advance(state)   // '/'
  advance(state)   // '*'
  skipBlockComment(state, startP)
  recordTrivia(state, TKBlockComment, startP)
}

// ─────────────────────────────────────────────────────────────────────────────
// Identifiers and keywords.
// ─────────────────────────────────────────────────────────────────────────────
func lexIdentOrKeyword(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  var buf = ""
  while not isAtEnd(state) and isIdContinue(peek(state)) {
    val c = advance(state)
    buf = buf + charToString(c)
  }
  // Phase 5 §M5.1 stage 4: NFC-normalise the lexed identifier so
  // downstream stages compare canonical-equivalent spellings as
  // equal (per grammar.ebnf §1.4).  For pure ASCII identifiers
  // `Normalize` is a no-op; the cost is paid only on strings that
  // actually differ.
  val text = if buf.isNormalized() { buf } else { buf.normalize() }
  // Phase 5 §M5.1 stage 4: reject identifiers of the form `_`
  // followed by an ASCII uppercase letter — reserved for compiler-
  // generated names (grammar.ebnf §1.4, #425 item 1).  The lexeme
  // is still emitted as a TIdent so the parser can keep making
  // progress, but the name is replaced with a `__error_<offset>`
  // placeholder so it cannot collide with synthesised names like
  // `_Async` / `_StateMachine` further down the pipeline.
  if isReservedUnderscoreUpper(text) {
    recordError(state, "L0040", reservedUnderscoreUpperMessage(text), makeSpan(startP, currentPosition(state)))
    val placeholder = "__error_" + toString(startP.offset)
    emitIdentOrKeywordToken(state, placeholder, startP)
  } else {
    emitIdentOrKeywordToken(state, text, startP)
  }
}

@pure
func isAsciiUpper(c: in Char): Bool {
  c >= 'A' and c <= 'Z'
}

@pure
func isReservedUnderscoreUpper(text: in String): Bool {
  text.length >= 2 and text[0] == '_' and isAsciiUpper(text[1])
}

@pure
func reservedUnderscoreUpperMessage(text: in String): String {
  "identifier '" + text + "' is reserved (leading '_' followed by an uppercase letter)"
}

/// Decide between `TBool`, `TKeyword`, and `TIdent` for a freshly
/// scanned identifier-shaped lexeme.  Hoisted out of `lexIdentOrKeyword`
/// because the bootstrap codegen mishandles a `match` whose arms
/// dispatch through three different `emit(...)` calls; keeping the
/// branch in a top-level helper lets each `emit` call own a
/// straight-line IL frame.
func emitIdentOrKeywordToken(state: inout LexerState, lexeme: in String, startP: in Position): Unit {
  match tryKeywordFromString(lexeme) {
    case Some(kw) -> emitKeywordToken(state, kw, startP)
    case None -> emit(state, TIdent(name = lexeme), startP)
  }
}

func emitKeywordToken(state: inout LexerState, kw: in Keyword, startP: in Position): Unit {
  match kw {
    case KwTrue -> emit(state, TBool(value = true), startP)
    case KwFalse -> emit(state, TBool(value = false), startP)
    case _ -> emit(state, TKeyword(kw = kw), startP)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Numeric literals.
// ─────────────────────────────────────────────────────────────────────────────
@pure
func stripUnderscores(s: in String): String {
  // `var sb` not `var out` — `out` is a reserved keyword (parameter
  // mode), so it cannot bind a local in this dialect.
  var sb = ""
  var i = 0
  while i < s.length {
    val c = s[i]
    if c != '_' {
      sb = sb + charToString(c)
    }
    i = i + 1
  }
  sb
}

/// The integer suffix spelled exactly `text`, or `None`.
@pure
func intSuffixNamed(text: in String): Option[IntSuffix] {
  if text == "i8" {
    Some(value = I8)
  } else if text == "i16" {
    Some(value = I16)
  } else if text == "i32" {
    Some(value = I32)
  } else if text == "i64" {
    Some(value = I64)
  } else if text == "u8" {
    Some(value = U8)
  } else if text == "u16" {
    Some(value = U16)
  } else if text == "u32" {
    Some(value = U32)
  } else if text == "u64" {
    Some(value = U64)
  } else {
    None
  }
}

/// The float suffix spelled exactly `text`, or `None`.
@pure
func floatSuffixNamed(text: in String): Option[FloatSuffix] {
  if text == "f32" {
    Some(value = F32)
  } else if text == "f64" {
    Some(value = F64)
  } else {
    None
  }
}

/// The L0015 text for an unrecognised suffix `tail` on a numeric literal.
/// `kind` is the literal's kind (`decimal`, `hexadecimal`, `octal`,
/// `binary`, `float`): a based literal takes only an integer suffix and a
/// float literal only a float suffix, so each lists just the suffixes it
/// accepts.
@pure
func unknownSuffixMessage(tail: in String, kind: in String): String {
  val intSuffixes = "`i8`, `i16`, `i32`, `i64`, `u8`, `u16`, `u32`, `u64`"
  if kind == "decimal" {
    "unrecognised numeric suffix `" + tail + "`; valid suffixes are " + intSuffixes + ", `f32` and `f64`"
  } else if kind == "float" {
    "unrecognised suffix `" + tail + "` on a float literal; valid float suffixes are `f32` and `f64`"
  } else {
    "unrecognised suffix `" + tail + "` on a " + kind + " integer literal; valid suffixes are " + intSuffixes
  }
}

/// The L0016 text for a radix prefix (`0x`, as spelled) with no digit after it.
@pure
func emptyRadixMessage(prefix: in String, kind: in String): String {
  "radix prefix `" + prefix + "` has no " + kind + " digits after it"
}

/// Consume a literal's suffix: an ASCII letter followed by letters, digits
/// and underscores.  The whole run is the suffix, so `100xyz` and `1u8_x`
/// are one literal with a bad suffix rather than a literal glued to an
/// identifier.  Empty when no letter follows the digits.
func lexNumericSuffix(state: inout LexerState): String {
  var tail = ""
  if not isAtEnd(state) and isAsciiAlpha(peek(state)) {
    while not isAtEnd(state) and (isAsciiAlpha(peek(state)) or isDigitChar(peek(state)) or peek(state) == '_') {
      tail = tail + charToString(advance(state))
    }
  }
  tail
}

/// Parse a digit string in the given base as an unsigned 64-bit
/// magnitude (the `u64` suffix, #7839).  A value from 2^63 to 2^64-1 is
/// returned as its 64-bit two's-complement pattern, so
/// `18446744073709551615u64` yields -1.  Returns `None` above 2^64-1, on
/// empty input, or on a character outside the base's digit set.
///
/// The magnitude is accumulated as two 32-bit limbs held in `Long`s so no
/// intermediate product can overflow (every limb stays below 2^32 and
/// `base` is at most 16).
@pure
func parseDigitsU64(body: in String, base: in Int): Option[Long] {
  if body.length == 0 {
    return None
  }
  val baseL = base.toLong()
  val two32: Long = 4294967296i64
  var hi: Long = 0i64
  var lo: Long = 0i64
  var bad = false
  var i = 0
  while i < body.length and not bad {
    val d = digitValue(body[i])
    if d < 0 or d >= base {
      bad = true
    } else {
      val t = lo * baseL + d.toLong()
      lo = t % two32
      hi = hi * baseL + t / two32
      if hi >= two32 {
        bad = true
      }
    }
    i = i + 1
  }
  if bad {
    None
  } else if hi >= 2147483648i64 {
    Some(value = (hi - two32) * two32 + lo)
  } else {
    Some(value = hi * two32 + lo)
  }
}

/// The largest magnitude a narrow unsigned suffix admits, or `None` for
/// every other suffix.  `u64` is range-checked by `parseDigitsU64`.
@pure
func unsignedSuffixMax(suffix: in IntSuffix): Option[Long] {
  match suffix {
    case U8 -> Some(value = 255i64)
    case U16 -> Some(value = 65535i64)
    case U32 -> Some(value = 4294967295i64)
    case _ -> None
  }
}

/// The largest value a signed suffix (or an unsuffixed literal, whose
/// widest type is `Long`) admits, or `None` for an unsigned suffix.
@pure
func signedSuffixMax(suffix: in IntSuffix): Option[Long] {
  match suffix {
    case I8 -> Some(value = 127i64)
    case I16 -> Some(value = 32767i64)
    case I32 -> Some(value = 2147483647i64)
    case I64 -> Some(value = 9223372036854775807i64)
    case NoIntSuffix -> Some(value = 9223372036854775807i64)
    case _ -> None
  }
}

/// The decimal spelling of a signed suffix's minimum, for diagnostics.
/// `Long.MinValue`'s magnitude is not a `Long`, so the text is spelled out.
@pure
func signedSuffixMinText(suffix: in IntSuffix): String {
  match suffix {
    case I8 -> "-128"
    case I16 -> "-32768"
    case I32 -> "-2147483648"
    case _ -> "-9223372036854775808"
  }
}

/// The source spelling of an integer suffix, for diagnostics.
@pure
func intSuffixSpelling(suffix: in IntSuffix): String {
  match suffix {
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

/// Outcome of parsing an integer literal's digits against its suffix.
union IntLiteralValue {
  case IntLitOk(value: Long)
  /// The magnitude is one past a signed type's maximum: the absolute
  /// value of its minimum (`128i8`, `2147483648i32`,
  /// `9223372036854775808`).  It is well-formed only as the direct operand
  /// of a unary minus, so the lexer reports L0010 (`message`) and the
  /// parser cancels it when it builds that negation (#425, #7847).
  /// `value` is the magnitude, carried as `Long.MinValue`'s pattern for
  /// `i64` and unsuffixed literals.
  case IntLitMinMagnitude(value: Long, message: String)
  /// The digits do not form a value that fits the suffix's type.
  /// `message` is the L0010 text.
  case IntLitOutOfRange(message: String)
}

/// Parse an integer literal body (underscores already stripped) in
/// `base` against `suffix`.  The body is a magnitude in every base, never
/// a bit pattern: `0xFFi8` is 255, out of `i8`'s range.
///
/// - `u64` takes the full unsigned 64-bit range, carrying a value from
///   2^63 to 2^64-1 as its two's-complement pattern (#7839).
/// - `u8`/`u16`/`u32` are bounded by their type's maximum.
/// - `i8`/`i16`/`i32`/`i64` are bounded by their signed maximum, and an
///   unsuffixed literal by `Long`'s (#7847).  The magnitude one past that
///   maximum is `IntLitMinMagnitude`: legal only under a unary minus.
@pure
func parseIntLiteralValue(body: in String, base: in Int, suffix: in IntSuffix): IntLiteralValue {
  match signedSuffixMax(suffix) {
    case Some(maxV) -> {
      val minText = signedSuffixMinText(suffix)
      val rangeText = minText + " ..= " + toString(maxV)
      val typeText = match suffix { case NoIntSuffix -> "`Long`"; case _ -> "`" + intSuffixSpelling(suffix) + "`" }
      val outOfRange = IntLitOutOfRange(message = "integer literal out of range for " + typeText + " (" + rangeText + ")")
      // The minimum's magnitude; `Long.MinValue`'s is its own pattern.
      val minMagnitude = if maxV == 9223372036854775807i64 { -9223372036854775808i64 } else { maxV + 1i64 }
      match parseDigitsU64(body, base) {
        case None -> outOfRange
        // A `Long` pattern below zero is a magnitude above Long.MaxValue.
        case Some(v) -> if v >= 0i64 and v <= maxV {
          IntLitOk(value = v)
        } else if v == minMagnitude {
          IntLitMinMagnitude(
            value = v,
            message = "integer literal out of range for " + typeText + " (" + rangeText +
              "); its magnitude is well-formed only as the operand of a unary minus, as in `" +
              minText +
              intSuffixSpelling(suffix) +
              "`"
          )
        } else {
          outOfRange
        }
      }
    }
    case None -> match parseDigitsU64(body, base) {
      case None -> IntLitOutOfRange(
        message = "integer literal out of range for `" + intSuffixSpelling(suffix) +
          "` (0 ..= " +
          unsignedMaxText(suffix) +
          ")"
      )
      case Some(v) -> match unsignedSuffixMax(suffix) {
        case None -> IntLitOk(value = v)
        case Some(maxV) -> {
          // A `Long` pattern below zero is a magnitude above 2^63-1, which
          // is above every narrow unsigned maximum.
          if v < 0i64 or v > maxV {
            IntLitOutOfRange(
              message = "integer literal out of range for `" + intSuffixSpelling(suffix) + "` (0 ..= " + toString(maxV) + ")"
            )
          } else {
            IntLitOk(value = v)
          }
        }
      }
    }
  }
}

/// The decimal spelling of an unsigned suffix's maximum, for diagnostics.
@pure
func unsignedMaxText(suffix: in IntSuffix): String {
  match unsignedSuffixMax(suffix) {
    case Some(maxV) -> toString(maxV)
    case None -> "18446744073709551615"
  }
}

/// The index in `raw` (digits and `_` separators) of the first digit that is
/// not valid in `base`, or -1.
@pure
func firstInvalidDigit(raw: in String, base: in Int): Int {
  var i = 0
  while i < raw.length {
    val c = raw[i]
    if c != '_' {
      val d = digitValue(c)
      if d < 0 or d >= base {
        return i
      }
    }
    i = i + 1
  }
  -1
}

/// The L0017 text for digit `digit` in a literal of base `base`.
@pure
func invalidDigitMessage(digit: in String, base: in Int, kind: in String): String {
  val valid = if base == 2 { "`0` and `1`" } else { "`0` to `7`" }
  "digit `" + digit + "` is not valid in a " + kind + " literal (base " + toString(base) + "); valid digits are " +
    valid
}

/// Lex a `0x`/`0o`/`0b` literal.  A prefix with no digit after it (`0x`,
/// `0b___`) is L0016 on the prefix alone: the literal has no value to
/// range-check, so no L0010 follows, and any suffix after it (`0xu8`,
/// `0xzz`) is consumed into the token without an L0015, since a suffix on a
/// literal with no digits says nothing more about the mistake (#7899).
func lexBasedInt(state: inout LexerState, startP: in Position, base: in Int): Unit {
  // Already at the leading `0`; consume it plus the base char.
  advance(state)        // '0'
  advance(state)        // 'x' / 'o' / 'b'
  val prefixEnd = currentPosition(state)
  var raw = ""
  var keepReading = true
  while keepReading and not isAtEnd(state) {
    val c = peek(state)
    // A decimal digit outside a binary or octal base (`0b12`) stays in the
    // body so the digit parse rejects it, rather than starting a suffix.
    val ok = if base == 16 { isHexDigitChar(c) } else { isDigitChar(c) }
    if ok or c == '_' {
      advance(state)
      raw = raw + charToString(c)
    } else {
      keepReading = false
    }
  }
  val suffixP = currentPosition(state)
  val tail = lexNumericSuffix(state)
  val body = stripUnderscores(raw)
  val kind = if base == 16 { "hexadecimal" } else if base == 8 { "octal" } else { "binary" }
  val sfx = if tail.length == 0 { Some(value = NoIntSuffix) } else { intSuffixNamed(tail) }
  if body.length == 0 {
    val prefix = sourceSlice(state, posIndex(state, startP), posIndex(state, prefixEnd))
    recordError(state, "L0016", emptyRadixMessage(prefix, kind), makeSpan(startP, prefixEnd))
    val suffix = match sfx { case Some(s) -> s; case None -> NoIntSuffix }
    emit(state, TInt(value = 0i64, suffix = suffix, raw = sourceSlice(state, posIndex(state, startP), state.pos)), startP)
    return
  }
  val badAt = firstInvalidDigit(raw, base)
  if badAt >= 0 {
    val digitP = Position(
      offset = startP.offset + 2 + badAt,
      line = startP.line,
      column = startP.column + 2 + badAt,
      fileId = startP.fileId
    )
    val digitEnd = Position(
      offset = digitP.offset + 1,
      line = digitP.line,
      column = digitP.column + 1,
      fileId = digitP.fileId
    )
    recordError(state, "L0017", invalidDigitMessage(charToString(raw[badAt]), base, kind), makeSpan(digitP, digitEnd))
    val suffix = match sfx { case Some(s) -> s; case None -> NoIntSuffix }
    emit(state, TInt(value = 0i64, suffix = suffix, raw = sourceSlice(state, posIndex(state, startP), state.pos)), startP)
    return
  }
  match sfx {
    case None -> {
      recordError(state, "L0015", unknownSuffixMessage(tail, kind), makeSpan(suffixP, currentPosition(state)))
      emitIntLiteral(state, startP, parseIntLiteralValue(body, base, NoIntSuffix), NoIntSuffix, false)
    }
    case Some(suffix) -> emitIntLiteral(state, startP, parseIntLiteralValue(body, base, suffix), suffix, true)
  }
}

/// Emit an integer literal token for a parsed value.  With `report`, an
/// out-of-range value is L0010; without it (the suffix was already
/// reported as L0015) the token is emitted silently so one typo yields one
/// diagnostic.
func emitIntLiteral(
  state: inout LexerState,
  startP: in Position,
  parsed: in IntLiteralValue,
  suffix: in IntSuffix,
  report: in Bool,
): Unit {
  val raw = sourceSlice(state, posIndex(state, startP), state.pos)
  match parsed {
    case IntLitOk(v) -> emit(state, TInt(value = v, suffix = suffix, raw = raw), startP)
    // The minimum's magnitude (`9223372036854775808`, `128i8`) is only
    // well-formed under a unary minus; the parser cancels this L0010 when
    // it builds that negation (#425 item 5, #1174, #7847).
    case IntLitMinMagnitude(v, msg) -> {
      if report {
        recordError(state, "L0010", msg, makeSpan(startP, currentPosition(state)))
      }
      emit(state, TInt(value = v, suffix = suffix, raw = raw), startP)
    }
    case IntLitOutOfRange(msg) -> {
      if report {
        recordError(state, "L0010", msg, makeSpan(startP, currentPosition(state)))
      }
      emit(state, TInt(value = 0i64, suffix = suffix, raw = raw), startP)
    }
  }
}

@pure
func parseDoubleLiteral(body: in String): Option[Double] {
  // Hand-roll a permissive decimal-float parser:
  //   `[0-9]+ ('.' [0-9]+)? ([eE][+-]?[0-9]+)?`
  // The bootstrap lexer delegates to `Double.TryParse(InvariantCulture)`;
  // mirror the same accepted shape so the two lexers stay aligned.
  if body.length == 0 {
    return None
  }
  var i = 0
  var sawDigit = false
  // Integer part.
  while i < body.length and isDigitChar(body[i]) {
    sawDigit = true
    i = i + 1
  }
  // Fractional part.
  if i < body.length and body[i] == '.' {
    i = i + 1
    var fracDigits = false
    while i < body.length and isDigitChar(body[i]) {
      fracDigits = true
      sawDigit = true
      i = i + 1
    }
    if not fracDigits {
      return None
    }
  }
  // Exponent.
  if i < body.length and (body[i] == 'e' or body[i] == 'E') {
    i = i + 1
    if i < body.length and (body[i] == '+' or body[i] == '-') {
      i = i + 1
    }
    var expDigits = false
    while i < body.length and isDigitChar(body[i]) {
      expDigits = true
      i = i + 1
    }
    if not expDigits {
      return None
    }
  }
  if not sawDigit {
    return None
  }
  if i != body.length {
    return None
  }
  // The shape is validated above; delegate the decimal->double conversion to
  // the overflow-safe, correctly-rounded host parser (Double.Parse with
  // InvariantCulture), matching the bootstrap lexer.  The previous hand-rolled
  // left-to-right accumulation (`value + digit*fracMul`, repeated `*10.0`) was
  // NOT correctly rounded — `0.3` compiled to 0.30000000000000004, and a large
  // exponent (`1e999999999`) spun the scaling loop ~10^9 times, hanging the
  // compiler.  parseOptDouble is correctly rounded and returns Infinity for an
  // out-of-range exponent instantly.
  parseOptDouble(body)
}

// ── binary32 literal values ─────────────────────────────────────────────────
// A `Float` literal is the decimal text rounded to the nearest IEEE 754
// binary32 value, ties to even (D155).  It is computed once here, as the
// `Double` that holds that binary32 value exactly, so every backend narrows
// a literal it can represent exactly and no backend re-rounds.
//
// Rounding the already correctly rounded binary64 value `v` to binary32 is
// correct except when `v` lands exactly on a binary32 halfway point: the
// decimal text may lie on either side of it (double rounding).  That case
// is decided by comparing the decimal text with the halfway point exactly.
/// The value of the float literal `raw` (its source spelling, underscores
/// and no suffix allowed) as a `Float`: `v`, its binary64 value, rounded to
/// binary32 and returned as the `Double` holding that value exactly.
pub func float32LiteralValue(raw: in String, v: in Double): Double {
  roundToFloat32(stripUnderscores(raw), v)
}

func roundToFloat32(text: in String, v: in Double): Double {
  if v != v or v == 0.0 {
    return v
  }
  val neg = v < 0.0
  val a = if neg { 0.0 - v } else { v }
  val maxDouble = 1.7976931348623157e308
  val infinity = maxDouble * 2.0
  if a > maxDouble {
    return v
  }
  var e = 0
  var p = 1.0
  if a >= 1.0 {
    while p * 2.0 <= a {
      p = p * 2.0
      e = e + 1
    }
  } else {
    while p > a {
      p = p * 0.5
      e = e - 1
    }
  }
  if e > 127 {
    return withSign(neg, infinity)
  }
  // Binary32 has 24 significant bits and its smallest exponent is -126, so
  // the spacing of binary32 values near `a` is 2^(ex - 23).
  val ex = if e < -126 { -126 } else { e }
  val ulp = powerOfTwo(ex - 23)
  val q = a / ulp
  val fl = q.toLong().toDouble()
  val r = q - fl
  var m = fl
  if r > 0.5 {
    m = fl + 1.0
  } else if r == 0.5 {
    val halfway = fl.toLong() * 2i64 + 1i64
    val c = compareDecimalToDyadic(text, halfway, ex - 24)
    if c > 0 or (c == 0 and fl.toLong() % 2i64 == 1i64) {
      m = fl + 1.0
    }
  }
  val res = m * ulp
  if res >= powerOfTwo(128) {
    return withSign(neg, infinity)
  }
  withSign(neg, res)
}

func withSign(neg: in Bool, x: in Double): Double = if neg { 0.0 - x } else { x }

// 2^n as a Double, for -1074 <= n <= 1023.
func powerOfTwo(n: in Int): Double {
  var x = 1.0
  var i = 0
  if n >= 0 {
    while i < n {
      x = x * 2.0
      i = i + 1
    }
  } else {
    while i > n {
      x = x * 0.5
      i = i - 1
    }
  }
  x
}

// The sign of (the decimal number `text`) - n * 2^k: -1, 0 or 1.  `text` is
// an unsigned decimal float literal without underscores or suffix.
func compareDecimalToDyadic(text: in String, n: in Long, k: in Int): Int {
  // The literal as an integer digit string times 10^scale.
  var mantissa = text
  var exponent = 0
  var ei = 0
  while ei < text.length {
    if text[ei] == 'e' or text[ei] == 'E' {
      mantissa = Str.substring(text, 0, ei)
      val expRaw = Str.substring(text, ei + 1, text.length - ei - 1)
      val expText = if Str.startsWith(expRaw, "+") { Str.substring(expRaw, 1, expRaw.length - 1) } else { expRaw }
      exponent = match tryParseInt(expText) { case Ok(x) -> x; case Err(_) -> 0 }
      ei = text.length
    } else {
      ei = ei + 1
    }
  }
  var litDigits = ""
  var fracDigits = 0
  var seenPoint = false
  var mi = 0
  while mi < mantissa.length {
    val ch = mantissa[mi]
    if ch == '.' {
      seenPoint = true
    } else {
      litDigits = litDigits + charToString(ch)
      if seenPoint {
        fracDigits = fracDigits + 1
      }
    }
    mi = mi + 1
  }
  val litScale = exponent - fracDigits
  // n * 2^k as an integer digit string times 10^scale: n * 2^k when k >= 0,
  // and n * 5^-k * 10^k otherwise.
  val digits: List[Int] = newList()
  var nv = n
  if nv == 0i64 {
    digits.add(0)
  }
  while nv > 0i64 {
    digits.add((nv % 10i64).toInt())
    nv = nv / 10i64
  }
  val factor = if k >= 0 { 2 } else { 5 }
  val times = if k >= 0 { k } else { 0 - k }
  var ti = 0
  while ti < times {
    var carry = 0
    var di = 0
    while di < digits.count {
      val prod = digits[di] * factor + carry
      digits[di] = prod % 10
      carry = prod / 10
      di = di + 1
    }
    while carry > 0 {
      digits.add(carry % 10)
      carry = carry / 10
    }
    ti = ti + 1
  }
  var dyDigits = ""
  var bi = digits.count - 1
  while bi >= 0 {
    dyDigits = dyDigits + toString(digits[bi])
    bi = bi - 1
  }
  val dyScale = if k >= 0 { 0 } else { k }
  compareScaledDecimals(litDigits, litScale, dyDigits, dyScale)
}

// The sign of (a * 10^aScale) - (b * 10^bScale) for non-negative integer
// digit strings `a` and `b`.
func compareScaledDecimals(a: in String, aScale: in Int, b: in String, bScale: in Int): Int {
  val na = trimLeadingZeros(a)
  val nb = trimLeadingZeros(b)
  if na.length == 0 and nb.length == 0 {
    return 0
  }
  if na.length == 0 {
    return -1
  }
  if nb.length == 0 {
    return 1
  }
  // Magnitude: the position of the leading digit.
  val magA = na.length + aScale
  val magB = nb.length + bScale
  if magA != magB {
    return if magA > magB { 1 } else { -1 }
  }
  val len = if na.length > nb.length { na.length } else { nb.length }
  var i = 0
  while i < len {
    val da = if i < na.length { na[i].toInt() - '0'.toInt() } else { 0 }
    val db = if i < nb.length { nb[i].toInt() - '0'.toInt() } else { 0 }
    if da != db {
      return if da > db { 1 } else { -1 }
    }
    i = i + 1
  }
  0
}

func trimLeadingZeros(s: in String): String {
  var i = 0
  while i < s.length and s[i] == '0' {
    i = i + 1
  }
  Str.substring(s, i, s.length - i)
}

func lexDecimalNumber(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  // Detect an illegal C-style leading-zero decimal (e.g. `0755`).  A
  // bare `0`, `0.5`, `0e1`, `0_` are fine.
  val leadingZero = peek(state) == '0' and isDigitChar(peekAt(state, 1))
  var raw = ""
  while not isAtEnd(state) and (isDigitChar(peek(state)) or peek(state) == '_') {
    raw = raw + charToString(advance(state))
  }
  var isFloat = false
  // Fractional part — only if a digit follows the `.` (so `1..5` parses
  // as 1, .., 5, matching the bootstrap lexer).
  if peek(state) == '.' and isDigitChar(peekAt(state, 1)) {
    isFloat = true
    raw = raw + charToString(advance(state))
    while not isAtEnd(state) and (isDigitChar(peek(state)) or peek(state) == '_') {
      raw = raw + charToString(advance(state))
    }
  }
  if peek(state) == 'e' or peek(state) == 'E' {
    isFloat = true
    raw = raw + charToString(advance(state))
    if peek(state) == '+' or peek(state) == '-' {
      raw = raw + charToString(advance(state))
    }
    while not isAtEnd(state) and (isDigitChar(peek(state)) or peek(state) == '_') {
      raw = raw + charToString(advance(state))
    }
  }
  val suffixP = currentPosition(state)
  val tail = lexNumericSuffix(state)
  val floatSfx = floatSuffixNamed(tail)
  val isFloatSfx = match floatSfx { case Some(_) -> true; case None -> false }
  if isFloat or isFloatSfx {
    val suffix = match floatSfx { case Some(fs) -> fs; case None -> NoFloatSuffix }
    match parseDoubleLiteral(stripUnderscores(raw)) {
      case Some(v) -> {
        if tail.length > 0 and not isFloatSfx {
          recordError(state, "L0015", unknownSuffixMessage(tail, "float"), makeSpan(suffixP, currentPosition(state)))
        }
        val fv = match suffix { case F32 -> roundToFloat32(stripUnderscores(raw), v); case _ -> v }
        emit(state, TFloat(value = fv, suffix = suffix, raw = sourceSlice(state, posIndex(state, startP), state.pos)), startP)
      }
      // A malformed body (`1e`, `2e+`) is the one diagnostic: whatever
      // follows an exponent with no digits is not a separate suffix error.
      case None -> {
        recordError(state, "L0011", "invalid float literal", makeSpan(startP, currentPosition(state)))
        emit(
          state,
          TFloat(value = 0.0, suffix = suffix, raw = sourceSlice(state, posIndex(state, startP), state.pos)),
          startP
        )
      }
    }
  } else {
    val stripped = stripUnderscores(raw)
    if leadingZero {
      recordError(
        state,
        "L0012",
        "leading-zero decimal integers are not permitted; use 0o for octal",
        makeSpan(startP, currentPosition(state))
      )
    }
    val intSfx = if tail.length == 0 { Some(value = NoIntSuffix) } else { intSuffixNamed(tail) }
    match intSfx {
      case None -> {
        recordError(state, "L0015", unknownSuffixMessage(tail, "decimal"), makeSpan(suffixP, currentPosition(state)))
        emitIntLiteral(state, startP, parseIntLiteralValue(stripped, 10, NoIntSuffix), NoIntSuffix, false)
      }
      case Some(suffix) -> emitIntLiteral(state, startP, parseIntLiteralValue(stripped, 10, suffix), suffix, true)
    }
  }
}

func lexNumber(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  if peek(state) == '0' {
    val n1 = peekAt(state, 1)
    if n1 == 'x' or n1 == 'X' {
      lexBasedInt(state, startP, 16)
      return
    } else if n1 == 'o' or n1 == 'O' {
      lexBasedInt(state, startP, 8)
      return
    } else if n1 == 'b' or n1 == 'B' {
      lexBasedInt(state, startP, 2)
      return
    }
  }
  lexDecimalNumber(state)
}

// ─────────────────────────────────────────────────────────────────────────────
// Character and string literals.
//
// String literals (plain, interpolated, triple-quoted) accept non-BMP
// `\u{…}` escapes by emitting a UTF-16 surrogate pair into the text
// buffer.  Char literals reject non-BMP (Char is a single UTF-16 code
// unit; L0022 is emitted).
// ─────────────────────────────────────────────────────────────────────────────
@pure
func decodeEscape(c: in Char): Option[Char] {
  match c {
    case 'n' -> Some(value = '\n')
    case 'r' -> Some(value = '\r')
    case 't' -> Some(value = '\t')
    case '\\' -> Some(value = '\\')
    case '\'' -> Some(value = '\'')
    case '"' -> Some(value = '"')
    case '0' -> Some(value = '\u{0000}')
    case '$' -> Some(value = '$')
    case _ -> None
  }
}

// The runtime failure texts for the `Char` invariant (docs/01 §2.1: a
// `Char` is a BMP scalar value, never a surrogate half), shared by the
// MSIL, JVM and native backends so every target reports the same thing
// (D-progress-1006).  `s[i]` on a surrogate unit:
pub func stringIndexSurrogateMessage(): String {
  "string index: the code unit at this index is a UTF-16 surrogate, which is not a Char; " +
    "use s.codeUnitAt(i) or Std.String.codePointAt(s, i)"
}

// A `char` returned across the auto-FFI boundary that is a surrogate half
// (#8225); shared by the MSIL and JVM backends:
pub func autoFfiSurrogateCharMessage(): String {
  "auto-FFI: the returned char is a UTF-16 surrogate, which is not a Char (docs/01 section 2.1)"
}

// `.toChar()` on a value that is not a BMP scalar value:
pub func toCharRangeMessage(): String {
  "toChar: value out of range [0, 65535] or in the UTF-16 surrogate range [55296, 57343]"
}

// `.toNat()` on a negative value (or NaN); `Nat` is a non-negative `Long`
// (docs/01 §2.1).  Shared by the MSIL and native backends.
pub func toNatRangeMessage(): String {
  "toNat: value must be non-negative"
}

// Convert a BMP scalar value (UTF-16 code unit, 0..0xFFFF) to a Char.
// Rejects the surrogate range (0xD800..0xDFFF): surrogate code points
// are not valid Unicode scalar values (Unicode §3.9).
@pure
func longToChar(v: in Long): Char {
  if v < 0i64 or v > 65535i64 or (v >= 55296i64 and v <= 57343i64) {
    '\u{fffd}'
  } else {
    CharHost.hostIntToChar(v.toInt())
  }
}

@pure
func charCodepoint(c: in Char): Int {
  CharHost.hostCharToInt(c)
}

/// Convert a non-BMP Unicode scalar (0x10000..0x10FFFF) to its String
/// encoding (a UTF-16 surrogate pair).  Goes through
/// `Std.Encoding.codepointToString` rather than building two surrogate
/// `Char`s, which the `Char` invariant forbids (D-progress-1006).
/// Caller must ensure `v` is in the non-BMP range.
@pure
func nonBmpToSurrPairString(v: in Long): String {
  Encoding.codepointToString(v.toInt())
}

/// Consume one escape-sequence body just past the opening backslash,
/// for **char literal** contexts.  Returns the decoded Char (or U+FFFD
/// on error).  Non-BMP `\u{…}` escapes are rejected with L0022.
func lexEscape(state: inout LexerState, startP: in Position): Char {
  if isAtEnd(state) {
    return '\u{fffd}'
  }
  if isSurrogateUnitAt(state.source, state.pos) {
    // `'\😀'`: whatever the escape, a supplementary-plane character cannot
    // be a `Char`.
    consumeSurrogatePair(state)
    recordError(
      state,
      "L0022",
      "non-BMP character (>U+FFFF) cannot appear in a char literal; use a string literal",
      makeSpan(startP, currentPosition(state))
    )
    return '\u{fffd}'
  }
  val c = advance(state)
  if c == 'u' {
    return lexUnicodeEscape(state, startP)
  }
  match decodeEscape(c) {
    case Some(d) -> d
    case None -> c
  }
}

/// Consume one escape-sequence body just past the opening backslash,
/// for **string literal** contexts.  Returns the decoded String (one
/// code unit for BMP, two for non-BMP surrogate pairs).
func lexEscapeString(state: inout LexerState, startP: in Position): String {
  if isAtEnd(state) {
    return "�"
  }
  if isSurrogateUnitAt(state.source, state.pos) {
    // A backslash before a supplementary-plane character is not a recognised
    // escape; like any other it yields the character itself, kept whole.
    return consumeSurrogatePair(state)
  }
  val c = advance(state)
  if c == 'u' {
    return lexUnicodeEscapeToString(state, startP)
  }
  match decodeEscape(c) {
    case Some(d) -> charToString(d)
    case None -> charToString(c)
  }
}

/// Parse the hex body of a `\u{...}` escape shared by both the char and
/// string lexing contexts.  Validates brace syntax, digit count/range, and
/// rejects the UTF-16 surrogate range (`\u{D800}`..`\u{DFFF}`, L0023) —
/// every check that does not depend on whether the caller is a char literal
/// (which cannot represent non-BMP scalars) or a string (which encodes them
/// as a surrogate pair).  Records a diagnostic and returns `None` for any
/// malformed input; `Some(v)` for any valid Unicode scalar value, BMP or
/// non-BMP — callers still branch on `v > 65535i64` to pick their
/// context-specific non-BMP handling.
///
/// The leading `\u` has already been consumed by the caller.
func lexUnicodeEscapeValue(state: inout LexerState, startP: in Position): Option[Long] {
  if peek(state) != '{' {
    recordError(state, "L0021", "expected '{' after \\u", makeSpan(startP, currentPosition(state)))
    return None
  }
  advance(state)   // '{'
  var hexBody = ""
  var n = 0
  while not isAtEnd(state) and peek(state) != '}' and n < 6 {
    hexBody = hexBody + charToString(advance(state))
    n = n + 1
  }
  if peek(state) != '}' {
    if n == 6 {
      // Hit the 6-digit cap without seeing `}` — the escape is
      // overlong, not unterminated.  Consume trailing hex digits up
      // to a 16-char cap (large enough for any plausible overlong
      // escape while keeping the lexer from bleeding past the next
      // token on garbage input) then the closing `}` so the lexer
      // resyncs at the brace.  Restricting the resync to hex digits
      // means a stray non-hex character stops resync immediately and
      // produces a tighter diagnostic span.
      var extra = 0
      while not isAtEnd(state) and peek(state) != '}' and extra < 16 and isHexDigitChar(peek(state)) {
        advance(state)
        extra = extra + 1
      }
      if peek(state) == '}' {
        advance(state)
      }
      recordError(
        state,
        "L0022",
        "overlong unicode escape (must be 1-6 hex digits, <= U+10FFFF)",
        makeSpan(startP, currentPosition(state))
      )
    } else {
      recordError(state, "L0021", "unterminated unicode escape", makeSpan(startP, currentPosition(state)))
    }
    return None
  }
  advance(state)   // '}'
  if n == 0 {
    recordError(
      state,
      "L0022",
      "empty unicode escape (\\u{} requires 1-6 hex digits)",
      makeSpan(startP, currentPosition(state))
    )
    return None
  }
  match parseDigitsU64(hexBody, 16) {
    case Some(v) -> {
      if v < 0i64 or v > 1114111i64 {
        recordError(
          state,
          "L0022",
          "invalid unicode escape (must be 1-6 hex digits, <= U+10FFFF)",
          makeSpan(startP, currentPosition(state))
        )
        None
      } else if v >= 55296i64 and v <= 57343i64 {
        // Surrogate range U+D800..U+DFFF: not a valid Unicode scalar value (L0023).
        recordError(
          state,
          "L0023",
          "invalid unicode escape (surrogate range U+D800..U+DFFF is not a valid scalar)",
          makeSpan(startP, currentPosition(state))
        )
        None
      } else {
        Some(value = v)
      }
    }
    case None -> {
      recordError(
        state,
        "L0022",
        "invalid unicode escape (must be 1-6 hex digits)",
        makeSpan(startP, currentPosition(state))
      )
      None
    }
  }
}

/// Lex a `\u{...}` Unicode escape in a **char literal** context.
///
/// Decodes BMP scalar values (`\u{0}`..`\u{FFFF}`, excluding the
/// surrogate range `\u{D800}`..`\u{DFFF}`) to a single `Char`.
/// Non-BMP scalars (`\u{10000}`..`\u{10FFFF}`) cannot fit in a single
/// UTF-16 code unit and are rejected with L0022.  For string contexts
/// use `lexUnicodeEscapeToString` which emits a surrogate pair instead.
///
/// The leading `\u` has already been consumed by the caller.
func lexUnicodeEscape(state: inout LexerState, startP: in Position): Char {
  match lexUnicodeEscapeValue(state, startP) {
    case None -> '\u{fffd}'
    case Some(v) -> {
      if v > 65535i64 {
        // Non-BMP scalar: cannot appear in a char literal (Char is a
        // single UTF-16 code unit).  L0022; substitute U+FFFD.
        recordError(
          state,
          "L0022",
          "non-BMP unicode escape (>U+FFFF) cannot appear in a char literal",
          makeSpan(startP, currentPosition(state))
        )
        '\u{fffd}'
      } else {
        longToChar(v)
      }
    }
  }
}

/// Lex a `\u{...}` Unicode escape in a **string** context.
///
/// Identical to `lexUnicodeEscape` except non-BMP scalars
/// (`\u{10000}`..`\u{10FFFF}`) are accepted and emitted as a UTF-16
/// surrogate pair (two-code-unit String) rather than rejected.
/// The surrogate range (`\u{D800}`..`\u{DFFF}`) is still rejected
/// with L0023.
///
/// The leading `\u` has already been consumed by the caller.
func lexUnicodeEscapeToString(state: inout LexerState, startP: in Position): String {
  match lexUnicodeEscapeValue(state, startP) {
    case None -> "�"
    case Some(v) -> {
      if v > 65535i64 {
        // Non-BMP scalar: emit as a UTF-16 surrogate pair.
        nonBmpToSurrPairString(v)
      } else {
        charToString(longToChar(v))
      }
    }
  }
}

func lexCharLiteral(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  advance(state)   // opening '
  if isAtEnd(state) {
    recordError(state, "L0024", "unterminated character literal", makeSpan(startP, currentPosition(state)))
    emit(state, TChar(codepoint = 0xFFFD), startP)
    return
  }
  val ch = readCharLiteralBody(state, startP)
  if peek(state) == '\'' {
    advance(state)
  } else {
    recordError(state, "L0024", "unterminated character literal", makeSpan(startP, currentPosition(state)))
  }
  emit(state, TChar(codepoint = charCodepoint(ch)), startP)
}

/// Read the single-char body of a `'…'` literal — either an escape
/// sequence beginning with `\` or one literal char.  Lifted out of
/// `lexCharLiteral` so the conditional `val ch = if … { … } else { … }`
/// shape doesn't sit alongside other state-mutating statements (the
/// bootstrap codegen mishandles that combination on inout-record
/// receivers).
func readCharLiteralBody(state: inout LexerState, startP: in Position): Char {
  if peek(state) == '\\' {
    advance(state)    // consume the backslash
    lexEscape(state, startP)
  } else if isSurrogateUnitAt(state.source, state.pos) {
    // A supplementary-plane character typed directly into a char literal
    // (`'😀'`): it is two UTF-16 code units, and a `Char` holds one BMP
    // scalar value.  Consume the whole pair so the closing quote is found.
    consumeSurrogatePair(state)
    recordError(
      state,
      "L0022",
      "non-BMP character (>U+FFFF) cannot appear in a char literal; use a string literal",
      makeSpan(startP, currentPosition(state))
    )
    '\u{fffd}'
  } else {
    advance(state)
  }
}

/// Consume the surrogate unit at the cursor, and its low-surrogate partner
/// when the unit is a high surrogate followed by one.  Returns the consumed
/// source text.
func consumeSurrogatePair(state: inout LexerState): String {
  val startOffset = state.pos
  val hi = Str.codeUnitAt(state.source, state.pos)
  advance(state)
  if hi <= 56319 and not isAtEnd(state) {
    val lo = Str.codeUnitAt(state.source, state.pos)
    if lo >= 56320 and lo <= 57343 {
      advance(state)
    }
  }
  sourceSlice(state, startOffset, state.pos)
}

func lexStringLiteral(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  advance(state)   // opening "
  var buf = ""
  var terminated = false
  while not terminated and not isAtEnd(state) {
    val c = peek(state)
    if c == '"' {
      advance(state)
      terminated = true
    } else if c == '\\' {
      advance(state)
      buf = buf + lexEscapeString(state, startP)
    } else if c == '\n' {
      recordError(
        state,
        "L0025",
        "unterminated string literal (newline before closing \")",
        makeSpan(startP, currentPosition(state))
      )
      terminated = true
    } else {
      buf = buf + advanceRaw(state)
    }
  }
  if not terminated {
    recordError(state, "L0025", "unterminated string literal", makeSpan(startP, currentPosition(state)))
  }
  emit(state, TString(text = buf), startP)
}

// ─────────────────────────────────────────────────────────────────────────────
// String interpolation, triple-quoted, and raw strings (Phase 5 §M5.1
// stage 3).  Mirrors `compiler/src/Lyric.Lexer/Lexer.fs` 1:1 — see the
// docstrings on each helper for the per-shape rules.
// ─────────────────────────────────────────────────────────────────────────────
/// Lookahead from just past an opening `"`: scan for the first
/// occurrence of an unescaped `${`, closing `"`, newline, or EOF.
/// Returns true iff `${` is encountered first — that's the signal
/// to take the multi-token interpolation path instead of the simple
/// `TString` path.
@pure
func hasInterpolation(state: in LexerState): Bool {
  var i = state.pos + 1   // skip the `"` we're sitting on
  var result = false
  var stopped = false
  while not stopped {
    if i >= state.source.length {
      stopped = true
    } else {
      val c = cursorCharAt(state.source, i)
      if c == '"' {
        stopped = true
      } else if c == '\n' {
        stopped = true
      } else if c == '\\' {
        // Skip the backslash and the next char (the escape body).
        i = i + 2
      } else if c == '$' and i + 1 < state.source.length and cursorCharAt(state.source, i + 1) == '{' {
        result = true
        stopped = true
      } else {
        i = i + 1
      }
    }
  }
  return result
}

/// Open an interpolated string: emit `TStringStart`, push `InString`
/// mode.  The actual content + holes are consumed by the dispatcher
/// via `lexStringChunk` on subsequent steps.
func lexInterpolatedStringOpen(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  advance(state)   // opening `"`
  emit(state, TStringStart, startP)
  pushMode(state, InString(start = startP))
}

/// Inside an `InString` frame: consume one chunk of string content.
/// Emits at most one `TStringPart` for the literal run, followed by
/// either `TStringEnd` (closing quote), `TStringHoleStart` + push
/// `InHole` (a `${`), or a diagnostic + `TStringEnd` on EOF / stray
/// newline.
func lexStringChunk(state: inout LexerState, stringStart: in Position): Unit {
  val chunkStart = currentPosition(state)
  var buf = ""
  var stopped = false
  // closeReason: 0 closed, 1 hole, 2 newline, 3 eof.
  var closeReason = 0
  while not stopped {
    if isAtEnd(state) {
      stopped = true
      closeReason = 3
    } else {
      val c = peek(state)
      if c == '"' {
        stopped = true
        closeReason = 0
      } else if c == '$' and peekAt(state, 1) == '{' {
        stopped = true
        closeReason = 1
      } else if c == '\n' {
        stopped = true
        closeReason = 2
      } else if c == '\\' {
        advance(state)    // consume the backslash
        buf = buf + lexEscapeString(state, chunkStart)
      } else {
        buf = buf + advanceRaw(state)
      }
    }
  }
  if buf.length > 0 {
    emit(state, TStringPart(text = buf), chunkStart)
  }
  if closeReason == 0 {
    val endStart = currentPosition(state)
    advance(state)   // closing `"`
    emit(state, TStringEnd, endStart)
    popMode(state)
  } else if closeReason == 1 {
    val holeStart = currentPosition(state)
    advance(state)   // `$`
    advance(state)   // `{`
    emit(state, TStringHoleStart, holeStart)
    // The hole's implicit `{` counts toward bracketDepth so a
    // matching `}` decrements back to the saved depth, signalling
    // hole-close to the dispatcher.
    val depthBeforeHole = state.bracketDepth
    state.bracketDepth = state.bracketDepth + 1
    pushMode(state, InHole(depthBefore = depthBeforeHole))
  } else {
    recordError(state, "L0025", "unterminated string literal", makeSpan(stringStart, currentPosition(state)))
    emit(state, TStringEnd, currentPosition(state))
    popMode(state)
  }
}

/// Triple-quoted string.  Spans newlines; escapes processed
/// identically to a single-quoted string.  Closes on the first
/// occurrence of `"""` in the body.  Interpolation in the triple
/// form is reserved (the spec keeps it for a future slice).
func lexTripleString(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  advance(state)   // first `"`
  advance(state)   // second `"`
  advance(state)   // third `"`
  var buf = ""
  var terminated = false
  while not terminated and not isAtEnd(state) {
    if peek(state) == '"' and peekAt(state, 1) == '"' and peekAt(state, 2) == '"' {
      advance(state)
      advance(state)
      advance(state)
      terminated = true
    } else if peek(state) == '\\' {
      advance(state)
      buf = buf + lexEscapeString(state, startP)
    } else {
      buf = buf + advanceRaw(state)
    }
  }
  if not terminated {
    recordError(state, "L0026", "unterminated triple-quoted string literal", makeSpan(startP, currentPosition(state)))
  }
  emit(state, TTripleString(text = buf), startP)
}

/// Raw string: `r"…"` (no hashes) or `r#"…"#`, `r##"…"##`, etc.
/// Inside the body no escape processing happens — the body is
/// captured byte-for-byte.  Newlines are permitted.  The closing
/// delimiter is a `"` followed by the same number of `#`s used at
/// the opening.
func lexRawString(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  advance(state)   // `r`
  var hashes = 0
  while peek(state) == '#' {
    advance(state)
    hashes = hashes + 1
  }
  if peek(state) != '"' {
    recordError(state, "L0027", "expected '\"' after 'r' (raw-string opener)", makeSpan(startP, currentPosition(state)))
    emit(state, TRawString(text = ""), startP)
    return
  }
  advance(state)   // opening `"`
  var buf = ""
  var terminated = false
  while not terminated and not isAtEnd(state) {
    if peek(state) == '"' {
      // Tentative close: peek ahead `hashes` hash characters.
      var i = 1
      var matched = true
      while matched and i <= hashes {
        if peekAt(state, i) != '#' {
          matched = false
        }
        i = i + 1
      }
      if matched {
        // Consume `"` plus `hashes` `#`s.
        advance(state)
        var k = 0
        while k < hashes {
          advance(state)
          k = k + 1
        }
        terminated = true
      } else {
        buf = buf + advanceRaw(state)
      }
    } else {
      buf = buf + advanceRaw(state)
    }
  }
  if not terminated {
    recordError(state, "L0028", "unterminated raw string literal", makeSpan(startP, currentPosition(state)))
  }
  emit(state, TRawString(text = buf), startP)
}

// ─────────────────────────────────────────────────────────────────────────────
// Punctuation and operators.
// ─────────────────────────────────────────────────────────────────────────────
/// Try to match a multi-/single-char operator at the cursor.  Returns
/// `Some((p, n))` with the matched `Punct` plus how many source chars
/// to advance, or `None` if no token is available.
@pure
func tryMatchOperator(c0: in Char, c1: in Char, c2: in Char): Option[(Punct, Int)] {
  if c0 == '.' and c1 == '.' and c2 == '=' {
    Some(value = (DotDotEq, 3))
  } else if c0 == '.' and c1 == '.' and c2 == '<' {
    Some(value = (DotDotLt, 3))
  } else if c0 == '.' and c1 == '.' {
    Some(value = (DotDot, 2))
  } else if c0 == '-' and c1 == '>' {
    Some(value = (Arrow, 2))
  } else if c0 == '=' and c1 == '>' {
    Some(value = (FatArrow, 2))
  } else if c0 == ':' and c1 == ':' {
    Some(value = (ColonColon, 2))
  } else if c0 == '?' and c1 == '?' {
    Some(value = (QuestionQuestion, 2))
  } else if c0 == '=' and c1 == '=' {
    Some(value = (EqEq, 2))
  } else if c0 == '!' and c1 == '=' {
    Some(value = (NotEq, 2))
  } else if c0 == '<' and c1 == '=' {
    Some(value = (LtEq, 2))
  } else if c0 == '>' and c1 == '=' {
    Some(value = (GtEq, 2))
  } else if c0 == '+' and c1 == '=' {
    Some(value = (PlusEq, 2))
  } else if c0 == '-' and c1 == '=' {
    Some(value = (MinusEq, 2))
  } else if c0 == '*' and c1 == '=' {
    Some(value = (StarEq, 2))
  } else if c0 == '/' and c1 == '=' {
    Some(value = (SlashEq, 2))
  } else if c0 == '%' and c1 == '=' {
    Some(value = (PercentEq, 2))
  } else if c0 == '?' {
    Some(value = (Question, 1))
  } else if c0 == '@' {
    Some(value = (At, 1))
  } else if c0 == '+' {
    Some(value = (Plus, 1))
  } else if c0 == '-' {
    Some(value = (Minus, 1))
  } else if c0 == '*' {
    Some(value = (Star, 1))
  } else if c0 == '/' {
    Some(value = (Slash, 1))
  } else if c0 == '%' {
    Some(value = (Percent, 1))
  } else if c0 == '<' {
    Some(value = (Lt, 1))
  } else if c0 == '>' {
    Some(value = (Gt, 1))
  } else if c0 == '=' {
    Some(value = (Eq, 1))
  } else if c0 == '!' {
    Some(value = (Bang, 1))
  } else if c0 == '|' {
    Some(value = (Pipe, 1))
  } else if c0 == '&' {
    Some(value = (Amp, 1))
  } else if c0 == '(' {
    Some(value = (LParen, 1))
  } else if c0 == ')' {
    Some(value = (RParen, 1))
  } else if c0 == '[' {
    Some(value = (LBracket, 1))
  } else if c0 == ']' {
    Some(value = (RBracket, 1))
  } else if c0 == '{' {
    Some(value = (LBrace, 1))
  } else if c0 == '}' {
    Some(value = (RBrace, 1))
  } else if c0 == ',' {
    Some(value = (Comma, 1))
  } else if c0 == ';' {
    Some(value = (Semi, 1))
  } else if c0 == ':' {
    Some(value = (Colon, 1))
  } else if c0 == '.' {
    Some(value = (Dot, 1))
  } else {
    None
  }
}

@pure
func punctIsSemi(p: in Punct): Bool {
  match p {
    case Semi -> true
    case _ -> false
  }
}

func lexPunct(state: inout LexerState): Unit {
  val startP = currentPosition(state)
  val c0 = peek(state)
  val c1 = peekAt(state, 1)
  val c2 = peekAt(state, 2)
  match tryMatchOperator(c0, c1, c2) {
    case Some((p, n)) -> {
      var i = 0
      while i < n {
        advance(state)
        i = i + 1
      }
      if punctIsSemi(p) {
        // Explicit `;` always wins over the suppression rules and
        // emits STMT_END.  Any trivia not consumed by an inserted
        // synthetic STMT_END attaches to the explicit `;` here.
        maybeEmitStmtEnd(state)
        val sp = makeSpan(startP, currentPosition(state))
        val triv = takePendingTrivia(state)
        state.tokens.add(SpannedToken(token = TStmtEnd, span = sp, leadingTrivia = triv))
        afterEmit(state, TStmtEnd, true)
      } else {
        emit(state, TPunct(p = p), startP)
      }
    }
    case None -> {
      // A supplementary-plane character is reported whole, not as two
      // unexpected surrogate halves.
      val text = if isSurrogateUnitAt(state.source, state.pos) {
        consumeSurrogatePair(state)
      } else {
        charToString(advance(state))
      }
      recordError(state, "L0030", "unexpected character '" + text + "'", makeSpan(startP, currentPosition(state)))
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Top-level lexer loop.
// ─────────────────────────────────────────────────────────────────────────────
func lexOne(state: inout LexerState): Unit {
  skipTrivia(state)
  if isAtEnd(state) {
    return
  }
  val c = peek(state)
  // Raw-string prefix wins over the `r` identifier path.
  if c == 'r' and (peekAt(state, 1) == '"' or peekAt(state, 1) == '#') {
    lexRawString(state)
    // Triple-quoted string wins over the single-quoted form.
  } else if c == '"' and peekAt(state, 1) == '"' and peekAt(state, 2) == '"' {
    lexTripleString(state)
  } else if isDigitChar(c) {
    lexNumber(state)
  } else if isIdStart(c) {
    lexIdentOrKeyword(state)
  } else if c == '"' {
    // Decide between the simple `TString` path (no interpolation)
    // and the multi-token interpolated path.
    if hasInterpolation(state) {
      lexInterpolatedStringOpen(state)
    } else {
      lexStringLiteral(state)
    }
  } else if c == '\'' {
    lexCharLiteral(state)
  } else {
    lexPunct(state)
  }
}

/// One step of the top-level lexer.  Dispatches to either `lexOne`
/// (for normal / `InHole` frames) or `lexStringChunk` (for
/// `InString` frames).  After emitting a token in `InHole` context,
/// checks whether the matching `}` just closed the hole and pops
/// the `InHole` frame if so.
func lexNext(state: inout LexerState): Unit {
  match topMode(state) {
    case Some(InString(start)) -> lexStringChunk(state, start)
    case _ -> {
      lexOne(state)
      // Hole-close detection: emit() decremented bracketDepth on a
      // matching `}`.  If we're now back at the depth recorded at
      // hole entry, the hole has closed; pop and resume string
      // mode.
      match topMode(state) {
        case Some(InHole(saved)) -> {
          if state.bracketDepth == saved {
            popMode(state)
          }
        }
        case _ -> {
        }
      }
    }
  }
}

/// `s` with CRLF and bare CR line endings turned into LF: the text every
/// token span indexes (`lex` normalises its input first), so a consumer that
/// slices source by span offsets slices this, not the raw file.
@pure
pub func normaliseLineEndings(s: in String): String {
  // CRLF → LF, then bare CR → LF.  Sources that already use LF
  // round-trip through unchanged buffers.
  s.replace("\r\n", "\n").replace("\r", "\n")
}

/// Lex `source` into a `LexResult`.  The result always contains a
/// trailing `TEof`; diagnostics include all the recoverable lexer
/// errors with their `L00xx` codes, matching the bootstrap.
@stable(since = "0.1")
pub func lex(source: in String): LexResult = lexFile(source, 0, 0)

/// The spelling of a binary-only operator token, "" for any other token.
@pure
func binaryOnlyOperatorText(tok: in Token): String {
  match tok {
    case TPunct(p) -> match p {
      case Plus -> "+"
      case Star -> "*"
      case Slash -> "/"
      case Percent -> "%"
      case EqEq -> "=="
      case NotEq -> "!="
      case Lt -> "<"
      case LtEq -> "<="
      case Gt -> ">"
      case GtEq -> ">="
      case QuestionQuestion -> "??"
      case DotDot -> ".."
      case DotDotEq -> "..="
      case DotDotLt -> "..<"
      case _ -> ""
    }
    case TKeyword(k) -> match k { case KwAnd -> "and"; case KwOr -> "or"; case KwXor -> "xor"; case _ -> "" }
    case _ -> ""
  }
}

@pure
func triviaHasNewline(triv: in List[Trivia]): Bool {
  var n = 0
  for t in triv {
    if t.kind == TKNewline {
      n = n + 1
    }
  }
  n > 0
}

/// How a token changes the nesting `markLineStartOperators` tracks: 1 opens a paren or bracket, 2 closes
/// one, 3 opens a brace (or a string hole), 4 closes a brace, 0 neither.
@pure
func nestingKind(tok: in Token): Int {
  match tok {
    case TPunct(p) -> match p {
      case LParen -> 1
      case LBracket -> 1
      case RParen -> 2
      case RBracket -> 2
      case LBrace -> 3
      case RBrace -> 4
      case _ -> 0
    }
    case TStringHoleStart -> 3
    case _ -> 0
  }
}

@pure
func isMinusToken(tok: in Token): Bool {
  match tok {
    case TPunct(p) -> p == Minus
    case _ -> false
  }
}

/// docs/grammar.ebnf 1.7 and docs/01 1.6 (D1501): a newline ends a statement, and a line that
/// begins with an operator does not continue the previous one, except a line that begins with
/// `.` (a member chain).  Inside braces the lexer inserts no STMT_END, so this pass finds the
/// line starts: a `-` at the start of a line (outside parentheses and brackets, which keep their
/// newlines as continuations) gets a STMT_END before it, so it is a unary negation; any other
/// binary-only operator there is P0350.  The pass is skipped after a token that cannot end a
/// statement, where the newline was a continuation already.
func markLineStartOperators(tokens: in List[SpannedToken], diags: in List[Diagnostic]): List[SpannedToken] {
  val marked: List[SpannedToken] = newList()
  // Paren and bracket depth of each enclosing brace (a string hole's `${` counts as a brace).
  val saved: List[Int] = newList()
  var depth = 0
  var prevEnds = false
  var i = 0
  while i < tokens.count {
    val st = tokens[i]
    val tok = st.token
    var emitted = st
    if prevEnds and depth == 0 and triviaHasNewline(st.leadingTrivia) {
      val isMinus = isMinusToken(tok)
      val opText = binaryOnlyOperatorText(tok)
      if isMinus {
        val sp = pointSpan(st.span.startPos)
        marked.add(SpannedToken(token = TStmtEnd, span = sp, leadingTrivia = st.leadingTrivia))
        emitted = SpannedToken(token = tok, span = st.span, leadingTrivia = newList())
      } else if opText.length > 0 {
        diags.add(
          errorDiagnostic(
            "P0350",
            "'" + opText +
              "' cannot start a statement: a binary operator continues the previous line only when it ends that line, so move it to the end of the previous line",
            st.span
          )
        )
      }
    }
    marked.add(emitted)
    val nk = nestingKind(tok)
    if nk == 3 {
      saved.add(depth)
      depth = 0
    } else if nk == 4 {
      if saved.count > 0 {
        depth = saved[saved.count - 1]
        saved.removeAt(saved.count - 1)
      }
    } else if nk == 1 {
      depth = depth + 1
    } else if nk == 2 {
      depth = largerOf(0, depth - 1)
    }
    prevEnds = not tokenSuppressesNewline(tok) and not isDocOrEof(tok)
    i = i + 1
  }
  marked
}

@pure
func isDocOrEof(tok: in Token): Bool {
  match tok {
    case TEof -> true
    case TStmtEnd -> true
    case TDocComment(_) -> true
    case TModuleDocComment(_) -> true
    case _ -> false
  }
}

/// `lex` for file `fileId` of a package whose offsets start at
/// `offsetBase` (see `Position`).
pub func lexFile(source: in String, fileId: in Int, offsetBase: in Int): LexResult {
  val normalised = normaliseLineEndings(source)
  var state = newState(normalised, fileId, offsetBase)
  while not isAtEnd(state) {
    lexNext(state)
  }
  // Drain any open string / hole frames at EOF so the diagnostics
  // arrive in a well-defined order and the tokens stream stays
  // balanced (every TStringStart / TStringHoleStart eventually
  // pairs with a TStringEnd).
  while state.modes.count > 0 {
    match topMode(state) {
      case Some(InString(start)) -> lexStringChunk(state, start)
      case Some(InHole(_)) -> popMode(state)
      case None -> {
      }
    }
  }
  // Final STMT_END if the file ended on a real statement.
  skipTrivia(state)
  if state.newlinePending and state.bracketDepth == 0 and state.haveAnyToken and not state.prevSuppresses and not state.prevWasStmtEnd {
    val sp = pointSpan(currentPosition(state))
    val stmtTriv = takePendingTrivia(state)
    state.tokens.add(SpannedToken(token = TStmtEnd, span = sp, leadingTrivia = stmtTriv))
    afterEmit(state, TStmtEnd, true)
  }
  state.newlinePending = false
  // EOF marker.  Any trailing trivia (final whitespace, a dangling
  // line comment without a newline, etc.) attaches here so
  // round-trip-formatting reproduces the original source byte-for-byte.
  val eofSp = pointSpan(currentPosition(state))
  val eofTriv = takePendingTrivia(state)
  state.tokens.add(SpannedToken(token = TEof, span = eofSp, leadingTrivia = eofTriv))
  val marked = markLineStartOperators(state.tokens, state.diagnostics)
  LexResult(tokens = marked, diagnostics = state.diagnostics)
}
