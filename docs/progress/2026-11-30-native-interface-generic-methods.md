# Native interface methods with type parameters (docs/70 phase 4a, D908, N0007)

## What shipped

- A call through an interface to a method with type parameters of its own, inferred (`m.map(5)`) or explicit (`m.map[String]("x")`), lowers from TIR on `--target native`: one vtable slot per closed argument list, filled from `Tir.Mono`'s impl-method table.
- Heap implementors are covered, with the same output under AddressSanitizer. By-value and protected implementers, and generic interface instances with generic methods, are refused with a precise N0007 (tracked in #7791).
- Fixture: `scripts/ci/native-via-tir/ifacegenericmethods.l`, run by `native-via-tir-e2e.sh`.
