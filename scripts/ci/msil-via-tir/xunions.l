//! xunions.l - unions declared in the bundled standard library, built, passed and matched from TIR on dotnet (docs/70
//! phase 4c, D971); `msil-via-tir-e2e.sh` runs it both ways.
package XunionsViaTirMsil

import Std.Errors

func bad(s: in String): ParseError {
  ParseError.InvalidFormat(input = s, expected = "digits")
}

func render(e: in ParseError): String {
  match e {
    case InvalidFormat(input, expected) -> input + " is not " + expected
    case OutOfRange(value, bounds) -> value + " outside " + bounds
  }
}

func missing(p: in String): IOError {
  IOError.FileNotFound(path = p)
}

func kind(e: in IOError): Int {
  match e {
    case FileNotFound(_) -> 1
    case EndOfInput(_) -> 2
    case _ -> 0
  }
}

func main(): Unit {
  println(render(bad("abc")))
  println(render(ParseError.OutOfRange(value = "300", bounds = "0..255")))
  println(kind(missing("/x")))
  println(kind(IOError.EndOfInput(source = "stdin")))
  println(kind(IOError.KeyNotFound(key = "k")))
}
