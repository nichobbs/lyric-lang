# D1015: native lowers the range-check conversion (CvRangeCheck) from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D925).

## Context

docs/01 section 2.2 makes a value reaching an inline range type (`Int range lo ..= hi`) a runtime contract on every target: parameters on entry, returns, refined `val`/`var`/`let` bindings, `var` after every assignment, record and union fields at construction and `.copy`, collection elements, function-value arguments, type-parameter instantiations and union payloads fail with `RangeViolated: <subject> must be in <type>`. On the AST path the pipeline inserts those checks as source rewrites (`insertRangeChecks` in the elaborator, `insertRangeSiteChecks` from the checker's `rangeCheckSites`), after the TIR is built from the checked file. The TIR carries the same positions as `CvRangeCheck` conversions, which the native lowering refused, so a function with one stayed on the AST path.

## Decision

1. `CvRangeCheck` on an integer range lowers to a comparison against the bounds (signedness of the underlying type, `..=` inclusive, `..` half-open, a missing bound open) and a `RangeViolated: <subject> must be in <type>` panic, the same text the managed targets raise. A float range keeps no bounds in `Ty` and stays on the AST path until it has them.
2. The subject (`Slot field i`, `element`, `Some payload`, `argument 1`) is the checker's own `RangeCheckSite.subject`. The pipeline hands the sites to the backend as `MiddleEndOptions.rangeSubjectsOut` (keyed by the value's span key; a compound assignment by the assignment's span), the native bridge carries them to `TirUnitInput.rangeSubjects` and the lowering reads them by the conversion's span. A conversion with no recorded site (a parameter, return or binding, which the elaborator words on the AST path) reads `value`.
3. A compound assignment (`r.f += 1`, `c += k`) checks its result against the place's range, not its right-hand side: the builder converts the operand to the place's underlying type, and `assignSlot` checks the result of the operator. A compound assignment to a list, map or buffer element of a range type stays refused until it is lowered the same way.

## Consequences

`scripts/ci/range-refinement-e2e.sh native` pins the panic and its text at every position the script lists (field, `.copy`, assignment, compound, union payload, function-value argument, list element add/assign/literal, generic record, `Option` payload, tuple element). Positions docs/01 exempts (a module-level `val`, which only T0015 checks, and a value from an `extern func`) are unchecked, as on the other targets.
