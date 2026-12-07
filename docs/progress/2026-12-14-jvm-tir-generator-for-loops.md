# 2026-12-14: JVM via-TIR lowers a `for` over an async generator call (D1194)

docs/70 phase 4b, part 10, slice 4.

- A `for` over the call of an async generator of the unit lowers from TIR: the factory call, the `Iterator` protocol, and the close of the iterator on every exit (exhaustion, `break`, `return`, an outer jump, an exception with `addSuppressed`), through a new `Fin` kind. The generator functions themselves stay on the AST path.
- Fixture `scripts/ci/jvm-via-tir/generators.l`; the seven generator self-tests pass on the JVM.
