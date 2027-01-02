//! std/_kernel_native/regex_host.l - native twin of `_kernel/regex_host.l`.
//!
//! `--target native` has no platform regular expression library, so the matching is `Std.RegexEngine`, which
//! follows .NET's syntax and rules.  A pattern the engine does not support, or an invalid one, panics when it is
//! compiled, as `new Regex` does on dotnet; a match that runs past its time limit panics with a
//! message `hostIsTimeout` recognises.  The default limit is one second.
//!
//! Internal: only Std.Regex and Std.RegexSafe should import this.
@axiom("lyric_char_category, lyric_char_to_upper and lyric_char_to_lower answer from the Unicode tables as lyric_rt.h says, lyric_string_from_char encodes a code point and lyric_string_concat_list joins strings")
@pure
package Std.RegexHost

import Std.Core
import Std.Collections
import Std.String as Str
import Std.TimeHost as TimeHost
import Std.RegexEngine as Engine

extern func rtCategory(cp: Int): Int = "lyric_char_category"

extern func rtLower(cp: Int): Int = "lyric_char_to_lower"

extern func rtUpper(cp: Int): Int = "lyric_char_to_upper"

extern func rtFromChar(cp: Int): String = "lyric_string_from_char"

extern func rtJoin(parts: List[String]): String = "lyric_string_concat_list"

/// A compiled pattern and its time limit.
pub record Regex {
  program: Engine.Program
  seconds: Double
}

/// The first match of a search: `index` and `length` count UTF-8 bytes, the units of a native `String`.
/// A search that finds nothing has `success = false`, zero positions and an empty `value`.
pub record HostMatch {
  success: Bool
  index: Int
  length: Int
  value: String
}

func unicode(): Engine.Unicode {
  Engine.Unicode(
    category = { cp: Int -> rtCategory(cp) },
    lower = { cp: Int -> rtLower(cp) },
    upper = { cp: Int -> rtUpper(cp) }
  )
}

pub func hostCompile(pattern: in String): Regex {
  compileWith(pattern, 1.0)
}

pub func hostCompileWithTimeout(pattern: in String, seconds: in Double): Regex
  requires: seconds > 0.0
{
  compileWith(pattern, seconds)
}

func compileWith(pattern: in String, seconds: in Double): Regex {
  match Engine.compilePattern(Str.codePoints(pattern)) {
    case Ok(program) -> Regex(program = program, seconds = seconds)
    case Err(why) -> panic("invalid regular expression \"" + pattern + "\": " + why)
  }
}

func matcherFor(r: in Regex, input: in slice[Int]): Engine.Matcher {
  val started = TimeHost.hostNow()
  val limit = r.seconds * 1000.0
  Engine.newMatcher(
    r.program,
    unicode(),
    input,
    { -> TimeHost.hostTotalMillis(TimeHost.hostSince(TimeHost.hostNow(), started)) > limit }
  )
}

val isMatchOp: String = "regex match"

val matchOneOp: String = "regex match-one"

val replaceOp: String = "regex replace"

val timeoutPhrase: String = " exceeded its configured time-out of "

func checkTime(r: in Regex, m: in Engine.Matcher, operation: in String): Unit {
  if m.timedOut {
    panic(operation + timeoutPhrase + toString((r.seconds * 1000.0).toLong()) + "ms")
  }
}

/// True when a caught panic is this kernel's time-out.
pub func hostIsTimeout(typeName: in String, message: in String): Bool {
  message.startsWith(isMatchOp + timeoutPhrase) or message.startsWith(matchOneOp + timeoutPhrase) or
    message.startsWith(replaceOp + timeoutPhrase)
}

func textOf(codePoints: in List[Int]): String {
  val parts: List[String] = newList()
  for cp in codePoints {
    parts.add(rtFromChar(cp))
  }
  rtJoin(parts)
}

/// The bytes the code points `from` up to `to` take in the input's UTF-8 encoding.
func utf8Bytes(cps: in slice[Int], from: in Int, to: in Int): Int {
  var total = 0
  var i = from
  while i < to {
    val cp = cps[i]
    total = total + (if cp < 128 { 1 } else if cp < 2048 { 2 } else if cp < 65536 { 3 } else { 4 })
    i = i + 1
  }
  total
}

pub func hostIsMatch(r: in Regex, input: in String): Bool {
  val m = matcherFor(r, Str.codePoints(input))
  val found = Engine.search(m, 0)
  checkTime(r, m, isMatchOp)
  found
}

pub func hostMatchOne(r: in Regex, input: in String): HostMatch {
  val cps = Str.codePoints(input)
  val m = matcherFor(r, cps)
  val found = Engine.search(m, 0)
  checkTime(r, m, matchOneOp)
  if not found {
    return HostMatch(success = false, index = 0, length = 0, value = "")
  }
  val start = m.slots[0]
  val stop = m.slots[1]
  val matched: List[Int] = newList()
  var i = start
  while i < stop {
    matched.add(cps[i])
    i = i + 1
  }
  HostMatch(
    success = true,
    index = utf8Bytes(cps, 0, start),
    length = utf8Bytes(cps, start, stop),
    value = textOf(matched)
  )
}

pub func hostReplace(r: in Regex, input: in String, replacement: in String): String {
  val m = matcherFor(r, Str.codePoints(input))
  val acc = Engine.replaceAll(m, Str.codePoints(replacement))
  checkTime(r, m, replaceOp)
  textOf(acc)
}
