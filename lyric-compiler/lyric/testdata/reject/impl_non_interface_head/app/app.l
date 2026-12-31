package App

record R { x: Int }

record NotAnInterface { y: Int }

impl NotAnInterface for R {
  func f(self: in R): Unit { () }
}
