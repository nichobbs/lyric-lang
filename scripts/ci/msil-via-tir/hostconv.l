//! hostconv.l - host values used where the language has its own type, lowered from TIR on dotnet (docs/70 phase 4c, D1147): a host
//! `byte[]` result as a `slice[Byte]`, a `slice[Byte]` passed where the host wants its `byte[]` (no copy: the two are the same CLR
//! array), a host `String` read as a `String`.
package HostConvViaTirMsil

import Std.Core

extern type Encoding = "System.Text.Encoding"

extern type Convert = "System.Convert"

func utf8(s: in String): slice[Byte] {
  Encoding.UTF8.GetBytes(s)
}

func base64(bs: in slice[Byte]): String {
  Convert.ToBase64String(bs)
}

func total(bs: in slice[Byte]): Int {
  var t = 0
  for b in bs {
    t = t + b.toInt()
  }
  t
}

func main(): Int {
  println(base64(utf8("hello")))
  println(total(utf8("AB")))
  return 0
}
