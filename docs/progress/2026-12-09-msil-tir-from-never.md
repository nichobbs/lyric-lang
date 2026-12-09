# An operand that never yields lowers from the typed IR on dotnet without a dummy value (docs/70 phase 4c part 16, D1310)

`CvFromNever` lowers as its operand followed by `ldnull; throw` and makes no value: the path is dead, as it is after a `return`, and the join points need no operand from it. `never_join.l` pins an `if` branch, a `match` arm, a `val` initializer, an argument and a condition (the AST lowering returns `0` for the first, #9874). Added `check_tir_specified` to `msil-via-tir-e2e.sh` for a program only the typed-IR build gets right.
