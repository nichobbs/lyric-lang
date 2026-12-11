package Ti.Lib

pub record Box[T] {
  v: T

  func get(self: in Box[T]): T = v
}
