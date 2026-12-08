# D1254 - the MSIL TIR lowering lowers `Int` range checks with the AST path's panic text

**Status:** accepted; implemented (docs/70 phase 4c part 14). Extends D1253, which left `CvRangeCheck` on the AST path.

## Decision

- **`CvRangeCheck` to an inline `Int` range type** (`Int range 1 ..= 65535`, `0 .. 10`, `0 ..`) lowers from TIR: the value is stored in a temporary, compared with each recorded bound (an exclusive upper bound branches on `clt`, an inclusive one on `cgt`), and the out-of-range path panics with `RangeViolated: <subject> must be in <type>`, the text the contract elaborator's assert gives the AST path (`contract_elaborator/range_sites.l`).
- **The subject** is the name the checker recorded for the checked value's span (`PipelineOptions.rangeSubjectsOut`), as Jvm.TirLower reads it: `msilBundleTir` takes the maps per package and `TirUnitInput.rangeSubjects` carries it to `TirLowerEnv.rangeSubjects`; with no exact entry the one recorded span inside the value's wins, else `value`.
- A refined `Long` or `Double` stays on the AST path (its bounds are not recorded on the node, D1253).

## Verification

`msil-via-tir-e2e.sh`: `never_refined.l` is now a full-census fixture, the new `range_check.l` pins the in-range value, the exclusive and inclusive bounds and the first line of the uncaught panic against the AST build.
