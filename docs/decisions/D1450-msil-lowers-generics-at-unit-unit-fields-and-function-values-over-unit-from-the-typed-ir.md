# D1450 - MSIL lowers generics at `Unit`, `Unit` fields and function values over `Unit` from the typed IR (docs/70 phase 4c part 26)

**Status:** accepted; implemented. Extends D271 (`Unit` is an ordinary value), D1284 (`Unit` parameters and arguments), D1325 (a `Unit` record field).

## Context

Strict mode refused seven shapes of `unit_value_self_test`: an instance at `Unit` (`idg[Unit](T)`), a field of a generic record at `Unit`, a function value `func(Unit): Unit`, a lambda with a `Unit` parameter and a captured `Unit` local.

## Decision

A `Unit` is the `null` of an `object` slot wherever storage is needed, and a read of a `Unit` local leaves nothing.

- **Instance parameter:** `tirInstanceHeaderProblem` accepts a by-value `Unit` parameter and the instance header gives it the type `object`; the body and callers already treat an `object` slot as the `Unit` slot (D1284).
- **Field:** a `Unit` value stored in an `object` field evaluates for its effects and pushes `null`; a `Unit` read of an `object` field pops the loaded value (records and generic records).
- **Function value:** a `Unit` parameter is an `object` of the erased `Func`/`Action`; the caller passes `null` after evaluating the argument, and the lambda declares no local for it (a typed delegate keeps the refusal).
- **Capture:** a by-value `Unit` local has no closure field; the closure body sees the local as value-less.
- **`toString` of a `Unit` expression** now evaluates the operand before pushing `"()"`; before, its effects were dropped (the AST lowering ran them). Found by the new fixture.

`List[Unit]` and `Map[_, Unit]` (three refusals of the same test) are not lowered: the element would be an `object` and about 30 sites that read or write elements need the same treatment. Tracked in the issue linked from the progress entry; those functions stay refused in strict mode.

## Verification

`scripts/ci/msil-via-tir/unitgeneric.l` (output identical to the AST build). `unit_value_self_test` outside strict mode 24 of 24; under strict mode only the three `List`/`Map` refusals remain.
