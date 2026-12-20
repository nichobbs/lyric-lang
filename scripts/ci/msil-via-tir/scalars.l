//! scalars.l - a program whose functions are all scalar, so `--via-tir` lowers them from TIR on dotnet
//! (docs/70 phase 4c, D961); `msil-via-tir-e2e.sh` runs it both ways.
package ScalarsViaTirMsil

func classify(x: in Int): Int {
  match x {
    case 1 -> 10
    case 2 -> 20
    case 3 -> 20
    case n if n > 100 -> n
    case _ -> 0
  }
}

func sumTo(n: in Int): Int {
  var acc = 0
  for i in 0 ..= n {
    acc += i
  }
  acc
}

func countUp(n: in Int): Int {
  var i = 0
  while i < n {
    i += 1
  }
  i
}

func skipOdd(n: in Int): Int {
  var acc = 0
  for i in 0 .. n {
    if i % 2 == 1 {
      continue
    }
    acc += i
  }
  acc
}

func quot(a: in Int, b: in Int): Int {
  a / b
}

func both(a: in Bool, b: in Bool): Bool {
  a and b
}

func widen(x: in Int): Long {
  val big: Long = x.toLong()
  big * 3000000000
}

func scale(x: in Double, k: in Double): Double {
  if x < 0.0 {
    return 0.0 - x * k
  }
  x * k + 0.5
}

func early(n: in Int): Int {
  if n > 10 {
    return n - 10
  }
  n
}

func fact(n: in Long): Long {
  if n <= 1 {
    1
  } else {
    n * fact(n - 1)
  }
}

func firstAbove(limit: in Int): Int {
  var i = 0
  while true {
    i += 7
    if i > limit {
      break
    }
  }
  i
}

func main(): Unit {
  println(classify(1))
  println(classify(3))
  println(classify(500))
  println(classify(50))
  println(sumTo(4))
  println(countUp(7))
  println(skipOdd(10))
  println(quot(20, 4))
  println(both(true, false))
  println(widen(2))
  println(scale(-2.0, 3.0).toInt())
  println(scale(2.0, 3.0).toInt())
  println(fact(10))
  println(firstAbove(30))
  println(early(25))
  println(early(4))
}
