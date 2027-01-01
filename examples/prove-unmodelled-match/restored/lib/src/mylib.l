//! A dependency's union named like the standard library's `Std.Http.HttpError`.
//! Its `Double` payload keeps it outside what the verifier models (#10592).
package Mylib

pub union HttpError {
  case Zap(v: Double)
  case Zop
}
