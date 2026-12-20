//! The interface of a restored dependency: a method written without `self` whose clause calls a function of this package.
package RLib

import Std.Core

@pure
pub func positive(n: in Int): Bool {
  n > 0
}

pub interface Sink {
  func put(n: in Int): Int
    requires: positive(n)
}
