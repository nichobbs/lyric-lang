# Cross-package miscompiles found writing `Lyric.Flags.Flipt` (#9069)

Five problems filed against main at a7ae078, fixed in two PRs.

- Item 1, dotnet enum by `[project.packages]` order: fixed (D1061). Repro and regression: `scripts/ci/enum-package-order-e2e.sh`.
- Item 2, JVM unqualified `impl` of an imported Lyric interface: fixed (D1062). Regression: `scripts/ci/jvm-imported-iface-impl-e2e.sh`.
- Item 4, JVM `J004` on a Unit `try` whose catch arm ends in `list.add(..)`: fixed (D1064). Regression: `unit_try_value_catch_self_test.l` (both targets).
