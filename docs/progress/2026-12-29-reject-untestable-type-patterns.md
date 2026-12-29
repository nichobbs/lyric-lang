# A type pattern that would test type arguments is rejected (#10487, D1662)

`case b is Box[String]` on a value of another type is T0269 on every target; it used to type-check and then
fail, or match the wrong value, at build or run time. `docs/01` now describes type patterns.
