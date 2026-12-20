# D1325: a `Unit` record field lowers from TIR as the `null` of its `Object` slot (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D271.

## Problem

Constructing a record with a field whose value is `Unit` (`Holder(value = (), tag = 9)`, a generic record at `T = Unit`) was refused (`a Unit field`, `unit_value_self_test`), although the AST path stores the one `Unit` value, a `null`, in the field's `Object` slot (D271).

## Decision

`spillFieldValue` lowers a `Unit` value like any other and lets `adaptTo` store it: the `null` of an `Object` slot, a fallback with the slot's type for a slot of any other type.

## Verification

`scripts/ci/jvm-via-tir/unitfield.l`: all functions from TIR, output identical to the AST path.
