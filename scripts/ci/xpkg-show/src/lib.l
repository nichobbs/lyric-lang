package XpkgShow.Lib

import Std.Core
import Std.Collections

pub func showIt[T](v: in T): String {
  toString(v)
}

pub func showList[T](v: in T): String {
  val xs: List[T] = newList()
  xs.add(v)
  toString(xs)
}

pub record Wrap[T] {
  pub value: T
}

pub func wrapped[T](v: in T): String {
  "${Wrap(value = v)}"
}
