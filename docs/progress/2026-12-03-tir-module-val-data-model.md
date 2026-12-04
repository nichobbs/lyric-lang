# TIR module values (docs/70 phase 3c, D1035)

`TPackage.vals` carries every single-name module-level `val` as a `TModuleVal` with a typed initialiser: built by `buildModuleVals`, rewritten by the passes (propagate, loops, await hoist, unsigned, erase, contracts, mono), checked by the verifier. A destructuring `val` or an initialiser that does not build is counted as uncovered, not an error. Native lowers the initialisers from it (4a part 19).
