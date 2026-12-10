# JVM on TIR: comparisons on operands of an integer range type (docs/70 phase 4b part 15, D1305)

`primOf` peels an integer range type, so `c == 0` and `c > 1` on a range-typed operand lower from TIR; arithmetic already did (D1281). Pinned by `scripts/ci/jvm-via-tir/rangecmp.l`: 5 of 5 functions from TIR, 3 of 5 before. Clears the 9 `an operator on Int range` rows of the census of main's push run (`range_refinement_self_test`, `Grpc.serverConfigProblem`).
