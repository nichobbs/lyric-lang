# JVM TIR adapts lambdas passed to host functional interfaces (D1118)

docs/70 phase 4b part 7, #8613. A lambda passed to a host method that takes a functional interface (`Thread.new({ -> ... })`) lowers from TIR through the SAM adapter class the AST lowering already synthesises. Covered by `scripts/ci/jvm-via-tir/hostlambda.l`; `collfallbacks.l` no longer lists a lambda passed to a host member as a fallback.
