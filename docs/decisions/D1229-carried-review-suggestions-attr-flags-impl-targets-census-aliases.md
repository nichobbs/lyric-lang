# D1229: named attribute flag bits, resolved impl targets and a census alias test (docs/70 phase 5b, part 3 slice 5)

**Status:** accepted; implemented. Closes the three review suggestions carried over from 5b part 2 (#8613). No format change.

## Decision

1. `iface_encode.l` names the eight bits of the `IfAttrs` flags byte (`attrFlagRef` ... `attrFlagEntry`) and builds and reads the byte through them; the encoded bytes are unchanged. The byte is full: a ninth attribute needs a second byte and a format version.
2. An `impl` is recorded when the type it targets, as the checker resolves it, is declared by the package (its DefPath is under the package's), not merely when the target's simple name matches a `pub` type of the package. An impl of another package's type that shares a simple name with one of the package's own `pub` types is no longer recorded.
3. `lyric interface census` compares two renderings of a package's declarations after renaming the aliases of one host type to the smallest name (`externAliases`, `renameAliases`). They are now public and covered by `cli_interface_census_self_test.l`: the smallest name wins, a generic alias is its name without arguments, only whole identifiers are renamed.
