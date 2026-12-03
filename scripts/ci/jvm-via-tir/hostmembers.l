//! hostmembers.l - host members with `Char` and `Byte` values and host constants, lowered from TIR on the JVM (docs/70
//! phase 4b, D1051): a `char` or `byte` argument, a `char` or `byte` result (checked or made unsigned at the boundary) and
//! a read of a public static field.
package HostMembersViaTirJvm

import Std.Core
import Std.Console as Console

extern type JCharacter = "java.lang.Character"

extern type JByte = "java.lang.Byte"

extern type JInteger = "java.lang.Integer"

extern type JMath = "java.lang.Math"

func isDigit(c: in Char): Bool {
  JCharacter.isDigit(c)
}

func upper(c: in Char): Char {
  JCharacter.toUpperCase(c)
}

func maxInt(): Int {
  JInteger.MAX_VALUE
}

func pi(): Double {
  JMath.PI
}

func parsed(s: in String): Byte {
  JByte.parseByte(s)
}

func unsigned(n: in Int): Int {
  JByte.toUnsignedInt(n.toByte())
}

func parsedSigned(s: in String): Int {
  JByte.parseByte(s).toInt()
}

func main(): Unit {
  Console.println(toString(isDigit('7')))
  Console.println(toString(isDigit('x')))
  Console.println(toString(upper('a')))
  Console.println(toString(maxInt()))
  Console.println(toString(pi()))
  Console.println(toString(parsed("100").toInt()))
  Console.println(toString(unsigned(200)))
  Console.println(toString(parsedSigned("-56")))
}
