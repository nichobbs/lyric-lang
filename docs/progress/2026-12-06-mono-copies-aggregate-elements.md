# Tir.Mono copies array elements of tuple and list literals (docs/70 phase 3c, D1157)

The elements of a tuple literal and a list literal take the D1152 copy when their type is a type parameter that an instance binds to an array, so `(a, b)` and `[a, b]` in a generic body no longer share storage with their sources at an array instance. Closes the tuple and list literal cases of #9760.
