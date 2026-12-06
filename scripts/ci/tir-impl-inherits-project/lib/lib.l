//! The interface whose clauses an `impl` in another package inherits.
package ILib

pub interface Stepper {
  func step(self: in Stepper, k: in Int): Int
    requires: k > 0
    ensures: result >= 0
}
