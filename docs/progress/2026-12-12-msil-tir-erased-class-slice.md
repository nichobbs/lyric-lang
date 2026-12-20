# 2026-12-12: MSIL on TIR passes a slice of classes through an erased function value (D1366)

A `slice[T]` of records, unions or other classes read back out of an erased delegate's `object` is left as the List-backed value it is. Fixture `scripts/ci/msil-via-tir/erased_slice.l`. See D1366.

A scalar slice an erased function value returns or receives is still copied into a genuine array, which needs an empty evaluation stack: with an operand pending (`1 + g(7).length`) the function stays a fallback (`erased_scalar_slice_pending`, part 20 follow-up). A returned `slice[Entry]` and a slice of union elements are pinned by `erased_slice`.
