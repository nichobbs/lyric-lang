# D1430 - MSIL lowers the zero value of an array of distinct scalars and `==` of arrays of generic unions (docs/70 phase 4c part 24)

**Status:** accepted; implemented (#10045: two of its shapes; the issue stays open for `==` of arrays of records, the copy of a generic record whose list field may be an array, and the rest).

## Decision

- The zero value of a distinct type of a scalar (`type Cents = Int`) is the zero of its underlying scalar wrapped through the type's `from` (a distinct type is a class with a `value` field, so the record branch of `emitZeroOfTy` would never find its field types). A range subtype is wrapped the same way, so a range that excludes zero panics there, as `Cents(0)` written by hand would.
- `==` and `!=` of two arrays whose element is an instance of a generic union (`array[2, Option[Int]]`) compare element by element through `Object.Equals`, when every type argument is a scalar, a `String` or a non-generic named type (a payload that holds a list, an array or a tuple is compared by reference there, which `==` does not do, so such an array stays on the AST path; found by `fixed_array_self_test.l` in CI), over the `Equals` override every case class of a generic union carries (the same reading `==` on one such value has, D1136).

## Verification

`scripts/ci/msil-via-tir/array_distinct_option.l` (1 of 1 from TIR; 0 before); `fixed_array_self_test.l` loses the "zero value of an array of Cents" and the "equality of arrays of Option" fallbacks (60 of 79 functions from TIR, 58 before the part).
