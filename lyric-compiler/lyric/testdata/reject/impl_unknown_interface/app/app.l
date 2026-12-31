package App

record R { x: Int }

impl Nope for R {
  func f(self: in R): Unit { () }
}
