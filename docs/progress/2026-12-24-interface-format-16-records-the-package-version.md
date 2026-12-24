# Package interface format 16 records the package version and stability (D1573)

The interface header carries `[package].version` (`0.0.0` without one). The MSIL, JVM and native backends record it as they embed the interface, and a consumer of a format-16 library takes its AssemblyRef version and `builtAgainst` / W0044 version from it instead of the contract metadata. An empty value in a format-16 interface is rejected. This lets the contract metadata reads of D1565 slices 2 and 3 be removed.

The header's version and each declaration's stability are both new in format 16. `lyric public-api-diff` now compares package interfaces, which fixes a bug: the contract metadata it read before recorded no stability or contract clauses, so removing an `@experimental` declaration was reported as breaking and `requires:` / `ensures:` changes were not reported.
