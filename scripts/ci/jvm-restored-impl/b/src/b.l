//! A restored library with a member-less `impl` of another library's interface and an `impl` of a host interface whose
//! member returns a `byte[]`.
package RB

import RA

extern type Key = "java.security.Key"

pub record Plain {
  n: Int
}

impl Greeter for Plain {
}

pub record MyKey {
  n: Int
}

impl Key for MyKey {
  func getAlgorithm(self: in MyKey): String {
    "none"
  }

  func getFormat(self: in MyKey): String {
    "RAW"
  }

  func getEncoded(self: in MyKey): slice[Byte] {
    [1u8, 2u8, 3u8]
  }
}
