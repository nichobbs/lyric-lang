//! regex_parity.l - prints what `Std.Regex` does for a fixed corpus and for seeded random patterns, one line per
//! case.  `scripts/ci/native-regex-parity-e2e.sh` compares the native output with the dotnet one.
package Std.Regex.Parity

import Std.Core
import Std.Collections
import Std.Regex as Re
import Std.String as Str

// `$` and `{` apart, or the literal would interpolate.
val template: String = "<$0|$1|$2|$" + "{name}|$&|$`|$'|$+|$$|$9|$" + "{x}|$" + "{2}|$_>"

func report(pattern: in String, input: in String, replacement: in String): Unit {
  match Re.tryCompile(pattern) {
    case Err(_) -> println("invalid " + pattern)
    case Ok(r) -> println(
      pattern + " | " + input + " | " + toString(Re.isMatch(r, input)) + " | " +
        Re.replace(r, input, replacement)
    )
  }
}

func corpus(): Unit {
  val cases: List[(String, String)] = newList()
  cases.add(("h.llo", "hello world"))
  cases.add(("a*", "bab"))
  cases.add(("a*", "aaa"))
  cases.add(("a|", "xax"))
  cases.add(("", "ab"))
  cases.add(("(a)(?<name>b)(c)", "abcabc"))
  cases.add(("(?<name>a)(b)", "ab ab"))
  cases.add(("(\\w+)\\s(\\w+)", "hello big wide world"))
  cases.add(("(a|ab)(c|bcd)(d*)", "abcd"))
  cases.add(("(a*)*", "aaab"))
  cases.add(("(a*)+x", "aaax"))
  cases.add(("(a|b)*?c", "ababc"))
  cases.add(("a{2,3}", "aaaaaaa"))
  cases.add(("a{2,}?", "aaaaa"))
  cases.add(("a{0}b", "aab"))
  cases.add(("a{,3}", "a{,3}"))
  cases.add(("x{", "x{x{"))
  cases.add(("[a-c]+", "xxabccbaxx"))
  cases.add(("[^a-c]+", "xxabccbaxx"))
  cases.add(("[]a]+", "a]a]b"))
  cases.add(("[a\\-z]+", "a-z b"))
  cases.add(("[\\d\\s]+", "a1 2b"))
  cases.add(("\\bcat\\b", "cat concat cat."))
  cases.add(("\\Bcat", "cat concat"))
  cases.add(("^ab$", "ab"))
  cases.add(("^ab$", "ab\n"))
  cases.add(("(?m)^ab$", "x\nab\ny"))
  cases.add(("ab\\z", "ab\n"))
  cases.add(("ab\\Z", "ab\n"))
  cases.add(("\\Aab", "abab"))
  cases.add(("(?i)ab+", "aBBB xAb"))
  cases.add(("(?i)[a-z]+", "ABC def"))
  cases.add(("a(?i)b", "aB AB"))
  cases.add(("(?i:a)b", "Ab AB"))
  cases.add(("(?s)a.b", "a\nb"))
  cases.add(("a.b", "a\nb"))
  cases.add(("(?x) a \\  b # comment", "a b"))
  cases.add(("(a)\\1", "aa ab"))
  cases.add(("(?<w>.)\\k<w>", "aabbcd"))
  cases.add(("(a)?\\1", "b"))
  cases.add(("foo(?=bar)", "foobar foobaz"))
  cases.add(("foo(?!bar)", "foobar foobaz"))
  cases.add(("(?<=\\$)\\d+", "cost $45 or 45"))
  cases.add(("(?<!\\$)\\b\\d+", "cost $45 or 45"))
  cases.add(("(?<=a.*)b", "a xx b b"))
  cases.add(("(?=(a+))a*b\\1", "baaabac"))
  cases.add(("(?>a+)a", "aaaa"))
  cases.add(("(?>a+|b)c", "aabc"))
  cases.add(("\\d+\\.\\d+", "v1.25 and 3."))
  cases.add(("\\p{Lu}+", "abcDEFghi Ünter"))
  cases.add(("\\P{L}+", "ab12, cd!"))
  cases.add(("\\w+", "héllo_wörld ١٢٣ 漢字"))
  cases.add(("\\s+", "a\t \u{00a0}b\u{2028}c"))
  cases.add(("\\d+", "x١٢٣y"))
  cases.add(("(?i)é+", "éÉ"))
  cases.add(("(?:ab)+", "ababab a"))
  cases.add(("\\x41\\u0042", "ABab"))
  cases.add(("\\t\\n\\r", "\t\n\r"))
  cases.add(("[\\b]", "a\u{0008}b"))
  cases.add(("a+?", "aaa"))
  cases.add(("<.*?>", "<a><bb>"))
  cases.add(("<.*>", "<a><bb>"))
  cases.add(("^(?:(\\d{3})-)?(\\d{4})$", "555-1234"))
  cases.add(("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", "someone@example.org"))
  for c in cases {
    val (pattern, input) = c
    report(pattern, input, template)
  }
  for bad in ["(", ")", "[a", "a**", "*", "\\q", "[z-a]", "a{3,2}", "(?<=a", "\\k<none>", "\\2(a)"] {
    report(bad, "a", "x")
  }
}

/// A linear congruential generator: the same sequence on every target.
ref record Rng {
  var state: Long
}

func next(r: in Rng, bound: in Int): Int {
  r.state = (r.state * 1103515245i64 + 12345i64) % 2147483648i64;
  ((r.state / 65536i64) % bound.toLong()).toInt()
}

func atom(r: in Rng, depth: in Int): String {
  val choice = next(r, if depth > 2 { 6 } else { 9 })
  if choice == 0 {
    "a"
  } else if choice == 1 {
    "b"
  } else if choice == 2 {
    "."
  } else if choice == 3 {
    "[ab ]"
  } else if choice == 4 {
    "\\w"
  } else if choice == 5 {
    "[^a]"
  } else if choice == 6 {
    "(" + sequence(r, depth + 1) + ")"
  } else if choice == 7 {
    "(?:" + sequence(r, depth + 1) + "|" + sequence(r, depth + 1) + ")"
  } else {
    "(?=" + sequence(r, depth + 1) + ")"
  }
}

func quantified(r: in Rng, depth: in Int): String {
  val a = atom(r, depth)
  if a.startsWith("(?=") {
    return a
  }
  val q = next(r, 12)
  if q == 0 {
    a + "*"
  } else if q == 1 {
    a + "+"
  } else if q == 2 {
    a + "?"
  } else if q == 3 {
    a + "*?"
  } else if q == 4 {
    a + "{1,2}"
  } else {
    a
  }
}

func sequence(r: in Rng, depth: in Int): String {
  var s = ""
  var n = 1 + next(r, 3)
  while n > 0 {
    s = s + quantified(r, depth)
    n = n - 1
  }
  s
}

func text(r: in Rng): String {
  var s = ""
  var n = next(r, 9)
  val letters = "ab c"
  while n > 0 {
    s = s + letters.substring(next(r, 4), 1)
    n = n - 1
  }
  s
}

func fuzz(): Unit {
  val r = Rng(state = 20261230i64)
  var i = 0
  while i < 1500 {
    val pattern = sequence(r, 0)
    report(pattern, text(r), "<$0,$1,$2>")
    i = i + 1
  }
}

/// A pattern that backtracks exponentially stops at its time limit.
func timeout(): Unit {
  val r = Re.compileWithTimeout("^(.*x){20}$", 0.2)
  match Re.tryIsMatch(r, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx!") {
    case Ok(found) -> println("finished " + toString(found))
    case Err(e) -> match e { case TimedOut(_) -> println("timed out"); case InvalidPattern(m) -> println("error " + m) }
  }
}

func main(): Unit {
  corpus()
  fuzz()
  timeout()
}
