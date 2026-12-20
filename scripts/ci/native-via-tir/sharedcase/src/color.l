package Shared.Color

import Std.Core

pub enum Color {
  case Red
  case Green
}

pub func color(): Int {
  match Green {
    case Red -> 100
    case Green -> 11
  }
}
