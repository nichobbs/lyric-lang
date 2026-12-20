# MSIL typed-IR lowering: a `val` of a single-case constructor pattern (docs/70 phase 4c part 23, D1418)

`val Only(n, hue) = t` lowers from the typed IR: the pattern's case test gets a failure branch that panics and is never taken, as the checker (T0146) admits only a pattern that cannot fail. Tracked in #10047.
