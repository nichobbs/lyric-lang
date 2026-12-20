package Same.Lib

pub record Box[T] {
  v: T
}

pub func box[T](x: in T): Box[T] {
  Box(v = x)
}

pub func unbox[T](b: in Box[T]): T {
  b.v
}

pub func twice[T](f: in (T) -> T, x: in T): T {
  f(f(x))
}
