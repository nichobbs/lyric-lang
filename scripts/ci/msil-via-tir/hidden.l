//! hidden.l - a top-level function without `pub` is a hidden export on dotnet (docs/70 section 9.4, D1205): emitted public under its
//! normal name and marked with the package's `LyricHiddenAttribute`, from the AST and the TIR lowering alike; `main`, a `pub`
//! function and an annotated one are not marked.  `msil-via-tir-e2e.sh` runs it both ways and looks for the attribute class.
package HiddenViaTirMsil

func helper(x: in Int): Int {
  x + 1
}

pub func open(x: in Int): Int {
  helper(x) * 2
}

func main(): Int {
  println(open(1))
  0
}
