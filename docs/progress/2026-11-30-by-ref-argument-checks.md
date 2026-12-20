# `out`/`inout` argument checks (docs/70 phase 3c, D916, D917)

## What shipped

- An `out` or `inout` argument must have the parameter's exact numeric type (D916, #9530): `Int` for `inout Long` is T0043 instead of an I0003 internal error from the TIR builder on every target. `testdata/reject` pins `inout` and `out`.
- T0232 pairs a named argument with its parameter (D917, #9531), so a named interface-typed argument for an `out Self` parameter is accepted and a named concrete one is still rejected.
