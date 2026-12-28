# D1607: a proof substitutes a constant default of an imported function

Date: 2026-12-28
Refs: #10383, extends D1605

D1605 substituted only literal defaults, so `by: Int = -2` (a negation, not a literal) still made a call that
omits it V0033. A default over constants alone is now substituted; one that names anything still fails closed.
