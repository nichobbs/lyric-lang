# D1597: five AST body rewrites are deleted from the front-end check (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1596 (#8613).

## Context

`pipeCheckFront` rewrote function bodies on the AST after type checking. The typed IR is built before these rewrites, so no backend body depends on them. The remaining readers of the rewritten file are the mode checker, the field lock-safety audit, item pre-scans and the native standard-library check cache.

## Decision

- Deleted: `wrapInvariantConstructions`, `lowerDistinctOps`, `lowerRecordSites`, `lowerOverflowChecks` and `insertRangeSiteChecks`, with `overflow.l`, `range_sites.l`, `pipeDropRangeHelpers` and the range-checker name handling in the JVM bridge. `distinct_ops.l` keeps only the structural equality lowering that value-generic specialisation still uses.
- The AST builders that other lowerings used from `overflow.l` move to `contract_elaborator/ast_build.l`.
- Deleted checker tables and their recording code: `distinctOpSites`, `distinctCompoundSites`, `overflowSites`, `overflowCompoundTemps` and the `CompoundTemps` record. The T0030 and T0134 diagnostics on compound assignment to an impure target are kept.
- Kept: `applyCovariantSites`, `lowerShowSites` and `lowerArraySites`. The first two add items that the backends pre-scan; arrays are read by the native array lowering.
- The mode checker and the field lock-safety audit now see source-level bodies for these constructs.

## Tests

`typechecker_self_test.l`: "a ULong converts to Long, Double and Float through an overflow site (#8450)" is renamed to "a ULong converts to Long, Double and Float (#8450)". It keeps the clean-diagnostics assertions and drops those on the deleted `overflowSites` table, including the no-site case, whose only subject was that table.

`llvm_project_self_test.l` gains a case where a standard-library function is reached only through a `requires:` an `impl` method inherits from its interface.
