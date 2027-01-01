//! `T?` over real BCL members (D1711): the host signatures stay `string`, the
//! `object` form is only the language's own, and the IL verifies.
package NullableIlVerify

import Std.Core

extern type NetPath = "System.IO.Path"

extern type NetEnv = "System.Environment"

record Reading {
  text: String?
}

// A `String?` argument and result declared on an extern target.
@externTarget("System.IO.Path.GetDirectoryName")
@externStatic
func declaredDirOf(p: in String?): String? = ()

// The same members resolved from host metadata.
func dirOf(p: in String?): String? {
  NetPath.GetDirectoryName(p)
}

func setAndGet(name: in String, value: in String?): String? {
  NetEnv.SetEnvironmentVariable(name, value)
  NetEnv.GetEnvironmentVariable(name)
}

func present(name: in String): String? {
  NetEnv.GetEnvironmentVariable(name)
}

func listed(xs: in slice[String?]): String {
  var acc = ""
  for x in xs {
    acc = acc + toString(x.toOption()) + ";"
  }
  acc + toString(xs.length) + (xs[0] ?? "z")
}

func main(): Unit {
  NetEnv.SetEnvironmentVariable("LYRIC_ILV", "/a/b")
  val here = present("LYRIC_ILV")
  val gone = present("LYRIC_ILV_ABSENT")
  println(declaredDirOf(here) ?? "none")
  println(declaredDirOf(gone) ?? "none")
  println(dirOf(here) ?? "none")
  println(setAndGet("LYRIC_ILV2", here) ?? "none")
  println(setAndGet("LYRIC_ILV2", gone) ?? "none")
  println(listed([here, gone]))
  println(toString(Reading(text = here)))
}
