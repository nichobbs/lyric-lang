# D1156 - A String isEmpty read is its length compared with zero

**Status:** shipped

The checker types `s.isEmpty` on a `String` as a field-style `Bool` (`builtinMember`), but `Lyric.Tir.Build` named only `length` among a string's built-in properties, so the read was I0002 "no case for a member access that is not a record field (String.isEmpty)" on every target (#9780, found with D1155). A new built-in would need a lowering on the JVM, MSIL and native backends; the builder instead builds `s.isEmpty` as the equality of the `String.length` built-in with the `Int` literal `0`, nodes every backend already lowers. It applies to a `String` the checker typed, a local the builder typed from its declaration, and the unchecked host `String` receiver D1155 settles. Pinned by `tir_build_self_test.l`.
