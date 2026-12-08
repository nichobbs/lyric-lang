# D1224 - JVM TIR lowers the producers of async generators

**Status:** shipped

An `async func` whose body yields took its own AST branch in the code generator (`decl.isAsync and funcBodyContainsYield`), so its producer never reached the TIR seam and was neither lowered nor counted. The consumer side (`for` over the call, D1038, D1194) was already on TIR; the producers had to follow before the AST lowering can be deleted (D1125).

The generator class, its fields, its factory and the rendezvous protocol stay `lowerAsyncGenerator`'s and `makeGeneratorFactory`'s. Only the instructions of the producer's `run()` come from TIR: `Jvm.TirLower.lowerTirGeneratorBody` (seam `tirTryGenerator`) starts at slot 1 (slot 0 is `this`), reads each parameter from its field of the generator class into a slot of its own, lowers the body with `XYield` as the operand coerced to the element type followed by `LYield`, and ends where the body ends (a bare `return` is `LReturn`, which `lowerAsyncGenerator` routes to the done sentinel). The parameters' JVM types and the element type must be the AST lowering's, the class and the factory being built from those; a difference is a counted fallback, as for functions. A generator with contracts, an `out` or `inout` parameter, a `Unit` parameter, a parameter of an inline range type or a parameter captured by reference stays on the AST path with that reason.

A `finally` handler in a producer is a catch-all (catch class `""`), not a typed `Throwable` handler: `lowerAsyncGenerator` unwinds an abandoned or closed generator with an interrupt that typed handlers deliberately do not intercept (#7729, D142), so a typed handler skipped the `finally` of a producer suspended at a `yield` (caught by `scripts/ci/jvm-via-tir/generators.l`: the "producer closed" line was missing).

Generators now count in the census: `generators.l` goes from 4 of 4 to 6 of 6, and the new fixture `scripts/ci/jvm-via-tir/genproducers.l` (6 of 6: a `String` parameter, tuple elements from nested loops, a closure in the body, a `List` parameter, a `finally` run on an early `break`) is run in `scripts/ci/jvm-via-tir-e2e.sh` with output equal to the AST path's and as specified.
