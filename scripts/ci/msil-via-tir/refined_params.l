//! refined_params.l - an `in` parameter and a result of an inline range type: the parameter is checked on entry and the result at every exit (the tail,
//! `if` and `match` branches, an explicit `return`), with the AST path's panic text, lowered from TIR on dotnet (docs/70 phase 4c part 18, D1356);
//! `msil-via-tir-e2e.sh` runs it both ways.
package RefinedParamsFixture

func half(x: in Int range 0 ..= 100): Int range 0 ..= 100 {
  x / 2
}

func scale(x: in Double range 0.0 ..= 1.0, k: in Double): Double range 0.0 ..= 10.0 {
  x * k
}

func pick(n: in Long range 0 ..= 9): Long range 0 ..= 9 {
  if n > 4 {
    n - 1i64
  } else {
    n + 1i64
  }
}

func classify(n: in Int range 0 ..= 3): Int range 0 ..= 3 {
  match n {
    case 0 -> 3
    case _ -> n - 1
  }
}

func early(n: in Int): Int range 0 ..= 5 {
  if n > 100 {
    return 5
  }
  n
}

func main(): Int {
  println(toString(half(50)))
  println(toString(scale(0.5, 4.0)))
  println(toString(pick(7i64)))
  println(toString(pick(2i64)))
  println(toString(classify(0)))
  println(toString(classify(3)))
  println(toString(early(200)))
  println(toString(early(3)))
  println(toString(early(9)))
  0
}
