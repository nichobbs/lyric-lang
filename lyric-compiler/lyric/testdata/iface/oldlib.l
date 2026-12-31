package OldLib

import Std.Core
import Std.Collections

pub interface Shape {
  func area(): Int
  func larger(other: Self): Bool
}

pub record Box {
  pub size: Int

  func same(other: Box, fallback: Option[Self]): Self = self
}

pub record SelfService {
  pub id: Int

  func merge(other: SelfService): SelfService = self
}

impl Shape for Box {
  func area(): Int = self.size
  func larger(other: Box): Bool = self.size > other.size
}

pub func pick[T](items: in List[T], at: in Int): T = items[at]

pub func apply(f: (Int, Int) -> Int, x: in Int): Int = f(x, x)

pub func apply(f: (Int) -> Int): Int = f(1)
