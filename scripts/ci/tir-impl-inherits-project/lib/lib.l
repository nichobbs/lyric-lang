//! The interface whose clauses an `impl` in another package inherits.
package ILib

pub interface Stepper {
  func step(self: in Stepper, k: in Int): Int
    requires: k > 0
    ensures: result >= 0
}

/// A method written without a `self` parameter: its contract's first slot is the implicit receiver (#9043, #8983).
pub interface Sink {
  func put(n: in Int): Int
    requires: n > 0
}
