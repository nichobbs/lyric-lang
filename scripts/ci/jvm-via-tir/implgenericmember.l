package ImplGenericMember

import Std.Core
import Std.Console as Console

interface Echo {
  func id[V](self: in Self, v: in V): V
}

record Label {
  text: String
}

impl Echo for Label {
  func id[V](self: in Label, v: in V): V = v
}

func echoTwice(e: in Echo, n: in Int, s: in String): String = toString(e.id(n)) + e.id(s)

func main(): Int {
  val l = Label(text = "t")
  Console.println(toString(l.id(8)))
  Console.println(l.id("z"))
  Console.println(echoTwice(l, 3, "a"))
  0
}
