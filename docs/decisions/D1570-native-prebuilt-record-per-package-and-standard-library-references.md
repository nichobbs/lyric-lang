# D1570: the native build record is per package and names the standard-library symbols the archive needs (docs/76 N-P1)

**Status:** accepted; implemented. Refines D1564 item 1 and docs/76 sections 2 and 7.

## Context

A consumer that reads a dependency from its interface has no body to walk, so it cannot learn which standard-library functions the archive refers to, and no prebuilt standard library exists before N-P2. Two ways to find them: read the undefined symbols of the archive with `llvm-nm`, or have the producer record them.

docs/76 also describes one `native.toml` for a whole library directory. N-P0 builds one archive per package.

## Decision

1. The producer records the standard-library symbols its object declares and does not define (`std_symbols`), and the standard-library packages of its build (`std_packages`). The consumer roots those symbols in its reachability walk. The producer already computes the set when it partitions the module, so the record needs no tool on the consumer's machine and no parsing of an object format (`llvm-nm` output differs by format and would need a symbol-to-function mapping on the consumer side anyway).
2. The record is `<Pkg>.native.toml`, one per package, beside `<Pkg>.lyri` and `lib<Pkg>.a`. A satellite package (N-P3) holds one such set per package.
3. The record also lists the library's own imports: the names in which its interface's declarations are written.

## Consequences

- A symbol name is part of the record, so a change to the symbol naming rule is already a `native_abi` bump (D1564).
- N-P2 keeps `std_symbols` readable; a prebuilt standard library makes the consumer's rooting unnecessary.
