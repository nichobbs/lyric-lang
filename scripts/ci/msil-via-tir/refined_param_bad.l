//! refined_param_bad.l - a call that violates an inline range parameter panics on entry with the AST path's text (docs/70 phase 4c part 18, D1356).
package RefinedParamBadFixture

func half(x: in Int range 0 ..= 100): Int {
  x / 2
}

func main(): Int {
  var n = 99
  n = n + 2
  println(toString(half(n - 2)))
  println(toString(half(n)))
  0
}
