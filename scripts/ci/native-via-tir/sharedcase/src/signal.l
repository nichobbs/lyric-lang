package Shared.Signal

import Std.Core

pub enum Signal {
  case Green
  case Amber
  case Red
}

pub func signal(): Int {
  match Green {
    case Green -> 10
    case Amber -> 200
    case Red -> 300
  }
}
