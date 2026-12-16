# D1470 - Refined `inout` parameters, generic records at a range-typed instance and range bounds lower from the typed IR on every target (docs/70 phase 4c part 30)

**Status:** accepted; implemented. Closes #10118, #10119 and #10120. Extends D1356 (a refined parameter is checked on entry from the TIR), D1281 and D1344 (range-checked assignment) and D1464 (MSIL compound assignment to a range-typed element).

## Context

Strict mode (`LYRIC_MSIL_TIR_STRICT=1`) refuses a function the TIR cannot lower instead of falling back to the AST lowering, and it is about to become the default (D1404). Three refined-type shapes still stopped it:

1. An `out` or `inout` parameter of a range type (`p: inout Int range 0 ..= 3`). MSIL refused it as a "refined hazard" and a write named the wrong slot; the JVM lowering sent it to the fallback (J0010).
2. A generic record built at a range-typed instance (`val b: BoxV[Int range 0 ..= 3] = BoxV(v = start)`). The builder typed the construction at the inferred `BoxV[Int]` and the I0002 census refused the conversion to `BoxV[Int range ...]`, and a compound assignment to such a field on MSIL was unguarded.
3. A `for` whose bound has a range type (`for i in lo ..= 2` with `lo: Int range 0 ..= 3`). The range expression was typed from the bounds as they were, an `Int range`, and the verifier refused it (I0003 "range bounds: expected Int range 0 ..= 10 but found Int").

Native lowered the element compound assignments (`xs[i] += v` on a list, map or heap array of a range type) as an N0007 refusal.

## Decision

- `Tir.Build` reads the bounds of a `for` over a range at the underlying type (`buildForIter` unrefines them); the loop variable and the checks are unchanged.
- `Tir.Build` (`retypeConstruct`) builds a fresh record at the expected instance, taking the field types from the declaration (`recordFieldTysOf`) at that instance, so an annotated `BoxV[Int range 0 ..= 3]` is a construction whose field is range-checked.
- MSIL: `refinedHazard` no longer refuses an `out` or `inout` refined parameter; the function's parameters are in `c.localNames`, so a write names the parameter (`RangeViolated: <package>.<function> p must be in Int range 0 ..= 3`, as the AST path says it). `lowerGenericRecordFieldSet` checks a compound assignment to a refined field of a generic record.
- JVM: an `out` or `inout` refined parameter is no longer a fallback; the by-reference assignment branch requires the value to have the parameter's type only for a plain assignment (`AkSet`), a compound one being checked after the operation.
- Native: `compoundElem` takes the place type and the place's span and checks the result with `checkRangeValue` before the store, for a list, a map and a heap array; the N0007 "compound assignment to an element of a range type" refusal is gone.

On all three targets the three shapes and the element compound assignments now lower from the TIR, and a value outside the range panics where it is stored.

## Known gap, not fixed here

The JVM and native lowerings name the subject of a range violation `value` for a local or a parameter (`RangeViolated: value must be in Int range 0 ..= 3`) where MSIL names the variable (`p`, `c`) and the AST path did too. Fields, elements, payloads and arguments are named on every target. This is issue #9888; the checks themselves are the same.

## Verification

- `range_refinement_self_test.l`: an `inout` parameter written and bumped in range and out of it, a compound assignment to a list, map and array element (in range and out), `BoxV[Int range 0 ..= 3]` built and bumped, and a `for` with range-typed bounds. Passes on the JVM and under `LYRIC_MSIL_TIR_STRICT=1`.
- `scripts/ci/range-refinement-e2e.sh`: cases `elemcompound`, `mapcompound`, `arraycompound` and `genericvar` on dotnet, the JVM and native.
- `scripts/ci/msil-via-tir/refined_shapes.l`: the three shapes together, output identical to the AST build, no fallback other than the range helpers the AST pre-pass synthesises.
