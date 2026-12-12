# 2026-12-12: MSIL on TIR passes a slice of classes through an erased function value (D1366)

A `slice[T]` of records, unions or other classes read back out of an erased delegate's `object` is left as the List-backed value it is. Fixture `scripts/ci/msil-via-tir/erased_slice.l`. See D1366.
