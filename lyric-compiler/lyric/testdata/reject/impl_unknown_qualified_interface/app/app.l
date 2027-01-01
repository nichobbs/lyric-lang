package App

record R { x: Int }

impl Std.Core.Nope for R {
  func f(self: in R): Unit { () }
}
