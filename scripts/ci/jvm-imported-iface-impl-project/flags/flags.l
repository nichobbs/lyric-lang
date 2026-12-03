//! flags.l - the library package of `jvm-imported-iface-impl-e2e.sh` (#9069 item 2): an interface and a record it returns a slice of.
package IFlags

pub record FlagEntry {
  key: String
  on: Bool
}

pub interface FlagStore {
  func listFlags(): slice[FlagEntry]
  func count(): Int
}
