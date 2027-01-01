//! An interface of a restored dependency whose only method has a default.
package RA

pub interface Greeter {
  func greet(n: in Int): Int {
    n + 40
  }
}
