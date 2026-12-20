//! generic_copy.l - a record `.copy(...)` inside a generic function, and in a record that is generic (docs/70 phase 4c part 19, D1311):
//! the AST monomorphiser desugared each `.copy` itself and reported M0005 and M0006 where it could not; the typed IR has a native
//! typed `.copy`, so the shapes those codes refused lower from it.  `msil-via-tir-e2e.sh` runs it both ways and requires the same output.
package GenericCopyViaTirMsil

record Tagged[T] {
  tag: String
  value: T
}

record Plain {
  name: String
  n: Int
}

func retag[T](x: in Tagged[T], tag: in String): Tagged[T] {
  x.copy(tag = tag)
}

func rename[T](p: in Plain, pad: in T): Plain {
  p.copy(name = p.name + "!")
}

func main(): Int {
  val a = Tagged(tag = "a", value = 7)
  val b = retag(a, "b")
  println(a.tag + b.tag + toString(b.value))
  val p = rename(Plain(name = "x", n = 3), 1.5)
  println(p.name + toString(p.n))
  val q = retag(Tagged(tag = "q", value = "s"), "r")
  println(q.tag + q.value)
  0
}
