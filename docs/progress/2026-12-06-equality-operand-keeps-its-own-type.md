# An equality operand that is a conversion method keeps its type (docs/70 phase 3c, D1158)

`settleLeftFromRight` no longer settles the left operand of `==` and `!=` from the right when it is a numeric conversion method the builder types itself, so `id.toLong() == 7` on a range subtype compares `Long` with a widened literal instead of `Int` over a `Long`. Found by 4b part 10 through the JVM lowering of distinct types.
