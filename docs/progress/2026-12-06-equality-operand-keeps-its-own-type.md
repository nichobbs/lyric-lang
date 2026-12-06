# An equality operand with a type of its own keeps it (docs/70 phase 3c, D1158)

`settleLeftFromRight` no longer settles the left operand of `==` and `!=` from the right when the builder can type it itself, so `id.toLong() == 7` on a range subtype compares `Long` with a widened literal instead of `Int` over a `Long`. Found by 4b part 10 through the JVM lowering of distinct types.
