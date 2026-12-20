# Native lowers four small census groups from TIR (D1017)

A constructor pattern under a tuple or record pattern now binds its fields (the "a local with no slot" group), `contains` and `indexOf` on a `List` of unions or records lower from TIR, an `array[n, T]` accepts a `Long` index, and an integer literal element widens to an `array[n, Long]`. Remaining from the same suites: the zero value of an array of records with defaults, a copy of an array of arrays, an or-pattern that binds, and a destructuring `let` of a case pattern. See D1017.
