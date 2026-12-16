# 2026-12-16 - MSIL checks a compound assignment to a range-typed array, list or map element from the typed IR (docs/70 phase 4c part 28, D1464)

`a[i] += v`, `xs[i] *= v` and `m[k] -= v` on a range-typed element lower from the typed IR, with the result checked against the range before it is stored (`element must be in Int range ...`). Fixture `scripts/ci/msil-via-tir/refined_elem_compound.l`. Closes #10049.

Remaining on #8613: refined `out`/`inout` parameters, refined fields of generic records and a `for` over a range-typed bound (listed in D1464), host generic value types (part 29), emptying `strictTolerated`.
