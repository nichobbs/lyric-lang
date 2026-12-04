//! kinds.l - an interface and an enum of another package (`Std.Http.HttpClient`, `Std.Http.HttpMethod`) as parameters and results of
//! functions lowered from TIR (docs/70 phase 4b, D993): the lowering knows the classes of the bundle's interfaces and enums, not only the
//! unit's own.
package KindsViaTirJvm

import Std.Core
import Std.Http
import Std.Console as Console

func passClient(c: in HttpClient): HttpClient {
  c
}

func passMethod(m: in HttpMethod): HttpMethod {
  m
}

func main(): Int {
  val m = passMethod(HttpMethod.GET)
  Console.println(if m == HttpMethod.GET { "get" } else { "other" })
  0
}
