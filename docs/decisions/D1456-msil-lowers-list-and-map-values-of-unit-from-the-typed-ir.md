# D1456 - MSIL lowers `List[Unit]` and `Map[_, Unit]` from the typed IR (docs/70 phase 4c part 27)

**Status:** accepted; implemented (closes #10092 for MSIL; the JVM already runs the same program). Extends D1450 (`Unit` is a value stored as `null` in an `object` slot).

## Context

`unit_value_self_test` had three refusals left after D1450: `newList()` and `newMap()` at a `Unit` element and the reads of such elements. `listElemTy` and `mapTys` returned no element type for `Unit`, so the calls fell through to the generic-function path the typed IR has no body for.

## Decision

A `Unit` element or map value is an `object` slot (`List<object>`, `Dictionary<_, object>`), as the AST lowering has it.

- `listElemTy` and `mapTys` give `object` for a `Unit` element (`Never` still has none).
- Storing a `Unit` element (`add`, `set`, insert, `m[k] = v`) evaluates the operand for its effects and pushes `null`.
- Reading one (`xs[i]`, `m[k]`) loads the slot and pops it, since a `Unit` expression leaves nothing on the stack.
- Every other site compares the element type with the expression's and still refuses a `Unit` where it does not handle it (a `for` over the list, an equality), so no site reads the slot as a value.

## Verification

`scripts/ci/msil-via-tir/list_unit.l` (3 of 3 from TIR, output identical to the AST build) and `map_unit.l` (strict only: the AST lowering emits an invalid program for a `Map[_, Unit]` assignment). Under `LYRIC_MSIL_TIR_STRICT=1`, `unit_value_self_test` builds and passes 24 of 24.
