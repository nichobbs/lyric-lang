# JVM on TIR: comparisons on operands of an integer range type (docs/70 phase 4b part 16, D1305)

A comparison on a range-typed integer operand (`c == 0`, `c > 1`) lowers from TIR; arithmetic already lowers (D1281). Pinned by `scripts/ci/jvm-via-tir/rangecmp.l`: 7 of 7 functions from TIR (the lambda case needed D1307). Clears the comparison rows of the census of main's push run (`range_refinement_self_test`, `Grpc.serverConfigProblem`).
