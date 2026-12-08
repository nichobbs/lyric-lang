# D1254 - the MSIL TIR lowering lowers `Int` range checks with the AST path's panic text

**Status:** accepted; implemented (docs/70 phase 4c part 14). Extends D1253, which left `CvRangeCheck` on the AST path.

## Decision

- **`CvRangeCheck` to an inline `Int` range type** (`Int range 1 ..= 65535`, `0 .. 10`, `0 ..`) lowers from TIR: the value is stored in a temporary, compared with each recorded bound (an exclusive upper bound branches on `clt`, an inclusive one on `cgt`), and the out-of-range path panics with `RangeViolated: <subject> must be in <type>`, the text of the AST path's elaborated assert.
- **The subject** is not on the node. A `val`/`var` initializer and a `return` value name `<function> <binding>` / `<function> result` (the contract elaborator's `range_checks.l` text), taken from the statement; a value at a position the elaborator does not cover (a record field, an element, an argument through a function value) takes the subject the checker recorded for its span (`PipelineOptions.rangeSubjectsOut`, carried per package by `msilBundleTir` as `TirUnitInput.rangeSubjects`), as Jvm.TirLower does. A check with neither stays on the AST path rather than print different text.
- **A literal in range** needs no check (out of range it is T0015 or, as an operand, below).
- **Operators act on the values.** The builder wraps a comparison operand in a check against the other operand's refined type (`Srv.idle <= 0` checks `0` against `Int range 1 ..= 2147483647`); the AST path checks no operand of an operator, so `lowerBinary` drops the wrapper and compares the underlying types.
- A refined `Long` or `Double` stays on the AST path (its bounds are not recorded on the node, D1253), and so does a refined return that is not an explicit `return` (the builder writes no conversion there).

## Verification

`msil-via-tir-e2e.sh`: `never_refined.l` is a full-census fixture, `range_check.l` pins the in-range value, the exclusive and inclusive bounds and the first line of the uncaught panic against the AST build; lyric-grpc's `serverConfigProblem` has no fallback.
