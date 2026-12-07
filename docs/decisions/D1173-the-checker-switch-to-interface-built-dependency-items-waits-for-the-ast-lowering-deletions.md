# D1173: the checker's switch to interface-built dependency items waits for the MSIL and JVM AST lowering deletions; the census runs in CI (docs/70 phase 5b)

**Status:** accepted; the CI check is implemented. Follows D1171 and D1172; the ruling is the coordinator's.

## Context

`Lyric.IfaceItems` builds a dependency's declaration items from its package interface, and `lyric interface census` shows they equal the contract metadata's for every compiler package. The checker could therefore read a package from its interface when its census is empty. But the MSIL and JVM AST lowerings fill an omitted defaulted argument from the declaring package's default thunk (`__lyric_default__...`, the contract's `= Pkg.<thunk>()` parameter form), while the interface carries a default as typed TIR only (D482). Interface-built items are right for the checker and the TIR builder, not for those lowerings.

## Decision

1. The checker is not switched to interface-built items while an AST lowering remains. A switch limited to packages with no defaulted parameter or field would be a transitional branch with its own tests, to be removed later, and would make the consumer path depend on a package property unrelated to correctness.
2. The switch is made for every package at once when 4b and 4c delete the MSIL and JVM AST lowerings; the old contract-metadata path then stays only as the counted fallback for an artifact the seed built.
3. Until then the census stays at parity: `scripts/ci/iface-census.sh`, run by `compiler-self-tests-batch.sh`, builds the standard library with the binary under test and fails when any package of the staged compiler bundle differs. It skips, with a notice, a bundle whose interfaces are older than format 10.
