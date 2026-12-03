# D1017: native lowers constructor patterns under tuples and records, structural list scans, and `Long` array indexes and literals from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1016).

## Context

Four groups of the strict census were small gaps in `llvm_tir.l`, each the AST path's behaviour with no TIR counterpart:

1. `match p { case (Some(s), w) -> ... }`: `patBind` bound the elements of a tuple or record pattern but handed a constructor pattern to nothing, so `s` had no slot ("a local with no slot", 9 functions in `llvm_collections_self_test.l` and others).
2. `xs.contains(v)` and `xs.indexOf(v)` on a `List` of unions or records: the scan was limited to scalars and strings, though the code generator's scan compares any registered type with `emitValueEqN`.
3. `a[i]` with a `Long` index on an `array[n, T]`: only `i32` was accepted.
4. `[7, 8]` where an `array[2, Long]` is expected: the integer literals reached the lowering as `Int`.

## Decision

1. `patBind` binds a tuple or record element through `patBindAny`, which opens a union value and binds its case fields (`patBindU`) and otherwise binds as before.
2. `lowerListScan` accepts a list whose element is a registered union or record without type arguments, taking the same scan function the AST path uses.
3. `arrayIndexValue` accepts an `i64` index: it is range-checked at its own width, so a value past `Int` cannot wrap into range, and the out-of-range message prints it as a `Long`; the access takes its truncation.
4. `lowerArrayLit` widens an integer literal element to an `i64` element type.

## Consequences

`llvm_collections_self_test.l`, `llvm_fixed_array_self_test.l`, `hoisted_literal_shape_self_test.l` and `inout_array_element_self_test.l` pass on native with those functions lowered from TIR. Still on the AST path from the same suites: the zero value of an array of records with defaults, a copy of an array of arrays, an or-pattern that binds, and a destructuring `let` of a case pattern.
