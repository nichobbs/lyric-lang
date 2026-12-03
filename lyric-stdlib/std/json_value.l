//! std/json_value.l — Std.JsonValue: a strict RFC 8259 JSON value model
//! with a parser and a writer, pure Lyric and identical on dotnet and the
//! JVM (D145, #7832).  `--target native` awaits a native `Std.Parse`
//! kernel (#7856).
//!
//! `Std.Json` reads a document through the .NET `JsonDocument` cursor: it is
//! dotnet-only and cannot build or serialise one.  `Std.Yaml.parseJson` is
//! cross-target but lenient (YAML 1.2 is a JSON superset), so malformed JSON
//! that happens to be valid YAML parses, and it has no writer.  This module
//! is the JSON tree for code that builds, reads and writes JSON on any
//! target (JSON-RPC and MCP framing, the UI protocol).
//!
//! Strictness, relative to `Std.Yaml.parseJson`:
//!   - Only the four RFC 8259 whitespace characters (space, tab, LF, CR)
//!     are skipped.
//!   - Numbers follow the RFC 8259 grammar exactly: no leading zeros
//!     (`01` is rejected), a `.` must be followed by at least one digit,
//!     and so must an exponent.
//!   - Strings reject raw control characters (`< 0x20`) and lone UTF-16
//!     surrogates in `\uXXXX` escapes.
//!   - Object keys must be double-quoted strings.
//!   - Duplicate object keys are preserved in parse order; `getField` and
//!     the other accessors resolve them last-wins, as `JSON.parse` does.
//!
//! Numbers: an integral literal in the i64 range is `JInt`; anything else
//! (a fraction, an exponent, or an integer outside i64) is `JFloat`, the
//! same classification as `Std.Yaml`.  `writeValue` keeps the case: a
//! whole-number `JFloat` is written with a fraction (`2.0`, never `2`), so it
//! reads back as `JFloat` (D1063).  Parsing is depth-limited (default
//! 128) so a hostile document cannot exhaust the stack.
@runtime_checked
@pure
package Std.JsonValue

import Std.Core
import Std.Collections
import Std.Char
import Std.Encoding
import Std.Parse
import Std.Math
import Std.String as Str
import Std.String.{StringBuilder}

// ── Data model ──────────────────────────────────────────────────────────────
@stable(since = "1.0")
pub union JsonValue {
  case JNull
  case JBool(value: Bool)
  case JInt(value: Long)
  // integral numbers, i64 range
  case JFloat(value: Double)
  // non-integral, or integral but out of i64 range, or written with an
  // exponent — matches Std.Yaml's classification convention
  case JString(value: String)
  case JArray(items: List[JsonValue])
  case JObject(fields: List[JsonField])
  // insertion-ordered; duplicate names preserved
}

@stable(since = "1.0")
pub record JsonField {
  name: String
  value: JsonValue
}

/// Default recursion depth limit for `parseValue` — see `parseValueWithDepthLimit`
/// to override it. Guards against a hostile peer stack-crashing the process
/// with a deeply nested array/object.
@stable(since = "1.0")
pub val defaultMaxDepth: Int = 128

// ── Error type ─────────────────────────────────────────────────────────────
@stable(since = "1.0")
pub union JsonParseError {
  case UnexpectedChar(pos: Int, expected: String)
  case UnexpectedEof(pos: Int, expected: String)
  case InvalidNumber(pos: Int, raw: String)
  case InvalidEscape(pos: Int, detail: String)
  case LoneSurrogate(pos: Int, code: Int)
  case DepthExceeded(pos: Int, limit: Int)
  case TrailingContent(pos: Int)
  case EmptyInput
}

@stable(since = "1.0")
pub func JsonParseError.message(e: in JsonParseError): String {
  match e {
    case UnexpectedChar(pos, expected) -> "unexpected character at position " + pos.toString() + "; expected " +
      expected
    case UnexpectedEof(pos, expected) -> "unexpected end of input at position " + pos.toString() + "; expected " +
      expected
    case InvalidNumber(pos, raw) -> "invalid number at position " + pos.toString() + ": '" + raw + "'"
    case InvalidEscape(pos, detail) -> "invalid escape sequence at position " + pos.toString() + ": " + detail
    case LoneSurrogate(pos, code) -> "lone UTF-16 surrogate \\u" + hex4(code) + " at position " + pos.toString()
    case DepthExceeded(pos, limit) -> "document too deeply nested at position " + pos.toString() + " (max depth " +
      limit.toString() +
      ")"
    case TrailingContent(pos) -> "trailing content after JSON value at position " + pos.toString()
    case EmptyInput -> "empty input"
  }
}

// ── Parser state ───────────────────────────────────────────────────────────
ref record JState {
  src: String
  var pos: Int
  maxDepth: Int
}

// ── Low-level character utilities ─────────────────────────────────────────
func jAtEnd(st: in JState): Bool {
  st.pos >= st.src.length
}

func jEat(st: inout JState, c: in Char): Bool {
  if st.pos < st.src.length and Str.charAtOrReplacement(st.src, st.pos) == c {
    st.pos = st.pos + 1
    true
  } else {
    false
  }
}

func jIsWs(c: in Char): Bool {
  c == ' ' or c == '\t' or c == '\n' or c == '\r'
}

func jSkipWs(st: inout JState): Unit {
  while st.pos < st.src.length and jIsWs(Str.charAtOrReplacement(st.src, st.pos)) {
    st.pos = st.pos + 1
  }
}

func jStartsWith(st: in JState, s: in String): Bool {
  val remaining = st.src.length - st.pos
  if remaining < s.length {
    false
  } else {
    st.src.substring(st.pos, s.length) == s
  }
}

func jHexDigit(c: in Char): Int {
  if c >= '0' and c <= '9' {
    toInt(c) - toInt('0')
  } else if c >= 'a' and c <= 'f' {
    10 + toInt(c) - toInt('a')
  } else if c >= 'A' and c <= 'F' {
    10 + toInt(c) - toInt('A')
  } else {
    -1
  }
}

func hex4(n: in Int): String {
  val hexDigits = "0123456789abcdef"
  var result = ""
  var shift = 12
  while shift >= 0 {
    val d = n.shr(shift).and(15)
    result = result + Str.charAtOrReplacement(hexDigits, d).toString()
    shift = shift - 4
  }
  result
}

// ── Unicode escape parsing ────────────────────────────────────────────────
// Parses exactly 4 hex digits into a raw UTF-16 code unit value (0..65535).
// Does not itself validate surrogate pairing — the caller (jParseStringBody)
// tracks pending high surrogates across escapes.
func jParseUnicode4(st: inout JState): Result[Int, JsonParseError] {
  var value = 0
  var i = 0
  while i < 4 {
    if jAtEnd(st) {
      return Err(error = UnexpectedEof(pos = st.pos, expected = "4 hex digits in \\uXXXX"))
    }
    val d = jHexDigit(Str.charAtOrReplacement(st.src, st.pos))
    if d < 0 {
      return Err(error = InvalidEscape(pos = st.pos, detail = "invalid hex digit in \\uXXXX"))
    }
    value = value * 16 + d
    st.pos = st.pos + 1
    i = i + 1
  }
  Ok(value = value)
}

// ── String parsing ─────────────────────────────────────────────────────────
// Parses a double-quoted JSON string body, starting just after the opening
// '"'.  Rejects raw control characters and lone UTF-16 surrogates.
func jParseStringBody(st: inout JState): Result[String, JsonParseError] {
  val sb = StringBuilder.new()
  var runStart = st.pos
  var pendingHigh = 0 - 1
  // -1 = no pending high surrogate awaiting its low pair
  var pendingHighPos = 0
  var ok = true
  var err: JsonParseError = EmptyInput
  var done = false
  while ok and not done {
    if jAtEnd(st) {
      ok = false
      err = UnexpectedEof(pos = st.pos, expected = "'\"' to close string")
    } else {
      val startCharPos = st.pos
      val c = Str.charAtOrReplacement(st.src, st.pos)
      if c == '"' {
        if pendingHigh >= 0 {
          ok = false
          err = LoneSurrogate(pos = pendingHighPos, code = pendingHigh)
        } else {
          if st.pos > runStart {
            sb.append(st.src.substring(runStart, st.pos - runStart))
          }
          st.pos = st.pos + 1
          done = true
        }
      } else if c == '\\' {
        if st.pos > runStart {
          sb.append(st.src.substring(runStart, st.pos - runStart))
        }
        st.pos = st.pos + 1
        if jAtEnd(st) {
          ok = false
          err = UnexpectedEof(pos = st.pos, expected = "escape character")
        } else {
          val esc = Str.charAtOrReplacement(st.src, st.pos)
          if esc == 'u' {
            st.pos = st.pos + 1
            match jParseUnicode4(st) {
              case Err(e) -> {
                ok = false
                err = e
              }
              case Ok(code) -> {
                if pendingHigh >= 0 {
                  if code >= 0xDC00 and code <= 0xDFFF {
                    sb.append(codepointToString(0x10000 + (pendingHigh - 0xD800) * 0x400 + (code - 0xDC00)))
                    pendingHigh = 0 - 1
                  } else {
                    ok = false
                    err = LoneSurrogate(pos = pendingHighPos, code = pendingHigh)
                  }
                } else if code >= 0xD800 and code <= 0xDBFF {
                  pendingHigh = code
                  pendingHighPos = startCharPos
                } else if code >= 0xDC00 and code <= 0xDFFF {
                  ok = false
                  err = LoneSurrogate(pos = startCharPos, code = code)
                } else {
                  sb.append(codepointToString(code))
                }
              }
            }
          } else if pendingHigh >= 0 {
            ok = false
            err = LoneSurrogate(pos = pendingHighPos, code = pendingHigh)
          } else {
            st.pos = st.pos + 1
            if esc == '"' {
              sb.append("\"")
            } else if esc == '\\' {
              sb.append("\\")
            } else if esc == '/' {
              sb.append("/")
            } else if esc == 'n' {
              sb.append("\n")
            } else if esc == 'r' {
              sb.append("\r")
            } else if esc == 't' {
              sb.append("\t")
            } else if esc == 'b' {
              sb.append("\u{0008}")
            } else if esc == 'f' {
              sb.append("\u{000c}")
            } else {
              ok = false
              err = InvalidEscape(pos = startCharPos, detail = "\\" + Str.substring(st.src, startCharPos + 1, 1))
            }
          }
          runStart = st.pos
        }
      } else if toInt(c) < 0x20 {
        ok = false
        err = UnexpectedChar(
          pos = st.pos,
          expected = "escaped control character (raw control characters are not permitted in JSON strings)"
        )
      } else if pendingHigh >= 0 {
        ok = false
        err = LoneSurrogate(pos = pendingHighPos, code = pendingHigh)
      } else {
        st.pos = st.pos + 1
      }
    }
  }
  if ok {
    Ok(value = sb.toString())
  } else {
    Err(error = err)
  }
}

// ── Number parsing (strict RFC 8259 grammar) ────────────────────────────────
func jParseNumber(st: inout JState): Result[JsonValue, JsonParseError] {
  val startPos = st.pos
  if st.pos < st.src.length and Str.charAtOrReplacement(st.src, st.pos) == '-' {
    st.pos = st.pos + 1
  }
  if jAtEnd(st) or not (Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9') {
    return Err(error = UnexpectedChar(pos = st.pos, expected = "digit in number"))
  }
  if Str.charAtOrReplacement(st.src, st.pos) == '0' {
    st.pos = st.pos + 1
    if not jAtEnd(st) and Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9' {
      return Err(error = InvalidNumber(pos = startPos, raw = st.src.substring(startPos, st.pos + 1 - startPos)))
    }
  } else {
    while not jAtEnd(st) and Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9' {
      st.pos = st.pos + 1
    }
  }
  var isFloat = false
  if not jAtEnd(st) and Str.charAtOrReplacement(st.src, st.pos) == '.' {
    isFloat = true
    st.pos = st.pos + 1
    if jAtEnd(st) or not (Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9') {
      return Err(error = InvalidNumber(pos = startPos, raw = st.src.substring(startPos, st.pos - startPos)))
    }
    while not jAtEnd(st) and Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9' {
      st.pos = st.pos + 1
    }
  }
  if not jAtEnd(st) and (Str.charAtOrReplacement(st.src, st.pos) == 'e' or Str.charAtOrReplacement(st.src, st.pos) == 'E') {
    isFloat = true
    st.pos = st.pos + 1
    if not jAtEnd(st) and (Str.charAtOrReplacement(st.src, st.pos) == '+' or Str.charAtOrReplacement(st.src, st.pos) == '-') {
      st.pos = st.pos + 1
    }
    if jAtEnd(st) or not (Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9') {
      return Err(error = InvalidNumber(pos = startPos, raw = st.src.substring(startPos, st.pos - startPos)))
    }
    while not jAtEnd(st) and Str.charAtOrReplacement(st.src, st.pos) >= '0' and Str.charAtOrReplacement(st.src, st.pos) <= '9' {
      st.pos = st.pos + 1
    }
  }
  val raw = st.src.substring(startPos, st.pos - startPos)
  if isFloat {
    match parseOptDouble(raw) {
      case Some(f) -> Ok(value = JFloat(value = f))
      case None -> Err(error = InvalidNumber(pos = startPos, raw = raw))
    }
  } else {
    // Delegate to the overflow-checked parseOptLong; an integer literal beyond
    // Int64 range is preserved as a float rather than silently wrapping —
    // matches Std.Yaml's number classification convention.
    match parseOptLong(raw) {
      case Some(n) -> Ok(value = JInt(value = n))
      case None -> match parseOptDouble(raw) {
        case Some(f) -> Ok(value = JFloat(value = f))
        case None -> Err(error = InvalidNumber(pos = startPos, raw = raw))
      }
    }
  }
}

// ── Container parsing ──────────────────────────────────────────────────────
func jParseArray(st: inout JState, depth: in Int): Result[JsonValue, JsonParseError] {
  if depth > st.maxDepth {
    return Err(error = DepthExceeded(pos = st.pos, limit = st.maxDepth))
  }
  val items: List[JsonValue] = newList()
  jSkipWs(st)
  if jEat(st, ']') {
    return Ok(value = JArray(items = items))
  }
  var ok = true
  var err: JsonParseError = EmptyInput
  var done = false
  while ok and not done {
    match jParseValue(st, depth) {
      case Err(e) -> {
        ok = false
        err = e
      }
      case Ok(v) -> {
        items.add(v)
        jSkipWs(st)
        if jEat(st, ']') {
          done = true
        } else if not jEat(st, ',') {
          ok = false
          err = UnexpectedChar(pos = st.pos, expected = "',' or ']' in array")
        } else {
          jSkipWs(st)
        }
      }
    }
  }
  if ok {
    Ok(value = JArray(items = items))
  } else {
    Err(error = err)
  }
}

func jParseObject(st: inout JState, depth: in Int): Result[JsonValue, JsonParseError] {
  if depth > st.maxDepth {
    return Err(error = DepthExceeded(pos = st.pos, limit = st.maxDepth))
  }
  val fields: List[JsonField] = newList()
  jSkipWs(st)
  if jEat(st, '}') {
    return Ok(value = JObject(fields = fields))
  }
  var ok = true
  var err: JsonParseError = EmptyInput
  var done = false
  while ok and not done {
    jSkipWs(st)
    if jAtEnd(st) or Str.charAtOrReplacement(st.src, st.pos) != '"' {
      ok = false
      err = UnexpectedChar(pos = st.pos, expected = "'\"' to start object key")
    } else {
      st.pos = st.pos + 1
      match jParseStringBody(st) {
        case Err(e) -> {
          ok = false
          err = e
        }
        case Ok(key) -> {
          jSkipWs(st)
          if not jEat(st, ':') {
            ok = false
            err = UnexpectedChar(pos = st.pos, expected = "':' after object key")
          } else {
            jSkipWs(st)
            match jParseValue(st, depth) {
              case Err(e) -> {
                ok = false
                err = e
              }
              case Ok(v) -> {
                fields.add(JsonField(name = key, value = v))
                jSkipWs(st)
                if jEat(st, '}') {
                  done = true
                } else if not jEat(st, ',') {
                  ok = false
                  err = UnexpectedChar(pos = st.pos, expected = "',' or '}' in object")
                } else {
                  jSkipWs(st)
                }
              }
            }
          }
        }
      }
    }
  }
  if ok {
    Ok(value = JObject(fields = fields))
  } else {
    Err(error = err)
  }
}

// `depth` is the number of enclosing arrays/objects; entering a container
// is the only step that increments it, so `maxDepth` bounds nesting exactly.
func jParseValue(st: inout JState, depth: in Int): Result[JsonValue, JsonParseError] {
  jSkipWs(st)
  if jAtEnd(st) {
    return Err(error = UnexpectedEof(pos = st.pos, expected = "a value"))
  }
  val c = Str.charAtOrReplacement(st.src, st.pos)
  if c == '"' {
    st.pos = st.pos + 1
    match jParseStringBody(st) {
      case Err(e) -> Err(error = e)
      case Ok(s) -> Ok(value = JString(value = s))
    }
  } else if c == '[' {
    st.pos = st.pos + 1
    jParseArray(st, depth + 1)
  } else if c == '{' {
    st.pos = st.pos + 1
    jParseObject(st, depth + 1)
  } else if c == 'n' and jStartsWith(st, "null") {
    st.pos = st.pos + 4
    Ok(value = JNull)
  } else if c == 't' and jStartsWith(st, "true") {
    st.pos = st.pos + 4
    Ok(value = JBool(value = true))
  } else if c == 'f' and jStartsWith(st, "false") {
    st.pos = st.pos + 5
    Ok(value = JBool(value = false))
  } else if c == '-' or (c >= '0' and c <= '9') {
    jParseNumber(st)
  } else {
    Err(error = UnexpectedChar(pos = st.pos, expected = "a JSON value"))
  }
}

// ── Public parse API ───────────────────────────────────────────────────────
/// Parse a strict RFC 8259 JSON document, with the default recursion depth
/// limit (`defaultMaxDepth`, 128).
@stable(since = "1.0")
pub func parseValue(src: in String): Result[JsonValue, JsonParseError] {
  parseValueWithDepthLimit(src, defaultMaxDepth)
}

/// As `parseValue`, with an explicit maximum array/object nesting depth:
/// a document nested exactly `maxDepth` containers deep parses, one level
/// deeper is `DepthExceeded`. The limit is capped at 1024 so a caller cannot
/// accidentally configure away the stack-exhaustion guard.
@stable(since = "1.0")
pub func parseValueWithDepthLimit(src: in String, maxDepth: in Int): Result[JsonValue, JsonParseError]
  requires: maxDepth >= 1 and maxDepth <= 1024
{
  var st = JState(src = src, pos = 0, maxDepth = maxDepth)
  jSkipWs(st)
  if jAtEnd(st) {
    return Err(error = EmptyInput)
  }
  match jParseValue(st, 0) {
    case Err(e) -> Err(error = e)
    case Ok(v) -> {
      jSkipWs(st)
      if not jAtEnd(st) {
        Err(error = TrailingContent(pos = st.pos))
      } else {
        Ok(value = v)
      }
    }
  }
}

// ── Writer ──────────────────────────────────────────────────────────────────
func writeJsonString(s: in String): String {
  val sb = StringBuilder.new()
  sb.append("\"")
  var runStart = 0
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    val code = toInt(c)
    if c == '"' or c == '\\' or c == '\n' or c == '\r' or c == '\t' or code < 0x20 {
      if i > runStart {
        sb.append(s.substring(runStart, i - runStart))
      }
      if c == '"' {
        sb.append("\\\"")
      } else if c == '\\' {
        sb.append("\\\\")
      } else if c == '\n' {
        sb.append("\\n")
      } else if c == '\r' {
        sb.append("\\r")
      } else if c == '\t' {
        sb.append("\\t")
      } else if code == 0x08 {
        sb.append("\\b")
      } else if code == 0x0c {
        sb.append("\\f")
      } else {
        sb.append("\\u" + hex4(code))
      }
      runStart = i + 1
    }
    i = i + 1
  }
  if s.length > runStart {
    sb.append(s.substring(runStart, s.length - runStart))
  }
  sb.append("\"")
  sb.toString()
}

func writeDouble(f: in Double): String {
  if isNaN(f) or isInfinity(f) {
    panic(
      "Std.JsonValue.writeValue: cannot represent a NaN or Infinity Double as a JSON number (RFC 8259 has no such literal)"
    )
  }
  val text = f.toString()
  // A whole-number double prints as `2` on some targets and `2.0` on others; `parseValue`
  // reads `2` back as `JInt`, so the writer always keeps a fraction or an exponent.
  if Str.contains(text, ".") or Str.contains(text, "e") or Str.contains(text, "E") {
    text
  } else {
    text + ".0"
  }
}

func writeArrayItems(items: in List[JsonValue]): String {
  val sb = StringBuilder.new()
  sb.append("[")
  var i = 0
  while i < items.count {
    if i > 0 {
      sb.append(",")
    }
    sb.append(writeValue(items[i]))
    i = i + 1
  }
  sb.append("]")
  sb.toString()
}

func writeObjectFields(fields: in List[JsonField]): String {
  val sb = StringBuilder.new()
  sb.append("{")
  var i = 0
  while i < fields.count {
    if i > 0 {
      sb.append(",")
    }
    sb.append(writeJsonString(fields[i].name))
    sb.append(":")
    sb.append(writeValue(fields[i].value))
    i = i + 1
  }
  sb.append("}")
  sb.toString()
}

/// Serialize a `JsonValue` to compact JSON text (no insignificant
/// whitespace, no trailing newline). Object field insertion order is
/// preserved.
@stable(since = "1.0")
pub func writeValue(v: in JsonValue): String {
  match v {
    case JNull -> "null"
    case JBool(b) -> if b { "true" } else { "false" }
    case JInt(n) -> n.toString()
    case JFloat(f) -> writeDouble(f)
    case JString(s) -> writeJsonString(s)
    case JArray(items) -> writeArrayItems(items)
    case JObject(fields) -> writeObjectFields(fields)
  }
}

// ── Indented writer ─────────────────────────────────────────────────────────
func indentOf(width: in Int, depth: in Int): String {
  var result = ""
  var i = 0
  while i < width * depth {
    result = result + " "
    i = i + 1
  }
  result
}

func writeIndented(v: in JsonValue, width: in Int, depth: in Int): String {
  match v {
    case JArray(items) -> {
      if items.count == 0 {
        return "[]"
      }
      var result = "[\n"
      var i = 0
      while i < items.count {
        if i > 0 {
          result = result + ",\n"
        }
        result = result + indentOf(width, depth + 1) + writeIndented(items[i], width, depth + 1)
        i = i + 1
      }
      result + "\n" + indentOf(width, depth) + "]"
    }
    case JObject(fields) -> {
      if fields.count == 0 {
        return "{}"
      }
      var result = "{\n"
      var i = 0
      while i < fields.count {
        if i > 0 {
          result = result + ",\n"
        }
        result = result + indentOf(width, depth + 1) + writeJsonString(fields[i].name) + ": " +
          writeIndented(fields[i].value, width, depth + 1)
        i = i + 1
      }
      result + "\n" + indentOf(width, depth) + "}"
    }
    case _ -> writeValue(v)
  }
}

/// Serialize a `JsonValue` to indented JSON text: one array element or
/// object field per line, nested `width` spaces deeper than its container,
/// `": "` after each field name, and no trailing newline.  An empty array
/// or object is written `[]` / `{}`.  Field order is preserved, and the
/// text parses back to an equal value.
@stable(since = "1.0")
pub func writeValueIndented(v: in JsonValue, width: in Int): String
  requires: width >= 0 and width <= 16
{
  writeIndented(v, width, 0)
}

// ── Query helpers ───────────────────────────────────────────────────────────
/// True if the value is `JNull`.
@stable(since = "1.0")
pub func isNull(v: in JsonValue): Bool {
  match v {
    case JNull -> true
    case _ -> false
  }
}

/// Extract a boolean value, or `None`.
@stable(since = "1.0")
pub func asBool(v: in JsonValue): Option[Bool] {
  match v {
    case JBool(b) -> Some(value = b)
    case _ -> None
  }
}

/// Extract an integral value, or `None`.
@stable(since = "1.0")
pub func asInt(v: in JsonValue): Option[Long] {
  match v {
    case JInt(n) -> Some(value = n)
    case _ -> None
  }
}

/// Extract a float value, or `None`. Does not coerce `JInt` — see the module
/// doc comment on the `JInt`/`JFloat` classification convention.
@stable(since = "1.0")
pub func asFloat(v: in JsonValue): Option[Double] {
  match v {
    case JFloat(f) -> Some(value = f)
    case _ -> None
  }
}

/// Extract a string value, or `None`.
@stable(since = "1.0")
pub func asString(v: in JsonValue): Option[String] {
  match v {
    case JString(s) -> Some(value = s)
    case _ -> None
  }
}

/// Extract an array's items, or `None`.
@stable(since = "1.0")
pub func asArray(v: in JsonValue): Option[List[JsonValue]] {
  match v {
    case JArray(items) -> Some(value = items)
    case _ -> None
  }
}

/// Extract an object's fields, or `None`.
@stable(since = "1.0")
pub func asObject(v: in JsonValue): Option[List[JsonField]] {
  match v {
    case JObject(fields) -> Some(value = fields)
    case _ -> None
  }
}

/// Look up a key in an object, or `None` if `v` is not an object or the key
/// is absent. When the key appears more than once, the *last* occurrence
/// wins (matches the common `JSON.parse` convention) — `parseValue` itself
/// never rejects or collapses duplicate keys.
@stable(since = "1.0")
pub func getField(v: in JsonValue, key: in String): Option[JsonValue] {
  match asObject(v) {
    case None -> None
    case Some(fields) -> {
      var i = 0
      var found: Option[JsonValue] = None
      while i < fields.count {
        if fields[i].name == key {
          found = Some(value = fields[i].value)
        }
        i = i + 1
      }
      found
    }
  }
}

/// Return the string at the given key in an object, or `None`.
@stable(since = "1.0")
pub func getString(v: in JsonValue, key: in String): Option[String] {
  match getField(v, key) {
    case None -> None
    case Some(f) -> asString(f)
  }
}

/// Return the integral value at the given key in an object, or `None`.
@stable(since = "1.0")
pub func getInt(v: in JsonValue, key: in String): Option[Long] {
  match getField(v, key) {
    case None -> None
    case Some(f) -> asInt(f)
  }
}

/// Return the boolean at the given key in an object, or `None`.
@stable(since = "1.0")
pub func getBool(v: in JsonValue, key: in String): Option[Bool] {
  match getField(v, key) {
    case None -> None
    case Some(f) -> asBool(f)
  }
}

/// Return the float at the given key in an object, or `None`.
@stable(since = "1.0")
pub func getFloat(v: in JsonValue, key: in String): Option[Double] {
  match getField(v, key) {
    case None -> None
    case Some(f) -> asFloat(f)
  }
}

/// Return the array items at the given key in an object, or `None`.
@stable(since = "1.0")
pub func getArray(v: in JsonValue, key: in String): Option[List[JsonValue]] {
  match getField(v, key) {
    case None -> None
    case Some(f) -> asArray(f)
  }
}

/// Return the object fields at the given key in an object, or `None`.
@stable(since = "1.0")
pub func getObject(v: in JsonValue, key: in String): Option[List[JsonField]] {
  match getField(v, key) {
    case None -> None
    case Some(f) -> asObject(f)
  }
}
