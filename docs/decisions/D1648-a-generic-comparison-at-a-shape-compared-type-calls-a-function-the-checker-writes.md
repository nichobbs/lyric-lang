# D1648: `==` through a type parameter at a shape-compared type calls a comparison the checker writes (#10245)

**Status:** accepted; implemented. Extends D1093, D167, D1535.

## Problem

`a == b` written at a type parameter reaches the typed IR as one `IoEq` on `T`. D1535 rewrote it for a record whose arguments compare plainly. A
tuple, union, distinct type or array argument kept the `IoEq`, because comparing it follows the `EqShape` the checker records only where the type
is written. `same[Box[(Int, String)]]` then printed `false` for equal values on `--target dotnet`, printed `true` on the JVM and did not build on
native.

The same route was also broken on `--target dotnet` for `toString`: a renderer the pipeline wrote only for a generic body's use had no AST
declaration, so the MSIL code generator had no token for it and refused the build (`I0004`).

## Decision

1. `Tir.Mono` asks the pipeline for a comparison of each tuple, array or named type that a generic body's `==`/`!=` is instantiated at and that
   no other rule handles (`ShowRequest.isEq`), and rewrites the comparison into a call of it.
2. The checker writes `__lyric_eqat_<type>(a: T, b: T): Bool { a == b }` (`eqHelperFor`) when `T` needs an `EqShape` or is an applied generic
   record, and nothing otherwise, so the rules of D167 and D172 apply unchanged and are not restated in the middle end. A `Float` or `Double` alone
   at `T` keeps the IEEE rule of D1535; inside a compared tuple, union or record `NaN` equals `NaN`.
3. All three backends emit these helpers, and the `toString` renderers, as closed instances. They are recognised by name
   (`Tir.isPipelineHelperName`), as none has a declaration in the source.
4. Native lowers `==`/`!=` on two tuples through the field-by-field comparison it already writes for by-value records.

## Verification

`scripts/ci/{msil,jvm,native}-via-tir/shapeeqargs.l`, one program on all three targets (native also under AddressSanitizer), run by the
`*-via-tir-e2e.sh` scripts.
