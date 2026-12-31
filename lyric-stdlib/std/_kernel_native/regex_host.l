//! std/_kernel_native/regex_host.l - native twin of `_kernel/regex_host.l`.
//!
//! `--target native` has no platform regular expression library, so the matching is `Std.RegexEngine`, which
//! follows .NET's syntax and rules.  A pattern the engine does not support, or an invalid one, panics when it is
//! compiled, as `new Regex` does on dotnet; a match that runs past its time limit panics with the "time-out"
//! message `Std.Regex` looks for.  The default limit is one second.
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

/// The result of `hostMatchOne`; `index` and `length` count UTF-8 bytes, the units of a native `String`.
pub record Match {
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

func checkTime(r: in Regex, m: in Engine.Matcher, operation: in String): Unit {
  if m.timedOut {
    panic(operation + " exceeded its configured time-out of " + toString((r.seconds * 1000.0).toLong()) + "ms")
  }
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
  checkTime(r, m, "regex match")
  found
}

pub func hostMatchOne(r: in Regex, input: in String): Match {
  val cps = Str.codePoints(input)
  val m = matcherFor(r, cps)
  val found = Engine.search(m, 0)
  checkTime(r, m, "regex match-one")
  if not found {
    return Match(success = false, index = 0, length = 0, value = "")
  }
  val start = m.slots[0]
  val stop = m.slots[1]
  val matched: List[Int] = newList()
  var i = start
  while i < stop {
    matched.add(cps[i])
    i = i + 1
  }
  Match(success = true, index = utf8Bytes(cps, 0, start), length = utf8Bytes(cps, start, stop), value = textOf(matched))
}

pub func hostReplace(r: in Regex, input: in String, replacement: in String): String {
  val m = matcherFor(r, Str.codePoints(input))
  val acc = Engine.replaceAll(m, Str.codePoints(replacement))
  checkTime(r, m, "regex replace")
  textOf(acc)
}
