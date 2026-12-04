//! methods.l - instance methods a record declares in its body, and calls of them, lowered from TIR on dotnet (docs/70
//! phase 4c, D966); `msil-via-tir-e2e.sh` runs it both ways.
package MethodsViaTirMsil

record Counter {
  start: Int
  step: Int

  func after(self: in Counter, n: in Int): Int {
    self.start + self.step * n
  }

  func describe(self: in Counter): String {
    "from " + toString(self.start) + " by " + toString(self.step)
  }

  func isFlat(self: in Counter): Bool {
    self.step == 0
  }

  func twice(self: in Counter, n: in Int): Int {
    self.after(n) + self.after(n)
  }
}

func total(c: in Counter): Int {
  c.after(3) + c.twice(1)
}

func main(): Unit {
  val c = Counter(start = 10, step = 5)
  println(c.after(2))
  println(c.describe())
  println(c.isFlat())
  println(Counter(start = 1, step = 0).isFlat())
  println(total(c))
}
