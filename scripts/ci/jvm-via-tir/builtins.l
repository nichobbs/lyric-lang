//! builtins.l - `String` methods and integer bit operations lowered from TIR on the JVM (docs/70 phase 4b, D948).
package BuiltinsViaTirJvm

import Std.Core
import Std.Console as Console

func words(s: in String): String {
  s.trim().toUpper() + "|" + s.trimStart().toLower() + "|" + s.trimEnd()
}

func edits(s: in String): String {
  s.replace("a", "o").substring(1, 3) + s.substring(2)
}

func tests(s: in String): String {
  (if s.contains("an") { "c" } else { "-" }) + (if s.startsWith("ba") { "s" } else { "-" }) +
    (if s.endsWith("na") { "e" } else { "-" })
}

func bits(a: in Int, b: in Int): Int {
  a.and(b) + a.or(b) * 10 + a.xor(b) * 100 + a.shl(2) * 1000 + a.shr(1) * 10000
}

func wide(a: in Long, mask: in Long, one: in Long, two: in Long): Long {
  a.shl(33).shr(31).and(mask).or(one).xor(two)
}

func low(a: in Int): Int {
  a.toByte().toInt()
}

func main(): Unit {
  Console.println(words("  Hello  "))
  Console.println(edits("banana"))
  Console.println(tests("banana"))
  Console.println(toString(bits(12, 10)))
  Console.println(toString(wide(5, 255, 1, 2)))
  Console.println(toString(low(300)))
  Console.println(toString(low(200)))
}
