package Impl.Lib

pub interface Shape {
  func area(self: in Self, scale: in Int = 2): Int
}

pub record Sq {
  s: Int
}

impl Shape for Sq {
  func area(self: in Sq, scale: in Int = 3): Int {
    self.s * scale
  }
}
